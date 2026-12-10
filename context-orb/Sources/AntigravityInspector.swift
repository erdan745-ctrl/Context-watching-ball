import AppKit
import ApplicationServices
import Foundation

struct ComposerInfo {
    let element: AXUIElement
    let frame: CGRect
    let isSidePanel: Bool
}

struct WindowInspection {
    let windowFrame: CGRect
    let focusedElement: AXUIElement?
    let focusedFrame: CGRect?
    let focusedIsComposer: Bool
    let focusedInSidePanel: Bool
    let focusedInMainPane: Bool
    let mainComposer: ComposerInfo?
    let sideComposer: ComposerInfo?
    let splitX: CGFloat?
    let mainTextsJoined: String
    let sideTextsJoined: String
    let visitedNodes: Int
    let collectedTextCount: Int
}

final class AntigravityInspector {
    static let targetBundleIds = [
        "com.google.antigravity",
        "com.google.antigravity-ide",
    ]

    static func findTargetApp() -> NSRunningApplication? {
        if let front = NSWorkspace.shared.frontmostApplication,
           let bid = front.bundleIdentifier,
           targetBundleIds.contains(bid) {
            return front
        }
        for bid in targetBundleIds {
            if let app = NSRunningApplication.runningApplications(withBundleIdentifier: bid).first {
                return app
            }
        }
        return nil
    }

    static func inspect(app: NSRunningApplication, collectTexts: Bool) -> WindowInspection? {
        guard AXIsProcessTrusted() else { return nil }

        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        // Standard macOS Chromium/Electron Accessibility activation so AX tree is populated
        AXUIElementSetAttributeValue(appEl, "AXManualAccessibility" as CFString, kCFBooleanTrue)

        guard let winEl = copyFocusedOrMainWindow(appEl),
              let winFrame = copyFrame(winEl),
              winFrame.width > 200, winFrame.height > 200 else {
            return nil
        }

        let focusedEl = copyElementAttr(appEl, kAXFocusedUIElementAttribute)
        let focusedComposerEl = focusedEl.flatMap { findEnclosingComposer($0, maxHops: 6) }
        let focusedFrame = (focusedComposerEl ?? focusedEl).flatMap { copyFrame($0) }

        let sidebarCutoffX = winFrame.minX + min(260, winFrame.width * 0.22)
        let topToolbarCutoffY = winFrame.minY + 84

        var composersRaw: [(el: AXUIElement, frame: CGRect)] = []
        var textItems: [(midX: CGFloat, text: String)] = []
        var seenTexts = Set<String>()

        func addComposerCandidate(_ el: AXUIElement, frame f: CGRect) {
            guard f.width >= 120, f.height >= 16, f.height <= 340,
                  f.minY >= topToolbarCutoffY,
                  f.maxX > sidebarCutoffX else { return }
            composersRaw.append((el, f))
        }

        func addTextItem(midX: CGFloat, raw: String) {
            let norm = normalizeText(raw)
            guard norm.count >= 6, !seenTexts.contains(norm) else { return }
            seenTexts.insert(norm)
            textItems.append((midX, norm))
        }

        // 0. If the currently focused element is inside a composer, register it immediately!
        if let fc = focusedComposerEl, let ff = copyFrame(fc) {
            addComposerCandidate(fc, frame: ff)
        }

        // 1. O(1) Viewport Hit-Test Probes via AXUIElementCopyElementAtPosition
        //    Finds Main & /btw bottom composers and visible chat messages in <5ms
        //    regardless of how deep or huge the Electron DOM / chat history is!
        let composerYOffsets: [CGFloat] = [44, 72, 104, 136]
        let composerXFracs: [CGFloat] = [0.34, 0.48, 0.62, 0.76, 0.88]
        for yOff in composerYOffsets {
            let py = Float(winFrame.maxY - yOff)
            if CGFloat(py) <= topToolbarCutoffY { continue }
            for xf in composerXFracs {
                let px = Float(winFrame.minX + winFrame.width * xf)
                if CGFloat(px) <= sidebarCutoffX { continue }
                var hit: AXUIElement?
                if AXUIElementCopyElementAtPosition(appEl, px, py, &hit) == .success, let el = hit {
                    if let comp = findEnclosingComposer(el, maxHops: 6), let f = copyFrame(comp) {
                        addComposerCandidate(comp, frame: f)
                    }
                }
            }
        }

        if collectTexts {
            let textYFracs: [CGFloat] = [0.26, 0.38, 0.50, 0.62, 0.74, 0.82]
            let textXFracs: [CGFloat] = [0.34, 0.48, 0.72, 0.84]
            for yf in textYFracs {
                let py = Float(winFrame.minY + winFrame.height * yf)
                for xf in textXFracs {
                    let px = Float(winFrame.minX + winFrame.width * xf)
                    if CGFloat(px) <= sidebarCutoffX { continue }
                    var hit: AXUIElement?
                    if AXUIElementCopyElementAtPosition(appEl, px, py, &hit) == .success, let el = hit {
                        collectTextFromElementOrNeighbors(el, midX: CGFloat(px), sink: addTextItem)
                    }
                }
            }
        }

        // 2. Pruned Reverse-Order BFS (skips left sidebar & off-screen messages; reverses ScrollArea
        //    children so recent messages at the bottom and composers are discovered first!)
        var queue: [(el: AXUIElement, depth: Int)] = [(winEl, 0)]
        var head = 0
        let maxNodes = collectTexts ? 2200 : 1200
        let maxDepth = 42

        while head < queue.count && head < maxNodes {
            let (el, depth) = queue[head]
            head += 1

            let role = copyStringAttr(el, kAXRoleAttribute) ?? ""
            if role == "AXMenuBar" || role == "AXMenu" || role == "AXScrollBar" || role == "AXImage" {
                continue
            }

            let frame = copyFrame(el)

            // Prune left sidebar subtrees completely so we don't match sidebar conversation lists
            // or waste node budget on 50 sidebar items.
            if let f = frame, f.width > 0, f.maxX <= sidebarCutoffX, f.width < winFrame.width * 0.34 {
                continue
            }

            // Prune leaf/text elements completely scrolled out of the visible viewport
            let isContainer = (role == "AXWindow" || role == "AXWebArea" || role == "AXScrollArea"
                || role == "AXSplitGroup" || role == "AXGroup" || role == "AXGeneric")
            if let f = frame, f.width > 0, f.height > 0 {
                let visibleInWindow = f.intersects(winFrame)
                if !isContainer && !visibleInWindow {
                    continue
                }
                if visibleInWindow {
                    if f.width >= 120, f.height >= 16, f.height <= 340,
                       f.minY >= topToolbarCutoffY,
                       isComposerCandidate(el: el, role: role) {
                        addComposerCandidate(el, frame: f)
                    }
                    if collectTexts && textItems.count < 220 {
                        if role == "AXStaticText" || role == "AXHeading" || role == "AXTextArea" {
                            if let txt = copyTextContent(el), txt.count >= 6 {
                                addTextItem(midX: f.midX, raw: txt)
                            }
                        }
                    }
                }
            }

            if depth < maxDepth {
                if let children = copyChildren(el), !children.isEmpty {
                    // For scroll areas (chat history), inspect newest/bottom children FIRST!
                    let ordered = (role == "AXScrollArea" || children.count > 12) ? Array(children.reversed()) : children
                    for child in ordered {
                        if queue.count >= maxNodes { break }
                        queue.append((child, depth + 1))
                    }
                }
            }
        }

        // Deduplicate overlapping nested editable wrappers (keep tightest inner editor per pane slot)
        var deduped: [(el: AXUIElement, frame: CGRect)] = []
        for cand in composersRaw {
            if let existingIdx = deduped.firstIndex(where: {
                abs($0.frame.midX - cand.frame.midX) < 90 && abs($0.frame.midY - cand.frame.midY) < 70
            }) {
                let candArea = cand.frame.width * cand.frame.height
                let oldArea = deduped[existingIdx].frame.width * deduped[existingIdx].frame.height
                if candArea <= oldArea {
                    deduped[existingIdx] = cand
                }
            } else {
                deduped.append(cand)
            }
        }

        let bottomComposers = deduped.filter { $0.frame.midY >= winFrame.minY + winFrame.height * 0.45 }
        let activeComposers = (bottomComposers.isEmpty ? deduped : bottomComposers)
            .sorted { $0.frame.minX < $1.frame.minX }

        var mainComposer: ComposerInfo?
        var sideComposer: ComposerInfo?
        var splitX: CGFloat?

        if activeComposers.count >= 2 {
            let left = activeComposers.first!
            let right = activeComposers.last!
            if right.frame.minX - left.frame.minX >= 130 {
                mainComposer = ComposerInfo(element: left.el, frame: left.frame, isSidePanel: false)
                sideComposer = ComposerInfo(element: right.el, frame: right.frame, isSidePanel: true)
                splitX = (left.frame.maxX + right.frame.minX) * 0.5
            } else {
                mainComposer = ComposerInfo(element: left.el, frame: left.frame, isSidePanel: false)
            }
        } else if let only = activeComposers.first {
            // If the sole visible composer is far to the right half, check carefully; usually main pane
            mainComposer = ComposerInfo(element: only.el, frame: only.frame, isSidePanel: false)
        }

        let focusedIsComposer: Bool = {
            guard focusedComposerEl != nil, let ff = focusedFrame else { return false }
            return ff.minY >= topToolbarCutoffY && ff.maxX > sidebarCutoffX
        }()

        var focusedInSidePanel = false
        var focusedInMainPane = false
        if let ff = focusedFrame, ff.width > 0 {
            if let sx = splitX {
                if ff.midX >= sx {
                    focusedInSidePanel = true
                } else if ff.midX > sidebarCutoffX {
                    focusedInMainPane = true
                }
            } else if ff.midX > sidebarCutoffX {
                focusedInMainPane = true
            }
        }

        var mainPieces: [String] = []
        var sidePieces: [String] = []
        if collectTexts {
            for item in textItems {
                if let sx = splitX, item.midX >= sx {
                    sidePieces.append(item.text)
                } else {
                    mainPieces.append(item.text)
                }
            }
        }

        return WindowInspection(
            windowFrame: winFrame,
            focusedElement: focusedEl,
            focusedFrame: focusedFrame,
            focusedIsComposer: focusedIsComposer,
            focusedInSidePanel: focusedInSidePanel,
            focusedInMainPane: focusedInMainPane,
            mainComposer: mainComposer,
            sideComposer: sideComposer,
            splitX: splitX,
            mainTextsJoined: mainPieces.joined(separator: " | "),
            sideTextsJoined: sidePieces.joined(separator: " | "),
            visitedNodes: head,
            collectedTextCount: textItems.count
        )
    }

    static func matchConversationId(
        inspection: WindowInspection,
        conversations: [ConversationTelemetry]
    ) -> String? {
        func bestMatch(in haystack: String, preferSide: Bool?) -> (id: String, score: Int)? {
            guard haystack.count >= 10 else { return nil }
            var bestId: String?
            var bestScore = 0
            for c in conversations {
                if let ps = preferSide, c.isSideQuestion != ps { continue }
                var score = 0
                for (idx, fp) in c.fingerprints.enumerated() {
                    if fp.count >= 6 && haystack.contains(fp) {
                        let recencyBonus = max(1, 10 - idx)
                        score += fp.count + recencyBonus * 3
                    }
                }
                if score > bestScore {
                    bestScore = score
                    bestId = c.conversationId
                }
            }
            if let id = bestId, bestScore >= 12 {
                return (id, bestScore)
            }
            return nil
        }

        if inspection.focusedInSidePanel && !inspection.sideTextsJoined.isEmpty {
            if let sideHit = bestMatch(in: inspection.sideTextsJoined, preferSide: true)
                ?? bestMatch(in: inspection.sideTextsJoined, preferSide: nil) {
                return sideHit.id
            }
        }

        if !inspection.mainTextsJoined.isEmpty {
            if let mainHit = bestMatch(in: inspection.mainTextsJoined, preferSide: false)
                ?? bestMatch(in: inspection.mainTextsJoined, preferSide: nil) {
                return mainHit.id
            }
        }

        if !inspection.sideTextsJoined.isEmpty {
            if let sideHit = bestMatch(in: inspection.sideTextsJoined, preferSide: nil) {
                return sideHit.id
            }
        }

        return nil
    }

    // MARK: - Low-level AX helpers

    private static func findEnclosingComposer(_ el: AXUIElement, maxHops: Int) -> AXUIElement? {
        var cur: AXUIElement? = el
        var hops = 0
        while let node = cur, hops <= maxHops {
            let role = copyStringAttr(node, kAXRoleAttribute) ?? ""
            if isComposerCandidate(el: node, role: role) {
                return node
            }
            cur = copyElementAttr(node, kAXParentAttribute)
            hops += 1
        }
        return nil
    }

    private static func collectTextFromElementOrNeighbors(
        _ el: AXUIElement,
        midX: CGFloat,
        sink: (CGFloat, String) -> Void
    ) {
        if let txt = copyTextContent(el), txt.count >= 6 {
            sink(midX, txt)
        }
        if let children = copyChildren(el) {
            for ch in children.prefix(8) {
                if let txt = copyTextContent(ch), txt.count >= 6 {
                    sink(midX, txt)
                }
            }
        }
    }

    private static func isComposerCandidate(el: AXUIElement, role: String) -> Bool {
        let subrole = copyStringAttr(el, kAXSubroleAttribute) ?? ""
        if subrole == "AXSearchField" { return false }
        if role == "AXTextArea" || role == "AXTextField" || role == "AXComboBox" {
            return true
        }
        if role == "AXGroup" || role == "AXWebArea" {
            if let editable = copyBoolAttr(el, "AXEditable"), editable {
                return true
            }
            var settable: DarwinBoolean = false
            if AXUIElementIsAttributeSettable(el, kAXSelectedTextRangeAttribute as CFString, &settable) == .success,
               settable.boolValue {
                return true
            }
        }
        return false
    }

    private static func copyFocusedOrMainWindow(_ appEl: AXUIElement) -> AXUIElement? {
        if let w = copyElementAttr(appEl, kAXFocusedWindowAttribute) { return w }
        if let w = copyElementAttr(appEl, kAXMainWindowAttribute) { return w }
        var ref: CFTypeRef?
        if AXUIElementCopyAttributeValue(appEl, kAXWindowsAttribute as CFString, &ref) == .success,
           let list = ref as? [AXUIElement], let first = list.first {
            return first
        }
        return nil
    }

    private static func copyElementAttr(_ el: AXUIElement, _ attr: String) -> AXUIElement? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success, let v = ref else {
            return nil
        }
        if CFGetTypeID(v) == AXUIElementGetTypeID() {
            return (v as! AXUIElement)
        }
        return nil
    }

    private static func copyStringAttr(_ el: AXUIElement, _ attr: String) -> String? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return ref as? String
    }

    private static func copyBoolAttr(_ el: AXUIElement, _ attr: String) -> Bool? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, attr as CFString, &ref) == .success else { return nil }
        return (ref as? NSNumber)?.boolValue
    }

    private static func copyTextContent(_ el: AXUIElement) -> String? {
        if let v = copyStringAttr(el, kAXValueAttribute), !v.isEmpty { return v }
        if let t = copyStringAttr(el, kAXTitleAttribute), !t.isEmpty { return t }
        if let d = copyStringAttr(el, kAXDescriptionAttribute), !d.isEmpty { return d }
        return nil
    }

    private static func copyChildren(_ el: AXUIElement) -> [AXUIElement]? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXChildrenAttribute as CFString, &ref) == .success else {
            return nil
        }
        return ref as? [AXUIElement]
    }

    static func copyFrame(_ el: AXUIElement) -> CGRect? {
        var posRef: CFTypeRef?
        var sizeRef: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, kAXPositionAttribute as CFString, &posRef) == .success,
              AXUIElementCopyAttributeValue(el, kAXSizeAttribute as CFString, &sizeRef) == .success,
              let pVal = posRef, let sVal = sizeRef,
              CFGetTypeID(pVal) == AXValueGetTypeID(),
              CFGetTypeID(sVal) == AXValueGetTypeID() else {
            return nil
        }
        var pt = CGPoint.zero
        var sz = CGSize.zero
        AXValueGetValue(pVal as! AXValue, .cgPoint, &pt)
        AXValueGetValue(sVal as! AXValue, .cgSize, &sz)
        return CGRect(origin: pt, size: sz)
    }

    private static func normalizeText(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let parts = trimmed.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        return parts.joined(separator: " ")
    }
}
