import AppKit
import ImageIO
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// An evening with the editor: a title and a date for one song, an album whose artist is spelled wrong on all twelve songs, a new
    /// cover for it, and files that can't be changed.
    @MainActor @Suite struct OneMisspelledArtist {
        let home = TemporaryFolder()
        var music: String { home.path / "Music" }
        var card: String { home.path / "CARD" }

        // MARK: the music

        private func night(_ number: Int, by artist: String = "Dlta") -> String { music / "Rock/\(artist) - Night \(number).mp3" }

        /// One song of the album. The first eight came from a shop, with a cover and an album artist. The last four were recorded at
        /// home and have neither. The album was made in three years.
        private func addNight(_ number: Int) {
            let isBought = number <= 8
            makeSong(night(number), "Night \(number)", "Dlta", album: "Twelve Nights", from: isBought ? "v2.3.mp3" : "untagged.mp3")
            var edit = Edit(year: number <= 4 ? nil : isBought ? "1975" : "1976")
            if isBought { edit.albumArtist = "Dlta" }
            _ = try! Tags.edit(night(number), edit, with: SongWriter(root: music, notes: home.path))
        }

        private func fillMusic() {
            for number in 1...12 { addNight(number) }
            makeSong(music / "Rock/Alpha - One.mp3", "One", "Alpha", album: "First")
            makeSong(music / "Pop/Beta - Two.flac", "Two", "Beta", album: "Second", from: "untagged.flac")
            write(Fixture.bytes("sound.wav"), to: music / "Jazz/noise.wav")
            write(Fixture.bytes("tagged.ogg"), to: music / "Jazz/tagged.ogg")
        }

        private func start(folder: String) -> TestWindow {
            let settings = home.makeSettings()
            settings.set(folder, forKey: Store.Setting.library)
            let store = Store(settings: settings, volumes: .only([card]), themes: themes(), memory: home.path / "memory")
            store.player.isMuted = true
            return TestWindow(store)
        }

        private func open(_ folder: String? = nil) async throws -> TestWindow {
            let screen = start(folder: folder ?? music)
            try await wait("the library opens") { screen.store.phase == .ready }
            return screen
        }

        private func details(_ path: String) throws -> Details { try Tags.details(of: path) }

        private func cover(of path: String) throws -> Data? { try details(path).cover?.read(from: path) }

        /// What every file of the music folder holds: for a song its details, its cover and its sound. That is less than every byte,
        /// because an MP3 file keeps the room of a picture that was taken out of it again.
        private func holdings() -> [String: [Data]] {
            content(of: music).reduce(into: [:]) { all, file in
                let path = music / file.key
                guard var details = try? Tags.details(of: path), details.isEditable, let sound = try? Tags.sound(of: path) else {
                    all[file.key] = [Data(file.value)]
                    return
                }
                let cover = details.cover?.read(from: path) ?? Data()
                details.cover = nil
                all[file.key] = [Data(String(describing: details).utf8), cover, Data(file.value[sound])]
            }
        }

        // MARK: the editor

        private func isOpen(_ screen: TestWindow) throws -> Bool { try screen.texts().contains { $0.hasPrefix("Edit ") } }

        private func field(_ name: String, _ screen: TestWindow) throws -> NSTextField {
            _ = try screen.elements(.textField)  // SwiftUI gives its fields their names only once something like VoiceOver asks
            return try #require(screen.find(NSTextField.self) { $0.isEditable && $0.accessibilityLabel() == name }, "no field “\(name)”")
        }

        /// What is written in the fields of the editor.
        private func values(_ names: [String], _ screen: TestWindow) throws -> [String] {
            try names.map { try field($0, screen).stringValue }
        }

        /// Everything that the editor and the rest of the window say and offer.
        private func look(_ screen: TestWindow) throws -> [String] {
            try screen.texts() + screen.buttons() + values(["Title", "Artist", "Album", "Year"], screen)
        }

        /// ⌘S, wherever the keyboard is.
        private func hitSave(_ screen: TestWindow, _ location: SourceLocation = #_sourceLocation) async throws {
            try await screen.rest()
            #expect(screen.window.performKeyEquivalent(with: screen.keyEvent(1, "s")), "nothing answers ⌘S", sourceLocation: location)
            try await screen.rest()
        }

        /// The Escape key. The windows of earlier tests are still in memory, and one of them may take an Escape for itself. So the key
        /// is pressed until this window got one.
        private func hitEscape(_ screen: TestWindow, until isDone: () -> Bool) async throws {
            for _ in 1...40 where !isDone() {
                NSApp.sendEvent(screen.keyEvent(53, "\u{1B}", []))
                try await screen.rest()
            }
        }

        /// ⌘A in the list that has the keyboard.
        private func selectAll(_ screen: TestWindow, _ location: SourceLocation = #_sourceLocation) async throws {
            let isTaken = screen.window.firstResponder?.tryToPerform(#selector(NSResponder.selectAll(_:)), with: nil) == true
            #expect(isTaken, "nothing answers ⌘A", sourceLocation: location)
            try await screen.rest()
        }

        /// ⌘E, unless the editor is there already: once opened, it stays while one goes from list to list.
        private func openEditor(_ screen: TestWindow) async throws {
            if try !isOpen(screen) { try await screen.menu(.edit) }
        }

        /// Opens the album, selects all its songs and opens the editor for them.
        private func editWholeAlbum(_ screen: TestWindow) async throws {
            try await screen.click("Albums", in: "Library")
            try await screen.open("Twelve Nights", in: "Albums")
            try await screen.click("Night 9", in: "Twelve Nights")
            try await selectAll(screen)
            try await openEditor(screen)
        }

        // MARK: pictures

        /// A picture in one colour.
        /// - Parameter hole: A part that stays see-through, measured from the bottom left corner.
        private func picture(_ width: Int, _ height: Int, _ color: NSColor, hole: NSRect? = nil) throws -> NSBitmapImageRep {
            let picture = try #require(
                NSBitmapImageRep(
                    bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                    isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: picture)
            color.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            if let hole {
                NSColor.clear.setFill()
                hole.fill(using: .copy)
            }
            NSGraphicsContext.restoreGraphicsState()
            return picture
        }

        private let red = NSColor(deviceRed: 0.8, green: 0.1, blue: 0.1, alpha: 1)
        private let green = NSColor(deviceRed: 0.1, green: 0.6, blue: 0.2, alpha: 1)
        private let blue = NSColor(deviceRed: 0.1, green: 0.2, blue: 0.8, alpha: 1)

        /// A photo from a camera: wide, much larger than the Echo's screen, and its top left quarter is see-through.
        private func makePhoto() throws -> String {
            let photo = try picture(3000, 2000, red, hole: NSRect(x: 0, y: 1000, width: 1500, height: 1000))
            let file = home.path / "Pictures/photo.png"
            write([UInt8](try #require(photo.representation(using: .png, properties: [:]))), to: file)
            return file
        }

        /// A picture as an iPhone saves it.
        private func makeHEIC() throws -> String {
            let file = home.path / "Pictures/phone.heic"
            try FileSystem.makeFolder(file.parentFolder)
            let image = try #require(try picture(800, 600, green).cgImage)
            let target = try #require(
                CGImageDestinationCreateWithURL(URL(fileURLWithPath: file) as CFURL, "public.heic" as CFString, 1, nil),
                "this Mac can't write HEIC pictures")
            CGImageDestinationAddImage(target, image, nil)
            #expect(CGImageDestinationFinalize(target))
            return file
        }

        /// A tiny picture from a web page.
        private func makeGIF() throws -> String {
            let file = home.path / "Pictures/tiny.gif"
            write([UInt8](try #require(try picture(40, 40, blue).representation(using: .gif, properties: [:]))), to: file)
            return file
        }

        /// A picture that can't be made small, because every dot has another colour.
        private func makeNoise() throws -> String {
            let side = 900
            let noise = try picture(side, side, .black)
            let dots = try #require(noise.bitmapData)
            var seed: UInt32 = 2024
            for row in 0..<side {
                for column in 0..<side * 4 where column % 4 != 3 {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    dots[row * noise.bytesPerRow + column] = UInt8(truncatingIfNeeded: seed >> 16)
                }
            }
            let file = home.path / "Pictures/noise.png"
            write([UInt8](try #require(noise.representation(using: .png, properties: [:]))), to: file)
            return file
        }

        /// What the cover area of the editor is told about a file that is dragged onto it from the Finder.
        private final class Drop: NSObject, NSDraggingInfo {
            let board: NSPasteboard
            let place: NSPoint
            let window: NSWindow
            init(_ board: NSPasteboard, at place: NSPoint, in window: NSWindow) {
                self.board = board
                self.place = place
                self.window = window
            }
            var draggingDestinationWindow: NSWindow? { window }
            var draggingSourceOperationMask: NSDragOperation { .every }
            var draggingLocation: NSPoint { place }
            var draggedImageLocation: NSPoint { place }
            var draggedImage: NSImage? { nil }
            var draggingPasteboard: NSPasteboard { board }
            var draggingSource: Any? { nil }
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

        /// Where the cover of the editor is in the window.
        private func coverArea(_ screen: TestWindow, _ location: SourceLocation = #_sourceLocation) throws -> NSRect {
            let button = try screen.elements(.button).last { $0.name.hasSuffix("Change cover") }?.element as? NSAccessibilityElementProtocol
            return screen.window.convertFromScreen(
                try #require(button, "the editor shows no cover", sourceLocation: location).accessibilityFrame())
        }

        /// Drags a file from the Finder onto the cover in the editor and lets it go there.
        /// - Parameter isTaken: Whether the window shows what the editor made of the file. Reading a picture takes a moment.
        private func drop(
            _ file: String, _ screen: TestWindow, _ location: SourceLocation = #_sourceLocation, until isTaken: () -> Bool
        ) async throws {
            let area = try coverArea(screen, location)
            let middle = NSPoint(x: area.midX, y: area.midY)
            let target = try #require(
                screen.find(NSView.self) {
                    !($0 is NSTableView) && !$0.registeredDraggedTypes.isEmpty && $0.convert($0.bounds, to: nil).contains(middle)
                }, "the cover doesn't take dropped files", sourceLocation: location)
            let board = NSPasteboard.withUniqueName()
            defer { board.releaseGlobally() }
            board.clearContents()
            board.writeObjects([URL(fileURLWithPath: file) as NSURL])
            let drop = Drop(board, at: middle, in: screen.window)
            #expect(target.draggingEntered(drop) != [], "the cover doesn't want “\(file.fileName)”", sourceLocation: location)
            _ = target.draggingUpdated(drop)
            #expect(target.prepareForDragOperation(drop) && target.performDragOperation(drop), sourceLocation: location)
            target.concludeDragOperation(drop)
            try await wait("the editor shows what it made of “\(file.fileName)”", until: isTaken)
            try await screen.rest()
        }

        /// A colour as a word, because a picture is never drawn in exactly the colour it was made with.
        private func shade(_ color: NSColor?) -> String {
            guard let color = color?.usingColorSpace(.sRGB) else { return "nothing" }
            let (red, green, blue) = (color.redComponent, color.greenComponent, color.blueComponent)
            if min(red, green, blue) > 0.85 { return "white" }
            if red > max(green, blue) + 0.3 { return "red" }
            if green > max(red, blue) + 0.3 { return "green" }
            if blue > max(red, green) + 0.3 { return "blue" }
            return "another colour"
        }

        /// The colour that the window draws at one place of the cover in the editor: (0, 0) is the top left corner of the cover and
        /// (1, 1) the bottom right one.
        private func preview(_ x: Double, _ y: Double, _ screen: TestWindow) throws -> String {
            let view = try #require(screen.window.contentView)
            let area = view.convert(try coverArea(screen), from: nil)
            view.layoutSubtreeIfNeeded()
            let drawn = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
            view.cacheDisplay(in: view.bounds, to: drawn)
            let scale = Double(drawn.pixelsWide) / view.bounds.width
            let down = view.isFlipped ? area.minY + y * area.height : view.bounds.height - area.maxY + y * area.height
            return shade(drawn.colorAt(x: Int((area.minX + x * area.width) * scale), y: Int(down * scale)))
        }

        /// The colours of a saved cover at its top left and at its bottom right.
        private func corners(_ cover: Data) throws -> [String] {
            let picture = try #require(NSBitmapImageRep(data: cover))
            return [shade(picture.colorAt(x: 40, y: 40)), shade(picture.colorAt(x: picture.pixelsWide - 40, y: picture.pixelsHigh - 40))]
        }

        // MARK: one song

        @Test func theEditorOpensInThreeWays() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            #expect(try !isOpen(screen) && screen.buttons().filter { $0 == "Move to…" }.count == 1)

            // ⌘E opens it, and ⌘E closes it again.
            try await screen.menu(.edit)
            try await screen.sees("Edit song")
            #expect(try values(["Title", "Artist", "Album", "Year"], screen) == ["One", "Alpha", "First", ""])
            let texts = try screen.texts()
            #expect(texts.contains("Folder") && texts.contains("Rock"), "the folder of the song is written there: \(texts)")
            let buttons = try screen.buttons()
            #expect(buttons.contains("Change cover") && buttons.filter { $0 == "Move to…" }.count == 2, "the folder has its own button")
            #expect(try !screen.canPress("Reset") && !screen.canPress("Save"), "nothing was typed yet")
            let opened = try look(screen)
            try await screen.menu(.edit)
            #expect(try !isOpen(screen))

            // The button below the list, and Escape.
            try await screen.press("Edit")
            #expect(try look(screen) == opened, "the same editor")
            try await hitEscape(screen) { !store.isEditing }
            #expect(try !isOpen(screen))

            // The menu of the row.
            try await screen.choose("Edit", onRow: "One", in: "Songs")
            #expect(try look(screen) == opened, "the same editor")

            // Reset and Save wake up with the first typed letter.
            try await screen.type("Uno", into: "Title")
            try await screen.rest()
            #expect(try screen.canPress("Reset") && screen.canPress("Save"))
            try await screen.press("Reset")
            #expect(try values(["Title"], screen) == ["One"] && !screen.canPress("Reset") && !screen.canPress("Save"))

            // The button of the folder line asks where to move the song. Escape closes that question first, and then the editor.
            let ownButton = try #require(try screen.elements(.button).first { $0.name == "Move to…" }?.element)
            #expect(ownButton.accessibilityPerformPress?() == true)
            try await screen.sees("Move 1 song to")
            try await hitEscape(screen) { store.panel == nil }
            #expect(try store.panel == nil && isOpen(screen))
            try await hitEscape(screen) { !store.isEditing }
            #expect(try !isOpen(screen))
            #expect(content(of: music) == before, "looking changes nothing")
        }

        private func plugIn() { try! FileSystem.makeFolder(card / ".echo") }

        @Test func aTitleAndADateAreSaved() async throws {
            fillMusic()
            plugIn()
            let screen = try await open()
            let store = screen.store
            try await screen.press("Update card")
            try await screen.press("Update card")
            try await wait("the card is filled") { if case .done = store.cardStep { true } else { false } }
            try await screen.press("Done")
            try await screen.sees("Card is up to date")

            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.menu(.edit)
            try await screen.type("  Glass   Harbour 🎸 ", into: "Title")
            try await screen.type("1975-10-31", into: "Year")
            try await hitSave(screen)
            try await screen.sees("Saved: 1 song")
            #expect(try screen.canPress("Undo"), "the message offers to take it back")

            // The title was tidied, and the file is named after it.
            let file = music / "Rock/Alpha - Glass Harbour.mp3"
            #expect(names(music).filter { $0.hasPrefix("Rock/Alpha") } == ["Rock/Alpha - Glass Harbour.mp3"])
            let saved = try details(file)
            #expect(saved.title == "Glass Harbour" && saved.artist == "Alpha" && saved.album == "First")
            // This kind of MP3 has room for the year only. The editor shows what was kept, right after saving.
            #expect(saved.year == "1975")
            #expect(try await MacReader(file).title == "Glass Harbour", "other programs read the same")
            #expect(try values(["Title", "Year"], screen) == ["Glass Harbour", saved.year], "the editor shows what is in the file now")
            #expect(try await screen.rows(of: "Songs").contains("Glass Harbour"))

            // The card doesn't have this change yet.
            try await screen.sees("Card has the older version")
            #expect(try screen.buttons().contains("Update card: 1"))
            try FileManager.default.moveItem(atPath: card, toPath: home.path / "away")
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
            try await wait("the card is gone") { store.card == nil }
            try await screen.sees("1 change waiting for the card")

            // A FLAC file keeps the whole date.
            try await screen.select(["Two"], in: "Songs")
            try await screen.type("1975-10-31", into: "Year")
            try await hitSave(screen)
            #expect(try details(music / "Pop/Beta - Two.flac").year == "1975-10-31")
            #expect(try values(["Year"], screen) == ["1975-10-31"])
            try await screen.sees("2 changes waiting for the card")
        }

        @Test func badValuesAreRefusedAndKept() async throws {
            fillMusic()
            let screen = try await open()
            let file = music / "Rock/Alpha - One.mp3"
            let before = (names: names(music), bytes: read(file), date: FileSystem.info(file)?.modified)
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.menu(.edit)

            let long = String(repeating: "Long ", count: 39) + "Title"
            #expect(long.count == 200)
            for (name, typed, answer) in [
                ("Year", "abc", "The year needs four digits, for example 1994."), ("Artist", "", "The artist can't be empty."),
                ("Title", long, "This title is too long for the Echo. Please make it about 40% shorter."),
            ] {
                try await screen.type(typed, into: name)
                try await screen.press("Save")
                try await screen.sees(answer)
                try await screen.press("OK")
                #expect(try isOpen(screen) && values([name], screen) == [typed], "what was typed into “\(name)” is still there")
            }
            #expect(try values(["Title", "Artist", "Album", "Year"], screen) == [long, "", "First", "abc"])
            #expect(try screen.canPress("Save") && !screen.buttons().contains("Undo"))
            #expect(names(music) == before.names && read(file) == before.bytes, "nothing was written")
            #expect(FileSystem.info(file)?.modified == before.date, "the file was not even touched")

            // The same editor saves as soon as the values are good.
            try await screen.type("Short Title", into: "Title")
            try await screen.type("Alpha", into: "Artist")
            try await screen.type("1994", into: "Year")
            try await screen.press("Save")
            try await screen.sees("Saved: 1 song")
            let saved = try details(music / "Rock/Alpha - Short Title.mp3")
            #expect(saved.title == "Short Title" && saved.artist == "Alpha" && saved.album == "First" && saved.year == "1994")
        }

        @Test func keysBelongToTheTextWhileTyping() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.menu(.edit)

            // Something is saved first, so that the library has a step that ⌘Z could take back.
            try await screen.type("Uno", into: "Title")
            try await hitSave(screen)
            try await screen.sees("Saved: 1 song")
            let saved = content(of: music)
            let message = store.notice
            #expect(store.can(.undo))

            try await screen.type("abc", into: "Title")
            let title = try field("Title", screen)
            let text = try #require(title.currentEditor() as? NSTextView)
            func hit(_ code: UInt16, _ characters: String, _ modifiers: NSEvent.ModifierFlags = .command) {
                NSApp.sendEvent(screen.keyEvent(code, characters, modifiers))
            }
            hit(6, "z")
            #expect(title.stringValue == "Uno", "⌘Z takes back the typing")
            hit(6, "Z", [.command, .shift])
            #expect(title.stringValue == "abc", "⇧⌘Z types it again")
            hit(123, "\u{F702}")
            #expect(text.selectedRange() == NSRange(location: 0, length: 0), "⌘← goes to the beginning of the line")
            hit(124, "\u{F703}", [.command, .shift])
            #expect(text.selectedRange() == NSRange(location: 0, length: 3), "⇧⌘→ selects up to the end of the line")
            hit(51, "\u{7F}")
            #expect(title.stringValue.isEmpty, "⌘⌫ deletes the text")
            screen.window.sendEvent(screen.keyEvent(49, " ", []))
            #expect(title.stringValue == " ", "Space is a letter here")
            try await screen.rest()

            // The library, the list and the player got none of these keys.
            #expect(content(of: music) == saved && store.notice == message && store.panel == nil, "nothing was undone or deleted")
            #expect(store.songs.count == 16 && store.chosen.map(\.title) == ["Uno"] && store.player.song == nil)
            #expect(try isOpen(screen))
        }

        // MARK: the whole album

        @Test func oneArtistForTheWholeAlbum() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)
            let old = try (1...12).map { try details(night($0)) }

            // All twelve songs in one editor.
            try await editWholeAlbum(screen)
            try await screen.sees("12 of 12 selected")
            try await screen.sees("Edit 12 songs")
            #expect(try !screen.texts().contains("Title") && screen.find(NSTextField.self) { $0.accessibilityLabel() == "Title" } == nil)
            #expect(try values(["Artist", "Album", "Year"], screen) == ["Dlta", "Twelve Nights", ""])
            #expect(try field("Year", screen).accessibilityPlaceholderValue() == "Different years")
            #expect(try screen.buttons().contains("Different covers, Change cover"))

            try await screen.type("Delta", into: "Artist")
            try await screen.press("Save")
            try await screen.sees("Saved: 12 songs")
            #expect(names(music).filter { $0.contains("Night") } == (1...12).map { "Rock/Delta - Night \($0).mp3" }.sorted())
            for number in 1...12 {
                var (expected, saved) = (old[number - 1], try details(night(number, by: "Delta")))
                expected.artist = "Delta"
                // A song without an album artist doesn't get one: the Echo takes its artist then.
                if number <= 8 { expected.albumArtist = "Delta" }
                #expect(try cover(of: night(number, by: "Delta")) == (number <= 8 ? Data(Fixture.cover) : nil))
                (expected.cover, saved.cover) = (nil, nil)
                #expect(saved == expected, "only the artist of Night \(number) is new")
            }
            #expect(try await MacReader(night(5, by: "Delta")).artist == "Delta", "other programs read the same")

            // The window is still in the album, and it is still one album.
            #expect(store.title == "Twelve Nights")
            #expect(try await screen.rows(of: "Twelve Nights").count == 12)
            try await screen.click("Albums", in: "Library")
            let albums = try await screen.list("Albums").controller.rows.map(\.cells)
            #expect(albums.filter { $0.first == "Twelve Nights" } == [["Twelve Nights", "Delta", "12"]])
            try await screen.click("Artists", in: "Library")
            let artists = try await screen.rows(of: "Artists")
            #expect(artists.contains("Delta") && !artists.contains("Dlta"))

            // All of it was one step.
            try await screen.press("Undo")
            try await screen.sees("Undone")
            #expect(content(of: music) == before, "every file is exactly as it was")
            #expect(try !store.can(.undo) && !screen.buttons().contains("Undo"))

            // From the page of the artist, the page follows the new name.
            try await screen.click("Artists", in: "Library")
            try await screen.open("Dlta", in: "Artists")
            try await screen.click("Night 9", in: "Dlta")
            try await selectAll(screen)
            try await openEditor(screen)
            try await screen.type("Delta", into: "Artist")
            try await hitSave(screen)
            try await screen.sees("Saved: 12 songs")
            #expect(store.title == "Delta")
            #expect(try await screen.rows(of: "Delta").count == 12)
            try await screen.menu(.undo)
            try await screen.sees("Undone")
            #expect(store.title == "Dlta", "and back to the old name")
            #expect(content(of: music) == before)

            // Only three of the twelve: the album artist stays, and so the album stays one album.
            try await screen.click("Albums", in: "Library")
            try await screen.open("Twelve Nights", in: "Albums")
            try await screen.select(["Night 1", "Night 2", "Night 3"], in: "Twelve Nights")
            try await openEditor(screen)
            try await screen.sees("Edit 3 songs")
            try await screen.type("Delta", into: "Artist")
            try await screen.press("Save")
            try await screen.sees("Saved: 3 songs")
            for number in 1...3 {
                let saved = try details(night(number, by: "Delta"))
                #expect(saved.artist == "Delta" && saved.albumArtist == "Dlta")
            }
            for number in 4...12 { #expect(read(night(number)) == before["Rock/Dlta - Night \(number).mp3"]) }
            #expect(try await screen.rows(of: "Twelve Nights").count == 12)
            try await screen.click("Albums", in: "Library")
            #expect(try await screen.rows(of: "Albums").filter { $0 == "Twelve Nights" }.count == 1)
        }

        @Test func aNewCoverForTheWholeAlbum() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            let (photo, phone, tiny) = (try makePhoto(), try makeHEIC(), try makeGIF())
            let text = home.path / "Pictures/cover.jpg"
            write(Array("These are the words of the songs, not a picture.".utf8), to: text)
            let before = content(of: music)
            try await editWholeAlbum(screen)
            #expect(try screen.buttons().contains("Different covers, Change cover") && !screen.canPress("Save"))

            // A wide photo: the middle of it is shown, and white where it is see-through.
            try await drop(photo, screen) { (try? screen.canPress("Save")) == true }
            #expect(try [preview(0.2, 0.2, screen), preview(0.8, 0.2, screen)] == ["white", "red"])
            #expect(try [preview(0.2, 0.7, screen), preview(0.8, 0.7, screen)] == ["red", "red"], "it fills the square")
            #expect(try screen.buttons().contains("Change cover") && !screen.buttons().contains("Different covers, Change cover"))

            // A picture from a phone, and a tiny one from a web page.
            try await drop(phone, screen) { (try? preview(0.5, 0.5, screen)) == "green" }
            #expect(try [preview(0.1, 0.1, screen), preview(0.9, 0.8, screen)] == ["green", "green"], "it fills the square")
            try await drop(tiny, screen) { (try? preview(0.5, 0.5, screen)) == "blue" }
            #expect(try [preview(0.1, 0.1, screen), preview(0.9, 0.8, screen)] == ["blue", "blue"], "it is made as large as the others")

            // Something that only has the name of a picture.
            try await drop(text, screen) { store.panel != nil }
            try await screen.sees("This file is not a picture that I can use.")
            try await screen.press("OK")
            #expect(try preview(0.5, 0.5, screen) == "blue" && screen.canPress("Save"), "the picture from before stays")

            try await drop(photo, screen) { (try? preview(0.8, 0.7, screen)) == "red" }
            #expect(content(of: music) == before, "nothing is written before Save")
            try await screen.press("Save")
            try await screen.sees("Saved: 12 songs")

            // All twelve songs hold the same picture now, in the form that the Echo can show.
            let saved = try #require(try cover(of: night(1)))
            for number in 1...12 { #expect(try cover(of: night(number)) == saved) }
            let size = try #require(NSBitmapImageRep(data: saved))
            #expect(size.pixelsWide == 500 && size.pixelsHigh == 500 && JPEG([UInt8](saved))?.suitsEcho == true)
            #expect(try corners(saved) == ["white", "red"])
            #expect(try await MacReader(night(9)).cover == saved, "other programs show the same picture")
            #expect(try (1...12).map { try details(night($0)).title } == (1...12).map { "Night \($0)" })
        }

        // MARK: files that resist

        /// Whether an entry of the menu of a row can be chosen.
        private func offers(_ entry: String, onRow row: String, _ screen: TestWindow) async throws -> Bool {
            let menu = try await screen.contextMenu(of: row, in: "Songs")
            return try #require(menu.items.first { $0.title == entry }, "no “\(entry)” in \(menu.items.map(\.title))").isEnabled
        }

        @Test func filesThatCantBeEdited() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)
            try await screen.click("Songs", in: "Library")

            // A WAV file and an OGG file can be played, but their details can't be changed.
            for row in ["noise", "Gözlərin"] {
                try await screen.select([row], in: "Songs")
                try await screen.sees("1 of 16 selected")
                try await screen.sees(", can't be edited")
                #expect(try !screen.canPress("Edit") && screen.canPress("Delete"), "greyed out below the list")
                #expect(!store.can(.edit), "greyed out in the Song menu")
                #expect(try await !offers("Edit", onRow: row, screen), "greyed out in the menu of the row")
                #expect(try !isOpen(screen))
            }

            // Together with two MP3 files, the editor is for those two.
            try await screen.select(["noise", "One", "Night 9"], in: "Songs")
            try await screen.sees("3 of 16 selected")
            try await screen.sees(", 1 can't be edited")
            // The menu of a row counts for each entry the songs it is for: the WAV file can be moved and deleted, but not edited.
            let entries = try await screen.contextMenu(of: "One", in: "Songs").items.map(\.title)
            #expect(entries.filter { $0.contains("songs") } == ["Edit 2 songs", "Move 3 songs to…", "Delete 3 songs"], "\(entries)")
            try await screen.press("Edit")
            try await screen.sees("Edit 2 songs")
            try await screen.type("Mixed Bag", into: "Album")
            try await screen.press("Save")
            try await screen.sees("Saved: 2 songs")
            #expect(try details(music / "Rock/Alpha - One.mp3").album == "Mixed Bag" && details(night(9)).album == "Mixed Bag")
            let changed = content(of: music).filter { before[$0.key] != $0.value }.keys.sorted()
            #expect(changed == ["Rock/Alpha - One.mp3", "Rock/Dlta - Night 9.mp3"], "the WAV file is as it was")
        }

        @Test func aWriteProtectedSongStopsTheWholeChange() async throws {
            fillMusic()
            chmod(night(2), 0o444)
            defer { chmod(night(2), 0o644) }
            let screen = try await open()
            let before = content(of: music)
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Night 1", "Night 2", "Night 3"], in: "Songs")
            try await screen.press("Edit")
            try await screen.sees("Edit 3 songs")
            try await screen.type("Thirteen Nights", into: "Album")
            try await screen.press("Save")
            try await screen.sees("Dlta - Night 2.mp3 is write-protected.")
            try await screen.press("OK")
            #expect(content(of: music) == before, "a song that was written already is as before again")
            #expect(try isOpen(screen) && values(["Album"], screen) == ["Thirteen Nights"], "the typed album is still there")
            #expect(try !screen.buttons().contains("Undo"))

            // Once the file may be changed, the same Save works.
            chmod(night(2), 0o644)
            try await screen.press("Save")
            try await screen.sees("Saved: 3 songs")
            #expect(try (1...3).map { try details(night($0)).album } == Array(repeating: "Thirteen Nights", count: 3))
        }

        @Test func aFullDriveIsSeenBeforeAnythingIsWritten() async throws {
            let drive = try CardImage(.exFAT, megabytes: 40, name: "MUSICDISK")
            let root = drive.mount / "Music"
            let takes = (1...10).map { root / "Live/Gamma - Take \($0).mp3" }
            for (number, take) in takes.enumerated() { makeSong(take, "Take \(number + 1)", "Gamma", album: "Ten Takes") }
            let noise = try makeNoise()
            let screen = try await open(root)
            let store = screen.store

            // Something else fills the drive almost to the end.
            let room = try #require(FileSystem.space(root)).free
            write([UInt8](zeros: room - 400_000), to: drive.mount / "Films/holiday.mov")
            let before = content(of: root)

            try await screen.click("Albums", in: "Library")
            try await screen.open("Ten Takes", in: "Albums")
            try await screen.click("Take 1", in: "Ten Takes")
            try await selectAll(screen)
            try await openEditor(screen)
            try await screen.sees("Edit 10 songs")
            try await drop(noise, screen) { (try? screen.canPress("Save")) == true }
            let free = try #require(FileSystem.space(root)).free
            try await screen.press("Save")
            try await screen.sees("The drive with your music is too full for this.")
            let words = try #require(try screen.texts().first { $0.hasPrefix("The drive with your music is too full") })
            let said = try #require(
                words.wholeMatch(of: #/The drive with your music is too full for this\. (\d+) MB more space is needed\./#), "\(words)")
            let megabytes = try #require(Int(said.1))
            let cover = Data(try #require(Covers.jpegForEcho(from: URL(fileURLWithPath: noise))))
            #expect(
                megabytes * 1_000_000 >= 10 * cover.count - free && megabytes <= 10 * cover.count / 1_000_000 + 2,
                "\(megabytes) MB for ten covers of \(cover.count) bytes each, with \(free) bytes free")
            #expect(content(of: root) == before, "nothing was written")
            try await screen.press("OK")
            #expect(try isOpen(screen) && screen.canPress("Save"), "the picture is still in the editor")

            // With room on the drive, the same Save works.
            try FileSystem.remove(drive.mount / "Films/holiday.mov")
            try await screen.press("Save")
            try await screen.sees("Saved: 10 songs")
            for take in takes { #expect(try self.cover(of: take) == cover) }
            await store.engine?.close()
            store.engine = nil
        }

        @Test func aSongThatSomethingElseMovedAway() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Uno", into: "Title")

            // Another program moves the file while the editor is open.
            try FileManager.default.moveItem(atPath: music / "Rock/Alpha - One.mp3", toPath: home.path / "elsewhere.mp3")
            let before = content(of: music)
            try await screen.press("Save")
            try await screen.sees("Alpha - One.mp3 is no longer where it was. Something else moved or deleted it.")
            try await screen.press("OK")
            #expect(content(of: music) == before, "nothing was made in its place")

            // The lists know now that the song is gone.
            #expect(try await !screen.rows(of: "Songs").contains("One") && store.songs.count == 15)
            try await screen.click("Artists", in: "Library")
            #expect(try await !screen.rows(of: "Artists").contains("Alpha"))
            try await screen.click("Albums", in: "Library")
            #expect(try await !screen.rows(of: "Albums").contains("First"))

            // Everything else goes on.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Two"], in: "Songs")
            try await openEditor(screen)
            try await screen.type("Dos", into: "Title")
            try await screen.press("Save")
            try await screen.sees("Saved: 1 song")
            #expect(try details(music / "Pop/Beta - Dos.flac").title == "Dos")
        }

        // MARK: undo

        @Test func undoTakesBackOneStepAtATime() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            let photo = try makePhoto()
            let start = (bytes: content(of: music), songs: holdings())

            // Three changes: a title, the year of five songs, and a cover for the whole album.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Uno", into: "Title")
            try await screen.press("Save")
            try await screen.sees("Saved: 1 song")
            let withTitle = holdings()
            try await screen.select((1...5).map { "Night \($0)" }, in: "Songs")
            try await screen.sees("Edit 5 songs")
            try await screen.type("1980", into: "Year")
            try await screen.press("Save")
            try await screen.sees("Saved: 5 songs")
            let withYears = holdings()
            try await editWholeAlbum(screen)
            try await drop(photo, screen) { (try? screen.canPress("Save")) == true }
            try await screen.press("Save")
            try await screen.sees("Saved: 12 songs")
            #expect(try cover(of: night(9)) != nil && details(night(5)).year == "1980")

            // ⌘Z takes them back one by one, the last one first.
            for (step, expected) in [("the cover", withYears), ("the years", withTitle), ("the title", start.songs)] {
                let last = store.notice
                try await screen.menu(.undo)
                try await screen.sees("Undone")
                #expect(store.notice?.text == "Undone" && store.notice != last, "taking back \(step) is said")
                #expect(holdings() == expected, "after taking back \(step), every song is as it was before that change")
            }
            // The songs of the album kept the room of the picture. Every other file is the same again byte for byte.
            let others = content(of: music).filter { !$0.key.contains("Night") }
            #expect(others == start.bytes.filter { !$0.key.contains("Night") })

            // Nothing is left to take back.
            #expect(try !store.can(.undo) && !screen.buttons().contains("Undo"))
            store.perform(.undo)
            try await screen.rest()
            #expect(holdings() == start.songs && store.panel == nil && store.notice?.text == "Undone")

            // One more change, and then another program moves one of its files away.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Night 5", "Night 6", "Night 7"], in: "Songs")
            try await openEditor(screen)
            try await screen.sees("Edit 3 songs")
            try await screen.type("Thirteen Nights", into: "Album")
            try await screen.press("Save")
            try await screen.sees("Saved: 3 songs")
            let edited = content(of: music)
            try FileManager.default.moveItem(atPath: night(6), toPath: home.path / "elsewhere.mp3")
            try await screen.menu(.undo)
            try await screen.sees("Dlta - Night 6.mp3 is no longer where it was, so this can't be undone.")
            try await screen.press("OK")
            for number in [5, 7] {
                #expect(read(night(number)) == edited["Rock/Dlta - Night \(number).mp3"], "nothing is half undone")
            }
            #expect(try await !screen.rows(of: "Songs").contains("Night 6") && store.songs.count == 15)

            // The app goes on.
            try await screen.select(["Two"], in: "Songs")
            try await openEditor(screen)
            try await screen.type("Dos", into: "Title")
            try await screen.press("Save")
            try await screen.sees("Saved: 1 song")
            try await screen.press("Undo")
            try await screen.sees("Undone")
            #expect(try details(music / "Pop/Beta - Two.flac").title == "Two")
        }
    }
}
