import AppKit
import AtollCore

/// The keyboard commands of the panes (list, panel, launch form, Today), shared by the island and the window.
@MainActor
struct KeyCommands {
    let model: IslandModel
    let settings: AppSettings

    /// kVK_ANSI_1…5: matched by key code because Shift turns the characters into !@#$%.
    private static let quickReplyKeyCodes: [UInt16] = [18, 19, 20, 21, 23]

    /// True when the key was used; `window` is the one showing the panes.
    func handle(_ event: NSEvent, in window: NSWindow) -> Bool {
        guard event.window === window else { return false }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let step = Self.navigationStep(event, flags: flags)
        if model.completionActive, let step {
            model.requestCompletionKey(step == .next ? .next : .previous)
            return true
        }
        if model.completionActive, flags.isDisjoint(with: [.command, .option, .control]) {
            let key: IslandModel.CompletionKey? = switch event.keyCode {
            case 48: flags.contains(.shift) ? .previous : .complete // Tab / ⇧Tab
            case 36, 76: flags.contains(.shift) ? nil : .accept   // Return / Enter
            case 53: .dismiss                                     // Esc
            default: nil
            }
            if let key {
                model.requestCompletionKey(key)
                return true
            }
        }
        if event.keyCode == 53 { // Esc
            model.escape()
            return true
        }
        if flags == .command, let chars = event.charactersIgnoringModifiers, let n = Int(chars), (1...9).contains(n) {
            if model.mode == .list || isPanel {
                model.jump(to: n)
                return true
            }
        }
        if model.mode == .list, flags == .command, let chars = event.charactersIgnoringModifiers?.lowercased(), chars == "y" || chars == "n" {
            model.respondToSelected(chars == "y" ? .allow : .deny)
            return true
        }
        if model.searchFieldFocused, model.canSearch, event.keyCode == 36 || event.keyCode == 76,
           flags.isDisjoint(with: [.command, .option, .control]),
           // Return also commits an input method's composition (Zhuyin, Pinyin…): leave that to the field.
           (window.firstResponder as? NSTextView)?.hasMarkedText() != true {
            model.stepSearch(forward: !flags.contains(.shift))
            return true
        }
        if isPanel, flags == .option, event.keyCode == 36 || event.keyCode == 76 {
            model.requestQueue()
            return true
        }
        if isPanel, flags == [.command, .shift], let index = Self.quickReplyKeyCodes.firstIndex(of: event.keyCode) {
            model.requestQuickReply(index)
            return true
        }
        if isPanel, flags == .command, let chars = event.charactersIgnoringModifiers {
            switch chars {
            case "=", "+": settings.adjustFontSize(1); return true
            case "-": settings.adjustFontSize(-1); return true
            case "0": settings.outputFontSize = 11; return true
            case "]": model.openNextWaiting(); return true
            case "f": model.openSearch(); return true
            default: break
            }
        }
        if model.mode == .list, let step {
            model.moveSelection(step == .next ? 1 : -1)
            return true
        }
        guard model.mode == .list, flags.isDisjoint(with: [.command, .option, .control]) else { return false }
        switch event.keyCode {
        case 36, 76: model.openSelected(); return true // Return / Enter
        case 48: model.cycleSpaceFilter(flags.contains(.shift) ? -1 : 1); return true // Tab / ⇧Tab
        default: return false
        }
    }

    private enum NavigationStep { case next, previous }

    /// ↓ / ⌃N and ↑ / ⌃P (readline-style). ⌃N / ⌃P are matched by character so other keyboard layouts work too.
    private static func navigationStep(_ event: NSEvent, flags: NSEvent.ModifierFlags) -> NavigationStep? {
        if flags.isDisjoint(with: [.command, .option, .control]) {
            switch event.keyCode {
            case 125: return .next     // ↓
            case 126: return .previous // ↑
            default: return nil
            }
        }
        guard flags.subtracting(.capsLock) == .control else { return nil }
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "n": return .next
        case "p": return .previous
        default: return nil
        }
    }

    private var isPanel: Bool {
        if case .panel = model.mode { return true }
        return false
    }
}
