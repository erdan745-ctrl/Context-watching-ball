"""Context Watching Ball for macOS and Windows."""

import argparse
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
import sys
from time import monotonic

from PySide6.QtCore import QPoint, QRect, QSettings, QTimer, Qt
from PySide6.QtGui import QIcon
from PySide6.QtWidgets import QApplication, QFileDialog, QInputDialog, QMenu, QSystemTrayIcon

from orb_view import LEVELS, Orb
from popover import Popover
from telemetry import DEFAULT_CODEX_BUDGET, METER, SOURCES, Snapshot, Telemetry, default_folder, waterline

if sys.platform == "win32":
    from windows_compact import run_compact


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
        self.compact_future = None
        self.compact_target = None
        self.compact_deadline = 0
        self.compact_notice = ""
        self.deadline = 0
        self.menu = QMenu()
        self.menu.addAction("⚡ 立即触发 /compact", self.trigger_compact)
        self.menu.addAction("↔ 展开/收起右侧水位卡片", lambda: QTimer.singleShot(0, self.toggle_wing))
        self.menu.addAction("📊 打开/关闭详情与会话切换", self.toggle_panel)
        self.menu.addSeparator()
        self.menu.addAction("👁 恢复自动跟随当前窗口", lambda: self.lock(None))
        self.menu.addAction("📍 复位到屏幕右下角", self.reset_position)
        visibility = self.menu.addAction("隐藏/显示悬浮球", self.toggle_visibility)
        self.menu.addSeparator()
        self.source_actions = {}
        for source_key, name in SOURCES.items():
            action = self.menu.addAction(f"监控 {name}")
            action.setCheckable(True)
            action.setChecked(source_key == self.source)
            action.triggered.connect(lambda checked, key=source_key: self.switch_source(key))
            self.source_actions[source_key] = action
        self.menu.addSeparator()
        self.menu.addAction("设置性能预算…", self.set_budget)
        self.menu.addAction("恢复默认性能预算", self.reset_budget)
        self.menu.addAction("选择日志目录…", self.set_folder)
        self.menu.addAction("恢复默认日志目录", self.reset_folder)
        self.menu.addSeparator()
        self.menu.addAction("❌ 退出 Context Orb", app.quit)

        self.orb = Orb(self.settings.value("wing_expanded", True, bool))
        self.orb.clicked.connect(self.toggle_panel)
        self.orb.wingToggled.connect(self.toggle_wing)
        self.orb.doubleClicked.connect(self.trigger_compact)
        self.orb.dragged.connect(self.position_panel)
        self.orb.setContextMenuPolicy(Qt.CustomContextMenu)
        self.orb.customContextMenuRequested.connect(self.show_menu)
        self.panel = Popover(self)
        area = app.primaryScreen().availableGeometry()
        saved = self.settings.value("position")
        if not isinstance(saved, QPoint) or not app.screenAt(saved):
            saved = QPoint(area.right() - self.orb.width() - 22, area.bottom() - self.orb.height() - 22)
        self.orb.move(saved)
        self.render()
        self.orb.show()
        self.tray = None
        if QSystemTrayIcon.isSystemTrayAvailable():
            icon = QIcon(self.orb.skins["peak"].copy(QRect(0, 88 * 10, 88, 88)))
            self.tray = QSystemTrayIcon(icon)
            self.tray.setToolTip("Context Orb")
            self.tray.setContextMenu(self.menu)
            self.tray.activated.connect(self.tray_click)
            self.tray.show()
        visibility.setEnabled(self.tray is not None)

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
        self.poll_compaction()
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
        self.panel.show_reading(self.snapshot, self.source, self.locks.get(self.source), budget, level, self.compact_notice)
        self.position_panel()
        self.orb.provider = SOURCES[self.source]
        self.orb.reading = reading
        self.orb.budget = budget
        self.orb.locked = bool(self.locks.get(self.source))
        self.orb.level = level
        tip = f"{SOURCES[self.source]} · {LEVELS[level][1]}"
        if reading:
            tip += f"\n{reading.title}"
        self.orb.setToolTip(tip)
        self.orb.update()

    def switch_source(self, source):
        for key, action in self.source_actions.items():
            action.setChecked(key == source)
        if source != self.source:
            self.source = source
            self.compact_notice = ""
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
        x = max(area.left(), min(self.orb.x() + 44 - self.panel.width() // 2, area.right() - self.panel.width()))
        above = self.orb.y() - self.panel.height() - 8
        below = self.orb.geometry().bottom() + 8
        y = above if above >= area.top() else min(below, area.bottom() - self.panel.height())
        self.panel.move(x, max(y, area.top()))

    def show_menu(self, position):
        pointer = self.orb.mapToGlobal(position)
        screen = self.app.screenAt(pointer) or self.app.primaryScreen()
        area = screen.availableGeometry()
        self.menu.ensurePolished()
        size = self.menu.sizeHint()
        x = max(area.left() + 6, min(pointer.x(), area.right() - size.width() - 6))
        y = pointer.y()
        if y + size.height() > area.bottom() - 6:
            y -= size.height()
        y = max(area.top() + 6, min(y, area.bottom() - size.height() - 6))
        self.menu.exec(QPoint(x, y))

    def reset_position(self):
        area = self.app.primaryScreen().availableGeometry()
        self.orb.move(area.right() - self.orb.width() - 22, area.bottom() - self.orb.height() - 22)
        self.position_panel(True)

    def tray_click(self, reason):
        if reason == QSystemTrayIcon.Trigger:
            self.toggle_visibility()

    def toggle_visibility(self):
        self.panel.hide()
        self.orb.setVisible(not self.orb.isVisible())

    def toggle_panel(self):
        if self.panel.isVisible():
            self.panel.hide()
        else:
            self.position_panel()
            self.panel.show()
            self.panel.raise_()

    def toggle_wing(self):
        self.panel.hide()
        center = self.orb.geometry().center().y()
        self.orb.wing_expanded = not self.orb.wing_expanded
        self.orb.resize_wing()
        self.orb.move(self.orb.x(), center - self.orb.height() // 2)
        self.settings.setValue("wing_expanded", self.orb.wing_expanded)
        self.position_panel(True)
        self.orb.update()

    def save_budget(self, budget):
        self.settings.setValue(f"{self.source}/budget", budget)
        self.render()

    def set_budget(self):
        reading = self.snapshot.active
        key = f"{self.source}/budget"
        value = self.settings.value(key, 0, int) or (reading.budget if reading else DEFAULT_CODEX_BUDGET)
        budget, accepted = QInputDialog.getInt(self.orb, "设置性能预算", "Token 数", value, 1, 10_000_000, 1000)
        if accepted:
            self.save_budget(budget)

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

    def trigger_compact(self):
        if self.compact_future or self.compact_target:
            return
        reading = self.snapshot.active
        if not reading:
            self.show_compact_notice("还没有可压缩的本地会话。")
            return
        if sys.platform != "win32":
            self.show_compact_notice("请用 Mac 原生版双击压缩当前会话。")
            return

        self.compact_target = self.source, reading.thread_id, reading.compaction_count
        self.compact_deadline = monotonic() + 90
        self.orb.feedback = "清理中"
        self.compact_notice = "正在打开客户端的 /compact 命令。"
        unique_title = sum(item.title == reading.title for item in self.snapshot.sessions) == 1
        self.compact_future = self.executor.submit(run_compact, self.source, reading, unique_title)
        self.render()

    def show_compact_notice(self, message):
        self.compact_notice = message
        self.render()
        if not self.panel.isVisible():
            self.toggle_panel()

    def poll_compaction(self):
        if self.compact_future and self.compact_future.done():
            task, self.compact_future = self.compact_future, None
            try:
                error = task.result()
            except Exception:
                error = "桌面客户端未响应压缩请求。"
            if error:
                self.compact_target = None
                self.orb.feedback = ""
                self.show_compact_notice(error)
                return
            self.compact_notice = "已触发 /compact，等待客户端写入压缩记录。"
            self.deadline = 0

        if self.compact_target and not self.compact_future:
            source, thread_id, old_count = self.compact_target
            done = source == self.source and any(
                item.thread_id == thread_id and item.compaction_count > old_count for item in self.snapshot.sessions
            )
            expired = monotonic() >= self.compact_deadline
            if done or expired:
                self.compact_target = None
                self.orb.feedback = "已清理!" if done else ""
                if done:
                    self.compact_notice = "已读到这条会话的压缩记录。"
                    self.render()
                    QTimer.singleShot(2500, self.clear_feedback)
                else:
                    self.show_compact_notice("暂时没有读到压缩记录，请查看客户端会话状态。")

    def clear_feedback(self):
        if not self.compact_target:
            self.orb.feedback = ""

    def close(self):
        self.timer.stop()
        if self.tray:
            self.tray.hide()
        self.executor.shutdown(wait=False, cancel_futures=True)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--source", choices=SOURCES, help="override the initial monitoring source")
    parser.add_argument("--smoke-test", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.smoke_test and not (METER / "settings.json").is_file():
        return 1
    if args.smoke_test and sys.platform == "win32":
        import uiautomation
        with uiautomation.UIAutomationInitializerInThread():
            if not uiautomation.GetRootControl():
                return 1
    app = QApplication([sys.argv[0]])
    app.setApplicationName("ContextWatchingBall")
    app.setOrganizationName("ContextWatchingBall")
    app.setQuitOnLastWindowClosed(False)
    controller = Controller(app, args.source, smoke_test=args.smoke_test)
    app.aboutToQuit.connect(controller.close)
    if args.smoke_test:
        controller.toggle_panel()
        QTimer.singleShot(300, app.quit)
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
