import AppKit
import Foundation

final class PopoverViewController: NSViewController {
    var onTriggerCompact: (() -> Void)?
    var onSelectAutoFollow: (() -> Void)?
    var onSelectConversation: ((String) -> Void)?
    var onSelectBudget: ((String, Int) -> Void)?
    var onOpenAccessibility: (() -> Void)?
    var onToggleWing: (() -> Void)?
    var onQuit: (() -> Void)?
    var sourceLabel: String?

    private var snapshot: TelemetrySnapshot?
    private var statusMessage: String?
    private var diagLineText: String = ""

    private let stackView = NSStackView()
    private let headerTitle = NSTextField(labelWithString: "Context Orb")
    private let statusBadge = NSTextField(labelWithString: "待机")
    private let heroNumber = NSTextField(labelWithString: "--")
    private let heroSub = NSTextField(labelWithString: "")
    private let progressBar = GaugeBarView()
    private let metricsLine = NSTextField(labelWithString: "")
    private let diagLabel = NSTextField(labelWithString: "")
    private let recLabel = NSTextField(wrappingLabelWithString: "")
    private let bannerLabel = NSTextField(wrappingLabelWithString: "")
    private let bannerBtn = NSButton(title: "前往开启辅助功能权限", target: nil, action: nil)
    private let compactBtn = NSButton(title: "⚡ 立即触发 /compact（自动识别主/btw）", target: nil, action: nil)
    private let budgetRow = NSStackView()
    private let sessionsStack = FlippedStackView()

    private var currentProfileBucket = "1m"

    override func loadView() {
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 338, height: 430))
        self.view = root
        if let sourceLabel {
            headerTitle.stringValue = "Context Orb · \(sourceLabel)"
            compactBtn.title = "⚡ 立即压缩 \(sourceLabel) 会话"
        }

        stackView.orientation = .vertical
        stackView.alignment = .leading
        stackView.spacing = 9
        stackView.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 12, right: 14)
        stackView.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stackView)

        NSLayoutConstraint.activate([
            stackView.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stackView.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stackView.topAnchor.constraint(equalTo: root.topAnchor),
            stackView.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: 338),
        ])

        // 1. Header row
        let headerRow = NSStackView()
        headerRow.orientation = .horizontal
        headerRow.alignment = .centerY
        headerRow.distribution = .fill
        headerTitle.font = NSFont.systemFont(ofSize: 13.5, weight: .bold)
        statusBadge.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        statusBadge.alignment = .right
        let spacer = NSView()
        spacer.setContentHuggingPriority(.defaultLow, for: .horizontal)
        headerRow.addArrangedSubview(headerTitle)
        headerRow.addArrangedSubview(spacer)
        headerRow.addArrangedSubview(statusBadge)
        stackView.addArrangedSubview(headerRow)
        headerRow.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28).isActive = true

        // 2. Hero metric row
        let heroRow = NSStackView()
        heroRow.orientation = .horizontal
        heroRow.alignment = .firstBaseline
        heroRow.spacing = 6
        heroNumber.font = NSFont.monospacedDigitSystemFont(ofSize: 24, weight: .bold)
        heroSub.font = NSFont.systemFont(ofSize: 11.5)
        heroSub.textColor = .secondaryLabelColor
        heroRow.addArrangedSubview(heroNumber)
        heroRow.addArrangedSubview(heroSub)
        stackView.addArrangedSubview(heroRow)

        // 3. Progress gauge with 50% & 80% ticks
        progressBar.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(progressBar)
        NSLayoutConstraint.activate([
            progressBar.heightAnchor.constraint(equalToConstant: 10),
            progressBar.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28),
        ])

        // 4. Secondary metrics + live AX diagnostic line
        metricsLine.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        metricsLine.textColor = .secondaryLabelColor
        stackView.addArrangedSubview(metricsLine)

        diagLabel.font = NSFont.monospacedSystemFont(ofSize: 10, weight: .regular)
        diagLabel.textColor = .tertiaryLabelColor
        stackView.addArrangedSubview(diagLabel)

        // 5. Recommendation
        recLabel.font = NSFont.systemFont(ofSize: 11.5)
        recLabel.textColor = .secondaryLabelColor
        recLabel.maximumNumberOfLines = 2
        stackView.addArrangedSubview(recLabel)
        recLabel.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28).isActive = true

        // 6. Optional status/accessibility banner
        bannerLabel.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        bannerLabel.textColor = NSColor.systemOrange
        bannerLabel.isHidden = true
        stackView.addArrangedSubview(bannerLabel)
        bannerLabel.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28).isActive = true

        bannerBtn.bezelStyle = .rounded
        bannerBtn.controlSize = .small
        bannerBtn.target = self
        bannerBtn.action = #selector(openAccClicked)
        bannerBtn.isHidden = true
        stackView.addArrangedSubview(bannerBtn)

        // 7. Primary Compact Action Button
        compactBtn.bezelStyle = .rounded
        compactBtn.controlSize = .regular
        compactBtn.keyEquivalent = ""
        compactBtn.target = self
        compactBtn.action = #selector(compactClicked)
        stackView.addArrangedSubview(compactBtn)
        compactBtn.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28).isActive = true

        // 8. Budget quick preset row
        let budgetHeader = NSTextField(labelWithString: "性能上限阈值（80% 橙色压缩点）")
        budgetHeader.font = NSFont.systemFont(ofSize: 10.5, weight: .medium)
        budgetHeader.textColor = .tertiaryLabelColor
        stackView.addArrangedSubview(budgetHeader)

        budgetRow.orientation = .horizontal
        budgetRow.spacing = 6
        budgetRow.distribution = .fillEqually
        stackView.addArrangedSubview(budgetRow)
        budgetRow.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28).isActive = true

        // 9. Divider + Session switcher list
        let sep = NSBox()
        sep.boxType = .separator
        stackView.addArrangedSubview(sep)
        sep.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28).isActive = true

        let sessHeaderRow = NSStackView()
        sessHeaderRow.orientation = .horizontal
        let sessLabel = NSTextField(labelWithString: "切换监控会话")
        sessLabel.font = NSFont.systemFont(ofSize: 11, weight: .semibold)
        sessLabel.textColor = .secondaryLabelColor
        let autoBtn = NSButton(title: "👁 跟随当前窗口", target: self, action: #selector(autoFollowClicked))
        autoBtn.bezelStyle = .inline
        autoBtn.controlSize = .small
        let sp2 = NSView()
        sp2.setContentHuggingPriority(.defaultLow, for: .horizontal)
        sessHeaderRow.addArrangedSubview(sessLabel)
        sessHeaderRow.addArrangedSubview(sp2)
        sessHeaderRow.addArrangedSubview(autoBtn)
        stackView.addArrangedSubview(sessHeaderRow)
        sessHeaderRow.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28).isActive = true

        sessionsStack.orientation = .vertical
        sessionsStack.alignment = .leading
        sessionsStack.spacing = 3
        sessionsStack.translatesAutoresizingMaskIntoConstraints = false
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.documentView = sessionsStack
        scroll.translatesAutoresizingMaskIntoConstraints = false
        stackView.addArrangedSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.heightAnchor.constraint(equalToConstant: 146),
            scroll.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28),
            sessionsStack.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            sessionsStack.trailingAnchor.constraint(equalTo: scroll.contentView.trailingAnchor),
            sessionsStack.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
        ])

        // 10. Footer row
        let footer = NSStackView()
        footer.orientation = .horizontal
        let wingBtn = NSButton(title: "↔ 展开/收起右翼", target: self, action: #selector(toggleWingClicked))
        wingBtn.bezelStyle = .inline
        wingBtn.controlSize = .small
        let quitBtn = NSButton(title: "退出", target: self, action: #selector(quitClicked))
        quitBtn.bezelStyle = .inline
        quitBtn.controlSize = .small
        let sp3 = NSView()
        sp3.setContentHuggingPriority(.defaultLow, for: .horizontal)
        footer.addArrangedSubview(wingBtn)
        footer.addArrangedSubview(sp3)
        footer.addArrangedSubview(quitBtn)
        stackView.addArrangedSubview(footer)
        footer.widthAnchor.constraint(equalTo: stackView.widthAnchor, constant: -28).isActive = true

        refreshUI()
    }

    func update(snapshot: TelemetrySnapshot, statusMessage: String? = nil, diagLine: String? = nil) {
        self.snapshot = snapshot
        if let msg = statusMessage { self.statusMessage = msg }
        if let dl = diagLine { self.diagLineText = dl }
        if isViewLoaded {
            refreshUI()
        }
    }

    func setStatusMessage(_ msg: String?, showAccessibilityButton: Bool = false) {
        self.statusMessage = msg
        guard isViewLoaded else { return }
        if let m = msg, !m.isEmpty {
            bannerLabel.stringValue = m
            bannerLabel.isHidden = false
            bannerBtn.isHidden = !showAccessibilityButton
        } else {
            bannerLabel.isHidden = true
            bannerBtn.isHidden = true
        }
    }

    private func colorFor(_ level: ContextLevel) -> NSColor {
        switch level {
        case .reset: return .systemRed
        case .compact: return .systemOrange
        case .warm: return .systemYellow
        case .peak: return .systemGreen
        case .idle: return .secondaryLabelColor
        }
    }

    private func dotFor(_ level: ContextLevel) -> String {
        switch level {
        case .reset: return "🔴"
        case .compact: return "🟠"
        case .warm: return "🟡"
        case .peak: return "🟢"
        case .idle: return "⚪"
        }
    }

    private func refreshUI() {
        guard let snap = snapshot, let active = snap.active else {
            heroNumber.stringValue = "--"
            heroSub.stringValue = "等待对话日志"
            statusBadge.stringValue = "空闲"
            metricsLine.stringValue = ""
            recLabel.stringValue = "在 \(sourceLabel ?? "Antigravity") 发送一条消息后自动开始监控。"
            return
        }

        let prefix = active.isEstimatedPostCompact ? "~" : ""
        let col = colorFor(active.level)
        statusBadge.stringValue = "\(active.levelLabel) · \(snap.followSource.rawValue)"
        statusBadge.textColor = col

        heroNumber.stringValue = "\(prefix)\(fmtTokens(active.usedTokens))"
        let pct = Int(round(active.budgetRatio * 100))
        heroSub.stringValue = "/ \(fmtTokens(active.peakBudgetTokens)) (\(prefix)\(pct)%)"

        let targetHint = active.isSideQuestion ? "/btw 侧边问答" : "主对话"
        compactBtn.title = "⚡ 立即压缩「\(sourceLabel ?? targetHint)」（或双击悬浮球）"

        progressBar.fraction = CGFloat(min(1.0, max(0.0, active.budgetRatio)))
        progressBar.fillColor = col

        let cacheStr = active.isEstimatedPostCompact ? "重建中" : String(format: "%.0f%%", active.cacheHitPct)
        let winPctStr = active.windowTokens > 0 ? String(format: "%.1f%%", active.windowRatio * 100) : "—"
        metricsLine.stringValue = "窗口 \(winPctStr) · 缓存 \(cacheStr) · \(active.turnsCount)轮/\(active.compactionCount)压"
        diagLabel.stringValue = diagLineText
        recLabel.stringValue = active.recommendation

        if !CompactTrigger.isAccessibilityTrusted(prompt: false) {
            if sourceLabel == "Codex" {
                bannerLabel.stringValue = "辅助功能未生效。请在系统设置 → 辅助功能中添加 CodexContextOrb。升级后如权限失效，请移除旧条目再添加。"
            } else {
                bannerLabel.stringValue = "辅助功能未生效（升级后旧签名已失效）：请在系统设置 → 辅助功能中选中 ContextOrb，点下方「−」删除后，再点「+」重新添加并重启悬浮球。"
            }
            bannerLabel.isHidden = false
            bannerBtn.isHidden = false
        } else if let msg = statusMessage, !msg.isEmpty {
            bannerLabel.stringValue = msg
            bannerLabel.isHidden = false
            bannerBtn.isHidden = true
        } else {
            bannerLabel.isHidden = true
            bannerBtn.isHidden = true
        }

        // Budget preset buttons
        currentProfileBucket = active.profileBucket
        let presets = sourceLabel == "Codex" ? [100, 120, 160, 200, 250]
            : (active.profileBucket == "200k" ? [80, 100, 120, 150] : [150, 180, 200, 250, 300])
        let curK = Int(round(Double(active.peakBudgetTokens) / 1000.0))
        budgetRow.arrangedSubviews.forEach { $0.removeFromSuperview() }
        for k in presets {
            let btn = NSButton(title: "\(k)k", target: self, action: #selector(budgetPresetClicked(_:)))
            btn.bezelStyle = .inline
            btn.controlSize = .small
            btn.tag = k * 1000
            if k == curK {
                btn.contentTintColor = .controlAccentColor
            }
            budgetRow.addArrangedSubview(btn)
        }

        // Session switcher list
        sessionsStack.arrangedSubviews.forEach { $0.removeFromSuperview() }
        let now = snap.collectedAt
        for c in snap.conversations.prefix(12) {
            let isSelected = c.conversationId == active.conversationId
            let pfx = c.isEstimatedPostCompact ? "~" : ""
            let tag = c.isSideQuestion ? "[btw] " : (c.isEstimatedPostCompact ? "[已压] " : "")
            let shortTitle = c.title.count > 20 ? String(c.title.prefix(20)) + "…" : c.title
            let label = "\(dotFor(c.level)) \(pfx)\(fmtTokens(c.usedTokens)) · \(tag)\(shortTitle) (\(fmtAgo(c.updatedAt, now: now)))"

            let btn = SessionRowButton(title: label, convId: c.conversationId, isSelected: isSelected)
            btn.target = self
            btn.action = #selector(sessionClicked(_:))
            sessionsStack.addArrangedSubview(btn)
            btn.widthAnchor.constraint(equalToConstant: 302).isActive = true
        }
    }

    @objc private func compactClicked() { onTriggerCompact?() }
    @objc private func autoFollowClicked() { onSelectAutoFollow?() }
    @objc private func openAccClicked() { onOpenAccessibility?() }
    @objc private func toggleWingClicked() { onToggleWing?() }
    @objc private func quitClicked() { onQuit?() }

    @objc private func budgetPresetClicked(_ sender: NSButton) {
        onSelectBudget?(currentProfileBucket, sender.tag)
    }

    @objc private func sessionClicked(_ sender: SessionRowButton) {
        onSelectConversation?(sender.convId)
    }
}

final class FlippedStackView: NSStackView {
    override var isFlipped: Bool { true }
}

final class SessionRowButton: NSButton {
    let convId: String

    init(title: String, convId: String, isSelected: Bool) {
        self.convId = convId
        super.init(frame: .zero)
        self.title = title
        self.alignment = .left
        self.isBordered = false
        self.font = NSFont.systemFont(ofSize: 11.5, weight: isSelected ? .semibold : .regular)
        self.wantsLayer = true
        self.layer?.cornerRadius = 5
        self.layer?.backgroundColor = isSelected
            ? NSColor.controlAccentColor.withAlphaComponent(0.18).cgColor
            : NSColor.clear.cgColor
        self.translatesAutoresizingMaskIntoConstraints = false
        self.heightAnchor.constraint(equalToConstant: 24).isActive = true
    }

    required init?(coder: NSCoder) { fatalError() }
}

final class GaugeBarView: NSView {
    var fraction: CGFloat = 0 { didSet { needsDisplay = true } }
    var fillColor: NSColor = .systemGreen { didSet { needsDisplay = true } }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let r = bounds.height / 2
        let bgPath = NSBezierPath(roundedRect: bounds, xRadius: r, yRadius: r)
        NSColor.quaternaryLabelColor.setFill()
        bgPath.fill()

        let w = max(bounds.height, bounds.width * min(1.0, max(0.0, fraction)))
        if fraction > 0 {
            let fillRect = NSRect(x: 0, y: 0, width: w, height: bounds.height)
            let fillPath = NSBezierPath(roundedRect: fillRect, xRadius: r, yRadius: r)
            fillColor.setFill()
            fillPath.fill()
        }

        ctx.setFillColor(NSColor.labelColor.withAlphaComponent(0.28).cgColor)
        ctx.fill(CGRect(x: bounds.width * 0.50, y: 0, width: 1.5, height: bounds.height))
        ctx.setFillColor(NSColor.systemOrange.withAlphaComponent(0.85).cgColor)
        ctx.fill(CGRect(x: bounds.width * 0.80, y: 0, width: 1.8, height: bounds.height))
    }
}
