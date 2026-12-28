import AppKit
import SwiftUI
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

/// A window that stays where it is put. The Mac moves every other window back onto the screen, into the way of whoever runs the tests.
private final class FarWindow: NSWindow {
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

/// The real window, far outside the screen, used the way a person uses it: buttons are pressed, text is typed, rows are clicked, keys are
/// hit, context menus are opened and songs are dragged. Set ECHO_PICTURES to a folder to get a picture of every page.
@MainActor final class TestWindow {
    let store: Store
    let window: NSWindow
    /// The testing library lets go of a finished test on any thread, but a window may only disappear on the main one. So they all stay.
    private static var windows: [NSWindow] = []

    init(_ store: Store) {
        _ = NSApplication.shared
        for old in Self.windows { old.orderOut(nil) }
        self.store = store
        store.player.isMuted = true  // nobody who runs the tests wants to hear them
        window = FarWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 1240, height: 800), styleMask: [.titled, .resizable], backing: .buffered,
            defer: false)
        window.isReleasedWhenClosed = false
        Self.windows.append(window)
        window.contentView = NSHostingView(rootView: MainWindow(store: store))
        window.orderBack(nil)
    }

    // MARK: looking

    /// Draws the window as it is now.
    @discardableResult func draw(_ name: String) async throws -> NSBitmapImageRep {
        try await Task.sleep(for: .milliseconds(60))
        let view = try #require(window.contentView)
        view.layoutSubtreeIfNeeded()
        let picture = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: picture)
        if let place = ProcessInfo.processInfo.environment["ECHO_PICTURES"] {
            try picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: place / name + ".png"))
        }
        return picture
    }

    /// Whether anything is drawn besides the background.
    func isEmpty(_ picture: NSBitmapImageRep) -> Bool {
        var seen: Set<NSColor> = []
        for x in stride(from: 5, to: picture.pixelsWide, by: 23) {
            for y in stride(from: 5, to: picture.pixelsHigh, by: 3) { if let color = picture.colorAt(x: x, y: y) { seen.insert(color) } }
        }
        return seen.count < 6
    }

    func find<T: NSView>(_ kind: T.Type, where isRight: (T) -> Bool = { _ in true }) -> T? {
        var next = [window.contentView].compactMap { $0 }
        while !next.isEmpty {
            let view = next.removeFirst()
            if let match = view as? T, isRight(match) { return match }
            next = view.subviews + next
        }
        return nil
    }

    /// Everything of one kind that VoiceOver finds in the window, with its name.
    func elements(_ roles: NSAccessibility.Role...) throws -> [(name: String, element: AnyObject)] {
        // Otherwise SwiftUI doesn't tell anybody what is in the window.
        _ = NSApp.perform(NSSelectorFromString("accessibilitySetValue:forAttribute:"), with: true, with: "AXEnhancedUserInterface")
        window.contentView?.layoutSubtreeIfNeeded()
        var found: [(String, AnyObject)] = []
        var next: [AnyObject] = [try #require(window.contentView)]
        while !next.isEmpty {
            let element = next.removeFirst()
            let role = element.accessibilityRole?()
            if role == .scrollBar { continue }
            if let role, roles.contains(role) {
                found.append((element.accessibilityLabel?() ?? element.accessibilityTitle?() ?? "", element))
            }
            next = (element.accessibilityChildren?() ?? []).map { $0 as AnyObject } + next
        }
        return found
    }

    /// The names of all buttons that are in the window now.
    func buttons() throws -> [String] { try elements(.button).map(\.name) }

    /// Whether a button is there and can be used.
    func canPress(_ name: String) throws -> Bool {
        try elements(.button).contains { $0.name == name && $0.element.isAccessibilityEnabled?() == true }
    }

    /// Everything that is written in the window, outside the lists.
    func texts() throws -> [String] {
        try elements(.staticText, NSAccessibility.Role(rawValue: "AXHeading")).flatMap {
            [$0.name, ($0.element as? NSObject)?.value(forKey: "accessibilityValue") as? String ?? ""]
        }
        .filter { !$0.isEmpty }
    }

    /// Waits until the window says something with these words.
    func sees(_ words: String, _ location: SourceLocation = #_sourceLocation) async throws {
        var all: [String] = []
        try? await wait(words) {
            all = (try? texts()) ?? []
            return all.contains { $0.contains(words) }
        }
        #expect(all.contains { $0.contains(words) }, "nothing says “\(words)” in \(all)", sourceLocation: location)
    }

    // MARK: buttons and text

    /// Presses a button like a person does: only when it is there and can be used. On a busy Mac that can take a moment.
    /// - Parameter waits: Whether to wait until the app has done what the button started.
    func press(_ name: String, waits: Bool = true, _ location: SourceLocation = #_sourceLocation) async throws {
        try await Task.sleep(for: .milliseconds(60))
        var button: AnyObject?
        try? await wait(name) {
            button = (try? elements(.button))?.last { $0.name == name }?.element
            return button?.isAccessibilityEnabled?() == true
        }
        let names = try buttons()
        let found = try #require(button, "no “\(name)” in \(names)", sourceLocation: location)
        #expect(found.isAccessibilityEnabled?() == true, "“\(name)” can't be used now", sourceLocation: location)
        #expect(found.accessibilityPerformPress?() == true, sourceLocation: location)
        if waits { try await rest() }
    }

    /// Ticks a checkbox, or takes the tick away.
    func tick(_ name: String, _ location: SourceLocation = #_sourceLocation) async throws {
        let boxes = try elements(.checkBox)
        let box = try #require(
            boxes.first { $0.name.hasPrefix(name) }?.element, "no “\(name)” in \(boxes.map(\.name))", sourceLocation: location)
        #expect(box.accessibilityPerformPress?() == true, sourceLocation: location)
        try await rest()
    }

    func isTicked(_ name: String, _ location: SourceLocation = #_sourceLocation) throws -> Bool {
        let boxes = try elements(.checkBox)
        let box = try #require(
            boxes.first { $0.name.hasPrefix(name) }?.element, "no “\(name)” in \(boxes.map(\.name))", sourceLocation: location)
        return ((box as? NSObject)?.value(forKey: "accessibilityValue") as? NSNumber)?.boolValue == true
    }

    /// The Return key. It presses the main button of whatever is in front.
    func hitReturn(_ location: SourceLocation = #_sourceLocation) async throws {
        try await Task.sleep(for: .milliseconds(60))
        #expect(window.performKeyEquivalent(with: keyEvent(36, "\r", [])), "no button answers Return", sourceLocation: location)
        try await rest()
    }

    /// The Escape key, the way it comes from the keyboard: the app sees it first, then whatever has the keyboard.
    /// - Parameter place: The window the key is pressed in, when it is not this one.
    func hitEscape(in place: NSWindow? = nil) async throws {
        try await Task.sleep(for: .milliseconds(60))
        let key = NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: (place ?? window).windowNumber, context: nil,
            characters: "\u{1B}", charactersIgnoringModifiers: "\u{1B}", isARepeat: false, keyCode: 53)!
        // The app sends a key on to the window that has the keyboard, unless something of its own took the key first.
        (place ?? window).makeKey()
        NSApplication.shared.sendEvent(key)
        try await rest()
    }

    /// The Mac's own window for choosing a file or a folder, as far as the app decides what it says and offers.
    ///
    /// In a window that is not on the screen only the first one ever opens, so a test that wants to see another one makes a new window for
    /// the same store. And it is closed the way the app closes it, by taking away what asked for it: its own Cancel button would end the
    /// run loop that the tests live on.
    func fileDialog(_ location: SourceLocation = #_sourceLocation) async throws -> NSOpenPanel {
        var panel: NSOpenPanel?
        try? await wait("the file dialog") {
            panel = window.attachedSheet as? NSOpenPanel
            return panel != nil
        }
        return try #require(panel, "no file dialog is open", sourceLocation: location)
    }

    /// Writes something else into a text field.
    func type(_ text: String, into name: String) async throws {
        var place: NSTextField?
        try await wait("the field “\(name)”") {
            _ = try? elements(.textField)  // SwiftUI gives its fields their names only once something like VoiceOver asks
            place = find(NSTextField.self) { $0.isEditable && $0.accessibilityLabel() == name }
            return place != nil
        }
        let field = try #require(place)
        #expect(window.makeFirstResponder(field))
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.selectAll(nil)
        editor.insertText(text, replacementRange: editor.selectedRange())
    }

    /// A menu bar item, used like a person does: only when it isn't greyed out.
    func menu(_ command: MenuCommand, _ location: SourceLocation = #_sourceLocation) async throws {
        #expect(store.can(command), "“\(store.title(of: command))” is greyed out", sourceLocation: location)
        store.perform(command)
        try await rest()
    }

    /// Lets the window finish what was started.
    func rest() async throws {
        try await Task.sleep(for: .milliseconds(60))
        try await settled(store)
        try await Task.sleep(for: .milliseconds(60))
    }

    // MARK: lists

    /// One of the lists, by the name VoiceOver reads: "Library" is the sidebar.
    func list(_ name: String, _ location: SourceLocation = #_sourceLocation) async throws -> (
        table: ListTableView, controller: ListController
    ) {
        var table: ListTableView?
        try? await wait("the list “\(name)”") {
            window.contentView?.layoutSubtreeIfNeeded()
            table = find(ListTableView.self) { $0.accessibilityLabel() == name }
            return table?.controller != nil
        }
        let found = try #require(table, "no list “\(name)”", sourceLocation: location)
        return (found, try #require(found.controller, sourceLocation: location))
    }

    /// What the rows of a list say in their first column.
    func rows(of name: String) async throws -> [String] { try await list(name).controller.rows.map { $0.cells.first ?? "" } }

    private func index(_ text: String, _ controller: ListController, _ location: SourceLocation) throws -> Int {
        try #require(
            controller.rows.firstIndex { $0.cells.first == text }, "no row “\(text)” in \(controller.rows.map { $0.cells.first ?? "" })",
            sourceLocation: location)
    }

    /// Clicks rows so that they are selected, like with ⌘-click for more than one.
    func select(_ texts: [String], in name: String, _ location: SourceLocation = #_sourceLocation) async throws {
        let (table, controller) = try await list(name, location)
        let wanted = IndexSet(try texts.map { try index($0, controller, location) })
        _ = window.makeFirstResponder(table)
        table.selectRowIndexes(wanted, byExtendingSelection: false)
        try await rest()
    }

    /// One click on a row. In the sidebar this goes to that place.
    func click(_ text: String, in name: String, _ location: SourceLocation = #_sourceLocation) async throws {
        let (table, controller) = try await list(name, location)
        let row = try index(text, controller, location)
        _ = window.makeFirstResponder(table)
        table.selectRowIndexes([row], byExtendingSelection: false)
        controller.list.actions.click?(controller.rows[row].id)
        try await rest()
    }

    /// A double click on a row.
    func open(_ text: String, in name: String, _ location: SourceLocation = #_sourceLocation) async throws {
        let (table, controller) = try await list(name, location)
        let row = try index(text, controller, location)
        table.selectRowIndexes([row], byExtendingSelection: false)
        controller.list.actions.open?(controller.rows[row].id)
        try await rest()
    }

    /// A click on the title of a column.
    func sort(_ name: String, by column: String, _ location: SourceLocation = #_sourceLocation) async throws {
        let (table, controller) = try await list(name, location)
        let found = try #require(
            table.tableColumns.first { ($0.headerCell.stringValue) == column }, "no column “\(column)”", sourceLocation: location)
        controller.tableView(table, didClick: found)
        try await rest()
    }

    enum Key: UInt16 {
        case enter = 36
        case space = 49
        case delete = 51
        case left = 123
        case right = 124
    }

    /// A key, while a list has the keyboard.
    func hit(_ key: Key, in name: String, _ location: SourceLocation = #_sourceLocation) async throws {
        let (table, _) = try await list(name, location)
        #expect(window.makeFirstResponder(table), sourceLocation: location)
        table.keyDown(with: keyEvent(key.rawValue, " ", []))
        try await rest()
    }

    func keyEvent(_ code: UInt16, _ text: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSEvent {
        NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0, windowNumber: window.windowNumber, context: nil,
            characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code)!
    }

    /// The menu that a right click on a row opens.
    func contextMenu(of text: String, in name: String, _ location: SourceLocation = #_sourceLocation) async throws -> NSMenu {
        let (table, controller) = try await list(name, location)
        let row = try index(text, controller, location)
        table.scrollRowToVisible(row)
        let place = table.rect(ofRow: row)
        let click = try #require(
            NSEvent.mouseEvent(
                with: .rightMouseDown, location: table.convert(NSPoint(x: place.midX, y: place.midY), to: nil), modifierFlags: [],
                timestamp: 0, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1),
            sourceLocation: location)
        return try #require(table.menu(for: click), "no menu on “\(text)”", sourceLocation: location)
    }

    /// Chooses an entry of the menu that a right click on a row opens.
    func choose(_ entry: String, onRow text: String, in name: String, _ location: SourceLocation = #_sourceLocation) async throws {
        let menu = try await contextMenu(of: text, in: name, location)
        let item = try #require(
            menu.items.first { $0.title == entry }, "no “\(entry)” in \(menu.items.map(\.title))", sourceLocation: location)
        #expect(item.isEnabled, "“\(entry)” is greyed out", sourceLocation: location)
        menu.performActionForItem(at: menu.index(of: item))
        try await rest()
    }

    /// Drags the selected rows of one list onto a row of another one.
    /// - Returns: Whether the rows could be picked up and the row took them.
    @discardableResult
    func drag(from source: String, onto text: String, in target: String, _ location: SourceLocation = #_sourceLocation) async throws
        -> Bool
    {
        let (from, origin) = try await list(source, location)
        let (onto, destination) = try await list(target, location)
        let row = try index(text, destination, location)
        let carried = from.selectedRowIndexes.compactMap { origin.tableView(from, pasteboardWriterForRow: $0) }
        guard !carried.isEmpty else { return false }
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        board.clearContents()
        board.writeObjects(carried)
        let drag = Drag(from: from, board)
        guard destination.tableView(onto, validateDrop: drag, proposedRow: row, proposedDropOperation: .on) == .move else { return false }
        let isTaken = destination.tableView(onto, acceptDrop: drag, row: row, dropOperation: .on)
        try await rest()
        return isTaken
    }
}

/// What a list is told about songs that are dragged over it.
private final class Drag: NSObject, NSDraggingInfo {
    let source: NSTableView
    let board: NSPasteboard
    init(from source: NSTableView, _ board: NSPasteboard) {
        self.source = source
        self.board = board
    }
    var draggingDestinationWindow: NSWindow? { source.window }
    var draggingSourceOperationMask: NSDragOperation { .move }
    var draggingLocation: NSPoint { .zero }
    var draggedImageLocation: NSPoint { .zero }
    var draggedImage: NSImage? { nil }
    var draggingPasteboard: NSPasteboard { board }
    var draggingSource: Any? { source }
    var draggingSequenceNumber: Int { 1 }
    func slideDraggedImage(to screenPoint: NSPoint) {}
    var draggingFormation = NSDraggingFormation.default
    var animatesToDestination = false
    var numberOfValidItemsForDrop = 1
    func enumerateDraggingItems(
        options: NSDraggingItemEnumerationOptions = [], for view: NSView?, classes: [AnyClass],
        searchOptions: [NSPasteboard.ReadingOptionKey: Any] = [:],
        using block: @escaping (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void
    ) {}
    var springLoadingHighlight: NSSpringLoadingHighlight { .none }
    func resetSpringLoading() {}
}
