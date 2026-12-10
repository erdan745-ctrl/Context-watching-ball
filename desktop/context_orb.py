"""Always-on-top Context Watching Ball for macOS and Windows."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sys
from time import monotonic

from PySide6.QtCore import QPoint, QPointF, QRectF, QSettings, Qt, QTimer, QUrl
from PySide6.QtGui import QColor, QDesktopServices, QFont, QPainter, QPainterPath, QPen, QPolygonF
from PySide6.QtWidgets import (
    QAbstractButton, QApplication, QComboBox, QFileDialog, QFrame, QHBoxLayout,
    QInputDialog, QLabel, QMenu, QMessageBox, QPushButton, QSizePolicy, QToolButton,
    QVBoxLayout,
)

from codex_logs import THREAD_ID
from telemetry import DEFAULT_CODEX_BUDGET, METER, SOURCES, Snapshot, Telemetry, default_folder, waterline

LEVELS = {
    "idle": ("#94a0b5", "等待数据"),
    "peak": ("#70e6c5", "余量充足"),
    "warm": ("#f2d284", "注意水位"),
    "compact": ("#ffaf82", "可考虑压缩"),
    "reset": ("#ff8998", "可考虑新会话"),
}

STYLE = """
QLabel { color: #eaf1fc; font-size: 13px; }
QLabel#title { font-size: 19px; font-weight: 700; }
QLabel#metric { font-size: 22px; font-weight: 700; }
QLabel#muted { color: #aebbd0; font-size: 12px; }
QLabel#status { color: #abb9cf; font-size: 12px; }
QFrame#tile { background: #1d283a; border-radius: 10px; }
QPushButton, QToolButton, QComboBox {
  background: #222e42; border: 1px solid #37455d; color: #eaf1fc;
  border-radius: 8px; min-height: 27px; padding: 2px 8px; font-size: 13px;
}
QPushButton:hover, QToolButton:hover, QComboBox:hover { background: #2b3a52; }
QPushButton:disabled { color: #8692a8; background: #1b2535; }
QComboBox::drop-down { border: none; width: 24px; }
QComboBox QAbstractItemView { background: #202c3e; color: #eaf1fc; selection-background-color: #344965; }
QMenu { background: #202c3e; color: #eaf1fc; border: 1px solid #44536c; padding: 4px; }
QMenu::item { padding: 6px 16px; }
QMenu::item:selected { background: #344965; }
"""


def tokens(number):
    if number is None:
        return "—"
    if abs(number) >= 1_000_000:
        return f"{number / 1_000_000:.2f}M"
    if abs(number) >= 1_000:
        return f"{number / 1_000:.1f}k"
    return str(number)


def label(value="", role=""):
    widget = QLabel(value)
    widget.setTextFormat(Qt.PlainText)
    if role:
        widget.setObjectName(role)
    return widget


def foreground_flags():
    return Qt.Tool | Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint


class Orb(QAbstractButton):
    def __init__(self, on_move):
        super().__init__()
        self.on_move = on_move
        self.setWindowFlags(foreground_flags())
        self.setAttribute(Qt.WA_TranslucentBackground)
        self.setAttribute(Qt.WA_MacAlwaysShowToolWindow)
        self.setWindowTitle("Context Watching Ball")
        self.setAccessibleName("上下文悬浮球，点击展开仪表盘")
        self.setCursor(Qt.PointingHandCursor)
        self.setFixedSize(102, 102)
        self.press_point = None
        self.dragging = False
        self.level = "idle"
        self.used = None
        self.ratio = None
        self.source = "codex"

    def mousePressEvent(self, event):
        if event.button() == Qt.LeftButton:
            self.press_point = event.globalPosition().toPoint()
            self.origin = self.pos()
            self.dragging = False
        super().mousePressEvent(event)

    def mouseMoveEvent(self, event):
        if self.press_point is not None:
            delta = event.globalPosition().toPoint() - self.press_point
            if delta.manhattanLength() >= QApplication.startDragDistance():
                self.dragging = True
            if self.dragging:
                self.move(self.origin + delta)
                self.on_move()

    def mouseReleaseEvent(self, event):
        self.press_point = None
        if self.dragging:
            self.dragging = False
            self.setDown(False)
            self.on_move(finished=True)
            return
        super().mouseReleaseEvent(event)

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        circle = QRectF(5, 5, 92, 92)
        painter.setPen(QPen(QColor("#3e4e67"), 2))
        painter.setBrush(QColor("#141b29"))
        painter.drawEllipse(circle)
        painter.setPen(QPen(QColor("#303d54"), 4, Qt.SolidLine, Qt.RoundCap))
        rim = circle.adjusted(6, 6, -6, -6)
        painter.drawArc(rim, 215 * 16, -250 * 16)
        color = QColor(LEVELS[self.level][0])
        if self.ratio is not None and self.ratio > 0:
            painter.setPen(QPen(color, 4, Qt.SolidLine, Qt.RoundCap))
            painter.drawArc(rim, 215 * 16, -round(min(self.ratio, 1) * 250 * 16))
        painter.setPen(QColor("#ecf4ff"))
        painter.setFont(QFont("", 16, QFont.Bold))
        painter.drawText(QRectF(9, 27, 84, 25), Qt.AlignCenter, tokens(self.used))
        painter.setPen(color)
        painter.setFont(QFont("", 10, QFont.DemiBold))
        painter.drawText(QRectF(6, 52, 90, 18), Qt.AlignCenter, SOURCES[self.source])
        if self.ratio is not None:
            painter.setPen(QColor("#aab8ce"))
            painter.setFont(QFont("", 8))
            painter.drawText(QRectF(9, 69, 84, 13), Qt.AlignCenter, f"{self.ratio:.0%} 水位")


class Sparkline(QFrame):
    def __init__(self):
        super().__init__()
        self.setFixedHeight(63)
        self.values = ()
        self.color = QColor(LEVELS["idle"][0])

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        area = QRectF(self.rect()).adjusted(1, 1, -1, -1)
        painter.setPen(Qt.NoPen)
        painter.setBrush(QColor("#1a2333"))
        painter.drawRoundedRect(area, 9, 9)
        if not self.values:
            painter.setPen(QColor("#9eacc3"))
            painter.drawText(area, Qt.AlignCenter, "等待 Token 采样")
            return
        area.adjust(11, 10, -11, -10)
        lo, hi = min(self.values), max(self.values)
        span = max(hi - lo, 1)
        points = [
            QPointF(area.left() + area.width() * (index / (len(self.values) - 1) if len(self.values) > 1 else 0.5),
                    area.bottom() - area.height() * ((value - lo) / span if hi != lo else 0.5))
            for index, value in enumerate(self.values)
        ]
        if len(points) > 1:
            fill = QPainterPath(points[0])
            for point in points[1:]:
                fill.lineTo(point)
            fill.lineTo(points[-1].x(), area.bottom())
            fill.lineTo(points[0].x(), area.bottom())
            fill.closeSubpath()
            shade = QColor(self.color)
            shade.setAlpha(35)
            painter.fillPath(fill, shade)
            painter.setPen(QPen(self.color, 2))
            painter.drawPolyline(QPolygonF(points))
        painter.setPen(Qt.NoPen)
        painter.setBrush(self.color)
        painter.drawEllipse(points[-1], 3, 3)


class Dashboard(QFrame):
    def __init__(self, controller):
        super().__init__(None, foreground_flags())
        self.setAttribute(Qt.WA_TranslucentBackground)
        self.setAttribute(Qt.WA_MacAlwaysShowToolWindow)
        self.setWindowTitle("Context Watching Ball")
        self.setFixedWidth(396)
        self.setStyleSheet(STYLE)
        body = QVBoxLayout(self)
        body.setContentsMargins(17, 16, 17, 16)
        body.setSpacing(10)

        header = QHBoxLayout()
        header.addWidget(label("上下文水位", "title"), 1)
        settings = QToolButton()
        settings.setText("设置")
        settings.setPopupMode(QToolButton.InstantPopup)
        settings.setMenu(controller.menu)
        header.addWidget(settings)
        collapse = QPushButton("收起")
        collapse.clicked.connect(self.hide)
        header.addWidget(collapse)
        body.addLayout(header)

        controls = QHBoxLayout()
        self.source = QComboBox()
        self.source.setAccessibleName("监控来源")
        for key, name in SOURCES.items():
            self.source.addItem(name, key)
        self.source.setCurrentIndex(self.source.findData(controller.source))
        self.source.currentIndexChanged.connect(lambda: controller.switch_source(self.source.currentData()))
        controls.addWidget(self.source)
        self.sessions = QComboBox()
        self.sessions.setAccessibleName("监控会话")
        self.sessions.setMinimumContentsLength(12)
        self.sessions.setSizeAdjustPolicy(QComboBox.AdjustToMinimumContentsLengthWithIcon)
        self.sessions.setSizePolicy(QSizePolicy.Ignored, QSizePolicy.Fixed)
        self.sessions.currentIndexChanged.connect(lambda: controller.lock(self.sessions.currentData()))
        controls.addWidget(self.sessions, 1)
        body.addLayout(controls)

        self.summary = label("", "status")
        self.summary.setWordWrap(True)
        body.addWidget(self.summary)
        metrics = QHBoxLayout()
        self.used = self.add_metric(metrics, "当前 Token")
        self.budget = self.add_metric(metrics, "性能水位")
        self.window = self.add_metric(metrics, "窗口占比")
        body.addLayout(metrics)

        chart_header = QHBoxLayout()
        chart_header.addWidget(label("最近采样", "muted"))
        self.delta = label("", "muted")
        chart_header.addWidget(self.delta, 1, Qt.AlignRight)
        body.addLayout(chart_header)
        self.chart = Sparkline()
        body.addWidget(self.chart)
        self.detail = label("", "muted")
        self.detail.setWordWrap(True)
        body.addWidget(self.detail)

        footer = QHBoxLayout()
        self.open_thread = QPushButton("打开 Codex 会话")
        self.open_thread.clicked.connect(controller.open_thread)
        footer.addWidget(self.open_thread)
        instructions = QPushButton("如何压缩")
        instructions.clicked.connect(controller.compact_help)
        footer.addWidget(instructions)
        body.addLayout(footer)

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setPen(QPen(QColor("#344057"), 1))
        painter.setBrush(QColor("#141b29"))
        painter.drawRoundedRect(QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5), 18, 18)

    @staticmethod
    def add_metric(row, title):
        tile = QFrame()
        tile.setObjectName("tile")
        box = QVBoxLayout(tile)
        box.setContentsMargins(9, 8, 9, 8)
        box.setSpacing(3)
        box.addWidget(label(title, "muted"))
        metric = label("—", "metric")
        box.addWidget(metric)
        row.addWidget(tile, 1)
        return metric

    def show_reading(self, snapshot, source, locked, budget, level):
        reading = snapshot.active
        color, state = LEVELS[level]
        combo = [("自动跟随", None)]
        for item in snapshot.sessions:
            title = f"/btw · {item.title}" if item.side_question else item.title
            combo.append((title if len(title) <= 26 else title[:25] + "…", item.thread_id))
        if locked and not any(thread_id == locked for _, thread_id in combo):
            combo.append((f"未找到 · {locked[:8]}", locked))
        previous = [(self.sessions.itemText(i), self.sessions.itemData(i)) for i in range(self.sessions.count())]
        self.sessions.blockSignals(True)
        if combo != previous and not self.sessions.view().isVisible():
            self.sessions.clear()
            for title, thread_id in combo:
                self.sessions.addItem(title, thread_id)
        self.sessions.setCurrentIndex(max(self.sessions.findData(locked), 0))
        self.sessions.blockSignals(False)

        title = reading.title if reading else ""
        self.summary.setToolTip(title)
        meta = " · ".join(filter(None, [title[:90], reading.model if reading else ""]))
        self.summary.setText(snapshot.status or meta or "正在读取会话…")
        used = reading.used if reading else None
        self.used.setText(tokens(used))
        if reading and reading.compaction == "estimated":
            self.used.setText(f"≈{tokens(used)}")
        self.used.setStyleSheet(f"color: {color};")
        self.budget.setText(f"{used / budget:.0%}" if used is not None else "—")
        self.budget.setToolTip(f"性能预算 {budget:,} Token · {state}")
        self.window.setText(f"{used / reading.window:.0%}" if used is not None and reading.window else "—")
        self.window.setToolTip(f"上下文窗口 {reading.window:,} Token" if reading and reading.window else "窗口未知")
        values = reading.series if reading else ()
        change = values[-1] - values[-2] if len(values) > 1 else None
        self.delta.setText(f"{'+' if change > 0 else ''}{tokens(change)} Token" if change is not None else "")
        self.chart.values = values
        self.chart.color = QColor(color)
        self.chart.update()

        details = [state]
        if reading:
            if reading.compaction:
                details[0] = "压缩后估算" if reading.compaction == "estimated" else "压缩后等待更新 · 当前为上次采样"
            if reading.cache is not None:
                details.append(f"缓存 {reading.cache:.0f}%")
            if reading.cumulative is not None:
                details.append(f"累计 {tokens(reading.cumulative)}")
        self.detail.setText("  ·  ".join(details))
        self.open_thread.setVisible(source == "codex")
        self.open_thread.setEnabled(bool(reading and THREAD_ID.fullmatch(reading.thread_id)))
        self.adjustSize()


class Controller:
    def __init__(self, app, source=None, *, smoke_test=False):
        self.app = app
        self.settings = QSettings()
        saved_source = self.settings.value("source", "codex")
        self.source = source or (saved_source if saved_source in SOURCES else "codex")
        self.locks = {}
        self.snapshot = Snapshot()
        self.telemetry = Telemetry()
        self.executor = ThreadPoolExecutor(max_workers=1)
        self.future = None
        self.deadline = 0
        self.menu = QMenu()
        self.menu.setStyleSheet(STYLE)
        self.menu.addAction("设置性能预算…", self.set_budget)
        self.menu.addAction("恢复默认性能预算", self.reset_budget)
        self.menu.addSeparator()
        self.menu.addAction("选择日志目录…", self.set_folder)
        self.menu.addAction("恢复默认日志目录", self.reset_folder)
        self.menu.addSeparator()
        self.menu.addAction("退出悬浮球", app.quit)

        self.orb = Orb(self.position_panel)
        self.orb.clicked.connect(self.toggle_panel)
        self.orb.setContextMenuPolicy(Qt.CustomContextMenu)
        self.orb.customContextMenuRequested.connect(lambda pos: self.menu.exec(self.orb.mapToGlobal(pos)))
        self.panel = Dashboard(self)
        area = app.primaryScreen().availableGeometry()
        saved = self.settings.value("position")
        if not isinstance(saved, QPoint) or not app.screenAt(saved):
            saved = QPoint(area.right() - self.orb.width() - 22, area.bottom() - self.orb.height() - 22)
        self.orb.move(saved)
        self.render()
        self.orb.show()

        self.timer = QTimer()
        self.timer.setInterval(150)
        self.timer.timeout.connect(self.poll)
        if not smoke_test:
            self.timer.start()
            self.poll()

    def request(self):
        path = self.settings.value(f"{self.source}/folder")
        folder = Path(path) if path else default_folder(self.source)
        return self.source, folder, self.locks.get(self.source)

    def poll(self):
        if self.future and self.future.done():
            if self.pending == self.request():
                self.snapshot = self.future.result()
                self.render()
            self.future = None
        if self.future is None and monotonic() >= self.deadline:
            self.pending = self.request()
            self.future = self.executor.submit(self.telemetry.read, *self.pending)
            self.deadline = monotonic() + 2.5

    def refresh(self):
        self.snapshot = Snapshot()
        self.deadline = 0
        self.render()

    def render(self):
        reading = self.snapshot.active
        settings = self.snapshot.thresholds
        budget = self.settings.value(f"{self.source}/budget", 0, int) or (reading.budget if reading else DEFAULT_CODEX_BUDGET)
        level = waterline(reading, budget, settings) if settings else "idle"
        self.panel.show_reading(self.snapshot, self.source, self.locks.get(self.source), budget, level)
        self.position_panel()
        self.orb.source = self.source
        self.orb.used = reading.used if reading else None
        self.orb.ratio = self.orb.used / budget if self.orb.used is not None else None
        self.orb.level = level
        tip = f"{SOURCES[self.source]} · {LEVELS[level][1]}"
        if reading:
            tip += f"\n{reading.title}"
        self.orb.setToolTip(tip)
        self.orb.update()

    def switch_source(self, source):
        if source and source != self.source:
            self.source = source
            self.settings.setValue("source", source)
            self.refresh()

    def lock(self, thread_id):
        self.locks[self.source] = thread_id
        self.refresh()

    def position_panel(self, finished=False):
        screen = self.app.screenAt(self.orb.geometry().center()) or self.app.primaryScreen()
        area = screen.availableGeometry()
        if finished:
            self.orb.move(
                max(area.left(), min(self.orb.x(), area.right() - self.orb.width() + 1)),
                max(area.top(), min(self.orb.y(), area.bottom() - self.orb.height() + 1)),
            )
            self.settings.setValue("position", self.orb.pos())
        x = max(area.left(), min(self.orb.geometry().right() - self.panel.width(), area.right() - self.panel.width()))
        above = self.orb.y() - self.panel.height() - 8
        below = self.orb.geometry().bottom() + 8
        y = above if above >= area.top() else min(below, area.bottom() - self.panel.height())
        self.panel.move(x, max(y, area.top()))

    def toggle_panel(self):
        if self.panel.isVisible():
            self.panel.hide()
        else:
            self.position_panel()
            self.panel.show()
            self.panel.raise_()

    def set_budget(self):
        reading = self.snapshot.active
        key = f"{self.source}/budget"
        value = self.settings.value(key, 0, int) or (reading.budget if reading else DEFAULT_CODEX_BUDGET)
        budget, accepted = QInputDialog.getInt(self.orb, "设置性能预算", "Token 数", value, 1, 10_000_000, 1000)
        if accepted:
            self.settings.setValue(key, budget)
            self.render()

    def reset_budget(self):
        self.settings.remove(f"{self.source}/budget")
        self.render()

    def set_folder(self):
        _, folder, _ = self.request()
        title = "选择包含 sessions 的 CODEX_HOME" if self.source == "codex" else "选择 Antigravity 的 brain 目录"
        chosen = QFileDialog.getExistingDirectory(self.orb, title, str(folder))
        if chosen:
            self.settings.setValue(f"{self.source}/folder", chosen)
            self.locks.pop(self.source, None)
            self.refresh()

    def reset_folder(self):
        self.settings.remove(f"{self.source}/folder")
        self.locks.pop(self.source, None)
        self.refresh()

    def open_thread(self):
        reading = self.snapshot.active
        if self.source == "codex" and reading and THREAD_ID.fullmatch(reading.thread_id):
            if not QDesktopServices.openUrl(QUrl(f"codex://threads/{reading.thread_id}")):
                QMessageBox.information(self.orb, "打开会话", "系统未能通过链接打开 Codex。请在 Codex 桌面端打开这条会话。")

    def compact_help(self):
        name = SOURCES[self.source]
        QMessageBox.information(self.orb, "压缩上下文",
                                f"在 {name} 中打开对应会话，清空或保存当前草稿。\n"
                                "在聊天输入框键入 /compact，从命令菜单选中并执行。")

    def close(self):
        self.timer.stop()
        self.executor.shutdown(wait=False, cancel_futures=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", choices=SOURCES, help="override the initial monitoring source")
    parser.add_argument("--smoke-test", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.smoke_test and not (METER / "settings.json").is_file():
        return 1
    app = QApplication([sys.argv[0]])
    app.setApplicationName("ContextWatchingBall")
    app.setOrganizationName("ContextWatchingBall")
    app.setStyle("Fusion")
    controller = Controller(app, args.source, smoke_test=args.smoke_test)
    app.aboutToQuit.connect(controller.close)
    if args.smoke_test:
        controller.toggle_panel()
        QTimer.singleShot(300, app.quit)
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
