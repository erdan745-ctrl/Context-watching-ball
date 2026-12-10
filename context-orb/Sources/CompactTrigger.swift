import AppKit
import ApplicationServices
import Carbon.HIToolbox
import Foundation

enum CompactTriggerResult {
    case sent(targetLabel: String)
    case needsAccessibility
    case appNotRunning
    case sidePanelNotOpen
    case focusFailed
}

final class CompactTrigger {
    static func isAccessibilityTrusted(prompt: Bool = false) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    static func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func triggerCompact(
        preferSideQuestion: Bool,
        completion: @escaping (CompactTriggerResult) -> Void
    ) {
        // 1. Check macOS Accessibility permission
        guard isAccessibilityTrusted(prompt: true) else {
            let pb = NSPasteboard.general
            pb.clearContents()
            pb.setString("/compact", forType: .string)
            completion(.needsAccessibility)
            return
        }

        // 2. Locate running Antigravity instance
        guard let targetApp = AntigravityInspector.findTargetApp() else {
            completion(.appNotRunning)
            return
        }

        let targetBundle = targetApp.bundleIdentifier
        let alreadyFrontmost = (NSWorkspace.shared.frontmostApplication?.bundleIdentifier == targetBundle)

        // 3. Pre-inspect BEFORE activating or sending any shortcut!
        // Because our floating panel is .nonactivatingPanel, the user's cursor may ALREADY be
        // inside the /btw composer or the main composer.
        let preInspect = AntigravityInspector.inspect(app: targetApp, collectTexts: false)

        // Fast-path: Antigravity is already frontmost AND cursor is ALREADY inside a composer
        // that either is the /btw composer (never steal it with Cmd+L!) or matches the target pane.
        if alreadyFrontmost, let insp = preInspect, insp.focusedIsComposer {
            if insp.focusedInSidePanel {
                // User explicitly has cursor inside the /btw composer -> type directly!
                typeAndSubmitCompact(targetBundle: targetBundle) { ok in
                    completion(ok ? .sent(targetLabel: "/btw") : .focusFailed)
                }
                return
            }
            if !preferSideQuestion && insp.focusedInMainPane {
                typeAndSubmitCompact(targetBundle: targetBundle) { ok in
                    completion(ok ? .sent(targetLabel: "主对话") : .focusFailed)
                }
                return
            }
        }

        // Otherwise, activate Antigravity first (if not already frontmost) and target the exact composer
        if !alreadyFrontmost {
            if #available(macOS 14.0, *) {
                targetApp.activate()
            } else {
                targetApp.activate(options: [.activateIgnoringOtherApps])
            }
        }

        let activationDelay: TimeInterval = alreadyFrontmost ? 0.04 : 0.15
        DispatchQueue.main.asyncAfter(deadline: .now() + activationDelay) {
            guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == targetBundle else {
                completion(.focusFailed)
                return
            }

            let insp = AntigravityInspector.inspect(app: targetApp, collectTexts: false) ?? preInspect

            // Case A: User wants /btw (either orb is tracking a [btw] session, or cursor was in right panel)
            let targetIsBtw = preferSideQuestion || (insp?.focusedInSidePanel == true && insp?.sideComposer != nil)
            if targetIsBtw {
                if let btw = insp?.sideComposer {
                    focusComposer(btw)
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                        typeAndSubmitCompact(targetBundle: targetBundle) { ok in
                            completion(ok ? .sent(targetLabel: "/btw") : .focusFailed)
                        }
                    }
                    return
                } else {
                    // Safety guard: DO NOT fall back to Cmd+L (which would compact the wrong main chat!)
                    completion(.sidePanelNotOpen)
                    return
                }
            }

            // Case B: User wants Main Chat
            if let mainComp = insp?.mainComposer {
                focusComposer(mainComp)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                    typeAndSubmitCompact(targetBundle: targetBundle) { ok in
                        completion(ok ? .sent(targetLabel: "主对话") : .focusFailed)
                    }
                }
            } else {
                // Fallback to official Antigravity shortcut Cmd+L when AX couldn't locate composer
                postKey(keyCode: CGKeyCode(kVK_ANSI_L), flags: .maskCommand)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) {
                    typeAndSubmitCompact(targetBundle: targetBundle) { ok in
                        completion(ok ? .sent(targetLabel: "主对话") : .focusFailed)
                    }
                }
            }
        }
    }

    private static func focusComposer(_ composer: ComposerInfo) {
        // 1. Standard AX focus request
        AXUIElementSetAttributeValue(composer.element, kAXFocusedAttribute as CFString, kCFBooleanTrue)

        // 2. Also perform a surgical click inside the composer's Quartz rect (Electron contenteditable
        //    editors reliably accept keyboard input after a click), then restore the user's cursor.
        let savedCursor = CGEvent(source: nil)?.location
        let clickPt = CGPoint(
            x: composer.frame.minX + min(48, max(16, composer.frame.width * 0.25)),
            y: composer.frame.midY
        )
        let src = CGEventSource(stateID: .combinedSessionState)
        if let down = CGEvent(mouseEventSource: src, mouseType: .leftMouseDown, mouseCursorPosition: clickPt, mouseButton: .left),
           let up = CGEvent(mouseEventSource: src, mouseType: .leftMouseUp, mouseCursorPosition: clickPt, mouseButton: .left) {
            down.post(tap: .cghidEventTap)
            up.post(tap: .cghidEventTap)
        }
        if let orig = savedCursor {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.04) {
                if let move = CGEvent(mouseEventSource: src, mouseType: .mouseMoved, mouseCursorPosition: orig, mouseButton: .left) {
                    move.post(tap: .cghidEventTap)
                }
            }
        }
    }

    /// Types `/compact` as genuine ASCII keystrokes (temporarily switching away from Chinese IME
    /// so `/` opens Antigravity's slash-command menu, then pressing Return to accept the `/compact`
    /// slash-command chip and Return again to submit it). Pasting via Cmd+V bypasses the slash
    /// tokenizer and only sends literal text.
    private static func typeAndSubmitCompact(
        targetBundle: String?,
        completion: @escaping (Bool) -> Void
    ) {
        typeCompactCommand(targetBundle: targetBundle) { typed, restoreIME in
            guard typed else {
                restoreIME()
                completion(false)
                return
            }
            postKey(keyCode: CGKeyCode(kVK_Return), flags: [])

            // Antigravity inserts a command chip, which needs a second Return to submit.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.26) {
                let ok = NSWorkspace.shared.frontmostApplication?.bundleIdentifier == targetBundle
                if ok { postKey(keyCode: CGKeyCode(kVK_Return), flags: []) }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.14, execute: restoreIME)
                completion(ok)
            }
        }
    }

    static func typeCompactCommand(targetBundle: String?,
                                   completion: @escaping (Bool, @escaping () -> Void) -> Void) {
        guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == targetBundle else {
            completion(false, {})
            return
        }
        // Save current keyboard input source (e.g., Chinese Pinyin) and switch temporarily to ASCII
        // so `/` does not turn into `、` and `compact` does not enter a Pinyin candidate bar.
        let savedSource = TISCopyCurrentKeyboardInputSource()?.takeRetainedValue()
        let asciiSource = findASCIICapableInputSource()
        if let ascii = asciiSource {
            TISSelectInputSource(ascii)
        }

        func restoreIME() {
            if let saved = savedSource {
                TISSelectInputSource(saved)
            }
        }

        let keys: [(CGKeyCode, UniChar)] = [
            (CGKeyCode(kVK_ANSI_Slash), 0x2F), // /
            (CGKeyCode(kVK_ANSI_C), 0x63),     // c
            (CGKeyCode(kVK_ANSI_O), 0x6F),     // o
            (CGKeyCode(kVK_ANSI_M), 0x6D),     // m
            (CGKeyCode(kVK_ANSI_P), 0x70),     // p
            (CGKeyCode(kVK_ANSI_A), 0x61),     // a
            (CGKeyCode(kVK_ANSI_C), 0x63),     // c
            (CGKeyCode(kVK_ANSI_T), 0x74),     // t
        ]

        let initialDelay: TimeInterval = (asciiSource != nil) ? 0.07 : 0.02
        let keyInterval: TimeInterval = 0.032

        for (idx, item) in keys.enumerated() {
            let t = initialDelay + Double(idx) * keyInterval
            DispatchQueue.main.asyncAfter(deadline: .now() + t) {
                guard NSWorkspace.shared.frontmostApplication?.bundleIdentifier == targetBundle else { return }
                postTypedASCIIKey(keyCode: item.0, unicodeChar: item.1)
            }
        }

        let afterTyping = initialDelay + Double(keys.count) * keyInterval

        // Give the slash-command picker time to filter before the caller confirms.
        DispatchQueue.main.asyncAfter(deadline: .now() + afterTyping + 0.32) {
            completion(NSWorkspace.shared.frontmostApplication?.bundleIdentifier == targetBundle, restoreIME)
        }
    }

    private static func findASCIICapableInputSource() -> TISInputSource? {
        if let src = TISCopyCurrentASCIICapableKeyboardInputSource()?.takeRetainedValue() {
            return src
        }
        let filter: [CFString: Any] = [
            kTISPropertyInputSourceCategory: kTISCategoryKeyboardInputSource!,
            kTISPropertyInputSourceIsASCIICapable: kCFBooleanTrue!,
            kTISPropertyInputSourceIsSelectCapable: kCFBooleanTrue!,
        ]
        if let list = TISCreateInputSourceList(filter as CFDictionary, false)?.takeRetainedValue() as? [TISInputSource] {
            return list.first
        }
        return nil
    }

    private static func postTypedASCIIKey(keyCode: CGKeyCode, unicodeChar: UniChar) {
        let src = CGEventSource(stateID: .combinedSessionState)
        var ch = unicodeChar
        if let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true) {
            down.flags = []
            down.keyboardSetUnicodeString(stringLength: 1, unicodeString: &ch)
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            up.flags = []
            up.keyboardSetUnicodeString(stringLength: 1, unicodeString: &ch)
            up.post(tap: .cghidEventTap)
        }
    }

    private static func postKey(keyCode: CGKeyCode, flags: CGEventFlags) {
        let src = CGEventSource(stateID: .combinedSessionState)
        if let down = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: true) {
            down.flags = flags
            down.post(tap: .cghidEventTap)
        }
        if let up = CGEvent(keyboardEventSource: src, virtualKey: keyCode, keyDown: false) {
            up.flags = flags
            up.post(tap: .cghidEventTap)
        }
    }
}
