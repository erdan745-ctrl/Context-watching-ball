import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum CodexCompactResult {
    case sent
    case needsAccessibility
    case failed(String)
}

final class CodexCompactTrigger {
    private static let bundleID = "com.openai.codex"
    private static let whitespace = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{200B}\u{FEFF}"))
    private static let commandNames: Set<String> = [
        "compact", "/compact", "压缩", "压缩上下文", "压缩对话", "縮減", "精簡", "壓縮", "壓縮上下文", "コンパクト",
    ]

    private struct Window {
        let window: AXUIElement
        let frame: CGRect?
        let elements: [AXUIElement]
    }

    private struct Request {
        let app: NSRunningApplication
        let window: AXUIElement
        let composer: AXUIElement
        let composerFrame: CGRect
        let target: ConversationTelemetry
        let conversations: [ConversationTelemetry]
        let verifiedByLink: Bool
        let completion: (CodexCompactResult) -> Void
    }

    static func focusedConversation(in conversations: [ConversationTelemetry]) -> String? {
        guard CompactTrigger.isAccessibilityTrusted(), let app = runningApp(), let current = inspect(app) else { return nil }
        if let id = visibleConversationID(in: current) {
            return conversations.first { $0.conversationId == id }?.conversationId
        }
        return conversations.first { matchesTitle($0.title, in: current, uniqueIn: conversations) }?.conversationId
    }

    static func trigger(_ target: ConversationTelemetry, conversations: [ConversationTelemetry],
                        completion: @escaping (CodexCompactResult) -> Void) {
        guard CompactTrigger.isAccessibilityTrusted(prompt: true) else {
            completion(.needsAccessibility)
            return
        }
        guard target.conversationId.range(of: "^" + CodexTelemetryStore.idPattern + "$",
                                          options: [.regularExpression, .caseInsensitive]) != nil,
              let url = URL(string: "codex://threads/\(target.conversationId)"),
              let applicationURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            completion(.failed("找不到 Codex 桌面端或目标会话。"))
            return
        }
        let deadline = Date().addingTimeInterval(7)
        if let app = runningApp(), frontmost(app), let current = inspect(app),
           matches(target, in: current, conversations: conversations) {
            awaitComposer(app, target: target, conversations: conversations, deadline: deadline, completion: completion)
            return
        }
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.open([url], withApplicationAt: applicationURL, configuration: configuration) { app, error in
            DispatchQueue.main.async {
                guard error == nil, let app else {
                    completion(.failed("Codex 未能打开目标会话。"))
                    return
                }
                awaitComposer(app, target: target, conversations: conversations,
                              deadline: Date().addingTimeInterval(7), completion: completion)
            }
        }
    }

    private static func awaitComposer(_ app: NSRunningApplication, target: ConversationTelemetry,
                                      conversations: [ConversationTelemetry], deadline: Date,
                                      verifiedWindow: AXUIElement? = nil, attempts: Int = 0,
                                      completion: @escaping (CodexCompactResult) -> Void) {
        let current = frontmost(app) ? inspect(app) : nil
        let visibleID = current.flatMap(visibleConversationID)
        let matchesWindow = current.map { candidate in
            verifiedWindow.map { CFEqual($0, candidate.window) } ?? false
        } ?? false
        let recognized = current.map {
            matches(target, in: $0, conversations: conversations)
                || (matchesWindow && visibleID == nil)
        } ?? false

        if let current, recognized, let composer = findComposer(in: current), let frame = elementFrame(composer) {
            let request = Request(app: app, window: current.window, composer: composer, composerFrame: frame,
                                  target: target, conversations: conversations, verifiedByLink: matchesWindow,
                                  completion: completion)
            typeCommand(request)
            return
        }

        if Date() >= deadline {
            completion(.failed(recognized
                ? "已确认目标会话，但没有找到 Codex 输入框。请关闭覆盖输入框的弹窗后再试。"
                : "无法核对已打开的会话。请打开悬浮球锁定的会话，并确认 Codex 的「复制聊天深层链接」快捷键可用。"))
            return
        }

        // Some Codex windows expose only a generic renderer URL. Read the app's own link in that case.
        if let current, !recognized, visibleID == nil, attempts < 2,
           deadline.timeIntervalSinceNow < 6.35 {
            copyVisibleConversationID(app, window: current.window) { id in
                DispatchQueue.main.asyncAfter(deadline: .now() + (id == target.conversationId ? 0 : 0.50)) {
                    awaitComposer(app, target: target, conversations: conversations, deadline: deadline,
                                  verifiedWindow: id == target.conversationId ? current.window : nil,
                                  attempts: attempts + 1, completion: completion)
                }
            }
            return
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.20) {
            awaitComposer(app, target: target, conversations: conversations, deadline: deadline,
                          verifiedWindow: verifiedWindow, attempts: attempts, completion: completion)
        }
    }

    private static func typeCommand(_ request: Request) {
        let app = request.app
        let composer = request.composer
        guard let text = editorText(composer), ["", "/", "/compact"].contains(text) else {
            request.completion(.failed("Codex 输入框里有草稿，或无法确认输入框内容。"))
            return
        }
        focus(composer, app: app)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            guard frontmost(app), let focused = focusedElement(app),
                  hasComposerFocus(focused, composer: composer, frame: request.composerFrame),
                  editorText(composer) == text else {
                request.completion(.failed("已确认目标会话，但未能聚焦 Codex 输入框。"))
                return
            }
            if !text.isEmpty {
                postKey(kVK_RightArrow, to: app, flags: .maskCommand)
                for _ in text { postKey(kVK_Delete, to: app) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + (text.isEmpty ? 0 : 0.14)) {
                guard frontmost(app), let focused = focusedElement(app),
                      hasComposerFocus(focused, composer: composer, frame: request.composerFrame),
                      editorText(composer) == "" else {
                    request.completion(.failed("请清空输入框后再双击悬浮球。"))
                    return
                }
                CompactTrigger.typeCompactCommand(targetBundle: bundleID) { typed, restoreIME in
                    guard typed else {
                        restoreIME()
                        request.completion(.failed("Codex 窗口已切换。"))
                        return
                    }
                    confirmCommand(request, deadline: Date().addingTimeInterval(1.8), restoreIME: restoreIME)
                }
            }
        }
    }

    private static func confirmCommand(_ request: Request, deadline: Date, movedSelection: Bool = false,
                                       restoreIME: @escaping () -> Void) {
        let app = request.app
        guard frontmost(app), let current = inspect(app), CFEqual(current.window, request.window),
              matches(request.target, in: current, conversations: request.conversations)
                || (request.verifiedByLink && visibleConversationID(in: current) == nil
                    && current.elements.contains { CFEqual($0, request.composer) }) else {
            restoreIME()
            request.completion(.failed("Codex 窗口或会话已切换。"))
            return
        }

        let editor = editorText(request.composer) != nil ? request.composer
            : findComposer(in: current, near: request.composerFrame)
        if let editor, let focused = focusedElement(app),
           hasComposerFocus(focused, composer: editor, frame: request.composerFrame) {
            let text = editorText(editor)
            let options = commandMenu(in: current, editor: editor, frame: request.composerFrame)
            let active = activeOptions(in: editor)
            let item = active.first { value($0, kAXEnabledAttribute) as? Bool != false && hasCompactLabel($0) }
                ?? command(in: [focused] + options)
            if let item, text == "/compact" || (text == "" && isActiveOption(item, in: editor)) {
                let selected = isActiveOption(item, in: editor) || CFEqual(focused, item)
                    || value(item, kAXSelectedAttribute) as? Bool == true
                if selected {
                    // Codex executes Compact when the picker confirms the item. One Return is enough.
                    postKey(kVK_Return, to: app)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: restoreIME)
                    request.completion(.sent)
                    return
                }
                if !movedSelection {
                    postKey(kVK_DownArrow, to: app)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.18) {
                        confirmCommand(request, deadline: deadline, movedSelection: true, restoreIME: restoreIME)
                    }
                    return
                }
                if clickCommand(item, app: app) {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: restoreIME)
                    request.completion(.sent)
                    return
                }
            }
        }

        if Date() < deadline {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.16) {
                confirmCommand(request, deadline: deadline, movedSelection: movedSelection, restoreIME: restoreIME)
            }
            return
        }
        restoreIME()
        request.completion(.failed("Codex 没有显示可执行的压缩选项。请确认会话处于空闲状态。"))
    }

    private static func runningApp() -> NSRunningApplication? {
        NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first
    }

    private static func frontmost(_ app: NSRunningApplication) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == app.processIdentifier
    }

    private static func applicationElement(_ app: NSRunningApplication) -> AXUIElement {
        AXUIElementCreateApplication(app.processIdentifier)
    }

    private static func axElement(_ raw: CFTypeRef?) -> AXUIElement? {
        guard let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    private static func focusedElement(_ app: NSRunningApplication) -> AXUIElement? {
        axElement(value(applicationElement(app), kAXFocusedUIElementAttribute))
    }

    private static func inspect(_ app: NSRunningApplication) -> Window? {
        let root = applicationElement(app)
        AXUIElementSetMessagingTimeout(root, 0.3)
        AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        guard let window = axElement(value(root, kAXFocusedWindowAttribute))
                ?? axElement(value(root, kAXMainWindowAttribute)) else { return nil }
        var elements = [window]
        var index = 0
        while index < elements.count, elements.count < 1600 {
            let children = value(elements[index], kAXChildrenAttribute) as? [AXUIElement] ?? []
            elements.append(contentsOf: children.prefix(1600 - elements.count))
            index += 1
        }
        return Window(window: window, frame: elementFrame(window), elements: elements)
    }

    private static func matches(_ target: ConversationTelemetry, in current: Window,
                                conversations: [ConversationTelemetry]) -> Bool {
        if let id = visibleConversationID(in: current) {
            return id == target.conversationId
        }
        return matchesTitle(target.title, in: current, uniqueIn: conversations)
    }

    private static func visibleConversationID(in current: Window) -> String? {
        let ids = Set(current.elements.compactMap { element -> String? in
            let role = value(element, kAXRoleAttribute) as? String
            guard role == "AXWebArea" || role == kAXWindowRole else { return nil }
            let attribute = value(element, kAXURLAttribute)
            let raw = (attribute as? URL)?.absoluteString ?? (attribute as? String) ?? ""
            return conversationID(in: raw)
        })
        return ids.count == 1 ? ids.first : nil
    }

    static func conversationID(in raw: String, deepLinkOnly: Bool = false) -> String? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased() else { return nil }
        let fragmentPath = url.fragment.flatMap { fragment in
            fragment.hasPrefix("/") ? URL(string: "app://-" + fragment)?.pathComponents : nil
        }
        let path = (fragmentPath ?? url.pathComponents).filter { $0 != "/" }
        let candidate: String
        if scheme == "codex", url.host?.lowercased() == "threads", path.count == 1 {
            candidate = path[0]
        } else if !deepLinkOnly, ["http", "https", "app", "file"].contains(scheme),
                  let route = path.firstIndex(where: { ["local", "thread", "threads"].contains($0) }),
                  path.indices.contains(route + 1) {
            candidate = path[route + 1]
        } else {
            return nil
        }
        guard candidate.range(of: "^" + CodexTelemetryStore.idPattern + "$",
                              options: [.regularExpression, .caseInsensitive]) != nil else { return nil }
        return candidate.lowercased()
    }

    private static func copyVisibleConversationID(_ app: NSRunningApplication, window: AXUIElement,
                                                   completion: @escaping (String?) -> Void) {
        let pasteboard = NSPasteboard.general
        let revision = pasteboard.changeCount
        let original = pasteboard.pasteboardItems ?? []
        var saved: [NSPasteboardItem] = []
        for item in original {
            let copy = NSPasteboardItem()
            for type in item.types {
                guard let contents = item.data(forType: type), copy.setData(contents, forType: type) else {
                    completion(nil)
                    return
                }
            }
            saved.append(copy)
        }
        guard frontmost(app), pasteboard.changeCount == revision else {
            completion(nil)
            return
        }

        // The default "Copy chat deep link" shortcut. It doesn't touch the composer.
        postKey(kVK_ANSI_L, to: app, flags: [.maskCommand, .maskAlternate])
        let deadline = Date().addingTimeInterval(0.85)
        func waitForCopy() {
            let changed = pasteboard.changeCount
            if changed == revision {
                if Date() < deadline {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.06, execute: waitForCopy)
                } else {
                    completion(nil)
                }
                return
            }

            let text = pasteboard.string(forType: .string) ?? ""
            let id = conversationID(in: text, deepLinkOnly: true)
            guard let id, changed > revision, pasteboard.changeCount == changed else {
                completion(nil)
                return
            }
            pasteboard.clearContents()
            if !saved.isEmpty { pasteboard.writeObjects(saved) }
            guard frontmost(app),
                  let focused = axElement(value(applicationElement(app), kAXFocusedWindowAttribute)),
                  CFEqual(focused, window) else {
                completion(nil)
                return
            }
            completion(id)
        }
        waitForCopy()
    }

    private static func matchesTitle(_ title: String, in current: Window,
                                     uniqueIn conversations: [ConversationTelemetry]) -> Bool {
        guard !title.isEmpty, conversations.filter({ $0.title == title }).count == 1 else { return false }
        let expected = title.trimmingCharacters(in: whitespace)
        if (value(current.window, kAXTitleAttribute) as? String)?.trimmingCharacters(in: whitespace) == expected {
            return true
        }
        guard let frame = current.frame else { return false }
        return current.elements.contains { element in
            let role = value(element, kAXRoleAttribute) as? String
            guard role == kAXHeadingRole || role == kAXButtonRole || role == kAXStaticTextRole,
                  titleStrings(element).contains(expected),
                  let rect = elementFrame(element) else { return false }
            return rect.minY >= frame.minY && rect.midY < frame.minY + 128
                && rect.midX >= frame.minX + min(200, frame.width * 0.24)
        }
    }

    private static func findComposer(in current: Window, near oldFrame: CGRect? = nil) -> AXUIElement? {
        guard let frame = current.frame else { return nil }
        let editors = current.elements.compactMap { element -> (AXUIElement, CGRect)? in
            let role = value(element, kAXRoleAttribute) as? String
            guard [kAXTextAreaRole, kAXComboBoxRole, kAXTextFieldRole].contains(role ?? ""),
                  value(element, kAXEnabledAttribute) as? Bool != false,
                  let rect = elementFrame(element), rect.width >= 160, rect.height > 10,
                  frame.contains(CGPoint(x: rect.midX, y: rect.midY)),
                  rect.midY > frame.minY + frame.height * 0.48,
                  oldFrame.map({ $0.insetBy(dx: -24, dy: -24).intersects(rect) }) != false
            else { return nil }
            return (element, rect)
        }
        return editors.sorted { $0.1.maxY > $1.1.maxY }.first { editorText($0.0) != nil }?.0
    }

    private static let optionRoles: Set<String> = [
        kAXButtonRole, kAXMenuItemRole, kAXRowRole, kAXRadioButtonRole,
        "AXMenuListOption", "AXListBoxOption", "AXOption", "AXListItem",
    ]

    private static func isSuggestionList(_ element: AXUIElement, near frame: CGRect) -> Bool {
        let role = value(element, kAXRoleAttribute) as? String
        guard [kAXListRole, "AXListBox", kAXMenuRole, "AXMenuListPopup"].contains(role ?? ""),
              let rect = elementFrame(element), rect.width > 0, rect.height > 0 else { return false }
        return rect.maxX > frame.minX && rect.minX < frame.maxX
            && rect.maxY >= frame.minY - 110 && rect.minY <= frame.maxY + 110
    }

    private static func activeOptions(in composer: AXUIElement) -> [AXUIElement] {
        let owns = value(composer, "AXOwns")
        if let element = axElement(owns) { return [element] }
        return owns as? [AXUIElement] ?? []
    }

    private static func isActiveOption(_ item: AXUIElement, in composer: AXUIElement) -> Bool {
        activeOptions(in: composer).contains { CFEqual($0, item) }
    }

    private static func hasComposerFocus(_ focused: AXUIElement, composer: AXUIElement, frame: CGRect) -> Bool {
        if isActiveOption(focused, in: composer) { return true }
        var ancestor: AXUIElement? = focused
        for _ in 0..<8 {
            guard let element = ancestor else { return false }
            if CFEqual(element, composer) || isSuggestionList(element, near: frame) { return true }
            ancestor = axElement(value(element, kAXParentAttribute))
        }
        return false
    }

    private static func commandMenu(in current: Window, editor: AXUIElement, frame: CGRect) -> [AXUIElement] {
        let linked = value(editor, kAXLinkedUIElementsAttribute) as? [AXUIElement] ?? []
        let lists = linked.filter { isSuggestionList($0, near: frame) }
        let nearby = lists.isEmpty ? current.elements.filter { isSuggestionList($0, near: frame) } : lists
        return nearby.flatMap { descendants(of: $0, depth: 4) }
    }

    private static func descendants(of parent: AXUIElement, depth: Int) -> [AXUIElement] {
        guard depth > 0, let children = value(parent, kAXChildrenAttribute) as? [AXUIElement] else { return [] }
        return children + children.flatMap { descendants(of: $0, depth: depth - 1) }
    }

    private static func command(in elements: [AXUIElement]) -> AXUIElement? {
        elements.first { element in
            let role = value(element, kAXRoleAttribute) as? String
            let id = value(element, "AXDOMIdentifier") as? String
            let isSelectableText = role == kAXStaticTextRole && value(element, kAXSelectedAttribute) != nil
            guard optionRoles.contains(role ?? "") || isSelectableText || id?.range(of: #"-option-\d+$"#, options: .regularExpression) != nil,
                  value(element, kAXEnabledAttribute) as? Bool != false else { return false }
            return hasCompactLabel(element)
        }
    }

    private static func hasCompactLabel(_ element: AXUIElement) -> Bool {
        titleStrings(element).contains(where: isCompactLabel) || descendants(of: element, depth: 3).contains { child in
            value(child, kAXRoleAttribute) as? String == kAXStaticTextRole
                && titleStrings(child).contains(where: isCompactLabel)
        }
    }

    private static func isCompactLabel(_ text: String) -> Bool {
        let label = text.lowercased().replacingOccurrences(of: "’", with: "'")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return commandNames.contains(label) || label.hasPrefix("compact this chat's context")
            || label.hasPrefix("compact compact this chat") || label.hasPrefix("压缩此对话的上下文")
            || label.hasPrefix("压缩 压缩此对话") || label.hasPrefix("压缩此聊天的上下文")
            || label.hasPrefix("压缩 压缩此聊天") || label.hasPrefix("壓縮這個聊天的上下文")
    }

    private static func clickCommand(_ item: AXUIElement, app: NSRunningApplication) -> Bool {
        guard frontmost(app) else { return false }
        AXUIElementPerformAction(item, "AXScrollToVisible" as CFString)
        guard let rect = elementFrame(item), rect.width > 0, rect.height > 0 else { return false }
        let point = CGPoint(x: rect.midX, y: rect.midY)
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(applicationElement(app), Float(point.x), Float(point.y), &hit) == .success
        else { return false }
        for _ in 0..<8 {
            guard let element = hit else { return false }
            if CFEqual(element, item) {
                click(point, app: app, toFrontmostWindow: true)
                return true
            }
            hit = axElement(value(element, kAXParentAttribute))
        }
        return false
    }

    private static func titleStrings(_ element: AXUIElement) -> [String] {
        [kAXTitleAttribute, kAXDescriptionAttribute, kAXValueAttribute, kAXHelpAttribute].compactMap {
            (value(element, $0) as? String)?.trimmingCharacters(in: whitespace)
        }
    }

    private static func editorText(_ editor: AXUIElement) -> String? {
        if let content = value(editor, kAXValueAttribute) as? String {
            return content.trimmingCharacters(in: whitespace)
        }
        return (value(editor, kAXNumberOfCharactersAttribute) as? Int) == 0 ? "" : nil
    }

    private static func focus(_ editor: AXUIElement, app: NSRunningApplication) {
        if AXUIElementSetAttributeValue(editor, kAXFocusedAttribute as CFString, kCFBooleanTrue) == .success,
           let focused = focusedElement(app), CFEqual(focused, editor) { return }
        if let rect = elementFrame(editor) {
            click(CGPoint(x: rect.minX + 20, y: rect.midY), app: app)
        }
    }

    private static func click(_ point: CGPoint, app: NSRunningApplication, toFrontmostWindow: Bool = false) {
        guard frontmost(app) else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        let cursor = CGEvent(source: nil)?.location
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point,
                                      mouseButton: .left) else { continue }
            if toFrontmostWindow {
                event.post(tap: .cghidEventTap)
            } else {
                event.postToPid(app.processIdentifier)
            }
        }
        if toFrontmostWindow, let cursor {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                CGEvent(mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: cursor,
                        mouseButton: .left)?.post(tap: .cghidEventTap)
            }
        }
    }

    private static func postKey(_ code: Int, to app: NSRunningApplication, flags: CGEventFlags = []) {
        guard frontmost(app) else { return }
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(code), keyDown: down) else { continue }
            event.flags = flags
            event.post(tap: .cghidEventTap)
        }
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var result: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &result) == .success ? result : nil
    }

    private static func elementFrame(_ element: AXUIElement) -> CGRect? {
        guard let pos = value(element, kAXPositionAttribute), CFGetTypeID(pos) == AXValueGetTypeID(),
              let dimensions = value(element, kAXSizeAttribute), CFGetTypeID(dimensions) == AXValueGetTypeID()
        else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(pos as! AXValue, .cgPoint, &point),
              AXValueGetValue(dimensions as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }
}
