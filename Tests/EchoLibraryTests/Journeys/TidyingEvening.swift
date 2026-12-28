import AppKit
import SwiftUI
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// One evening of tidying up: songs are moved, deleted, put back, thrown away and starred in every way the window offers, and taken
    /// back again. Each test is one part of that evening, with nothing but what a person has, and each looks at the files afterwards.
    @MainActor @Suite struct TidyingEvening {
        let home = TemporaryFolder()
        var music: String { home.path / "Music" }
        var card: String { home.path / "CARD" }
        private let bin = Bin()

        /// Stands for the Trash of the Mac. It can be told to stop taking files.
        private final class Bin: @unchecked Sendable {
            private let lock = NSLock()
            private var room: Int?

            /// From now on it takes this many files and refuses all others. Without a number it takes everything.
            func takeOnly(_ count: Int?) { lock.withLock { room = count } }

            func take(_ file: String, into folder: String) throws {
                let isFull = lock.withLock {
                    guard let left = room else { return false }
                    room = max(0, left - 1)
                    return left == 0
                }
                if isFull { throw CocoaError(.fileWriteUnknown) }
                try FileSystem.makeFolder(folder)
                try FileManager.default.moveItem(atPath: file, toPath: folder / file.fileName)
            }
        }

        private func fillMusic() {
            makeSong(music / "Rock/Alpha - One.mp3", "One", "Alpha", album: "First")
            makeSong(music / "Rock/Alpha - Two.mp3", "Two", "Alpha", album: "First")
            makeSong(music / "Rock/Live/Beta - Three.flac", "Three", "Beta", album: "Second", from: "untagged.flac")
            makeSong(music / "Pop/Çelik - Dört.m4a", "Dört", "Çelik", album: "Third", from: "untagged.m4a")
            makeSong(music / "Pop/Çelik - Beş.m4a", "Beş", "Çelik", album: "Third", from: "untagged.m4a")
            makeSong(music / "Jazz/Gamma - Six.mp3", "Six", "Gamma", album: "Fourth")
            makeSong(music / "Oldies/Eta - Seven.mp3", "Seven", "Eta", album: "Fifth")
            write(Fixture.bytes("sound.wav"), to: music / "Jazz/noise.wav")
            write(Array(repeating: 60, count: 900), to: music / "Jazz/broken.mp3")
        }

        /// Starts the app. Its settings are those of the last start.
        private func start(folder: String? = nil) -> TestWindow {
            let settings = home.makeSettings()
            if let folder { settings.set(folder, forKey: Store.Setting.library) }
            let (bin, trash) = (bin, home.path / "Trash")
            let store = Store(
                settings: settings, volumes: .only([card]), themes: themes(), memory: home.path / "memory",
                trash: { try bin.take($0, into: trash) })
            store.player.isMuted = true
            return TestWindow(store)
        }

        private func open() async throws -> TestWindow {
            let screen = start(folder: music)
            try await wait("the library opens") { screen.store.phase == .ready }
            return screen
        }

        /// The app is quit. Then it has let go of the music folder.
        private func quit(_ screen: TestWindow) async {
            await screen.store.engine?.close()
            screen.store.engine = nil
        }

        private func isOnDisk(_ path: String) -> Bool { FileSystem.exists(home.path / path) }

        /// The old places of the songs that wait in the hidden folder for removed songs.
        private func removedFiles() -> [String] {
            let folder = music / ".echo-library/removed"
            guard FileSystem.exists(folder) else { return [] }
            return content(of: folder).keys.map { $0.split(separator: "/").dropFirst().joined(separator: "/") }.sorted()
        }

        /// What lies directly in that hidden folder: one folder for every time something was deleted.
        private func removedFolders() -> [String] { (try? FileSystem.entries(of: music / ".echo-library/removed").map(\.name)) ?? [] }

        /// The starred songs as the app wrote them down, by their titles.
        private func starsOnDisk(_ store: Store) -> [String] {
            let ids = ((try? FileSystem.load([String].self, from: music / ".echo-library/favorites.json")) ?? nil) ?? []
            return ids.map { store.songsByID[$0]?.title ?? "?" }
        }

        // MARK: what a person sees

        /// The short message at the bottom of the window, and whether it offers to take the change back.
        private func says(_ text: String, undo: Bool, _ screen: TestWindow, _ location: SourceLocation = #_sourceLocation) async throws {
            try await screen.sees(text, location)
            #expect(screen.store.notice?.text == text, sourceLocation: location)
            #expect(try screen.canPress("Undo") == undo, "Undo next to “\(text)”", sourceLocation: location)
        }

        /// Waits until these rows of a list are the selected ones.
        private func isSelected(
            _ wanted: [String], in name: String, _ screen: TestWindow, _ location: SourceLocation = #_sourceLocation
        ) async throws {
            let (table, controller) = try await screen.list(name, location)
            var found: [String] = []
            try? await wait("the selection") {
                found = table.selectedRowIndexes.compactMap { controller.rows.indices.contains($0) ? controller.rows[$0].cells.first : nil }
                return found.sorted() == wanted.sorted()
            }
            #expect(found.sorted() == wanted.sorted(), sourceLocation: location)
        }

        /// What is written in the first column of a row, with the star that may stand before the title.
        private func written(_ title: String, in name: String, _ screen: TestWindow) async throws -> String? {
            let (table, controller) = try await screen.list(name)
            guard let row = controller.rows.firstIndex(where: { $0.cells.first == title }) else { return nil }
            return (table.view(atColumn: 0, row: row, makeIfNecessary: true) as? NSTableCellView)?.textField?.stringValue
        }

        /// The number behind a row of the sidebar.
        private func count(_ row: String, _ screen: TestWindow) async throws -> String? {
            try await screen.list("Library").controller.rows.first { $0.cells.first == row }?.cells.last
        }

        private func field(_ name: String, _ screen: TestWindow) throws -> NSTextField? {
            _ = try screen.elements(.textField)  // SwiftUI gives its fields their names only once something like VoiceOver asks
            return screen.find(NSTextField.self) { $0.isEditable && $0.accessibilityLabel() == name }
        }

        /// The folder that the editor shows for the chosen songs.
        private func folderLine(_ screen: TestWindow) throws -> String? {
            let texts = try screen.texts()
            return texts.firstIndex(of: "Folder").flatMap { texts.indices.contains($0 + 1) ? texts[$0 + 1] : nil }
        }

        // MARK: keys and the mouse

        /// The key that deletes forward. A list takes it like the Delete key.
        private func hitForwardDelete(in name: String, _ screen: TestWindow) async throws {
            let table = try await screen.list(name).table
            #expect(screen.window.makeFirstResponder(table))
            table.keyDown(with: screen.keyEvent(117, "\u{F728}", []))
            try await screen.rest()
        }

        /// The Escape key, until this window has heard it. The app listens for it in the whole program, and the windows of tests that
        /// ran before are still around there: one of them may have a panel open and take the key for itself.
        private func hitEscape(_ screen: TestWindow, _ location: SourceLocation = #_sourceLocation) async throws {
            for _ in 0..<50 where screen.store.panel != nil {
                NSApp.sendEvent(screen.keyEvent(53, "\u{1B}", []))
                try await screen.rest()
            }
            #expect(screen.store.panel == nil, "Escape doesn't close the panel", sourceLocation: location)
        }

        /// The middle of a button, as a place in the window.
        private func middle(of button: String, _ screen: TestWindow) throws -> NSPoint {
            let found = try #require(try screen.elements(.button).last { $0.name == button }?.element, "no “\(button)”")
            let frame = try #require((found as? NSObject)?.value(forKey: "accessibilityFrame") as? NSRect)
            return screen.window.convertPoint(fromScreen: NSPoint(x: frame.midX, y: frame.midY))
        }

        /// The place in the window where the text of a row begins.
        private func spot(onRow text: String, in name: String, _ screen: TestWindow) async throws -> NSPoint {
            let (table, controller) = try await screen.list(name)
            let row = try #require(controller.rows.firstIndex { $0.cells.first == text }, "no row “\(text)”")
            let frame = table.convert(table.rect(ofRow: row), to: nil)
            return NSPoint(x: frame.minX + 40, y: frame.midY)
        }

        private func isList(at point: NSPoint, _ screen: TestWindow) -> Bool { screen.window.contentView?.hitTest(point) is NSTableView }

        /// A click with the mouse on a place in the window, whatever is there. The window is told that it has the keyboard, like the
        /// window that a person works in. Otherwise the Mac takes the click for the one that only brings a window to the front.
        private func click(at point: NSPoint, _ screen: TestWindow, _ location: SourceLocation = #_sourceLocation) async throws {
            // A list waits until the mouse button is let go, and nobody is there to do that.
            try #require(!isList(at: point, screen), "a list would take this click", sourceLocation: location)
            screen.window.becomeKey()
            defer { screen.window.resignKey() }
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = try #require(
                    NSEvent.mouseEvent(
                        with: kind, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: screen.window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                        pressure: kind == .leftMouseDown ? 1 : 0), sourceLocation: location)
                screen.window.sendEvent(event)
                try await Task.sleep(for: .milliseconds(20))
            }
            try await screen.rest()
        }

        /// Removed songs are listed by the second in which they were deleted. What comes after this is deleted in a later one.
        private func nextSecond() async throws {
            let second = Int(Date().timeIntervalSince1970)
            try await wait("the next second") { Int(Date().timeIntervalSince1970) > second }
        }

        // MARK: moving

        @Test func droppingOnTheSidebar() async throws {
            fillMusic()
            makeSong(music / "Zeta - Zero.mp3", "Zero", "Zeta", album: "Loose")
            let screen = try await open()
            let store = screen.store
            let places = [
                "Cover Flow", "Favorites", "Artists", "Albums", "Songs", "Removed", "Can't be read", "Echo", "Jazz", "Oldies", "Pop",
                "Rock",
                "Not in a folder",
            ]
            #expect(try await screen.rows(of: "Library") == places)
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One", "Two"], in: "Songs")

            // Onto a folder: both songs move there.
            #expect(try await screen.drag(from: "Songs", onto: "Pop", in: "Library"))
            try await says("Moved 2 songs to Pop", undo: true, screen)
            #expect(isOnDisk("Music/Pop/Alpha - One.mp3") && isOnDisk("Music/Pop/Alpha - Two.mp3"))
            #expect(!isOnDisk("Music/Rock/Alpha - One.mp3") && !isOnDisk("Music/Rock/Alpha - Two.mp3"))
            #expect(try await count("Pop", screen) == "4")
            #expect(try await count("Rock", screen) == "1")
            try await isSelected(["One", "Two"], in: "Songs", screen)
            let moved = content(of: music)

            // Onto the folder they are in: nothing to do, and nothing to take back.
            #expect(try await screen.drag(from: "Songs", onto: "Pop", in: "Library"))
            try await says("Already in Pop", undo: false, screen)

            // Everything that is not a folder refuses them.
            for row in ["Cover Flow", "Artists", "Albums", "Songs", "Removed", "Can't be read", "Echo"] {
                #expect(try await !screen.drag(from: "Songs", onto: row, in: "Library"), "\(row) takes no songs")
            }
            #expect(content(of: music) == moved && store.title == "Songs" && store.panel == nil && store.removed.isEmpty)

            // Favorites gives them a star and leaves them where they are.
            #expect(try await screen.drag(from: "Songs", onto: "Favorites", in: "Library"))
            #expect(try await count("Favorites", screen) == "2")
            #expect(try await written("One", in: "Songs", screen) == "★ One")
            try await screen.select(["Two", "Six"], in: "Songs")
            #expect(try await screen.drag(from: "Songs", onto: "Favorites", in: "Library"))
            #expect(try await count("Favorites", screen) == "3", "a drop never takes a star away")
            #expect(content(of: music) == moved && store.title == "Songs")

            // A star is not a change that ⌘Z takes back. It takes back the move, and the stars stay.
            try await screen.menu(.undo)
            try await says("Undone", undo: false, screen)
            #expect(
                isOnDisk("Music/Rock/Alpha - One.mp3") && isOnDisk("Music/Rock/Alpha - Two.mp3") && !isOnDisk("Music/Pop/Alpha - One.mp3"))
            #expect(try await count("Favorites", screen) == "3")

            // A folder inside a folder, and the place outside of all folders.
            try await screen.open("Rock", in: "Library")
            #expect(try await screen.rows(of: "Library") == places.prefix(12) + ["Live", "Not in a folder"])
            try await screen.select(["One"], in: "Rock")
            #expect(try await screen.drag(from: "Rock", onto: "Live", in: "Library"))
            try await says("Moved 1 song to Rock › Live", undo: true, screen)
            #expect(isOnDisk("Music/Rock/Live/Alpha - One.mp3") && !isOnDisk("Music/Rock/Alpha - One.mp3"))
            try await screen.select(["Two"], in: "Rock")
            #expect(try await screen.drag(from: "Rock", onto: "Not in a folder", in: "Library"))
            try await says("Moved 1 song out of its folder", undo: true, screen)
            #expect(isOnDisk("Music/Alpha - Two.mp3") && !isOnDisk("Music/Rock/Alpha - Two.mp3"))
            #expect(try await count("Not in a folder", screen) == "2")
        }

        @Test func theMovePanel() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One", "Two", "Six"], in: "Songs")
            let chosen = store.picked
            let behind = [
                try await spot(onRow: "Artists", in: "Library", screen), try await spot(onRow: "Seven", in: "Songs", screen),
                try middle(of: "Delete", screen),
            ]
            #expect(isList(at: behind[0], screen) && isList(at: behind[1], screen))

            // ⇧⌘M
            #expect(MenuCommand.move.shortcut == KeyboardShortcut("m", modifiers: [.command, .shift]))
            try await screen.menu(.move)
            try await screen.sees("Move 3 songs to")
            #expect(try await screen.rows(of: "Folders") == ["Jazz", "Oldies", "Pop", "Rock", "Rock › Live", "Not in a folder"])
            #expect(try field("New folder", screen)?.placeholderAttributedString?.string == "Or a new folder, for example Rock/New")
            #expect(try screen.buttons() == ["Cancel", "Move"], "VoiceOver finds nothing but the panel")
            #expect(MenuCommand.allCases.filter(store.can) == [.playPause], "the menus only start and stop the music now")

            // Move is the main button, and it waits for a folder.
            #expect(try !screen.canPress("Move"))
            _ = screen.window.performKeyEquivalent(with: screen.keyEvent(36, "\r", []))
            try await screen.rest()
            #expect(store.panel != nil && content(of: music) == before)

            // Three ways out that change nothing: Cancel, Escape, and a click beside the panel.
            try await screen.select(["Pop"], in: "Folders")
            try await screen.press("Cancel")
            #expect(store.panel == nil)
            try await screen.menu(.move)
            try await screen.type("Somewhere", into: "New folder")
            try await hitEscape(screen)
            for place in behind {
                try await screen.menu(.move)
                try await screen.select(["Pop"], in: "Folders")
                #expect(!isList(at: place, screen), "the panel is in front of the lists")
                // What lies behind the panel gets nothing of the click: no other page, no other song, nothing deleted.
                try await click(at: place, screen)
                #expect(store.panel == nil && store.title == "Songs" && store.picked == chosen)
            }
            #expect(content(of: music) == before && !store.can(.undo) && store.removed.isEmpty)

            // A folder and Return. One of the three is there already.
            try await screen.menu(.move)
            try await screen.select(["Jazz"], in: "Folders")
            #expect(try screen.canPress("Move"))
            try await screen.hitReturn()
            #expect(store.panel == nil)
            try await says("Moved 2 songs to Jazz", undo: true, screen)
            #expect(Set(names(music / "Jazz")) == ["Alpha - One.mp3", "Alpha - Two.mp3", "Gamma - Six.mp3", "broken.mp3", "noise.wav"])
            #expect(!isOnDisk("Music/Rock/Alpha - One.mp3") && !isOnDisk("Music/Rock/Alpha - Two.mp3"))

            // A double click on a folder.
            try await screen.menu(.move)
            try await screen.open("Rock › Live", in: "Folders")
            #expect(store.panel == nil)
            try await says("Moved 3 songs to Rock › Live", undo: true, screen)
            #expect(
                names(music / "Rock") == ["Live/Alpha - One.mp3", "Live/Alpha - Two.mp3", "Live/Beta - Three.flac", "Live/Gamma - Six.mp3"])

            // A folder is chosen in the list and another one is typed: the typed one wins. It is there already, with a capital letter.
            try await screen.press("Move to…")
            try await screen.select(["Pop"], in: "Folders")
            try await screen.type(" oldies/Best ", into: "New folder")
            try await screen.press("Move")
            try await says("Moved 3 songs to Oldies › Best", undo: true, screen)
            #expect(
                names(music).filter { $0.lowercased().hasPrefix("oldies/") } == [
                    "Oldies/Best/Alpha - One.mp3", "Oldies/Best/Alpha - Two.mp3", "Oldies/Best/Gamma - Six.mp3", "Oldies/Eta - Seven.mp3",
                ])
            #expect(names(music / "Pop").count == 2 && names(music / "Rock") == ["Live/Beta - Three.flac"])
            #expect(try await count("Oldies", screen) == "4")
            try await screen.open("Oldies", in: "Library")
            #expect(try await count("Best", screen) == "3")

            // The message offers to take it back, and the new folder goes with it.
            try await screen.press("Undo")
            try await says("Undone", undo: false, screen)
            #expect(names(music / "Rock").count == 4 && !isOnDisk("Music/Oldies/Best"))
            #expect(try await !screen.rows(of: "Library").contains("Best"))

            // A click with the mouse does reach what is under it, when no panel is in front.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Seven"], in: "Songs")
            try await click(at: try middle(of: "Delete", screen), screen)
            try await says("Deleted Seven", undo: true, screen)
        }

        @Test func foldersThatAreRefused() async throws {
            fillMusic()
            try FileSystem.makeFolder(home.path / "Shelf")
            try FileManager.default.createSymbolicLink(atPath: music / "Elsewhere", withDestinationPath: home.path / "Shelf")
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            let one = Array(store.picked)

            let long = String(repeating: "long", count: 33)
            let card = "This folder name can't be used on the card: "
            let link = "Elsewhere is a link to another folder, so songs can't be moved there."
            // The panel says why and stays open with what was typed, so that the name can be corrected.
            try await screen.press("Move to…")
            for (typed, message) in [
                ("a:b", card + "a:b"), (".hidden", card + ".hidden"), ("Best of.app", card + "Best of.app"), (long, card + long),
                ("Rock/Live/what?", card + "what?"), ("Elsewhere", link), ("Elsewhere/Deeper", link),
            ] {
                try await screen.type(typed, into: "New folder")
                try await wait("the answer to the name before goes away with the next name") { store.panelProblem == nil }
                try await screen.press("Move")
                try await screen.sees(message)
                #expect(store.panelProblem == message && store.panel == .move(one, isPuttingBack: false))
                #expect(try screen.buttons() == ["Cancel", "Move"] && field("New folder", screen)?.stringValue == typed)
                #expect(content(of: music) == before && !store.can(.undo), "nothing moved for “\(typed)”")
            }
            #expect(names(home.path / "Shelf").isEmpty && !isOnDisk("Music/Rock/Live/what?"))

            // The corrected name is taken.
            try await screen.type("Rock/Live/what", into: "New folder")
            try await screen.press("Move")
            try await says("Moved 1 song to Rock › Live › what", undo: true, screen)
            #expect(store.panel == nil && store.panelProblem == nil && isOnDisk("Music/Rock/Live/what/Alpha - One.mp3"))

            // In a new Move panel nothing of the old answer is left.
            try await screen.select(["Two"], in: "Songs")
            try await screen.press("Move to…")
            try await screen.type("a:b", into: "New folder")
            try await screen.press("Move")
            try await screen.sees(card + "a:b")
            try await screen.press("Cancel")
            try await screen.press("Move to…")
            #expect(try store.panelProblem == nil && !screen.texts().contains(card + "a:b"))
            try await screen.press("Cancel")
        }

        @Test func nowhereATakenNameAndTheEditor() async throws {
            fillMusic()
            makeSong(music / "Pop/Gamma - Six.mp3", "Six", "Gamma", album: "Singles")  // another recording, and the file has the same name
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)

            // Into the folder where it is.
            try await screen.click("Jazz", in: "Library")
            try await screen.select(["Six"], in: "Jazz")
            try await screen.press("Move to…")
            try await screen.select(["Jazz"], in: "Folders")
            try await screen.press("Move")
            try await says("Already in Jazz", undo: false, screen)
            #expect(store.panel == nil && !store.can(.undo) && content(of: music) == before)

            // Into a folder that has a file with this name: it gets a number, and nothing is overwritten.
            try await screen.press("Move to…")
            try await screen.select(["Pop"], in: "Folders")
            try await screen.hitReturn()
            try await says("Moved 1 song to Pop", undo: true, screen)
            #expect(read(music / "Pop/Gamma - Six (2).mp3") == before["Jazz/Gamma - Six.mp3"])
            #expect(read(music / "Pop/Gamma - Six.mp3") == before["Pop/Gamma - Six.mp3"])
            #expect(!isOnDisk("Music/Jazz/Gamma - Six.mp3") && names(music).count == before.count)
            try await screen.press("Undo")
            #expect(content(of: music) == before, "back under its own name")

            // The editor has a button for moving too.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.sees("Edit song")
            #expect(try folderLine(screen) == "Rock")
            let buttons = try screen.elements(.button).filter { $0.name == "Move to…" }
            #expect(buttons.count == 2, "one below the list and one in the editor")
            try await screen.press("Move to…")
            try await screen.sees("Move 1 song to")
            try await screen.type("Rock/Live", into: "New folder")
            try await screen.hitReturn()
            try await says("Moved 1 song to Rock › Live", undo: true, screen)
            #expect(isOnDisk("Music/Rock/Live/Alpha - One.mp3") && !isOnDisk("Music/Rock/Alpha - One.mp3"))
            try await screen.sees("Edit song")
            #expect(store.isEditing)
            #expect(try folderLine(screen) == "Rock › Live")

            // Songs from two folders.
            try await screen.select(["One", "Dört"], in: "Songs")
            try await screen.sees("Edit 2 songs")
            #expect(try folderLine(screen) == "Different folders")
            try await screen.press("Move to…")
            try await screen.sees("Move 2 songs to")
            try await screen.open("Jazz", in: "Folders")
            #expect(isOnDisk("Music/Jazz/Alpha - One.mp3") && isOnDisk("Music/Jazz/Çelik - Dört.m4a"))
            try await screen.sees("Edit 2 songs")
            #expect(try folderLine(screen) == "Jazz")
        }

        // MARK: deleting

        @Test func deleting() async throws {
            fillMusic()
            makeSong(music / "Many/Delta - Solo.mp3", "Solo", "Delta", album: "Many")
            for i in 11...36 { makeSong(music / "Many/More/Delta - Song \(i).mp3", "Song \(i)", "Delta", album: "Many") }
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)
            try await screen.click("Songs", in: "Library")
            try await screen.sort("Songs", by: "Title")
            let byTitle = ["Beş", "Dört", "noise", "One", "Seven", "Six", "Solo"] + (11...36).map { "Song \($0)" } + ["Three", "Two"]
            #expect(try await screen.rows(of: "Songs") == byTitle)

            // The Delete key. The song now waits in a hidden folder of the music folder, and the row below is chosen.
            try await screen.select(["Three"], in: "Songs")
            try await screen.hit(.delete, in: "Songs")
            try await says("Deleted Three", undo: true, screen)
            #expect(removedFiles() == ["Rock/Live/Beta - Three.flac"] && !isOnDisk("Music/Rock/Live") && !isOnDisk("Trash"))
            try await isSelected(["Two"], in: "Songs", screen)

            // So the key can be hit again. This time it is the key that deletes forward. Below the last row there is none, so the one
            // above is chosen.
            try await hitForwardDelete(in: "Songs", screen)
            try await says("Deleted Two", undo: true, screen)
            try await isSelected(["Song 36"], in: "Songs", screen)

            // ⌘⌫, which is Delete in the Song menu.
            #expect(MenuCommand.delete.shortcut == KeyboardShortcut(.delete))
            try await screen.select(["Six"], in: "Songs")
            try await screen.menu(.delete)
            try await says("Deleted Six", undo: true, screen)

            // The button below the list.
            try await screen.select(["Dört", "Beş"], in: "Songs")
            try await screen.press("Delete")
            try await says("Deleted 2 songs", undo: true, screen)
            #expect(!isOnDisk("Music/Pop"))

            // A right click on a row that is not chosen is about that row.
            try await screen.select(["Seven"], in: "Songs")
            try await screen.choose("Delete", onRow: "One", in: "Songs")
            try await says("Deleted One", undo: true, screen)
            #expect(isOnDisk("Music/Oldies/Eta - Seven.mp3") && !isOnDisk("Music/Rock"))

            // Nothing is gone for good: every file lies under its old place, byte for byte.
            let gone = [
                "Jazz/Gamma - Six.mp3", "Pop/Çelik - Beş.m4a", "Pop/Çelik - Dört.m4a", "Rock/Alpha - One.mp3", "Rock/Alpha - Two.mp3",
                "Rock/Live/Beta - Three.flac",
            ]
            #expect(removedFiles() == gone && store.removed.count == 6 && removedFolders().count == 5)
            for (place, bytes) in content(of: music / ".echo-library/removed") {
                #expect(bytes == before[place.split(separator: "/").dropFirst().joined(separator: "/")], "\(place)")
            }
            #expect(names(music).count == before.count - 6 && !isOnDisk("Trash"))
            #expect(try await count("Removed", screen) == "6")

            // 25 songs at once go without a question.
            try await screen.open("Many", in: "Library")
            try await screen.click("More", in: "Library")
            let many = try await screen.rows(of: "Many › More")
            #expect(many == (11...36).map { "Song \($0)" })
            try await screen.select(Array(many.prefix(25)), in: "Many › More")
            try await screen.hit(.delete, in: "Many › More")
            try await says("Deleted 25 songs", undo: true, screen)
            #expect(store.panel == nil && names(music / "Many/More") == ["Delta - Song 36.mp3"])
            try await screen.press("Undo")
            #expect(names(music / "Many/More").count == 26)

            // 26 are asked about first, whichever way they are deleted.
            try await screen.select(many, in: "Many › More")
            try await hitForwardDelete(in: "Many › More", screen)
            try await screen.sees("Delete 26 songs?")
            try await screen.sees("They go to Removed, and you can put them back at any time. The card changes with the next update.")
            #expect(try screen.buttons() == ["Cancel", "Delete 26 songs"])
            // Return is not a yes here.
            _ = screen.window.performKeyEquivalent(with: screen.keyEvent(36, "\r", []))
            try await screen.rest()
            #expect(store.panel == .confirmRemoval(store.changeable) && names(music / "Many/More").count == 26)
            try await hitEscape(screen)
            try await screen.menu(.delete)
            try await screen.sees("Delete 26 songs?")
            try await screen.press("Cancel")
            try await screen.choose("Delete 26 songs", onRow: "Song 20", in: "Many › More")
            try await screen.sees("Delete 26 songs?")
            try await screen.press("Cancel")
            #expect(names(music / "Many/More").count == 26 && store.removed.count == 6)
            try await screen.press("Delete")
            try await screen.press("Delete 26 songs")
            try await says("Deleted 26 songs", undo: true, screen)

            // The folder is empty now and gone. The window shows the folder around it.
            #expect(!isOnDisk("Music/Many/More") && names(music / "Many") == ["Delta - Solo.mp3"])
            #expect(store.title == "Many")
            #expect(try await screen.rows(of: "Many") == ["Solo"])
            #expect(try await !screen.rows(of: "Library").contains("More"))

            // In Removed they are on top of the older ones.
            try await screen.click("Removed", in: "Library")
            let top = Array(try await screen.rows(of: "Removed").prefix(26))
            #expect(Set(top) == Set(many) && store.removed.count == 32)
            #expect(top == many, "songs that were deleted together stand as they stood in their list")
            try await screen.menu(.undo)
            try await says("Undone", undo: false, screen)
            #expect(names(music / "Many/More").count == 26 && store.removed.count == 6)
            for (place, bytes) in content(of: music / "Many") { #expect(bytes == before["Many" / place], "\(place)") }
        }

        // MARK: the list of removed songs

        @Test func theRemovedList() async throws {
            fillMusic()
            makeSong(music / "Pop/Gamma - Six.mp3", "Six", "Gamma", album: "Singles")  // another recording, and the file has the same name
            let screen = try await open()
            let (store, player) = (screen.store, screen.store.player)
            let before = content(of: music)

            // Nothing was deleted yet.
            try await screen.click("Removed", in: "Library")
            try await screen.sees("Nothing removed")
            try await screen.sees("Songs you delete wait here, and you can put them back.")
            #expect(try await count("Removed", screen) == "0")
            #expect(try !screen.canPress("Put back") && !screen.canPress("Move to the Trash…"))

            // Three deletions, one after the other.
            try await screen.click("Rock", in: "Library")
            try await screen.select(["One"], in: "Rock")
            try await screen.hit(.delete, in: "Rock")
            try await nextSecond()
            try await screen.click("Jazz", in: "Library")
            try await screen.select(["Six"], in: "Jazz")
            try await screen.hit(.delete, in: "Jazz")
            try await nextSecond()
            try await screen.click("Pop", in: "Library")
            try await screen.select(["Dört", "Beş"], in: "Pop")
            try await screen.press("Delete")
            try await says("Deleted 2 songs", undo: true, screen)

            // The newest are on top.
            try await screen.click("Removed", in: "Library")
            let rows = try await screen.rows(of: "Removed")
            #expect(Set(rows.prefix(2)) == ["Dört", "Beş"] && rows.suffix(2) == ["Six", "One"], "\(rows)")
            #expect(try await count("Removed", screen) == "4")
            try await screen.sees("4 songs, ")
            try await screen.sees("They stay on the drive until you move them to the Trash.")

            // Here songs can be listened to, put back and thrown away, and nothing else.
            #expect(try !screen.canPress("Move to the Trash…") && !screen.canPress("Put back"), "nothing is chosen yet")
            try await screen.select(["Six"], in: "Removed")
            #expect(try screen.canPress("Move to the Trash…") && screen.canPress("Put back"))
            #expect(Set(try screen.buttons()).isDisjoint(with: ["☆ Favorite", "★ Favorite", "Edit", "Move to…", "Delete"]))
            #expect(
                try await screen.contextMenu(of: "Six", in: "Removed").items.map(\.title) == [
                    "Play", "", "Put back", "Put back into…", "", "Move to the Trash…",
                ])
            for command in [MenuCommand.edit, .move, .favorite, .coverFlow, .delete] {
                #expect(!store.can(command), "“\(store.title(of: command))” is for songs that are not removed")
            }
            try await screen.hit(.delete, in: "Removed")
            try await hitForwardDelete(in: "Removed", screen)
            #expect(store.panel == nil && store.removed.count == 4, "the Delete keys do nothing here")
            for row in ["Favorites", "Jazz", "Rock"] {
                #expect(try await !screen.drag(from: "Removed", onto: row, in: "Library"), "a removed song can't be dragged to \(row)")
            }

            // A double click plays it from where it waits.
            try await screen.open("Six", in: "Removed")
            #expect(player.song?.title == "Six" && player.isPlaying)
            #expect(player.song?.file.contains("/.echo-library/removed/") == true)
            try await screen.hit(.space, in: "Removed")
            #expect(!player.isPlaying)

            // Back to where it was.
            try await screen.press("Put back")
            try await says("Put back 1 song", undo: true, screen)
            #expect(read(music / "Jazz/Gamma - Six.mp3") == before["Jazz/Gamma - Six.mp3"])
            #expect(try await screen.rows(of: "Removed").count == 3)
            #expect(player.song?.path == "Jazz/Gamma - Six.mp3" && player.song?.removed == nil, "the player follows the song to its place")
            try await screen.press("Undo")
            try await says("Undone", undo: false, screen)
            #expect(!isOnDisk("Music/Jazz/Gamma - Six.mp3") && store.removed.count == 4)

            // In the meantime another file got its old place and its name.
            try await screen.click("Pop", in: "Library")
            try await screen.select(["Six"], in: "Pop")
            #expect(try await screen.drag(from: "Pop", onto: "Jazz", in: "Library"))
            try await says("Moved 1 song to Jazz", undo: true, screen)
            try await screen.click("Removed", in: "Library")
            try await screen.choose("Put back", onRow: "Six", in: "Removed")
            try await says("Put back 1 song", undo: true, screen)
            #expect(read(music / "Jazz/Gamma - Six (2).mp3") == before["Jazz/Gamma - Six.mp3"], "it comes back with a number")
            #expect(read(music / "Jazz/Gamma - Six.mp3") == before["Pop/Gamma - Six.mp3"], "the other one is not overwritten")

            // Into another folder than the old one, and one that isn't there yet.
            try await screen.choose("Put back into…", onRow: "One", in: "Removed")
            try await screen.sees("Put back 1 song into")
            #expect(try await screen.rows(of: "Folders") == ["Jazz", "Oldies", "Rock", "Rock › Live", "Not in a folder"])
            #expect(try field("New folder", screen)?.placeholderAttributedString?.string == "Or a new folder, for example Rock/New")
            #expect(try screen.buttons() == ["Cancel", "Put back"])
            #expect(try !screen.canPress("Put back"))
            try await screen.type("Found/Again", into: "New folder")
            try await screen.hitReturn()
            try await says("Put back 1 song", undo: true, screen)
            #expect(
                read(music / "Found/Again/Alpha - One.mp3") == before["Rock/Alpha - One.mp3"] && !isOnDisk("Music/Rock/Alpha - One.mp3"))
            #expect(try await screen.rows(of: "Library").contains("Found"))
            try await screen.menu(.undo)
            #expect(!isOnDisk("Music/Found") && store.removed.count == 3)
            #expect(try await !screen.rows(of: "Library").contains("Found"))

            // Two at once, and then the last one.
            try await screen.select(["Dört", "Beş"], in: "Removed")
            #expect(
                try await screen.contextMenu(of: "Dört", in: "Removed").items.map(\.title) == [
                    "Play", "", "Put back 2 songs", "Put back into…", "", "Move 2 songs to the Trash…",
                ])
            try await screen.choose("Put back 2 songs", onRow: "Dört", in: "Removed")
            try await says("Put back 2 songs", undo: true, screen)
            try await screen.select(["One"], in: "Removed")
            try await screen.press("Put back")
            try await says("Put back 1 song", undo: true, screen)
            try await screen.sees("Nothing removed")

            // Everything is where it was, but for the two files with the same name.
            var after = before
            after["Jazz/Gamma - Six.mp3"] = before["Pop/Gamma - Six.mp3"]
            after["Jazz/Gamma - Six (2).mp3"] = before["Jazz/Gamma - Six.mp3"]
            after["Pop/Gamma - Six.mp3"] = nil
            #expect(content(of: music) == after)
            #expect(removedFolders().isEmpty && !isOnDisk("Trash"))
        }

        // MARK: the Trash

        @Test func theTrash() async throws {
            fillMusic()
            let screen = try await open()
            let (store, player) = (screen.store, screen.store.player)
            let before = content(of: music)
            try await screen.click("Songs", in: "Library")

            // One song is deleted and listened to once more.
            try await screen.select(["Three"], in: "Songs")
            try await screen.hit(.delete, in: "Songs")
            try await screen.click("Removed", in: "Library")
            try await screen.open("Three", in: "Removed")
            #expect(player.song?.title == "Three")
            try await screen.hit(.space, in: "Removed")

            // The Trash asks first, and there are three ways to say no.
            try await screen.press("Move to the Trash…")
            try await screen.sees("Move 1 song to the Trash?")
            try await screen.sees("After that, it can only be put back from the Trash of your Mac, until you empty it.")
            #expect(try screen.buttons() == ["Cancel", "Move to the Trash"])
            _ = screen.window.performKeyEquivalent(with: screen.keyEvent(36, "\r", []))
            try await screen.rest()
            #expect(store.panel != nil && !isOnDisk("Trash"), "Return is not a yes here")
            try await hitEscape(screen)
            try await screen.choose("Move to the Trash…", onRow: "Three", in: "Removed")
            try await screen.press("Cancel")
            try await screen.press("Move to the Trash…")
            try await click(at: NSPoint(x: 40, y: 40), screen)
            #expect(store.panel == nil && store.removed.count == 1 && !isOnDisk("Trash") && store.can(.undo))

            // Yes.
            try await screen.press("Move to the Trash…")
            try await screen.press("Move to the Trash")
            try await says("Moved 1 song to the Trash", undo: false, screen)
            #expect(read(home.path / "Trash/Beta - Three.flac") == before["Rock/Live/Beta - Three.flac"])
            #expect(player.song == nil, "it was still in the player")
            #expect(!store.can(.undo), "the deletion can't be taken back any more")
            try await screen.sees("Nothing removed")
            #expect(removedFolders().isEmpty)
            #expect(try await count("Removed", screen) == "0")

            // A move that has nothing to do with what is thrown away next, and then three songs deleted together.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Seven"], in: "Songs")
            #expect(try await screen.drag(from: "Songs", onto: "Jazz", in: "Library"))
            try await screen.select(["One", "Two", "Six"], in: "Songs")
            try await screen.press("Delete")
            try await says("Deleted 3 songs", undo: true, screen)
            try await screen.click("Removed", in: "Library")
            let three = try await screen.rows(of: "Removed")
            #expect(Set(three) == ["One", "Two", "Six"])

            // The Trash takes one file and then no more.
            bin.takeOnly(1)
            try await screen.select(three, in: "Removed")
            try await screen.press("Move to the Trash…")
            try await screen.sees("Move 3 songs to the Trash?")
            try await screen.sees("After that, they can only be put back from the Trash of your Mac, until you empty it.")
            try await screen.press("Move to the Trash")
            try await screen.sees("Alpha - One.mp3 could not be moved to the Trash. 1 of 3 songs are in the Trash already.")
            #expect(try screen.buttons() == ["OK"])
            try await screen.press("OK")
            #expect(store.panel == nil)
            #expect(Set(try await screen.rows(of: "Removed")) == ["One", "Two"])
            #expect(try await count("Removed", screen) == "2")
            #expect(names(home.path / "Trash") == ["Beta - Three.flac", "Gamma - Six.mp3"])
            #expect(removedFiles() == ["Rock/Alpha - One.mp3", "Rock/Alpha - Two.mp3"])
            try await isSelected(["One", "Two"], in: "Removed", screen)
            // One of the three is gone for good, so their deletion can't be taken back any more, and nothing offers that. ⌘Z would now
            // take back the move from before.
            #expect(store.notice == nil && store.can(.undo))
            #expect(try !screen.buttons().contains("Undo"))

            // The Trash takes nothing at all.
            bin.takeOnly(0)
            try await screen.press("Move to the Trash…")
            try await screen.sees("Move 2 songs to the Trash?")
            try await screen.press("Move to the Trash")
            try await screen.sees("Alpha - One.mp3 could not be moved to the Trash.")
            #expect(try !screen.texts().contains { $0.contains("already") })
            try await screen.press("OK")
            #expect(store.removed.count == 2 && names(home.path / "Trash").count == 2)

            // And then it works again.
            bin.takeOnly(nil)
            try await screen.select(["One", "Two"], in: "Removed")
            try await screen.choose("Move 2 songs to the Trash…", onRow: "One", in: "Removed")
            try await screen.press("Move to the Trash")
            try await says("Moved 2 songs to the Trash", undo: false, screen)
            let thrown = ["Rock/Live/Beta - Three.flac", "Jazz/Gamma - Six.mp3", "Rock/Alpha - One.mp3", "Rock/Alpha - Two.mp3"]
            #expect(content(of: home.path / "Trash") == Dictionary(uniqueKeysWithValues: thrown.map { ($0.fileName, before[$0] ?? []) }))
            try await screen.sees("Nothing removed")
            #expect(removedFolders().isEmpty && store.songs.count == before.count - 5)

            // ⌘Z no longer knows the songs that were thrown away. It still reaches the move from before.
            #expect(store.can(.undo))
            try await screen.menu(.undo)
            try await says("Undone", undo: false, screen)
            #expect(isOnDisk("Music/Oldies/Eta - Seven.mp3") && !isOnDisk("Music/Jazz/Eta - Seven.mp3"))
            #expect(!store.can(.undo) && names(home.path / "Trash").count == 4)
        }

        // MARK: taking things back

        @Test func fourStepsBack() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)
            let sidebar = try await screen.rows(of: "Library")
            try await screen.click("Songs", in: "Library")
            let songs = try await screen.rows(of: "Songs")
            #expect(MenuCommand.undo.shortcut == KeyboardShortcut("z") && !store.can(.undo))

            // Two songs are moved.
            try await screen.select(["One", "Two"], in: "Songs")
            #expect(try await screen.drag(from: "Songs", onto: "Pop", in: "Library"))
            try await says("Moved 2 songs to Pop", undo: true, screen)
            // Three are deleted.
            try await screen.select(["Three", "Six", "Seven"], in: "Songs")
            try await screen.hit(.delete, in: "Songs")
            try await says("Deleted 3 songs", undo: true, screen)
            #expect(!isOnDisk("Music/Rock") && !isOnDisk("Music/Oldies"))
            // One of them is put back.
            try await screen.click("Removed", in: "Library")
            try await screen.select(["Six"], in: "Removed")
            try await screen.press("Put back")
            try await says("Put back 1 song", undo: true, screen)
            // And one gets another title and a year.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Dört"], in: "Songs")
            try await screen.press("Edit")
            try await screen.sees("Edit song")
            try await screen.type("Vier", into: "Title")
            try await screen.type("2001", into: "Year")
            try await screen.press("Save")
            try await says("Saved: 1 song", undo: true, screen)
            try await screen.press("Close")
            #expect(
                names(music) == [
                    "Jazz/Gamma - Six.mp3", "Jazz/broken.mp3", "Jazz/noise.wav", "Pop/Alpha - One.mp3", "Pop/Alpha - Two.mp3",
                    "Pop/Çelik - Beş.m4a", "Pop/Çelik - Vier.m4a",
                ])
            #expect(removedFiles() == ["Oldies/Eta - Seven.mp3", "Rock/Live/Beta - Three.flac"])

            // ⌘Z, four times. Each takes back one of them, the last one first.
            try await screen.menu(.undo)
            try await says("Undone", undo: false, screen)
            #expect(read(music / "Pop/Çelik - Dört.m4a") == before["Pop/Çelik - Dört.m4a"] && !isOnDisk("Music/Pop/Çelik - Vier.m4a"))
            let fourth = try Tags.details(of: music / "Pop/Çelik - Dört.m4a")
            #expect(fourth.title == "Dört" && fourth.year.isEmpty)
            #expect(isOnDisk("Music/Jazz/Gamma - Six.mp3") && store.removed.count == 2)

            try await screen.menu(.undo)
            #expect(!isOnDisk("Music/Jazz/Gamma - Six.mp3") && store.removed.count == 3)
            #expect(try await count("Removed", screen) == "3")
            #expect(isOnDisk("Music/Pop/Alpha - One.mp3"))

            try await screen.menu(.undo)
            #expect(store.removed.isEmpty && removedFolders().isEmpty)
            #expect(
                isOnDisk("Music/Rock/Live/Beta - Three.flac") && isOnDisk("Music/Jazz/Gamma - Six.mp3")
                    && isOnDisk("Music/Oldies/Eta - Seven.mp3"))
            #expect(isOnDisk("Music/Pop/Alpha - One.mp3") && store.can(.undo))

            try await screen.menu(.undo)
            try await says("Undone", undo: false, screen)
            #expect(!store.can(.undo), "there were four changes")

            // Every file is where it was and what it was.
            #expect(content(of: music) == before)
            #expect(try await screen.rows(of: "Songs") == songs)
            #expect(try await screen.rows(of: "Library") == sidebar)
            #expect(try await count("Removed", screen) == "0")
        }

        @Test func keysDuringALongChange() async throws {
            fillMusic()
            for i in 11...40 { makeSong(music / "Many/Delta - Song \(i).mp3", "Song \(i)", "Delta", album: "Many") }
            try FileSystem.makeFolder(card / ".echo")  // the card is in the Mac
            let screen = try await open()
            let store = screen.store
            try await screen.sees("Card connected")

            // Something that ⌘Z could take back.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Six"], in: "Songs")
            #expect(try await screen.drag(from: "Songs", onto: "Rock", in: "Library"))
            try await says("Moved 1 song to Rock", undo: true, screen)

            try await screen.click("Many", in: "Library")
            let all = try await screen.rows(of: "Many")
            try await screen.select(all, in: "Many")
            let keys = [MenuCommand.delete, .undo, .move, .updateCard]
            #expect(all.count == 30 && keys.allSatisfy(store.can))
            #expect(screen.find(NSProgressIndicator.self) == nil)
            let (before, ids, table) = (names(music), store.changeable, try await screen.list("Many").table)
            #expect(screen.window.makeFirstResponder(table))

            // All 30 get a cover. The picture comes from the Mac's own window for choosing a file. That takes a moment, and in this
            // moment come the Delete key, ⌘⌫, ⌘Z, ⇧⌘M and ⌘U.
            store.edit(ids, Edit(cover: Fixture.cover))
            let greyed = keys.filter { !store.can($0) }
            table.keyDown(with: screen.keyEvent(51, "\u{7F}", []))
            for key in keys { store.perform(key) }
            #expect(store.isBusy, "the covers were still being written when the keys came")
            #expect(greyed == keys, "while a change runs, nothing else that changes songs or the card can be started")
            #expect(store.panel == nil)

            // A wheel turns in the header as long as it takes, and the buttons below the list wait.
            var (wheel, waiting) = (false, false)
            while store.isBusy {
                wheel = wheel || screen.find(NSProgressIndicator.self) != nil
                waiting = try waiting || (!screen.canPress("Delete") && !screen.canPress("Move to…") && screen.buttons().contains("Delete"))
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(wheel && waiting)
            try await wait("the wheel stops") { screen.find(NSProgressIndicator.self) == nil }

            // The covers are saved and the message about it is there. Nothing else happened, and nothing happens later.
            try await says("Saved: 30 songs", undo: true, screen)
            try await screen.rest()
            #expect(screen.find(NSProgressIndicator.self) == nil)
            #expect(store.panel == nil && store.removed.isEmpty && names(music) == before && store.notice?.text == "Saved: 30 songs")
            #expect(try await screen.rows(of: "Many") == all)
            #expect(isOnDisk("Music/Rock/Gamma - Six.mp3"), "⌘Z took nothing back")
            for path in names(music / "Many") { #expect(try Tags.details(of: music / "Many" / path).cover != nil, "\(path)") }
            #expect(try await MacReader(music / "Many/Delta - Song 25.mp3").cover != nil)
            #expect(keys.allSatisfy(store.can))

            // Now ⌘Z is about the covers, and after that about the move.
            try await screen.menu(.undo)
            try await says("Undone", undo: false, screen)
            for path in names(music / "Many") { #expect(try Tags.details(of: music / "Many" / path).cover == nil, "\(path)") }
            #expect(isOnDisk("Music/Rock/Gamma - Six.mp3"))
            try await screen.menu(.undo)
            #expect(isOnDisk("Music/Jazz/Gamma - Six.mp3") && !store.can(.undo))
        }

        // MARK: stars

        @Test func stars() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)
            try await screen.click("Favorites", in: "Library")
            try await screen.sees("No favorites yet")
            try await screen.click("Songs", in: "Library")

            // The button below the list.
            try await screen.select(["Six"], in: "Songs")
            #expect(try screen.canPress("☆ Favorite") && !screen.buttons().contains("★ Favorite"))
            try await screen.press("☆ Favorite")
            #expect(try screen.canPress("★ Favorite") && !screen.buttons().contains("☆ Favorite"))
            #expect(try await written("Six", in: "Songs", screen) == "★ Six")
            #expect(try await written("One", in: "Songs", screen) == "One")
            #expect(try await count("Favorites", screen) == "1")

            // ⌘D. The Song menu names what it does with the chosen songs.
            #expect(MenuCommand.favorite.shortcut == KeyboardShortcut("d") && store.title(of: .favorite) == "Remove from Favorites")
            try await screen.select(["One"], in: "Songs")
            #expect(store.title(of: .favorite) == "Add to Favorites")
            try await screen.menu(.favorite)
            #expect(try await written("One", in: "Songs", screen) == "★ One")
            #expect(store.title(of: .favorite) == "Remove from Favorites")

            // The right click.
            try await screen.select(["Dört"], in: "Songs")
            try await screen.choose("Add to Favorites", onRow: "Dört", in: "Songs")
            #expect(try await screen.contextMenu(of: "Dört", in: "Songs").items.map(\.title).contains("Remove from Favorites"))
            #expect(try await count("Favorites", screen) == "3")

            // Favorites lists them in the order in which they got their star, and the app wrote that down.
            try await screen.click("Favorites", in: "Library")
            #expect(try await screen.rows(of: "Favorites") == ["Six", "One", "Dört"])
            #expect(try await written("Six", in: "Favorites", screen) == "★ Six")
            #expect(starsOnDisk(store) == ["Six", "One", "Dört"])
            #expect(content(of: music) == before, "a star changes no song")

            // One song with a star and one without: both have one afterwards, and only then the same command takes them away.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One", "Two"], in: "Songs")
            #expect(try screen.canPress("☆ Favorite"))
            let mixed = try await screen.contextMenu(of: "One", in: "Songs").items.map(\.title)
            #expect(mixed.contains("Add to Favorites") && !mixed.contains("Remove from Favorites"))
            try await screen.choose("Add to Favorites", onRow: "One", in: "Songs")
            #expect(try await count("Favorites", screen) == "4")
            #expect(starsOnDisk(store) == ["Six", "One", "Dört", "Two"], "One keeps its place")
            #expect(try screen.canPress("★ Favorite"))
            #expect(try await screen.contextMenu(of: "Two", in: "Songs").items.map(\.title).contains("Remove from Favorites"))

            // A star stays with its song while the song is in Removed, and comes back with it.
            try await screen.select(["One"], in: "Songs")
            try await screen.hit(.delete, in: "Songs")
            #expect(try await count("Favorites", screen) == "3")
            try await screen.press("Undo")
            #expect(try await count("Favorites", screen) == "4")
            #expect(try await written("One", in: "Songs", screen) == "★ One")
            try await screen.click("Favorites", in: "Library")
            #expect(try await screen.rows(of: "Favorites") == ["Six", "One", "Dört", "Two"], "One is back in its place")
            #expect(starsOnDisk(store) == ["Six", "One", "Dört", "Two"])

            // The stars go away in the same three ways.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One", "Two"], in: "Songs")
            try await screen.press("★ Favorite")
            #expect(try await count("Favorites", screen) == "2")
            #expect(try await written("One", in: "Songs", screen) == "One")
            try await screen.select(["Six"], in: "Songs")
            try await screen.menu(.favorite)
            #expect(try await count("Favorites", screen) == "1")
            try await screen.click("Favorites", in: "Library")
            #expect(try await screen.rows(of: "Favorites") == ["Dört"])
            try await screen.choose("Remove from Favorites", onRow: "Dört", in: "Favorites")
            try await screen.sees("No favorites yet")
            #expect(try await count("Favorites", screen) == "0")
            #expect(starsOnDisk(store).isEmpty && content(of: music) == before && !store.can(.undo))
        }

        // MARK: the next day

        @Test func theNextDay() async throws {
            fillMusic()
            let screen = try await open()
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Six"], in: "Songs")
            try await screen.press("☆ Favorite")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("☆ Favorite")
            try await screen.select(["Three"], in: "Songs")
            try await screen.hit(.delete, in: "Songs")
            try await nextSecond()
            try await screen.select(["Dört"], in: "Songs")
            try await screen.hit(.delete, in: "Songs")
            try await screen.select(["Two"], in: "Songs")
            #expect(try await screen.drag(from: "Songs", onto: "Pop", in: "Library"))
            #expect(screen.store.can(.undo))
            let evening = content(of: music, hiddenToo: true).filter {
                $0.key.hasPrefix(".echo-library/removed/") || !$0.key.hasPrefix(".")
            }
            await quit(screen)

            // The app is started again.
            let again = try await open()
            let store = again.store
            #expect(!store.can(.undo), "⌘Z doesn't reach back into yesterday")
            #expect(try await count("Favorites", again) == "2")
            #expect(try await count("Removed", again) == "2")
            try await again.click("Favorites", in: "Library")
            #expect(try await again.rows(of: "Favorites") == ["Six", "One"])
            #expect(try await written("One", in: "Favorites", again) == "★ One")
            try await again.click("Removed", in: "Library")
            #expect(try await again.rows(of: "Removed") == ["Dört", "Three"])
            let morning = content(of: music, hiddenToo: true).filter {
                $0.key.hasPrefix(".echo-library/removed/") || !$0.key.hasPrefix(".")
            }
            #expect(morning == evening, "starting moves and changes nothing")

            // What was deleted yesterday can still be put back, or thrown away.
            try await again.select(["Three"], in: "Removed")
            try await again.press("Put back")
            try await says("Put back 1 song", undo: true, again)
            #expect(isOnDisk("Music/Rock/Live/Beta - Three.flac"))
            try await again.select(["Dört"], in: "Removed")
            try await again.press("Move to the Trash…")
            try await again.press("Move to the Trash")
            try await says("Moved 1 song to the Trash", undo: false, again)
            #expect(names(home.path / "Trash") == ["Çelik - Dört.m4a"] && removedFolders().isEmpty)
            #expect(isOnDisk("Music/Pop/Alpha - Two.mp3") && !isOnDisk("Music/Rock/Alpha - Two.mp3"), "yesterday's move stays")
        }
    }
}
