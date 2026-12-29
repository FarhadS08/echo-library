import AppKit
import SwiftUI
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

/// What a person does in the window, without the window: the `Store` behind it, with real files.
/// They run one after the other, because all stores hear the same news about drives.
@MainActor @Suite(.serialized) struct StoreTests {
    let folder = TemporaryFolder()
    var music: String { folder.path / "Music" }
    var card: String { folder.path / "CARD" }
    var echo: String { folder.path / "ECHO" }

    private func fillMusic() {
        makeSong(music / "Rock/one.mp3", "One", "Alpha", album: "First")
        makeSong(music / "Rock/two.mp3", "Two", "Alpha", album: "First")
        makeSong(music / "Rock/Live/three.flac", "Three", "Beta", album: "Second", from: "untagged.flac")
        makeSong(music / "Pop/four.m4a", "Dört", "Çelik", album: "Third", from: "untagged.m4a")
        makeSong(music / "five.mp3", "Five", "Alpha", album: "Fourth")
    }
    private func plugIn() { for place in [card / ".echo", echo / "Themes"] { try! FileSystem.makeFolder(place) } }

    private func settings(library: String?) -> UserDefaults {
        let settings = folder.makeSettings()
        if let library { settings.set(library, forKey: Store.Setting.library) }
        return settings
    }
    private func makeStore(library: String?) -> Store {
        let store = Store(settings: settings(library: library), volumes: .only([card, echo]), themes: themes())
        store.player.isMuted = true
        return store
    }
    private func open() async throws -> Store {
        let store = makeStore(library: music)
        try await wait("the library opens") { store.phase == .ready }
        return store
    }
    private func id(_ store: Store, _ title: String) throws -> String {
        try #require(store.songs.first { $0.title == title }, "\(title)").id
    }

    // MARK: opening

    @Test func firstStartAsksForAFolder() async throws {
        fillMusic()
        let store = makeStore(library: nil)
        #expect(store.phase == .welcome)
        store.choose(URL(fileURLWithPath: music))
        try await wait("the library opens") { store.phase == .ready }
        #expect(store.songs.count == 5)
        #expect(store.settings.string(forKey: Store.Setting.library) == music, "the next start opens it by itself")
    }

    @Test func foldersThatCantBeALibraryAreRefused() async throws {
        plugIn()
        let store = makeStore(library: nil)
        for place in ["/", NSHomeDirectory(), card] {
            store.panel = nil
            store.choose(URL(fileURLWithPath: place))
            try await settled(store)
            guard case .problem = store.panel else {
                Issue.record("\(place) was accepted")
                continue
            }
            #expect(store.phase == .welcome)
        }
    }

    @Test func emptyFolderShowsEveryPage() async throws {
        try FileSystem.makeFolder(music)
        let store = try await open()
        for row in store.sidebar {
            store.jump(to: Place(sidebarID: row.id)!)
            #expect(store.rows.isEmpty)
        }
        store.flip(by: 1)
        store.search = "x"
        #expect(store.rows.isEmpty)
    }

    @Test func missingFolderCanBeTriedAgain() async throws {
        let store = makeStore(library: music)
        try await wait("the page says that it is missing") { closedReason(store)?.contains("“Music” is not there") == true }
        fillMusic()
        store.openLastFolder()  // "Try again"
        try await wait("the library opens") { store.phase == .ready }
        #expect(store.songs.count == 5)
    }

    @Test func otherFolderCanBeOpened() async throws {
        fillMusic()
        makeSong(folder.path / "Other/six.mp3", "Six", "Gamma")
        let store = try await open()
        store.jump(to: .folder("Rock"))
        store.choose(URL(fileURLWithPath: folder.path / "Other"))
        try await wait("the other library opens") { store.phase == .ready && store.folder?.hasSuffix("Other") == true }
        #expect(store.songs.map(\.title) == ["Six"])
        #expect(store.place == .coverFlow)
        store.choose(URL(fileURLWithPath: music))  // the first one was let go of
        try await wait("the first library opens") { store.phase == .ready && store.songs.count == 5 }
    }

    /// Somebody notices that the first folder was the wrong one, while it is still being read.
    @Test func onlyTheLastChosenFolderIsOpened() async throws {
        fillMusic()
        for name in ["Second", "Third"] { makeSong(folder.path / name / "song.mp3", name, "Gamma") }
        let store = makeStore(library: music)
        #expect(store.phase == .opening)
        for name in ["Second", "Third"] {
            store.choose(URL(fileURLWithPath: folder.path / name))
            try await settled(store)
        }
        try await wait("the last one opens") { store.phase == .ready && store.folder?.fileName == "Third" }
        #expect(store.songs.map(\.title) == ["Third"])
        #expect(store.settings.string(forKey: Store.Setting.library)?.fileName == "Third")
    }

    private func closedReason(_ store: Store) -> String? { if case .closed(let reason) = store.phase { reason } else { nil } }

    // MARK: lists

    @Test func sidebarCountsSongsInFolders() async throws {
        fillMusic()
        let store = try await open()
        func count(_ place: Place) -> String? { store.sidebar.first { $0.id == place.id }?.cells.last }
        #expect(count(.songs) == "5")
        #expect(count(.artists) == "3")
        #expect(count(.albums) == "4")
        #expect(count(.folder("Rock")) == "3")
        #expect(count(.folder("")) == "1")
        #expect(count(.folder("Rock/Live")) == nil, "folders are closed at first")
        store.unfolded = ["Rock"]
        #expect(count(.folder("Rock/Live")) == "1")
    }

    @Test func searchFindsWithoutAccents() async throws {
        fillMusic()
        let store = try await open()
        for words in ["dort", "CELIK third", "pop dört"] {
            store.search = words
            #expect(store.rows.map(\.cells.first) == ["Dört"], "\(words)")
        }
        store.goBack()
        #expect(store.search.isEmpty)
    }

    @Test func thirdClickOnAColumnRestoresTheOrder() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .songs)
        let first = store.rows.map(\.id)
        store.sort(by: "title")
        #expect(store.shown.map(\.title) == ["Dört", "Five", "One", "Three", "Two"])
        store.sort(by: "title")
        #expect(store.shown.map(\.title) == ["Two", "Three", "One", "Five", "Dört"])
        store.sort(by: "title")
        #expect(store.rows.map(\.id) == first)
    }

    @Test func backGoesThroughOpenedLists() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .artists)
        store.enter("Alpha")
        #expect(store.place == .artist("Alpha"))
        #expect(store.rows.count == 3)
        store.goBack()
        #expect(store.place == .artists)
        #expect(store.picked == ["Alpha"])
    }

    // MARK: changing

    @Test func editIsSavedAndUndone() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .songs)
        let one = try id(store, "One")
        store.picked = [one]
        store.edit([one], Edit(title: "Uno", year: "1999"))
        try await settled(store)
        #expect(store.songsByID[one]?.title == "Uno")
        #expect(store.picked == [one])
        #expect(store.notice?.text == "Saved: 1 song")
        #expect(store.notice?.offersUndo == true)
        store.undo()
        try await settled(store)
        #expect(store.songsByID[one]?.title == "One")
    }

    @Test func refusedEditIsExplained() async throws {
        fillMusic()
        let store = try await open()
        store.edit([try id(store, "One")], Edit(year: "abc"))
        try await settled(store)
        #expect(store.panel == .problem("The year needs four digits, for example 1994."))
    }

    /// The page of an artist stays open when the artist gets a new name on it, and so does the page of an album.
    @Test func pageFollowsANewName() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .artist("Alpha"))
        let all = store.shown.map(\.id)
        store.edit(all, Edit(artist: "Omega"))
        try await settled(store)
        #expect(store.place == .artist("Omega"))
        #expect(Set(store.shown.map(\.id)) == Set(all))
        #expect(store.picked == Set(all))
        store.undo()
        try await settled(store)
        #expect(store.place == .artist("Alpha"), "back under the old name, not on an empty page")
        #expect(Set(store.shown.map(\.id)) == Set(all))

        store.jump(to: .album(try #require(store.songs.first { $0.title == "One" }).albumID))
        store.edit(store.shown.map(\.id), Edit(album: "New"))
        try await settled(store)
        #expect(store.title == "New")
        #expect(store.shown.count == 2)
    }

    @Test func movingNowhereSaysSo() async throws {
        fillMusic()
        let store = try await open()
        store.move([try id(store, "One")], to: "Rock")
        try await settled(store)
        #expect(store.notice?.text == "Already in Rock")
        #expect(store.notice?.offersUndo == false)
    }

    @Test func messagesAboutMoving() async throws {
        fillMusic()
        let store = try await open()
        let both = [try id(store, "One"), try id(store, "Two")]
        for (songs, target, text) in [
            (both, "", "Moved 2 songs out of their folders"), ([both[0]], "", "Already outside of all folders"),
            ([both[0]], "rock/live", "Moved 1 song to Rock › Live"), ([both[0]], "", "Moved 1 song out of its folder"),
            (both, "Jazz", "Moved 2 songs to Jazz"),
        ] {
            store.move(songs, to: target)
            try await settled(store)
            #expect(store.notice?.text == text)
        }
    }

    /// While a song is being deleted, the person already goes on with the next one.
    @Test func whatIsChosenInTheMeantimeStaysChosen() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .songs)
        let other = try id(store, "Dört")
        store.picked = [try id(store, "One")]
        store.remove(store.changeable)
        store.picked = [other]
        store.panel = .themes(isSending: false)
        try await settled(store)
        #expect(store.picked == [other])
        #expect(store.panel == .themes(isSending: false))
        store.panel = nil

        store.picked = [try id(store, "Two")]
        store.remove(store.changeable)
        store.jump(to: .folder("Pop"))
        try await settled(store)
        #expect(store.picked.isEmpty, "that list is no longer open")
    }

    /// An edit can move an album to another place in Cover Flow. It stays in the middle, and its songs stay chosen.
    @Test func coverFlowStaysWithTheAlbum() async throws {
        fillMusic()
        let store = try await open()
        #expect(store.albums.map(\.name) == ["First", "Fourth", "Second", "Third"])
        store.flip(by: 3)
        let song = try id(store, "Dört")
        store.picked = [song]
        store.edit([song], Edit(artist: "Aaa"))
        try await settled(store)
        #expect(store.albums.map(\.name) == ["Third", "First", "Fourth", "Second"])
        #expect(store.flowPosition == 0)
        #expect(store.shown.map(\.id) == [song])
        #expect(store.picked == [song])

        store.flip(by: 2)
        makeSong(music / "new.mp3", "New", "AAA before all others", album: "New")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await wait("the new song appears") { store.songs.count == 6 }
        #expect(store.shown.map(\.title) == ["Five"], "the album in the middle is still the same")

        store.remove(store.shown.map(\.id))
        try await settled(store)
        #expect(store.albums.indices.contains(store.flowPosition))
        #expect(!store.shown.isEmpty)
    }

    @Test func deletedSongsCanBePutBack() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .folder("Rock"))
        let one = try id(store, "One")
        let two = try id(store, "Two")
        store.remove([one])
        try await settled(store)
        #expect(store.songs.count == 4)
        #expect(store.notice?.text == "Deleted One")
        #expect(store.picked == [two], "the next song is selected")
        store.jump(to: .removed)
        #expect(store.shown.map(\.id) == [one])
        store.putBack([one])
        try await settled(store)
        #expect(store.songs.count == 5)
        #expect(store.removed.isEmpty)
        #expect(FileSystem.exists(music / "Rock/one.mp3"))
    }

    @Test func emptyFolderIsLeft() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .folder("Rock/Live"))
        store.remove(store.shown.map(\.id))
        try await settled(store)
        #expect(store.place == .folder("Rock"))
        store.jump(to: .folder("Pop"))
        store.move(store.shown.map(\.id), to: "Rock")
        try await settled(store)
        #expect(store.place == .coverFlow)
    }

    /// A song in Removed can be listened to before it is put back or thrown away. It goes on while other songs change.
    @Test func removedSongKeepsPlaying() async throws {
        fillMusic()
        let store = try await open()
        store.remove([try id(store, "One"), try id(store, "Two")])
        try await settled(store)
        store.jump(to: .removed)
        let (playing, other) = (
            try #require(store.removed.first { $0.title == "One" }), try #require(store.removed.first { $0.title == "Two" })
        )
        store.enter(playing.id)
        #expect(store.player.song?.id == playing.id)
        store.edit([try id(store, "Five")], Edit(title: "Fünf"))
        try await settled(store)
        #expect(store.player.song?.id == playing.id, "an edit of another song doesn't stop it")
        store.putBack([other.id])
        try await settled(store)
        #expect(store.player.song?.id == playing.id)
        store.moveToTrash([playing.id])
        try await settled(store)
        #expect(store.player.song == nil, "its file is in the Trash now")
    }

    /// Songs can be moved out of all folders, and into a folder that holds only folders so far.
    @Test func everyFolderCanBeMovedTo() async throws {
        makeSong(music / "Rock/Live/three.flac", "Three", "Beta", from: "untagged.flac")
        makeSong(music / "Pop/four.m4a", "Dört", "Çelik", from: "untagged.m4a")
        let store = try await open()
        #expect(store.folders == ["Pop", "Rock", "Rock/Live", ""])
        store.move([try id(store, "Three")], to: "")
        try await settled(store)
        #expect(store.folders == ["Pop", ""])
    }

    /// Another folder, or the card, is a new list: the search and the order of the one before don't hide its songs.
    @Test func anotherLibraryStartsFresh() async throws {
        fillMusic()
        fillCard()
        let store = try await open()
        store.jump(to: .songs)
        store.search = "dört"
        store.sort(by: "title")
        try await listen(store)
        #expect(store.search.isEmpty && store.sorting == nil && store.title == "Cover Flow")
        store.jump(to: .songs)
        #expect(store.rows.count == 2)
        store.search = "one"
        store.sort(by: "artist")
        store.leaveCard()
        try await wait("the music folder is back") { store.phase == .ready && !store.isOnCard }
        #expect(store.search.isEmpty && store.sorting == nil)
        store.jump(to: .songs)
        #expect(store.rows.count == 5)
    }

    /// An order belongs to a column. When the next list doesn't have that column, the songs are in their usual order again.
    @Test func sortingEndsWithItsColumn() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .songs)
        store.sort(by: "year")
        store.showsCovers = true
        #expect(store.sorting?.column == "year", "the list of one album has years too")
        store.showsCovers = false
        store.sort(by: "album")
        #expect(store.sorting?.column == "album")
        store.showsCovers = true
        #expect(store.columns.map(\.id).contains("album") == false && store.sorting == nil)
        store.showsCovers = false
    }

    /// "Go to artist" and back: the same song is chosen, and in Cover Flow the same album is in the middle.
    @Test func backReturnsToTheSameSpot() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .songs)
        let three = try id(store, "Three")
        store.picked = [three]
        store.go(to: .artist("Beta"))
        store.goBack()
        #expect(store.place == .songs && store.picked == [three])

        store.jump(to: .coverFlow)
        store.flip(by: 2)
        let album = store.albums[2].id
        let song = try #require(store.shown.first).id
        store.picked = [song]
        store.go(to: .folder("Rock/Live"))
        store.go(to: .artist("Beta"))
        store.goBack()
        #expect(store.place == .folder("Rock/Live"))
        store.goBack()
        #expect(store.place == .coverFlow && store.albums[store.flowPosition].id == album && store.picked == [song])

        // The way an artist or an album is left still chooses its row.
        store.jump(to: .artists)
        store.enter("Beta")
        store.goBack()
        #expect(store.picked == ["Beta"])
    }

    /// Another program repairs the last file that couldn't be read. Its page has nothing left to show.
    @Test func theLastUnreadableFileIsRepaired() async throws {
        fillMusic()
        write(Array(repeating: 60, count: 900), to: music / "broken.mp3")
        let store = try await open()
        store.jump(to: .unreadable)
        #expect(store.rows.map(\.id) == ["broken.mp3"])
        makeSong(music / "broken.mp3", "Mended", "Alpha")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await wait("the song appears") { store.songs.count == 6 }
        #expect(store.place == .coverFlow && !store.sidebar.contains { $0.id == Place.unreadable.id })
    }

    @Test func unreadableFilesCanBeSorted() async throws {
        fillMusic()
        write([1, 2, 3], to: music / "a.aac")
        write([], to: music / "b.mp3")
        let store = try await open()
        store.jump(to: .unreadable)
        #expect(
            store.rows.map(\.cells) == [
                ["a.aac", "The Echo doesn't play this kind of file"], ["b.mp3", "Damaged file: the file is empty"],
            ])
        store.sort(by: "reason")
        #expect(store.rows.map(\.id) == ["b.mp3", "a.aac"])
        store.sort(by: "file")
        #expect(store.rows.map(\.id) == ["a.aac", "b.mp3"])
        store.sort(by: "file")
        #expect(store.rows.map(\.id) == ["b.mp3", "a.aac"])
    }

    /// The editor may still be open from the songs page. What is in Removed is put back first and edited then.
    @Test func removedSongsCantBeEdited() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .songs)
        store.picked = [try id(store, "One")]
        store.isEditing = true
        #expect(store.editable.count == 1)
        store.remove(store.changeable)
        try await settled(store)
        store.jump(to: .removed)
        store.picked = Set(store.removed.map(\.id))
        #expect(store.chosen.count == 1 && store.editable.isEmpty && !store.can(.edit))
    }

    /// A file that the Mac can't play doesn't end the music: the song that plays goes on, and the album goes on behind such a file.
    @Test func aSongThatCantBePlayedIsSkipped() async throws {
        fillMusic()
        let store = try await open()
        store.jump(to: .artist("Alpha"))
        #expect(store.shown.map(\.title) == ["One", "Two", "Five"])
        try FileSystem.remove(music / "Rock/two.mp3")  // nobody has told the app yet
        var problems: [String] = []
        store.player.onProblem = { problem, _ in problems.append(problem) }

        store.enter(try id(store, "One"))
        store.enter(try id(store, "Two"))
        #expect(store.player.song?.title == "One", "the song that plays is left alone")
        #expect(problems == ["two.mp3 is no longer where it was."])
        store.player.step(1)
        #expect(store.player.song?.title == "Five" && problems.count == 2)
        store.player.step(-1)
        #expect(store.player.song?.title == "One")

        try FileSystem.remove(music / "five.mp3")
        store.player.step(1)
        #expect(store.player.song == nil, "nothing playable is left behind it")
    }

    /// The remembered folder is on a drive that is called something else today. Using it is said, never done silently.
    @Test func theFolderOnARenamedDriveIsAnnounced() async throws {
        let drive = folder.folder("Drive 1")
        makeSong(drive / "Music/one.mp3", "One", "Alpha")
        try FileSystem.makeFolder(drive / "Music/.echo-library")
        let store = Store(settings: settings(library: "/Volumes/Drive/Music"), volumes: .only([drive]), themes: themes())
        try await wait("the library opens") { store.phase == .ready }
        #expect(store.folder == drive / "Music" && store.songs.count == 1)
        #expect(store.notice?.text == "Using your music folder on “Drive 1”.")
        #expect(store.settings.string(forKey: Store.Setting.library) == drive / "Music")
    }

    @Test func manySongsAreNotDeletedByAccident() async throws {
        for i in 1...30 { makeSong(music / "\(i).mp3", "Song \(i)", "A") }
        let store = try await open()
        let all = store.songs.map(\.id)
        store.remove(all)
        #expect(store.panel == .confirmRemoval(all))
        #expect(!store.isBusy)
        store.remove(all, isConfirmed: true)
        try await settled(store)
        #expect(store.songs.isEmpty)
        #expect(store.removed.count == 30)
        #expect(store.panel == nil)
    }

    // MARK: things that happen from outside

    /// The person comes back to the window and presses Undo at once, while the app still looks for new songs.
    @Test func lookingAroundIsNotInTheWay() async throws {
        fillMusic()
        let store = try await open()
        let one = try id(store, "One")
        store.edit([one], Edit(title: "Uno"))
        try await settled(store)

        makeSong(music / "Jazz/new.mp3", "New", "Delta")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        #expect(!store.isBusy, "the buttons can be used")
        store.undo()
        try await wait("undone") { store.songsByID[one]?.title == "One" }
        try await wait("the new song appears") { store.songs.contains { $0.title == "New" } }
        #expect(store.songsByID[one]?.title == "One")
    }

    @Test func songsFromOtherProgramsAppear() async throws {
        fillMusic()
        let store = try await open()
        makeSong(music / "Jazz/new.mp3", "New", "Delta")
        try FileManager.default.removeItem(atPath: music / "five.mp3")
        NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        try await wait("the new song appears") { store.songs.contains { $0.title == "New" } }
        #expect(store.songs.count == 5)
        #expect(store.sidebar.contains { $0.id == Place.folder("Jazz").id })
    }

    @Test func pulledDriveClosesTheLibraryAndBringsItBack() async throws {
        fillMusic()
        plugIn()
        let store = try await open()
        store.isEditing = true
        store.panel = .card
        try FileManager.default.moveItem(atPath: music, toPath: folder.path / "away")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
        try await wait("the library closes") { if case .closed = store.phase { true } else { false } }
        #expect(store.panel == nil)
        #expect(!store.isEditing)
        #expect(store.songs.isEmpty)
        try FileManager.default.moveItem(atPath: folder.path / "away", toPath: music)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didMountNotification, object: nil)
        try await wait("the library comes back") { store.phase == .ready }
        #expect(store.songs.count == 5)
    }

    /// The music folder is renamed or its drive disappears while it is open. Whatever the person does next, the window says what is wrong.
    @Test(arguments: ["card", "edit", "other window"]) func missingFolderIsNoticed(_ next: String) async throws {
        fillMusic()
        plugIn()
        let store = try await open()
        let one = try #require(store.songs.first { $0.title == "One" })
        try FileManager.default.moveItem(atPath: music, toPath: folder.path / "away")
        store.player.play(one, in: [one])
        #expect(store.panel == .problem("one.mp3 is no longer where it was."))
        store.panel = nil
        switch next {
        case "card": store.planCard()
        case "edit": store.edit([one.id], Edit(title: "x"))
        default: NotificationCenter.default.post(name: NSApplication.didBecomeActiveNotification, object: nil)
        }
        try await wait("the library closes") { closedReason(store) != nil }
        try await settled(store)
        #expect(closedReason(store)?.contains("“Music” is not there") == true)
        #expect(store.panel == nil)
        #expect(!store.isCardBusy)
        #expect(!FileSystem.exists(music), "nothing is written where the folder was")
    }

    // MARK: listening from the card

    private func fillCard(_ card: String? = nil) {
        plugIn()
        let card = card ?? self.card
        try! FileSystem.makeFolder(card / ".echo")
        makeSong(card / "Rock/one.mp3", "One", "Alpha", album: "First")
        makeSong(card / "Pop/two.m4a", "Two", "Çelik", album: "Third", from: "untagged.m4a")
        write(Array("#EXTM3U\n../Pop/two.m4a\n".utf8), to: card / "Playlists/Favorite Tracks.m3u")
    }

    private func listen(_ store: Store) async throws {
        try await wait("the card is noticed") { store.pluggedCard != nil }
        store.listenToCard()
        try await wait("the card is read") { store.phase == .ready && store.isOnCard }
    }

    /// Somebody who has no music folder on this Mac plugs in the Echo and listens.
    @Test func cardIsPlayedWithoutAMusicFolder() async throws {
        fillCard()
        let before = content(of: card, hiddenToo: true)
        let store = Store(settings: settings(library: nil), volumes: .only([card, echo]), themes: themes(), memory: folder.path / "memory")
        store.player.isMuted = true
        #expect(store.phase == .welcome)
        try await listen(store)
        #expect(store.songs.map(\.title) == ["One", "Two"])
        #expect(store.starred == [try id(store, "Two")], "the favorites are the Echo's")
        #expect(!store.sidebar.contains { [Place.removed.id, Place.echo.id].contains($0.id) })
        #expect(store.sidebar.contains { $0.id == Place.folder("Rock").id })
        #expect(store.card == nil && store.echo == nil && store.waiting == nil, "nothing offers to change the card or the Echo")
        #expect(names(folder.path / "memory").count == 1, "the next visit doesn't have to open every song again")

        let one = try id(store, "One")
        store.jump(to: .songs)
        store.enter(one)
        #expect(store.player.song?.file == card / "Rock/one.mp3")

        // Whatever a key or a menu can still reach, nothing happens.
        store.picked = [one]
        #expect(store.changeable.isEmpty && store.editable.isEmpty)
        store.remove([one])
        store.edit([one], Edit(title: "x"))
        store.move([one], to: "Pop")
        store.planCard()
        store.undo()
        try await settled(store)
        #expect(store.panel == nil && store.starred.count == 1 && store.songs.count == 2)
        #expect(content(of: card, hiddenToo: true) == before, "not one byte on the card changes")

        // The one thing that can be changed is a star, and it changes the Echo's list of favorites and nothing else.
        let list = "Playlists/Favorite Tracks.m3u"
        store.star([one])
        try await settled(store)
        #expect(store.starred == [one, try id(store, "Two")] && store.areChosenStarred)
        #expect(String(decoding: read(card / list), as: UTF8.self).hasSuffix("\n../Rock/one.mp3\n"))
        #expect(content(of: card, hiddenToo: true).filter { $0.key != list } == before.filter { $0.key != list })
        store.star([one])
        try await settled(store)
        #expect(store.starred == [try id(store, "Two")] && !String(decoding: read(card / list), as: UTF8.self).contains("one.mp3"))
        #expect(store.settings.string(forKey: Store.Setting.library) == nil, "the card never becomes the music folder")

        store.leaveCard()
        #expect(store.phase == .welcome && store.player.song == nil && store.songs.isEmpty && !store.isOnCard)
    }

    /// The usual case: the music is on a drive that is not connected, and the Echo is.
    @Test func unpluggedCardEndsListening() async throws {
        fillCard()
        let store = makeStore(library: music)
        try await wait("the page says that the folder is missing") { closedReason(store) != nil }
        try await listen(store)
        store.enter(try id(store, "One"))
        #expect(store.player.song != nil)
        try FileManager.default.moveItem(atPath: card, toPath: folder.path / "away")
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didUnmountNotification, object: nil)
        try await wait("the window leaves the card") { closedReason(store)?.contains("“Music” is not there") == true }
        #expect(store.player.song == nil && !store.isOnCard && store.songs.isEmpty)
        try await wait("the card is no longer offered") { store.pluggedCard == nil }
    }

    @Test func musicFolderAndCardTakeTurns() async throws {
        fillMusic()
        fillCard()
        let store = try await open()
        try await listen(store)
        #expect(store.songs.count == 2 && store.lastFolder == music)
        store.leaveCard()
        try await wait("the music folder is back") { store.phase == .ready && !store.isOnCard }
        #expect(store.songs.count == 5 && store.card?.path == card)

        // The folder was let go and taken again, so it can be changed as before.
        store.remove([try id(store, "One")])
        try await settled(store)
        #expect(store.removed.count == 1)

        // A folder that is chosen while the card is read waits for its turn.
        store.listenToCard()
        #expect(store.isReadingCard)
        store.open(music)
        #expect(store.isReadingCard && store.songs.isEmpty, "one thing after the other")
        #expect(store.cardStop.isSet, "the card is not read to its end for nothing")
        var wasOnCard = false
        try await wait("the folder is opened after all") {
            wasOnCard = wasOnCard || store.isOnCard
            return store.phase == .ready && !store.isOnCard && !store.isBusy
        }
        #expect(store.songs.count == 4 && store.folder == music && !wasOnCard)
    }

    /// The music folder is away while the card plays. No late answer about that folder may close the card.
    @Test func theMissingFolderDoesntCloseTheCard() async throws {
        fillCard()
        let store = makeStore(library: music)
        try await wait("the page says that the folder is missing") { closedReason(store) != nil }
        try await listen(store)
        #expect(await !store.closeIfMissing())
        #expect(store.isOnCard && store.phase == .ready && store.songs.count == 2)
    }

    @Test func readingTheCardCanBeGivenUp() async throws {
        fillMusic()
        fillCard()
        let store = try await open()
        try await wait("the card is noticed") { store.pluggedCard != nil }
        store.listenToCard()
        #expect(store.isReadingCard && store.phase == .opening)
        store.leaveCard()  // "Cancel"
        try await wait("the music folder is back") { store.phase == .ready }
        #expect(!store.isOnCard && !store.isReadingCard && store.songs.count == 5)
    }

    @Test func listeningWithoutACardSaysWhatToDo() async throws {
        let store = makeStore(library: nil)
        store.listenToCard()
        try await wait("the page explains it") { closedReason(store) != nil }
        #expect(closedReason(store) == Card.notFound)
        store.openLastFolder()  // "Try again"
        #expect(store.phase == .welcome)
    }

    /// A song that is playing keeps its file open, and a drive with an open file can't be ejected.
    @Test func ejectingStopsThePlayerFirst() async throws {
        let image = try CardImage(.exFAT)
        fillCard(image.mount)
        let store = Store(settings: settings(library: nil), volumes: image.volumes, themes: themes())
        store.player.isMuted = true
        try await listen(store)
        store.enter(try id(store, "One"))
        #expect(store.player.song != nil)
        store.eject()
        try await wait("the card is ejected") { !store.isOnCard && !store.isBusy }
        #expect(store.panel == nil && store.phase == .welcome && store.player.song == nil)
        #expect(store.notice?.text == "“mount” is ejected. You can unplug it now.")
        #expect(!FileSystem.isMountPoint(image.mount))
    }

    // MARK: the card and the Echo

    @Test func cardIsUpdatedInSteps() async throws {
        fillMusic()
        plugIn()
        let store = try await open()
        store.star([try id(store, "Two")])
        try await settled(store)
        #expect(store.starred.count == 1)
        store.planCard()
        #expect(store.isCardBusy)
        try await settled(store)
        guard case .plan(let plan) = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
        #expect(plan.copy.count == 5)
        store.updateCard(plan, removeOthers: false)
        try await settled(store)
        guard case .done(let result) = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
        #expect(result.songs == 5)
        #expect(store.waiting == 0)
        store.panel = nil

        store.move([try id(store, "One")], to: "Pop")
        try await settled(store)
        #expect(store.waiting == 1)
        store.undo()
        try await settled(store)
        store.planCard()
        try await settled(store)
        guard case .upToDate = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
        store.compareCard()
        try await settled(store)
        guard case .compared(let comparison) = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
        #expect(comparison.different.isEmpty)
    }

    /// The music goes on while the card is being updated. A song that the Mac can't play must not hide how the update is going.
    @Test func messagesDontReplaceTheCardPanel() async throws {
        fillMusic()
        plugIn()
        let store = try await open()
        store.planCard()
        store.player.onProblem?("The Mac can't play this.", false)
        #expect(store.panel == .card)
        #expect(store.notice?.text == "The Mac can't play this.")
        store.open(themeFile: URL(fileURLWithPath: Fixture.path("cover.jpg")))
        #expect(store.panel == .card)
        try await settled(store)
        #expect(!store.isCardBusy)
        guard case .plan = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
        store.panel = nil
        store.player.onProblem?("The Mac can't play this.", false)
        #expect(store.panel == .problem("The Mac can't play this."))

        // Nor any other panel: a folder that is being typed, a plan that is being read.
        let move = Panel.move([try id(store, "One")], isPuttingBack: false)
        store.panel = move
        store.player.onProblem?("The Mac can't play that.", false)
        #expect(store.panel == move && store.notice?.text == "The Mac can't play that.")
    }

    /// The card is pulled out in the middle of an update. Afterwards the window knows that it is gone.
    @Test func aFailedUpdateLooksAtTheDrivesAgain() async throws {
        fillMusic()
        plugIn()
        let store = try await open()
        store.planCard()
        try await settled(store)
        guard case .plan(let plan) = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
        try FileManager.default.moveItem(atPath: card, toPath: folder.path / "away")
        store.updateCard(plan, removeOthers: false)
        try await settled(store)
        #expect(store.cardStep == .failed(Card.unplugged))
        try await wait("the sidebar says that no card is connected") { store.card == nil }
    }

    /// Another folder is opened while the card panel still works for the old one.
    @Test func anotherFolderClosesTheCardPanel() async throws {
        fillMusic()
        plugIn()
        makeSong(folder.path / "Other/six.mp3", "Six", "Gamma")
        let store = try await open()
        store.planCard()
        #expect(store.panel == .card && store.isCardBusy)
        store.open(folder.path / "Other")
        try await wait("the other library opens") { store.phase == .ready && store.songs.count == 1 && !store.isBusy }
        #expect(store.panel == nil && !store.isCardBusy)
    }

    /// Only an update writes to the card. While the app compares or plans, quitting needs no question.
    @Test func quittingAsksOnlyWhileTheCardIsWritten() async throws {
        fillMusic()
        plugIn()
        let store = try await open()
        let delegate = AppDelegate()
        delegate.store = store
        var questions = 0
        delegate.wantsToQuitDuringUpdate = {
            questions += 1
            return false
        }
        store.planCard()
        #expect(store.isCardBusy)
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateLater && questions == 0)
        try await settled(store)
        guard case .plan(let plan) = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
        store.updateCard(plan, removeOthers: false)
        #expect(delegate.applicationShouldTerminate(.shared) == .terminateCancel && questions == 1)
        try await settled(store)
    }

    @Test func stoppedComparisonSaysSo() async throws {
        for i in 0..<100 { makeSong(music / "\(i).mp3", "Song \(i)", "A") }
        plugIn()
        let store = try await open()
        store.planCard()
        try await settled(store)
        guard case .plan(let plan) = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
        store.updateCard(plan, removeOthers: false)
        try await settled(store)
        let engine = try #require(store.engine)
        store.compareCard()
        while store.isBusy {
            engine.stop()
            await Task.yield()
        }
        guard case .failed(let text) = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
        #expect(text == "Stopped. Not all songs were compared.")
        store.planCard()
        try await settled(store)
        guard case .upToDate = store.cardStep else {
            Issue.record("\(store.cardStep)")
            return
        }
    }

    @Test func themeGoesToTheEcho() async throws {
        fillMusic()
        plugIn()
        let store = try await open()
        let theme = try #require(themes().first { $0.raw != nil })
        store.send(theme)
        try await settled(store)
        #expect(read(echo / "Themes" / theme.name + ".pth") == theme.bytes!)
        #expect(store.notice?.text == "\(theme.name) is on the Echo")
        store.addToEcho(.themes, URL(fileURLWithPath: Fixture.path("cover.jpg")))
        try await settled(store)
        #expect(store.panel == .problem("This is not a Podium theme, or it is damaged."))
        store.panel = nil

        let huge = folder.path / "huge.pst"
        write([1], to: huge)
        truncate(huge, 3 << 30)  // takes no room, but would not fit into the memory
        store.addToEcho(.startup, URL(fileURLWithPath: huge))
        try await settled(store)
        #expect(store.panel == .problem("This file is too big."))
    }
}

// MARK: themes

/// All themes of the gallery, read from the project and not from the app.
func themes() -> [Theme] {
    let project = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return try! Theme.load(project.appendingPathComponent("Resources/themes.json"))
}

@Suite struct ThemeTests {
    @Test func everyThemeIsComplete() throws {
        let all = themes()
        #expect(all.count > 100)
        #expect(Set(all.map(\.id)).count == all.count)
        #expect(all.contains { $0.name == Theme.standard })
        for theme in all {
            for role in Role.allCases {
                let rgb = try #require(theme.colors[role.rawValue], "\(theme.name) has no \(role.rawValue)")
                #expect(rgb.count == 3 && rgb.allSatisfy { 0...255 ~= $0 }, "\(theme.name): \(role.rawValue)")
            }
        }
    }

    @Test func fileGivesTheSameColors() throws {
        for theme in themes() {
            guard let bytes = theme.bytes else { continue }
            #expect(EchoDrive.isTheme(bytes), "\(theme.name) would be refused by the Echo")
            let again = try #require(Theme(file: bytes, name: theme.name))
            #expect(again.colors == theme.colors, "\(theme.name)")
            #expect(again.selection == theme.selection, "\(theme.name)")
        }
    }

    @Test func otherFilesAreNoThemes() {
        #expect(Theme(file: [], name: "x") == nil)
        #expect(Theme(file: [UInt8](repeating: 0, count: 48), name: "x") == nil)
        #expect(Theme(file: Fixture.bytes("cover.jpg"), name: "x") == nil)
    }
}

// MARK: waiting

/// Waits until something has happened, at most ten seconds.
@MainActor func wait(_ what: String, until isDone: () -> Bool) async throws {
    for _ in 0..<2000 {
        if isDone() { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw Refusal("Waited in vain: \(what)")
}

@MainActor func settled(_ store: Store) async throws { try await wait("the work ends") { !store.isBusy } }
