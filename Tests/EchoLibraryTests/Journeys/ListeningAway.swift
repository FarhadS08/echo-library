import AppKit
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// Evenings with the Echo on its cable when the music itself is not at hand: no music folder was ever chosen, or its drive is somewhere
    /// else. The card is a real disk in a file. Listening must never change it, so every evening compares the whole card afterwards: each
    /// file with its bytes and its dates, the hidden ones too.
    @MainActor @Suite struct ListeningAway {
        let home = TemporaryFolder()
        var music: String { home.path / "Music" }
        var memory: String { home.path / "memory" }

        private let offer = "Plays the songs that are on the Echo's card. Only its favorites can be changed."
        private let hint = "Only want to listen? Connect the Echo and choose Drive on its screen."
        private let note = "Playing from the card “mount”. Only its favorites can be changed."
        private let pulledOut = "The card was unplugged while it was being read. Connect the Echo again."
        private let inUse = "Another program is still using “mount”. Close Finder windows that show it and try again."
        private let cantPlay = "The Mac can't play Demo.ogg. The Echo can play OGG files."
        private let notThere =
            "Your music folder “Music” is not there. If it is on another drive, connect that drive, and your library comes back by itself. "
            + "If you moved or renamed the folder, choose it again."
        private let theCardItself =
            "This is the Echo's card. Echo Library works on a music folder on your Mac and then updates the card, "
            + "so that there are always two copies. Copy your music to the Mac first, then choose that folder."

        // MARK: what is on the card and on the Mac

        /// A song with a year.
        private func put(_ place: String, _ title: String, _ artist: String, album: String, year: String) {
            let desk = TemporaryFolder()
            let song = desk.path / place.fileName
            makeSong(song, title, artist, album: album, from: "untagged" + place.nameAndEnding.ending)
            _ = try! Tags.edit(song, Edit(year: year), with: SongWriter(root: desk.path, notes: desk.path))
            write(read(song), to: place)
        }

        /// The songs of `makeSong` end after one second. This one goes on for a minute, so it still plays when something happens.
        private func makeLongSong(_ place: String) {
            let second = Fixture.bytes("sound.wav")
            var bytes = Array(second[..<44])
            for _ in 1...60 { bytes += second[44...] }
            func put(_ number: Int, at place: Int) { for i in 0..<4 { bytes[place + i] = UInt8(number >> (8 * i) & 255) } }
            put(bytes.count - 8, at: 4)  // the two places where a WAV file says how long it is
            put(bytes.count - 44, at: 40)
            write(bytes, to: place)
        }

        /// What the Echo has on its card when it comes home: thirty songs in folders, a demo tape as an OGG file, two long recordings, the
        /// favorites that were marked on the Echo, and downloads that broke off. The app needs a moment to give up on each of those, so a
        /// card with many of them is read slowly enough to do something in the meantime.
        private func fill(_ card: String, brokenDownloads: Int) throws {
            try FileSystem.makeFolder(card / ".echo")
            for i in 1...10 {
                put(card / "Rock/Halden Pike - Night Ferry \(i).mp3", "Night Ferry \(i)", "Halden Pike", album: "Night Ferry", year: "2001")
            }
            for i in 1...8 {
                put(
                    card / "Pop/Renée Dvořák - Paper Kites \(i).mp3", "Paper Kites \(i)", "Renée Dvořák", album: "Paper Kites", year: "1987"
                )
            }
            for i in 1...6 {
                put(
                    card / "Pop/Late/Renée Dvořák - Late Bloom \(i).m4a", "Late Bloom \(i)", "Renée Dvořák", album: "Late Bloom",
                    year: "2019")
            }
            for i in 1...6 {
                put(
                    card / "Jazz/Ilse Marchetti - Blue Hour \(i).flac", "Blue Hour \(i)", "Ilse Marchetti", album: "Blue Hour", year: "1975"
                )
            }
            write(Fixture.bytes("tagged.ogg"), to: card / "Tapes/Demo.ogg")
            makeLongSong(card / "Tapes/Evening walk.wav")
            makeLongSong(card / "Tapes/Long way home.wav")
            for i in 1...brokenDownloads { write([UInt8](repeating: 0xFF, count: 1 << 18), to: card / "Downloads/Half a song \(i).mp3") }
            let favorites = [
                "../Rock/Halden Pike - Night Ferry 7.mp3", "../Tapes/Demo.ogg", "../Jazz/Ilse Marchetti - Blue Hour 2.flac",
                "../Pop/Renée Dvořák - Paper Kites 3.mp3", "../Rock/Sold - Long Ago.mp3", "../Rock/Halden Pike - Night Ferry 2.mp3",
            ]
            write(Array(("#EXTM3U\n" + favorites.joined(separator: "\n") + "\n").utf8), to: card / "Playlists/Favorite Tracks.m3u")
        }

        /// The card was filled far from this Mac and is connected now. So the Mac has nothing of it in its memory, and the dates of the
        /// files are the ones that are stored on the card.
        private func makeCard(brokenDownloads: Int = 1) throws -> CardImage {
            let image = try CardImage(.exFAT)
            try fill(image.mount, brokenDownloads: brokenDownloads)
            image.detach()
            try image.attach()
            return image
        }

        private func fillMusic(_ music: String) {
            put(music / "Folk/Tomás Ek - Birch Road.mp3", "Birch Road", "Tomás Ek", album: "North", year: "1999")
            put(music / "Folk/Tomás Ek - Low Sun.mp3", "Low Sun", "Tomás Ek", album: "North", year: "1999")
            put(music / "Folk/Mira Castell - Salt.m4a", "Salt", "Mira Castell", album: "Tide Tables", year: "2011")
            put(music / "Piano/Mira Castell - Glass.mp3", "Glass", "Mira Castell", album: "Tide Tables", year: "2011")
            put(music / "Piano/Jonas Weir - Stairs.mp3", "Stairs", "Jonas Weir", album: "Rooms", year: "1968")
        }

        /// What is kept of a file or a folder for comparing: the bytes of a file, when it was changed last, and when it was made.
        private struct Kept: Equatable {
            var bytes: [UInt8]?
            var changed: Date?
            var made: Date?
        }

        /// Everything on a drive, also what is hidden, but not what the Mac itself keeps on every drive.
        private func everything(on drive: String) -> [String: Kept] {
            var all: [String: Kept] = [:]
            func visit(_ path: String) {
                for entry in (try? FileSystem.entries(of: drive / path)) ?? [] {
                    if [".Trashes", ".fseventsd", ".Spotlight-V100"].contains(entry.name) { continue }
                    let place = path / entry.name
                    let dates = try? FileManager.default.attributesOfItem(atPath: drive / place)
                    all[place] = Kept(
                        bytes: entry.isDirectory ? nil : read(drive / place), changed: dates?[.modificationDate] as? Date,
                        made: dates?[.creationDate] as? Date)
                    if entry.isDirectory { visit(place) }
                }
            }
            visit("")
            return all
        }

        /// The files and folders of a drive that are not as they were. Listening must leave this list empty.
        private func changes(on drive: String, since before: [String: Kept]) -> [String] {
            let now = everything(on: drive)
            return Set(before.keys).union(now.keys).filter { before[$0] != now[$0] }.sorted()
        }

        // MARK: the app and what a person does

        /// What is connected to the Mac: of these disks, the ones that are attached right now.
        private func drives(_ disks: CardImage...) -> Volumes {
            let mounts = disks.map(\.mount)
            return Volumes(
                paths: { mounts.filter { FileSystem.isMountPoint($0) } },
                isConnected: { mounts.contains($0) ? FileSystem.isMountPoint($0) : FileSystem.isDirectory($0) })
        }

        /// Starts the app. Its settings are those of the last start.
        private func start(folder: String? = nil, drives: Volumes) -> TestWindow {
            let settings = home.makeSettings()
            if let folder { settings.set(folder, forKey: Store.Setting.library) }
            let store = Store(settings: settings, volumes: drives, themes: themes(), memory: memory)
            store.player.isMuted = true
            return TestWindow(store)
        }

        private func plugged() { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil) }
        private func unplugged() { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil) }
        /// The person comes back to the app from another program.
        private func cameToFront() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil) }

        /// The app looks at the drives one second after one came or went. This waits until it has done so.
        private func looked(_ store: Store) async throws {
            try await Task.sleep(for: .milliseconds(1500))
            // On a busy Mac the app's turn may come late. A short wait after the long one lets it go first.
            for _ in 1...2 {
                try await Task.sleep(for: .milliseconds(100))
                try await wait("the app has looked at the drives") { !store.isBusy && store.backgroundTasks == 0 }
            }
        }

        /// Presses "Listen from the card" as soon as it is offered, and waits until the songs of the card are in the window.
        private func listen(_ screen: TestWindow) async throws {
            try await screen.press("Listen from the card", waits: false)
            try await wait("the card is read") { screen.store.phase == .ready && screen.store.isOnCard }
            try await screen.rest()
        }

        /// Waits until the app is in the middle of reading the card for the first time.
        private func isReading(_ store: Store) async throws {
            try await wait("the card is being read") { store.isReadingCard && (store.progress?.done ?? 0) >= 2 }
        }

        /// Starts a song with a double click and waits until it is heard.
        private func play(_ song: String, in folder: String, _ screen: TestWindow) async throws {
            try await screen.click(folder, in: "Library")
            try await screen.open(song, in: folder)
            let player = screen.store.player
            try await wait("the song plays") { player.isPlaying && player.time > 0.2 }
        }

        private func closedReason(_ store: Store) -> String? { if case .closed(let reason) = store.phase { reason } else { nil } }
        private func problem(_ store: Store) -> String? { if case .problem(let text) = store.panel { text } else { nil } }
        private func isDone(_ store: Store) -> Bool { if case .done = store.cardStep { true } else { false } }
        private func setting(_ store: Store) -> String? { store.settings.string(forKey: Store.Setting.library) }

        /// Waits for the page that says that the music folder is not there, with or without the offer to listen from the card.
        /// Whenever a drive comes or goes, the app looks for the folder again, and for that moment the page is another one.
        private func missingFolderPage(_ screen: TestWindow, offersTheCard: Bool) async throws {
            let buttons = ["Choose another folder…", "Try again"] + (offersTheCard ? ["Listen from the card"] : [])
            try await wait("the page for a missing music folder with \(buttons)") {
                closedReason(screen.store) == notThere && (try? screen.buttons()) == buttons
            }
        }

        /// The rows of the sidebar with their numbers, for example "Songs 33".
        private func sidebar(_ screen: TestWindow) async throws -> [String] {
            try await screen.list("Library").controller.rows.map { $0.cells.joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        }

        /// How far the meter is, from 0 to 100, while the card is read.
        private func meter(_ screen: TestWindow) -> Int? {
            let found = (try? screen.elements(.unknown))?.first { $0.name == "Progress" }?.element as? NSObject
            return (found?.value(forKey: "accessibilityValueDescription") as? String).flatMap { Int($0.prefix { $0.isNumber }) }
        }

        /// What a text field says now.
        private func text(in name: String, on screen: TestWindow) async throws -> String {
            var field: NSTextField?
            try await wait("the field “\(name)”") {
                _ = try? screen.elements(.textField)  // SwiftUI gives its fields their names only once something like VoiceOver asks
                field = screen.find(NSTextField.self) { $0.isEditable && $0.accessibilityLabel() == name }
                return field != nil
            }
            return field?.stringValue ?? ""
        }

        /// What is left of the card once the window should be on its first page again: a list, a song, something to answer.
        /// Nothing should be.
        private func leftovers(_ screen: TestWindow) async throws -> [String] {
            let store = screen.store
            try await screen.rest()
            var left: [String] = []
            if store.phase != .welcome { left.append("the page \(store.phase)") }
            if !store.songs.isEmpty || store.isOnCard { left.append("\(store.songs.count) songs") }
            if let song = store.player.song { left.append("the song \(song.title)") }
            if let panel = store.panel { left.append("the panel \(panel)") }
            if screen.find(ListTableView.self) != nil { left.append("a list") }
            let texts = try screen.texts()
            if !texts.contains("Choose your music folder") { left.append("the texts \(texts)") }
            return left
        }

        /// Waits until the card is no longer read. It looks very often, so that a page that is there only for a moment is not missed.
        /// - Returns: How many songs the window had in the meantime.
        private func readingEnds(_ store: Store) async throws -> Set<Int> {
            var counts: Set<Int> = []
            let start = Date()
            while store.phase == .opening, Date().timeIntervalSince(start) < 20 {
                counts.insert(store.songs.count)
                try await Task.sleep(for: .milliseconds(1))
            }
            return counts.union([store.songs.count])
        }

        // MARK: the card comes and goes

        @Test func theOfferComesAndGoesWithTheCard() async throws {
            let image = try makeCard()
            let card = image.mount
            let before = everything(on: card)
            let files = before.values.filter { $0.bytes?.isEmpty == false }.count
            #expect(files >= 35 && before[".echo"] != nil, "the comparison sees the files and what is hidden: \(files)")
            let stick = try CardImage(.fat32, megabytes: 64, name: "PARTY", place: "PARTY")
            makeSong(stick.mount / "Party/Halden Pike - Night Ferry 1.mp3", "Night Ferry 1", "Halden Pike", album: "Night Ferry")
            image.detach()
            stick.detach()

            // The first start ever. The Echo is still in the bag.
            let screen = start(drives: drives(image, stick))
            let store = screen.store
            try await screen.sees("Choose your music folder")
            try await screen.sees(hint)
            #expect(try screen.buttons() == ["Choose folder…"])
            #expect(store.title(of: .listen) == "Listen from the Card" && !store.can(.listen), "greyed out in the menu")

            // A stick with music on it is not the Echo.
            try stick.attach()
            plugged()
            try await looked(store)
            #expect(try screen.buttons() == ["Choose folder…"] && screen.texts().contains(hint) && !store.can(.listen))

            // The Echo is plugged in, and "Drive" is chosen on its screen. The button comes by itself.
            try image.attach()
            plugged()
            try await wait("the card is seen") { (try? screen.canPress("Listen from the card")) == true }
            #expect(try screen.buttons() == ["Choose folder…", "Listen from the card"] && store.can(.listen))
            #expect(try screen.texts().contains(offer) && !screen.texts().contains(hint))

            // The cable falls out before anything was pressed.
            image.detach()
            unplugged()
            try await wait("the card is missed") { (try? screen.buttons()) == ["Choose folder…"] }
            #expect(try screen.texts().contains(hint) && !screen.texts().contains(offer))
            #expect(try await leftovers(screen) == [])
            #expect(!store.can(.listen) && store.notice == nil)

            // It is put back.
            try image.attach()
            plugged()
            try await wait("the card is seen") { (try? screen.canPress("Listen from the card")) == true }
            #expect(try await leftovers(screen) == [])
            #expect(store.can(.listen) && changes(on: card, since: before) == [], "looking for the card doesn't touch it")
            #expect(!FileSystem.exists(memory), "nothing was read yet, so nothing is remembered")
        }

        @Test func readingIsGivenUp() async throws {
            fillMusic(music)
            let image = try makeCard(brokenDownloads: 40)
            let card = image.mount
            let before = everything(on: card)
            let screen = start(drives: drives(image))
            let store = screen.store

            // The card is read for the first time, and that takes a while. "Cancel" gives it up.
            try await screen.press("Listen from the card", waits: false)
            try await isReading(store)
            #expect(try screen.texts() == ["Echo Library", "Reading the card"] && screen.buttons() == ["Cancel"])
            #expect(!store.can(.listen), "there is nothing to listen to yet")
            try await screen.press("Cancel", waits: false)
            try await wait("reading ends") { store.phase != .opening && !store.isReadingCard }
            #expect(try await leftovers(screen) == [])
            #expect(try screen.buttons() == ["Choose folder…", "Listen from the card"] && store.notice == nil)

            // The Escape key does the same.
            try await screen.press("Listen from the card", waits: false)
            try await isReading(store)
            try await screen.hitEscape()
            try await wait("reading ends") { store.phase != .opening && !store.isReadingCard }
            #expect(try await leftovers(screen) == [])
            #expect(try screen.buttons() == ["Choose folder…", "Listen from the card"] && store.notice == nil)
            #expect(!FileSystem.exists(memory), "half a card is not remembered")

            // The third time a music folder is chosen from the menu while the card is read. The folder wins.
            try await screen.press("Listen from the card", waits: false)
            try await isReading(store)
            try await screen.menu(.openFolder)
            #expect(store.isChoosingFolder && store.isReadingCard, "reading goes on behind the Mac's window for choosing a folder")
            store.isChoosingFolder = false
            store.choose(URL(fileURLWithPath: music))
            var counts: Set<Int> = []
            try await wait("the library opens") {
                counts.insert(store.songs.count)
                return store.phase == .ready && !store.isReadingCard
            }
            #expect(!store.isOnCard && store.songs.map(\.title).sorted() == ["Birch Road", "Glass", "Low Sun", "Salt", "Stairs"])
            #expect(counts.subtracting([0, 5]).isEmpty, "never half a list, and never the songs of the card: \(counts)")
            #expect(setting(store) == music && store.title(of: .listen) == "Listen from the Card")
            #expect(
                try await sidebar(screen) == [
                    "Cover Flow", "Favorites 0", "Artists 3", "Albums 3", "Songs 5", "Removed 0", "Echo ●", "Folk 3", "Piano 2",
                ])
            #expect(!FileSystem.exists(memory) && changes(on: card, since: before) == [])
        }

        @Test func theCardIsPulledOutWhileItIsRead() async throws {
            let image = try makeCard(brokenDownloads: 40)
            let card = image.mount
            let before = everything(on: card)
            let screen = start(drives: drives(image))
            let store = screen.store
            try await looked(store)

            try await screen.press("Listen from the card", waits: false)
            try await isReading(store)
            image.detach()
            unplugged()
            var counts = try await readingEnds(store)

            // The window says what happened. It does so on the page that is otherwise for a music folder that is not there.
            #expect(closedReason(store) == pulledOut && counts == [0] && !store.isOnCard, "not a shorter list: \(store.phase), \(counts)")
            #expect(try screen.texts().contains(pulledOut) && screen.find(ListTableView.self) == nil)
            #expect(try screen.buttons().prefix(2) == ["Choose another folder…", "Try again"])

            // One second after a drive came or went, the app looks at all drives.
            try await looked(store)
            var later = try screen.texts()
            #expect(later.contains(pulledOut), "what is said about the missing card stays until it was read")
            #expect(try await leftovers(screen) == [])
            #expect(try screen.buttons() == ["Choose folder…"] && later.contains(hint))
            #expect(!FileSystem.exists(memory), "half a card is not remembered")

            // "Connect the Echo again."
            try image.attach()
            plugged()
            try await listen(screen)
            #expect(store.songs.count == 33 && store.content.skipped.count == 40 && names(memory).count == 1)
            #expect(changes(on: card, since: before) == [])

            // The same happens to somebody who has a music folder. A second later the library is back, as if nothing had been asked for.
            fillMusic(music)
            let second = start(folder: music, drives: drives(image))
            let library = second.store
            try await wait("the library opens") { library.phase == .ready && library.songs.count == 5 }
            try await wait("the card is seen") { library.can(.listen) }
            try await second.menu(.listen)
            try await isReading(library)
            image.detach()
            unplugged()
            counts = try await readingEnds(library)
            #expect(closedReason(library) == pulledOut && counts == [0], "\(library.phase), \(counts)")
            try await looked(library)
            try await wait("the library is back") { library.phase == .ready }
            try await second.rest()
            later = try second.texts() + [problem(library), library.notice?.text].compactMap { $0 }
            #expect(later.contains(pulledOut), "what is said about the missing card stays until it was read")
            #expect(!library.isOnCard && library.songs.count == 5 && setting(library) == music && later.contains("Card not connected"))
            try image.attach()
            #expect(changes(on: card, since: before) == [])
        }

        // MARK: looking and listening

        @Test func theCardIsShownAndPlayed() async throws {
            let image = try makeCard(brokenDownloads: 12)
            let card = image.mount
            let before = everything(on: card)
            let screen = start(drives: drives(image))
            let (store, player) = (screen.store, screen.store.player)

            // The meter counts up while the card is read.
            try await screen.press("Listen from the card", waits: false)
            var steps: [Int] = []
            try await wait("the card is read") {
                if let now = meter(screen), steps.last != now { steps.append(now) }
                return store.phase == .ready
            }
            #expect(steps.count > 3 && steps == steps.sorted() && steps[0] < 10, "from nearly nothing upwards: \(steps)")
            try await screen.rest()

            // The card looks like a library, without the places for changing things: no "Removed" and no "Echo".
            #expect(
                try await sidebar(screen) == [
                    "Cover Flow", "Favorites 5", "Artists 5", "Albums 6", "Songs 33", "Can't be read 12", "Jazz 6", "Pop 14", "Rock 10",
                    "Tapes 3",
                ])
            #expect(store.title == "Cover Flow" && store.showsFlow && store.albums.count == 6)
            #expect(try screen.texts().contains(note))
            var buttons = try screen.buttons()
            #expect(buttons.suffix(4) == ["Theme, iPod Classic Black", "Choose music folder…", "Eject", "☆ Favorite"], "\(buttons)")
            #expect(buttons.contains("Night Ferry, Halden Pike") && buttons.contains("Songs, Şahin"), "the covers: \(buttons)")
            #expect(names(memory).count == 1, "what was read is remembered on the Mac")

            // The favorites are the ones of the Echo, in the order of its list. The song that was sold long ago is not among them.
            try await screen.click("Favorites", in: "Library")
            #expect(
                try await screen.rows(of: "Favorites") == ["Night Ferry 7", "Gözlərin", "Blue Hour 2", "Paper Kites 3", "Night Ferry 2"])

            // The downloads that broke off are named. Nothing can be done about them here.
            try await screen.click("Can't be read", in: "Library")
            let unread = try await screen.list("Can't be read").controller.rows.map(\.cells)
            #expect(unread.count == 12 && unread[0] == ["Downloads/Half a song 1.mp3", "Damaged file: there is no MP3 sound in it"])
            #expect(try screen.texts().contains("12 files"))
            let entries = try await screen.contextMenu(of: "Downloads/Half a song 1.mp3", in: "Can't be read").items.map(\.title)
            #expect(entries == ["Show in Finder"])
            buttons = try screen.buttons()
            #expect(buttons == ["Theme, iPod Classic Black", "Choose music folder…", "Eject"], "\(buttons)")

            // A folder inside a folder.
            try await screen.click("Pop", in: "Library")
            #expect(try await screen.rows(of: "Pop").count == 14, "with the songs of the folder inside it")
            try await screen.open("Pop", in: "Library")
            #expect(try await sidebar(screen).contains("Late 6"))
            try await screen.click("Late", in: "Library")
            #expect(store.title == "Pop › Late")
            #expect(try await screen.rows(of: store.title) == (1...6).map { "Late Bloom \($0)" })

            // Searching needs no accents.
            try await screen.type("renee dvorak kites", into: "Search")
            try await wait("the songs are found") { store.title == "Search" }
            #expect(try await screen.rows(of: "Search") == (1...8).map { "Paper Kites \($0)" })
            try await screen.press("Clear search")

            // All songs, the OGG file among them, in the usual order and by year.
            try await screen.click("Songs", in: "Library")
            let songs = try await screen.list("Songs").controller.rows.map(\.cells)
            #expect(songs.count == 33 && songs.contains(["Gözlərin", "Şahin", "Songs", "Tapes", "1994", "0:01"]))
            #expect(songs.contains(["Evening walk", "Unknown artist", "Unknown album", "Tapes", "", "1:00"]))
            #expect(songs.contains(["Late Bloom 4", "Renée Dvořák", "Late Bloom", "Pop › Late", "2019", "0:01"]))
            try await screen.sort("Songs", by: "Year")
            let years = try await screen.list("Songs").controller.rows.map { $0.cells[4] }
            #expect(years == years.sorted() && Set(years) == ["", "1975", "1987", "1994", "2001", "2019"], "\(years)")

            // Cover Flow above the list shows one album at a time.
            try await screen.press("Cover Flow for this list")
            #expect(store.showsFlow && store.albums.count == 6)
            #expect(try await screen.rows(of: "Songs") == (1...10).map { "Night Ferry \($0)" })
            try await screen.hit(.right, in: "Songs")
            #expect(store.flowPosition == 1)
            #expect(try await screen.rows(of: "Songs") == (1...6).map { "Blue Hour \($0)" })
            try await screen.menu(.coverFlow)
            #expect(!store.showsFlow)
            #expect(try await screen.rows(of: "Songs").count == 33)

            // A double click plays a song straight from the card, whatever kind of file it is.
            try await screen.sort("Songs", by: "Title")
            for (title, folder, kind) in [
                ("Blue Hour 1", "Jazz", "FLAC"), ("Late Bloom 1", "Pop/Late", "AAC"), ("Night Ferry 1", "Rock", "MP3"),
            ] {
                try await screen.open(title, in: "Songs")
                #expect(player.isPlaying && player.song?.file.hasPrefix(card / folder + "/") == true, "\(title)")
                #expect(player.format == kind)
            }

            // The two recordings last a minute, so there is time for the keys and the buttons.
            try await screen.click("Tapes", in: "Library")
            try await screen.sort("Tapes", by: "Title")
            #expect(try await screen.rows(of: "Tapes") == ["Evening walk", "Gözlərin", "Long way home"])
            try await screen.open("Evening walk", in: "Tapes")
            try await wait("the song plays") { player.isPlaying && player.time > 0.2 }
            #expect(player.song?.file == card / "Tapes/Evening walk.wav")
            let said = try screen.texts()
            for words in ["Evening walk", "Unknown artist", "WAV", "8 kHz, 128 kbps, mono"] { #expect(said.contains(words), "\(said)") }
            #expect(try screen.buttons().suffix(3) == ["Previous song", "Pause", "Next song"])
            try await screen.hit(.space, in: "Tapes")
            #expect(!player.isPlaying && player.song?.title == "Evening walk")
            try await screen.press("Play")
            #expect(player.isPlaying)

            // Moving around doesn't stop the music.
            try await screen.click("Songs", in: "Library")
            for (entry, title, count) in [
                ("Go to album", "Late Bloom", 6), ("Go to folder", "Pop › Late", 6), ("Go to artist", "Renée Dvořák", 14),
            ] {
                try await screen.choose(entry, onRow: "Late Bloom 3", in: "Songs")
                #expect(store.title == title)
                #expect(try await screen.rows(of: store.title).count == count)
                try await screen.press("Back")
                #expect(store.title == "Songs")
            }
            #expect(player.song?.title == "Evening walk" && player.isPlaying)

            // The demo tape is an OGG file. The Echo plays those, the Mac doesn't. "Next song" passes over it and says why.
            try await screen.press("Next song")
            var (playing, words) = (player.song?.title, problem(store) ?? store.notice?.text)
            #expect(playing == "Long way home" && player.isPlaying, "the list goes on behind a file that the Mac can't play")
            #expect(words == cantPlay)
            if store.panel != nil { try await screen.press("OK") }

            // A double click on the demo tape itself says the same, and leaves alone what plays.
            try await play("Long way home", in: "Tapes", screen)
            try await screen.open("Gözlərin", in: "Tapes")
            (playing, words) = (player.song?.title, problem(store) ?? store.notice?.text)
            #expect(words == cantPlay)
            #expect(playing == "Long way home" && player.isPlaying)
            if store.panel != nil { try await screen.press("OK") }
            #expect(changes(on: card, since: before) == [])
        }

        @Test func theCardIsPulledOutInTheMiddleOfASong() async throws {
            let image = try makeCard()
            let card = image.mount
            let before = everything(on: card)
            let backup = try CardImage(.fat32, megabytes: 64, name: "BACKUP", place: "BACKUP")
            write(Fixture.bytes("cover.jpg"), to: backup.mount / "Photos/harbour.jpg")
            let screen = start(drives: drives(image, backup))
            let (store, player) = (screen.store, screen.store.player)
            try await listen(screen)
            try await play("Evening walk", in: "Tapes", screen)

            // Another drive is pulled out. That is nothing to the music.
            backup.detach()
            unplugged()
            try await looked(store)
            #expect(store.isOnCard && store.phase == .ready && store.panel == nil && store.songs.count == 33)
            #expect(player.song?.title == "Evening walk" && player.isPlaying && player.time > 1.5)

            // Then the Echo's cable is pulled out, without Eject, in the middle of the song.
            image.detach()
            unplugged()
            try await wait("the window lets go of the card") { !store.isOnCard }
            try await wait("the card is missed") { (try? screen.buttons()) == ["Choose folder…"] }
            #expect(try await leftovers(screen) == [])
            #expect(try screen.texts().contains(hint) && !player.isPlaying)
            #expect(store.notice == nil, "nothing is said, and nothing has to be answered")
            #expect(MenuCommand.allCases.filter(store.can) == [.openFolder, .theme])

            // Plugged in again, the card is as it was, and so is the list.
            try image.attach()
            plugged()
            #expect(changes(on: card, since: before) == [])
            try await listen(screen)
            #expect(store.songs.count == 33 && player.song == nil && store.title == "Cover Flow")

            // This time the next song is asked for in the second after the cable came out, before the app has missed the card.
            // The same happens when a song ends in that second.
            try await play("Evening walk", in: "Tapes", screen)
            image.detach()
            unplugged()
            try await screen.menu(.nextSong)
            try await wait("the window lets go of the card") { !store.isOnCard }
            try await screen.rest()
            let left = problem(store)
            #expect(left == nil, "the first page comes without anything to answer")
            if store.panel != nil { try await screen.press("OK") }
            #expect(try await leftovers(screen) == [])
            try image.attach()
            #expect(changes(on: card, since: before) == [])
        }

        @Test func onlyTheFavoritesOfTheCardCanBeChanged() async throws {
            let image = try makeCard()
            let card = image.mount
            let before = everything(on: card)
            let screen = start(drives: drives(image))
            let (store, player) = (screen.store, screen.store.player)
            try await listen(screen)
            try await play("Evening walk", in: "Tapes", screen)
            try await screen.click("Songs", in: "Library")
            let rows = try await screen.rows(of: "Songs")
            try await screen.select(["Night Ferry 3", "Paper Kites 5"], in: "Songs")
            try await screen.sees("2 of 33 selected")

            // In the menu bar everything that changes songs or the card is greyed out, except the star.
            let changing: [MenuCommand] = [.undo, .edit, .move, .delete, .updateCard, .compareCard]
            for command in changing { #expect(!store.can(command), "“\(store.title(of: command))” is greyed out") }
            let offered = MenuCommand.allCases.filter(store.can)
            #expect(
                offered == [.openFolder, .find, .playPause, .nextSong, .previousSong, .favorite, .listen, .eject, .theme, .coverFlow],
                "\(offered)")

            // Their keys do nothing either, and neither does the Delete key in the list.
            for command in changing { store.perform(command) }
            try await screen.hit(.delete, in: "Songs")
            #expect(store.panel == nil && !store.isEditing && store.songs.count == 33 && store.starred.count == 5)
            #expect(try await screen.rows(of: "Songs") == rows && store.picked.count == 2)

            // The window has one button for changing, the star. The menu of a row has it too, and nothing can be dragged anywhere.
            let buttons = try screen.buttons()
            #expect(
                buttons == [
                    "Cover Flow for this list", "Theme, iPod Classic Black", "Choose music folder…", "Eject", "☆ Favorite", "Previous song",
                    "Pause", "Next song",
                ], "\(buttons)")
            for row in ["Night Ferry 3", "Gözlərin"] {
                let entries = try await screen.contextMenu(of: row, in: "Songs").items.map(\.title).filter { !$0.isEmpty }
                let star = store.areChosenStarred ? "Remove from Favorites" : "Add to Favorites"
                #expect(entries == ["Play", star, "Go to artist", "Go to album", "Go to folder", "Show in Finder"], "\(row)")
            }
            #expect(try await !screen.drag(from: "Songs", onto: "Rock", in: "Library"))
            #expect(try await !screen.drag(from: "Songs", onto: "Favorites", in: "Library"))

            // A favorite of the Echo can't be deleted, and so far nothing on the card has changed.
            try await screen.click("Favorites", in: "Library")
            try await screen.select(["Blue Hour 2"], in: "Favorites")
            #expect(store.can(.favorite) && !store.can(.delete))
            try await screen.hit(.delete, in: "Favorites")
            #expect(try await screen.rows(of: "Favorites").count == 5)
            try await screen.click("Artists", in: "Library")
            #expect(try await screen.contextMenu(of: "Halden Pike", in: "Artists").items.map(\.title) == ["Open"])
            #expect(changes(on: card, since: before) == [])

            // Its star is taken away with the button: the song leaves the favorites, and on the card only the Echo's list changes.
            let list = "Playlists/Favorite Tracks.m3u"
            // The folder has a new time, and what macOS had put next to the list is gone.
            let second = "Playlists/._Favorite Tracks.m3u"
            let changed = ["Playlists"] + (before.keys.contains(second) ? [second] : []) + [list]
            let old = String(decoding: read(card / list), as: UTF8.self).split(separator: "\n").map(String.init)
            try await screen.click("Favorites", in: "Library")
            try await screen.select(["Blue Hour 2"], in: "Favorites")
            try await screen.press("★ Favorite")
            try await wait("the star is gone") { store.starred.count == 4 && !store.isBusy }
            #expect(try await screen.rows(of: "Favorites").count == 4)
            var lines = String(decoding: read(card / list), as: UTF8.self).split(separator: "\n").map(String.init)
            #expect(changes(on: card, since: before) == changed && lines == old.filter { !$0.contains("Blue Hour 2") }, "\(lines)")

            // A song gets a star with the key, and another one from the menu of its row. The Echo's list has both at its end.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Night Ferry 3"], in: "Songs")
            #expect(store.title(of: .favorite) == "Add to Favorites")
            store.perform(.favorite)
            try await wait("the star is there") { store.starred.count == 5 && !store.isBusy }
            #expect(try store.title(of: .favorite) == "Remove from Favorites" && screen.canPress("★ Favorite"))
            try await screen.select(["Blue Hour 2"], in: "Songs")
            try await screen.press("☆ Favorite")
            try await wait("the star is back") { store.starred.count == 6 && !store.isBusy }
            lines = String(decoding: read(card / list), as: UTF8.self).split(separator: "\n").map(String.init)
            let added = ["../Rock/Halden Pike - Night Ferry 3.mp3", "../Jazz/Ilse Marchetti - Blue Hour 2.flac"]
            #expect(lines == old.filter { !$0.contains("Blue Hour 2") } + added, "\(lines)")
            #expect(changes(on: card, since: before) == changed, "only the list of favorites changed")
            #expect(!FileSystem.exists(card / second), "no hidden file is next to it, which the Echo would show as a list")
            #expect(try CardMusic.read(volumes: drives(image)).content.connections.stars.count == 6, "read again, the stars are the same")
            #expect(player.song?.title == "Evening walk" && player.isPlaying, "the music went on")

            // The look can be changed as always.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Night Ferry 3", "Paper Kites 5"], in: "Songs")
            try await screen.menu(.theme)
            try await screen.sees("Built into Podium")
            try await screen.press("Paper")
            #expect(store.theme.name == "Paper")
            try await screen.press("Done")
            #expect(try screen.canPress("Theme, Paper") && store.panel == nil)

            // The person looks something up in another program and comes back. Everything is where it was.
            cameToFront()
            try await screen.rest()
            #expect(store.isOnCard && store.theme.name == "Paper" && store.picked.count == 2)
            #expect(try await screen.rows(of: "Songs") == rows)
            #expect(player.song?.title == "Evening walk" && player.isPlaying)
            #expect(changes(on: card, since: before) == changed, "not even a hidden file was added")
            #expect(!before.keys.contains { $0.contains(".echo-library") }, "the app's notes have no place on the card")
        }

        // MARK: letting go of the card

        @Test func ejectingInTheMiddleOfASong() async throws {
            let image = try makeCard()
            let card = image.mount
            let before = everything(on: card)
            let echo = try CardImage(.fat32, megabytes: 64, name: "ECHO", place: "ECHO")
            for folder in ["Themes", "Startup"] { try FileSystem.makeFolder(echo.mount / folder) }
            let backup = try CardImage(.fat32, megabytes: 64, name: "BACKUP", place: "BACKUP")
            write(Fixture.bytes("cover.jpg"), to: backup.mount / "Photos/harbour.jpg")
            backup.detach()

            // The Echo is on its cable: its card and its own small drive are both there.
            let screen = start(drives: drives(image, echo, backup))
            let (store, player) = (screen.store, screen.store.player)
            try await listen(screen)
            try await play("Evening walk", in: "Tapes", screen)

            // Another program still has a song of the card open. Then the Mac doesn't let go of the card, and the app says so.
            let other = try #require(FileHandle(forReadingAtPath: card / "Rock/Halden Pike - Night Ferry 1.mp3"))
            try await screen.press("Eject")
            try await wait("the answer is there") { !store.isBusy && store.panel != nil }
            try await screen.sees(inUse)
            #expect(FileSystem.isMountPoint(card) && FileSystem.isMountPoint(echo.mount) && store.isOnCard && store.songs.count == 33)
            #expect(player.song == nil, "the music stops before the Mac is asked, because a card that plays can't be ejected")
            try await screen.press("OK")
            #expect(try await screen.rows(of: "Tapes").count == 3 && store.panel == nil)
            try other.close()

            // Without that program the card goes, in the middle of a song.
            try await screen.open("Evening walk", in: "Tapes")
            try await wait("the song plays") { player.isPlaying && player.time > 0.2 }
            try await screen.press("Eject")
            try await wait("the card is ejected") { !store.isOnCard && !store.isBusy }
            try await screen.sees("“mount” and “ECHO” are ejected. You can unplug them now.")
            try await wait("the card is missed") { (try? screen.buttons()) == ["Choose folder…"] }
            #expect(try await leftovers(screen) == [])
            #expect(try screen.texts().contains(hint) && !player.isPlaying)
            #expect(!FileSystem.isMountPoint(card) && !FileSystem.isMountPoint(echo.mount), "the Mac has let go of both drives")
            #expect(try FileSystem.entries(of: card).isEmpty && !store.can(.eject) && !store.can(.listen))

            // The next evening the card is in the Mac's own card reader, and a drive with backups is connected too.
            try image.attach()
            try backup.attach()
            plugged()
            #expect(changes(on: card, since: before) == [])
            let kept = everything(on: backup.mount)
            try await listen(screen)
            try await play("Long way home", in: "Tapes", screen)
            #expect(store.title(of: .eject) == "Eject")
            try await screen.menu(.eject)
            try await wait("the card is ejected") { !store.isOnCard && !store.isBusy }
            try await screen.sees("“mount” is ejected.")
            #expect(store.notice?.text == "“mount” is ejected.", "another drive is still connected, so nothing is said about unplugging")
            #expect(!FileSystem.isMountPoint(card) && player.song == nil)
            #expect(FileSystem.isMountPoint(backup.mount) && changes(on: backup.mount, since: kept) == [], "the other drive is left alone")
            try image.attach()
            #expect(changes(on: card, since: before) == [])
        }

        // MARK: the next visits

        @Test func theMacRemembersEachCardByItself() async throws {
            let image = try makeCard()
            let card = image.mount
            let borrowed = try CardImage(.exFAT)
            try FileSystem.makeFolder(borrowed.mount / ".echo")
            let same = (1...3).map { "Rock/Halden Pike - Night Ferry \($0).mp3" }
            let day = Date(timeIntervalSince1970: 1_700_000_000)
            for (i, place) in same.enumerated() {
                put(borrowed.mount / place, "Other Shore \(i + 1)", "Halden Pike", album: "Other Shore", year: "2001")
                for drive in [card, borrowed.mount] {
                    try FileManager.default.setAttributes([.modificationDate: day], ofItemAtPath: drive / place)
                }
            }
            borrowed.detach()
            image.detach()
            try image.attach()
            let screen = start(drives: drives(image, borrowed))
            let store = screen.store

            // The first evening the whole card is read, and the Mac remembers what it found.
            try await listen(screen)
            #expect(store.songs.count == 33)
            let first = names(memory)
            #expect(first.count == 1 && first[0].hasPrefix("card-") && first[0].hasSuffix(".json"), "\(first)")
            try await screen.press("Eject")
            try await wait("the card is ejected") { !store.isOnCard && !store.isBusy }

            // On the way two songs are added from another computer, one is deleted, and one gets another title.
            try image.attach()
            put(card / "Rock/Halden Pike - Night Ferry 11.mp3", "Night Ferry 11", "Halden Pike", album: "Night Ferry", year: "2001")
            put(card / "New/Mira Castell - Harbour Song.m4a", "Harbour Song", "Mira Castell", album: "Tide Tables", year: "2011")
            try FileSystem.remove(card / "Jazz/Ilse Marchetti - Blue Hour 6.flac")
            put(card / "Pop/Renée Dvořák - Paper Kites 8.mp3", "Paper Kites 8 (live)", "Renée Dvořák", album: "Paper Kites", year: "1987")
            image.detach()
            try image.attach()
            plugged()
            let before = everything(on: card)
            try await listen(screen)
            var titles = store.songs.map(\.title)
            #expect(titles.count == 34 && titles.contains("Night Ferry 11") && titles.contains("Harbour Song"))
            #expect(titles.contains("Paper Kites 8 (live)") && !titles.contains("Paper Kites 8") && !titles.contains("Blue Hour 6"))
            #expect(try await sidebar(screen).contains("New 1"))
            #expect(names(memory) == first && changes(on: card, since: before) == [])
            try await screen.press("Eject")
            try await wait("the card is ejected") { !store.isOnCard && !store.isBusy }

            // A friend's Echo. Three files on its card have the names, the sizes and the dates of three files on the first card.
            try borrowed.attach()
            try image.attach()
            for place in same {
                #expect(FileSystem.info(card / place) == FileSystem.info(borrowed.mount / place), "\(place) looks the same on both")
                #expect(read(card / place) != read(borrowed.mount / place))
            }
            image.detach()
            plugged()
            let friends = everything(on: borrowed.mount)
            try await listen(screen)
            #expect(store.songs.map(\.title).sorted() == ["Other Shore 1", "Other Shore 2", "Other Shore 3"], "this card's own songs")
            #expect(names(memory).count == 2 && names(memory).contains(first[0]), "one memory for each card")
            #expect(changes(on: borrowed.mount, since: friends) == [])
            try await screen.press("Eject")
            try await wait("the card is ejected") { !store.isOnCard && !store.isBusy }

            // The Mac's memory of the cards is damaged. Then the card is read as on the first evening, and remembered anew.
            for name in names(memory) { write(Array("{ \"version\": 1, \"songs\": {".utf8), to: memory / name) }
            try image.attach()
            plugged()
            try await listen(screen)
            titles = store.songs.map(\.title)
            #expect(titles.count == 34 && titles.contains("Paper Kites 8 (live)") && titles.contains("Night Ferry 1"))
            #expect(!titles.contains { $0.hasPrefix("Other Shore") })
            let mended = names(memory).filter { (try? JSONSerialization.jsonObject(with: Data(read(memory / $0)))) != nil }
            #expect(mended == first, "\(mended)")
            #expect(changes(on: card, since: before) == [])
        }

        @Test func anEmptyCardAndALockedCard() async throws {
            let new = try CardImage(.fat32, megabytes: 64)
            try FileSystem.makeFolder(new.mount / ".echo")
            new.detach()
            try new.attach()
            let empty = everything(on: new.mount)
            let locked = try makeCard()
            let card = locked.mount
            locked.detach()

            // A new card. The Echo has made its folder on it, and that is all.
            let screen = start(drives: drives(new, locked))
            let (store, player) = (screen.store, screen.store.player)
            try await listen(screen)
            #expect(try await sidebar(screen) == ["Cover Flow", "Favorites 0", "Artists 0", "Albums 0", "Songs 0"])
            #expect(try screen.texts().contains("No songs here") && screen.texts().contains("There is no music on this card yet."))
            #expect(try screen.buttons() == ["Theme, iPod Classic Black", "Choose music folder…", "Eject", "☆ Favorite"])
            try await screen.click("Favorites", in: "Library")
            try await screen.sees("No favorites on the card")
            try await screen.sees("Choose a song and press ☆ Favorite, or add it to Favorite Tracks on the Echo.")
            try await screen.click("Songs", in: "Library")
            try await screen.sees("There is no music on this card yet.")
            #expect(!store.can(.playPause) && !store.can(.nextSong) && store.can(.eject))
            #expect(!FileSystem.exists(memory) && changes(on: new.mount, since: empty) == [])
            try await screen.press("Eject")
            try await wait("the card is ejected") { !store.isOnCard && !store.isBusy }
            try await screen.sees("“mount” is ejected. You can unplug it now.")
            #expect(!FileSystem.isMountPoint(new.mount))

            // A card with songs whose little switch is on "Lock". Nothing can be written on it, and nothing has to be.
            try locked.attach(readOnly: true)
            plugged()
            let before = everything(on: card)
            #expect(refusal { try OpenFile(creating: card / "test.txt").write([1], at: 0) } != nil, "the card is really locked")
            try await listen(screen)
            #expect(store.songs.count == 33 && store.content.skipped.count == 1 && names(memory).count == 1)
            try await screen.sees(note)
            try await play("Evening walk", in: "Tapes", screen)
            #expect(player.song?.file == card / "Tapes/Evening walk.wav")
            try await screen.press("Eject")
            try await wait("the card is ejected") { !store.isOnCard && !store.isBusy }
            try await screen.sees("“mount” is ejected. You can unplug it now.")
            #expect(!FileSystem.isMountPoint(card) && player.song == nil)
            try locked.attach(readOnly: true)
            #expect(changes(on: card, since: before) == [])
        }

        // MARK: with a music folder

        @Test func theMusicIsOnADriveThatIsAway() async throws {
            let drive = try CardImage(.exFAT, name: "MUSIC", place: "Music Drive")
            let music = drive.mount / "Music"
            fillMusic(music)
            let image = try makeCard()
            let card = image.mount
            let before = everything(on: card)
            drive.detach()
            image.detach()

            // The app knows the music folder from earlier evenings. Tonight its drive is at the office, and the Echo is still in the bag.
            let screen = start(folder: music, drives: drives(drive, image))
            let (store, player) = (screen.store, screen.store.player)
            try await missingFolderPage(screen, offersTheCard: false)
            #expect(try screen.texts().contains(notThere) && screen.texts().contains(hint) && !store.can(.listen))

            // The Echo is plugged in. The offer comes by itself on this page too, and goes with the card.
            try image.attach()
            plugged()
            try await looked(store)
            try await missingFolderPage(screen, offersTheCard: true)
            #expect(try screen.texts().contains(notThere) && screen.texts().contains(offer) && !screen.texts().contains(hint))
            #expect(store.title(of: .listen) == "Listen from the Card" && store.can(.listen))
            image.detach()
            unplugged()
            try await looked(store)
            try await missingFolderPage(screen, offersTheCard: false)
            #expect(try screen.texts().contains(hint) && !store.can(.listen))
            try image.attach()
            plugged()
            try await looked(store)
            #expect(changes(on: card, since: before) == [])
            try await listen(screen)
            #expect(store.songs.count == 33 && store.title(of: .listen) == "Back to Music Folder" && setting(store) == music)
            #expect(try screen.buttons().suffix(4) == ["Theme, iPod Classic Black", "Back to music folder", "Eject", "☆ Favorite"])
            try await play("Evening walk", in: "Tapes", screen)

            // The drive with the music comes home while the song plays. The music goes on. The library waits behind its button.
            try drive.attach()
            plugged()
            try await looked(store)
            #expect(store.isOnCard && store.songs.count == 33 && store.panel == nil && store.notice == nil)
            #expect(player.song?.title == "Evening walk" && player.isPlaying)
            try await screen.press("Back to music folder")
            try await wait("the library opens") { !store.isOnCard && store.phase == .ready }
            #expect(store.songs.map(\.title).sorted() == ["Birch Road", "Glass", "Low Sun", "Salt", "Stairs"] && player.song == nil)
            #expect(setting(store) == music && store.title(of: .listen) == "Listen from the Card")
            #expect(
                try await sidebar(screen) == [
                    "Cover Flow", "Favorites 0", "Artists 3", "Albums 3", "Songs 5", "Removed 0", "Echo ●", "Folk 3", "Piano 2",
                ])
            try await wait("the library can fill the card") { (try? screen.canPress("Update card")) == true }
            #expect(changes(on: card, since: before) == [])

            // ⌘L goes to the card again. This time the drive with the music is taken away while a song plays.
            try await screen.menu(.listen)
            try await wait("the card is read") { store.isOnCard && store.phase == .ready }
            try await play("Long way home", in: "Tapes", screen)
            drive.detach()
            unplugged()
            try await looked(store)
            #expect(store.isOnCard && store.panel == nil && player.song?.title == "Long way home" && player.isPlaying)

            // Going back now leads to the page that says where the music is. The card is one click away.
            try await screen.menu(.listen)
            try await missingFolderPage(screen, offersTheCard: true)
            #expect(player.song == nil && store.songs.isEmpty && !store.isOnCard && setting(store) == music)
            try await listen(screen)
            #expect(store.songs.count == 33 && setting(store) == music)
            #expect(changes(on: card, since: before) == [])
        }

        @Test func aSearchAndAnOrderStayWhereTheyWereMade() async throws {
            fillMusic(music)
            let image = try makeCard()
            let card = image.mount
            let before = everything(on: card)
            let screen = start(folder: music, drives: drives(image))
            let (store, player) = (screen.store, screen.store.player)
            try await wait("the library opens") { store.phase == .ready }
            try await screen.click("Songs", in: "Library")
            let usual = try await screen.rows(of: "Songs")

            // In the library: an order, a search, and a song that plays.
            try await screen.sort("Songs", by: "Year")
            #expect(try await screen.rows(of: "Songs") != usual)
            try await screen.type("tomas", into: "Search")
            try await wait("the songs are found") { store.title == "Search" }
            #expect(try await screen.rows(of: "Search") == ["Birch Road", "Low Sun"])
            try await screen.open("Low Sun", in: "Search")
            #expect(player.song?.file.hasPrefix(music) == true)

            // ⌘L. The card starts as it always does: nothing is searched, nothing is sorted, nothing plays.
            try await screen.menu(.listen)
            try await wait("the card is read") { store.isOnCard && store.phase == .ready }
            #expect(store.title == "Cover Flow" && store.search.isEmpty && store.sorting == nil && player.song == nil && store.panel == nil)
            #expect(try await text(in: "Search", on: screen).isEmpty)
            try await screen.click("Songs", in: "Library")
            let onCard = try await screen.rows(of: "Songs")
            #expect(onCard.count == 33 && onCard.first == "Night Ferry 1" && onCard.last == "Long way home", "\(onCard)")

            // On the card: another order, another search, another song.
            try await screen.sort("Songs", by: "Title")
            try await screen.type("ferry", into: "Search")
            try await wait("the songs are found") { store.title == "Search" }
            #expect(try await screen.rows(of: "Search").count == 10)
            try await screen.open("Night Ferry 4", in: "Search")
            #expect(player.song?.file.hasPrefix(card) == true)

            // ⌘L again. The library is as it was at the start.
            #expect(store.title(of: .listen) == "Back to Music Folder")
            try await screen.menu(.listen)
            try await wait("the library is back") { !store.isOnCard && store.phase == .ready }
            #expect(store.title == "Cover Flow" && store.search.isEmpty && store.sorting == nil && player.song == nil && store.panel == nil)
            #expect(try await text(in: "Search", on: screen).isEmpty)
            try await screen.click("Songs", in: "Library")
            #expect(try await screen.rows(of: "Songs") == usual)

            // And the card too.
            try await screen.menu(.listen)
            try await wait("the card is read") { store.isOnCard && store.phase == .ready }
            try await screen.click("Songs", in: "Library")
            #expect(try await screen.rows(of: "Songs") == onCard && store.search.isEmpty && player.song == nil)
            #expect(setting(store) == music && changes(on: card, since: before) == [])
        }

        @Test func aMusicFolderIsChosenWhileListening() async throws {
            fillMusic(music)
            let image = try CardImage(.fat32, megabytes: 64)
            let card = image.mount
            try FileSystem.makeFolder(card / ".echo")
            put(card / "Road/Halden Pike - Away.mp3", "Away", "Halden Pike", album: "Night Ferry", year: "2001")
            makeLongSong(card / "Road/Evening walk.wav")
            image.detach()
            try image.attach()
            let before = everything(on: card)
            let screen = start(drives: drives(image))
            let (store, player) = (screen.store, screen.store.player)
            try await listen(screen)
            try await play("Evening walk", in: "Road", screen)

            // No music folder was ever chosen. So the way back is the way to a music folder: ⌘L opens the Mac's window for choosing one.
            #expect(store.title(of: .listen) == "Choose Music Folder…" && store.can(.listen))
            try await screen.menu(.listen)
            #expect(store.isChoosingFolder && store.isOnCard && player.isPlaying, "the music goes on behind that window")
            store.isChoosingFolder = false  // Cancel
            try await screen.rest()
            #expect(store.isOnCard && store.songs.count == 2 && player.song?.title == "Evening walk" && setting(store) == nil)

            // The button does the same. The first choice is the card itself, where the songs are that the person sees.
            try await screen.press("Choose music folder…")
            #expect(store.isChoosingFolder)
            store.isChoosingFolder = false
            store.choose(URL(fileURLWithPath: card / "Road"))
            try await screen.sees(theCardItself)
            #expect(store.isOnCard && player.isPlaying && setting(store) == nil)
            try await screen.press("OK")
            #expect(store.panel == nil && changes(on: card, since: before) == [], "no notes of the app on the card")

            // Then the folder with the music on the Mac.
            store.choose(URL(fileURLWithPath: music))
            try await wait("the library opens") { !store.isOnCard && store.phase == .ready }
            #expect(store.songs.map(\.title).sorted() == ["Birch Road", "Glass", "Low Sun", "Salt", "Stairs"] && player.song == nil)
            #expect(setting(store) == music && store.title(of: .listen) == "Listen from the Card" && store.can(.listen))
            #expect(changes(on: card, since: before) == [], "choosing a music folder is not yet a change to the card")

            // From now on the card can be updated from that folder. The two songs that are only on the card stay on it.
            try await screen.press("Update card")
            try await screen.sees("only on the card")
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.press("Done")
            #expect(names(card).count == 7 && FileSystem.exists(card / "Road/Halden Pike - Away.mp3"))

            // And listening from the card shows what is on it now. At the end of the update the card was taken off and on again to
            // check it, and the app sees a drive one second after it came.
            try await wait("the card is seen again") { store.can(.listen) }
            try await screen.menu(.listen)
            try await wait("the card is read") { store.isOnCard && store.phase == .ready }
            #expect(store.songs.count == 7 && store.title(of: .listen) == "Back to Music Folder")
        }
    }
}
