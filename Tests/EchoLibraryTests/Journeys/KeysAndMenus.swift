import AppKit
import SwiftUI
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// The menu bar and the keys in every situation the app can be in, and what happens when two things are wanted at once.
    @MainActor @Suite struct KeysAndMenus {
        let home = TemporaryFolder()
        var music: String { home.path / "Music" }
        var card: String { home.path / "CARD" }
        var echo: String { home.path / "ECHO" }

        private func fillMusic() {
            makeSong(music / "Rock/Alpha - One.mp3", "One", "Alpha", album: "First")
            makeSong(music / "Rock/Alpha - Two.mp3", "Two", "Alpha", album: "First")
            makeSong(music / "Rock/Live/Beta - Three.flac", "Three", "Beta", album: "Second", from: "untagged.flac")
            makeSong(music / "Pop/Çelik - Dört.m4a", "Dört", "Çelik", album: "Third", from: "untagged.m4a")
            makeSong(music / "Pop/Çelik - Beş.m4a", "Beş", "Çelik", album: "Third", from: "untagged.m4a")
            makeSong(music / "Jazz/Gamma - Six.mp3", "Six", "Gamma", album: "Fourth")
            write(Fixture.bytes("sound.wav"), to: music / "Jazz/noise.wav")
        }

        /// The Echo is connected with its cable: its card and its own drive are there.
        private func plugIn() {
            for place in [card / ".echo", echo / "Themes", echo / "Startup"] { try! FileSystem.makeFolder(place) }
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        }

        private func unplug() throws {
            for drive in [card, echo] where FileSystem.exists(drive) {
                try FileManager.default.moveItem(atPath: drive, toPath: home.path / UUID().uuidString)
            }
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
        }

        /// Starts the app. Its settings are those of the last start.
        private func start(drives: Volumes? = nil) -> TestWindow {
            TestWindow(
                Store(
                    settings: home.makeSettings(), volumes: drives ?? .only([card, echo]), themes: themes(), memory: home.path / "memory"))
        }

        private func open() async throws -> TestWindow {
            let screen = start()
            screen.store.open(music)
            try await wait("the library opens") { screen.store.phase == .ready }
            return screen
        }

        private func plugged() { NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil) }

        private func isPlan(_ store: Store) -> Bool { if case .plan = store.cardStep { true } else { false } }
        private func isDone(_ store: Store) -> Bool { if case .done = store.cardStep { !store.isBusy } else { false } }

        /// Return is pressed and no button takes it.
        private func returnDoesNothing(_ screen: TestWindow, _ location: SourceLocation = #_sourceLocation) async throws {
            try await Task.sleep(for: .milliseconds(60))
            let before = state(of: screen.store)
            let isTaken = screen.window.performKeyEquivalent(with: screen.keyEvent(36, "\r", []))
            #expect(!isTaken, "a button answered Return", sourceLocation: location)
            try await screen.rest()
            #expect(state(of: screen.store) == before, sourceLocation: location)
        }

        private func quit(_ screen: TestWindow) async {
            await screen.store.engine?.close()
            screen.store.engine = nil
        }

        /// Everything that a menu item could change. When a greyed item is used anyway, none of it may be different afterwards.
        private func state(of store: Store) -> String {
            let player = store.player
            return [
                "\(store.phase)", store.place.id, "\(String(describing: store.panel))", "\(store.isEditing)", "\(store.isChoosingFolder)",
                "\(store.picked.sorted())", "\(store.songs.count)", "\(store.removed.count)", "\(store.starred.sorted())",
                "\(player.song?.id ?? "-")", "\(player.isPlaying)", "\(store.showsCovers)", "\(store.searchRequests)",
                "\(store.trail.count)",
                "\(store.runningTasks)", "\(store.isOnCard)",
            ].joined(separator: " | ")
        }

        /// Exactly these menu items can be used now. A key can still arrive for one of the others; then nothing happens.
        private func expect(
            _ situation: String, on screen: TestWindow, _ usable: Set<MenuCommand>, _ location: SourceLocation = #_sourceLocation
        ) {
            let store = screen.store
            let found = MenuCommand.allCases.filter(store.can)
            #expect(found == MenuCommand.allCases.filter(usable.contains), "\(situation)", sourceLocation: location)
            let before = state(of: store)
            for command in MenuCommand.allCases where !store.can(command) { store.perform(command) }
            #expect(state(of: store) == before, "\(situation): an item that is greyed out did something", sourceLocation: location)
        }

        // MARK: the menu bar

        @Test func theMenusInEverySituation() async throws {
            fillMusic()
            var screen = start()
            var store = screen.store
            let withoutMusic: Set<MenuCommand> = [.openFolder, .theme]
            try await screen.sees("Choose your music folder")
            expect("first start, nothing connected", on: screen, withoutMusic)
            #expect(store.title(of: .playPause) == "Play" && store.title(of: .listen) == "Listen from the Card")

            plugIn()
            try await wait("the card is noticed") { store.pluggedCard != nil }
            expect("first start, the Echo is connected", on: screen, withoutMusic.union([.listen]))
            try unplug()
            try await wait("the card is gone") { store.pluggedCard == nil }
            expect("first start, the Echo was unplugged", on: screen, withoutMusic)

            // Somebody who chose a wrong, very big folder can choose another one while it is still being opened.
            store.open(music)
            #expect(store.phase == .opening)
            expect("the music folder is being opened", on: screen, withoutMusic)
            try await wait("the library opens") { store.phase == .ready }

            let library: Set<MenuCommand> = [.openFolder, .find, .theme]
            try await screen.click("Songs", in: "Library")
            expect("Songs, nothing chosen", on: screen, library.union([.coverFlow]))

            let chosen = library.union([.coverFlow, .playPause, .favorite, .edit, .move, .delete])
            try await screen.select(["One"], in: "Songs")
            expect("one song chosen", on: screen, chosen)
            #expect(store.title(of: .favorite) == "Add to Favorites")
            try await screen.select(["noise"], in: "Songs")
            expect("a recording whose details can't be edited", on: screen, chosen.subtracting([.edit]))

            try await screen.select(["One"], in: "Songs")
            try await screen.menu(.favorite)
            try await wait("the star is there") { store.starred.count == 1 }
            expect("a favorite chosen", on: screen, chosen)
            #expect(store.title(of: .favorite) == "Remove from Favorites")
            try await screen.select(["One", "Two", "Three"], in: "Songs")
            expect("three songs chosen, one of them a favorite", on: screen, chosen)
            #expect(store.title(of: .favorite) == "Add to Favorites", "it stars the two that are not starred yet")

            // From now on a song is in the player, so it can be paused and skipped whatever else is going on.
            let playing: Set<MenuCommand> = [.playPause, .nextSong, .previousSong]
            try await screen.select(["Two"], in: "Songs")
            try await screen.menu(.playPause)
            try await wait("it plays") { store.player.isPlaying }
            expect("a song plays", on: screen, chosen.union(playing))
            #expect(store.title(of: .playPause) == "Pause")

            try await screen.menu(.move)
            try await screen.sees("Move 1 song to")
            expect("a panel is open", on: screen, playing)
            try await screen.press("Cancel")

            // A change that takes long: nothing else that changes songs, the folder or the card can be started meanwhile.
            store.runningTasks += 1
            expect("a change is running", on: screen, playing.union([.find, .edit, .theme, .coverFlow]))
            store.runningTasks -= 1

            try await screen.select(["Six"], in: "Songs")
            try await screen.menu(.delete)
            try await wait("the song is removed") { store.removed.count == 1 && !store.isBusy }
            try await screen.select(["Two"], in: "Songs")
            expect("after a change", on: screen, chosen.union(playing).union([.undo]))
            store.runningTasks += 1
            #expect(!store.can(.undo), "Undo waits until the running change is done")
            store.runningTasks -= 1

            let afterChange = library.union(playing).union([.undo])
            try await screen.click("Removed", in: "Library")
            try await screen.select(["Six"], in: "Removed")
            expect("a removed song chosen", on: screen, afterChange)
            try await screen.click("Echo", in: "Library")
            expect("the Echo page", on: screen, afterChange)

            plugIn()
            try await wait("the Echo is noticed") { store.card != nil && store.echo != nil }
            let connected: Set<MenuCommand> = [.updateCard, .compareCard, .listen, .eject]
            try await screen.click("Songs", in: "Library")
            expect("the Echo is connected", on: screen, afterChange.union(connected).union([.coverFlow]))

            try await screen.menu(.updateCard)
            try await wait("the plan is made") { if case .plan = store.cardStep { true } else { false } }
            expect("the plan for the card is shown", on: screen, playing)
            try await screen.press("Update card", waits: false)
            expect("the card is being updated", on: screen, playing)
            try await wait("the card is updated") { if case .done = store.cardStep { !store.isBusy } else { false } }
            expect("the result is shown", on: screen, playing)
            try await screen.press("Done")

            // Listening from the card: everything for looking and playing, and of the changes only the star.
            try await screen.menu(.listen)
            try await wait("the card is read") { store.isOnCard && store.phase == .ready }
            try await screen.click("Songs", in: "Library")
            let onCard: Set<MenuCommand> = [.openFolder, .find, .listen, .eject, .theme, .coverFlow]
            expect("listening from the card, nothing chosen", on: screen, onCard)
            #expect(store.title(of: .listen) == "Back to Music Folder")
            try await screen.select(["Two"], in: "Songs")
            expect("listening from the card, a song chosen", on: screen, onCard.union([.playPause, .favorite]))
            try await screen.menu(.listen)
            try await wait("the music folder is back") { !store.isOnCard && store.phase == .ready && !store.songs.isEmpty }

            // The next day the drive with the music is not connected.
            await quit(screen)
            try FileManager.default.moveItem(atPath: music, toPath: home.path / "Elsewhere")
            screen = start()
            store = screen.store
            try await screen.sees("“Music” is not there")
            try await wait("the card is noticed") { store.pluggedCard != nil }
            expect("the music folder is away, the Echo is connected", on: screen, withoutMusic.union([.listen]))
            try unplug()
            try await wait("the card is gone") { store.pluggedCard == nil }
            expect("the music folder is away, nothing connected", on: screen, withoutMusic)
        }

        // MARK: keys

        /// Escape closes what is in front, one thing with each press, and never anything while the card is being written.
        @Test func escapeClosesOneThingAtATime() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")

            // Nothing is open: the key does nothing at all.
            let calm = state(of: store)
            try await screen.hitEscape()
            #expect(state(of: store) == calm)

            // The editor is open and a message comes up in front of it.
            try await screen.menu(.edit)
            store.report("The drive is full.")
            try await screen.sees("The drive is full.")
            try await screen.hitEscape()
            #expect(store.panel == nil && store.isEditing, "the message goes, the editor stays")
            try await screen.hitEscape()
            #expect(!store.isEditing)
            try await screen.hitEscape()
            #expect(state(of: store) == calm)

            // A panel that asks something: Escape is Cancel.
            try await screen.menu(.move)
            try await screen.sees("Move 1 song to")
            try await screen.hitEscape()
            #expect(store.panel == nil && store.songsByPath.map(\.path).contains("Rock/Alpha - One.mp3"), "nothing was moved")

            // Words in the search field: Escape empties it, and the editor behind it is a second press.
            try await screen.menu(.edit)
            try await screen.type("alp", into: "Search")
            try await wait("the list is searched") { store.search == "alp" && store.rows.count == 2 }
            try await screen.hitEscape()
            #expect(!store.isEditing && store.search == "alp", "the editor first")
            try await screen.type("alp", into: "Search")
            try await screen.hitEscape()
            #expect(store.search.isEmpty && store.rows.count == 7)

            // The plan for the card can be closed. Once songs are being written, nothing closes until that is over.
            plugIn()
            try await wait("the Echo is noticed") { store.card != nil }
            try await screen.menu(.updateCard)
            try await wait("the plan is made") { if case .plan = store.cardStep { true } else { false } }
            try await screen.hitEscape()
            #expect(store.panel == nil && names(card).isEmpty, "the plan is closed and the card untouched")
            try await screen.menu(.updateCard)
            try await wait("the plan is made") { if case .plan = store.cardStep { true } else { false } }
            try await screen.press("Update card", waits: false)
            #expect(store.isCardBusy)
            NSApplication.shared.sendEvent(screen.keyEvent(53, "\u{1B}", []))
            #expect(store.panel == .card && store.cardStep == .working, "Escape does not stop an update")
            try await wait("the card is updated") { if case .done = store.cardStep { !store.isBusy } else { false } }
            #expect(names(card).count == 7)
            try await screen.hitEscape()
            #expect(store.panel == nil)
        }

        /// Return presses the highlighted button of whatever is in front. Taking something away for good is never one key away.
        @Test func returnPressesTheHighlightedButton() async throws {
            fillMusic()
            let image = try CardImage(.exFAT)
            let card = image.mount
            try FileSystem.makeFolder(card / ".echo")
            let screen = start(drives: image.volumes)
            let store = screen.store
            store.open(music)
            try await wait("the library opens") { store.phase == .ready && store.card != nil }
            try await screen.click("Songs", in: "Library")

            // A message: OK.
            store.report("The drive is full.")
            try await screen.sees("The drive is full.")
            try await screen.hitReturn()
            #expect(store.panel == nil)

            // Move wants a folder first. Until one is chosen its button is grey.
            try await screen.select(["One"], in: "Songs")
            try await screen.menu(.move)
            try await screen.sees("Move 1 song to")
            try await returnDoesNothing(screen)
            try await screen.select(["Pop"], in: "Folders")
            try await screen.hitReturn()
            try await wait("the song is moved") { store.panel == nil && !store.isBusy }
            #expect(FileSystem.exists(music / "Pop/Alpha - One.mp3") && !FileSystem.exists(music / "Rock/Alpha - One.mp3"))

            // The plan: Update card. The result: Eject, the safe way to unplug.
            try await screen.menu(.updateCard)
            try await wait("the plan is made") { isPlan(store) }
            try await screen.hitReturn()
            try await wait("the card is updated") { isDone(store) }
            #expect(names(card).filter { !$0.hasPrefix("Playlists/") }.count == 7)
            try await screen.hitReturn()
            try await wait("the card is ejected") { store.card == nil && !store.isBusy }
            #expect(!FileSystem.isMountPoint(card) && store.panel == nil)

            // Nothing to do: Done.
            try image.attach()
            plugged()
            try await wait("the card is back") { store.card != nil }
            try await screen.menu(.updateCard)
            try await screen.sees("Nothing to do.")
            try await screen.hitReturn()
            #expect(store.panel == nil)

            // Every byte compared and all the same: Done.
            try await screen.menu(.compareCard)
            try await wait("the card is compared") { if case .compared = store.cardStep { !store.isBusy } else { false } }
            try await screen.sees("Every byte of 7 songs on the card matches your library.")
            try await screen.hitReturn()
            #expect(store.panel == nil)

            // A song on the card went bad: Repair the card, which shows the plan again.
            let bad = card / "Jazz/Gamma - Six.mp3"
            var bytes = read(bad)
            bytes[bytes.count / 2] ^= 0xFF
            let date = try FileManager.default.attributesOfItem(atPath: bad)[.modificationDate]
            write(bytes, to: bad)
            try FileManager.default.setAttributes([.modificationDate: date as Any], ofItemAtPath: bad)
            try await screen.menu(.compareCard)
            try await wait("the card is compared") { if case .compared = store.cardStep { !store.isBusy } else { false } }
            #expect(try screen.canPress("Repair the card"))
            try await screen.hitReturn()
            try await wait("the plan is made") { isPlan(store) }
            try await screen.hitReturn()
            try await wait("the card is repaired") { isDone(store) }
            #expect(read(bad) == read(music / "Jazz/Gamma - Six.mp3"))
            try await screen.press("Done")

            // An update that failed: Try again.
            store.cardStep = .failed("The card is too full.")
            store.panel = .card
            try await screen.sees("The card is too full.")
            try await screen.hitReturn()
            try await screen.sees("Nothing to do.")
            try await screen.hitReturn()

            // The themes: Done.
            try await screen.menu(.theme)
            try await screen.hitReturn()
            #expect(store.panel == nil)

            // Deleting many songs, the Trash and removing a file from the Echo ask first, and the answer has to be a click.
            let ids = store.songs.map(\.id)
            let questions: [(Panel, String)] = [
                (.confirmRemoval(ids), "Delete 7 songs?"), (.confirmTrash(ids), "Move 7 songs to the Trash?"),
                (.confirmEchoRemoval(.themes, "Night.pth"), "Remove “Night” from the Echo?"),
            ]
            for (question, title) in questions {
                store.panel = question
                try await screen.sees(title)
                #expect(try screen.canPress("Cancel"))
                try await returnDoesNothing(screen)
                #expect(store.panel == question && store.songs.count == 7)
                try await screen.hitEscape()
                #expect(store.panel == nil)
            }
        }

        /// The Mac's window for choosing a file has its own Escape. It closes only that window and nothing of the app behind it.
        @Test func escapeInAFileWindowLeavesTheAppAlone() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.menu(.edit)
            try await screen.menu(.openFolder)
            let dialog = try await screen.fileDialog()
            let before = state(of: store)
            // The key is pressed in the file window, which has the keyboard then.
            try await screen.hitEscape(in: dialog)
            #expect(state(of: store) == before && store.isEditing, "the editor is still open")
            store.isChoosingFolder = false
            try await wait("the window for choosing closes") { screen.window.attachedSheet == nil }
            try await screen.hitEscape()
            #expect(!store.isEditing, "without the file window, Escape closes the editor again")
        }

        /// ⌘Z belongs to the text while somebody is typing, and to the library otherwise. What was undone in the library is not redone.
        @Test func undoInAFieldAndInAList() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Six"], in: "Songs")
            try await screen.menu(.delete)
            try await wait("the song is removed") { store.removed.count == 1 && !store.isBusy }

            try await screen.select(["One"], in: "Songs")
            try await screen.menu(.edit)
            try await screen.type("Uno", into: "Title")
            func title() -> String? { screen.find(NSTextField.self) { $0.isEditable && $0.accessibilityLabel() == "Title" }?.stringValue }
            #expect(title() == "Uno")
            #expect(try screen.canPress("Save"))
            NSApplication.shared.sendEvent(screen.keyEvent(6, "z"))
            try await screen.rest()
            #expect(title() == "One" && store.removed.count == 1, "the typing is undone, the deleted song stays deleted")
            NSApplication.shared.sendEvent(screen.keyEvent(6, "z", [.command, .shift]))
            try await screen.rest()
            #expect(title() == "Uno" && store.removed.count == 1)

            // The keyboard is in the list again: now it is the library's Undo.
            try await screen.hitEscape()
            try await screen.select(["Two"], in: "Songs")
            #expect(store.title(of: .undo) == "Undo")
            try await screen.menu(.undo)
            try await wait("the song is back") { store.removed.isEmpty && store.songs.count == 7 && !store.isBusy }
            #expect(!store.can(.undo), "one step back, and no way forward again")
            #expect(FileSystem.exists(music / "Jazz/Gamma - Six.mp3"))
        }

        // MARK: the short messages

        /// A notice goes away by itself, a newer one takes its place, and Undo is offered only while it can be done.
        @Test func noticesComeAndGo() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Six"], in: "Songs")
            let first = ContinuousClock.now
            try await screen.menu(.delete)
            try await screen.sees("Deleted Six")
            #expect(try screen.canPress("Undo"))

            // A panel is in front: nothing behind it can be pressed, the Undo of the notice included.
            try await screen.menu(.theme)
            #expect(try !screen.buttons().contains("Undo"))
            try await screen.press("Done")
            #expect(try screen.canPress("Undo"))

            // Three seconds later another song is deleted. Its notice stays for its own six seconds.
            try await Task.sleep(until: first + .seconds(3))
            try await screen.select(["One"], in: "Songs")
            let second = ContinuousClock.now
            try await screen.menu(.delete)
            try await screen.sees("Deleted One")
            #expect(try !screen.texts().contains { $0.contains("Deleted Six") })
            try await Task.sleep(until: first + .seconds(6.6))
            #expect(store.notice?.text == "Deleted One", "the time of the first notice doesn't end the second one")
            try await wait("the notice goes away") { store.notice == nil }
            let shown = ContinuousClock.now - second
            #expect(shown > .seconds(5.5) && shown < .seconds(9), "\(shown)")
            #expect(try !screen.buttons().contains("Undo") && store.can(.undo), "the menu still undoes it")

            // Undo from the notice itself. The notice about that has no Undo of its own, and the menu goes one more step back.
            try await screen.select(["Two"], in: "Songs")
            try await screen.menu(.delete)
            try await screen.sees("Deleted Two")
            try await screen.press("Undo")
            try await wait("the song is back") { store.removed.count == 2 && !store.isBusy }
            try await screen.sees("Undone")
            #expect(try !screen.buttons().contains("Undo") && store.can(.undo))
            try await screen.menu(.undo)
            try await screen.menu(.undo)
            try await wait("all songs are back") { store.removed.isEmpty && store.songs.count == 7 && !store.isBusy }
            #expect(!store.can(.undo), "nothing is left to undo")

            // A very long message in the smallest window: it scrolls inside its panel, and its button stays in reach.
            screen.window.setContentSize(NSSize(width: 1080, height: 600))
            store.report((1...80).map { "Song number \($0) did not arrive on the card." }.joined(separator: "\n"))
            try await screen.sees("Song number 80 did not arrive")
            let button = try #require(try screen.elements(.button).last { $0.name == "OK" }?.element)
            let place = try #require(button.accessibilityFrame?())
            #expect(screen.window.frame.contains(place), "\(place) in \(screen.window.frame)")
            try await screen.press("OK")
            #expect(store.panel == nil)
        }

        // MARK: two at once

        /// The same music folder can't be open in two copies of the app. The second one says so and gets it once the first has quit.
        @Test func aSecondEchoLibraryOnTheSameFolder() async throws {
            fillMusic()
            let first = try await open()
            let second = start()
            try await second.sees("This music folder is already open in another Echo Library.")
            #expect(second.store.songs.isEmpty && second.store.engine == nil)
            #expect(try second.canPress("Try again") && second.canPress("Choose another folder…"))
            try await second.press("Try again")
            try await second.sees("This music folder is already open in another Echo Library.")

            // The first one goes on as if nothing had happened.
            let one = try #require(first.store.songs.first { $0.title == "One" })
            first.store.edit([one.id], Edit(title: "Uno"))
            try await settled(first.store)
            #expect(try Tags.details(of: music / "Rock/Alpha - Uno.mp3").title == "Uno" && first.store.phase == .ready)

            // Now the first one quits. "Try again" was pressed above; here the same is asked without the button, because a drive that
            // appears anywhere on the Mac makes the second one try by itself, and then the button is gone before it can be pressed.
            await quit(first)
            second.store.openLastFolder()
            try await wait("the library opens") { second.store.phase == .ready }
            #expect(second.store.songs.count == 7 && second.store.songs.contains { $0.title == "Uno" })
        }

        private func fillMany() {
            for i in 1...30 { makeSong(music / "Many/Delta - Song \(i).mp3", "Song \(i)", "Delta", album: "Old") }
        }

        private func albums(in folder: String) throws -> Set<String> {
            Set(try names(folder).filter { $0.hasPrefix("Many/") }.map { try Tags.details(of: folder / $0).album })
        }

        /// Starts a change of 30 songs, which takes a moment, and comes back while it is still running.
        private func startLongEdit(_ screen: TestWindow) async throws {
            try await screen.click("Many", in: "Library")
            try await screen.select((1...30).map { "Song \($0)" }, in: "Many")
            try await screen.menu(.edit)
            try await screen.type("New", into: "Album")
            try await screen.press("Save", waits: false)
            #expect(screen.store.isBusy)
        }

        /// One thing at a time: while a change runs, nothing else that changes songs or the card can be started, and nothing is done half.
        @Test func twoThingsAtOnce() async throws {
            fillMusic()
            fillMany()
            plugIn()
            let screen = try await open()
            let store = screen.store
            try await wait("the Echo is noticed") { store.card != nil }
            #expect(screen.find(NSProgressIndicator.self) == nil, "nothing is running")

            try await startLongEdit(screen)
            #expect(screen.find(NSProgressIndicator.self) != nil, "the header shows that something is running")
            let waiting: [MenuCommand] = [.updateCard, .compareCard, .eject, .favorite, .move, .delete, .undo, .openFolder]
            #expect(waiting.filter(store.can) == [])
            for command in waiting { store.perform(command) }
            #expect(store.panel == nil && !store.isChoosingFolder && !store.isCardBusy)
            #expect(
                try !screen.canPress("Update card") && !screen.canPress("☆ Favorite") && !screen.canPress("Delete")
                    && !screen.canPress("Save"))
            try await settled(store)
            try await wait("the sign in the header goes away") { screen.find(NSProgressIndicator.self) == nil }
            #expect(try albums(in: music) == ["New"] && store.removed.isEmpty && store.starred.isEmpty)

            // While the plan for the card is made, the card can't be ejected and no song can be changed.
            #expect(store.can(.updateCard))
            store.perform(.updateCard)
            #expect(store.cardStep == .looking && store.isCardBusy)
            #expect(MenuCommand.allCases.filter(store.can) == [.playPause], "music may play while the card is looked at")
            for command in MenuCommand.allCases where command != .playPause { store.perform(command) }
            #expect(store.panel == .card && store.card != nil && store.cardStep == .looking)
            try await wait("the plan is made") { isPlan(store) }
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(store) }
            try await screen.press("Done")

            // What the window says, what is in the folder and what is on the card are the same.
            let songs = names(card).filter { !$0.hasPrefix("Playlists/") && !$0.hasPrefix(".") }
            #expect(songs == store.songsByPath.map(\.path).sorted() && songs.count == 37)
            for path in songs { #expect(read(card / path) == read(music / path), "\(path)") }
            #expect(try albums(in: card) == ["New"])
        }

        // MARK: quitting

        /// Quitting never cuts a change in two and never asks a question, except while songs are being written to the card.
        @Test func quittingInEverySituation() async throws {
            fillMusic()
            fillMany()
            let image = try CardImage(.exFAT)
            let card = image.mount
            try FileSystem.makeFolder(card / ".echo")
            var questions = 0
            func start() async throws -> (TestWindow, AppDelegate) {
                let screen = self.start(drives: image.volumes)
                if screen.store.phase == .welcome { screen.store.open(music) }
                // The window before this one was closed a moment ago and may not have let go of the music folder yet. "Try again" opens it.
                try await wait("the library opens") {
                    switch screen.store.phase {
                    case .closed, .welcome: screen.store.open(music)
                    case .opening, .ready: break
                    }
                    return screen.store.phase == .ready && screen.store.card != nil
                }
                let app = AppDelegate()
                app.store = screen.store
                app.wantsToQuitDuringUpdate = {
                    questions += 1
                    return true
                }
                return (screen, app)
            }
            /// ⌘Q, or the red button of the window. The app answers "later", finishes or stops at a safe place, and is gone.
            func quitLater(_ what: Comment, _ screen: TestWindow, _ app: AppDelegate) async throws {
                #expect(screen.store.isBusy, what)
                #expect(app.applicationShouldTerminate(NSApp) == .terminateLater, what)
                try await wait("it comes to an end") { !screen.store.isBusy }
                await quit(screen)
            }
            func cardSongs() -> [String] { names(card).filter { !$0.hasPrefix("Playlists/") && !$0.hasPrefix(".") } }

            // Nothing is going on.
            var (screen, app) = try await start()
            #expect(app.applicationShouldTerminate(NSApp) == .terminateNow)

            // A change of 30 songs is finished first.
            try await startLongEdit(screen)
            try await quitLater("30 songs are being changed", screen, app)
            #expect(try albums(in: music) == ["New"])
            #expect(!FileSystem.exists(music / ".echo-library/change.json") && !FileSystem.exists(music / ".echo-library/pending.json"))

            // The plan for the card is being made: nothing was written anywhere.
            (screen, app) = try await start()
            #expect(screen.store.songs.count == 37)
            screen.store.perform(.updateCard)
            try await quitLater("the plan is being made", screen, app)
            #expect(cardSongs().isEmpty)

            // Now the card is filled, and then every byte is compared.
            (screen, app) = try await start()
            try await screen.menu(.updateCard)
            try await wait("the plan is made") { isPlan(screen.store) }
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(screen.store) }
            try await screen.press("Done")
            let filled = cardSongs()
            #expect(filled.count == 37)
            screen.store.perform(.compareCard)
            try await quitLater("every byte is being compared", screen, app)
            #expect(cardSongs() == filled)
            for path in filled { #expect(read(card / path) == read(music / path), "\(path)") }

            // The card is being read for listening. Reading changes nothing, so the app may go at once or a moment later.
            (screen, app) = try await start()
            screen.store.perform(.listen)
            #expect(screen.store.isReadingCard)
            #expect(app.applicationShouldTerminate(NSApp) != .terminateCancel)
            try await wait("it comes to an end") { !screen.store.isBusy && !screen.store.isReadingCard }
            await quit(screen)
            #expect(cardSongs() == filled)

            // The card is being ejected.
            (screen, app) = try await start()
            screen.store.perform(.eject)
            try await quitLater("the card is being ejected", screen, app)
            #expect(!FileSystem.isMountPoint(card))

            #expect(questions == 0, "only songs being written to the card are worth a question")
            // After all of that the music folder opens at once, and the card is what it was.
            try image.attach()
            (screen, app) = try await start()
            #expect(screen.store.songs.count == 37 && screen.store.removed.isEmpty)
            try await screen.menu(.updateCard)
            try await screen.sees("Nothing to do. All 37 songs are on the card.")
        }

        /// Every shortcut means one thing, and none of them is a key that every Mac app already uses for something else.
        @Test func everyShortcutMeansOneThing() {
            func spelled(_ shortcut: KeyboardShortcut) -> String {
                let names: [KeyEquivalent: String] = [.rightArrow: "→", .leftArrow: "←", .delete: "⌫"]
                return (shortcut.modifiers.contains(.shift) ? "⇧" : "") + (shortcut.modifiers.contains(.command) ? "⌘" : "")
                    + (names[shortcut.key] ?? String(shortcut.key.character).uppercased())
            }
            let shortcuts = Dictionary(
                uniqueKeysWithValues: MenuCommand.allCases.compactMap { command in command.shortcut.map { (command, spelled($0)) } })
            #expect(
                shortcuts == [
                    .openFolder: "⌘O", .undo: "⌘Z", .find: "⌘F", .nextSong: "⌘→", .previousSong: "⌘←", .favorite: "⌘D", .edit: "⌘E",
                    .move: "⇧⌘M", .delete: "⌘⌫", .updateCard: "⌘U", .listen: "⌘L", .theme: "⌘T", .coverFlow: "⌘K", .back: "⌘[",
                ])
            #expect(Set(shortcuts.values).count == shortcuts.count)
            let takenByTheMac = ["⌘Q", "⌘W", "⌘H", "⌘M", "⌘,", "⌘C", "⌘V", "⌘X", "⌘A", "⌘N", "⌘P", "⌘S", "⇧⌘Z"]
            #expect(Set(shortcuts.values).isDisjoint(with: takenByTheMac))
            #expect(MenuCommand.allCases.filter { $0.shortcut == nil } == [.playPause, .compareCard, .eject])
        }
    }
}
