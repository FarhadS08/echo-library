import AppKit
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// The evenings of somebody whose music is on an external drive. The drive is not always connected, it gets pulled out in the middle of
    /// things, and it comes back under another name. It is a real disk in a file, formatted like most drives that are shared with other
    /// computers. Each evening also looks at what is on the drive afterwards.
    @MainActor @Suite struct MusicOnADrive {
        let home = TemporaryFolder()

        private func notThere(_ folder: String = "Music") -> String {
            "Your music folder “\(folder)” is not there. If it is on another drive, connect that drive, and your library comes back by itself. If you moved or renamed the folder, choose it again."
        }
        private let closedButtons = ["Choose another folder…", "Try again"]
        private let hint = "Only want to listen? Connect the Echo and choose Drive on its screen."

        private func makeDrive(place: String = "Music Drive") throws -> CardImage { try CardImage(.exFAT, name: "MUSIC", place: place) }

        /// What is connected to the Mac: the disks that are attached right now, and folders that stand for the Echo's card.
        private func connected(_ disks: CardImage..., folders: [String] = []) -> Volumes {
            let mounts = disks.map(\.mount)
            return Volumes(
                paths: { mounts.filter { FileSystem.isMountPoint($0) } + folders.filter { FileSystem.isDirectory($0) } },
                isConnected: { mounts.contains($0) ? FileSystem.isMountPoint($0) : FileSystem.isDirectory($0) })
        }

        private func fillMusic(_ music: String) {
            makeSong(music / "Rock/Alpha - One.mp3", "One", "Alpha", album: "First")
            makeSong(music / "Rock/Alpha - Two.mp3", "Two", "Alpha", album: "First")
            makeSong(music / "Rock/Live/Beta - Three.flac", "Three", "Beta", album: "Second", from: "untagged.flac")
            makeSong(music / "Pop/Çelik - Dört.m4a", "Dört", "Çelik", album: "Third", from: "untagged.m4a")
            makeSong(music / "Jazz/Gamma - Six.mp3", "Six", "Gamma", album: "Fourth")
            makeLongSong(music / "Jazz/Long walk.wav")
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

        /// Starts the app. Its settings are those of the last start.
        private func start(folder: String? = nil, drives: Volumes) -> TestWindow {
            let settings = home.makeSettings()
            if let folder { settings.set(folder, forKey: Store.Setting.library) }
            let store = Store(settings: settings, volumes: drives, themes: themes(), memory: home.path / "memory")
            store.player.isMuted = true
            return TestWindow(store)
        }

        /// The app is quit. Then it has let go of the music folder, and it hears nothing about drives any more.
        private func quit(_ screen: TestWindow) async {
            let store = screen.store
            store.player.stop()
            await store.engine?.close()
            store.engine = nil
            store.phase = .welcome  // a store in a test lives on, and it would open the folder again when a drive is connected
        }

        private func plugged() { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil) }
        private func unplugged() { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil) }
        /// The person comes back to the app from another program.
        private func cameToFront() { NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil) }

        private func closedReason(_ store: Store) -> String? { if case .closed(let reason) = store.phase { reason } else { nil } }
        private func problem(_ store: Store) -> String? { if case .problem(let text) = store.panel { text } else { nil } }
        private func isDone(_ store: Store) -> Bool { if case .done = store.cardStep { true } else { false } }

        /// The rows of the sidebar with their numbers, for example "Songs 6".
        private func sidebar(_ screen: TestWindow) async throws -> [String] {
            try await screen.list("Library").controller.rows.map { $0.cells.joined(separator: " ").trimmingCharacters(in: .whitespaces) }
        }

        /// Selects the first letters of a text in the window, like somebody who wants to copy it, and gives back what is selected then.
        private func selected(_ count: Int, of text: String, on screen: TestWindow) throws -> String? {
            let view = try screen.elements(.staticText).compactMap { $0.element as? NSView }.first {
                $0.accessibilityValue() as? String == text
            }
            view?.setAccessibilitySelectedTextRange(NSRange(location: 0, length: count))
            return view?.accessibilitySelectedText()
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

        /// Every file below a folder, also the hidden ones. The "._" files are left out: macOS itself puts them next to files on such a drive.
        private func everything(in folder: String) -> [String] {
            content(of: folder, hiddenToo: true).keys.filter { !$0.fileName.hasPrefix("._") }.sorted()
        }

        /// What a change that was not finished leaves in the notes of the app.
        private func leftovers(_ music: String) -> [String] {
            everything(in: music / ".echo-library").filter { name in
                name.hasSuffix(".part") || name.hasPrefix("change") || ["pending.json", "unfinished"].contains(name)
            }
        }

        // MARK: the drive is not there

        @Test func theDriveIsNotConnectedAtTheStart() async throws {
            let drive = try makeDrive()
            let music = drive.mount / "Music"
            fillMusic(music)
            let card = home.path / "CARD"
            let drives = connected(drive, folders: [card])
            var screen = start(drives: drives)
            var store = screen.store
            try await screen.sees("Choose your music folder")
            store.choose(URL(fileURLWithPath: music))
            try await wait("the library opens") { store.phase == .ready }
            #expect(
                store.songs.count == 6 && store.settings.string(forKey: Store.Setting.library) == music,
                "the place on the drive is remembered")
            try await screen.click("Songs", in: "Library")
            try await screen.open("Long walk", in: "Songs")
            try await wait("the song plays") { store.player.time > 0 }
            let before = content(of: music)
            await quit(screen)

            // The next evening the drive is still in the drawer.
            drive.detach()
            screen = start(drives: drives)
            store = screen.store
            try await wait("the page says that the folder is missing") { closedReason(store) != nil }
            #expect(Set(try screen.texts()) == ["Echo Library", notThere(), hint], "nothing else is written in the window")
            #expect(try screen.buttons() == closedButtons)
            #expect(MenuCommand.allCases.filter(store.can) == [.openFolder, .theme], "nothing else makes sense without the music")
            #expect(try selected(4, of: notThere(), on: screen) == "Your", "the text can be selected, to copy it")
            #expect(try FileSystem.entries(of: drive.mount).isEmpty, "nothing was made in the place where the drive would be")

            try await screen.press("Try again")
            try await wait("the app has looked again") { closedReason(store) != nil }
            try await screen.sees(notThere())
            #expect(try screen.buttons() == closedButtons && FileSystem.entries(of: drive.mount).isEmpty)

            // The Echo is connected instead. Now, and only now, the page offers to listen from its card.
            try FileSystem.makeFolder(card / ".echo")
            plugged()
            try await wait("the card is seen") { store.pluggedCard != nil && closedReason(store) != nil }
            try await screen.sees("Plays the songs that are on the Echo's card. Only its favorites can be changed.")
            #expect(try screen.buttons() == closedButtons + ["Listen from the card"])
            #expect(MenuCommand.allCases.filter(store.can) == [.openFolder, .listen, .theme])
            try FileManager.default.removeItem(atPath: card)
            unplugged()
            try await wait("the card is gone") { store.pluggedCard == nil && closedReason(store) != nil }
            #expect(try screen.buttons() == closedButtons)

            // The drive is connected. Nobody clicks anything.
            try drive.attach()
            plugged()
            try await wait("the library is back") { store.phase == .ready }
            #expect(
                try await sidebar(screen) == [
                    "Cover Flow", "Favorites 0", "Artists 5", "Albums 5", "Songs 6", "Removed 0", "Echo", "Jazz 2", "Pop 1", "Rock 3",
                ])
            #expect(store.player.song == nil && store.notice == nil && store.panel == nil, "it is simply there again")
            #expect(content(of: music) == before, "all of this changed nothing in the music")
            await quit(screen)
        }

        // MARK: the drive is pulled out

        @Test func theDriveIsPulledOutInTheMiddleOfEverything() async throws {
            let drive = try makeDrive()
            let music = drive.mount / "Music"
            fillMusic(music)
            let screen = start(folder: music, drives: connected(drive))
            let (store, player) = (screen.store, screen.store.player)
            try await wait("the library opens") { store.phase == .ready }
            let before = content(of: music)

            // A song plays, half a title is typed, and the panel for moving is open.
            try await screen.click("Songs", in: "Library")
            try await screen.open("Long walk", in: "Songs")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Half a ti", into: "Title")
            #expect(try screen.buttons().contains("Pause") && player.isPlaying, "the player is at the bottom of the window")
            try await screen.press("Move to…")
            try await screen.sees("Move 1 song to")
            #expect(try screen.buttons() == ["Cancel", "Move"] && player.isPlaying && store.isEditing)

            // Somebody trips over the cable.
            drive.detach()
            unplugged()
            try await wait("the library closes") { closedReason(store) != nil }
            try await screen.rest()
            #expect(Set(try screen.texts()) == ["Echo Library", notThere(), hint], "nothing else is written in the window")
            #expect(try screen.buttons() == closedButtons, "the player, the editor and the panel are gone")
            #expect(
                screen.find(ListTableView.self) == nil && player.song == nil && !store.isEditing && store.panel == nil
                    && store.notice == nil)
            #expect(try FileSystem.entries(of: drive.mount).isEmpty, "nothing was written in the place where the drive was")

            // The cable is put back in.
            try drive.attach()
            plugged()
            try await wait("the library is back") { store.phase == .ready }
            #expect(store.songs.count == 6 && content(of: music) == before, "not one byte of a song is different")
            #expect(store.title == "Cover Flow" && player.song == nil && !store.isEditing && store.panel == nil)

            // What was typed is on no disk. But the editor has kept it for this song, and now it can be finished.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            #expect(try await text(in: "Title", on: screen) == "Half a ti")
            try await screen.type("Half a title", into: "Title")
            try await screen.press("Save")
            try await screen.sees("Saved: 1 song")
            #expect(try Tags.details(of: music / "Rock/Alpha - Half a title.mp3").title == "Half a title")
            #expect(!FileSystem.exists(music / "Rock/Alpha - One.mp3"))
            await quit(screen)
        }

        @Test func theDriveIsPulledOutWhileThirtySongsAreSaved() async throws {
            let drive = try makeDrive()
            let music = drive.mount / "Music"
            fillMusic(music)
            for i in 1...30 { makeSong(music / "Many/Delta - Song \(i).mp3", "Song \(i)", "Delta", album: "Many") }
            let others = content(of: music).filter { !$0.key.hasPrefix("Many/") }
            let screen = start(folder: music, drives: connected(drive))
            let store = screen.store
            try await wait("the library opens") { store.phase == .ready }

            try await screen.click("Many", in: "Library")
            try await screen.select(try await screen.rows(of: "Many"), in: "Many")
            try await screen.press("Edit")
            try await screen.sees("Edit 30 songs")
            try await screen.type("Omega", into: "Artist")
            try await screen.press("Save", waits: false)

            // The drive goes away while the wheel in the header turns: the first songs have their new names, most of them don't.
            try await wait("the first song has its new name") {
                (try? FileSystem.entries(of: music / "Many"))?.contains { $0.name.hasPrefix("Omega - ") } == true
            }
            #expect(store.isBusy, "the app is still saving")
            drive.detach()
            try await wait("the library closes") { closedReason(store) != nil }
            try await screen.rest()
            #expect(Set(try screen.texts()) == ["Echo Library", notThere(), hint], "one page that says what is wrong")
            #expect(try screen.buttons() == closedButtons)
            #expect(store.panel == nil && store.notice == nil, "no second message on top, and nothing said that the songs were saved")
            #expect(try FileSystem.entries(of: drive.mount).isEmpty, "nothing was written in the place where the drive was")

            try drive.attach()
            plugged()
            try await wait("the library is back") { store.phase == .ready }
            #expect(store.songs.count == 36 && store.content.skipped.isEmpty)
            #expect(try await sidebar(screen).allSatisfy { !$0.hasPrefix("Can't be read") }, "no song was damaged")

            // Everything or nothing: all thirty have the new artist in their details and in their names, or none of them has.
            let many = names(music / "Many")
            var artists: Set<String> = []
            var titles: Set<String> = []
            for name in many {
                let details = try Tags.details(of: music / "Many" / name)
                let other = try await MacReader(music / "Many" / name)
                #expect(name == "\(details.artist) - \(details.title).mp3", "the name and the details agree")
                #expect(
                    other.artist == details.artist && other.title == details.title && other.album == "Many", "other programs read \(name)")
                artists.insert(details.artist)
                titles.insert(details.title)
            }
            #expect(artists == ["Omega"] || artists == ["Delta"], "\(artists)")
            #expect(titles == Set((1...30).map { "Song \($0)" }))
            try await screen.click("Many", in: "Library")
            let shown = try await screen.list("Many").controller.rows.map(\.cells)
            #expect(shown.count == 30 && Set(shown.map { $0[1] }) == artists, "the window shows what is on the drive")

            #expect(content(of: music).filter { !$0.key.hasPrefix("Many/") } == others, "the other songs were not touched")
            let outside = everything(in: music).filter { !$0.hasPrefix(".echo-library/") }
            #expect(outside == (others.keys + many.map { "Many/" + $0 }).sorted(), "no half file lies between the songs, hidden or not")
            #expect(leftovers(music) == [], "and none in the notes of the app")
            await quit(screen)
        }

        @Test func theDriveIsPulledOutWhileTheCardIsUpdated() async throws {
            let drive = try makeDrive()
            let music = drive.mount / "Music"
            for i in 1...400 { makeSong(music / "Road/Song \(i).mp3") }
            let songs = content(of: music)
            let card = try CardImage(.exFAT)
            try FileSystem.makeFolder(card.mount / ".echo")
            let screen = start(folder: music, drives: connected(drive, card))
            let store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            try await screen.sees("Card connected")
            try await screen.press("Update card")
            #expect(try await screen.rows(of: "Changes").count == 400)
            try await screen.press("Update card", waits: false)
            try await wait("the first songs are on the card") { ((try? FileSystem.entries(of: card.mount / "Road")) ?? []).count >= 5 }
            #expect(store.isCardBusy)
            drive.detach()
            unplugged()

            // The panel of the card goes away with the library, and one page says what is wrong.
            try await wait("the library closes") { closedReason(store) != nil }
            try await screen.rest()
            try await screen.sees(notThere())
            #expect(try screen.buttons() == closedButtons + ["Listen from the card"], "the card is still connected")
            #expect(store.panel == nil && !store.isCardBusy && store.notice == nil)
            #expect(try FileSystem.entries(of: drive.mount).isEmpty, "nothing was written in the place where the drive was")

            // The card holds whole songs only.
            let arrived = content(of: card.mount)
            #expect(arrived.count > 0 && arrived.count < 400, "the drive went away in the middle: \(arrived.count) songs")
            #expect(arrived.allSatisfy { songs[$0.key] == $0.value }, "every one of them is complete")
            #expect(!FileSystem.exists(card.mount / ".echo-library.part"), "and the copy that was cut off is gone")

            // The drive is back. The update is started again and brings what is missing.
            try drive.attach()
            plugged()
            try await wait("the library is back") { store.phase == .ready }
            try await screen.sees("Card connected")
            try await screen.press("Update card")
            let changes = try await screen.list("Changes").controller.rows.map(\.cells)
            #expect(changes.count == 400 - arrived.count && changes.allSatisfy { $0[1] == "new" }, "only the songs that didn't arrive")
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: 400 songs.")
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            #expect(content(of: card.mount) == songs, "every song is on the card, byte for byte")
            await quit(screen)
        }

        // MARK: the drive or the folder has another name

        @Test func theDriveHasAnotherName() async throws {
            let drive = try makeDrive(place: "Music Drive 1")
            let music = drive.mount / "Music"
            fillMusic(music)
            let card = home.folder("CARD")
            try FileSystem.makeFolder(card / ".echo")
            let drives = connected(drive, folders: [card])
            var screen = start(folder: music, drives: drives)
            var store = screen.store
            try await wait("the library opens") { store.phase == .ready }

            // Two stars, a deleted song, and a card that is up to date.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One", "Dört"], in: "Songs")
            try await screen.press("☆ Favorite")
            try await screen.select(["Six"], in: "Songs")
            try await screen.press("Delete")
            try await screen.press("Update card")
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            #expect(store.can(.undo))
            let rows = try await sidebar(screen)
            #expect(
                rows == [
                    "Cover Flow", "Favorites 2", "Artists 4", "Albums 4", "Songs 5", "Removed 1", "Echo ●", "Jazz 1", "Pop 1", "Rock 3",
                ])
            await quit(screen)

            // A Mac that still has an old "Music Drive" in its list calls the drive "Music Drive 1" the next time. The app looks for such
            // a drive among those in /Volumes, where a test can't put one. So the settings are written as they would be if the drive had
            // been there under its old name the last time.
            drive.detach()
            screen = start(folder: "/Volumes/Music Drive \(UUID().uuidString)/Music", drives: drives)
            store = screen.store
            try await wait("the page says that the folder is missing") { closedReason(store) != nil }
            try await screen.sees(notThere())
            try drive.attach()
            plugged()
            try await wait("the library is back") { store.phase == .ready }
            try await screen.sees("Using your music folder on “Music Drive 1”.")
            #expect(
                store.folder == music && store.settings.string(forKey: Store.Setting.library) == music,
                "found by the notes of the app in it")

            // Everything the app knew is in the folder, so it is all there.
            #expect(try await sidebar(screen) == rows)
            try await screen.click("Favorites", in: "Library")
            #expect(Set(try await screen.rows(of: "Favorites")) == ["One", "Dört"])
            #expect(!store.can(.undo), "but what was done before the app was quit can't be undone")
            try await screen.press("Update card")
            try await screen.sees("Nothing to do. All 5 songs are on the card.")
            try await screen.press("Done")
            try await screen.click("Removed", in: "Library")
            #expect(try await screen.rows(of: "Removed") == ["Six"])
            try await screen.select(["Six"], in: "Removed")
            try await screen.press("Put back")
            #expect(FileSystem.exists(music / "Jazz/Gamma - Six.mp3"))
            await quit(screen)

            // The new place is remembered, so the next start says nothing.
            screen = start(drives: drives)
            store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            #expect(store.folder == music && store.songs.count == 6 && store.notice == nil)
            await quit(screen)
        }

        @Test func theFolderIsRenamedOrReplacedBehindTheApp() async throws {
            let drive = try makeDrive()
            let music = drive.mount / "Music"
            fillMusic(music)
            let screen = start(folder: music, drives: connected(drive))
            let store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One", "Dört"], in: "Songs")
            try await screen.press("☆ Favorite")
            try await screen.select(["Six"], in: "Songs")
            try await screen.press("Delete")

            // In the Finder the folder gets a better name. Then the person comes back to the app.
            let renamed = drive.mount / "My Songs"
            try FileManager.default.moveItem(atPath: music, toPath: renamed)
            cameToFront()
            try await wait("the library closes") { closedReason(store) != nil }
            try await screen.sees(notThere())
            #expect(try screen.buttons() == closedButtons && store.panel == nil)
            #expect(!FileSystem.exists(music), "nothing is made where the folder was")

            try await screen.press("Choose another folder…")
            let dialog = try await screen.fileDialog()
            #expect(dialog.message == "Choose the folder that holds your music." && dialog.canChooseDirectories && !dialog.canChooseFiles)
            store.isChoosingFolder = false
            try await wait("the window for choosing closes") { screen.window.attachedSheet == nil }
            store.choose(URL(fileURLWithPath: renamed))
            try await wait("the library opens") { store.phase == .ready }
            #expect(store.settings.string(forKey: Store.Setting.library) == renamed)
            #expect(
                try await sidebar(screen) == [
                    "Cover Flow", "Favorites 2", "Artists 4", "Albums 4", "Songs 5", "Removed 1", "Echo", "Jazz 1", "Pop 1", "Rock 3",
                ])
            try await screen.click("Favorites", in: "Library")
            #expect(Set(try await screen.rows(of: "Favorites")) == ["One", "Dört"])
            try await screen.click("Removed", in: "Library")
            #expect(try await screen.rows(of: "Removed") == ["Six"])

            // Later the folder is taken away, and an empty one with the same name lies in its place.
            try FileManager.default.moveItem(atPath: renamed, toPath: drive.mount / "Elsewhere")
            try FileSystem.makeFolder(renamed)
            cameToFront()
            try await wait("the app has looked at the folder") { store.backgroundTasks == 0 }
            try await screen.rest()
            // The window doesn't go on showing songs that are gone. It says what happened.
            let replaced = "The music folder is empty or was replaced by another one. Open it again."
            try await wait("the page says why") { closedReason(store) == replaced }
            try await screen.sees(replaced)
            #expect(try screen.buttons() == closedButtons && store.songs.isEmpty)
            #expect(MenuCommand.allCases.filter(store.can) == [.openFolder, .theme])

            // An empty folder would open as a new, empty library. The app doesn't decide that by itself when a drive comes or goes.
            plugged()
            try await screen.rest()
            try await Task.sleep(for: .seconds(1.5))
            #expect(closedReason(store) == replaced)
            #expect(try FileSystem.entries(of: renamed).isEmpty, "nothing is written into the empty folder")

            // "Open it again": then the app takes the empty folder for what it is.
            try await screen.menu(.openFolder)
            #expect(store.isChoosingFolder)
            store.isChoosingFolder = false
            store.choose(URL(fileURLWithPath: renamed))
            try await wait("the empty folder opens") { store.phase == .ready && store.songs.isEmpty }
            try await screen.sees("Put music into the folder “My Songs”, and it shows up here.")
            #expect(names(drive.mount / "Elsewhere").count == 5, "the songs are where they were put")
            await quit(screen)
        }

        // MARK: other programs

        /// Another program writes new details into a song. It knows nothing about this app, and it leaves the name of the file alone.
        private func retag(_ file: String, _ edit: Edit) throws {
            let desk = TemporaryFolder()
            let copy = desk.path / "song" + file.nameAndEnding.ending
            write(read(file), to: copy)
            try Tags.edit(copy, edit, with: SongWriter(root: desk.path, notes: desk.path))
            write(read(copy), to: file)
        }

        @Test func otherProgramsChangeTheMusic() async throws {
            let drive = try makeDrive()
            let music = drive.mount / "Music"
            fillMusic(music)
            let card = home.folder("CARD")
            try FileSystem.makeFolder(card / ".echo")
            let screen = start(folder: music, drives: connected(drive, folders: [card]))
            let (store, player) = (screen.store, screen.store.player)
            try await wait("the library opens") { store.phase == .ready }
            try await screen.press("Update card")
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            try await screen.click("Songs", in: "Library")
            try await screen.open("Long walk", in: "Songs")
            try await screen.select(["One"], in: "Songs")
            #expect(
                try await sidebar(screen) == [
                    "Cover Flow", "Favorites 0", "Artists 5", "Albums 5", "Songs 6", "Removed 0", "Echo ●", "Jazz 2", "Pop 1", "Rock 3",
                ])

            // In the meantime another program works in the folder: two new songs, one song less, and one with a new title.
            makeSong(music / "Pop/Zeta - Seven.mp3", "Seven", "Zeta", album: "Fifth")
            makeSong(music / "New/Zeta - Eight.mp3", "Eight", "Zeta", album: "Fifth")
            try FileSystem.remove(music / "Rock/Live/Beta - Three.flac")
            try retag(music / "Rock/Alpha - Two.mp3", Edit(title: "Zwei", album: "Erste"))
            cameToFront()
            try await wait("the new songs appear") { store.songs.count == 7 }
            try await screen.rest()

            // The lists and the numbers follow, and what the person was doing is left alone.
            #expect(
                try await sidebar(screen) == [
                    "Cover Flow", "Favorites 0", "Artists 5", "Albums 6", "Songs 7", "Removed 0", "Echo ●", "Jazz 2", "New 1", "Pop 2",
                    "Rock 2",
                ])
            #expect(Set(try await screen.rows(of: "Songs")) == ["One", "Zwei", "Dört", "Six", "Long walk", "Seven", "Eight"])
            let (table, list) = try await screen.list("Songs")
            #expect(table.selectedRowIndexes.map { list.rows[$0].cells[0] } == ["One"], "the same song is chosen")
            try await screen.sees("1 of 7 selected")
            #expect(try screen.buttons().contains("Pause") && player.song?.title == "Long walk" && player.isPlaying, "the song goes on")

            // The card needs exactly these four changes.
            try await screen.sees("Card has the older version")
            try await screen.press("Update card: 4")
            let changes = try await screen.list("Changes").controller.rows.map { $0.cells.joined(separator: ": ") }
            #expect(
                Set(changes) == ["Zeta - Seven: new", "Zeta - Eight: new", "Alpha - Zwei: changed", "Beta - Three: deleted"], "\(changes)")
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(store) }
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            #expect(content(of: card) == content(of: music))
            await quit(screen)
        }

        // MARK: the folder can't be used

        /// Takes away the permission to write, or gives it back, for a folder and everything in it.
        private func setWritable(_ isWritable: Bool, everythingIn folder: String) {
            chmod(folder, isWritable ? 0o755 : 0o555)
            for entry in (try? FileSystem.entries(of: folder)) ?? [] {
                if entry.isDirectory {
                    setWritable(isWritable, everythingIn: folder / entry.name)
                } else {
                    chmod(folder / entry.name, isWritable ? 0o644 : 0o444)
                }
            }
        }

        @Test func theFolderLosesItsPermissions() async throws {
            // A drive like the one of the other evenings has no permissions. So this music folder is on the Mac's own disk.
            let music = home.path / "Music"
            fillMusic(music)
            makeSong(music / "Delta - Loose.mp3", "Loose", "Delta", album: "Fifth")
            var screen = start(folder: music, drives: .only([]))
            var store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            await quit(screen)
            let before = content(of: music)
            defer { setWritable(true, everythingIn: music) }  // otherwise the folder can't be thrown away after the test

            // The folder itself can't be written any more. A song in it can't get a new name then.
            chmod(music, 0o555)
            screen = start(drives: .only([]))
            store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Loose"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Tight", into: "Title")
            try await screen.press("Save")
            #expect(problem(store) == "Delta - Loose.mp3 is write-protected.")
            try await screen.press("OK")
            #expect(try await screen.rows(of: "Songs").contains("Loose") && store.songs.count == 7)
            #expect(content(of: music) == before && leftovers(music) == [], "nothing was changed halfway")
            await quit(screen)

            // Nothing in the folder can be written, as when all of it belongs to somebody else now.
            setWritable(false, everythingIn: music)
            screen = start(drives: .only([]))
            store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Uno", into: "Title")
            try await screen.press("Save")
            // The sentence is about the folder. The first file that couldn't be written is a note of the app, which nobody has ever seen.
            #expect(problem(store) == "Your music folder is write-protected, so nothing in it can be changed.")
            try await screen.press("OK")
            #expect(content(of: music) == before && leftovers(music) == [], "nothing was changed halfway")
            await quit(screen)

            // The folder can't even be looked into.
            setWritable(true, everythingIn: music)
            chmod(music, 0)
            screen = start(drives: .only([]))
            store = screen.store
            try await wait("the page says why") { closedReason(store) != nil }
            let locked =
                "macOS doesn't let Echo Library use this folder. Open System Settings, Privacy & Security, Files and Folders, and switch on everything under Echo Library."
            try await screen.sees(locked)
            #expect(try screen.buttons() == closedButtons)
            try await screen.press("Try again")
            try await wait("the app has looked again") { closedReason(store) != nil }
            try await screen.sees(locked)
            chmod(music, 0o755)
            try await screen.press("Try again")
            try await wait("the library opens") { store.phase == .ready }
            #expect(store.songs.count == 7 && content(of: music) == before)
            await quit(screen)
        }

        // MARK: a change that was cut off

        /// Removes everything in a folder. `FileManager` can't do that on such a drive: the "._" files go away with their songs, and then it
        /// misses them.
        private func empty(_ folder: String) {
            for entry in (try? FileSystem.entries(of: folder)) ?? [] {
                if entry.isDirectory { empty(folder / entry.name) }
                if FileSystem.exists(folder / entry.name) { try? FileSystem.remove(folder / entry.name) }
            }
        }

        @Test func aChangeThatWasCutOffIsFinishedAtTheNextStart() async throws {
            let drive = try makeDrive()
            let music = drive.mount / "Music"
            let notes = music / ".echo-library"

            // The Mac lost power while a new artist was written into two songs. The moment is searched for at which the first song has its
            // new name and the second one was just being written: its details say "Omega" already, its name still says "Alpha".
            var cut = 0
            var alpha: [String] = []
            repeat {
                cut += 1
                try #require(cut < 100, "no power cut leaves one song renamed and the next one half written")
                empty(music)
                fillMusic(music)
                let library = try Library(music)
                try library.scan()
                alpha = library.songs.values.filter { $0.details.artist == "Alpha" }.map(\.id)
                DiskTrouble.$current.withValue(DiskTrouble(.powerCut, after: cut)) { _ = try? library.edit(alpha, Edit(artist: "Omega")) }
            } while !(FileSystem.exists(music / "Rock/Omega - One.mp3") && FileSystem.exists(music / "Rock/Alpha - Two.mp3")
                && FileSystem.exists(notes / "change.json") && FileSystem.exists(notes / "pending.json"))

            let screen = start(folder: music, drives: connected(drive))
            let store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            #expect(store.panel == nil && store.notice == nil, "no question and no message")

            // The change is finished as a whole.
            #expect(store.songs.count == 6 && store.content.skipped.isEmpty)
            #expect(alpha.count == 2 && alpha.allSatisfy { store.songsByID[$0]?.artist == "Omega" }, "the same two recordings")
            try await screen.click("Artists", in: "Library")
            #expect(try await screen.rows(of: "Artists") == ["Beta", "Çelik", "Gamma", "Omega", "Unknown artist"])
            #expect(names(music / "Rock") == ["Live/Beta - Three.flac", "Omega - One.mp3", "Omega - Two.mp3"])
            for title in ["One", "Two"] {
                let file = music / "Rock/Omega - \(title).mp3"
                let details = try Tags.details(of: file)
                let other = try await MacReader(file)
                #expect(details.artist == "Omega" && details.title == title && details.album == "First")
                #expect(other.artist == "Omega" && other.title == title && other.album == "First", "other programs read the same")
            }
            #expect(leftovers(music) == [], "the note about the change is gone")
            #expect(!store.can(.undo), "it was not done in this evening, so it can't be undone")

            // And the library can be changed as always.
            try await screen.open("Omega", in: "Artists")
            try await screen.select(["One", "Two"], in: "Omega")
            try await screen.press("Edit")
            try await screen.type("Alpha", into: "Artist")
            try await screen.press("Save")
            try await screen.sees("Saved: 2 songs")
            #expect(names(music / "Rock") == ["Alpha - One.mp3", "Alpha - Two.mp3", "Live/Beta - Three.flac"])
            await quit(screen)
        }
    }
}
