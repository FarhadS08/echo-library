import AppKit
import SwiftUI
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// Home again with the Echo: its card is plugged in, filled, changed, compared and ejected, and the stars that were given on the way
    /// come back. Every card here is a real disk image, and everything is done in the window.
    @MainActor @Suite struct HomeAgain {
        let home = TemporaryFolder()
        var music: String { home.path / "Music" }

        private func fillMusic() {
            makeSong(music / "Rock/Alpha - One.mp3", "One", "Alpha", album: "First")
            makeSong(music / "Rock/Alpha - Two.mp3", "Two", "Alpha", album: "First")
            makeSong(music / "Rock/Live/Beta - Three.flac", "Three", "Beta", album: "Second", from: "untagged.flac")
            makeSong(music / "Pop/Çelik - Dört.m4a", "Dört", "Çelik", album: "Third", from: "untagged.m4a")
            makeSong(music / "Pop/Çelik - Beş.m4a", "Beş", "Çelik", album: "Third", from: "untagged.m4a")
            makeSong(music / "Jazz/Gamma - Six.mp3", "Six", "Gamma", album: "Fourth")
            write(Fixture.bytes("sound.wav"), to: music / "Jazz/noise.wav")
            write(Array(repeating: 60, count: 900), to: music / "Jazz/broken.mp3")  // not a song, so it never goes to a card
        }

        /// A card that the Echo has used: it has the Echo's own folder.
        private func makeCard(_ format: CardImage.Format, megabytes: Int = 200, place: String = "mount") throws -> CardImage {
            let image = try CardImage(format, megabytes: megabytes, name: "MUSIC", place: place)
            try FileSystem.makeFolder(image.mount / ".echo")
            tidy(image.mount)
            return image
        }

        /// On drives like these the Mac puts a second, hidden file next to some of the files it writes. A drive that was filled somewhere
        /// else has none of them, so the ones from getting a drive ready for a test are taken away again.
        private func tidy(_ drive: String) {
            for file in files(on: drive).keys where file.fileName.hasPrefix("._") {
                try? FileManager.default.removeItem(atPath: drive / file)
            }
        }

        /// The drives that are plugged in right now, out of these.
        private func drives(_ images: CardImage...) -> Volumes {
            let mounts = images.map(\.mount)
            return Volumes(paths: { mounts.filter { FileSystem.isMountPoint($0) } }, isConnected: { FileSystem.isMountPoint($0) })
        }

        /// Starts the app with the music folder of the last time.
        private func start(_ drives: Volumes) async throws -> TestWindow {
            let settings = home.makeSettings()
            settings.set(music, forKey: Store.Setting.library)
            let trash = home.path / "Trash"
            let store = Store(
                settings: settings, volumes: drives, themes: themes(), memory: home.path / "memory",
                trash: {
                    try FileSystem.makeFolder(trash)
                    try FileManager.default.moveItem(atPath: $0, toPath: trash / $0.fileName)
                })
            store.player.isMuted = true
            let screen = TestWindow(store)
            try await wait("the library opens") { store.phase == .ready }
            return screen
        }

        private func quit(_ screen: TestWindow) async {
            await screen.store.engine?.close()
            screen.store.engine = nil
        }

        // MARK: what a person does

        private func plugged() {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        }

        /// The app looks at the drives one second after one was connected. This waits until it has done so.
        private func looked(_ store: Store) async throws {
            try await Task.sleep(for: .milliseconds(1500))
            try await wait("the app has looked at the drives") { !store.isBusy && store.backgroundTasks == 0 }
        }

        /// The person comes back from another program.
        private func comeBack(_ store: Store) async throws {
            try await wait("the app has nothing else to do") { !store.isBusy && store.backgroundTasks == 0 }
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        }

        /// The Escape key. The windows of earlier tests are all still there, and each of them takes the key for itself when it still shows
        /// a panel or an editor. So those are put away first.
        private func hitEscape(_ screen: TestWindow) {
            for window in NSApp.windows where window !== screen.window {
                guard let old = (window.contentView as? NSHostingView<MainWindow>)?.rootView.store else { continue }
                old.panel = nil
                old.isEditing = false
            }
            NSApp.sendEvent(screen.keyEvent(53, "\u{1B}", []))
        }

        /// The Return key, without waiting for what it starts.
        /// - Returns: Whether a button took it.
        private func hitReturn(_ screen: TestWindow) -> Bool { screen.window.performKeyEquivalent(with: screen.keyEvent(36, "\r", [])) }

        /// Gives a song another title, year and so on. The editor stays open once "Edit" was pressed.
        private func change(_ field: String, of song: String, to value: String, _ screen: TestWindow) async throws {
            try await screen.select([song], in: "Songs")
            if !screen.store.isEditing { try await screen.press("Edit") }
            try await screen.type(value, into: field)
            try await screen.press("Save")
        }

        /// Presses "Update card" in the plan and waits for the result.
        private func update(_ screen: TestWindow) async throws {
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(screen.store) }
        }

        private func eject(_ screen: TestWindow) async throws {
            try await screen.press("Eject")
            try await wait("the card is ejected") { screen.store.card == nil && !screen.store.isBusy }
        }

        // MARK: what a person sees

        private func isDone(_ store: Store) -> Bool { if case .done = store.cardStep { true } else { false } }

        /// What the sidebar says behind one of its rows: the dot of the Echo, the number of favorites.
        private func mark(_ row: String, _ screen: TestWindow) async throws -> String? {
            try await screen.list("Library").controller.rows.first { $0.cells.first == row }?.cells.last
        }

        /// The rows of the plan, as "Artist - Title: what happens".
        private func changes(_ screen: TestWindow) async throws -> [String] {
            try await screen.list("Changes").controller.rows.map { $0.cells.joined(separator: ": ") }.sorted()
        }

        /// What VoiceOver reads for a meter: how far it is.
        private func meter(_ name: String, _ screen: TestWindow) throws -> String? {
            let found = try screen.elements(.unknown).first { $0.name == name }?.element as? NSObject
            return found?.value(forKey: "accessibilityValueDescription") as? String
        }

        private func text(_ path: String) -> String { String(decoding: read(path), as: UTF8.self) }

        /// Everything on a drive with its bytes, also what is hidden, but not what the Mac itself keeps on every drive.
        private func files(on drive: String) -> [String: [UInt8]] {
            var all: [String: [UInt8]] = [:]
            func visit(_ path: String) {
                for entry in (try? FileSystem.entries(of: drive / path)) ?? [] {
                    if [".Trashes", ".fseventsd", ".Spotlight-V100"].contains(entry.name) { continue }
                    if entry.isDirectory { visit(path / entry.name) } else { all[path / entry.name] = read(drive / path / entry.name) }
                }
            }
            visit("")
            return all
        }

        /// The size and the time of the last change of every file on a drive. The same before and after means that nothing was written.
        private func stamps(on drive: String) -> [String: FileSystem.Info?] {
            Dictionary(uniqueKeysWithValues: files(on: drive).keys.map { ($0, FileSystem.info(drive / $0)) })
        }

        /// The card has every song of the library, byte for byte, and besides them only what is named here.
        private func expectLibrary(on card: String, _ store: Store, with others: [String], _ location: SourceLocation = #_sourceLocation) {
            #expect(names(card) == (store.songs.map(\.path) + others).sorted(), sourceLocation: location)
            for song in store.songs { #expect(read(card / song.path) == read(song.file), "\(song.path)", sourceLocation: location) }
            let junk = files(on: card).keys.filter { $0.fileName.hasPrefix("._") || $0.hasSuffix(".part") }
            #expect(junk.isEmpty, "\(junk)", sourceLocation: location)
        }

        private let ready = "The card is ready: 7 songs. Everything that changed was read back from the card and compared."
        private let stayed = "1 file that is not in your library stayed on the card."
        private let advice =
            "Press Eject before you unplug it. Then choose Settings, Rescan Library on the Echo, so that it finds the changes."
        private let favorites = "Playlists/Favorite Tracks.m3u"
        private let box = "Also remove 1 file that is on the card but not in your library"

        // MARK: plugging in

        @Test func pluggingIn() async throws {
            fillMusic()
            // Three drives lie on the desk: an empty one, a backup of the music, and the Echo's card with a film on it.
            let blank = try CardImage(.exFAT, name: "UNTITLED", place: "Untitled")
            let backup = try CardImage(.fat32, name: "BACKUP", place: "Backup")
            let image = try makeCard(.exFAT, place: "Card")
            let card = image.mount
            for song in names(music) { write(read(music / song), to: backup.mount / song) }
            write([0], to: card / "Videos/film.mov")
            truncate(card / "Videos/film.mov", 60 << 20)
            tidy(backup.mount)
            tidy(card)
            for drive in [blank, backup, image] { drive.detach() }
            let screen = try await start(drives(blank, backup, image))
            let store = screen.store
            let cardCommands = [MenuCommand.updateCard, .compareCard, .listen, .eject]
            func buttons() throws -> [String] { try screen.buttons().filter { !$0.hasPrefix("Theme, ") } }

            // Nothing is connected.
            try await screen.sees("Card not connected")
            #expect(try !screen.canPress("Update card"))
            #expect(try await mark("Echo", screen) == "")
            #expect(cardCommands.filter(store.can).isEmpty, "all of them should be greyed out")
            try await screen.click("Echo", in: "Library")
            try await screen.sees("The Echo is not connected")
            try await screen.sees(
                "Connect it with the cable and choose Drive on its screen. Then you can update the music here, and add or remove themes, start-up screens, equalizer curves and menus."
            )
            #expect(try buttons() == ["Update card"])

            // The empty drive and the backup are plugged in. The backup has the folders of the library, but the Echo never used it.
            try blank.attach()
            try backup.attach()
            let untouched = [files(on: blank.mount), files(on: backup.mount)]
            #expect(untouched[0].isEmpty && untouched[1].count == 8)
            plugged()
            try await looked(store)
            #expect(store.card == nil && store.pluggedCard == nil)
            try await screen.sees("Card not connected")
            try await screen.sees("The Echo is not connected")
            #expect(try buttons() == ["Update card"])
            #expect(try !screen.canPress("Update card"))
            #expect(try await mark("Echo", screen) == "")
            #expect(cardCommands.filter(store.can).isEmpty)

            // Now the card. Nobody clicks anything.
            try image.attach()
            plugged()
            try await wait("the card is seen") { store.card != nil && store.pluggedCard != nil }
            let seen = try #require(store.card)
            let real = try FileManager.default.attributesOfFileSystem(forPath: card)
            #expect(seen.path == card && seen.total == real[.systemSize] as? Int)
            #expect(abs(seen.free - (real[.systemFreeSize] as? Int ?? 0)) < 1 << 20)
            try await screen.sees("Card connected, \(fileSize(seen.free)) free")
            try await screen.sees("The card is connected")
            try await screen.sees(
                "Only the card is connected. To change themes and other files on the Echo itself, connect the Echo with the cable and choose Drive on its screen."
            )
            try await screen.sees("Music card")
            try await screen.sees("\(fileSize(seen.free)) free of \(fileSize(seen.total))")
            let used = Int((1 - Double(seen.free) / Double(seen.total)) * 100)
            #expect(25...35 ~= used, "the film takes 60 of 200 MB")
            #expect(try meter("Used space", screen) == "\(used) percent")
            #expect(try buttons() == ["Update card", "Eject", "Compare every byte", "Update card"])
            #expect(try screen.canPress("Update card") && screen.canPress("Compare every byte"))
            #expect(try await mark("Echo", screen) == "●")
            #expect(cardCommands.filter(store.can) == cardCommands)
            #expect(cardCommands.map(store.title) == ["Update Card", "Compare Whole Card", "Listen from the Card", "Eject"])

            // Eject lets go of the card and of nothing else. Other drives are still there, so the app doesn't say that the cable can go.
            try await eject(screen)
            try await screen.sees("“Card” is ejected.")
            #expect(store.notice?.text == "“Card” is ejected.")
            #expect(!FileSystem.isMountPoint(card) && FileSystem.isMountPoint(blank.mount) && FileSystem.isMountPoint(backup.mount))
            #expect([files(on: blank.mount), files(on: backup.mount)] == untouched, "nothing was written to the other drives")
            try await screen.sees("The Echo is not connected")
            try await screen.sees("Card not connected")
            #expect(try await mark("Echo", screen) == "")
        }

        // MARK: the first fill

        @Test func theFirstFill() async throws {
            fillMusic()
            let image = try makeCard(.exFAT)
            let card = image.mount
            let screen = try await start(image.volumes)
            let store = screen.store
            try await screen.click("Songs", in: "Library")
            for title in ["Two", "Beş"] {
                try await screen.select([title], in: "Songs")
                try await screen.press("☆ Favorite")
            }
            try await screen.sees("Card connected")
            #expect(files(on: card).isEmpty, "\(files(on: card).keys.sorted())")

            // ⌘U. The panel first says what it is doing.
            #expect(store.can(.updateCard))
            store.perform(.updateCard)
            #expect(try screen.texts() == ["Update card", "Comparing your library with the card", "Leave the card connected."])
            #expect(try screen.buttons() == ["Stop"])
            #expect(try meter("Progress", screen) == "0 percent")

            // Then the plan.
            try await screen.rest()
            let size = fileSize(store.songs.reduce(0) { $0 + $1.size })
            #expect(try screen.texts() == ["Update card “mount”", "7", "new", "\(size) to copy"])
            #expect(
                try await changes(screen) == [
                    "Alpha - One: new", "Alpha - Two: new", "Beta - Three: new", "Gamma - Six: new", "Unknown artist - noise: new",
                    "Çelik - Beş: new", "Çelik - Dört: new",
                ], "the list of favorites comes with its songs, and the plan names it once they are on the card")
            #expect(try screen.buttons() == ["Cancel", "Update card"])
            #expect(files(on: card).isEmpty, "looking changes nothing")

            // Return is "Update card", the button that is drawn as the main one.
            #expect(hitReturn(screen), "no button answers Return")
            #expect(store.isCardBusy)
            #expect(try screen.texts() == ["Update card", "Starting", "Leave the card connected."])
            #expect(try screen.buttons() == ["Stop"])
            try await screen.sees("Checking the card itself")
            try await wait("the card is filled") { isDone(store) }

            let result = ready + "\n\n" + advice
            try await screen.sees(result)
            #expect(try screen.texts().first == "Update card" && screen.buttons() == ["Done", "Eject"])
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            expectLibrary(on: card, store, with: [favorites])
            #expect(text(card / favorites) == "#EXTM3U\n../Rock/Alpha - Two.mp3\n../Pop/Çelik - Beş.m4a\n")

            // Once more: there is nothing to do, and nothing is done.
            let filled = stamps(on: card)
            try await screen.press("Update card")
            try await screen.sees("Nothing to do. All 7 songs are on the card.")
            #expect(try screen.buttons() == ["Compare every byte", "Eject", "Done"])
            // "Done" is the highlighted button here, like "Update card" in the plan, and Return presses it.
            #expect(hitReturn(screen), "no button answers Return")
            try await wait("the panel closes") { store.panel == nil }
            #expect(stamps(on: card) == filled)
        }

        /// Escape puts the plan away. Once the card is being written, the panel stays until that is over.
        @Test func escapeInTheCardPanel() async throws {
            fillMusic()
            let image = try makeCard(.fat32)
            let card = image.mount
            let screen = try await start(image.volumes)
            let store = screen.store

            try await screen.menu(.updateCard)
            #expect(try screen.buttons() == ["Cancel", "Update card"])
            hitEscape(screen)
            #expect(store.panel == nil)
            try await screen.rest()
            #expect(try !screen.buttons().contains("Cancel") && screen.canPress("Update card"))
            try await screen.sees("Card connected")
            #expect(files(on: card).isEmpty, "nothing was copied")

            try await screen.press("Update card")
            #expect(hitReturn(screen), "no button answers Return")
            hitEscape(screen)
            #expect(store.panel == .card && store.isCardBusy)
            #expect(try screen.buttons() == ["Stop"])
            try await wait("the card is filled") { isDone(store) }

            // The result goes away with Escape too.
            try await screen.sees(advice)
            hitEscape(screen)
            #expect(store.panel == nil)
            try await screen.sees("Card is up to date")
            expectLibrary(on: card, store, with: [])
        }

        // MARK: changes at home, and things of one's own on the card

        @Test func changesAtHome() async throws {
            fillMusic()
            let image = try makeCard(.fat32)
            let card = image.mount
            let screen = try await start(image.volumes)
            let store = screen.store
            try await screen.press("Update card")
            try await update(screen)
            try await screen.press("Done")
            try await screen.sees("Card is up to date")

            // On the way somebody put a song of their own on the card and made a playlist.
            makeSong(card / "Mixes/Zeta - Own.mp3", "Own", "Zeta", album: "Mix")
            let list = card / "Playlists/My list.m3u"
            write(Array("#EXTM3U\n../Jazz/Gamma - Six.mp3\n../Mixes/Zeta - Own.mp3\n../Rock/Alpha - One.mp3\n".utf8), to: list)
            tidy(card)

            // At home: a better title, a song in another folder, a song less, a star, and a song that another program has saved.
            try await screen.click("Songs", in: "Library")
            try await change("Title", of: "One", to: "The First One", screen)
            try await screen.select(["Six"], in: "Songs")
            #expect(try await screen.drag(from: "Songs", onto: "Pop", in: "Library"))
            try await screen.select(["Dört"], in: "Songs")
            try await screen.press("Delete")
            try await screen.select(["Two"], in: "Songs")
            try await screen.press("☆ Favorite")
            makeSong(music / "Rock/Eta - Seven.mp3", "Seven", "Eta", album: "Fifth")
            try await comeBack(store)
            try await wait("the new song appears") { store.songs.contains { $0.title == "Seven" } }
            #expect(
                names(music) == [
                    "Jazz/broken.mp3", "Jazz/noise.wav", "Pop/Gamma - Six.mp3", "Pop/Çelik - Beş.m4a", "Rock/Alpha - The First One.mp3",
                    "Rock/Alpha - Two.mp3", "Rock/Eta - Seven.mp3", "Rock/Live/Beta - Three.flac",
                ])
            try await screen.sees("Card has the older version")
            #expect(store.waiting == 4, "the star is on the card already")

            // The plan says what happens to each of them, and leaves the song that is not from here alone.
            try await screen.press("Update card: 4")
            #expect(
                try await changes(screen) == [
                    "1 playlist of your own, with songs that moved: changed", "Alpha - The First One: renamed", "Eta - Seven: new",
                    "Gamma - Six: moved", "Zeta - Own: stays", "Çelik - Dört: deleted",
                ])
            let seven = fileSize(try #require(store.songs.first { $0.title == "Seven" }).size)
            #expect(
                try screen.texts() == [
                    "Update card “mount”", "1", "2", "1", "1", "new", "moved", "deleted", "only on the card", "\(seven) to copy",
                ])
            #expect(try !screen.isTicked(box))
            try await update(screen)
            try await screen.sees([ready, stayed, advice].joined(separator: "\n\n"))
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            expectLibrary(on: card, store, with: [favorites, "Playlists/My list.m3u", "Mixes/Zeta - Own.mp3"])
            #expect(try Tags.details(of: card / "Rock/Alpha - The First One.mp3").title == "The First One")
            #expect(text(card / favorites) == "#EXTM3U\n../Rock/Alpha - Two.mp3\n")
            let followed = "#EXTM3U\n../Pop/Gamma - Six.mp3\n../Mixes/Zeta - Own.mp3\n../Rock/Alpha - The First One.mp3\n"
            #expect(text(list) == followed, "the playlist finds its songs in their new places")

            // A small change later, the other song is sent away with the box.
            try await change("Year", of: "Three", to: "1999", screen)
            try await screen.press("Update card: 1")
            #expect(try await changes(screen) == ["Beta - Three: changed", "Zeta - Own: stays"])
            try await screen.tick(box)
            #expect(try screen.isTicked(box))
            #expect(try await changes(screen) == ["Beta - Three: changed", "Zeta - Own: will be removed"])
            try await update(screen)
            try await screen.sees(ready + "\n\n" + advice)
            try await screen.press("Done")
            expectLibrary(on: card, store, with: [favorites, "Playlists/My list.m3u"])
            #expect(!FileSystem.exists(card / "Mixes"), "the folder that became empty went with it")
            #expect(try Tags.details(of: card / "Rock/Live/Beta - Three.flac").year == "1999")
            #expect(text(list) == followed, "the playlist is the person's own, so it stays as it is")
        }

        // MARK: comparing

        @Test func comparingEveryByte() async throws {
            for i in 1...5 {
                makeSong(music / "Long/Delta - Long \(i).wav", from: "sound.wav")
                truncate(music / "Long/Delta - Long \(i).wav", 48 << 20)
            }
            let image = try makeCard(.exFAT, megabytes: 400)
            let card = image.mount
            let screen = try await start(image.volumes)
            let store = screen.store
            try await screen.press("Update card")
            try await update(screen)
            try await screen.press("Done")
            let before = stamps(on: card)
            #expect(before.count == 5)

            // From the Echo's page, and stopped on the way.
            try await screen.click("Echo", in: "Library")
            try await screen.press("Compare every byte", waits: false)
            #expect(try screen.texts() == ["Compare card", "Starting", "Leave the card connected."])
            #expect(try screen.buttons() == ["Stop"])
            try await wait("a part is compared") { store.progress.map { $0.done * 4 > $0.total } == true }
            #expect(try screen.texts().contains { $0.hasPrefix("Comparing Delta - Long ") })
            let part = try #require(try meter("Progress", screen).flatMap { Int($0.dropLast(" percent".count)) })
            #expect(25...99 ~= part, "\(part) percent")
            try await screen.press("Stop")
            try await screen.sees("Stopped. Not all songs were compared.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            try await screen.press("Close")
            try await screen.sees("Card is up to date")
            #expect(stamps(on: card) == before && store.waiting == 0, "stopping changes nothing")

            // From the menu bar, to the end.
            try await screen.menu(.compareCard)
            try await screen.sees("Every byte of 5 songs on the card matches your library.")
            #expect(try screen.texts().first == "Compare card" && screen.buttons() == ["Done"])
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            #expect(stamps(on: card) == before)
        }

        // MARK: stars from the Echo

        @Test func starsMadeOnTheEcho() async throws {
            fillMusic()
            let image = try makeCard(.fat32)
            let card = image.mount
            var screen = try await start(image.volumes)
            var store = screen.store
            try await screen.click("Songs", in: "Library")
            for title in ["One", "Two"] {
                try await screen.select([title], in: "Songs")
                try await screen.press("☆ Favorite")
            }
            try await screen.press("Update card")
            try await update(screen)
            #expect(text(card / favorites) == "#EXTM3U\n../Rock/Alpha - One.mp3\n../Rock/Alpha - Two.mp3\n")

            // Eject, and out with the cable.
            try await eject(screen)
            try await screen.sees("“mount” is ejected. You can unplug it now.")
            #expect(!FileSystem.isMountPoint(card) && store.panel == nil)
            try await screen.sees("Card not connected")

            // On the way the Echo gives Six a star and takes the one of One away. It writes its list in its own way.
            try image.attach()
            let fromEcho = Array("#EXTM3U\r\n../Rock/Alpha - Two.mp3\r\n../Jazz/Gamma - Six.mp3\r\n".utf8)
            write(fromEcho, to: card / favorites)
            tidy(card)
            plugged()
            func starred() -> Set<String> { Set(store.songs.filter { store.starred.contains($0.id) }.map(\.title)) }
            try await wait("the stars come over") { store.card != nil && starred() == ["Two", "Six"] }
            #expect(try await mark("Favorites", screen) == "2")
            let rows = try await screen.list("Songs").controller.rows
            #expect(Set(rows.filter { $0.mark == "★" }.compactMap(\.cells.first)) == ["Two", "Six"])
            try await screen.click("Favorites", in: "Library")
            #expect(Set(try await screen.rows(of: "Favorites")) == ["Two", "Six"])

            // Both sides agree now, so nothing waits for the card, and the Echo's list stays as the Echo wrote it.
            try await screen.sees("Card is up to date")
            try await screen.press("Update card")
            try await screen.sees("Nothing to do. All 7 songs are on the card.")
            try await screen.press("Done")
            #expect(read(card / favorites) == fromEcho)

            // The next day the stars are still the same.
            await quit(screen)
            screen = try await start(image.volumes)
            store = screen.store
            #expect(starred() == ["Two", "Six"])
            try await screen.click("Favorites", in: "Library")
            #expect(Set(try await screen.rows(of: "Favorites")) == ["Two", "Six"])
        }

        // MARK: two cards

        @Test func aSecondCard() async throws {
            fillMusic()
            let first = try makeCard(.exFAT, place: "Home card")
            let second = try makeCard(.fat32, place: "Travel card")
            makeSong(second.mount / "Trip/Zeta - Away.mp3", "Away", "Zeta", album: "Trip")
            tidy(second.mount)
            second.detach()
            let screen = try await start(drives(first, second))
            let store = screen.store
            func notes() -> [String] { ((try? FileSystem.entries(of: music / ".echo-library/cards")) ?? []).map(\.name) }

            // The card for every day is filled and ejected.
            try await screen.press("Update card")
            #expect(try screen.texts().first == "Update card “Home card”")
            try await update(screen)
            try await eject(screen)
            try await screen.sees("“Home card” is ejected. You can unplug it now.")
            #expect(notes().count == 1)

            // A change that it doesn't have yet.
            try await screen.click("Songs", in: "Library")
            try await change("Title", of: "One", to: "Uno", screen)
            try await screen.sees("1 change waiting for the card")

            // The card for journeys has never been in this Mac. It gets everything, and keeps its own song.
            try second.attach()
            plugged()
            try await wait("the second card is seen") { store.card?.path == second.mount }
            try await screen.sees("Card connected, ")
            #expect(store.waiting == nil)
            try await screen.press("Update card")
            #expect(try screen.texts().first == "Update card “Travel card”")
            let forTravel = try await changes(screen)
            #expect(forTravel.count == 8 && forTravel.contains("Zeta - Away: stays"), "\(forTravel)")
            try await update(screen)
            try await screen.sees(stayed)
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            expectLibrary(on: second.mount, store, with: ["Trip/Zeta - Away.mp3"])
            #expect(notes().count == 2, "every card has its own notes: \(notes())")
            try await screen.menu(.eject)
            try await wait("the card is ejected") { store.card == nil && !store.isBusy }
            try await screen.sees("“Travel card” is ejected. You can unplug it now.")

            // Back to the first one. The app knows that this one still has the old title.
            try first.attach()
            plugged()
            try await wait("the first card is seen") { store.card?.path == first.mount }
            try await screen.sees("Card has the older version")
            #expect(FileSystem.exists(first.mount / "Rock/Alpha - One.mp3"))
            try await screen.press("Update card: 1")
            #expect(try screen.texts().first == "Update card “Home card”")
            #expect(try await changes(screen) == ["Alpha - Uno: renamed"])
            try await update(screen)
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            expectLibrary(on: first.mount, store, with: [])
            #expect(notes().count == 2)
        }

        @Test func anotherCardAfterThePlan() async throws {
            fillMusic()
            let first = try makeCard(.exFAT, place: "Home card")
            let second = try makeCard(.fat32, place: "Card of a friend")
            makeSong(second.mount / "Rock/Zeta - Theirs.mp3", "Theirs", "Zeta", album: "Trip")
            tidy(second.mount)
            second.detach()
            let screen = try await start(drives(first, second))
            let store = screen.store
            try await screen.press("Update card")
            try await update(screen)
            try await screen.press("Done")

            // A plan for the own card.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Two"], in: "Songs")
            try await screen.press("Delete")
            try await screen.press("Update card: 1")
            #expect(try screen.texts().first == "Update card “Home card”")
            #expect(try await changes(screen) == ["Alpha - Two: deleted"])

            // While it is on the screen, the card is taken out and the one of a friend is put in.
            first.detach()
            try second.attach()
            let theirs = files(on: second.mount)
            #expect(Array(theirs.keys) == ["Rock/Zeta - Theirs.mp3"])
            try await screen.press("Update card")
            try await screen.sees("This is not the card that was compared before. Please press Update card again.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            #expect(files(on: second.mount) == theirs, "nothing happened to the other card")

            // "Try again" makes a plan for the card that is there now: all songs are new for it. The person leaves it.
            try await screen.press("Try again")
            #expect(try screen.texts().first == "Update card “Card of a friend”")
            let forFriend = try await changes(screen)
            #expect(forFriend.count == 7 && forFriend.contains("Zeta - Theirs: stays"), "\(forFriend)")
            try await screen.press("Cancel")
            #expect(files(on: second.mount) == theirs)

            // The own card again.
            second.detach()
            try first.attach()
            plugged()
            try await wait("the first card is seen") { store.card?.path == first.mount && store.waiting == 1 }
            #expect(FileSystem.exists(first.mount / "Rock/Alpha - Two.mp3"))
            try await screen.press("Update card: 1")
            #expect(try await changes(screen) == ["Alpha - Two: deleted"])
            try await update(screen)
            try await screen.press("Done")
            expectLibrary(on: first.mount, store, with: [])
        }
    }
}
