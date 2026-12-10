"""Details and session switcher for the original orb layout."""

from time import time

from PySide6.QtCore import QRectF, Qt
from PySide6.QtGui import QColor, QFont, QIcon, QPainter, QPalette, QPen, QPixmap
from PySide6.QtWidgets import (
    QFrame, QHBoxLayout, QLabel, QListWidget, QListWidgetItem, QPushButton, QVBoxLayout,
)

from orb_view import LEVELS, draw_bar, font, foreground_flags, rounded, tokens
from telemetry import waterline


def label(text="", size=11, weight=QFont.Normal):
    widget = QLabel(text)
    widget.setTextFormat(Qt.PlainText)
    widget.setFont(font(size, weight))
    return widget


def time_ago(timestamp):
    seconds = max(0, int(time() - timestamp))
    if seconds < 60:
        return f"{seconds}秒前"
    if seconds < 3_600:
        return f"{seconds // 60}分钟前"
    if seconds < 86_400:
        return f"{seconds // 3_600}小时前"
    return f"{seconds // 86_400}天前"


class Gauge(QFrame):
    def __init__(self):
        super().__init__()
        self.setFixedHeight(10)
        self.ratio = 0
        self.color = QColor(LEVELS["idle"][0])

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        draw_bar(painter, QRectF(self.rect()), self.ratio, self.color, ticks=True,
                 track=self.palette().color(QPalette.Midlight))


class Popover(QFrame):
    def __init__(self, controller):
        super().__init__(None, foreground_flags())
        self.setAttribute(Qt.WA_TranslucentBackground)
        self.setAttribute(Qt.WA_MacAlwaysShowToolWindow)
        self.setFixedWidth(338)
        self.setWindowTitle("Context Orb")
        self.level_icons = {key: self.level_icon(QColor(color)) for key, (color, _) in LEVELS.items()}
        body = QVBoxLayout(self)
        body.setContentsMargins(14, 12, 14, 12)
        body.setSpacing(9)

        header = QHBoxLayout()
        header.addWidget(label("Context Orb", 13.5, QFont.Bold), 1)
        self.status = label("空闲", 11, QFont.DemiBold)
        header.addWidget(self.status, 0, Qt.AlignRight)
        body.addLayout(header)

        hero = QHBoxLayout()
        self.number = label("--", 24, QFont.Bold)
        self.budget_caption = label("等待对话日志", 11.5)
        hero.addWidget(self.number, 0, Qt.AlignBaseline)
        hero.addWidget(self.budget_caption, 0, Qt.AlignBaseline)
        hero.addStretch()
        body.addLayout(hero)
        self.gauge = Gauge()
        body.addWidget(self.gauge)

        self.metrics = label()
        body.addWidget(self.metrics)
        self.recommendation = label("", 11.5)
        self.recommendation.setWordWrap(True)
        body.addWidget(self.recommendation)

        self.compact = QPushButton("打开会话 · /compact")
        self.compact.clicked.connect(controller.compact_help)
        body.addWidget(self.compact)

        body.addWidget(label("性能上限阈值（80% 橙色压缩点）", 10.5, QFont.Medium))
        self.presets = QHBoxLayout()
        self.preset_buttons = []
        for _ in range(5):
            button = QPushButton()
            button.setFlat(True)
            button.clicked.connect(lambda checked, item=button: controller.save_budget(item.property("budget")))
            self.presets.addWidget(button, 1)
            self.preset_buttons.append(button)
        body.addLayout(self.presets)

        divider = QFrame()
        divider.setFrameShape(QFrame.HLine)
        body.addWidget(divider)
        sessions_header = QHBoxLayout()
        sessions_header.addWidget(label("切换监控会话", 11, QFont.DemiBold), 1)
        auto = QPushButton("活跃跟随")
        auto.setFlat(True)
        auto.clicked.connect(lambda: controller.lock(None))
        sessions_header.addWidget(auto)
        body.addLayout(sessions_header)
        self.sessions = QListWidget()
        self.sessions.setFrameShape(QFrame.NoFrame)
        self.sessions.setFixedHeight(146)
        self.sessions.setHorizontalScrollBarPolicy(Qt.ScrollBarAlwaysOff)
        self.sessions.setSpacing(2)
        self.sessions.setFont(font(11.5))
        self.sessions.setStyleSheet(
            "QListWidget { background: transparent; } QListWidget::item { min-height: 22px; border-radius: 5px; }"
        )
        self.sessions.itemClicked.connect(lambda item: controller.lock(item.data(Qt.UserRole)))
        body.addWidget(self.sessions)

        footer = QHBoxLayout()
        toggle = QPushButton("↔ 展开/收起右翼")
        toggle.setFlat(True)
        toggle.clicked.connect(controller.toggle_wing)
        quit_button = QPushButton("退出")
        quit_button.setFlat(True)
        quit_button.clicked.connect(controller.app.quit)
        footer.addWidget(toggle)
        footer.addStretch()
        footer.addWidget(quit_button)
        body.addLayout(footer)

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        path = rounded(QRectF(self.rect()).adjusted(0.5, 0.5, -0.5, -0.5), 12)
        painter.fillPath(path, self.palette().color(QPalette.Window))
        painter.strokePath(path, QPen(self.palette().color(QPalette.Mid)))

    @staticmethod
    def level_icon(color):
        image = QPixmap(10, 10)
        image.fill(Qt.transparent)
        painter = QPainter(image)
        painter.setRenderHint(QPainter.Antialiasing)
        painter.setPen(Qt.NoPen)
        painter.setBrush(color)
        painter.drawEllipse(QRectF(2, 2, 6, 6))
        painter.end()
        return QIcon(image)

    def show_reading(self, snapshot, source, locked, budget, level):
        active = snapshot.active
        color, state = LEVELS[level]
        follow = "已锁定" if locked else "活跃跟随"
        self.status.setText(f"{state} · {follow}")
        self.status.setStyleSheet(f"color: {color};")
        used = active.used if active else None
        prefix = "~" if active and active.compaction == "estimated" else ""
        ratio = used / budget if used is not None else 0
        self.number.setText(f"{prefix}{tokens(used)}")
        self.budget_caption.setText(f"/ {tokens(budget)} ({prefix}{ratio:.0%})" if used is not None else "等待对话日志")
        self.gauge.ratio = ratio
        self.gauge.color = QColor(color)
        self.gauge.update()
        details = []
        if active:
            window = f"{used / active.window:.1%}" if used is not None and active.window else "—"
            cache = f"{active.cache:.0f}%" if active.cache is not None else "—"
            details.append(f"窗口 {window} · 缓存 {cache}")
            if active.cumulative is not None:
                details.append(f"累计 {tokens(active.cumulative)}")
        self.metrics.setText(" · ".join(details))
        self.metrics.setVisible(bool(details))
        hint = "在目标会话输入 /compact，从命令菜单选中并执行。"
        if active and active.compaction == "pending":
            hint = "压缩后等待新的 Token 样本，当前为上次读数。"
        elif active and active.compaction == "estimated":
            hint = "当前为压缩后估算，下一笔模型响应会更新。"
        self.recommendation.setText(snapshot.status or (hint if active else "等待对话数据…"))
        self.compact.setText("打开 Codex 会话" if source == "codex" else "如何执行 /compact")
        self.compact.setEnabled(bool(active) or source != "codex")
        if source == "codex":
            presets = [100, 120, 160, 200, 250]
        elif active and active.window and active.window < 900_000:
            presets = [80, 100, 120, 150]
        else:
            presets = [150, 180, 200, 250, 300]
        for index, button in enumerate(self.preset_buttons):
            button.setVisible(index < len(presets))
            if index < len(presets):
                preset = presets[index] * 1000
                button.setText(tokens(preset))
                button.setProperty("budget", preset)
                button.setFont(font(10.5, QFont.DemiBold if preset == budget else QFont.Normal))

        scroll = self.sessions.verticalScrollBar().value()
        self.sessions.clear()
        for reading in snapshot.sessions[:12]:
            text = reading.title[:20] + ("…" if len(reading.title) > 20 else "")
            estimate = "~" if reading.compaction == "estimated" else ""
            tag = "[btw] " if reading.side_question else ""
            level = waterline(reading, reading.budget, snapshot.thresholds) if snapshot.thresholds else "idle"
            item = QListWidgetItem(self.level_icons[level],
                                   f"{estimate}{tokens(reading.used)} · {tag}{text} ({time_ago(reading.updated_at)})")
            item.setToolTip(reading.title)
            item.setData(Qt.UserRole, reading.thread_id)
            self.sessions.addItem(item)
            item.setSelected(bool(active and reading.thread_id == active.thread_id))
        self.sessions.verticalScrollBar().setValue(scroll)
        self.adjustSize()
