"""Qt port of context-orb/Sources/OrbView.swift."""

from math import pi, sin

from PySide6.QtCore import QPointF, QRectF, Qt, QTimer, Signal
from PySide6.QtGui import QColor, QFont, QLinearGradient, QPainter, QPainterPath, QPen, QRadialGradient
from PySide6.QtWidgets import QAbstractButton, QApplication

LEVELS = {
    "idle": ("#7385a1", "等待对话"),
    "peak": ("#21c45e", "满血区"),
    "warm": ("#f59e0a", "注意区"),
    "compact": ("#fa7317", "最佳压缩点"),
    "reset": ("#f04545", "高危降智区"),
}
WHITE = QColor("white")
WINDOW_BLUE = QColor("#4a91fa")


def faded(color, alpha):
    value = QColor(color)
    value.setAlphaF(alpha)
    return value


def tokens(number):
    if number is None:
        return "—"
    absolute = abs(number)
    if absolute >= 1_000_000:
        return f"{number / 1_000_000:.1f}M"
    if absolute >= 1_000:
        digits = 1 if absolute < 100_000 else 0
        return f"{number / 1_000:.{digits}f}k"
    return str(number)


def foreground_flags():
    return Qt.Tool | Qt.FramelessWindowHint | Qt.WindowStaysOnTopHint


def rounded(rect, radius):
    path = QPainterPath()
    path.addRoundedRect(rect, radius, radius)
    return path


def glass(top, bottom, top_color, bottom_color):
    gradient = QLinearGradient(QPointF(top), QPointF(bottom))
    gradient.setColorAt(0, top_color)
    gradient.setColorAt(1, bottom_color)
    return gradient


def draw_bar(painter, rect, fraction, color, ticks=False, track=None):
    radius = rect.height() / 2
    track_path = rounded(rect, radius)
    painter.fillPath(track_path, track if track is not None else faded(WHITE, 0.10))
    painter.save()
    painter.setClipPath(track_path)
    if fraction > 0.005:
        width = max(rect.height(), rect.width() * min(fraction, 1))
        fill = QRectF(rect.x(), rect.y(), width, rect.height())
        painter.fillPath(rounded(fill, radius), color)
    if ticks:
        painter.fillRect(QRectF(rect.x() + rect.width() * 0.50, rect.y(), 1.5, rect.height()), faded(WHITE, 0.45))
        painter.fillRect(QRectF(rect.x() + rect.width() * 0.80, rect.y(), 1.8, rect.height()), QColor("#fa7317"))
    painter.restore()


def font(size, weight=QFont.Normal):
    value = QApplication.font()
    value.setPixelSize(int(size + 0.5))
    value.setWeight(weight)
    return value


class Orb(QAbstractButton):
    wingToggled = Signal()
    doubleClicked = Signal()
    dragged = Signal(bool)

    def __init__(self, wing_expanded=True):
        super().__init__()
        self.setWindowFlags(foreground_flags())
        self.setAttribute(Qt.WA_TranslucentBackground)
        self.setAttribute(Qt.WA_MacAlwaysShowToolWindow)
        self.setWindowTitle("Context Orb")
        self.setAccessibleName("上下文悬浮球，点击查看详情")
        self.setCursor(Qt.PointingHandCursor)
        self.setMouseTracking(True)
        self.press_point = None
        self.dragging = False
        self.double_click = False
        self.toggle_hover = False
        self.wing_expanded = wing_expanded
        self.resize_wing()

        self.level = "idle"
        self.reading = None
        self.provider = "Codex"
        self.budget = 1
        self.locked = False
        self.fill = 0.08
        self.window_fill = 0.0
        self.phase = 0.0
        self.ripple = 1.0
        self.click_timer = QTimer(self)
        self.click_timer.setSingleShot(True)
        self.click_timer.timeout.connect(self.click)
        self.animation = QTimer(self)
        self.animation.setInterval(33)
        self.animation.timeout.connect(self.animate)

    def resize_wing(self):
        width, height = (376, 106) if self.wing_expanded else (88, 88)
        self.setFixedSize(width, height)

    def toggle_rect(self):
        if self.wing_expanded:
            return QRectF(self.width() - 30, self.height() - 26, 22, 18)
        return QRectF(self.width() - 18, self.height() / 2 - 10, 16, 20)

    def showEvent(self, event):
        self.animation.start()
        super().showEvent(event)

    def hideEvent(self, event):
        self.animation.stop()
        super().hideEvent(event)

    def animate(self):
        self.phase = (self.phase + 0.09) % (200 * pi)
        self.ripple = min(1, self.ripple + 0.055)
        use = self.reading.used if self.reading else None
        capacity = self.reading.window if self.reading else None
        budget_fraction = min(1.0, use / self.budget) if use is not None else 0.08
        window_fraction = min(1.0, use / capacity) if use is not None and capacity else 0
        self.fill += (budget_fraction - self.fill) * 0.14
        self.window_fill += (window_fraction - self.window_fill) * 0.16
        self.update()

    def mousePressEvent(self, event):
        if event.button() == Qt.LeftButton:
            self.press_point = event.globalPosition().toPoint()
            self.origin = self.pos()
            self.dragging = False
            event.accept()

    def mouseMoveEvent(self, event):
        self.toggle_hover = self.toggle_rect().contains(event.position())
        if self.press_point is not None:
            delta = event.globalPosition().toPoint() - self.press_point
            if delta.manhattanLength() >= QApplication.startDragDistance():
                self.dragging = True
            if self.dragging:
                self.move(self.origin + delta)
                self.dragged.emit(False)

    def mouseDoubleClickEvent(self, event):
        if event.button() == Qt.LeftButton:
            self.click_timer.stop()
            self.double_click = True
            self.ripple = 0
            self.doubleClicked.emit()

    def mouseReleaseEvent(self, event):
        if event.button() != Qt.LeftButton:
            return
        self.press_point = None
        if self.dragging:
            self.dragging = False
            self.dragged.emit(True)
        elif self.double_click:
            self.double_click = False
        elif self.toggle_rect().contains(event.position()):
            self.wingToggled.emit()
        elif self.rect().contains(event.position().toPoint()):
            self.ripple = 0
            self.click_timer.start(QApplication.doubleClickInterval())

    def paintEvent(self, event):
        painter = QPainter(self)
        painter.setRenderHint(QPainter.Antialiasing)
        accent = QColor(LEVELS[self.level][0])
        hover = self.underMouse()
        center = QPointF(44, self.height() / 2)
        if self.wing_expanded:
            self.draw_wing(painter, accent, hover)
        radius = (34 if self.wing_expanded else 32) + int(hover)
        self.draw_ball(painter, center, radius, accent, hover)
        if self.wing_expanded or hover:
            self.draw_toggle(painter)

    def draw_wing(self, painter, accent, hover):
        rect = QRectF(44, 7, self.width() - 50, self.height() - 14)
        panel = rounded(rect, 15)
        painter.fillPath(rounded(rect.adjusted(-1, 1, 1, 3), 16), QColor(0, 0, 0, 65))
        painter.fillPath(panel, glass(rect.topLeft(), rect.bottomLeft(), QColor(29, 33, 40, 244), QColor(17, 19, 24, 245)))
        painter.strokePath(panel, QPen(faded(accent if hover else WHITE, 0.42 if hover else 0.13)))

        active = self.reading
        follow = "已锁定" if self.locked else "活跃跟随"
        painter.setFont(font(9))
        painter.setPen(faded(WHITE, 0.52))
        provider_width = painter.fontMetrics().horizontalAdvance(self.provider)
        painter.drawText(QRectF(88, 83, provider_width, 15), Qt.AlignVCenter, self.provider)
        if not active or active.used is None:
            painter.setFont(font(12, QFont.Medium))
            painter.setPen(faded(WHITE, 0.70))
            painter.drawText(QRectF(88, 39, 264, 26), Qt.AlignVCenter, "等待对话数据…")
            return

        used, left, right = active.used, 88, self.width() - 18
        prefix = "~" if active.compaction == "estimated" else ""
        hero = f"{prefix}{tokens(used)}"
        painter.setFont(font(16.5, QFont.Bold))
        painter.setPen(WHITE)
        painter.drawText(QPointF(left, 29), hero)
        x = left + painter.fontMetrics().horizontalAdvance(hero)
        painter.setFont(font(10.5))
        painter.setPen(faded(WHITE, 0.62))
        denom = f" / {tokens(self.budget)} 性能上限"
        painter.drawText(QPointF(x, 28), denom)
        x += painter.fontMetrics().horizontalAdvance(denom) + 5
        badge = LEVELS[self.level][1]
        painter.setFont(font(10, QFont.DemiBold))
        badge_width = painter.fontMetrics().horizontalAdvance(badge) + 14
        badge_rect = QRectF(right - badge_width, 13, badge_width, 18)
        badge_path = rounded(badge_rect, 9)
        painter.fillPath(badge_path, faded(accent, 0.14))
        painter.strokePath(badge_path, QPen(faded(accent, 0.82)))
        painter.setPen(accent)
        painter.drawText(badge_rect, Qt.AlignCenter, badge)
        if len(active.series) > 1:
            delta = active.series[-1] - active.series[-2]
            if delta:
                delta_text = ("+" if delta > 0 else "") + tokens(delta)
                painter.setFont(font(9.5, QFont.DemiBold))
                width = painter.fontMetrics().horizontalAdvance(delta_text) + 8
                if x + width + 6 < badge_rect.left():
                    chip = QRectF(x, 14.5, width, 15)
                    delta_color = QColor(LEVELS["warm" if delta > 0 else "peak"][0])
                    painter.fillPath(rounded(chip, 4), faded(delta_color, 0.17))
                    painter.setPen(delta_color)
                    painter.drawText(chip, Qt.AlignCenter, delta_text)

        painter.setFont(font(9.5))
        painter.setPen(faded(WHITE, 0.70))
        painter.drawText(QPointF(left, 46), "性能水位（防降智标尺）")
        painter.setPen(faded(WHITE, 0.88))
        painter.drawText(QRectF(left, 35, right - left, 15), Qt.AlignRight | Qt.AlignVCenter, f"{prefix}{used / self.budget:.0%}")
        draw_bar(painter, QRectF(left, 51.5, right - left, 7.5), self.fill, accent, ticks=True)
        painter.setPen(faded(WHITE, 0.60))
        limit = f"{tokens(active.window)} 上限" if active.window else "窗口未知"
        painter.drawText(QPointF(left, 72), f"硬窗口占比（{limit}）")
        percentage = f"{prefix}{used / active.window:.1%}" if active.window else "—"
        painter.setPen(faded(WHITE, 0.88))
        painter.drawText(QRectF(left, 62, right - left, 15), Qt.AlignRight | Qt.AlignVCenter, percentage)
        draw_bar(painter, QRectF(left, 77.5, right - left, 4.5), self.window_fill, WINDOW_BLUE)

        painter.setFont(font(8.8, QFont.Medium))
        painter.setPen(faded(WHITE, 0.45))
        mode_width = painter.fontMetrics().horizontalAdvance(follow)
        mode_x = self.toggle_rect().left() - mode_width - 6
        painter.drawText(QRectF(mode_x, 83, mode_width + 1, 15), Qt.AlignVCenter, follow)
        title_x = left + provider_width + 5
        title = ("[btw] " if active.side_question else "") + active.title
        title = painter.fontMetrics().elidedText(title, Qt.ElideRight, max(1, int(mode_x - title_x - 5)))
        painter.setPen(faded(WHITE, 0.52))
        painter.drawText(QRectF(title_x, 83, mode_x - title_x, 15), Qt.AlignVCenter, title)

    def draw_toggle(self, painter):
        rect = self.toggle_rect()
        path = rounded(rect, 5)
        painter.fillPath(path, faded(WHITE, 0.18 if self.toggle_hover else 0.07))
        painter.setFont(font(11, QFont.DemiBold))
        painter.setPen(faded(WHITE, 0.95 if self.toggle_hover else 0.65))
        painter.drawText(rect, Qt.AlignCenter, "‹" if self.wing_expanded else "›")

    def draw_ball(self, painter, center, radius, accent, hover):
        rect = QRectF(center.x() - radius, center.y() - radius, radius * 2, radius * 2)
        painter.setBrush(Qt.NoBrush)
        if self.ripple < 1:
            halo = radius + self.ripple * 12
            painter.setPen(QPen(faded(accent, (1 - self.ripple) * 0.72), 2.4 * (1 - self.ripple * 0.5)))
            painter.drawEllipse(center, halo, halo)
        if self.level in ("compact", "reset"):
            breath = (sin(self.phase * 0.83) + 1) / 2
            halo = radius + 2.5 + breath * 4.2
            strength = 0.42 if self.level == "reset" else 0.28
            painter.setPen(QPen(faded(accent, strength * (1 - breath * 0.45)), 2.2))
            painter.drawEllipse(center, halo, halo)

        painter.setPen(Qt.NoPen)
        painter.setBrush(QColor(0, 0, 0, 65))
        painter.drawEllipse(rect.adjusted(-1, 1, 1, 3))
        clip = QPainterPath()
        clip.addEllipse(rect)
        glow = QRadialGradient(center, radius * 1.1, center + QPointF(-10, -12))
        glow.setColorAt(0, QColor(36, 41, 56, 245))
        glow.setColorAt(1, QColor(15, 18, 28, 250))
        painter.fillPath(clip, glow)
        painter.save()
        painter.setClipPath(clip)
        water = rect.bottom() - rect.height() * min(0.96, max(0.08, self.fill))
        self.draw_wave(painter, rect, water - 1.5, 3.4, 0.11, -self.phase * 0.72 + 1.6,
                       faded(accent, 0.42), faded(accent, 0.24))
        self.draw_wave(painter, rect, water, 4.0, 0.095, self.phase,
                       faded(accent, 0.86), faded(accent.darker(154), 0.92))
        gloss = QRectF(rect.x() + 8, center.y() - 6 - rect.height() * 0.40, rect.width() - 16, rect.height() * 0.40)
        highlight = QPainterPath()
        highlight.addEllipse(gloss)
        painter.fillPath(highlight, glass(gloss.topLeft(), gloss.bottomLeft(), faded(WHITE, 0.24), faded(WHITE, 0)))
        painter.restore()

        painter.setBrush(Qt.NoBrush)
        painter.setPen(QPen(faded(accent, 0.94 if hover else 0.72), 2.0 if hover else 1.6))
        painter.drawEllipse(rect.adjusted(0.8, 0.8, -0.8, -0.8))
        reading = self.reading
        used = reading.used if reading else None
        prefix = "~" if reading and reading.compaction == "estimated" else ""
        primary = f"{prefix}{used / self.budget:.0%}" if used is not None else "--"
        secondary = f"{prefix}{tokens(used)}" if used is not None else "空闲"
        self.draw_ball_text(painter, center, primary, secondary)
        if not self.wing_expanded:
            painter.setFont(font(7.5, QFont.Medium))
            painter.setPen(faded(WHITE, 0.72))
            painter.drawText(QRectF(center.x() - 24, center.y() + 19, 48, 10), Qt.AlignCenter, self.provider)

    @staticmethod
    def draw_wave(painter, rect, water, amplitude, wavelength, phase, top, bottom):
        path = QPainterPath(QPointF(rect.left() - 1, rect.bottom()))
        for step in range(0, int(rect.width()) + 3, 2):
            path.lineTo(rect.left() + step, water - sin(step * wavelength + phase) * amplitude)
        path.lineTo(rect.right() + 2, rect.bottom())
        path.closeSubpath()
        fill = glass(QPointF(rect.left(), water - amplitude - 4), rect.bottomLeft(), top, bottom)
        painter.fillPath(path, fill)

    @staticmethod
    def draw_ball_text(painter, center, primary, secondary):
        for text, y, size, weight, opacity in (
            (primary, -21, 15.5 if len(primary) <= 4 else 11.5, QFont.Bold, 1.0),
            (secondary, 2, 9.5, QFont.DemiBold, 0.88),
        ):
            rect = QRectF(center.x() - 30, center.y() + y, 60, 21)
            painter.setFont(font(size, weight))
            painter.setPen(QColor(0, 0, 0, 175))
            painter.drawText(rect.translated(0, 1), Qt.AlignCenter, text)
            painter.setPen(faded(WHITE, opacity))
            painter.drawText(rect, Qt.AlignCenter, text)
