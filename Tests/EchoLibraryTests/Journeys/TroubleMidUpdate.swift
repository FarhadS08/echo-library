import AppKit
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// Evenings on which the update of the card does not go smoothly: somebody presses Stop, the card is pulled out, it is too small,
    /// locked or damaged, or the music folder has something that a card can't take. Each time the window has to say what is wrong in
    /// one sentence, the card has to stay usable, and one more update has to put everything right.
    @MainActor @Suite struct TroubleMidUpdate {
        let home = TemporaryFolder()
        var music: String { home.path / "Music" }

        /// A real card on a cable is far slower than a disk image. This one takes its time whenever the app asks whether it is still
        /// connected, which the app does before every song and after every piece of one. So there is time to press Stop.
        private final class Pace: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0.0
            var seconds: Double {
                get { lock.withLock { value } }
                set { lock.withLock { value = newValue } }
            }
        }
        private let pace = Pace()

        private func drives(_ image: CardImage) -> Volumes {
            let (real, pace) = (image.volumes, pace)
            return Volumes(paths: real.paths) {
                Thread.sleep(forTimeInterval: pace.seconds)
                return real.isConnected($0)
            }
        }

        /// Forty songs of three kinds in four folders.
        private func fillMusic() {
            for (folder, artist, kind) in [
                ("Rock", "Alpha", "mp3"), ("Pop", "Çelik", "m4a"), ("Jazz", "Gamma", "flac"), ("Folk", "Delta", "mp3"),
            ] {
                for number in 1...10 {
                    makeSong(
                        music / folder / "\(artist) - \(folder) \(number).\(kind)", "\(folder) \(number)", artist, album: "\(folder) Album",
                        from: "untagged.\(kind)")
                }
            }
        }

        /// A card that the Echo has used once.
        private func makeCard(_ format: CardImage.Format = .exFAT, megabytes: Int = 200) throws -> CardImage {
            let image = try CardImage(format, megabytes: megabytes)
            try FileSystem.makeFolder(image.mount / ".echo")
            return image
        }

        /// Starts the app with the music folder of the last time and this card.
        private func open(_ image: CardImage) async throws -> TestWindow {
            let settings = home.makeSettings()
            settings.set(music, forKey: Store.Setting.library)
            let trash = home.path / "Trash"
            let store = Store(
                settings: settings, volumes: drives(image), themes: themes(), memory: home.path / "memory",
                trash: {
                    try FileSystem.makeFolder(trash)
                    try FileManager.default.moveItem(atPath: $0, toPath: trash / $0.fileName)
                })
            let screen = TestWindow(store)
            try await wait("the library opens") { store.phase == .ready }
            try await wait("the card is seen") { store.card != nil }
            return screen
        }

        private func plugged() {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        }
        private func unplugged() {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
        }
        /// The person comes back from the Finder.
        private func comeBack() {
            NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        }

        private func isDone(_ store: Store) -> Bool { if case .done = store.cardStep { true } else { false } }

        /// The number of the song that is being copied, as the panel says it: "Copying 3 of 30: Jazz 3".
        private func copying(_ store: Store) -> Int {
            guard let text = store.progress?.text, text.hasPrefix("Copying ") else { return 0 }
            return Int(text.dropFirst(8).prefix { $0.isNumber }) ?? 0
        }

        /// The rows of the plan, as "song: change".
        private func changes(_ screen: TestWindow) async throws -> [String] {
            try await screen.list("Changes").controller.rows.map { $0.cells.joined(separator: ": ") }
        }

        /// Every file on the card, also the hidden ones, apart from the folders that macOS makes on every drive.
        private func everything(on card: String) -> [String: [UInt8]] {
            content(of: card, hiddenToo: true).filter { file in
                ![".Trashes/", ".fseventsd/", ".Spotlight-V100/"].contains(where: file.key.hasPrefix)
            }
        }

        /// What an interrupted copy or the Mac itself may leave behind on a card.
        private func leftovers(_ card: String) -> [String] {
            everything(on: card).filter { file in
                file.key.fileName.hasPrefix("._") && file.value.starts(with: [0, 5, 0x16, 7]) || file.key.hasSuffix(".part")
            }.keys.sorted()
        }

        /// The card has every song of the library, byte for byte, and nothing else.
        private func expectSameSongs(_ card: String, _ location: SourceLocation = #_sourceLocation) {
            let mine = content(of: music).filter { Tags.isSong($0.key) }
            let there = content(of: card).filter { Tags.isSong($0.key) }
            #expect(there.keys.sorted() == mine.keys.sorted(), sourceLocation: location)
            #expect(there.filter { mine[$0.key] != $0.value }.keys.sorted() == [], "different content", sourceLocation: location)
            #expect(leftovers(card) == [], sourceLocation: location)
        }

        // MARK: stopping

        @Test func stoppingTwiceAndFinishing() async throws {
            fillMusic()
            let image = try makeCard()
            let card = image.mount
            // The rock songs were dragged to the card in the Finder some time ago.
            for path in names(music) where path.hasPrefix("Rock/") { write(read(music / path), to: card / path) }
            let before = everything(on: card)
            let screen = try await open(image)
            let store = screen.store
            try await screen.sees("Card connected")

            // Stop while the app still looks at what is on the card.
            pace.seconds = 0.03
            try await screen.press("Update card", waits: false)
            try await wait("the card is being compared") { store.progress?.text.hasPrefix("Comparing ") == true }
            #expect(try screen.buttons() == ["Stop"], "nothing else can be pressed while the card is looked at")
            try await screen.press("Stop")
            try await screen.sees("Stopped. Nothing on the card was changed.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            #expect(everything(on: card) == before, "the card is as it was")

            // The second time the plan is read, the update is started, and Stop is pressed after a few songs.
            try await screen.press("Try again")
            try await screen.sees("Update card “mount”")
            let plan = try await changes(screen)
            #expect(plan.count == 30 && plan.allSatisfy { $0.hasSuffix(": new") }, "the rock songs are there already: \(plan)")
            pace.seconds = 0.05
            try await screen.press("Update card", waits: false)
            try await wait("a few songs are copied") { copying(store) >= 3 }
            try await screen.sees("Leave the card connected.")
            try await screen.press("Stop")
            pace.seconds = 0
            try await screen.sees("Stopped. The card is fine, only not complete yet. Press Update card again to finish.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            let half = content(of: card)
            #expect((12..<40).contains(half.count), "\(half.count) songs")
            #expect(half.allSatisfy { read(music / $0.key) == $0.value }, "every song that is there is complete")
            #expect(leftovers(card) == [], "and no half song is left")

            // Update card again finishes it. Only what is still missing is copied.
            try await screen.press("Close")
            try await screen.press("Update card")
            let rest = try await changes(screen)
            #expect(rest.count == 40 - half.count && rest.allSatisfy { $0.hasSuffix(": new") }, "\(rest)")
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: 40 songs. Everything that changed was read back from the card and compared.")
            try await screen.sees("10 songs were already on the card before this app saw it. To save time I only compared parts of them.")
            expectSameSongs(card)

            // The rock songs were only looked at in three places each. Now all of them are read.
            try await screen.press("Compare every byte")
            try await wait("everything is compared") { !store.isBusy }
            try await screen.sees("Every byte of 40 songs on the card matches your library.")
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
        }

        /// Changes one byte in the middle of a file. Its size and its times stay as they were, as when a card goes bad.
        private func damage(_ path: String, _ location: SourceLocation = #_sourceLocation) -> [UInt8] {
            var times = stat()
            stat(path, &times)
            let file = FileSystem.info(path)
            var bytes = read(path)
            bytes[bytes.count / 2] ^= 0xFF
            write(bytes, to: path)
            #expect(utimensat(AT_FDCWD, path, [times.st_atimespec, times.st_mtimespec], 0) == 0, sourceLocation: location)
            #expect(FileSystem.info(path) == file && read(path) == bytes, "the file looks as before", sourceLocation: location)
            return bytes
        }

        @Test func stoppingWhileTheCopiesAreReadBack() async throws {
            fillMusic()
            let image = try makeCard()
            let card = image.mount
            let screen = try await open(image)
            let store = screen.store

            // Everything is copied, and Stop is pressed while the app reads the first copies back from the card.
            try await screen.press("Update card")
            try await screen.press("Update card", waits: false)
            try await wait("everything is copied") { store.progress?.text == "Checking the card itself" }
            pace.seconds = 0.1
            try await wait("the copies are read back") {
                store.progress.map { $0.text.hasPrefix("Checking ") && $0.text != "Checking the card itself" } == true
            }
            try await screen.press("Stop")
            pace.seconds = 0
            try await screen.sees("Stopped. The card is fine, only not complete yet. Press Update card again to finish.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            expectSameSongs(card)
            try await screen.press("Close")
            try await screen.sees("Card connected")

            // One of the copies that nobody has read back goes bad. The next update has to read them, and finds it.
            let bad = damage(card / "Rock/Alpha - Rock 9.mp3")
            try await screen.press("Update card")
            #expect(try await changes(screen) == ["Alpha - Rock 9: changed"])
            #expect(read(card / "Rock/Alpha - Rock 9.mp3") == bad)
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: 40 songs. Everything that changed was read back from the card and compared.")
            try await screen.press("Done")
            expectSameSongs(card)
            try await screen.sees("Card is up to date")
            try await screen.press("Update card")
            try await screen.sees("Nothing to do. All 40 songs are on the card.")
            #expect(try screen.buttons() == ["Compare every byte", "Eject", "Done"])
            try await screen.press("Done")
        }

        // MARK: the card is gone, too small or locked

        /// The plan's rows for the songs that are not on the card as they are in the library.
        private func stillMissing(_ store: Store, on card: String) -> Set<String> {
            Set(
                store.songs.compactMap { song -> String? in
                    let isThere = FileSystem.exists(card / song.path)
                    if isThere, read(card / song.path) == read(song.file) { return nil }
                    return "\(song.artist) - \(song.title): \(isThere ? "changed" : "new")"
                })
        }

        /// Starts the update that the plan on the screen offers, and pulls the card out of the Mac while the third song is on its way.
        private func startAndPullOut(_ image: CardImage, _ screen: TestWindow, _ location: SourceLocation = #_sourceLocation) async throws {
            let store = screen.store
            pace.seconds = 0.1
            try await screen.press("Update card", waits: false, location)
            try await wait("a few songs are copied") { copying(store) >= 3 }
            image.detach()
            unplugged()
            pace.seconds = 0
            try await wait("the update gives up") { !store.isBusy }
            try await screen.sees("The card is no longer connected. Connect it and press Update card again.", location)
            #expect(try screen.buttons() == ["Close", "Try again"], sourceLocation: location)
            #expect(
                try FileSystem.entries(of: image.mount).isEmpty, "nothing is written into the empty folder where the card was",
                sourceLocation: location)
            try await wait("the window knows that the card is gone") { store.card == nil }
        }

        @Test func theCardIsPulledOutWhileItCopies() async throws {
            fillMusic()
            let image = try makeCard()
            let card = image.mount
            let screen = try await open(image)
            let store = screen.store

            try await screen.press("Update card")
            #expect(try await changes(screen).count == 40)
            try await startAndPullOut(image, screen)
            try await screen.press("Close")
            try await screen.sees("Card not connected")
            #expect(try !screen.canPress("Update card") && !store.can(.updateCard) && !store.can(.compareCard) && !store.can(.eject))

            // The card goes back in. Some songs arrived before it was pulled out, and only the others are in the plan.
            try image.attach()
            plugged()
            try await wait("the card is back") { store.card != nil }
            try await screen.sees("Card connected")
            let first = stillMissing(store, on: card)
            #expect(first.count < 40, "what was copied before is still there")
            try await screen.press("Update card")
            #expect(Set(try await changes(screen)) == first)

            // The cable is loose, and it happens again. This time Try again is pressed before the card is back.
            try await startAndPullOut(image, screen)
            try await screen.press("Try again")
            try await screen.sees(
                "I can't find the Echo's card. Connect the Echo with the cable and choose Drive on its screen, or put the card into the Mac. A new card has to be in the Echo once first."
            )
            #expect(try screen.buttons() == ["Close", "Try again"])
            try image.attach()
            plugged()
            try await wait("the card is back") { store.card != nil }
            let second = stillMissing(store, on: card)
            #expect(second.count < first.count, "\(second.count) of \(first.count)")
            try await screen.press("Try again")
            #expect(Set(try await changes(screen)) == second)
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: 40 songs. Everything that changed was read back from the card and compared.")
            try await screen.press("Done")
            expectSameSongs(card)
            try await screen.sees("Card is up to date")
        }

        /// How many megabytes are missing, as the panel says it.
        private func missingRoom(_ screen: TestWindow, _ location: SourceLocation = #_sourceLocation) async throws -> Int {
            let start = "The card is too full. "
            try await screen.sees(start, location)
            let sentence = try #require(try screen.texts().first { $0.hasPrefix(start) }, sourceLocation: location)
            let number = try #require(Int(sentence.dropFirst(start.count).prefix { $0.isNumber }), sourceLocation: location)
            #expect(sentence == "The card is too full. \(number) MB more space is needed.", sourceLocation: location)
            return number
        }

        @Test func aCardThatIsTooSmall() async throws {
            // Six concerts of ten megabytes each, and a card of a hundred. The Echo needs 64 MB of it for itself.
            for number in 1...6 {
                makeSong(music / "Live/Concert \(number).wav", from: "sound.wav")
                truncate(music / "Live/Concert \(number).wav", 10_000_000)
            }
            let image = try makeCard(megabytes: 100)
            let card = image.mount
            let screen = try await open(image)
            let store = screen.store
            let free = try #require(store.card?.free)

            try await screen.press("Update card")
            try await screen.sees("\(fileSize(60_000_000)) to copy")
            try await screen.press("Update card")
            let first = try await missingRoom(screen)
            #expect(abs(first - ((60_000_000 + 64 << 20 - free) / 1_000_000 + 1)) <= 1, "\(first) MB with \(free) bytes free")
            #expect(try screen.buttons() == ["Close", "Try again"])
            #expect(names(card) == [] && leftovers(card) == [], "it says so before the first song is copied")

            // One concert less is not enough, and the panel says how much is still missing.
            try await screen.press("Close")
            try await screen.click("Songs", in: "Library")
            try await screen.select(["Concert 6"], in: "Songs")
            try await screen.press("Delete")
            try await screen.press("Update card")
            try await screen.sees("\(fileSize(50_000_000)) to copy")
            try await screen.press("Update card")
            let second = try await missingRoom(screen)
            #expect((10...11).contains(first - second), "ten megabytes less than \(first): \(second)")
            #expect(names(card) == [])

            // The person throws away as much as it asks for, in the Finder this time, and tries again.
            let unwanted = (second + 9) / 10
            for number in 1...unwanted { try FileManager.default.removeItem(atPath: music / "Live/Concert \(number).wav") }
            try await screen.press("Try again")
            #expect(try await changes(screen).count == 5 - unwanted)
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: \(5 - unwanted) songs.")
            try await screen.press("Done")
            expectSameSongs(card)
            #expect(store.songs.count == 5 - unwanted)
        }

        @Test func theSwitchIsOnLock() async throws {
            fillMusic()
            let image = try makeCard()
            let card = image.mount
            image.detach()
            try image.attach(readOnly: true)
            let before = everything(on: card)
            let screen = try await open(image)
            let store = screen.store
            try await screen.sees("Card connected")

            // Looking is possible, writing is not.
            try await screen.press("Update card")
            #expect(try await changes(screen).count == 40)
            try await screen.press("Update card")
            try await screen.sees("The card is write-protected. Move the small switch on its side, or on the side of the adapter.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            #expect(everything(on: card) == before, "nothing is written")

            // The card comes out for the switch, and Try again is pressed before it is back in.
            image.detach()
            unplugged()
            try await screen.press("Try again")
            try await screen.sees(
                "I can't find the Echo's card. Connect the Echo with the cable and choose Drive on its screen, or put the card into the Mac. A new card has to be in the Echo once first."
            )
            #expect(try screen.buttons() == ["Close", "Try again"])
            #expect(try FileSystem.entries(of: card).isEmpty)

            try image.attach()
            plugged()
            try await wait("the card is back") { store.card?.isWritable == true }
            try await screen.press("Try again")
            #expect(try await changes(screen).count == 40)
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: 40 songs.")
            try await screen.press("Done")
            expectSameSongs(card)
        }

        // MARK: what a card can't take

        /// A few songs for the evenings on which their number doesn't matter.
        private func fillSmall() {
            makeSong(music / "Rock/Alpha - One.mp3", "One", "Alpha", album: "First")
            makeSong(music / "Rock/Alpha - Two.mp3", "Two", "Alpha", album: "First")
            makeSong(music / "Rock/Live/Beta - Three.flac", "Three", "Beta", album: "Second", from: "untagged.flac")
            makeSong(music / "Pop/Çelik - Dört.m4a", "Dört", "Çelik", album: "Third", from: "untagged.m4a")
            makeSong(music / "Jazz/Gamma - Six.mp3", "Six", "Gamma", album: "Fourth")
        }

        /// Reads the plan, starts the update and waits for its end.
        private func update(_ screen: TestWindow, with button: String = "Update card", _ location: SourceLocation = #_sourceLocation)
            async throws
        {
            try await screen.press(button, location)
            try await screen.press("Update card", location)
            try await wait("the card is updated") { isDone(screen.store) }
        }

        @Test func aSongOfMoreThanFourGigabytes() async throws {
            fillSmall()
            let image = try makeCard(.fat32)
            let card = image.mount
            let screen = try await open(image)
            let store = screen.store
            try await update(screen)
            try await screen.press("Done")
            expectSameSongs(card)
            let before = everything(on: card)

            // A whole concert in one file of a little more than 4 GB. Only its beginning is written, the rest is a hole that takes no room.
            let concert = music / "Live/Whole Concert.wav"
            makeSong(concert, from: "sound.wav")
            truncate(concert, off_t(1 << 32) + 4096)
            comeBack()
            try await wait("the concert is in the library") { store.songs.contains { $0.title == "Whole Concert" } }
            // And one of the songs gets a new title the same evening.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Uno", into: "Title")
            try await screen.press("Save")
            try await screen.sees("Card has the older version")

            try await screen.press("Update card: 2")
            let plan = try await changes(screen)
            #expect(Set(plan) == ["Unknown artist - Whole Concert: new", "Alpha - Uno: renamed"])
            try await screen.sees("\(fileSize(Int(1 << 32) + 4096)) to copy")
            try await screen.press("Update card")
            try await screen.sees("Whole Concert is larger than 4 GB, which this kind of card can't hold.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            #expect(everything(on: card) == before, "the other songs on the card are untouched")
            try await screen.press("Try again")
            try await screen.press("Update card")
            try await screen.sees("Whole Concert is larger than 4 GB, which this kind of card can't hold.")
            #expect(everything(on: card) == before)

            // As long as the concert is in the library, nothing else gets to this card. Without it the new title arrives.
            try await screen.press("Close")
            try await screen.select(["Whole Concert"], in: "Songs")
            try await screen.press("Delete")
            try await update(screen, with: "Update card: 1")
            try await screen.sees("The card is ready: 5 songs.")
            try await screen.press("Done")
            #expect(try Tags.details(of: card / "Rock/Alpha - Uno.mp3").title == "Uno" && !FileSystem.exists(card / "Rock/Alpha - One.mp3"))
            #expect(names(card).count == 5)
            try await screen.sees("Card is up to date")
        }

        @Test func aFileWhereAFolderBelongs() async throws {
            fillMusic()
            let image = try makeCard()
            let card = image.mount
            // Somebody keeps notes about jazz on the card, in a file without an ending.
            let notes = Array("Kind of Green, 1959".utf8)
            write(notes, to: card / "Jazz")
            let screen = try await open(image)
            let store = screen.store

            try await screen.press("Update card")
            try await screen.sees(
                "There is a file called “Jazz” on the card, but your library has a folder with this name. Rename the file on the card.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            #expect(names(card) == ["Jazz"] && read(card / "Jazz") == notes, "the file is not replaced, and nothing is copied around it")

            // In the Finder the file gets another name.
            try FileManager.default.moveItem(atPath: card / "Jazz", toPath: card / "Jazz notes.txt")
            try await screen.press("Try again")
            #expect(try await changes(screen).count == 40)
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: 40 songs.")
            try await screen.press("Done")
            expectSameSongs(card)
            #expect(read(card / "Jazz notes.txt") == notes)
        }

        @Test(arguments: CardImage.Format.allCases) func namesThatACardCantHave(_ format: CardImage.Format) async throws {
            fillSmall()
            let image = try makeCard(format)
            let card = image.mount
            let screen = try await open(image)
            let store = screen.store
            try await update(screen)
            try await screen.press("Done")

            // New songs arrive in the music folder with names that a Mac allows and a card doesn't.
            makeSong(music / "Rock/What?*.mp3", "What?*", "Alpha", album: "First")
            makeSong(music / "Rock/AC:DC.mp3", "Thunder", "AC/DC", album: "Loud")
            makeSong(music / "Live./Beta - Encore.flac", "Encore", "Beta", album: "Second", from: "untagged.flac")
            comeBack()
            try await wait("the new songs are in the library") { store.songs.count == 8 }
            #expect(try await screen.rows(of: "Library").contains("Live."))
            try await screen.press("Update card: 3")
            #expect(Set(try await changes(screen)) == ["Alpha - What?*: new", "AC/DC - Thunder: new", "Beta - Encore: new"])
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(store) }
            try await screen.sees("The card is ready: 8 songs.")
            try await screen.press("Done")
            let onCard = [
                "Jazz/Gamma - Six.mp3": "Jazz/Gamma - Six.mp3", "Live/Beta - Encore.flac": "Live./Beta - Encore.flac",
                "Pop/Çelik - Dört.m4a": "Pop/Çelik - Dört.m4a", "Rock/AC_DC.mp3": "Rock/AC:DC.mp3",
                "Rock/Alpha - One.mp3": "Rock/Alpha - One.mp3",
                "Rock/Alpha - Two.mp3": "Rock/Alpha - Two.mp3", "Rock/Live/Beta - Three.flac": "Rock/Live/Beta - Three.flac",
                "Rock/What__.mp3": "Rock/What?*.mp3",
            ]
            #expect(names(card) == onCard.keys.sorted(), "the signs that a card can't have are “_”, and the dot at the end is gone")
            for (there, mine) in onCard { #expect(read(card / there) == read(music / mine), "\(there)") }
            #expect(try Tags.details(of: card / "Rock/What__.mp3").title == "What?*", "inside the file nothing changes")
            try await screen.sees("Card is up to date")

            // In the Finder the folder Rock becomes ROCK. For a card that is the same name.
            try FileSystem.move(music / "Rock", to: music / "ROCK")
            comeBack()
            try await wait("the folder has its new name") { store.sidebar.contains { $0.cells.first == "ROCK" } }
            try await screen.press("Update card: 5")
            let moved = try await changes(screen)
            #expect(
                Set(moved) == [
                    "Alpha - One: moved", "Alpha - Two: moved", "Beta - Three: moved", "Alpha - What?*: moved", "AC/DC - Thunder: moved",
                ])
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(store) }
            try await screen.sees("The card is ready: 8 songs.")
            try await screen.press("Done")
            #expect(
                names(card) == [
                    "Jazz/Gamma - Six.mp3", "Live/Beta - Encore.flac", "Pop/Çelik - Dört.m4a", "ROCK/AC_DC.mp3", "ROCK/Alpha - One.mp3",
                    "ROCK/Alpha - Two.mp3", "ROCK/Live/Beta - Three.flac", "ROCK/What__.mp3",
                ])
            #expect(try FileSystem.entries(of: card).map(\.name).filter { $0.folded == "rock" } == ["ROCK"])
            try await screen.sees("Card is up to date")

            // The second update has nothing left to do.
            try await screen.press("Update card")
            try await screen.sees("Nothing to do. All 8 songs are on the card.")
            try await screen.press("Done")
            #expect(leftovers(card) == [])
        }

        // MARK: damage

        @Test func damageOnTheCardIsFoundAndRepaired() async throws {
            fillMusic()
            let image = try makeCard()
            let card = image.mount
            let screen = try await open(image)
            let store = screen.store
            try await update(screen)
            try await screen.press("Done")
            expectSameSongs(card)

            // Away from the app one byte in the middle of a song changes, and the file keeps its size and its time. Another song is lost.
            let (damaged, lost) = ("Jazz/Gamma - Jazz 4.flac", "Rock/Alpha - Rock 7.mp3")
            let bytes = damage(card / damaged)
            #expect(bytes != read(music / damaged))
            try FileManager.default.removeItem(atPath: card / lost)

            // An update looks at names, sizes and times. It finds the lost song and trusts the damaged one.
            try await screen.sees("Card is up to date")
            try await screen.press("Update card")
            #expect(try await changes(screen) == ["Alpha - Rock 7: new"])
            try await screen.press("Cancel")

            // Reading every byte finds both.
            try await screen.click("Echo", in: "Library")
            try await screen.press("Compare every byte")
            try await wait("everything is compared") { !store.isBusy }
            try await screen.sees(
                "2 songs on the card are different or missing. The next update puts them right.\n\n\(damaged)\n\(lost)")
            #expect(try screen.buttons() == ["Close", "Repair the card"])
            #expect(store.waiting == 2, "the card is no longer called up to date")
            #expect(read(card / damaged) == bytes && !FileSystem.exists(card / lost), "comparing changes nothing on the card")

            try await screen.press("Repair the card")
            #expect(Set(try await changes(screen)) == ["Gamma - Jazz 4: changed", "Alpha - Rock 7: new"])
            try await screen.press("Update card")
            try await wait("the card is repaired") { isDone(store) }
            try await screen.sees("The card is ready: 40 songs. Everything that changed was read back from the card and compared.")
            try await screen.press("Done")
            expectSameSongs(card)

            // The second comparison is stopped half way, and Try again starts it once more.
            pace.seconds = 0.05
            try await screen.press("Compare every byte", waits: false)
            try await wait("songs are compared") { store.progress?.text.hasPrefix("Comparing ") == true }
            #expect(try screen.buttons() == ["Stop"])
            try await screen.press("Stop")
            pace.seconds = 0
            try await screen.sees("Stopped. Not all songs were compared.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            try await screen.press("Try again")
            try await wait("everything is compared") { !store.isBusy }
            try await screen.sees("Every byte of 40 songs on the card matches your library.")
            #expect(try screen.buttons() == ["Done"])
            try await screen.press("Done")
            try await screen.click("Songs", in: "Library")
            try await screen.sees("Card is up to date")
        }

        @Test func aDamagedSongAndAnEmptyMusicFolder() async throws {
            fillSmall()
            let image = try makeCard()
            let card = image.mount
            let screen = try await open(image)
            let store = screen.store
            try await update(screen)
            try await screen.press("Done")

            // The disk loses a song: the file is still there, but it is no music any more. Its good copy is on the card.
            let good = read(music / "Rock/Alpha - Two.mp3")
            write(Array(repeating: 60, count: 900), to: music / "Rock/Alpha - Two.mp3")
            comeBack()
            try await wait("the app has seen it") { store.songs.count == 4 }
            try await screen.click("Can't be read", in: "Library")
            #expect(try await screen.rows(of: "Can't be read") == ["Rock/Alpha - Two.mp3"])
            try await screen.sees("1 file. Echo Library leaves them where they are and doesn't copy them to the card.")
            try await screen.sees("Card is up to date")
            try await screen.press("Update card")
            try await screen.press("Done")

            // With another change there is a plan to read. It says nothing about the song that can't be read.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Uno", into: "Title")
            try await screen.press("Save")
            try await screen.press("Update card: 1")
            #expect(try await changes(screen) == ["Alpha - Uno: renamed"])
            #expect(try screen.elements(.checkBox).isEmpty, "nothing is offered for removal")
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(store) }
            try await screen.sees("The card is ready: 4 songs.")
            try await screen.press("Done")
            #expect(read(card / "Rock/Alpha - Two.mp3") == good, "the good copy stays on the card")
            #expect(names(card).count == 5)

            // Every song is deleted. The card is not emptied for that.
            let before = everything(on: card)
            try await screen.select(store.songs.map(\.title), in: "Songs")
            try await screen.press("Delete")
            #expect(store.songs.isEmpty && store.removed.count == 4)
            try await screen.sees("No songs here")
            try await screen.sees("Card has the older version")
            try await screen.press("Update card: 4")
            try await screen.sees("Your music folder has no songs, so there is nothing to put on the card.")
            #expect(try screen.buttons() == ["Close", "Try again"])
            try await screen.press("Close")
            try await screen.menu(.compareCard)
            try await screen.sees("Your music folder has no songs, so there is nothing to compare the card with.")
            try await screen.press("Close")
            #expect(everything(on: card) == before, "the card keeps everything")

            // Put back, the songs are what the card has.
            try await screen.click("Removed", in: "Library")
            try await screen.select(store.removed.map(\.title), in: "Removed")
            try await screen.press("Put back")
            #expect(store.songs.count == 4 && store.removed.isEmpty)
            try await screen.sees("Card is up to date")
            try await screen.press("Update card")
            try await screen.sees("Nothing to do. All 4 songs are on the card.")
            try await screen.press("Done")
            #expect(everything(on: card) == before)
        }

        // MARK: the rest of the app during an update

        /// A menu bar item while the app is busy. `TestWindow.menu` would wait for the end of the work.
        private func choose(_ command: MenuCommand, on screen: TestWindow, _ location: SourceLocation = #_sourceLocation) {
            #expect(screen.store.can(command), "“\(screen.store.title(of: command))” is greyed out", sourceLocation: location)
            screen.store.perform(command)
        }

        /// What the editor's Title field says.
        private func typedTitle(_ screen: TestWindow) throws -> String? {
            _ = try screen.elements(.textField)
            return screen.find(NSTextField.self) { $0.isEditable && $0.accessibilityLabel() == "Title" }?.stringValue
        }

        @Test func theWindowDuringALongUpdate() async throws {
            fillMusic()
            // One song is of a kind that the Echo plays and the Mac doesn't.
            write(Fixture.bytes("tagged.wma"), to: music / "Folk/Şahin - Gözlərin.wma")
            let image = try makeCard()
            let card = image.mount
            let screen = try await open(image)
            let (store, player) = (screen.store, screen.store.player)

            // Earlier this evening a song was deleted, and a new title is typed but not saved yet.
            try await screen.click("Songs", in: "Library")
            try await screen.sort("Songs", by: "Title")
            try await screen.select(["Rock 1"], in: "Songs")
            try await screen.press("Delete")
            try await screen.select(["Folk 10"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Folk Ten", into: "Title")

            try await screen.press("Update card")
            #expect(try await changes(screen).count == 40)
            pace.seconds = 0.15
            try await screen.press("Update card", waits: false)
            try await wait("the first songs are copied") { copying(store) >= 2 }
            let early = copying(store)

            // The panel is in front of everything. Only Stop can be pressed, and the menu bar only offers to play the chosen song.
            try await screen.sees("Leave the card connected.")
            #expect(try screen.buttons() == ["Stop"])
            #expect(MenuCommand.allCases.filter(store.can) == [.playPause])
            // The keys of the greyed-out items do nothing: ⌘Z, ⌘E, ⌘⌫, ⌘F, ⌘O, ⌘U and the others.
            for command in MenuCommand.allCases where command != .playPause { store.perform(command) }
            let list = try await screen.list("Songs").table
            list.keyDown(with: screen.keyEvent(TestWindow.Key.delete.rawValue, " ", []))
            NSApp.sendEvent(screen.keyEvent(53, "\u{1B}", []))
            #expect(store.panel == .card && store.cardStep == .working && store.songs.count == 40 && store.removed.count == 1)
            #expect(store.isEditing && !store.isChoosingFolder && store.place == .songs && store.picked.count == 1)

            // Music can be started. The song after it is the one that the Mac can't play: that is said below, and the panel stays.
            choose(.playPause, on: screen)
            #expect(player.song?.title == "Folk 10" && player.isPlaying)
            #expect(MenuCommand.allCases.filter(store.can) == [.playPause, .nextSong, .previousSong])
            choose(.nextSong, on: screen)
            #expect(store.notice?.text == "The Mac can't play Şahin - Gözlərin.wma. The Echo can play WMA files.")
            #expect(player.song?.title == "Jazz 1" && player.isPlaying, "the music goes on behind it")
            choose(.playPause, on: screen)
            #expect(!player.isPlaying)
            // So does a file from the Finder that is no theme.
            store.open(themeFile: URL(fileURLWithPath: Fixture.path("cover.jpg")))
            #expect(store.notice?.text == "This is not a Podium theme, or it is damaged.")
            #expect(store.panel == .card && store.cardStep == .working)
            #expect(try screen.buttons() == ["Stop"])
            try await wait("the update goes on") { copying(store) > early }

            pace.seconds = 0
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: 40 songs.")
            try await screen.press("Done")
            expectSameSongs(card)

            // Nothing was lost: the typed title is still there, the deleted song can come back, and the paused song is the same.
            #expect(try typedTitle(screen) == "Folk Ten" && player.song?.title == "Jazz 1")
            try await screen.menu(.undo)
            #expect(store.songs.count == 41 && store.removed.isEmpty)
            #expect(try typedTitle(screen) == "Folk Ten")
            try await screen.press("Save")
            #expect(try Tags.details(of: music / "Folk/Delta - Folk Ten.mp3").title == "Folk Ten")
            NSApp.sendEvent(screen.keyEvent(53, "\u{1B}", []))
            try await update(screen, with: "Update card: 2")
            try await screen.sees("The card is ready: 41 songs.")
            try await screen.press("Done")
            expectSameSongs(card)
        }

        @Test func theDriveWithTheMusicIsPulledOutWhileTheCardIsUpdated() async throws {
            fillMusic()
            let image = try makeCard()
            let card = image.mount
            let screen = try await open(image)
            let store = screen.store

            try await screen.press("Update card")
            pace.seconds = 0.1
            try await screen.press("Update card", waits: false)
            try await wait("a few songs are copied") { copying(store) >= 3 }
            // The music is on a drive of its own, and this time that is the cable somebody pulls.
            try FileManager.default.moveItem(atPath: music, toPath: home.path / "away")
            unplugged()
            pace.seconds = 0
            try await wait("the library closes") { if case .closed = store.phase { !store.isBusy } else { false } }
            try await screen.sees("Your music folder “Music” is not there. If it is on another drive, connect that drive")
            #expect(try screen.buttons() == ["Choose another folder…", "Try again", "Listen from the card"])
            #expect(store.panel == nil && !store.isCardBusy)
            #expect(!FileSystem.exists(music), "nothing is written where the folder was")
            let half = content(of: card)
            #expect((2..<40).contains(half.count), "\(half.count) songs")
            #expect(half.allSatisfy { read(home.path / "away" / $0.key) == $0.value }, "every song that is on the card is complete")
            #expect(leftovers(card) == [])

            // The drive comes back, and so does the library. The update goes on where it was.
            try FileManager.default.moveItem(atPath: home.path / "away", toPath: music)
            plugged()
            try await wait("the library is back") { store.phase == .ready && store.card != nil }
            try await screen.press("Update card")
            let rest = try await changes(screen)
            #expect(rest.count == 40 - half.count && rest.allSatisfy { $0.hasSuffix(": new") }, "\(rest)")
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: 40 songs.")
            try await screen.press("Done")
            expectSameSongs(card)
        }
    }
}
