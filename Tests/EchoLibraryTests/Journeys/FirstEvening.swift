import AppKit
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// Somebody has just downloaded the app and spends the first evening with it: looks around, chooses a few wrong folders, then the
    /// folder that has collected music for years, and comes back the next day.
    @MainActor @Suite struct FirstEvening {
        let home = TemporaryFolder()
        var music: String { home.path / "Music" }
        var card: String { home.path / "CARD" }

        private let welcome = [
            "Echo Library", "Choose your music folder",
            "Echo Library shows your music, lets you tidy it up, and keeps the Echo's card the same as this folder. "
                + "Songs can be in folders inside it, sorted however you like.",
            "Nothing in it is moved or renamed until you do it yourself. The app keeps its own notes there in one hidden folder.",
        ]
        private let hint = "Only want to listen? Connect the Echo and choose Drive on its screen."

        private let albums = [
            ("Brackwater", "Slow Signals", "2019"), ("Brackwater", "Under the Pier", "2022"),
            ("Marlow Finch", "Low Tide", "1998"), ("Marlow Finch", "Paper Kites", "2004"),
            ("Odile Varga", "Salt Roads", "1987"), ("Odile Varga", "Glass Harbor", "1991"),
            ("The Quiet Ferns", "Moss", "2011"), ("The Quiet Ferns", "Lanterns", "2015"),
            ("Tin Sparrow", "Rust and Honey", "2001"), ("Tin Sparrow", "Night Buses", "2008"),
        ]

        // MARK: what the journeys need

        /// A song that also says when it was made.
        private func song(_ place: String, _ title: String, _ artist: String, album: String, year: String) throws {
            let desk = TemporaryFolder()
            let draft = desk.path / place.fileName
            makeSong(draft, title, artist, album: album)
            _ = try Tags.edit(draft, Edit(year: year), with: SongWriter(root: desk.path, notes: desk.path))
            write(read(draft), to: place)
        }

        /// The folder of somebody who has collected music for years: tidy albums, loose files, and things that are no songs at all.
        private func fillMusic() throws {
            for (artist, album, year) in albums {
                for number in 1...4 {
                    try song(music / artist / album / "\(album) \(number).mp3", "\(album) \(number)", artist, album: album, year: year)
                }
            }
            makeSong(music / "Kitchen Radio.mp3", "Kitchen Radio", "Tin Sparrow")
            makeSong(music / "First Try.mp3", "First Try", "Odile Varga")

            makeSong(music / "Tapes/Rehearsal.wav", from: "sound.wav")
            write(Fixture.bytes("tagged.ogg"), to: music / "Tapes/Demo.ogg")
            makeSong(music / "Tapes/Untitled take.mp3")
            // The same recording, saved a second time under another name.
            write(read(music / "Marlow Finch/Low Tide/Low Tide 2.mp3"), to: music / "Tapes/Low Tide 2 again.mp3")

            write([], to: music / "Tapes/Empty.mp3")
            write(Array(repeating: 60, count: 900), to: music / "Tapes/Scratched.mp3")
            write(Fixture.bytes("sound.wav"), to: music / "Tapes/Old take.aiff")
            try FileManager.default.createSymbolicLink(
                atPath: music / "Tapes/Shortcut.mp3", withDestinationPath: music / "Marlow Finch/Low Tide/Low Tide 1.mp3")
            makeSong(music / ".old/Hidden one.mp3", "Hidden one", "Nobody Home")
            makeSong(music / ".old/Hidden two.mp3", "Hidden two", "Nobody Home")
            makeSong(music / "Thing.app/Inside.mp3", "Inside", "Nobody Home")
        }

        /// Starts the app. Without a folder it is the very first start, or the next one with what the app has remembered.
        private func start(drives: [String] = []) -> TestWindow {
            let store = Store(settings: home.makeSettings(), volumes: .only(drives), themes: themes(), memory: home.path / "memory")
            store.player.isMuted = true
            return TestWindow(store)
        }

        /// Starts the app on the first evening and chooses the music folder with the button of the Welcome page.
        private func chooseMusic(drives: [String] = []) async throws -> TestWindow {
            let screen = start(drives: drives)
            try await screen.press("Choose folder…")
            try await hand(music, to: screen)
            try await wait("the library opens") { screen.store.phase == .ready }
            try await screen.rest()
            return screen
        }

        /// What the Mac's window for choosing does when a folder is picked in it: it closes and tells the app.
        private func hand(_ place: String, to screen: TestWindow) async throws {
            #expect(screen.store.isChoosingFolder, "the Mac's window for choosing a folder is open")
            screen.store.isChoosingFolder = false
            try await wait("the window for choosing closes") { screen.window.attachedSheet == nil }
            screen.store.choose(URL(fileURLWithPath: place))
        }

        /// ⌘Q. Nothing is running, so the app must quit at once, without a question.
        private func quit(_ screen: TestWindow) async {
            let app = AppDelegate()
            app.store = screen.store
            #expect(app.applicationShouldTerminate(NSApp) == .terminateNow)
            await screen.store.engine?.close()
            screen.store.engine = nil
        }

        private func setting(_ key: String) -> String? { home.makeSettings().string(forKey: key) }

        /// What the app's hidden folder for its notes holds in a place, if it has one there.
        private func notes(in folder: String) -> [String]? {
            (try? FileSystem.entries(of: folder / ".echo-library"))?.map(\.name).sorted()
        }

        /// The list in the middle of the window, whatever the page is called.
        private func page(of screen: TestWindow) async throws -> [ListRow] {
            try await screen.rest()
            return screen.find(ListTableView.self) { $0.accessibilityLabel() != "Library" }?.controller?.rows ?? []
        }

        /// One click on a row of the page, by its place in the list: two rows can say the same.
        private func click(row: Int, on screen: TestWindow) async throws {
            let table = try #require(screen.find(ListTableView.self) { $0.accessibilityLabel() != "Library" })
            _ = screen.window.makeFirstResponder(table)
            table.selectRowIndexes([row], byExtendingSelection: false)
            try await screen.rest()
        }

        /// Whether a button looks pressed in, the way VoiceOver tells it.
        private func isOn(_ name: String, in screen: TestWindow) throws -> Bool {
            try screen.elements(.button).last { $0.name == name }?.element.isAccessibilitySelected?() == true
        }

        /// The buttons that are there and not greyed out.
        private func usable(in screen: TestWindow) throws -> [String] { try screen.buttons().filter { try screen.canPress($0) } }

        private func sidebar(of screen: TestWindow) async throws -> [[String]] {
            try await screen.list("Library").controller.rows.map(\.cells)
        }

        /// Where everything is that can be read or pressed, measured from the bottom left corner of the window.
        private func places(in screen: TestWindow) throws -> [NSRect] {
            let window = screen.window
            let content = window.convertToScreen(try #require(window.contentView).frame)
            return try screen.elements(.staticText, NSAccessibility.Role(rawValue: "AXHeading"), .button, .textField).map {
                ($0.element.accessibilityFrame?() ?? .zero).offsetBy(dx: -content.minX, dy: -content.minY)
            }
        }

        /// The color of one point of a drawing, as the three numbers that a theme has for it.
        private func color(in picture: NSBitmapImageRep, x: Int, y: Int) throws -> [Int] {
            let raw = try #require(picture.colorAt(x: x, y: y))
            var parts = [CGFloat](repeating: 0, count: raw.numberOfComponents)
            raw.getComponents(&parts)
            let real = try #require(NSColor(colorSpace: picture.colorSpace, components: parts, count: parts.count).usingColorSpace(.sRGB))
            return [real.redComponent, real.greenComponent, real.blueComponent].map { Int(($0 * 255).rounded()) }
        }

        // MARK: the journeys

        /// The very first start: nothing is remembered and nothing is connected.
        @Test func theFirstLook() async throws {
            let screen = start()
            let store = screen.store
            try await screen.sees("Choose your music folder")
            #expect(try screen.texts() == welcome + [hint])
            #expect(try screen.buttons() == ["Choose folder…"], "one thing to do, and no player, no Back, no Update card")
            #expect(try screen.elements(.table, .outline, .list, .textField, .slider).isEmpty, "no sidebar and no search yet")
            #expect(MenuCommand.allCases.filter(store.can) == [.openFolder, .theme])
            #expect(store.theme.name == "iPod Classic Black" && NSApp.appearance?.name == .darkAqua)

            // The window as it first opens, and then as small as it gets.
            var sizes: [[NSSize]] = []
            for (name, size) in [("first", NSSize(width: 1240, height: 800)), ("smallest", NSSize(width: 1080, height: 600))] {
                if name == "smallest" { screen.window.setContentSize(NSSize(width: 100, height: 100)) }
                let picture = try await screen.draw("first look, \(name)")
                #expect(picture.size == size)
                #expect(!screen.isEmpty(picture))
                let frames = try places(in: screen)
                #expect(frames.count == 6, "the name of the app, four texts and the button")
                let window = NSRect(origin: .zero, size: size)
                #expect(frames.allSatisfy { window.insetBy(dx: 20, dy: 4).contains($0) }, "nothing is cut off at the edge: \(frames)")
                for (i, one) in frames.enumerated() {
                    #expect(!frames[(i + 1)...].contains { $0.intersects(one) }, "nothing lies on top of something else")
                }
                // The red, yellow and green buttons of the window are in the top left corner. Nothing of the app may be under them.
                let corner = NSRect(x: 0, y: size.height - 40, width: 90, height: 40)
                #expect(!frames.contains { $0.intersects(corner) })
                #expect(
                    abs(frames[0].midX - size.width / 2) < 1 && frames[0].maxY > size.height - 40, "the name is in the middle of the header"
                )
                sizes.append(frames.map(\.size))
                #expect(try screen.texts() == welcome + [hint])
            }
            #expect(sizes[0] == sizes[1], "in the smallest window no text is squeezed")

            #expect(store.phase == .welcome && setting(Store.Setting.library) == nil)
            #expect(content(of: home.path, hiddenToo: true).keys.allSatisfy { $0.hasPrefix("settings") }, "the app has written nothing yet")
        }

        /// Before any music is chosen, the look can already be changed, and it is still there at the next start.
        @Test func aLookBeforeAnyMusic() async throws {
            var screen = start()
            try await screen.sees("Choose your music folder")
            let dark = try await screen.draw("welcome, dark")
            #expect(try color(in: dark, x: 30, y: 770) == [24, 24, 24], "the black of “iPod Classic Black”")

            try await screen.menu(.theme)
            try await screen.sees("Built into Podium")
            try await screen.sees("From Podium's theme gallery")
            #expect(try !screen.texts().contains("Yours"))
            try await screen.press("Paper")
            #expect(
                screen.store.theme.name == "Paper" && NSApp.appearance?.name == .aqua, "a light theme, so the Mac's parts are light too")
            #expect(setting(Store.Setting.theme) == "Podium/Paper")
            try await screen.press("Done")

            let paper = try #require(themes().first { $0.name == "Paper" }?.colors["background"])
            #expect(try screen.texts() == welcome + [hint], "still the Welcome page")
            #expect(try screen.buttons() == ["Choose folder…"])
            let light = try await screen.draw("welcome, light")
            #expect(try color(in: light, x: 30, y: 770) == paper, "the page is drawn in the new colors")
            #expect(screen.store.phase == .welcome && setting(Store.Setting.library) == nil)
            await quit(screen)

            // The next day.
            screen = start()
            try await screen.sees("Choose your music folder")
            #expect(screen.store.theme.name == "Paper" && NSApp.appearance?.name == .aqua)
            #expect(try screen.buttons() == ["Choose folder…"])
            try await screen.press("Choose folder…")
            #expect(screen.store.isChoosingFolder)
        }

        /// Seven places that can't be a music folder. Each one is refused with its own sentence, and nothing is written into any of them.
        @Test func placesThatAreNoMusicFolder() async throws {
            let image = try CardImage(.exFAT)
            try FileSystem.makeFolder(image.mount / ".echo")
            makeSong(image.mount / "Music/On the card.mp3", "On the card", "Tin Sparrow")
            let echo = home.path / "ECHO"
            try FileSystem.makeFolder(echo / "Themes")
            makeSong(home.path / "Downloads/Loose song.mp3", "Loose song", "Odile Varga")
            write([1, 2, 3], to: home.path / "Old Mac/iTunes/iTunes Library.itl")
            makeSong(home.path / "Old Mac/iTunes/iTunes Media/Music/Brackwater/Slow Signals/One.mp3", "One", "Brackwater")
            makeSong(home.path / "Locked/Song.mp3", "Song", "Marlow Finch")
            try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: home.path / "Locked")
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: home.path / "Locked") }
            let before = content(of: home.path, hiddenToo: true).keys.filter { !$0.hasPrefix("settings") }.sorted()
            let onCard = content(of: image.mount, hiddenToo: true).keys.sorted()

            let screen = start(drives: [image.mount, echo])
            let store = screen.store
            try await screen.sees("Choose your music folder")
            try await wait("the card is noticed") { store.pluggedCard != nil }
            let page = try screen.texts()
            #expect(try screen.buttons() == ["Choose folder…", "Listen from the card"])

            let tooMuch = "This folder holds more than music. Choose the folder your songs are in."
            let apple =
                "This folder belongs to Apple Music, which loses track of songs when another app renames them. "
                + "Copy the songs you want on the Echo to a folder of their own, then choose that folder."
            let theCard =
                "This is the Echo's card. Echo Library works on a music folder on your Mac and then updates the card, "
                + "so that there are always two copies. Copy your music to the Mac first, then choose that folder."
            let refused = [
                (home.path / "Downloads/Loose song.mp3", "This is not a folder."),
                ("/", tooMuch),
                (NSHomeDirectory(), tooMuch),
                (home.path / "Old Mac/iTunes", apple),
                (home.path / "Old Mac/iTunes/iTunes Media/Music", apple),
                (home.path / "Locked", "I can't write in this folder, so Echo Library can't use it."),
                (image.mount, theCard),
                (image.mount / "Music", theCard),
                (echo, "This is the Echo's own drive. Choose the music folder on your Mac."),
                (echo / "Themes", "This is the Echo's own drive. Choose the music folder on your Mac."),
            ]
            for (number, (place, sentence)) in refused.enumerated() {
                let folder = FileSystem.isDirectory(place) ? place : place.parentFolder
                let notes = notes(in: folder)
                #expect(notes == nil || !folder.hasPrefix(home.path))
                try await screen.press("Choose folder…")
                try await hand(place, to: screen)
                try await screen.sees(sentence)
                #expect(try Set(screen.texts()) == ["Echo Library", sentence], "only the message can be read now: \(place)")
                #expect(try screen.buttons() == ["OK"])
                // Sometimes the mouse, sometimes the Return key.
                if number.isMultiple(of: 2) { try await screen.press("OK") } else { try await screen.hitReturn() }
                #expect(store.panel == nil && store.phase == .welcome, "\(place)")
                #expect(try screen.texts() == page, "the Welcome page is back")
                #expect(setting(Store.Setting.library) == nil, "\(place)")
                #expect(self.notes(in: folder) == notes, "the app has left no notes in \(place)")
            }
            #expect(store.engine == nil)
            #expect(content(of: home.path, hiddenToo: true).keys.filter { !$0.hasPrefix("settings") }.sorted() == before)
            #expect(content(of: image.mount, hiddenToo: true).keys.sorted() == onCard, "the card is as it was")
            #expect(MenuCommand.allCases.filter(store.can) == [.openFolder, .listen, .theme])
        }

        /// A folder with thousands of songs takes a moment. Meanwhile the window says what it is doing and offers nothing that could go wrong.
        @Test func aBigFolderTakesAMoment() async throws {
            for number in 0..<12000 { makeSong(music / "Shelf \(number / 1000 + 1)/Take \(number + 1).mp3") }
            let screen = start()
            let store = screen.store
            try await screen.press("Choose folder…")
            try await hand(music, to: screen)

            var pages: [[String]] = []
            var meters: [String] = []
            var buttons: Set<String> = []
            var commands: Set<[MenuCommand]> = []
            let end = Date() + 60
            while store.phase != .ready, Date() < end {
                if store.phase == .opening {
                    let page = try screen.texts()
                    if pages.last != page { pages.append(page) }
                    buttons.formUnion(try screen.buttons())
                    commands.insert(MenuCommand.allCases.filter(store.can))
                    for meter in try screen.elements(.unknown) {
                        let value = (meter.element as? NSObject)?.value(forKey: "accessibilityValueDescription") as? String ?? ""
                        if meters.last != meter.name + ", " + value { meters.append(meter.name + ", " + value) }
                    }
                }
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(pages == [["Echo Library", "Opening your library"], ["Echo Library", "Reading your music"]])
            #expect(buttons.isEmpty, "nothing to press, and no Cancel: opening a folder changes nothing in it")
            let percents = meters.compactMap {
                $0.hasPrefix("Progress, ") && $0.hasSuffix(" percent")
                    ? Int($0.dropFirst("Progress, ".count).dropLast(" percent".count)) : nil
            }
            #expect(
                percents.count == meters.count && percents.first == 0 && percents == percents.sorted(),
                "the meter only goes forward: \(meters)")
            #expect((1...100).contains(percents.last ?? 0), "and it does move: \(meters)")
            // Another folder can be chosen while this one is still being read. Updating the card and listening have to wait.
            #expect(commands == [[.openFolder, .theme]])

            try await screen.rest()
            let top = [
                ["Cover Flow", ""], ["Favorites", "0"], ["Artists", "1"], ["Albums", "1"], ["Songs", "12,000"], ["Removed", "0"],
                ["Echo", ""],
            ]
            #expect(try await sidebar(of: screen) == top + (1...12).map { ["Shelf \($0)", "1,000"] })
            try await screen.click("Songs", in: "Library")
            #expect(try await page(of: screen).count == 12000)
            #expect(try screen.texts().contains { $0.hasPrefix("12,000 songs, ") })
            #expect(setting(Store.Setting.library) == music && notes(in: music) != nil)
        }

        /// Whoever picked the wrong folder doesn't have to wait until it is read: Open Music Folder works in the meantime.
        @Test func theWrongFolderFirst() async throws {
            for number in 0..<6000 { makeSong(music / "Shelf \(number / 500 + 1)/Take \(number + 1).mp3") }
            let small = home.path / "Small"
            makeSong(small / "Only one.mp3", "Only one", "Tin Sparrow")
            let screen = start()
            let store = screen.store
            try await screen.press("Choose folder…")
            try await hand(music, to: screen)
            try await wait("the big folder is being read") { store.phase == .opening }
            #expect(store.can(.openFolder))
            store.perform(.openFolder)
            #expect(store.phase == .opening, "this Mac was too fast to try it: the folder was read before the menu could be used")
            try await hand(small, to: screen)
            try await wait("the small folder opens") { store.phase == .ready && store.content.root == small }
            try await screen.rest()
            #expect(store.panel == nil && setting(Store.Setting.library) == small)
            #expect(try await sidebar(of: screen)[4] == ["Songs", "1"])
            try await screen.click("Songs", in: "Library")
            #expect(try await page(of: screen).map { $0.cells[0] } == ["Only one"])
            #expect(names(music).count == 6000, "the big folder still has all its songs")

            // The big folder was let go of properly: it opens when it is chosen again.
            try await screen.menu(.openFolder)
            try await hand(music, to: screen)
            try await wait("the big folder opens") { store.phase == .ready && store.content.root == music }
            try await screen.rest()
            #expect(store.panel == nil && setting(Store.Setting.library) == music)
            #expect(try await sidebar(of: screen)[4] == ["Songs", "6,000"])
        }

        /// The folder that was filled over the years. Everything the Echo can play shows up, and what it can't is listed with the reason.
        @Test func theMusicOfManyYears() async throws {
            try fillMusic()
            let before = content(of: music, hiddenToo: true)
            let screen = try await chooseMusic()
            let store = screen.store
            #expect(setting(Store.Setting.library) == music && notes(in: music) != nil)
            let side = try await sidebar(of: screen)
            let folders = [
                ["Brackwater", "8"], ["Marlow Finch", "8"], ["Odile Varga", "8"], ["Tapes", "4"], ["The Quiet Ferns", "8"],
                ["Tin Sparrow", "8"],
                ["Not in a folder", "2"],
            ]
            #expect(
                side == [
                    ["Cover Flow", ""], ["Favorites", "0"], ["Artists", "7"], ["Albums", "14"], ["Songs", "46"], ["Removed", "0"],
                    ["Can't be read", "4"], ["Echo", ""],
                ] + folders)
            // Every number in the sidebar is the number of rows behind it.
            for row in side where !["Cover Flow", "Echo"].contains(row[0]) {
                try await screen.click(row[0], in: "Library")
                #expect(try await "\(page(of: screen).count)" == row[1], "\(row[0])")
                #expect(try screen.texts().first == row[0])
            }

            try await screen.click("Can't be read", in: "Library")
            let unreadable = try await page(of: screen).map(\.cells)
            #expect(
                unreadable == [
                    ["Tapes/Empty.mp3", "Damaged file: the file is empty"],
                    ["Tapes/Old take.aiff", "The Echo doesn't play this kind of file"],
                    ["Tapes/Scratched.mp3", "Damaged file: there is no MP3 sound in it"],
                    ["Tapes/Shortcut.mp3", "This is a link, not a file"],
                ])
            #expect(try screen.texts().contains("4 files. Echo Library leaves them where they are and doesn't copy them to the card."))
            #expect(try screen.buttons() == ["Theme, iPod Classic Black", "Update card"], "nothing can be done to these files here")

            try await screen.click("Songs", in: "Library")
            let songs = try await page(of: screen).map(\.cells)
            #expect(try screen.texts().contains { $0.hasPrefix("46 songs, ") })
            let corner = NSRect(x: 0, y: 760, width: 78, height: 40)
            #expect(
                try !places(in: screen).contains { $0.intersects(corner) }, "the window's own three buttons have their corner to themselves"
            )
            // What is hidden or inside a program is nobody's music.
            let everything = (side + unreadable + songs).joined().joined(separator: " ")
            for word in ["Hidden", "Inside", "Nobody Home", ".old", "Thing.app"] { #expect(!everything.contains(word), "\(word)") }

            // A file without any details goes by its name. A WAV and an OGG are songs like the others.
            let demo = try Tags.details(of: music / "Tapes/Demo.ogg")
            #expect(songs.contains(["Untitled take", "Unknown artist", "Unknown album", "Tapes", "", "0:01"]))
            #expect(songs.contains(["Rehearsal", "Unknown artist", "Unknown album", "Tapes", "", "0:01"]))
            #expect(!demo.title.isEmpty && songs.contains([demo.title, demo.artist, demo.album, "Tapes", demo.year, "0:01"]))
            #expect(songs.contains(["First Try", "Odile Varga", "Unknown album", "", "", "0:01"]))
            #expect(songs.contains(["Low Tide 4", "Marlow Finch", "Low Tide", "Marlow Finch › Low Tide", "1998", "0:01"]))
            for name in ["Rehearsal", demo.title] {
                try await screen.select([name], in: "Songs")
                #expect(store.chosen.count == 1)
                let buttons = try usable(in: screen)
                #expect(buttons.contains("☆ Favorite") && buttons.contains("Move to…") && buttons.contains("Delete"), "\(name)")
                #expect(!buttons.contains("Edit"), "the app can't write details into this kind of file: \(name)")
            }

            // The recording that was saved twice is two songs. Each one is selected, and starred, on its own.
            let twins = songs.indices.filter { songs[$0][0] == "Low Tide 2" }
            #expect(twins.map { songs[$0][3] }.sorted() == ["Marlow Finch › Low Tide", "Tapes"])
            let table = try #require(screen.find(ListTableView.self) { $0.accessibilityLabel() == "Songs" })
            for twin in twins {
                try await click(row: twin, on: screen)
                let file = songs[twin][3] == "Tapes" ? "Tapes/Low Tide 2 again.mp3" : "Marlow Finch/Low Tide/Low Tide 2.mp3"
                #expect(table.selectedRowIndexes == [twin] && store.chosen.map(\.path) == [file])
                #expect(try screen.texts().contains { $0.hasPrefix("1 of 46 selected, ") })
            }
            try await click(row: try #require(twins.first { songs[$0][3] == "Tapes" }), on: screen)
            try await screen.press("☆ Favorite")
            #expect(try await sidebar(of: screen)[1] == ["Favorites", "1"])
            try await screen.click("Favorites", in: "Library")
            #expect(try await page(of: screen).map(\.cells) == [["Low Tide 2", "Marlow Finch", "Low Tide", "Tapes", "1998", "0:01"]])

            try await screen.click("Artists", in: "Library")
            let artists = try await page(of: screen).map(\.cells)
            #expect(Set(artists.map { $0[0] }) == Set(albums.map(\.0) + [demo.artist, "Unknown artist"]))
            #expect(artists.contains(["Unknown artist", "2"]) && artists.contains(["Marlow Finch", "9"]))
            #expect(try screen.texts().contains("7 artists"))
            try await screen.click("Albums", in: "Library")
            #expect(try screen.texts().contains("14 albums"))
            #expect(
                try await page(of: screen).map(\.cells).filter { $0[0] == "Unknown album" }.map { $0[1] } == [
                    "Odile Varga", "Tin Sparrow", "Unknown artist",
                ])

            var after = content(of: music, hiddenToo: true)
            for key in after.keys where key.hasPrefix(".echo-library/") { after[key] = nil }
            #expect(after == before, "the app has changed no file in the folder")
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: music / "Tapes/Shortcut.mp3").hasSuffix("Low Tide 1.mp3"))
        }

        /// What the app remembers until the next day, and what it forgets on purpose.
        @Test func theNextDay() async throws {
            try fillMusic()
            var screen = try await chooseMusic()
            try await screen.press("Theme, iPod Classic Black")
            try await screen.press("Olive")
            try await screen.press("Done")
            try await screen.click("Songs", in: "Library")
            let usual = try await page(of: screen).map(\.cells)

            try await screen.sort("Songs", by: "Year")
            let byYear = try await page(of: screen).map(\.cells)
            let years = byYear.map { $0[4] }.filter { !$0.isEmpty }
            #expect(years == years.sorted() && years.first == "1987" && years.last == "2022" && byYear != usual)
            #expect(
                byYear.sorted { $0.joined() < $1.joined() } == usual.sorted { $0.joined() < $1.joined() }, "the same songs in another order"
            )

            // Cover Flow for this list shows one album at a time.
            try await screen.menu(.coverFlow)
            #expect(try isOn("Cover Flow for this list", in: screen))
            #expect(try screen.buttons().contains("Slow Signals, Brackwater"))
            #expect(try await page(of: screen).map { $0.cells[0] } == (1...4).map { "Slow Signals \($0)" })

            // Two folders are unfolded, one with a double click and one with the → key.
            try await screen.open("Marlow Finch", in: "Library")
            try await screen.click("Tin Sparrow", in: "Library")
            try await screen.hit(.right, in: "Library")
            let unfolded = [
                "Cover Flow", "Favorites", "Artists", "Albums", "Songs", "Removed", "Can't be read", "Echo", "Brackwater", "Marlow Finch",
                "Low Tide",
                "Paper Kites", "Odile Varga", "Tapes", "The Quiet Ferns", "Tin Sparrow", "Night Buses", "Rust and Honey", "Not in a folder",
            ]
            #expect(try await sidebar(of: screen).map { $0[0] } == unfolded)

            try await screen.click("Songs", in: "Library")
            try await screen.type("a", into: "Search")
            try await screen.rest()
            #expect(try screen.store.search == "a" && screen.texts().first == "Search")
            #expect(try screen.buttons().contains("Clear search"))

            try await click(row: 0, on: screen)
            #expect(screen.store.chosen.map(\.path) == ["Brackwater/Slow Signals/Slow Signals 1.mp3"])
            try await screen.press("Edit")
            try await screen.type("Slow Signals 1 (live)", into: "Title")
            try await screen.press("Save")
            try await screen.sees("Saved: 1 song")
            #expect(try screen.canPress("Undo") && screen.store.can(.undo))
            // The file was named after its title, and so it is again.
            let renamed = music / "Brackwater/Slow Signals/Slow Signals 1 (live).mp3"
            #expect(try Tags.details(of: renamed).title == "Slow Signals 1 (live)")
            #expect(!FileSystem.exists(music / "Brackwater/Slow Signals/Slow Signals 1.mp3"))
            await quit(screen)

            // The next day.
            screen = start()
            let store = screen.store
            #expect(store.phase == .opening, "the folder is remembered, so there is no Welcome page")
            try await wait("the library opens") { store.phase == .ready }
            try await screen.rest()
            #expect(try !screen.texts().contains("Choose your music folder"))
            #expect(store.theme.name == "Olive" && NSApp.appearance?.name == .aqua)
            #expect(try screen.buttons().contains("Theme, Olive"))
            #expect(try await sidebar(of: screen).map { $0[0] } == unfolded, "both folders are still unfolded")
            #expect(try !store.can(.undo) && !screen.buttons().contains("Undo"), "yesterday's change stays")

            try await screen.click("Songs", in: "Library")
            #expect(try isOn("Cover Flow for this list", in: screen), "Cover Flow is remembered")
            #expect(try screen.buttons().contains("Slow Signals, Brackwater"))
            #expect(
                try await page(of: screen).map { $0.cells[0] } == [
                    "Slow Signals 1 (live)", "Slow Signals 2", "Slow Signals 3", "Slow Signals 4",
                ])
            _ = try screen.elements(.textField)
            let search = try #require(screen.find(NSTextField.self) { $0.isEditable && $0.accessibilityLabel() == "Search" })
            #expect(
                try search.stringValue.isEmpty && store.search.isEmpty && !screen.buttons().contains("Clear search"),
                "the search is forgotten")

            // Without Cover Flow the whole list is there, in its usual order again.
            try await screen.menu(.coverFlow)
            var expected = usual
            expected[0][0] = "Slow Signals 1 (live)"
            #expect(try await page(of: screen).map(\.cells) == expected)
            #expect(try Tags.details(of: renamed).title == "Slow Signals 1 (live)")
        }

        /// Choosing the folder that is open already is no mistake and gives no message. The folder is read again, that is all.
        @Test func theSameFolderAgain() async throws {
            try fillMusic()
            let screen = try await chooseMusic()
            let store = screen.store
            let side = try await sidebar(of: screen)
            try await screen.click("Songs", in: "Library")
            let songs = try await page(of: screen).map(\.cells)
            let engine = store.engine

            try await screen.menu(.openFolder)
            try await hand(music, to: screen)
            try await wait("the folder is read again") { store.engine != nil && store.engine !== engine && store.phase == .ready }
            try await screen.rest()
            #expect(
                store.panel == nil && store.notice == nil, "no message, and certainly not that another Echo Library has the folder open")
            #expect(try !screen.buttons().contains("OK"))
            #expect(setting(Store.Setting.library) == music)
            #expect(try await sidebar(of: screen) == side)
            try await screen.click("Songs", in: "Library")
            #expect(try await page(of: screen).map(\.cells) == songs)

            // And the folder still belongs to this window: a change is written.
            try await screen.select(["First Try"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Second Try", into: "Title")
            try await screen.press("Save")
            try await screen.sees("Saved: 1 song")
            #expect(try Tags.details(of: music / "Second Try.mp3").title == "Second Try")
            #expect(!FileSystem.exists(music / "First Try.mp3"), "the file was named after its title, and so it is again")
        }

        /// An empty folder is a library too. Every page says what belongs there, and the card is never emptied because of it.
        @Test func aFolderWithNothingInIt() async throws {
            try fillMusic()
            let before = content(of: music, hiddenToo: true)
            let shelf = home.path / "New shelf"
            try FileSystem.makeFolder(shelf)
            var screen = try await chooseMusic(drives: [card])
            var store = screen.store

            try await screen.menu(.openFolder)
            try await hand(shelf, to: screen)
            try await wait("the empty folder opens") { store.phase == .ready && store.content.root == shelf }
            try await screen.rest()
            #expect(setting(Store.Setting.library) == shelf)
            let empty = [["Cover Flow", ""], ["Favorites", "0"], ["Artists", "0"], ["Albums", "0"], ["Songs", "0"], ["Removed", "0"]]
            #expect(try await sidebar(of: screen) == empty + [["Echo", ""]])

            let nothing = ["No songs here", "Put music into the folder “New shelf”, and it shows up here."]
            let pages = [
                ("Cover Flow", nothing),
                (
                    "Favorites",
                    [
                        "No favorites yet",
                        "Choose a song and press ☆ Favorite. A connected card gets it at once, otherwise with the next card update.",
                    ]
                ),
                ("Artists", nothing), ("Albums", nothing), ("Songs", nothing),
                ("Removed", ["Nothing removed", "Songs you delete wait here, and you can put them back."]),
                (
                    "Echo",
                    [
                        "The Echo is not connected",
                        "Connect it with the cable and choose Drive on its screen. Then you can update the music here, "
                            + "and add or remove themes, start-up screens, equalizer curves and menus.",
                    ]
                ),
            ]
            for (name, words) in pages {
                try await screen.click(name, in: "Library")
                #expect(try Set(screen.texts()) == Set([name, "Card not connected"] + words), "\(name)")
                #expect(try await page(of: screen).isEmpty)
                let buttons = try usable(in: screen)
                for button in ["Update card", "☆ Favorite", "Edit", "Move to…", "Delete", "Put back", "Move to the Trash…"] {
                    #expect(!buttons.contains(button), "“\(button)” needs a song or a card: \(name)")
                }
            }

            // The Echo is connected. Its card has music from before.
            makeSong(card / "Tin Sparrow/Already there.mp3", "Already there", "Tin Sparrow")
            try FileSystem.makeFolder(card / ".echo")
            let onCard = content(of: card, hiddenToo: true)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
            try await wait("the card is noticed") { store.card != nil }
            try await screen.rest()
            try await screen.press("Update card")
            let sentence = "Your music folder has no songs, so there is nothing to put on the card."
            try await screen.sees(sentence)
            #expect(try screen.texts().allSatisfy { $0 == sentence || $0.hasPrefix("Update card") })
            #expect(try screen.buttons() == ["Close", "Try again"])
            try await screen.press("Close")
            #expect(store.panel == nil)
            #expect(content(of: card, hiddenToo: true) == onCard, "the card still has its music")
            await quit(screen)

            // The next day the empty folder opens, not the one from before.
            screen = start(drives: [card])
            store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            try await screen.rest()
            #expect(store.content.root == shelf && setting(Store.Setting.library) == shelf)
            #expect(try await sidebar(of: screen) == empty + [["Echo", "●"]])
            try await screen.click("Songs", in: "Library")
            try await screen.sees("Put music into the folder “New shelf”, and it shows up here.")

            var after = content(of: music, hiddenToo: true)
            for key in after.keys where key.hasPrefix(".echo-library/") { after[key] = nil }
            #expect(after == before, "the first folder is as it was, apart from the app's notes")
            #expect(content(of: card, hiddenToo: true) == onCard)
        }
    }
}
