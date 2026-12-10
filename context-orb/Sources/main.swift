import AppKit
import Foundation

final class FloatingOrbPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    #if CODEX_ORB
    private let store = CodexTelemetryStore()
    private let codexQueue = DispatchQueue(label: "ContextOrb.Codex", qos: .utility)
    private var codexPollRunning = false
    private var codexDispatching = false
    #else
    private let store = TelemetryStore()
    #endif
    private var panel: FloatingOrbPanel!
    private var orbView: OrbView!
    private var popover: NSPopover!
    private var popoverVC: PopoverViewController!
    private var statusItem: NSStatusItem!

    private var pollTimer: Timer?
    private var autoFollow = true
    private var pinnedConvId: String?
    private var wingExpanded = true
    private var orbFrameBeforeMenu: NSRect?
    private var lastSnapshot: TelemetrySnapshot?
    private var lastMatchedWindowConvId: String?
    private var lastDiagLine: String = "AX检测中…"

    private var awaitingCompactUntil: Date?
    private var preTriggerCompactionCount: Int = 0
    private var preTriggerConvId: String?
    private var preTriggerTargetLabel: String = "/compact"

    private let posXKey = "ContextOrb.posX"
    private let posYKey = "ContextOrb.posY"
    private let wingKey = "ContextOrb.wingExpanded"

    func applicationDidFinishLaunching(_ notification: Notification) {
        terminatePreviousInstances()
        if UserDefaults.standard.object(forKey: wingKey) != nil {
            wingExpanded = UserDefaults.standard.bool(forKey: wingKey)
        }
        setupStatusBarItem()
        setupOrbPanel()
        setupPopover()
        pollNow()
        startPolling()
    }

    private func terminatePreviousInstances() {
        guard let myBundleId = Bundle.main.bundleIdentifier else { return }
        let myPid = ProcessInfo.processInfo.processIdentifier
        for app in NSRunningApplication.runningApplications(withBundleIdentifier: myBundleId) {
            if app.processIdentifier != myPid {
                app.terminate()
            }
        }
    }

    private func setupStatusBarItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "◉ --"
        statusItem.button?.font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)
        statusItem.menu = buildContextMenu()
    }

    private func setupOrbPanel() {
        let sz = wingExpanded ? OrbView.expandedSize : OrbView.collapsedSize
        let initialOrigin = loadSavedOrigin(windowSize: sz)
        let frame = NSRect(origin: initialOrigin, size: sz)

        panel = FloatingOrbPanel(
            contentRect: frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.isMovableByWindowBackground = false

        orbView = OrbView(frame: NSRect(origin: .zero, size: sz))
        #if CODEX_ORB
        orbView.sourceLabel = "Codex"
        #else
        orbView.sourceLabel = "Gemini"
        #endif
        orbView.wingExpanded = wingExpanded
        orbView.onSingleClick = { [weak self] in self?.togglePopover() }
        orbView.onDoubleClick = { [weak self] in self?.handleTriggerCompact() }
        orbView.onToggleWing = { [weak self] in self?.toggleWingExpanded() }
        orbView.onRightClick = { [weak self] event in
            self?.showContextMenu(event)
        }
        orbView.onDragFinished = { [weak self] origin in
            self?.saveOrigin(origin)
        }

        let container = NSView(frame: NSRect(origin: .zero, size: sz))
        container.addSubview(orbView)
        panel.contentView = container
        panel.orderFrontRegardless()
    }

    private func setupPopover() {
        popoverVC = PopoverViewController()
        #if CODEX_ORB
        popoverVC.sourceLabel = "Codex"
        #endif
        popoverVC.onTriggerCompact = { [weak self] in
            self?.popover.performClose(nil)
            self?.handleTriggerCompact()
        }
        popoverVC.onSelectAutoFollow = { [weak self] in
            guard let self = self else { return }
            self.autoFollow = true
            self.pinnedConvId = nil
            self.pollNow()
        }
        popoverVC.onSelectConversation = { [weak self] cid in
            guard let self = self else { return }
            self.autoFollow = false
            self.pinnedConvId = cid
            self.pollNow()
        }
        popoverVC.onSelectBudget = { [weak self] bucket, budget in
            guard let self = self else { return }
            self.store.updatePeakBudget(profileBucket: bucket, newBudget: budget)
            self.pollNow()
        }
        popoverVC.onOpenAccessibility = {
            CompactTrigger.openAccessibilitySettings()
        }
        popoverVC.onToggleWing = { [weak self] in
            self?.popover.performClose(nil)
            self?.toggleWingExpanded()
        }
        popoverVC.onQuit = {
            NSApp.terminate(nil)
        }

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = popoverVC
    }

    private func showContextMenu(_ event: NSEvent) {
        let menu = buildContextMenu()
        menu.update()
        let pointer = panel.convertPoint(toScreen: event.locationInWindow)
        let screen = NSScreen.screens.first { $0.frame.contains(pointer) } ?? panel.screen ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        // The orb's window is shorter than the menu. Keep the orb in place while giving AppKit room.
        let inset: CGFloat = 8
        let size = NSSize(width: menu.size.width + 2 * inset, height: menu.size.height + 2 * inset)
        let x = max(visible.minX, min(pointer.x - inset, visible.maxX - size.width))
        let opensAbove = pointer.y - visible.minY < size.height
        let top = min(visible.maxY, max(visible.minY + size.height, pointer.y + (opensAbove ? size.height : 0)))
        let menuFrame = NSRect(x: x, y: top - size.height, width: size.width, height: size.height)
        let orbFrame = panel.frame
        let trackingFrame = orbFrame.union(menuFrame)
        orbFrameBeforeMenu = orbFrame
        panel.setFrame(trackingFrame, display: false)
        orbView.setFrameOrigin(NSPoint(x: orbFrame.minX - trackingFrame.minX, y: orbFrame.minY - trackingFrame.minY))
        defer { restoreOrbAfterMenu() }

        let y = opensAbove ? max(pointer.y, menuFrame.minY + 26) : top - inset
        let anchor = panel.convertPoint(fromScreen: NSPoint(x: x + inset, y: y))
        menu.popUp(positioning: opensAbove ? menu.items.last : nil,
                   at: orbView.convert(anchor, from: nil), in: orbView)
    }

    private func restoreOrbAfterMenu() {
        guard let frame = orbFrameBeforeMenu else { return }
        orbFrameBeforeMenu = nil
        orbView.setFrameOrigin(.zero)
        panel.setFrame(frame, display: true)
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        #if CODEX_ORB
        menu.addItem(withTitle: "⚡ 立即触发 /compact", action: #selector(menuTriggerCompact), keyEquivalent: "")
        #else
        menu.addItem(withTitle: "⚡ 立即触发 /compact（自动识别主/btw）", action: #selector(menuTriggerCompact), keyEquivalent: "")
        #endif
        menu.addItem(withTitle: "↔ 展开/收起右侧水位卡片", action: #selector(menuToggleWing), keyEquivalent: "")
        menu.addItem(withTitle: "📊 打开/关闭详情与会话切换", action: #selector(menuTogglePopover), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "👁 恢复自动跟随当前窗口", action: #selector(menuAutoFollow), keyEquivalent: "")
        menu.addItem(withTitle: "📍 复位到屏幕右下角", action: #selector(menuResetPosition), keyEquivalent: "")
        menu.addItem(withTitle: "隐藏/显示悬浮球", action: #selector(menuToggleOrbVisibility), keyEquivalent: "")
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "🔐 打开辅助功能权限设置", action: #selector(menuOpenAccessibility), keyEquivalent: "")
        menu.addItem(withTitle: "❌ 退出 Context Orb", action: #selector(menuQuit), keyEquivalent: "q")
        menu.items.forEach { $0.target = self }
        return menu
    }

    private func toggleWingExpanded(animate: Bool = true) {
        wingExpanded.toggle()
        UserDefaults.standard.set(wingExpanded, forKey: wingKey)
        orbView.wingExpanded = wingExpanded

        let oldFrame = panel.frame
        let newSize = wingExpanded ? OrbView.expandedSize : OrbView.collapsedSize
        // Keep the orb's visual vertical center stable during expand/collapse
        let dy = (oldFrame.height - newSize.height) * 0.5
        var newOrigin = NSPoint(x: oldFrame.origin.x, y: oldFrame.origin.y + dy)

        if let screen = panel.screen ?? NSScreen.main {
            let vf = screen.visibleFrame
            newOrigin.x = max(vf.minX - 4, min(vf.maxX - newSize.width + 4, newOrigin.x))
            newOrigin.y = max(vf.minY - 4, min(vf.maxY - newSize.height + 4, newOrigin.y))
        }

        let newFrame = NSRect(origin: newOrigin, size: newSize)
        panel.setFrame(newFrame, display: true, animate: animate)
        orbView.frame = NSRect(origin: .zero, size: newSize)
        orbView.needsDisplay = true
        saveOrigin(newOrigin)
    }

    private func togglePopover() {
        if popover.isShown {
            popover.performClose(nil)
        } else {
            if let snap = lastSnapshot {
                popoverVC.update(snapshot: snap, diagLine: lastDiagLine)
            }
            popover.show(relativeTo: orbView.orbAnchorRect, of: orbView, preferredEdge: .maxY)
        }
    }

    private func handleTriggerCompact() {
        #if CODEX_ORB
        triggerCodexCompact()
        #else
        let wantBtw = lastSnapshot?.active?.isSideQuestion ?? false
        if let active = lastSnapshot?.active {
            preTriggerCompactionCount = active.compactionCount
            preTriggerConvId = active.conversationId
        }
        preTriggerTargetLabel = wantBtw ? "/btw" : "主对话"
        orbView.setFeedback(.compacting(preTriggerTargetLabel), triggerRipple: true)

        CompactTrigger.triggerCompact(preferSideQuestion: wantBtw) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .sent(let targetLabel):
                self.preTriggerTargetLabel = targetLabel
                self.orbView.setFeedback(.compacting(targetLabel))
                self.awaitingCompactUntil = Date().addingTimeInterval(45.0)
                self.popoverVC.setStatusMessage("已向「\(targetLabel)」触发 /compact，正在生成压缩摘要…", showAccessibilityButton: false)
                DispatchQueue.main.asyncAfter(deadline: .now() + 45.2) { [weak self] in
                    guard let self = self, let until = self.awaitingCompactUntil, Date() >= until else { return }
                    self.awaitingCompactUntil = nil
                    self.orbView.setFeedback(.normal)
                    self.popoverVC.setStatusMessage(nil)
                }

            case .sidePanelNotOpen:
                self.orbView.setFeedback(.info("未开btw", .systemOrange), triggerRipple: true)
                self.popoverVC.setStatusMessage(
                    "当前监控的是 [btw] 会话，但 Antigravity 右侧未打开该 /btw 侧边栏（为防止误压缩主对话已拦截）。请打开对应 /btw 标签页后再双击。",
                    showAccessibilityButton: false
                )
                if !self.popover.isShown { self.togglePopover() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.8) { [weak self] in
                    self?.orbView.setFeedback(.normal)
                }

            case .needsAccessibility:
                self.orbView.setFeedback(.info("需重授权", .systemOrange), triggerRipple: true)
                self.popoverVC.setStatusMessage(
                    "已复制 /compact 到剪贴板。升级后仅开关切换无效，请在系统设置 → 辅助功能中选中 ContextOrb 点下方「−」删除，再点「+」重新添加。",
                    showAccessibilityButton: true
                )
                if !self.popover.isShown { self.togglePopover() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 3.2) { [weak self] in
                    self?.orbView.setFeedback(.normal)
                }

            case .appNotRunning:
                self.orbView.setFeedback(.info("未运行", .systemYellow), triggerRipple: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                    self?.orbView.setFeedback(.normal)
                }

            case .focusFailed:
                self.orbView.setFeedback(.info("重试", .systemOrange), triggerRipple: true)
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.2) { [weak self] in
                    self?.orbView.setFeedback(.normal)
                }
            }
        }
        #endif
    }

    #if CODEX_ORB
    private func triggerCodexCompact() {
        guard !codexDispatching, awaitingCompactUntil == nil else { return }
        guard let snapshot = lastSnapshot, let target = snapshot.active else {
            showCodexFailure("还没有可压缩的 Codex 会话。请先打开一条本地会话。")
            return
        }
        codexDispatching = true
        preTriggerConvId = target.conversationId
        preTriggerCompactionCount = target.compactionCount
        preTriggerTargetLabel = "Codex"
        orbView.setFeedback(.compacting("Codex"), triggerRipple: true)
        popoverVC.setStatusMessage("正在向目标会话输入 /compact。")
        CodexCompactTrigger.trigger(target, conversations: snapshot.conversations) { [weak self] result in
            guard let self else { return }
            self.codexDispatching = false
            switch result {
            case .sent:
                let deadline = Date().addingTimeInterval(90)
                self.awaitingCompactUntil = deadline
                self.popoverVC.setStatusMessage("已触发 /compact，等待 Codex 写入压缩记录。")
                DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
                    guard let self, self.awaitingCompactUntil == deadline else { return }
                    self.awaitingCompactUntil = nil
                    self.showCodexFailure("还没有读到压缩记录，请查看 Codex 会话里的状态。")
                }
            case .needsAccessibility:
                self.showCodexFailure("请在系统设置 → 隐私与安全性 → 辅助功能中开启 CodexContextOrb，然后再双击。",
                                      needsAccessibility: true)
            case .failed(let message):
                self.showCodexFailure(message)
            }
        }
    }

    private func showCodexFailure(_ message: String, needsAccessibility: Bool = false) {
        orbView.setFeedback(.info(needsAccessibility ? "需授权" : "请查看", .systemOrange), triggerRipple: true)
        popoverVC.setStatusMessage(message, showAccessibilityButton: needsAccessibility)
        if !popover.isShown { togglePopover() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, !self.codexDispatching, self.awaitingCompactUntil == nil else { return }
            self.orbView.setFeedback(.normal)
        }
    }
    #endif

    private func startPolling() {
        pollTimer = Timer.scheduledTimer(withTimeInterval: 1.3, repeats: true) { [weak self] _ in
            self?.pollNow()
        }
        RunLoop.main.add(pollTimer!, forMode: .common)
    }

    private func pollNow() {
        #if CODEX_ORB
        guard !codexPollRunning else { return }
        codexPollRunning = true
        let pinned = pinnedConvId
        let following = autoFollow
        let compactingID = preTriggerConvId
        let currentlyCompacting = awaitingCompactUntil != nil
        codexQueue.async { [weak self] in
            guard let self else { return }
            let base = self.store.collect(requestedConvId: currentlyCompacting ? compactingID : pinned,
                                          autoFollow: following)
            let focused = following ? CodexCompactTrigger.focusedConversation(in: base.conversations) : nil
            let snapshot = focused.map {
                self.store.collect(requestedConvId: currentlyCompacting ? compactingID : nil,
                                   autoFollow: true, windowMatchedConvId: $0)
            } ?? base
            DispatchQueue.main.async {
                self.codexPollRunning = false
                guard self.pinnedConvId == pinned, self.autoFollow == following else {
                    self.pollNow()
                    return
                }
                self.lastDiagLine = "Codex · " + snapshot.followSource.rawValue
                self.applySnapshot(snapshot)
            }
        }
        #else
        let reqId = pinnedConvId
        let follow = autoFollow
        let prevWindowMatch = lastMatchedWindowConvId

        DispatchQueue.global(qos: .utility).async { [weak self] in
            guard let self = self else { return }

            // 1. Collect base transcripts (stat-cached, sub-millisecond when unchanged)
            let baseSnap = self.store.collect(requestedConvId: reqId, autoFollow: follow, windowMatchedConvId: nil)

            // 2. If auto-follow is on and Antigravity is running + AX trusted, inspect visible window
            //    to follow whichever conversation (main chat OR /btw side tab) the user switched to!
            var matchedId: String?
            var diagLine = "AX未生效（需在辅助功能先点「−」删除再「+」重加）"
            if CompactTrigger.isAccessibilityTrusted(prompt: false) {
                if let targetApp = AntigravityInspector.findTargetApp() {
                    if let insp = AntigravityInspector.inspect(app: targetApp, collectTexts: follow) {
                        let mOk = insp.mainComposer != nil ? "✓" : "×"
                        let sOk = insp.sideComposer != nil ? "✓" : "×"
                        if follow {
                            if let hit = AntigravityInspector.matchConversationId(
                                inspection: insp,
                                conversations: baseSnap.conversations
                            ) {
                                matchedId = hit
                            } else if let prev = prevWindowMatch,
                                      baseSnap.conversations.contains(where: { $0.conversationId == prev }) {
                                let newestMtime = baseSnap.conversations.first?.updatedAt ?? .distantPast
                                if Date().timeIntervalSince(newestMtime) > 5.0 {
                                    matchedId = prev
                                }
                            }
                        }
                        let hitTag = matchedId.map { String($0.prefix(6)) } ?? "-"
                        diagLine = "AX✓ · 主框\(mOk) btw框\(sOk) · 文本\(insp.collectedTextCount) · 匹配:\(hitTag)"
                    } else {
                        diagLine = "AX✓ · 未读到Antigravity主窗口"
                    }
                } else {
                    diagLine = "AX✓ · Antigravity未运行"
                }
            }

            let finalSnap: TelemetrySnapshot
            if follow, let m = matchedId {
                finalSnap = self.store.collect(requestedConvId: nil, autoFollow: true, windowMatchedConvId: m)
            } else {
                finalSnap = baseSnap
            }

            DispatchQueue.main.async {
                self.lastMatchedWindowConvId = matchedId
                self.lastDiagLine = diagLine
                self.applySnapshot(finalSnap)
            }
        }
        #endif
    }

    private func applySnapshot(_ snap: TelemetrySnapshot) {
        lastSnapshot = snap
        orbView.update(snapshot: snap)

        if let active = snap.active, active.level != .idle {
            let pct = Int(round(active.budgetRatio * 100))
            let icon: String
            switch active.level {
            case .reset: icon = "🔴"
            case .compact: icon = "🟠"
            case .warm: icon = "🟡"
            case .peak: icon = "🟢"
            case .idle: icon = "⚪"
            }
            let tag = active.isSideQuestion ? "btw " : ""
            statusItem.button?.title = "\(icon) \(tag)\(pct)%"
        } else {
            statusItem.button?.title = "◉ --"
        }

        #if CODEX_ORB
        let compactTarget = snap.conversations.first { $0.conversationId == preTriggerConvId }
        #else
        let compactTarget = snap.active
        #endif
        if awaitingCompactUntil != nil, let active = compactTarget {
            let recordedCompaction = active.conversationId == preTriggerConvId
                && active.compactionCount > preTriggerCompactionCount
            #if CODEX_ORB
            let compacted = recordedCompaction
            #else
            let compacted = active.isEstimatedPostCompact || recordedCompaction
            #endif
            if compacted {
                awaitingCompactUntil = nil
                orbView.setFeedback(.cleaned(preTriggerTargetLabel), triggerRipple: true)
                #if CODEX_ORB
                popoverVC.setStatusMessage("已读到目标会话的压缩记录。")
                #else
                popoverVC.setStatusMessage(nil)
                #endif
                DispatchQueue.main.asyncAfter(deadline: .now() + 2.6) { [weak self] in
                    guard let self, self.awaitingCompactUntil == nil else { return }
                    #if CODEX_ORB
                    guard !self.codexDispatching else { return }
                    #endif
                    self.orbView.setFeedback(.normal)
                }
            }
        }

        if popover.isShown {
            popoverVC.update(snapshot: snap, diagLine: lastDiagLine)
        }
    }

    private func defaultOrigin(windowSize: NSSize) -> NSPoint {
        let vf = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        return NSPoint(x: vf.maxX - windowSize.width - 18, y: vf.minY + 100)
    }

    private func loadSavedOrigin(windowSize: NSSize) -> NSPoint {
        let ud = UserDefaults.standard
        if ud.object(forKey: posXKey) != nil && ud.object(forKey: posYKey) != nil {
            var pt = NSPoint(x: ud.double(forKey: posXKey), y: ud.double(forKey: posYKey))
            let center = NSPoint(x: pt.x + 44, y: pt.y + windowSize.height / 2)
            if let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(center) }) {
                let vf = screen.visibleFrame
                pt.x = max(vf.minX - 4, min(vf.maxX - windowSize.width + 4, pt.x))
                pt.y = max(vf.minY - 4, min(vf.maxY - windowSize.height + 4, pt.y))
                return pt
            }
        }
        return defaultOrigin(windowSize: windowSize)
    }

    private func saveOrigin(_ origin: NSPoint) {
        let ud = UserDefaults.standard
        ud.set(Double(origin.x), forKey: posXKey)
        ud.set(Double(origin.y), forKey: posYKey)
    }

    @objc private func menuTriggerCompact() { handleTriggerCompact() }
    @objc private func menuToggleWing() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.popover.performClose(nil)
            self.toggleWingExpanded(animate: false)
        }
    }
    @objc private func menuTogglePopover() {
        restoreOrbAfterMenu()
        panel.orderFrontRegardless()
        togglePopover()
    }
    @objc private func menuAutoFollow() {
        autoFollow = true
        pinnedConvId = nil
        pollNow()
    }
    @objc private func menuResetPosition() {
        restoreOrbAfterMenu()
        let origin = defaultOrigin(windowSize: panel.frame.size)
        panel.setFrameOrigin(origin)
        saveOrigin(origin)
        panel.orderFrontRegardless()
    }
    @objc private func menuToggleOrbVisibility() {
        if panel.isVisible {
            popover.performClose(nil)
            panel.orderOut(nil)
        } else {
            panel.orderFrontRegardless()
        }
    }
    @objc private func menuOpenAccessibility() { CompactTrigger.openAccessibilitySettings() }
    @objc private func menuQuit() { NSApp.terminate(nil) }
}

// CLI self-test modes
if CommandLine.arguments.contains("--test-telemetry") {
    #if CODEX_ORB
    let store = CodexTelemetryStore()
    #else
    let store = TelemetryStore()
    #endif
    let snap = store.collect(requestedConvId: nil, autoFollow: true)
    if let a = snap.active {
        print("ACTIVE: \(a.shortId) used=\(a.usedTokens) budget=\(a.peakBudgetTokens) pct=\(Int(round(a.budgetRatio*100)))% win=\(String(format: "%.1f", a.windowRatio*100))% delta=\(a.deltaTokens) level=\(a.level.rawValue) (\(a.levelLabel)) btw=\(a.isSideQuestion) fps=\(a.fingerprints.count)")
    }
    print("CONVS: \(snap.conversations.count)")
    for c in snap.conversations.prefix(5) {
        print("  - \(c.shortId) btw=\(c.isSideQuestion) \(fmtTokens(c.usedTokens)) fps=\(c.fingerprints.prefix(2))")
    }
    exit(0)
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let delegate = AppDelegate()
app.delegate = delegate
app.run()
