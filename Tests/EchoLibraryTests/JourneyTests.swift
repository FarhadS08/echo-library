import AppKit
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

extension WindowTests {
    /// Whole visits to the app from beginning to end, with nothing but what a person has: buttons, text fields, lists, keys, the menus
    /// that a right click opens, dragging, and the menu bar. Each visit also looks at what happened to the files.
    @MainActor @Suite struct Journeys {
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
            write(Array(repeating: 60, count: 900), to: music / "Jazz/broken.mp3")
        }

        /// The Echo is connected with its cable: its card and its own drive are there.
        private func plugIn() {
            for place in [card / ".echo", echo / "Themes", echo / "Startup"] { try! FileSystem.makeFolder(place) }
        }

        /// Starts the app. Its settings are those of the last start.
        private func start(folder: String? = nil, drives: Volumes? = nil) -> TestWindow {
            let settings = home.makeSettings()
            if let folder { settings.set(folder, forKey: Store.Setting.library) }
            let trash = home.path / "Trash"
            let store = Store(
                settings: settings, volumes: drives ?? .only([card, echo]), themes: themes(), memory: home.path / "memory",
                trash: {
                    try FileSystem.makeFolder(trash)
                    try FileManager.default.moveItem(atPath: $0, toPath: trash / $0.fileName)
                })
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

        // MARK: the first minutes

        @Test func firstStart() async throws {
            fillMusic()
            plugIn()
            try FileManager.default.moveItem(atPath: card, toPath: home.path / "away")  // the Echo is not connected yet
            let screen = start()
            let store = screen.store
            try await screen.sees("Choose your music folder")
            try await screen.sees("Only want to listen? Connect the Echo")
            #expect(try screen.buttons() == ["Choose folder…"])
            #expect(MenuCommand.allCases.filter(store.can) == [.openFolder, .theme], "nothing else makes sense without music")

            try await screen.press("Choose folder…")
            let dialog = try await screen.fileDialog()
            #expect(dialog.message == "Choose the folder that holds your music." && dialog.prompt == "Use This Folder")
            #expect(dialog.canChooseDirectories && !dialog.canChooseFiles, "the Mac's own window, for folders only")
            store.isChoosingFolder = false  // Cancel
            try await wait("the window for choosing closes") { screen.window.attachedSheet == nil }
            #expect(store.phase == .welcome && store.settings.string(forKey: Store.Setting.library) == nil)

            // The wrong ones first: the whole Mac, and a file. Return answers the message.
            store.choose(URL(fileURLWithPath: "/"))
            try await screen.sees("This folder holds more than music")
            try await screen.hitReturn()
            #expect(store.panel == nil && !store.isChoosingFolder)
            store.choose(URL(fileURLWithPath: music / "Jazz/noise.wav"))
            try await screen.sees("This is not a folder.")
            try await screen.press("OK")
            #expect(store.phase == .welcome && store.settings.string(forKey: Store.Setting.library) == nil)

            store.choose(URL(fileURLWithPath: music))
            try await wait("the library opens") { store.phase == .ready }
            #expect(
                try await screen.rows(of: "Library") == [
                    "Cover Flow", "Favorites", "Artists", "Albums", "Songs", "Removed", "Can't be read", "Echo", "Jazz", "Pop", "Rock",
                ])
            #expect(store.songs.count == 7 && store.title == "Cover Flow")
            #expect(isOnDisk("Music/.echo-library"), "the app's notes are in one hidden folder")
            #expect(Set(names(music)) == Set(content(of: music).keys), "and nothing else was added, moved or renamed")
            #expect(names(music).count == 8)

            // The next day.
            await quit(screen)
            let again = start()
            try await wait("the library opens by itself") { again.store.phase == .ready }
            #expect(again.store.songs.count == 7)
        }

        // MARK: looking around

        @Test func lookingAround() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store

            try await screen.click("Artists", in: "Library")
            #expect(try await screen.rows(of: "Artists") == ["Alpha", "Beta", "Çelik", "Gamma", "Unknown artist"])
            try await screen.sees("5 artists")
            try await screen.open("Çelik", in: "Artists")
            #expect(store.title == "Çelik")
            #expect(Set(try await screen.rows(of: "Çelik")) == ["Beş", "Dört"])
            try await screen.press("Back")
            #expect(store.title == "Artists" && store.picked == ["Çelik"], "back where the person came from")
            try await screen.hit(.right, in: "Artists")
            #expect(store.title == "Çelik")
            try await screen.hit(.left, in: "Çelik")
            #expect(store.title == "Artists")
            try await screen.hit(.enter, in: "Artists")
            #expect(store.title == "Çelik")
            try await screen.menu(.back)
            #expect(store.title == "Artists")

            try await screen.click("Albums", in: "Library")
            #expect(try await screen.rows(of: "Albums") == ["First", "Fourth", "Second", "Third", "Unknown album"])
            #expect(try await screen.contextMenu(of: "First", in: "Albums").items.map(\.title) == ["Open"])
            try await screen.choose("Open", onRow: "First", in: "Albums")
            #expect(Set(try await screen.rows(of: "First")) == ["One", "Two"])

            try await screen.click("Songs", in: "Library")
            let unsorted = try await screen.rows(of: "Songs")
            #expect(Set(unsorted) == ["One", "Two", "Three", "Dört", "Beş", "Six", "noise"])
            try await screen.sort("Songs", by: "Title")
            #expect(try await screen.rows(of: "Songs") == ["Beş", "Dört", "noise", "One", "Six", "Three", "Two"])
            try await screen.sort("Songs", by: "Title")
            #expect(try await screen.rows(of: "Songs") == ["Two", "Three", "Six", "One", "noise", "Dört", "Beş"])
            try await screen.sort("Songs", by: "Title")
            #expect(try await screen.rows(of: "Songs") == unsorted, "the third click puts the list back")

            // Searching finds titles, artists and albums, and accents don't matter.
            try await screen.menu(.find)
            try await screen.type("celik", into: "Search")
            try await wait("the songs are found") { store.title == "Search" }
            #expect(Set(try await screen.rows(of: "Search")) == ["Beş", "Dört"])
            try await screen.press("Clear search")
            #expect(store.title == "Songs")
            try await screen.type("zzz", into: "Search")
            try await screen.sees("Nothing found for “zzz”")
            try await screen.menu(.back)
            #expect(store.search.isEmpty && store.title == "Songs")

            try await screen.click("Rock", in: "Library")
            #expect(Set(try await screen.rows(of: "Rock")) == ["One", "Two", "Three"], "with the songs of the folders inside")
            try await screen.click("Can't be read", in: "Library")
            #expect(try await screen.rows(of: "Can't be read") == ["Jazz/broken.mp3"])
            try await screen.sees("1 file. Echo Library leaves them where they are and doesn't copy them to the card.")
            #expect(try await screen.contextMenu(of: "Jazz/broken.mp3", in: "Can't be read").items.map(\.title) == ["Show in Finder"])

            // From a song to its artist, its album and its folder.
            for (entry, title) in [("Go to artist", "Gamma"), ("Go to album", "Fourth"), ("Go to folder", "Jazz")] {
                try await screen.click("Songs", in: "Library")
                try await screen.choose(entry, onRow: "Six", in: "Songs")
                #expect(store.title == title)
                try await screen.menu(.back)
                #expect(store.title == "Songs")
            }

            // Covers above any list of songs.
            #expect(!store.showsFlow)
            try await screen.press("Cover Flow for this list")
            #expect(store.showsFlow && store.albums.count == 5)
            try await screen.hit(.right, in: "Songs")
            #expect(store.flowPosition == 1)
            try await screen.menu(.coverFlow)
            #expect(!store.showsFlow)
            try await screen.click("Cover Flow", in: "Library")
            #expect(store.showsFlow)
            #expect(try await !screen.isEmpty(screen.draw("journey covers")))
        }

        /// Changing the look while a song plays: every list is drawn again in the new colors, and the song goes on.
        @Test func aNewThemeWhileASongPlays() async throws {
            fillMusic()
            let screen = try await open()
            let (store, player) = (screen.store, screen.store.player)
            try await screen.click("Songs", in: "Library")
            try await screen.open("One", in: "Songs")
            #expect(player.isPlaying)
            for name in ["Paper", "Dusk", "Neon", "Olive"] {
                try await screen.menu(.theme)
                try await screen.sees("Built into Podium")
                try await screen.press(name)
                try await screen.draw("theme \(name)")
                try await screen.press("Done")
                try await screen.draw("after \(name)")
                #expect(store.theme.name == name && store.panel == nil)
            }
        }

        @Test func playing() async throws {
            fillMusic()
            let screen = try await open()
            let (store, player) = (screen.store, screen.store.player)
            try await screen.click("Songs", in: "Library")
            try await screen.sort("Songs", by: "Title")
            #expect(!store.can(.nextSong) && !store.can(.playPause), "nothing is chosen and nothing plays")

            try await screen.open("One", in: "Songs")
            #expect(player.song?.title == "One" && player.isPlaying)
            try await screen.sees("Alpha")
            #expect(try screen.buttons().contains("Pause"))
            try await screen.press("Pause")
            #expect(!player.isPlaying && store.title(of: .playPause) == "Play")
            try await screen.press("Play")
            #expect(player.isPlaying && store.title(of: .playPause) == "Pause")
            try await screen.hit(.space, in: "Songs")
            #expect(!player.isPlaying)
            try await screen.menu(.playPause)
            #expect(player.isPlaying)

            // The songs follow each other in the order of the list.
            try await screen.press("Next song")
            #expect(player.song?.title == "Six")
            try await screen.menu(.nextSong)
            #expect(player.song?.title == "Three")
            try await screen.press("Previous song")
            try await screen.menu(.previousSong)
            #expect(player.song?.title == "One")
            try await screen.menu(.previousSong)
            #expect(player.song?.title == "noise", "a file that can't be edited plays like the others")
            #expect(player.song?.isEditable == false)

            // Other lists don't disturb the one that plays.
            try await screen.click("Artists", in: "Library")
            #expect(player.song?.title == "noise" && player.isPlaying)
            try await screen.press("Next song")
            #expect(player.song?.title == "One")

            // A song that is no longer there says so and doesn't stop the app.
            try FileManager.default.removeItem(atPath: music / "Rock/Alpha - Two.mp3")
            try await screen.click("Songs", in: "Library")
            try await screen.open("Two", in: "Songs")
            try await screen.sees("is no longer where it was")
            try await screen.press("OK")
        }

        // MARK: changing the music

        @Test func fixingDetails() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            try await screen.click("Songs", in: "Library")

            // One song: its title and its year.
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.sees("Edit song")
            try await screen.type("Uno", into: "Title")
            try await screen.type("1999", into: "Year")
            try await screen.press("Save")
            try await screen.sees("Saved: 1 song")
            #expect(isOnDisk("Music/Rock/Alpha - Uno.mp3") && !isOnDisk("Music/Rock/Alpha - One.mp3"), "the file name follows the title")
            let uno = try Tags.details(of: music / "Rock/Alpha - Uno.mp3")
            #expect(uno.title == "Uno" && uno.year == "1999" && uno.artist == "Alpha" && uno.album == "First")
            #expect(try await MacReader(music / "Rock/Alpha - Uno.mp3").title == "Uno", "other programs read the same")

            // The message offers to take it back.
            try await screen.press("Undo")
            try await screen.sees("Undone")
            #expect(isOnDisk("Music/Rock/Alpha - One.mp3") && !isOnDisk("Music/Rock/Alpha - Uno.mp3"))
            #expect(try Tags.details(of: music / "Rock/Alpha - One.mp3").year.isEmpty)

            // Many songs at once: an artist that is spelled wrongly.
            try await screen.select(["Beş", "Dört"], in: "Songs")
            try await screen.sees("Edit 2 songs")
            #expect(screen.find(NSTextField.self) { $0.accessibilityLabel() == "Title" } == nil, "a title belongs to one song")
            try await screen.type("Celik", into: "Artist")
            try await screen.type("Best of", into: "Album")
            try await screen.press("Save")
            try await screen.sees("Saved: 2 songs")
            for title in ["Beş", "Dört"] {
                let details = try Tags.details(of: music / "Pop/Celik - \(title).m4a")
                #expect(details.title == title && details.artist == "Celik" && details.album == "Best of")
            }
            try await screen.menu(.undo)
            #expect(isOnDisk("Music/Pop/Çelik - Beş.m4a") && isOnDisk("Music/Pop/Çelik - Dört.m4a"))

            // What was typed can be thrown away before it is saved, and nothing can be saved when nothing was typed.
            try await screen.type("Wrong", into: "Artist")
            #expect(try screen.canPress("Save"))
            try await screen.press("Reset")
            #expect(try !screen.canPress("Save") && !screen.canPress("Reset"))
            try await screen.press("Close")
            #expect(!store.isEditing)

            // A cover. The picture comes from the Mac's own window for choosing a file.
            let fifth = try #require(store.songs.first { $0.title == "Beş" })
            #expect(try await MacReader(fifth.file).cover == nil)
            store.edit([fifth.id], Edit(cover: Fixture.cover))
            try await screen.rest()
            try await screen.sees("Saved: 1 song")
            #expect(try await MacReader(fifth.file).cover != nil)

            // A file that plays but can't be edited says so, and nothing offers to edit it.
            try await screen.select(["noise"], in: "Songs")
            try await screen.sees("can't be edited")
            #expect(try !screen.canPress("Edit") && !store.can(.edit))
            #expect(try await screen.contextMenu(of: "noise", in: "Songs").items.first { $0.title == "Edit" }?.isEnabled == false)
            try await screen.select(["Six"], in: "Songs")
            try await screen.menu(.edit)
            #expect(store.isEditing)
            try await screen.menu(.edit)
            #expect(!store.isEditing, "⌘E opens and closes the editor")
        }

        @Test func tidyingUp() async throws {
            fillMusic()
            for i in 1...30 { makeSong(music / "Many/Delta - Song \(i).mp3", "Song \(i)", "Delta", album: "Many") }
            let screen = try await open()
            let store = screen.store
            try await screen.click("Songs", in: "Library")

            // Dragging a song onto a folder moves it there.
            try await screen.select(["Six"], in: "Songs")
            #expect(try await screen.drag(from: "Songs", onto: "Rock", in: "Library"))
            try await screen.sees("Moved 1 song to Rock")
            #expect(isOnDisk("Music/Rock/Gamma - Six.mp3") && !isOnDisk("Music/Jazz/Gamma - Six.mp3"))
            try await screen.press("Undo")
            #expect(isOnDisk("Music/Jazz/Gamma - Six.mp3") && !isOnDisk("Music/Rock/Gamma - Six.mp3"))
            try await screen.select(["Six"], in: "Songs")
            #expect(try await !screen.drag(from: "Songs", onto: "Artists", in: "Library"), "only folders and Favorites take songs")

            // Moving with the panel, into a folder that isn't there yet.
            try await screen.select(["One", "Two"], in: "Songs")
            try await screen.press("Move to…")
            try await screen.sees("Move 2 songs to")
            #expect(try await screen.rows(of: "Folders") == ["Jazz", "Many", "Pop", "Rock", "Rock › Live", "Not in a folder"])
            try await screen.type("Oldies/Best", into: "New folder")
            try await screen.press("Move")
            try await screen.sees("Moved 2 songs to Oldies › Best")
            #expect(isOnDisk("Music/Oldies/Best/Alpha - One.mp3") && isOnDisk("Music/Oldies/Best/Alpha - Two.mp3"))
            #expect(try await screen.rows(of: "Library").contains("Oldies"))

            // And into one that is there, by choosing it in the list.
            #expect(
                try await screen.contextMenu(of: "One", in: "Songs").items.map(\.title).contains("Move 2 songs to…"),
                "both are still chosen")
            try await screen.select(["One"], in: "Songs")
            try await screen.choose("Move to…", onRow: "One", in: "Songs")
            try await screen.select(["Jazz"], in: "Folders")
            try await screen.press("Move")
            #expect(isOnDisk("Music/Jazz/Alpha - One.mp3"))

            // Deleting with the key, the button, the right click and the menu bar. Nothing is gone for good.
            try await screen.select(["Three"], in: "Songs")
            try await screen.hit(.delete, in: "Songs")
            #expect(!isOnDisk("Music/Rock/Live"), "a folder that is empty now goes too")
            try await screen.select(["Six"], in: "Songs")
            try await screen.press("Delete")
            try await screen.choose("Delete", onRow: "Dört", in: "Songs")
            try await screen.select(["Beş"], in: "Songs")
            try await screen.menu(.delete)
            #expect(store.removed.count == 4 && store.songs.count == 33)

            try await screen.click("Removed", in: "Library")
            #expect(Set(try await screen.rows(of: "Removed")) == ["Three", "Six", "Dört", "Beş"])
            try await screen.sees("They stay on the drive until you move them to the Trash.")
            try await screen.select(["Three"], in: "Removed")
            try await screen.press("Put back")
            try await screen.sees("Put back 1 song")
            #expect(isOnDisk("Music/Rock/Live/Beta - Three.flac"))
            try await screen.choose("Put back into…", onRow: "Six", in: "Removed")
            try await screen.sees("Put back 1 song into")
            try await screen.select(["Many"], in: "Folders")
            try await screen.press("Put back")
            #expect(isOnDisk("Music/Many/Gamma - Six.mp3"))

            // The Trash asks first.
            try await screen.select(["Dört"], in: "Removed")
            try await screen.press("Move to the Trash…")
            try await screen.sees("Move 1 song to the Trash?")
            try await screen.press("Cancel")
            #expect(store.removed.count == 2 && !isOnDisk("Trash"))
            try await screen.choose("Move to the Trash…", onRow: "Dört", in: "Removed")
            try await screen.press("Move to the Trash")
            try await screen.sees("Moved 1 song to the Trash")
            #expect(names(home.path / "Trash") == ["Çelik - Dört.m4a"] && store.removed.map(\.title) == ["Beş"])

            // Many songs at once ask first too.
            try await screen.click("Many", in: "Library")
            let many = try await screen.rows(of: "Many")
            #expect(many.count == 31)
            try await screen.select(many, in: "Many")
            try await screen.press("Delete")
            try await screen.sees("Delete 31 songs?")
            try await screen.press("Cancel")
            #expect(names(music / "Many").count == 31)
            try await screen.press("Delete")
            try await screen.press("Delete 31 songs")
            try await screen.sees("Deleted 31 songs")
            #expect(!isOnDisk("Music/Many") && store.title == "Cover Flow", "the folder is gone, so the window goes to the start")
            #expect(try await !screen.rows(of: "Library").contains("Many"))
            try await screen.press("Undo")
            #expect(names(music / "Many").count == 31)
            #expect(try await screen.rows(of: "Library").contains("Many"))
        }

        @Test func favorites() async throws {
            fillMusic()
            plugIn()
            let screen = try await open()
            let store = screen.store
            func stars() async throws -> String { try await screen.list("Library").controller.rows[1].cells.last ?? "" }
            try await screen.click("Songs", in: "Library")

            // Four ways to give a star: the button, ⌘D, the right click, and dragging onto Favorites.
            try await screen.select(["One"], in: "Songs")
            try await screen.press("☆ Favorite")
            #expect(try screen.canPress("★ Favorite"))
            try await screen.select(["Two"], in: "Songs")
            try await screen.menu(.favorite)
            try await screen.choose("Add to Favorites", onRow: "Six", in: "Songs")
            try await screen.select(["Beş"], in: "Songs")
            #expect(try await screen.drag(from: "Songs", onto: "Favorites", in: "Library"))
            #expect(try await stars() == "4")
            try await screen.click("Favorites", in: "Library")
            #expect(Set(try await screen.rows(of: "Favorites")) == ["One", "Two", "Six", "Beş"])
            try await screen.choose("Remove from Favorites", onRow: "Six", in: "Favorites")
            #expect(Set(try await screen.rows(of: "Favorites")) == ["One", "Two", "Beş"])

            // With several songs, the stars only go away when all of them have one.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One", "Dört"], in: "Songs")
            try await screen.press("☆ Favorite")
            #expect(try await stars() == "4")
            try await screen.press("★ Favorite")
            #expect(try await stars() == "2")

            // The card gets them as the Echo's own list of favorites.
            try await screen.sees("Card connected")
            try await screen.press("Update card")
            try await screen.sees("new")
            #expect(try await screen.rows(of: "Changes").count == 7)
            try await screen.press("Update card")
            try await screen.press("Done")
            try await screen.sees("Card is up to date")
            let list = card / "Playlists/Favorite Tracks.m3u"
            let lines = String(decoding: read(list), as: UTF8.self)
            #expect(lines.contains("Alpha - Two.mp3") && lines.contains("Çelik - Beş.m4a") && !lines.contains("Alpha - One.mp3"))

            // A favorite that was added on the Echo comes over when the Echo is connected again.
            write(Array((lines + "../Jazz/Gamma - Six.mp3\n").utf8), to: list)
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
            try await wait("the star comes over") { store.starred.count == 3 }
            try await screen.click("Favorites", in: "Library")
            #expect(Set(try await screen.rows(of: "Favorites")) == ["Two", "Beş", "Six"])
        }

        // MARK: the card

        private func plugged() {
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        }

        private func isDone(_ store: Store) -> Bool { if case .done = store.cardStep { true } else { false } }

        private func freeSpace(_ place: String) -> Int {
            (try? FileManager.default.attributesOfFileSystem(forPath: place)[.systemFreeSize] as? Int) ?? 0
        }

        @Test func theCardFromTheFirstFillToEject() async throws {
            fillMusic()
            let image = try CardImage(.exFAT)
            let card = image.mount
            try FileSystem.makeFolder(card / ".echo")
            write(Array("milk".utf8), to: card / "Notes/shopping.txt")  // something else the person keeps on the card
            makeSong(card / "Old/Zeta - Old.mp3", "Old", "Zeta", album: "Old")  // and a song that came there another way
            let screen = start(folder: music, drives: image.volumes)
            let store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            try await screen.sees("Card connected")

            // Looking at what would happen, and leaving it.
            try await screen.press("Update card")
            try await screen.sees("only on the card")
            #expect(try await screen.rows(of: "Changes").count == 8)
            try await screen.press("Cancel")
            #expect(names(card) == ["Notes/shopping.txt", "Old/Zeta - Old.mp3"], "nothing happened yet")

            // The first fill.
            try await screen.menu(.updateCard)
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.sees("The card is ready: 7 songs. Everything that changed was read back from the card and compared.")
            try await screen.sees("1 file that is not in your library stayed on the card.")
            try await screen.sees("Press Eject before you unplug it.")
            try await screen.press("Done")
            for song in store.songs { #expect(read(card / song.path) == read(song.file), "\(song.path)") }
            #expect(names(card).count == 9)
            try await screen.sees("Card is up to date")

            try await screen.menu(.compareCard)
            try await wait("everything is compared") { !store.isBusy }
            try await screen.sees("Every byte of 7 songs on the card matches your library.")
            try await screen.press("Done")

            // Some days later: a new title, a song less, a song in another folder, a favorite.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Uno", into: "Title")
            try await screen.press("Save")
            try await screen.select(["Six"], in: "Songs")
            try await screen.hit(.delete, in: "Songs")
            try await screen.select(["Three"], in: "Songs")
            #expect(try await screen.drag(from: "Songs", onto: "Pop", in: "Library"))
            try await screen.select(["Two"], in: "Songs")
            try await screen.menu(.favorite)
            try await screen.sees("Card has the older version")
            #expect(store.waiting == 3, "the star is on the card already")

            try await screen.press("Update card: 3")
            let changes = try await screen.list("Changes").controller.rows.map { $0.cells.joined(separator: ": ") }
            #expect(
                Set(changes) == [
                    "Alpha - Uno: renamed", "Beta - Three: moved", "Gamma - Six: deleted", "Zeta - Old: stays",
                ], "\(changes)")
            try await screen.tick("Also remove 1 file that is on the card but not in your library")
            #expect(try await screen.list("Changes").controller.rows.contains { $0.cells == ["Zeta - Old", "will be removed"] })
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(store) }
            try await screen.sees("The card is ready: 6 songs.")
            try await screen.press("Done")
            #expect(
                names(card) == [
                    "Jazz/noise.wav", "Notes/shopping.txt", "Playlists/Favorite Tracks.m3u", "Pop/Beta - Three.flac", "Pop/Çelik - Beş.m4a",
                    "Pop/Çelik - Dört.m4a", "Rock/Alpha - Two.mp3", "Rock/Alpha - Uno.mp3",
                ])
            #expect(read(card / "Notes/shopping.txt") == Array("milk".utf8), "what isn't music is never touched")
            #expect(try Tags.details(of: card / "Rock/Alpha - Uno.mp3").title == "Uno")
            #expect(String(decoding: read(card / "Playlists/Favorite Tracks.m3u"), as: UTF8.self).contains("Alpha - Two.mp3"))

            // Nothing to do, and the safe way to unplug.
            try await screen.press("Update card")
            try await screen.sees("Nothing to do. All 6 songs are on the card.")
            try await screen.press("Eject")
            try await wait("the card is ejected") { store.card == nil && !store.isBusy }
            try await screen.sees("“mount” is ejected. You can unplug it now.")
            #expect(!FileSystem.isMountPoint(card) && store.panel == nil)
            try await screen.sees("Card not connected")
            #expect(try !screen.canPress("Update card") && !store.can(.updateCard) && !store.can(.eject))

            // What is changed without the card waits for it.
            try await screen.select(["Two"], in: "Songs")
            try await screen.type("Zwei", into: "Title")
            try await screen.press("Save")
            try await screen.sees("1 change waiting for the card")
            try image.attach()
            plugged()
            try await wait("the card is back") { store.card != nil }
            try await screen.press("Update card: 1")
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(store) }
            try await screen.press("Eject")
            try await wait("the card is ejected") { store.card == nil && !store.isBusy }
            try image.attach()
            #expect(
                try Tags.details(of: card / "Rock/Alpha - Zwei.mp3").title == "Zwei" && !FileSystem.exists(card / "Rock/Alpha - Two.mp3"))
        }

        @Test func troubleWithTheCard() async throws {
            fillMusic()
            let image = try CardImage(.exFAT)
            let card = image.mount
            try FileSystem.makeFolder(card / ".echo")
            let screen = start(folder: music, drives: image.volumes)
            let store = screen.store
            try await wait("the library opens") { store.phase == .ready }

            // The card is too full.
            write([0], to: card / "Videos/film.mov")
            truncate(card / "Videos/film.mov", off_t(freeSpace(card) - 40_000))
            try await screen.press("Update card")
            try await screen.press("Update card")
            try await screen.sees("The card is too full.")
            #expect(try screen.canPress("Close") && screen.canPress("Try again"))
            try FileManager.default.removeItem(atPath: card / "Videos")
            try await screen.press("Try again")
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.press("Done")
            #expect(names(card).count == 7)

            // The little switch on the side is on "lock".
            image.detach()
            try image.attach(readOnly: true)
            plugged()
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Uno", into: "Title")
            try await screen.press("Save")
            try await screen.press("Update card: 1")
            try await screen.press("Update card")
            try await screen.sees("The card is write-protected. Move the small switch on its side, or on the side of the adapter.")
            try await screen.press("Close")
            #expect(store.panel == nil && store.waiting == 1)

            // The card is pulled out while the plan is on the screen.
            image.detach()
            try image.attach()
            plugged()
            try await wait("the card is back") { store.card?.isWritable == true }
            try await screen.press("Update card: 1")
            _ = try await screen.rows(of: "Changes")
            image.detach()
            try await screen.press("Update card")
            try await screen.rest()
            try await screen.sees("The card is no longer connected. Connect it and press Update card again.")
            try image.attach()
            try await screen.press("Try again")
            try await screen.press("Update card")
            try await wait("the card is updated") { isDone(store) }
            try await screen.press("Done")
            #expect(try Tags.details(of: card / "Rock/Alpha - Uno.mp3").title == "Uno" && !FileSystem.exists(card / "Rock/Alpha - One.mp3"))

            // The library went on working all the time.
            try await screen.select(["Two"], in: "Songs")
            try await screen.press("Delete")
            #expect(store.songs.count == 6 && store.waiting == 1)
        }

        @Test func listeningFromTheCard() async throws {
            let image = try CardImage(.exFAT)
            let card = image.mount
            try FileSystem.makeFolder(card / ".echo")
            makeSong(card / "Rock/Alpha - One.mp3", "One", "Alpha", album: "First")
            makeSong(card / "Rock/Alpha - Two.mp3", "Two", "Alpha", album: "First")
            makeSong(card / "Pop/Çelik - Dört.m4a", "Dört", "Çelik", album: "Third", from: "untagged.m4a")
            makeSong(card / "Jazz/Gamma - Six.flac", "Six", "Gamma", album: "Fourth", from: "untagged.flac")
            write(Array("#EXTM3U\n../Rock/Alpha - Two.mp3\n".utf8), to: card / "Playlists/Favorite Tracks.m3u")
            let before = content(of: card)

            // Somebody who never chose a music folder plugs in the Echo.
            let screen = start(drives: image.volumes)
            let (store, player) = (screen.store, screen.store.player)
            try await screen.sees("Plays the songs that are on the Echo's card. Only its favorites can be changed.")
            #expect(store.title(of: .listen) == "Listen from the Card" && store.can(.listen))
            try await screen.press("Listen from the card")
            try await wait("the card is read") { store.phase == .ready }
            try await screen.sees("Playing from the card “mount”. Only its favorites can be changed.")
            #expect(
                try await screen.rows(of: "Library") == ["Cover Flow", "Favorites", "Artists", "Albums", "Songs", "Jazz", "Pop", "Rock"])

            // Everything for looking and listening is there.
            try await screen.click("Artists", in: "Library")
            try await screen.open("Alpha", in: "Artists")
            #expect(Set(try await screen.rows(of: "Alpha")) == ["One", "Two"])
            try await screen.press("Back")
            try await screen.type("celik", into: "Search")
            try await wait("the song is found") { store.title == "Search" }
            #expect(try await screen.rows(of: "Search") == ["Dört"])
            try await screen.press("Clear search")
            try await screen.click("Favorites", in: "Library")
            #expect(try await screen.rows(of: "Favorites") == ["Two"], "the favorites of the Echo")
            try await screen.click("Songs", in: "Library")
            try await screen.sort("Songs", by: "Title")
            #expect(try await screen.rows(of: "Songs") == ["Dört", "One", "Six", "Two"])
            try await screen.open("One", in: "Songs")
            #expect(player.song?.title == "One" && player.isPlaying && player.song?.file.hasPrefix(card) == true)
            try await screen.press("Next song")
            #expect(player.song?.title == "Six")
            try await screen.hit(.space, in: "Songs")
            #expect(!player.isPlaying)
            try await screen.choose("Go to album", onRow: "Six", in: "Songs")
            #expect(store.title == "Fourth")
            try await screen.menu(.back)

            // Nothing offers to change the card, except for a star.
            try await screen.select(["One"], in: "Songs")
            #expect(
                try await screen.contextMenu(of: "One", in: "Songs").items.map(\.title).filter { !$0.isEmpty } == [
                    "Play", "Add to Favorites", "Go to artist", "Go to album", "Go to folder", "Show in Finder",
                ])
            let offered = MenuCommand.allCases.filter(store.can)
            #expect(
                offered == [.openFolder, .find, .playPause, .nextSong, .previousSong, .favorite, .listen, .eject, .theme, .coverFlow],
                "\(offered)")
            let buttons = try screen.buttons()
            #expect(!buttons.contains { ["Delete", "Edit", "Move to…", "Update card"].contains($0) }, "\(buttons)")
            #expect(buttons.contains("☆ Favorite"))
            #expect(try await !screen.drag(from: "Songs", onto: "Rock", in: "Library"))
            #expect(try await !screen.drag(from: "Songs", onto: "Favorites", in: "Library"))
            try await screen.hit(.delete, in: "Songs")
            for command in [MenuCommand.delete, .edit, .move, .updateCard, .undo] { store.perform(command) }
            try await screen.rest()
            #expect(store.songs.count == 4 && store.panel == nil && !store.isEditing && store.starred.count == 1)

            // The look can be changed as always.
            try await screen.menu(.theme)
            try await screen.press("Done")

            // The safe way to unplug, also while a song plays.
            try await screen.open("Two", in: "Songs")
            #expect(player.isPlaying)
            try await screen.press("Eject")
            try await wait("the card is ejected") { !store.isOnCard && !store.isBusy }
            try await screen.sees("“mount” is ejected. You can unplug it now.")
            try await screen.sees("Choose your music folder")
            #expect(player.song == nil && !FileSystem.isMountPoint(card) && !store.can(.listen))

            // The next evening the card is read from memory, and it is as it was.
            try image.attach()
            plugged()
            #expect(content(of: card) == before, "not one byte on the card is different")
            try await wait("the card is seen") { store.can(.listen) }
            try await screen.menu(.listen)
            try await wait("the card is read") { store.phase == .ready }
            #expect(store.songs.count == 4 && store.title(of: .listen) == "Choose Music Folder…", "no music folder was ever chosen")

            // Pulled out without Eject: the window doesn't keep songs that are gone.
            image.detach()
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
            try await wait("the window lets go of the card") { !store.isOnCard }
            try await screen.sees("Choose your music folder")
            #expect(store.songs.isEmpty && player.song == nil)
        }

        @Test func betweenTheMusicFolderAndTheCard() async throws {
            fillMusic()
            let image = try CardImage(.fat32)
            let card = image.mount
            try FileSystem.makeFolder(card / ".echo")
            makeSong(card / "Road/Zeta - Away.mp3", "Away", "Zeta", album: "Trip")
            let screen = start(folder: music, drives: image.volumes)
            let store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            #expect(store.title(of: .listen) == "Listen from the Card")

            try await screen.menu(.listen)
            try await wait("the card is read") { store.isOnCard && store.phase == .ready }
            #expect(store.songs.map(\.title) == ["Away"])
            #expect(try screen.canPress("Back to music folder") && screen.canPress("Eject"))
            try await screen.menu(.listen)
            try await wait("the library is back") { !store.isOnCard && store.phase == .ready }
            #expect(store.songs.count == 7 && store.settings.string(forKey: Store.Setting.library) == music)

            // And with the button.
            try await screen.menu(.listen)
            try await wait("the card is read") { store.isOnCard && store.phase == .ready }
            try await screen.press("Back to music folder")
            try await wait("the library is back") { !store.isOnCard && store.phase == .ready }

            // The library still updates this card, and the song that was only on it is offered to stay.
            try await screen.press("Update card")
            try await screen.sees("only on the card")
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            try await screen.press("Done")
            #expect(names(card).count == 8 && FileSystem.exists(card / "Road/Zeta - Away.mp3"))
        }

        // MARK: the Echo itself

        @Test func theEchoItself() async throws {
            fillMusic()
            let cardImage = try CardImage(.exFAT)
            let echoImage = try CardImage(.fat32, megabytes: 64, name: "ECHO", place: "ECHO")
            let (card, echo) = (cardImage.mount, echoImage.mount)
            try FileSystem.makeFolder(card / ".echo")
            for kind in ["Themes", "Startup"] { try FileSystem.makeFolder(echo / kind) }
            cardImage.detach()
            echoImage.detach()
            let drives = Volumes(
                paths: { [card, echo].filter { FileSystem.isMountPoint($0) } }, isConnected: { FileSystem.isMountPoint($0) })
            let screen = start(folder: music, drives: drives)
            let store = screen.store
            try await wait("the library opens") { store.phase == .ready }

            try await screen.click("Echo", in: "Library")
            try await screen.sees("The Echo is not connected")
            try await screen.sees("Connect it with the cable and choose Drive on its screen.")

            // Only the card, in a card reader.
            try cardImage.attach()
            plugged()
            try await wait("the card is seen") { store.card != nil }
            try await screen.sees("The card is connected")
            try await screen.sees("Only the card is connected.")

            // The Echo with its cable.
            try echoImage.attach()
            plugged()
            try await wait("the Echo is seen") { store.echo != nil }
            for words in [
                "The Echo is connected", "Music card", "The Echo's own drive", "Themes", "Start-up screens", "Equalizer", "Menus",
            ] {
                try await screen.sees(words)
            }

            // A theme from the gallery.
            let theme = try #require(themes().first { $0.by == .gallery })
            try await screen.press("Add from gallery…")
            try await screen.sees("0 of 16 on the Echo")
            try await screen.press(theme.name)
            try await screen.sees("1 of 16 on the Echo")
            try await screen.press(theme.name)  // a second click doesn't send it twice
            try await screen.press("Done")
            try await screen.sees("\(theme.name) is on the Echo")
            #expect(names(echo) == ["Themes/\(theme.name).pth"] && read(echo / "Themes/\(theme.name).pth") == theme.bytes)

            // Files from the Mac. They come from the Mac's own window for choosing a file.
            #expect(try screen.canPress("Add file to Equalizer") && screen.canPress("Add file to Menus"))
            write(Array("31 -2.0\n62 0\n125 1.5\n".utf8), to: home.path / "Clear.txt")
            store.addToEcho(.equalizer, URL(fileURLWithPath: home.path / "Clear.txt"))
            try await screen.rest()
            try await screen.sees("Clear is on the Echo")
            write(Array("Dear diary".utf8), to: home.path / "Diary.txt")
            store.addToEcho(.equalizer, URL(fileURLWithPath: home.path / "Diary.txt"))
            try await screen.rest()
            try await screen.sees("I can't find any equalizer values in this file. It needs lines with a frequency and a gain.")
            try await screen.press("OK")
            write([1, 2, 3], to: home.path / "Hello.pst")
            store.addToEcho(.startup, URL(fileURLWithPath: home.path / "Hello.pst"))
            try await screen.rest()
            try await screen.sees("This is not a start-up screen for Podium, or it is damaged.")
            try await screen.press("OK")
            #expect(names(echo) == ["EQ/Clear.txt", "Themes/\(theme.name).pth"])

            // Removing asks first.
            try await screen.press("Remove Clear from Equalizer")
            try await screen.sees("Remove “Clear” from the Echo?")
            try await screen.press("Cancel")
            #expect(FileSystem.exists(echo / "EQ/Clear.txt"))
            try await screen.press("Remove Clear from Equalizer")
            try await screen.press("Remove")
            try await screen.sees("Removed Clear from the Echo")
            #expect(names(echo) == ["Themes/\(theme.name).pth"])

            // The card can be updated from here as well, and one click lets go of both drives.
            try await screen.press("Update card")
            try await screen.press("Update card")
            try await wait("the card is filled") { isDone(store) }
            #expect(names(card).count == 7)
            try await screen.press("Eject")
            try await wait("both are ejected") { store.card == nil && store.echo == nil && !store.isBusy }
            try await screen.sees("“mount” and “ECHO” are ejected. You can unplug them now.")
            try await screen.sees("The Echo is not connected")
            #expect(!FileSystem.isMountPoint(card) && !FileSystem.isMountPoint(echo))
        }

        // MARK: the look

        @Test func changingTheLook() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            #expect(store.theme.name == "iPod Classic Black")
            let light = try #require(themes().first { $0.by == .gallery && !$0.isDark })
            try await screen.press("Theme, iPod Classic Black")
            try await screen.sees("Built into Podium")
            try await screen.press(light.name)
            #expect(store.theme.id == light.id)
            try await screen.press("Done")
            #expect(try screen.canPress("Theme, \(light.name)"))
            #expect(try await !screen.isEmpty(screen.draw("journey light theme")))

            // A theme file of one's own. It comes from the Mac's own window for choosing a file.
            try await screen.menu(.theme)
            #expect(store.panel == .themes(isSending: false))
            write(try #require(themes().first { $0.by == .gallery && $0.isDark }?.bytes), to: home.path / "Mine.pth")
            store.open(themeFile: URL(fileURLWithPath: home.path / "Mine.pth"))
            try await screen.sees("Yours")
            #expect(store.theme.name == "Mine" && store.theme.isDark)
            write([1, 2, 3], to: home.path / "Broken.pth")
            store.open(themeFile: URL(fileURLWithPath: home.path / "Broken.pth"))
            try await screen.sees("This is not a Podium theme, or it is damaged.")
            try await screen.press("OK")
            #expect(store.theme.name == "Mine")

            // The next start looks the same.
            await quit(screen)
            let again = start()
            try await wait("the library opens") { again.store.phase == .ready }
            #expect(again.store.theme.name == "Mine" && again.store.ownThemes.map(\.name) == ["Mine"])
            try await again.press("Theme, Mine")
            try await again.sees("Yours")
        }

        // MARK: when something is wrong

        @Test func troubleWithTheMusicFolder() async throws {
            fillMusic()
            let screen = try await open()
            let store = screen.store
            let before = content(of: music)

            // The drive with the music is pulled out in the middle of typing.
            try await screen.click("Songs", in: "Library")
            try await screen.select(["One"], in: "Songs")
            try await screen.press("Edit")
            try await screen.type("Half a ti", into: "Title")
            try await screen.open("Two", in: "Songs")
            try FileManager.default.moveItem(atPath: music, toPath: home.path / "away")
            NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
            try await wait("the library closes") { if case .closed = store.phase { true } else { false } }
            try await screen.sees("Your music folder “Music” is not there. If it is on another drive, connect that drive")
            #expect(try screen.buttons() == ["Choose another folder…", "Try again"])
            #expect(store.player.song == nil && MenuCommand.allCases.filter(store.can) == [.openFolder, .theme])
            try await screen.press("Try again")
            try await screen.sees("Your music folder “Music” is not there.")

            // It comes back by itself, and nothing was written halfway.
            try FileManager.default.moveItem(atPath: home.path / "away", toPath: music)
            plugged()
            try await wait("the library is back") { store.phase == .ready }
            #expect(store.songs.count == 7 && content(of: music) == before && !store.isEditing)

            // A second Echo Library can't work in the same folder.
            let second = Store(settings: screen.store.settings, volumes: .only([]), themes: themes())
            try await wait("the second one gives up") { if case .closed = second.phase { true } else { false } }
            #expect(second.phase == .closed("This music folder is already open in another Echo Library."))
            // The second one is quit. Left alone it would try again whenever a drive appears anywhere on the Mac, and it would get the
            // folder further down, while the first one is looking at another folder.
            second.phase = .welcome

            // Folders that can't be a music folder say why, and the library stays as it is.
            try FileSystem.makeFolder(home.path / "Locked")
            chmod(home.path / "Locked", 0o555)
            plugIn()
            for (folder, words) in [
                (home.path / "Locked", "I can't write in this folder, so Echo Library can't use it."), (card, "This is the Echo's card."),
                (echo, "This is the Echo's own drive."),
            ] {
                try await screen.menu(.openFolder)
                #expect(store.isChoosingFolder)
                store.isChoosingFolder = false
                store.choose(URL(fileURLWithPath: folder))
                try await screen.rest()
                try await screen.sees(words)
                try await screen.press("OK")
                #expect(store.phase == .ready && store.songs.count == 7 && store.settings.string(forKey: Store.Setting.library) == music)
            }
            chmod(home.path / "Locked", 0o755)

            // Another music folder, and back.
            makeSong(home.path / "Other/Omega - Last.mp3", "Last", "Omega", album: "End")
            store.choose(URL(fileURLWithPath: home.path / "Other"))
            try await wait("the other folder opens") { store.phase == .ready && store.songs.map(\.title) == ["Last"] }
            #expect(try await screen.rows(of: "Library").last == "Other" || store.folders == [""])
            store.choose(URL(fileURLWithPath: music))
            try await wait("the first folder opens") { store.phase == .ready && store.songs.count == 7 }
            #expect(content(of: music) == before, "all of this changed nothing in the music")
        }

        @Test func quitting() async throws {
            for i in 1...4 {
                makeSong(music / "Long/Delta - Long \(i).wav", from: "sound.wav")
                truncate(music / "Long/Delta - Long \(i).wav", 40 << 20)
            }
            let image = try CardImage(.exFAT, megabytes: 400)
            try FileSystem.makeFolder(image.mount / ".echo")
            let screen = start(folder: music, drives: image.volumes)
            let store = screen.store
            try await wait("the library opens") { store.phase == .ready }
            // The window for choosing a folder was looked at once. It is closed, but the Mac keeps it around.
            try await screen.menu(.openFolder)
            _ = try await screen.fileDialog()
            store.isChoosingFolder = false
            try await wait("the window for choosing closes") { screen.window.attachedSheet == nil }

            let app = AppDelegate()
            app.store = store
            var answers = [false, true]  // "Keep going", then "Quit"
            var questions = 0
            app.wantsToQuitDuringUpdate = {
                questions += 1
                return answers.removeFirst()
            }
            #expect(app.applicationShouldTerminate(NSApp) == .terminateNow && questions == 0, "nothing is going on")

            try await screen.press("Update card")
            try await screen.press("Update card", waits: false)
            try await wait("the first song is being copied") { store.isCardBusy && (store.progress?.done ?? 0) > 0 }
            #expect(app.applicationShouldTerminate(NSApp) == .terminateCancel && questions == 1)
            #expect(store.isCardBusy, "it goes on")
            #expect(
                NSApp.windows.filter { $0 is NSSavePanel && $0.isVisible }.isEmpty,
                "the app's window comes to the front, not an old file window")
            #expect(app.applicationShouldTerminate(NSApp) == .terminateLater && questions == 2)
            try await wait("the update stops at a safe place") { !store.isBusy }
            try await screen.sees("Stopped. The card is fine, only not complete yet. Press Update card again to finish.")
            let half = names(image.mount)
            #expect(half.count < 4, "\(half)")
            for path in half { #expect(read(image.mount / path) == read(music / path), "what is there is complete") }

            // The next start finishes it.
            await quit(screen)
            let again = start(folder: music, drives: image.volumes)
            try await wait("the library opens") { again.store.phase == .ready }
            try await again.menu(.updateCard)
            try await again.press("Update card")
            try await wait("the card is filled") { isDone(again.store) }
            #expect(names(image.mount).count == 4)
            for path in names(image.mount) { #expect(read(image.mount / path) == read(music / path)) }
        }
    }
}
