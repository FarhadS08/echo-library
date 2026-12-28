import AppKit

/// Keys that have to be handled before the menus see them.
///
/// Some keys mean one thing in a list and another one in a text field: ⌘⌫ deletes a song or the text before the cursor, ⌘← goes to the
/// previous song or to the beginning of the line. While somebody is typing, the text always wins.
@MainActor
final class Keyboard {
    private var monitor: Any?
    private enum Key { static let escape: UInt16 = 53, delete: UInt16 = 51, left: UInt16 = 123, right: UInt16 = 124 }

    /// - Parameter onEscape: Gets the window in which the key was pressed. Says whether the key did something there.
    init(onEscape: @escaping (NSWindow?) -> Bool) {
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let isHandled = MainActor.assumeIsolated {
                if event.keyCode == Key.escape { return onEscape(event.window) }
                guard let text = event.window?.firstResponder as? NSTextView, text.isEditable else { return false }
                return Self.isHandled(event, by: text)
            }
            return isHandled ? nil : event
        }
    }

    static func isHandled(_ event: NSEvent, by text: NSTextView) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard modifiers.contains(.command), modifiers.isSubset(of: [.command, .shift]) else { return false }
        let isShifted = modifiers.contains(.shift)
        switch event.keyCode {
        case Key.delete: text.doCommand(by: #selector(NSResponder.deleteToBeginningOfLine(_:)))
        case Key.left:
            text.doCommand(
                by: isShifted
                    ? #selector(NSResponder.moveToLeftEndOfLineAndModifySelection(_:)) : #selector(NSResponder.moveToLeftEndOfLine(_:)))
        case Key.right:
            text.doCommand(
                by: isShifted
                    ? #selector(NSResponder.moveToRightEndOfLineAndModifySelection(_:)) : #selector(NSResponder.moveToRightEndOfLine(_:)))
        default:
            guard event.charactersIgnoringModifiers?.lowercased() == "z" else { return false }
            if isShifted { text.undoManager?.redo() } else { text.undoManager?.undo() }
        }
        return true
    }
}
