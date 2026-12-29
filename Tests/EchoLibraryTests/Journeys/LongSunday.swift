import AppKit
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// A long Sunday of looking around in a library of about two hundred songs, with the mouse and the keyboard. Nothing is changed.
    @MainActor @Suite struct LongSunday {
        let home = TemporaryFolder()
        var music: String { home.path / "Music" }

        // MARK: the library

        /// What the test knows about a song it made.
        private struct Made {
            var path: String
            var title: String
            var artist: String
            var album: String
            var year = ""
            var disc = 0
            var track = 0
            var seconds = 1
            var folder: String { path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : "" }
        }

        /// A number as the given count of bytes, the highest first, with so many bits in each.
        private func number(_ value: Int, bytes: Int = 4, bits: Int = 8) -> [UInt8] {
            (0..<bytes).map { UInt8((value >> (bits * (bytes - 1 - $0))) & ((1 << bits) - 1)) }
        }

        /// An ID3 tag as other programs write it. The app has no part in it.
        private func tag(_ entries: [(name: String, text: String)]) -> [UInt8] {
            var frames: [UInt8] = []
            for entry in entries where !entry.text.isEmpty {
                var text: [UInt8] = [1, 0xFF, 0xFE]
                for unit in entry.text.utf16 { text += [UInt8(unit & 0xFF), UInt8(unit >> 8)] }
                frames += Array(entry.name.utf8)
                frames += number(text.count)
                frames += [0, 0]
                frames += text
            }
            var all: [UInt8] = Array("ID3".utf8)
            all += [3, 0, 0]
            all += number(frames.count, bits: 7)
            return all + frames
        }

        /// A song with a sound of its own. The first frame of an MP3 says how many frames follow, and that is where its length is read from.
        @discardableResult private func song(
            _ path: String, _ title: String, _ artist: String, _ album: String, year: String = "", disc: Int = 0, track: Int = 0,
            seconds: Int = 1
        ) -> Made {
            var sound = Fixture.bytes("untagged.mp3")
            for (i, byte) in path.utf8.prefix(200).enumerated() { sound[sound.count / 2 + i] ^= byte }
            let frames = Int((Double(seconds) * 44100 / 1152).rounded())
            if seconds != 1 { sound.replaceSubrange(0x1D..<0x21, with: number(frames)) }
            let entries: [(name: String, text: String)] = [
                ("TIT2", title), ("TPE1", artist), ("TALB", album), ("TYER", year), ("TRCK", track > 0 ? "\(track)" : ""),
                ("TPOS", disc > 0 ? "\(disc)/2" : ""),
            ]
            write(tag(entries) + sound, to: music / path)
            return Made(path: path, title: title, artist: artist, album: album, year: year, disc: disc, track: track, seconds: seconds)
        }

        /// About two hundred songs: a few that are special in one way each, and many ordinary ones.
        @discardableResult private func fillMusic(bands: Int = 34) -> [Made] {
            var all: [Made] = []
            // A concert on two discs, three folders deep.
            for (title, disc, track) in [("Opening", 1, 1), ("Night Bus", 1, 2), ("Harbor", 1, 3), ("Encore", 2, 1), ("Goodbye", 2, 2)] {
                all.append(song("Rock/Live/1986/Çelik - \(title).mp3", title, "Çelik", "Arena", year: "1986", disc: disc, track: track))
            }
            all.append(song("Rock/Live/Beta - Roar.mp3", "Roar", "Beta", "On Stage", year: "1990", track: 1))
            all.append(song("Rock/Alpha - Dawn.mp3", "Dawn", "Alpha", "First Light", year: "1972", track: 1))
            all.append(song("Rock/Alpha - Dusk.mp3", "Dusk", "Alpha", "First Light", year: "1972", track: 2))
            // Two albums with the same name.
            all.append(song("Pop/Alpha - Amber.mp3", "Amber", "Alpha", "Greatest Hits", year: "1980", track: 1))
            all.append(song("Pop/Alpha - Brass.mp3", "Brass", "Alpha", "Greatest Hits", year: "1980", track: 2))
            all.append(song("Pop/Beta - Cedar.mp3", "Cedar", "Beta", "Greatest Hits", year: "1995", track: 1))
            all.append(song("Pop/Beta - Dune.mp3", "Dune", "Beta", "Greatest Hits", year: "1995", track: 2))
            all.append(song("Pop/Çelik - Deniz.mp3", "Deniz", "Çelik", "Mavi", year: "2001", track: 1))
            all.append(song("Pop/Çelik - Rüzgar.mp3", "Rüzgar", "Çelik", "Mavi", year: "2001", track: 2))
            // Names with numbers, capital letters and accents.
            for number in [2, 3, 10] {
                let title = number == 3 ? "track 3" : "Track \(number)"
                all.append(song("Jazz/Gamma - \(title).mp3", title, "Gamma", "Numbers", year: "1999", track: number))
            }
            all.append(song("Jazz/Delta - Édith.mp3", "Édith", "Delta", "Chansons", year: "1958", track: 1))
            all.append(song("Jazz/Zulu Quartet - Zebra.mp3", "Zebra", "Zulu Quartet", "Savanna", year: "2024", track: 1))
            // Long ones, and two short ones in a folder of their own.
            all.append(song("Jazz/Omega - Marathon.mp3", "Marathon", "Omega", "Endurance", track: 1, seconds: 3765))
            all.append(song("Jazz/Omega - Ten Minutes.mp3", "Ten Minutes", "Omega", "Endurance", track: 2, seconds: 600))
            all.append(song("Jazz/Omega - Two Oh Five.mp3", "Two Oh Five", "Omega", "Endurance", track: 3, seconds: 125))
            all.append(song("Short/Kappa - Blink.mp3", "Blink", "Kappa", "Seconds", year: "2010", track: 1, seconds: 20))
            all.append(song("Short/Kappa - Flash.mp3", "Flash", "Kappa", "Seconds", year: "2010", track: 2, seconds: 20))
            // Outside of all folders: a song, and a recording that plays but can't be edited. The single's other side is in a folder.
            all.append(song("Sigma - Loose.mp3", "Loose", "Sigma", "Singles", year: "2015", track: 1))
            all.append(song("Rock/Sigma - Tight.mp3", "Tight", "Sigma", "Singles", year: "2015", track: 2))
            write(Fixture.bytes("sound.wav"), to: music / "field recording.wav")
            all.append(Made(path: "field recording.wav", title: "field recording", artist: "Unknown artist", album: "Unknown album"))
            // Many ordinary albums. The song with the highest number is the first track.
            for band in 1...max(bands, 1) where bands > 0 {
                for place in 1...5 {
                    let title = "Song \((band - 1) * 5 + place)"
                    let path = "Mixes/Band \(band) - \(title).mp3"
                    all.append(song(path, title, "Band \(band)", "Album \(band)", year: "\(1960 + band)", track: 6 - place))
                }
            }
            // A download that broke off, and a kind of file that the Echo doesn't play.
            write(Array(repeating: 60, count: 900), to: music / "Jazz/broken.mp3")
            write(Array("FORM".utf8) + [0, 0, 0, 4] + Array("AIFF".utf8), to: music / "Jazz/memo.aiff")
            return all
        }

        /// Starts the app. Its settings are those of the last start.
        private func start() -> TestWindow {
            let settings = home.makeSettings()
            settings.set(music, forKey: Store.Setting.library)
            let store = Store(settings: settings, volumes: .only([]), themes: themes())
            store.player.isMuted = true
            return TestWindow(store)
        }

        private func open() async throws -> TestWindow {
            let screen = start()
            try await wait("the library opens") { screen.store.phase == .ready }
            return screen
        }

        private func quit(_ screen: TestWindow) async {
            await screen.store.engine?.close()
            screen.store.engine = nil
        }

        // MARK: reading the window and using it

        /// The order in which the Finder shows names.
        private func isBefore(_ a: String, _ b: String) -> Bool { a.localizedStandardCompare(b) == .orderedAscending }

        /// The title in the bar at the top.
        private func heading(_ screen: TestWindow) throws -> String {
            try screen.elements(NSAccessibility.Role(rawValue: "AXHeading")).first?.name ?? ""
        }

        /// What is selected in a list, as the window shows it.
        private func selected(in name: String, _ screen: TestWindow) async throws -> [String] {
            let (table, controller) = try await screen.list(name)
            return table.selectedRowIndexes.compactMap { controller.rows.indices.contains($0) ? controller.rows[$0].cells.first : nil }
        }

        /// Whether a row can be seen without scrolling.
        private func shows(_ text: String, in name: String, _ screen: TestWindow) async throws -> Bool {
            let (table, controller) = try await screen.list(name)
            guard let row = controller.rows.firstIndex(where: { $0.cells.first == text }) else { return false }
            return table.visibleRect.contains(table.rect(ofRow: row))
        }

        /// Whether the list shows its beginning.
        private func isAtTheTop(_ name: String, _ screen: TestWindow) async throws -> Bool {
            let table = try await screen.list(name).table
            return table.rows(in: table.visibleRect).location == 0
        }

        /// What the scroll bar or two fingers do.
        private func scrollToTheEnd(of name: String, _ screen: TestWindow) async throws {
            let table = try await screen.list(name).table
            table.scrollRowToVisible(table.numberOfRows - 1)
            try await screen.rest()
        }

        /// The titles above the columns of a list.
        private func columns(of name: String, _ screen: TestWindow) async throws -> [String] {
            try await screen.list(name).table.tableColumns.map { $0.headerCell.stringValue }
        }

        /// What is typed into the search field.
        private func searchText(_ screen: TestWindow) throws -> String {
            _ = try screen.elements(.textField)
            return try #require(screen.find(NSTextField.self) { $0.isEditable && $0.accessibilityLabel() == "Search" }).stringValue
        }

        /// Back is a button in the bar at the top and an entry of the menu bar. Both can be used, or neither.
        private func canGoBack(_ screen: TestWindow) throws -> Bool {
            let isThere = try screen.canPress("Back")
            #expect(isThere == screen.store.can(.back), "the button and the menu say different things")
            return isThere
        }

        /// The folders of the sidebar, each one moved in by two spaces for every folder around it.
        private func folders(_ screen: TestWindow) async throws -> [String] {
            let rows = try await screen.list("Library").controller.rows
            let first = try #require(rows.firstIndex { $0.cells.first == "Echo" }) + 1
            return rows[first...].map { String(repeating: "  ", count: $0.level) + ($0.cells.first ?? "") }
        }

        /// The little triangle of a folder in the sidebar. A folder with nothing inside has none.
        private func triangle(of folder: String, _ screen: TestWindow) async throws -> NSView? {
            let (table, controller) = try await screen.list("Library")
            let row = try #require(controller.rows.firstIndex { $0.cells.first == folder }, "no folder “\(folder)” in the sidebar")
            table.layoutSubtreeIfNeeded()
            let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)
            return cell?.subviews.first { $0.accessibilityRole() == .disclosureTriangle && !$0.isHidden }
        }

        private func pressTriangle(of folder: String, _ screen: TestWindow) async throws {
            let found = try #require(try await triangle(of: folder, screen), "“\(folder)” has no triangle")
            #expect(found.accessibilityPerformPress())
            try await screen.rest()
        }

        /// Letters typed quickly while a list has the keyboard.
        private func type(_ letters: String, inList name: String, _ screen: TestWindow) async throws {
            let table = try await screen.list(name).table
            #expect(screen.window.makeFirstResponder(table))
            for letter in letters { table.keyDown(with: screen.keyEvent(0, String(letter), [])) }
            try await screen.rest()
        }

        /// Types over what is in the field that has the keyboard. Nothing is clicked first.
        private func typeBlind(_ text: String, _ screen: TestWindow) async throws {
            var found: NSTextView?
            try? await wait("a text field has the keyboard") {
                found = screen.window.firstResponder as? NSTextView
                return found != nil
            }
            let editor = try #require(found, "no text field has the keyboard")
            _ = try screen.elements(.textField)
            #expect((editor.delegate as? NSTextField)?.accessibilityLabel() == "Search", "the keyboard is somewhere else")
            editor.selectAll(nil)
            editor.insertText(text, replacementRange: editor.selectedRange())
            try await screen.rest()
        }

        /// The Escape key, for whatever has the keyboard in the window. No panel is open on this Sunday that would take it first.
        private func hitEscape(_ screen: TestWindow) async throws {
            screen.window.sendEvent(screen.keyEvent(53, "\u{1B}", []))
            try await screen.rest()
        }

        /// The app became the one in front again. This is when it looks for what other programs did in the music folder.
        private func comeBack() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil) }

        // MARK: the journey

        /// Every row of the sidebar, from top to bottom. Each one starts afresh: its own title, its whole list from the top, no search and
        /// no way back.
        @Test func everyRowOfTheSidebar() async throws {
            let made = fillMusic()
            let screen = try await open()
            let store = screen.store
            func inside(_ folder: String) -> String { "\(made.filter { $0.path.hasPrefix(folder + "/") }.count)" }
            var expected = [
                ["Cover Flow", ""], ["Favorites", "0"], ["Artists", "\(Set(made.map(\.artist)).count)"],
                ["Albums", "\(Set(made.map { $0.album + " by " + $0.artist }).count)"], ["Songs", "\(made.count)"], ["Removed", "0"],
                ["Can't be read", "2"], ["Echo", ""],
            ]
            expected += ["Jazz", "Mixes", "Pop", "Rock", "Short"].map { [$0, inside($0)] }
            expected.append(["Not in a folder", "\(made.filter { $0.folder.isEmpty }.count)"])
            #expect(try await screen.list("Library").controller.rows.map(\.cells) == expected)
            #expect(made.count == 197)

            let long = ["Artists", "Albums", "Songs", "Mixes"]
            for (name, number) in expected.map({ ($0[0], $0[1]) }) + long.map({ ($0, "") }) {
                // Something that the click has to put away.
                try await screen.type("song", into: "Search")
                try await wait("the search is shown") { (try? heading(screen)) == "Search" }
                #expect(try canGoBack(screen))

                try await screen.click(name, in: "Library")
                #expect(try heading(screen) == name)
                #expect(try searchText(screen).isEmpty && store.search.isEmpty, "the search is still there on “\(name)”")
                #expect(try !canGoBack(screen), "Back is still there on “\(name)”")
                #expect(try await selected(in: "Library", screen) == [name])
                switch name {
                case "Cover Flow":
                    #expect(try screen.buttons().contains("First Light, Alpha"))
                    #expect(try await screen.rows(of: name) == ["Dawn", "Dusk"])
                case "Favorites":
                    try await screen.sees("No favorites yet")
                    try await screen.sees(
                        "Choose a song and press ☆ Favorite. A connected card gets it at once, otherwise with the next card update.")
                case "Removed":
                    try await screen.sees("Nothing removed")
                    try await screen.sees("Songs you delete wait here, and you can put them back.")
                case "Echo": try await screen.sees("The Echo is not connected")
                default:
                    let rows = try await screen.rows(of: name)
                    if !number.isEmpty { #expect("\(rows.count)" == number, "“\(name)” shows \(rows.count) rows") }
                    #expect(try await isAtTheTop(name, screen), "“\(name)” doesn't start at the top")
                    #expect(try await selected(in: name, screen).isEmpty)
                    guard long.contains(name), let last = rows.last else { continue }
                    // Far down in a long list, and one step deeper where that is possible. The next visit starts at the top all the same.
                    try await scrollToTheEnd(of: name, screen)
                    try await screen.select([last], in: name)
                    #expect(try await !isAtTheTop(name, screen))
                    if name == "Artists" || name == "Albums" {
                        try await screen.hit(.enter, in: name)
                        #expect(try heading(screen) == last)
                        #expect(try canGoBack(screen))
                    }
                }
            }
        }

        /// A folder with folders inside is opened and closed with its triangle, with Return, with a double click and with the arrow keys.
        @Test func foldersInsideFolders() async throws {
            fillMusic(bands: 1)
            var screen = try await open()
            let shut = ["Jazz", "Mixes", "Pop", "Rock", "Short", "Not in a folder"]
            let half = ["Jazz", "Mixes", "Pop", "Rock", "  Live", "Short", "Not in a folder"]
            let whole = ["Jazz", "Mixes", "Pop", "Rock", "  Live", "    1986", "Short", "Not in a folder"]
            #expect(try await folders(screen) == shut)
            #expect(try await triangle(of: "Rock", screen)?.accessibilityLabel() == "Open folder")
            #expect(try await triangle(of: "Jazz", screen) == nil, "nothing is inside Jazz")

            // The triangle. It doesn't go anywhere.
            try await pressTriangle(of: "Rock", screen)
            #expect(try await folders(screen) == half)
            #expect(try await triangle(of: "Rock", screen)?.accessibilityLabel() == "Close folder")
            #expect(try await triangle(of: "Live", screen)?.accessibilityLabel() == "Open folder")
            try await pressTriangle(of: "Live", screen)
            #expect(try await folders(screen) == whole)
            #expect(try await triangle(of: "Live", screen)?.accessibilityLabel() == "Close folder")
            #expect(try await triangle(of: "1986", screen) == nil)
            #expect(try heading(screen) == "Cover Flow")
            let numbers = try await screen.list("Library").controller.rows.filter { ["Rock", "Live", "1986"].contains($0.cells[0]) }
            #expect(
                numbers.map(\.cells) == [["Rock", "9"], ["Live", "6"], ["1986", "5"]], "a folder counts what is in the folders inside")
            try await pressTriangle(of: "Rock", screen)
            #expect(try await folders(screen) == shut)
            #expect(try await triangle(of: "Rock", screen)?.accessibilityLabel() == "Open folder")
            try await pressTriangle(of: "Rock", screen)
            #expect(try await folders(screen) == whole, "Live is still open inside")

            // Return and a double click do the same as the triangle.
            try await screen.click("Rock", in: "Library")
            #expect(try heading(screen) == "Rock")
            try await screen.hit(.enter, in: "Library")
            #expect(try await folders(screen) == shut)
            try await screen.hit(.enter, in: "Library")
            #expect(try await folders(screen) == whole)
            try await screen.open("Rock", in: "Library")
            #expect(try await folders(screen) == shut)
            try await screen.open("Rock", in: "Library")
            #expect(try await folders(screen) == whole)

            // The arrow keys: left closes, right opens, and a second press changes nothing.
            try await screen.hit(.left, in: "Library")
            #expect(try await folders(screen) == shut)
            try await screen.hit(.left, in: "Library")
            #expect(try await folders(screen) == shut)
            try await screen.hit(.right, in: "Library")
            #expect(try await folders(screen) == whole)
            try await screen.hit(.right, in: "Library")
            #expect(try await folders(screen) == whole)
            try await screen.click("Live", in: "Library")
            #expect(try heading(screen) == "Rock › Live")
            try await screen.hit(.left, in: "Library")
            #expect(try await folders(screen) == half)
            try await screen.hit(.right, in: "Library")
            #expect(try await folders(screen) == whole)

            // Somewhere else and back again.
            try await screen.click("Songs", in: "Library")
            #expect(try await folders(screen) == whole)
            try await screen.click("1986", in: "Library")
            #expect(try heading(screen) == "Rock › Live › 1986")
            #expect(try await folders(screen) == whole)

            // The folder around the open page is closed: the sidebar shows that folder as the place.
            try await pressTriangle(of: "Rock", screen)
            #expect(try await folders(screen) == shut)
            #expect(try await selected(in: "Library", screen) == ["Rock"])
            #expect(try heading(screen) == "Rock › Live › 1986")
            try await pressTriangle(of: "Rock", screen)
            #expect(try await selected(in: "Library", screen) == ["1986"])

            // The next day.
            await quit(screen)
            screen = try await open()
            #expect(try await folders(screen) == whole)
        }

        /// Typing a few letters jumps to the row that begins with them, in the sidebar and in a long list.
        @Test func typingJumpsToARow() async throws {
            fillMusic()
            let screen = try await open()
            try await screen.click("Songs", in: "Library")
            try await type("ro", inList: "Library", screen)
            #expect(try await selected(in: "Library", screen) == ["Rock"])
            #expect(try heading(screen) == "Rock")
            #expect(try await screen.rows(of: "Rock").count == 9)

            try await screen.click("Songs", in: "Library")
            #expect(try await !shows("Zebra", in: "Songs", screen), "the last row is far away")
            try await type("ze", inList: "Songs", screen)
            #expect(try await selected(in: "Songs", screen) == ["Zebra"])
            #expect(try await shows("Zebra", in: "Songs", screen))
            try await screen.sees("1 of 197 selected")
        }

        /// Into an artist and into an album, and back out in three ways: the button, the menu, the left arrow key.
        @Test func intoAnArtistAndBackOut() async throws {
            fillMusic()
            let screen = try await open()
            try await screen.click("Artists", in: "Library")
            #expect(try await !shows("Çelik", in: "Artists", screen), "Çelik is far down")
            try await screen.select(["Çelik"], in: "Artists")
            try await screen.hit(.enter, in: "Artists")
            #expect(try heading(screen) == "Çelik")
            #expect(try await screen.rows(of: "Çelik") == ["Opening", "Night Bus", "Harbor", "Encore", "Goodbye", "Deniz", "Rüzgar"])
            #expect(try await columns(of: "Çelik", screen) == ["Title", "Album", "Folder", "Year", "Time"])
            try await screen.press("Back")
            #expect(try heading(screen) == "Artists")
            #expect(try await selected(in: "Artists", screen) == ["Çelik"])
            #expect(try await shows("Çelik", in: "Artists", screen))
            #expect(try !canGoBack(screen))

            try await screen.click("Albums", in: "Library")
            #expect(try await !shows("Savanna", in: "Albums", screen))
            try await screen.select(["Arena"], in: "Albums")
            try await screen.hit(.enter, in: "Albums")
            #expect(try heading(screen) == "Arena")
            #expect(
                try await screen.rows(of: "Arena") == ["Opening", "Night Bus", "Harbor", "Encore", "Goodbye"], "first disc 1, then disc 2")
            #expect(try await columns(of: "Arena", screen) == ["Title", "Folder", "Year", "Time"])
            try await screen.menu(.back)
            #expect(try heading(screen) == "Albums")
            #expect(try await selected(in: "Albums", screen) == ["Arena"])
            #expect(try await shows("Arena", in: "Albums", screen))
            #expect(try !canGoBack(screen))

            try await screen.select(["Savanna"], in: "Albums")
            try await screen.hit(.right, in: "Albums")
            #expect(try heading(screen) == "Savanna")
            #expect(try await screen.rows(of: "Savanna") == ["Zebra"])
            try await screen.hit(.left, in: "Savanna")
            #expect(try heading(screen) == "Albums")
            #expect(try await selected(in: "Albums", screen) == ["Savanna"])
            #expect(try await shows("Savanna", in: "Albums", screen))
            #expect(try !canGoBack(screen))
            try await screen.hit(.left, in: "Albums")
            #expect(try heading(screen) == "Albums", "there is nothing before the first list")

            // Three lists deep: an artist, one of the songs, its album. Each step back shows the row that was opened.
            try await screen.click("Artists", in: "Library")
            try await screen.select(["Çelik"], in: "Artists")
            try await screen.hit(.enter, in: "Artists")
            try await screen.choose("Go to album", onRow: "Rüzgar", in: "Çelik")
            #expect(try heading(screen) == "Mavi")
            #expect(try await screen.rows(of: "Mavi") == ["Deniz", "Rüzgar"])
            #expect(try await selected(in: "Library", screen) == ["Artists"], "the sidebar still says where this started")
            try await screen.press("Back")
            #expect(try heading(screen) == "Çelik")
            #expect(try await selected(in: "Çelik", screen) == ["Rüzgar"])
            try await screen.menu(.back)
            #expect(try heading(screen) == "Artists")
            #expect(try await selected(in: "Artists", screen) == ["Çelik"])
            #expect(try await shows("Çelik", in: "Artists", screen))
            #expect(try !canGoBack(screen))
        }

        /// Fifty-five lists are opened one from the other. Back remembers the last fifty of them, each with the row that was chosen there.
        @Test func fiftyStepsBack() async throws {
            fillMusic()
            let screen = try await open()
            try await screen.click("Mixes", in: "Library")
            var left: [(page: String, row: String)] = []
            var page = "Mixes"
            for hop in 1...55 {
                let band = (hop + 2) / 3
                let (entry, row, next) =
                    switch hop % 3 {
                    case 1: ("Go to artist", "Song \(band * 5)", "Band \(band)")
                    case 2: ("Go to album", "Song \(band * 5 - 1)", "Album \(band)")
                    default: ("Go to folder", "Song \(band * 5 - 2)", "Mixes")
                    }
                try await screen.choose(entry, onRow: row, in: page)
                left.append((page, row))
                page = next
                #expect(try heading(screen) == page, "after \(entry) on \(row)")
            }
            #expect(try await screen.rows(of: "Band 19") == ["Song 95", "Song 94", "Song 93", "Song 92", "Song 91"])

            for step in 1...50 {
                #expect(try canGoBack(screen), "Back is used up after \(step - 1) steps")
                if step % 2 == 0 { try await screen.press("Back") } else { try await screen.menu(.back) }
                let (page, row) = left[left.count - step]
                #expect(try heading(screen) == page, "step \(step) back")
                #expect(try await selected(in: page, screen) == [row], "step \(step) back")
            }
            #expect(try !canGoBack(screen), "fifty steps are remembered")
            #expect(try heading(screen) == "Album 2")
            #expect(
                try await selected(in: "Library", screen) == ["Albums"], "where this began is forgotten, so the sidebar says what it is")
        }

        /// Every column title of the song list: the first click sorts upwards, the second downwards, the third brings the usual order back.
        @Test func everyColumnSorts() async throws {
            let made = fillMusic()
            let screen = try await open()
            let song = Dictionary(uniqueKeysWithValues: made.map { ($0.title, $0) })
            try await screen.click("Songs", in: "Library")
            #expect(try await columns(of: "Songs", screen) == ["Title", "Artist", "Album", "Folder", "Year", "Time"])

            // The usual order: by artist, then album, then disc and track.
            let usual = made.sorted { a, b in
                if a.artist != b.artist { return isBefore(a.artist, b.artist) }
                if a.album != b.album { return isBefore(a.album, b.album) }
                return a.disc != b.disc ? a.disc < b.disc : a.track < b.track
            }
            .map(\.title)
            #expect(try await screen.rows(of: "Songs") == usual)

            try await scrollToTheEnd(of: "Songs", screen)
            try await screen.select(["Track 10"], in: "Songs")
            func theRowStays(_ what: String) async throws {
                #expect(try await selected(in: "Songs", screen) == ["Track 10"], "\(what)")
                #expect(try await shows("Track 10", in: "Songs", screen), "Track 10 is out of sight, \(what)")
            }
            /// Whether the songs go upwards by something that is a number or a text.
            func rises<T: Comparable>(_ titles: [String], by value: (Made) -> T) -> Bool {
                let values = titles.compactMap { song[$0] }.map(value)
                return values.count == made.count && zip(values, values.dropFirst()).allSatisfy { $0 <= $1 }
            }
            func risesByName(_ titles: [String], _ name: (Made) -> String) -> Bool {
                let names = titles.compactMap { song[$0] }.map(name)
                return names.count == made.count && zip(names, names.dropFirst()).allSatisfy { !isBefore($1, $0) }
            }
            for column in ["Title", "Artist", "Album", "Folder", "Year", "Time"] {
                try await screen.sort("Songs", by: column)
                let up = try await screen.rows(of: "Songs")
                switch column {
                case "Title":
                    #expect(up == made.map(\.title).sorted(by: isBefore))
                    #expect(
                        up.filter { ["Édith", "Track 2", "track 3", "Track 10", "Zebra"].contains($0) }
                            == ["Édith", "Track 2", "track 3", "Track 10", "Zebra"], "like the Finder: 2 before 10, é with e")
                    #expect(
                        up.firstIndex(of: "Song 9")! < up.firstIndex(of: "Song 10")!
                            && up.firstIndex(of: "Song 99")! < up.firstIndex(of: "Song 100")!)
                case "Artist": #expect(risesByName(up) { $0.artist })
                case "Album": #expect(risesByName(up) { $0.album })
                case "Folder":
                    let foldersInOrder = up.compactMap { song[$0]?.folder }
                case "Year":
                    #expect(rises(up) { Int($0.year) ?? 0 })
                    #expect(song[up[0]]?.year == "" && up.last == "Zebra", "songs without a year first, 2024 last")
                default:
                    #expect(rises(up) { $0.seconds })
                    #expect(up.suffix(5).dropFirst(2) == ["Two Oh Five", "Ten Minutes", "Marathon"], "as numbers, not as text")
                    let cells = try await screen.list("Songs").controller.rows.suffix(3).map { $0.cells.last ?? "" }
                    #expect(cells == ["2:05", "10:00", "1:02:45"])
                }
                try await theRowStays("sorted by \(column)")

                try await screen.sort("Songs", by: column)
                #expect(try await screen.rows(of: "Songs") == up.reversed(), "\(column) downwards")
                try await theRowStays("sorted downwards by \(column)")

                try await screen.sort("Songs", by: column)
                #expect(try await screen.rows(of: "Songs") == usual, "the third click on \(column)")
                try await theRowStays("after the third click on \(column)")
            }
        }

        /// The line below the list says how much is in it, or how much of it is selected.
        @Test func theLineBelowTheList() async throws {
            let made = fillMusic()
            let screen = try await open()
            func size(_ songs: [Made]) throws -> String {
                let bytes = try songs.reduce(0) {
                    $0 + (try FileManager.default.attributesOfItem(atPath: music / $1.path)[.size] as? Int ?? 0)
                }
                return Int64(bytes).formatted(.byteCount(style: .file))
            }
            func songs(_ titles: [String]) -> [Made] { made.filter { titles.contains($0.title) } }
            func line() throws -> String { try screen.texts().last { $0.contains(" s, ") || $0.contains(" min, ") } ?? "" }

            try await screen.click("Short", in: "Library")
            #expect(try await screen.rows(of: "Short") == ["Blink", "Flash"])
            #expect(try line() == "2 songs, 40 s, \(try size(songs(["Blink", "Flash"])))")
            try await screen.click("Mixes", in: "Library")
            #expect(try line() == "170 songs, 2 min, \(try size(made.filter { $0.folder == "Mixes" }))")
            try await screen.click("Songs", in: "Library")
            #expect(made.reduce(0) { $0 + $1.seconds } == 4722)
            #expect(try line() == "197 songs, 1 h 18 min, \(try size(made))")

            try await screen.select(["Marathon"], in: "Songs")
            #expect(try line() == "1 of 197 selected, 1 h 2 min, \(try size(songs(["Marathon"])))")
            let marathon = try await screen.list("Songs").controller.rows.first { $0.cells.first == "Marathon" }
            #expect(marathon?.cells.last == "1:02:45")
            try await screen.select(["Zebra"], in: "Songs")
            #expect(try line() == "1 of 197 selected, 1 s, \(try size(songs(["Zebra"])))")
            #expect(try screen.canPress("Edit"))

            // A recording without a place for details can be played, moved and deleted, and not edited.
            try await screen.select(["Blink", "Flash", "field recording"], in: "Songs")
            let three = try size(songs(["Blink", "Flash", "field recording"]))
            #expect(try line() == "3 of 197 selected, 41 s, \(three), 1 can't be edited")
            #expect(try screen.canPress("Edit"), "two of the three can be edited")
            try await screen.select(["field recording"], in: "Songs")
            #expect(try line() == "1 of 197 selected, 1 s, \(try size(songs(["field recording"]))), can't be edited")
            #expect(try !screen.canPress("Edit") && screen.canPress("Delete") && screen.canPress("Move to…"))

            try await screen.click("Artists", in: "Library")
            try await screen.sees("\(Set(made.map(\.artist)).count) artists")
            try await screen.click("Albums", in: "Library")
            try await screen.sees("\(Set(made.map { $0.album + " by " + $0.artist }).count) albums")
        }

        /// ⌘F and typing, without a click. Every word has to be in the song, accents don't matter, and Escape puts the search away.
        @Test func searchingWithTheKeyboard() async throws {
            fillMusic()
            let screen = try await open()
            let live = ["Opening", "Night Bus", "Harbor", "Encore", "Goodbye"]
            try await screen.click("Songs", in: "Library")
            try await scrollToTheEnd(of: "Songs", screen)
            try await screen.select(["Track 10"], in: "Songs")

            try await screen.menu(.find)
            try await typeBlind("celik live", screen)
            #expect(try heading(screen) == "Search")
            #expect(try await screen.rows(of: "Search") == live, "Çelik has two more songs, and Live one more by Beta")
            try await typeBlind("çelik live", screen)
            #expect(try await screen.rows(of: "Search") == live)
            try await typeBlind("LIVE çel", screen)
            #expect(try await screen.rows(of: "Search") == live, "the order of the words and their capitals don't matter")
            try await typeBlind("xyz", screen)
            try await screen.sees("Nothing found for “xyz”")
            try await screen.sees("Try fewer letters. Accents don't matter.")

            try await hitEscape(screen)
            #expect(try searchText(screen).isEmpty)
            #expect(try heading(screen) == "Songs")
            #expect(try await screen.rows(of: "Songs").count == 197)
            #expect(try !canGoBack(screen))

            try await screen.menu(.find)
            try await typeBlind("zebra", screen)
            #expect(try await screen.rows(of: "Search") == ["Zebra"])
            try await screen.press("Clear search")
            #expect(try searchText(screen).isEmpty)
            #expect(try heading(screen) == "Songs")
            #expect(try await screen.rows(of: "Songs").count == 197)
            #expect(try !screen.buttons().contains("Clear search"))
        }

        /// The menu of a song leads to its artist, its album and its folder, and Back leads to the song again.
        @Test func fromASongToWhereItBelongs() async throws {
            fillMusic()
            let screen = try await open()
            try await screen.click("Songs", in: "Library")
            let menu = try await screen.contextMenu(of: "Encore", in: "Songs")
            let entries = [
                "Play", "Add to Favorites", "", "Edit", "Move to…", "Delete", "", "Go to artist", "Go to album", "Go to folder",
                "Show in Finder",
            ]
            #expect(menu.items.map(\.title) == entries && menu.items.allSatisfy { $0.isEnabled || $0.isSeparatorItem })

            try await screen.choose("Go to artist", onRow: "Encore", in: "Songs")
            #expect(try heading(screen) == "Çelik")
            #expect(try await screen.rows(of: "Çelik").count == 7)
            try await screen.press("Back")
            #expect(try heading(screen) == "Songs")
            #expect(try await selected(in: "Songs", screen) == ["Encore"])
            #expect(try await shows("Encore", in: "Songs", screen))

            try await screen.choose("Go to album", onRow: "Encore", in: "Songs")
            #expect(try heading(screen) == "Arena")
            #expect(try await screen.rows(of: "Arena").count == 5)
            try await screen.press("Back")
            #expect(try await selected(in: "Songs", screen) == ["Encore"])

            try await screen.choose("Go to folder", onRow: "Encore", in: "Songs")
            #expect(try heading(screen) == "Rock › Live › 1986")
            #expect(try await screen.rows(of: "Rock › Live › 1986").count == 5)
            try await screen.press("Back")
            #expect(try await selected(in: "Songs", screen) == ["Encore"])

            try await screen.choose("Go to folder", onRow: "Loose", in: "Songs")
            #expect(try heading(screen) == "Not in a folder")
            #expect(try await screen.rows(of: "Not in a folder") == ["field recording", "Loose"])
            try await screen.press("Back")

            // From what a search found.
            try await screen.type("encore", into: "Search")
            try await wait("the song is found") { (try? heading(screen)) == "Search" }
            try await screen.choose("Go to album", onRow: "Encore", in: "Search")
            #expect(try heading(screen) == "Arena")
            #expect(try searchText(screen).isEmpty)
            try await screen.press("Back")
            // Back leads to the list the search was typed in, with the song chosen. The words of the search are gone.
            #expect(try heading(screen) == "Songs" && searchText(screen).isEmpty)
            #expect(try await selected(in: "Songs", screen) == ["Encore"])
        }
    }
}
