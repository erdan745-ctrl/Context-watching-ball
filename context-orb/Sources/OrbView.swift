import AppKit
import Foundation

enum OrbFeedbackState {
    case normal
    case compacting(String)
    case cleaned(String)
    case info(String, NSColor)
}

final class OrbView: NSView {
    static let expandedSize = NSSize(width: 376, height: 106)
    static let collapsedSize = NSSize(width: 88, height: 88)

    var onSingleClick: (() -> Void)?
    var onDoubleClick: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?
    var onToggleWing: (() -> Void)?
    var onDragFinished: ((NSPoint) -> Void)?
    var sourceLabel: String?

    var wingExpanded: Bool = true {
        didSet { needsDisplay = true }
    }

    #if ORB_SKIN_EXPORT
    private var renderingSkin = false

    func renderSkin(level: ContextLevel, fill: CGFloat, phase: CGFloat) {
        renderingSkin = true
        animTimer?.invalidate()
        wingExpanded = false
        self.level = level
        displayFill = fill
        wavePhase = phase
        pulsePhase = phase * 0.83
    }
    #endif

    private var activeTelemetry: ConversationTelemetry?
    private var followSource: FollowSource = .recentFallback

    private var targetFill: CGFloat = 0.08
    private var displayFill: CGFloat = 0.08
    private var targetWinFill: CGFloat = 0.0
    private var displayWinFill: CGFloat = 0.0

    private var level: ContextLevel = .idle
    private var percentText: String = "--"
    private var tokenText: String = "待机"
    private var feedbackState: OrbFeedbackState = .normal

    private var wavePhase: CGFloat = 0
    private var spinAngle: CGFloat = 0
    private var pulsePhase: CGFloat = 0
    private var rippleProgress: CGFloat = 1.0
    private var isHovered: Bool = false
    private var isToggleHovered: Bool = false

    private var animTimer: Timer?
    private var pendingSingleClick: DispatchWorkItem?
    private var dragStartScreen: NSPoint = .zero
    private var windowStartOrigin: NSPoint = .zero
    private var didDrag: Bool = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        setupTracking()
        startAnimation()
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        animTimer?.invalidate()
    }

    private func setupTracking() {
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
    }

    private func startAnimation() {
        animTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let speed: CGFloat
            if case .compacting = self.feedbackState {
                speed = 0.24
                self.spinAngle += 0.22
            } else {
                speed = 0.09
            }
            self.wavePhase += speed
            if self.wavePhase > .pi * 200 { self.wavePhase = 0 }
            self.pulsePhase += 0.075
            if self.pulsePhase > .pi * 200 { self.pulsePhase = 0 }

            self.displayFill += (self.targetFill - self.displayFill) * 0.14
            self.displayWinFill += (self.targetWinFill - self.displayWinFill) * 0.16

            if self.rippleProgress < 1.0 {
                self.rippleProgress = min(1.0, self.rippleProgress + 0.055)
            }
            self.needsDisplay = true
        }
        RunLoop.main.add(animTimer!, forMode: .common)
    }

    func update(snapshot: TelemetrySnapshot) {
        self.followSource = snapshot.followSource
        self.activeTelemetry = snapshot.active
        guard let active = snapshot.active, active.level != .idle else {
            level = .idle
            targetFill = 0.08
            targetWinFill = 0.0
            percentText = "--"
            tokenText = "空闲"
            return
        }
        level = active.level
        let pct = max(0.0, active.budgetRatio * 100.0)
        targetFill = CGFloat(min(1.0, max(0.06, active.budgetRatio)))
        targetWinFill = CGFloat(min(1.0, max(0.0, active.windowRatio)))
        let prefix = active.isEstimatedPostCompact ? "~" : ""
        percentText = "\(prefix)\(Int(round(pct)))%"
        tokenText = "\(prefix)\(fmtTokens(active.usedTokens))"
    }

    func setFeedback(_ state: OrbFeedbackState, triggerRipple: Bool = false) {
        feedbackState = state
        if triggerRipple {
            rippleProgress = 0.0
        }
        needsDisplay = true
    }

    var orbAnchorRect: NSRect {
        let c = orbCenter
        let r: CGFloat = 35
        return NSRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)
    }

    private var orbCenter: CGPoint {
        if wingExpanded {
            return CGPoint(x: 44, y: bounds.midY)
        }
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }

    private var toggleButtonRect: CGRect {
        if wingExpanded {
            return CGRect(x: bounds.maxX - 30, y: 8, width: 22, height: 18)
        }
        return CGRect(x: bounds.maxX - 18, y: bounds.midY - 10, width: 16, height: 20)
    }

    private func accentColor() -> NSColor {
        switch feedbackState {
        case .compacting:
            return NSColor(calibratedRed: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
        case .cleaned:
            return NSColor(calibratedRed: 0.13, green: 0.77, blue: 0.37, alpha: 1.0)
        case .info(_, let col):
            return col
        case .normal:
            switch level {
            case .reset:
                return NSColor(calibratedRed: 0.94, green: 0.27, blue: 0.27, alpha: 1.0)
            case .compact:
                return NSColor(calibratedRed: 0.98, green: 0.45, blue: 0.09, alpha: 1.0)
            case .warm:
                return NSColor(calibratedRed: 0.96, green: 0.62, blue: 0.04, alpha: 1.0)
            case .peak:
                return NSColor(calibratedRed: 0.13, green: 0.77, blue: 0.37, alpha: 1.0)
            case .idle:
                return NSColor(calibratedRed: 0.45, green: 0.52, blue: 0.63, alpha: 1.0)
            }
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)

        let accent = accentColor()
        let center = orbCenter
        var radius: CGFloat = wingExpanded ? (isHovered ? 35.0 : 34.0) : (isHovered ? 33.5 : 32.0)
        #if ORB_SKIN_EXPORT
        if renderingSkin { radius = 34.0 }
        #endif

        // 1. Draw the right glass wing FIRST so the circular orb overlaps seamlessly on top of its left edge
        if wingExpanded {
            drawRightWing(in: ctx, accent: accent)
        }

        // 2. Draw the circular liquid-wave 360 orb
        drawOrb(in: ctx, center: center, radius: radius, accent: accent)

        // 3. Tiny subtle expand arrow when collapsed & hovered
        if !wingExpanded && isHovered {
            drawCollapsedExpandPill(in: ctx)
        }
    }

    private func drawRightWing(in ctx: CGContext, accent: NSColor) {
        let wingRect = CGRect(x: 44, y: 7, width: bounds.width - 50, height: bounds.height - 14)
        let wingPath = NSBezierPath(roundedRect: wingRect, xRadius: 15, yRadius: 15)

        // Soft ambient drop shadow
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -3),
            blur: 10,
            color: NSColor.black.withAlphaComponent(0.42).cgColor
        )
        NSColor(calibratedRed: 0.075, green: 0.085, blue: 0.105, alpha: 0.94).setFill()
        wingPath.fill()
        ctx.restoreGState()

        // Subtle glass gradient fill inside wing
        ctx.saveGState()
        wingPath.addClip()
        let gradColors = [
            NSColor(calibratedRed: 0.115, green: 0.128, blue: 0.155, alpha: 0.95).cgColor,
            NSColor(calibratedRed: 0.068, green: 0.075, blue: 0.095, alpha: 0.96).cgColor,
        ] as CFArray
        if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gradColors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                g,
                start: CGPoint(x: wingRect.midX, y: wingRect.maxY),
                end: CGPoint(x: wingRect.midX, y: wingRect.minY),
                options: []
            )
        }
        ctx.restoreGState()

        // Crisp 1px border (subtly tinted with accent on hover)
        let borderColor = isHovered
            ? accent.withAlphaComponent(0.42)
            : NSColor.white.withAlphaComponent(0.13)
        borderColor.setStroke()
        wingPath.lineWidth = 1.0
        wingPath.stroke()

        // Content layout inside right wing
        let leftX: CGFloat = 88
        let rightX: CGFloat = wingRect.maxX - 12
        let contentW = rightX - leftX

        guard let active = activeTelemetry, active.level != .idle else {
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: 12, weight: .medium),
                .foregroundColor: NSColor.white.withAlphaComponent(0.70),
            ]
            ("等待 \(sourceLabel ?? "Antigravity") 对话数据…" as NSString).draw(at: NSPoint(x: leftX, y: 46), withAttributes: attrs)
            drawCollapseChevron(in: ctx)
            return
        }

        let prefix = active.isEstimatedPostCompact ? "~" : ""

        // --- Row 1: Hero "138k / 200k 性能上限 [+1.0k]" + Right Status Pill "[注意区]" ---
        let heroText = "\(prefix)\(fmtTokens(active.usedTokens))"
        let heroAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 16.5, weight: .bold),
            .foregroundColor: NSColor.white,
        ]
        let heroSize = (heroText as NSString).size(withAttributes: heroAttrs)
        (heroText as NSString).draw(at: NSPoint(x: leftX, y: 74), withAttributes: heroAttrs)

        let denomText = " / \(fmtTokens(active.peakBudgetTokens)) 性能上限"
        let denomAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.62),
        ]
        let denomX = leftX + heroSize.width
        let denomSize = (denomText as NSString).size(withAttributes: denomAttrs)
        (denomText as NSString).draw(at: NSPoint(x: denomX, y: 76), withAttributes: denomAttrs)

        // Status badge pill on the right
        let badgeText = active.levelLabel
        let badgeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
            .foregroundColor: accent,
        ]
        let badgeTextSize = (badgeText as NSString).size(withAttributes: badgeAttrs)
        let badgeW = badgeTextSize.width + 14
        let badgeH: CGFloat = 18
        let badgeRect = CGRect(x: rightX - badgeW, y: 75, width: badgeW, height: badgeH)
        let badgePath = NSBezierPath(roundedRect: badgeRect, xRadius: badgeH / 2, yRadius: badgeH / 2)
        accent.withAlphaComponent(0.14).setFill()
        badgePath.fill()
        accent.withAlphaComponent(0.82).setStroke()
        badgePath.lineWidth = 1.0
        badgePath.stroke()
        (badgeText as NSString).draw(
            at: NSPoint(x: badgeRect.minX + 7, y: badgeRect.minY + (badgeH - badgeTextSize.height) / 2),
            withAttributes: badgeAttrs
        )

        // Delta pill ("+1.0k" / "-167k") if there is space before the status badge
        if active.deltaTokens != 0 {
            let isNeg = active.deltaTokens < 0
            let deltaStr = isNeg ? fmtTokens(active.deltaTokens) : "+\(fmtTokens(active.deltaTokens))"
            let deltaCol = isNeg
                ? NSColor(calibratedRed: 0.13, green: 0.77, blue: 0.37, alpha: 1.0)
                : NSColor(calibratedRed: 0.96, green: 0.62, blue: 0.04, alpha: 1.0)
            let deltaAttrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 9.5, weight: .semibold),
                .foregroundColor: deltaCol,
            ]
            let dSize = (deltaStr as NSString).size(withAttributes: deltaAttrs)
            let dX = denomX + denomSize.width + 5
            let dW = dSize.width + 8
            if dX + dW + 6 < badgeRect.minX {
                let dRect = CGRect(x: dX, y: 76, width: dW, height: 15.5)
                let dPath = NSBezierPath(roundedRect: dRect, xRadius: 4, yRadius: 4)
                deltaCol.withAlphaComponent(0.17).setFill()
                dPath.fill()
                (deltaStr as NSString).draw(
                    at: NSPoint(x: dRect.minX + 4, y: dRect.minY + (dRect.height - dSize.height) / 2),
                    withAttributes: deltaAttrs
                )
            }
        }

        // --- Row 2: "性能水位（防降智标尺）" + "69%" + Thick Bar with 50% & 80% ticks ---
        let labelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.70),
        ]
        let pctAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.88),
        ]
        ("性能水位（防降智标尺）" as NSString).draw(at: NSPoint(x: leftX, y: 58), withAttributes: labelAttrs)
        let budgetPctStr = "\(prefix)\(Int(round(active.budgetRatio * 100)))%"
        let bpSize = (budgetPctStr as NSString).size(withAttributes: pctAttrs)
        (budgetPctStr as NSString).draw(at: NSPoint(x: rightX - bpSize.width, y: 58), withAttributes: pctAttrs)

        let bar1Rect = CGRect(x: leftX, y: 47, width: contentW, height: 7.5)
        drawProgressBar(
            in: ctx,
            rect: bar1Rect,
            fraction: displayFill,
            fillColor: accent,
            showTicks: true
        )

        // --- Row 3: "硬窗口占比（1M 上限）" + "13.8%" + Thin Blue Bar ---
        let subLabelAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.5, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.60),
        ]
        let winLabel = active.windowTokens > 0
            ? "硬窗口占比（\(fmtTokens(active.windowTokens)) 上限）" : "硬窗口占比（窗口未知）"
        (winLabel as NSString).draw(at: NSPoint(x: leftX, y: 32), withAttributes: subLabelAttrs)
        let winPctStr = active.windowTokens > 0
            ? String(format: "%@%.1f%%", prefix, active.windowRatio * 100.0) : "—"
        let wpSize = (winPctStr as NSString).size(withAttributes: pctAttrs)
        (winPctStr as NSString).draw(at: NSPoint(x: rightX - wpSize.width, y: 32), withAttributes: pctAttrs)

        let bar2Rect = CGRect(x: leftX, y: 24, width: contentW, height: 4.5)
        let infoBlue = NSColor(calibratedRed: 0.29, green: 0.57, blue: 0.98, alpha: 1.0)
        drawProgressBar(
            in: ctx,
            rect: bar2Rect,
            fraction: displayWinFill,
            fillColor: infoBlue,
            showTicks: false
        )

        // --- Row 4: Micro session & follow indicator + collapse chevron ---
        let tag = sourceLabel.map { active.isSideQuestion ? "\($0) [btw]" : $0 }
            ?? (active.isSideQuestion ? "[btw]" : "[主]")
        let tagCol = active.isSideQuestion
            ? NSColor(calibratedRed: 0.48, green: 0.78, blue: 0.98, alpha: 0.92)
            : NSColor.white.withAlphaComponent(0.55)
        let tagAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 8.8, weight: .semibold),
            .foregroundColor: tagCol,
        ]
        let tagSize = (tag as NSString).size(withAttributes: tagAttrs)
        (tag as NSString).draw(at: NSPoint(x: leftX, y: 10.5), withAttributes: tagAttrs)

        let modeText = followSource.rawValue
        let modeAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 8.8, weight: .medium),
            .foregroundColor: followSource == .windowSync
                ? NSColor(calibratedRed: 0.35, green: 0.85, blue: 0.58, alpha: 0.88)
                : NSColor.white.withAlphaComponent(0.45),
        ]
        let modeSize = (modeText as NSString).size(withAttributes: modeAttrs)
        let modeX = toggleButtonRect.minX - modeSize.width - 6
        (modeText as NSString).draw(at: NSPoint(x: modeX, y: 10.5), withAttributes: modeAttrs)

        let titleX = leftX + tagSize.width + 4
        let availTitleW = max(30, modeX - titleX - 6)
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 9.0, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.52),
        ]
        let titleRect = CGRect(x: titleX, y: 10, width: availTitleW, height: 13)
        let para = NSMutableParagraphStyle()
        para.lineBreakMode = .byTruncatingTail
        var truncAttrs = titleAttrs
        truncAttrs[.paragraphStyle] = para
        (active.title as NSString).draw(in: titleRect, withAttributes: truncAttrs)

        drawCollapseChevron(in: ctx)
    }

    private func drawProgressBar(
        in ctx: CGContext,
        rect: CGRect,
        fraction: CGFloat,
        fillColor: NSColor,
        showTicks: Bool
    ) {
        let r = rect.height / 2
        let trackPath = NSBezierPath(roundedRect: rect, xRadius: r, yRadius: r)
        NSColor.white.withAlphaComponent(0.10).setFill()
        trackPath.fill()

        ctx.saveGState()
        trackPath.addClip()
        let clamped = min(1.0, max(0.0, fraction))
        if clamped > 0.005 {
            let fillW = max(rect.height, rect.width * clamped)
            let fillRect = CGRect(x: rect.minX, y: rect.minY, width: fillW, height: rect.height)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: r, yRadius: r)
            fillColor.setFill()
            fillPath.fill()
        }
        if showTicks {
            ctx.setFillColor(NSColor.white.withAlphaComponent(0.45).cgColor)
            ctx.fill(CGRect(x: rect.minX + rect.width * 0.50, y: rect.minY, width: 1.5, height: rect.height))
            ctx.setFillColor(NSColor(calibratedRed: 0.98, green: 0.45, blue: 0.09, alpha: 0.95).cgColor)
            ctx.fill(CGRect(x: rect.minX + rect.width * 0.80, y: rect.minY, width: 1.8, height: rect.height))
        }
        ctx.restoreGState()
    }

    private func drawCollapseChevron(in ctx: CGContext) {
        let r = toggleButtonRect
        let pill = NSBezierPath(roundedRect: r, xRadius: 5, yRadius: 5)
        (isToggleHovered ? NSColor.white.withAlphaComponent(0.18) : NSColor.white.withAlphaComponent(0.07)).setFill()
        pill.fill()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(isToggleHovered ? 0.95 : 0.62),
        ]
        let s = "‹" as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2 + 0.5), withAttributes: attrs)
    }

    private func drawCollapsedExpandPill(in ctx: CGContext) {
        let r = toggleButtonRect
        let pill = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        NSColor(calibratedRed: 0.10, green: 0.12, blue: 0.16, alpha: 0.92).setFill()
        pill.fill()
        NSColor.white.withAlphaComponent(isToggleHovered ? 0.55 : 0.22).setStroke()
        pill.lineWidth = 1
        pill.stroke()
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11, weight: .bold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.9),
        ]
        let s = "›" as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: r.midX - sz.width / 2, y: r.midY - sz.height / 2 + 0.5), withAttributes: attrs)
    }

    private func drawOrb(in ctx: CGContext, center: CGPoint, radius: CGFloat, accent: NSColor) {
        let orbRect = CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2)

        // 1. Expanding click/compact ripple ring
        if rippleProgress < 1.0 {
            let r = radius + rippleProgress * 12.0
            let alpha = (1.0 - rippleProgress) * 0.72
            ctx.saveGState()
            ctx.setStrokeColor(accent.withAlphaComponent(alpha).cgColor)
            ctx.setLineWidth(2.4 * (1.0 - rippleProgress * 0.5))
            ctx.addArc(center: center, radius: r, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 2. Breathing warning halo when >= 80% or compacting
        let isCompacting: Bool = { if case .compacting = feedbackState { return true }; return false }()
        if level == .compact || level == .reset || isCompacting {
            let breath = (sin(pulsePhase) + 1.0) * 0.5
            let haloRadius = radius + 2.5 + breath * 4.2
            let haloAlpha: CGFloat = (level == .reset ? 0.42 : 0.28) * (1.0 - breath * 0.45)
            ctx.saveGState()
            ctx.setStrokeColor(accent.withAlphaComponent(haloAlpha).cgColor)
            ctx.setLineWidth(2.2)
            ctx.addArc(center: center, radius: haloRadius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 3. Soft drop shadow under orb
        ctx.saveGState()
        ctx.setShadow(
            offset: CGSize(width: 0, height: -3),
            blur: 9,
            color: NSColor.black.withAlphaComponent(0.46).cgColor
        )
        ctx.setFillColor(NSColor(calibratedRed: 0.08, green: 0.10, blue: 0.14, alpha: 0.94).cgColor)
        ctx.fillEllipse(in: orbRect)
        ctx.restoreGState()

        // 4. Clip to circle for liquid wave & glass highlights
        ctx.saveGState()
        ctx.addEllipse(in: orbRect)
        ctx.clip()

        let bgColors = [
            NSColor(calibratedRed: 0.14, green: 0.16, blue: 0.22, alpha: 0.96).cgColor,
            NSColor(calibratedRed: 0.06, green: 0.07, blue: 0.11, alpha: 0.98).cgColor,
        ] as CFArray
        if let bgGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: bgColors, locations: [0, 1]) {
            ctx.drawRadialGradient(
                bgGrad,
                startCenter: CGPoint(x: center.x - 10, y: center.y + 12),
                startRadius: 2,
                endCenter: center,
                endRadius: radius * 1.1,
                options: []
            )
        }

        // Dual-layer animated sine waves
        let waterY = orbRect.minY + orbRect.height * min(0.96, max(0.08, displayFill))
        drawWave(
            in: ctx,
            rect: orbRect,
            waterY: waterY + 1.5,
            amplitude: 3.4,
            wavelength: 0.11,
            phase: -wavePhase * 0.72 + 1.6,
            topColor: accent.withAlphaComponent(0.42),
            bottomColor: accent.withAlphaComponent(0.24)
        )
        drawWave(
            in: ctx,
            rect: orbRect,
            waterY: waterY,
            amplitude: 4.0,
            wavelength: 0.095,
            phase: wavePhase,
            topColor: accent.withAlphaComponent(0.86),
            bottomColor: accent.blended(withFraction: 0.35, of: .black)?.withAlphaComponent(0.92) ?? accent
        )

        // Subtle glass specular crescent
        let glossRect = CGRect(
            x: orbRect.minX + 8,
            y: orbRect.midY + 6,
            width: orbRect.width - 16,
            height: orbRect.height * 0.40
        )
        let glossColors = [
            NSColor.white.withAlphaComponent(0.24).cgColor,
            NSColor.white.withAlphaComponent(0.0).cgColor,
        ] as CFArray
        if let glossGrad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glossColors, locations: [0, 1]) {
            ctx.saveGState()
            ctx.addEllipse(in: glossRect)
            ctx.clip()
            ctx.drawLinearGradient(
                glossGrad,
                start: CGPoint(x: center.x, y: glossRect.maxY),
                end: CGPoint(x: center.x, y: glossRect.minY),
                options: []
            )
            ctx.restoreGState()
        }
        ctx.restoreGState()

        // 5. Crisp outer ring border
        ctx.saveGState()
        ctx.setStrokeColor(accent.withAlphaComponent(isHovered ? 0.94 : 0.72).cgColor)
        ctx.setLineWidth(isHovered ? 2.0 : 1.6)
        ctx.addEllipse(in: orbRect.insetBy(dx: 0.8, dy: 0.8))
        ctx.strokePath()
        ctx.restoreGState()

        // 6. Spinning sweep arc during active compaction
        if isCompacting {
            ctx.saveGState()
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(2.6)
            ctx.setLineCap(.round)
            ctx.addArc(
                center: center,
                radius: radius - 1.5,
                startAngle: spinAngle,
                endAngle: spinAngle + .pi * 0.85,
                clockwise: false
            )
            ctx.strokePath()
            ctx.restoreGState()
        }

        // 7. Center readout
        #if ORB_SKIN_EXPORT
        if renderingSkin { return }
        #endif
        drawCenterLabels(center: center)
    }

    private func drawWave(
        in ctx: CGContext,
        rect: CGRect,
        waterY: CGFloat,
        amplitude: CGFloat,
        wavelength: CGFloat,
        phase: CGFloat,
        topColor: NSColor,
        bottomColor: NSColor
    ) {
        let path = CGMutablePath()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        var x = rect.minX
        while x <= rect.maxX + 1 {
            let y = waterY + sin((x - rect.minX) * wavelength + phase) * amplitude
            path.addLine(to: CGPoint(x: x, y: y))
            x += 2.0
        }
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.closeSubpath()

        ctx.saveGState()
        ctx.addPath(path)
        ctx.clip()
        let colors = [topColor.cgColor, bottomColor.cgColor] as CFArray
        if let grad = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            ctx.drawLinearGradient(
                grad,
                start: CGPoint(x: rect.midX, y: min(rect.maxY, waterY + amplitude + 4)),
                end: CGPoint(x: rect.midX, y: rect.minY),
                options: []
            )
        }
        ctx.restoreGState()
    }

    private func drawCenterLabels(center: CGPoint) {
        let shadow = NSShadow()
        shadow.shadowColor = NSColor.black.withAlphaComponent(0.75)
        shadow.shadowOffset = NSSize(width: 0, height: -1)
        shadow.shadowBlurRadius = 3

        let primaryStr: String
        let secondaryStr: String

        switch feedbackState {
        case .compacting(let target):
            primaryStr = "清理中"
            secondaryStr = target
        case .cleaned(let target):
            primaryStr = "已清理!"
            secondaryStr = target
        case .info(let msg, _):
            primaryStr = msg
            secondaryStr = "点我查看"
        case .normal:
            primaryStr = percentText
            secondaryStr = tokenText
        }

        let primaryFontSize: CGFloat = primaryStr.count <= 4 ? 15.5 : 11.5
        let primaryAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: primaryFontSize, weight: .bold),
            .foregroundColor: NSColor.white,
            .shadow: shadow,
        ]
        let secondaryAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedSystemFont(ofSize: 9.5, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(0.88),
            .shadow: shadow,
        ]

        let pSize = (primaryStr as NSString).size(withAttributes: primaryAttrs)
        let sSize = (secondaryStr as NSString).size(withAttributes: secondaryAttrs)

        let pRect = CGRect(
            x: center.x - pSize.width / 2,
            y: center.y - 1.5,
            width: pSize.width,
            height: pSize.height
        )
        let sRect = CGRect(
            x: center.x - sSize.width / 2,
            y: center.y - sSize.height - 2.0,
            width: sSize.width,
            height: sSize.height
        )
        (primaryStr as NSString).draw(in: pRect, withAttributes: primaryAttrs)
        (secondaryStr as NSString).draw(in: sRect, withAttributes: secondaryAttrs)
    }

    // MARK: - Pointer & Drag Handling

    override func mouseEntered(with event: NSEvent) {
        isHovered = true
        updateToggleHover(event)
        needsDisplay = true
    }

    override func mouseMoved(with event: NSEvent) {
        updateToggleHover(event)
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
        isToggleHovered = false
        needsDisplay = true
    }

    private func updateToggleHover(_ event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        let inside = toggleButtonRect.insetBy(dx: -3, dy: -3).contains(pt)
        if inside != isToggleHovered {
            isToggleHovered = inside
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        dragStartScreen = NSEvent.mouseLocation
        windowStartOrigin = window?.frame.origin ?? .zero
        didDrag = false
    }

    override func mouseDragged(with event: NSEvent) {
        let cur = NSEvent.mouseLocation
        let dx = cur.x - dragStartScreen.x
        let dy = cur.y - dragStartScreen.y
        if !didDrag && hypot(dx, dy) > 4.0 {
            didDrag = true
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
        }
        guard didDrag, let win = window else { return }
        var newOrigin = NSPoint(x: windowStartOrigin.x + dx, y: windowStartOrigin.y + dy)
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(cur) }) ?? NSScreen.main {
            let vf = screen.visibleFrame
            newOrigin.x = max(vf.minX - 6, min(vf.maxX - win.frame.width + 6, newOrigin.x))
            newOrigin.y = max(vf.minY - 6, min(vf.maxY - win.frame.height + 6, newOrigin.y))
        }
        win.setFrameOrigin(newOrigin)
    }

    override func mouseUp(with event: NSEvent) {
        if didDrag {
            if let origin = window?.frame.origin {
                onDragFinished?(origin)
            }
            didDrag = false
            return
        }

        let localPt = convert(event.locationInWindow, from: nil)
        if toggleButtonRect.insetBy(dx: -4, dy: -4).contains(localPt) {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            onToggleWing?()
            return
        }

        if event.clickCount >= 2 {
            pendingSingleClick?.cancel()
            pendingSingleClick = nil
            if event.clickCount == 2 { onDoubleClick?() }
            return
        }

        pendingSingleClick?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.pendingSingleClick = nil
            self?.onSingleClick?()
        }
        pendingSingleClick = work
        DispatchQueue.main.asyncAfter(deadline: .now() + NSEvent.doubleClickInterval, execute: work)
    }

    override func rightMouseDown(with event: NSEvent) {
        pendingSingleClick?.cancel()
        pendingSingleClick = nil
    }

    override func rightMouseUp(with event: NSEvent) {
        onRightClick?(event)
    }
}
