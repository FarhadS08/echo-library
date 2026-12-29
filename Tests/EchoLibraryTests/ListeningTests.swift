import Foundation
import Testing

@testable import EchoLibraryCore

/// Listening straight from the card: its songs are read, and nothing on it is ever changed.
@Suite(.serialized) struct ListeningTests {
    let folder = TemporaryFolder()
    var card: String { folder.path / "CARD" }
    var memory: String { folder.path / "memory" }

    private func fill(_ card: String) {
        try! FileSystem.makeFolder(card / ".echo")
        makeSong(card / "Rock/one.mp3", "One", "Alpha", album: "First")
        makeSong(card / "Rock/Live/two.flac", "Two", "Beta", album: "Second", from: "untagged.flac")
        makeSong(card / "Pop/Dört.m4a", "Dört", "Çelik", album: "Third", from: "untagged.m4a")
        makeSong(card / "four.mp3", "Four", "Alpha", album: "First")
    }

    private func songs(memory: String? = nil) throws -> [String: Song] {
        let content = try CardMusic.read(volumes: .only(card), memory: memory).content
        return Dictionary(uniqueKeysWithValues: content.songs.map { ($0.path.composed, $0) })
    }

    /// Every file and folder with its size and the time of its last change, hidden ones too.
    private func state(of folder: String) -> [String: String] {
        var all: [String: String] = [:]
        func visit(_ path: String) {
            for entry in try! FileSystem.entries(of: folder / path) {
                let info = FileSystem.info(folder / path / entry.name)!
                all[path / entry.name] = entry.isDirectory ? "folder" : "\(info.size) \(info.modified)"
                if entry.isDirectory { visit(path / entry.name) }
            }
        }
        visit("")
        return all
    }

    /// Puts other bytes into a file and leaves its size and the time of its last change as they were.
    private func spoil(_ file: String) {
        var before = stat()
        stat(file, &before)
        try! OpenFile(updating: file).write([UInt8](repeating: 60, count: Int(before.st_size)), at: 0)
        var times = [before.st_atimespec, before.st_mtimespec]
        #expect(utimensat(AT_FDCWD, file, &times, 0) == 0)
    }

    // MARK: reading

    @Test func everySongOfTheCardIsListed() throws {
        fill(card)
        write(Array(repeating: 60, count: 900), to: card / "Rock/broken.mp3")
        write([], to: card / "Rock/empty.mp3")
        write(Fixture.bytes("untagged.mp3"), to: card / "Rock/._one.mp3")  // macOS leaves such files on cards
        write(Fixture.bytes("untagged.mp3"), to: card / ".echo/inside.mp3")
        write(Fixture.bytes("untagged.mp3"), to: card / "System Volume Information/inside.mp3")
        write(Fixture.cover, to: card / "Rock/cover.jpg")
        let before = (state(of: card), content(of: card, hiddenToo: true))

        let (found, music) = try CardMusic.read(volumes: .only(card))
        #expect(found.path == card)
        #expect(music.root == card)
        #expect(music.songs.map(\.path.composed).sorted() == ["Pop/Dört.m4a", "Rock/Live/two.flac", "Rock/one.mp3", "four.mp3"])
        let song = try #require(music.songs.first { $0.path.composed == "Pop/Dört.m4a" })
        #expect([song.title, song.details.artist, song.details.album] == ["Dört", "Çelik", "Third"])
        #expect(song.id == song.path && song.file == card / song.path)
        #expect(music.songs.allSatisfy { $0.lock == CardMusic.lock && $0.size > 0 && FileSystem.exists($0.file) })
        #expect(music.skipped.map(\.path) == ["Rock/broken.mp3", "Rock/empty.mp3"])
        #expect(music.removed.isEmpty && !music.canUndo)
        #expect(music.connections.card == nil && music.connections.waiting == nil, "nothing offers to update this card")

        #expect(state(of: card) == before.0, "no file or folder is added, removed or touched")
        #expect(content(of: card, hiddenToo: true) == before.1, "not one byte on the card changes")
    }

    @Test func theEchosFavoritesAreTheStars() throws {
        fill(card)
        #expect(try CardMusic.read(volumes: .only(card)).content.connections.stars.isEmpty)
        let list = ["#EXTM3U", "../Rock/one.mp3", "../gone.mp3", "", "/Pop/Dört.m4a", "../Rock/one.mp3", "..\\Rock\\Live\\TWO.flac"]
        write(Array(list.joined(separator: "\r\n").utf8), to: card / "Playlists/Favorite Tracks.m3u")
        let before = content(of: card, hiddenToo: true)
        let stars = try CardMusic.read(volumes: .only(card)).content.connections.stars
        #expect(stars.map(\.composed) == ["Rock/one.mp3", "Pop/Dört.m4a", "Rock/Live/two.flac"])
        #expect(content(of: card, hiddenToo: true) == before)
    }

    /// A star given while listening goes into the Echo's own list, written the way the list already is, and nothing else changes.
    @Test(
        arguments: [
            (nil, ["../Rock/one.mp3", "../Pop/Dört.m4a"]),
            ("Playlists/Favorite Tracks.m3u", ["../four.mp3", "../Rock/one.mp3", "../Pop/Dört.m4a"]),
            ("Playlists/Favorite Tracks.m3u#/", ["/four.mp3", "/Rock/one.mp3", "/Pop/Dört.m4a"]),
            ("Favorite Tracks.m3u", ["four.mp3", "Rock/one.mp3", "Pop/Dört.m4a"]),
        ] as [(String?, [String])])
    func aStarGivenWhileListening(list: String?, lines: [String]) throws {
        fill(card)
        let place = list.map { String($0.split(separator: "#")[0]) } ?? "Playlists/Favorite Tracks.m3u"
        if let list { write(Array("#EXTM3U\r\n\(lines[0])\r\n".utf8), to: card / place) }
        let (found, music) = try CardMusic.read(volumes: .only(card))
        let had = list == nil ? [] : ["four.mp3"]
        #expect(music.connections.stars == had)
        let before = content(of: card, hiddenToo: true).filter { $0.key != place }

        // Stars for two songs, one of them twice, one that has a star already and one that is not on the card.
        let chosen = ["Rock/one.mp3", "Pop/Dört.m4a", "rock/ONE.mp3", "four.mp3", "nowhere.mp3"].filter { list != nil || $0 != "four.mp3" }
        let stars = try CardMusic.star(chosen, true, on: found, songs: music.songs, volumes: .only(card))
        #expect(stars.map(\.composed) == had + ["Rock/one.mp3", "Pop/Dört.m4a"])
        #expect(String(decoding: read(card / place), as: UTF8.self) == (["#EXTM3U"] + lines).joined(separator: "\n") + "\n")
        #expect(try CardMusic.read(volumes: .only(card)).content.connections.stars == stars, "the Echo reads the same")
        #expect(content(of: card, hiddenToo: true).filter { $0.key != place } == before, "only the list changed")

        // The same again changes nothing.
        let written = state(of: card)
        #expect(try CardMusic.star(chosen, true, on: found, songs: music.songs, volumes: .only(card)) == stars)
        #expect(state(of: card) == written)

        // Taking one away leaves the others.
        let left = try CardMusic.star(["ROCK/one.mp3"], false, on: found, songs: music.songs, volumes: .only(card))
        #expect(left.map(\.composed) == had + ["Pop/Dört.m4a"])
        #expect(content(of: card, hiddenToo: true).filter { $0.key != place } == before)
    }

    /// A drive from somebody else, where the folder of the list or the list itself is a link to a place on the Mac.
    @Test(arguments: [true, false]) func aListThatIsALinkIsNotFollowed(isFolder: Bool) throws {
        fill(card)
        let outside = folder.path / "outside"
        write(Array("secret\n".utf8), to: outside / "Favorite Tracks.m3u")
        write(Array("secret\n".utf8), to: outside / "private.txt")
        if isFolder {
            try FileManager.default.createSymbolicLink(atPath: card / "Playlists", withDestinationPath: outside)
        } else {
            try FileSystem.makeFolder(card / "Playlists")
            try FileManager.default.createSymbolicLink(
                atPath: card / "Playlists/Favorite Tracks.m3u", withDestinationPath: outside / "private.txt")
        }
        let before = (content(of: outside, hiddenToo: true), content(of: card, hiddenToo: true))
        let (found, music) = try CardMusic.read(volumes: .only(card))
        #expect(
            refusal { _ = try CardMusic.star(["four.mp3"], true, on: found, songs: music.songs, volumes: .only(card)) } == Favorites.linked)
        #expect(
            refusal { _ = try CardMusic.star(["four.mp3"], false, on: found, songs: music.songs, volumes: .only(card)) } == Favorites.linked
        )
        #expect(content(of: outside, hiddenToo: true) == before.0, "nothing outside the card is written")
        #expect(
            content(of: card, hiddenToo: true) == before.1
                && FileSystem.isLink(card / (isFolder ? "Playlists" : "Playlists/Favorite Tracks.m3u")))
    }

    @Test func aStarForACardThatIsGone() throws {
        fill(card)
        let (found, music) = try CardMusic.read(volumes: .only(card))
        let gone = Volumes(paths: { [] }, isConnected: { _ in false })
        #expect(
            refusal { _ = try CardMusic.star(["four.mp3"], true, on: found, songs: music.songs, volumes: gone) } == CardMusic.starUnplugged)
        #expect(!FileSystem.exists(card / "Playlists"))
    }

    @Test func aDriveTheEchoNeverUsedIsNoCard() throws {
        makeSong(card / "one.mp3", "One")
        #expect(Card.find(.only(card)) == nil)
        #expect(refusal { _ = try CardMusic.read(volumes: .only(card)) } == Card.notFound)

        // The Echo's own drive is not the card, even when the Echo left its hidden folder there.
        let own = folder.path / "ECHO"
        for place in [own / "Themes", own / ".echo", card / ".echo"] { try FileSystem.makeFolder(place) }
        #expect(Card.find(.only(own)) == nil)
        #expect(Card.find(.only(folder.folder("USB"), own, card))?.path == card)
        #expect(Card.find(.only()) == nil)
    }

    @Test func aCardThatIsPulledOutIsNotHalfACard() throws {
        fill(card)
        let card = card
        let gone = Volumes(paths: { [card] }, isConnected: { _ in false })
        #expect(refusal { _ = try CardMusic.read(volumes: gone, memory: memory) } == CardMusic.unplugged)
    }

    /// A card that disappears in the middle doesn't shorten what the Mac remembers about it.
    @Test func aPulledCardIsRememberedWhole() throws {
        fill(card)
        _ = try CardMusic.read(volumes: .only(card), memory: memory)
        let remembered = content(of: memory)
        #expect(remembered.count == 1)
        let card = card
        try FileSystem.remove(card / "four.mp3")  // as if the rest of the card could no longer be read
        let gone = Volumes(paths: { [card] }, isConnected: { _ in false })
        #expect(refusal { _ = try CardMusic.read(volumes: gone, memory: memory) } == CardMusic.unplugged)
        #expect(content(of: memory) == remembered)
    }

    /// FAT32 cards keep the time without a time zone. After a change to summer time all files seem an hour older, and are still the same.
    @Test func anotherTimeZoneIsNoOtherSong() throws {
        fill(card)
        let first = try songs(memory: memory)
        for path in first.values.map(\.path) {
            var before = stat()
            stat(card / path, &before)
            var times = [before.st_atimespec, before.st_mtimespec]
            times[1].tv_sec += 3600
            #expect(utimensat(AT_FDCWD, card / path, &times, 0) == 0)
        }
        spoil(card / "Rock/one.mp3")  // only the memory can still know its title
        #expect(try songs(memory: memory)["Rock/one.mp3"]?.title == "One")
        let remembered = content(of: memory)
        #expect(try songs(memory: memory)["Rock/one.mp3"]?.title == "One")
        #expect(content(of: memory) == remembered, "the memory follows the new time, so it is not written again")
    }

    @Test func readingCanBeGivenUp() throws {
        fill(card)
        let stop = StopSignal()
        stop.isSet = true
        #expect(throws: CancellationError.self) { try CardMusic.read(volumes: .only(card), memory: memory, stop: stop) }
        #expect(!FileSystem.exists(memory), "half a list is not remembered")
    }

    @Test func progressCountsUpToAllSongs() throws {
        fill(card)
        final class Steps: @unchecked Sendable { var all: [WorkProgress] = [] }
        let steps = Steps()
        _ = try CardMusic.read(volumes: .only(card)) { steps.all.append($0) }
        #expect(steps.all.first == WorkProgress(done: 0, total: 4, text: "Reading the card"))
        #expect(steps.all.allSatisfy { $0.total == 4 && $0.done < 4 })
    }

    // MARK: remembering

    @Test func unchangedSongsAreNotOpenedAgain() throws {
        fill(card)
        let first = try songs(memory: memory)
        #expect(names(memory).count == 1)

        // Only the memory can still know the title of this song.
        spoil(card / "Rock/one.mp3")
        #expect(try songs(memory: memory) == first)
        #expect(try songs()["Rock/one.mp3"] == nil, "without the memory the file is opened and found to be broken")

        // A file that changed is read again, and one that is gone is forgotten.
        makeSong(card / "Rock/one.mp3", "Another title", "Alpha", album: "First")
        try FileSystem.remove(card / "four.mp3")
        let third = try songs(memory: memory)
        #expect(third["Rock/one.mp3"]?.title == "Another title")
        #expect(third.keys.sorted() == ["Pop/Dört.m4a", "Rock/Live/two.flac", "Rock/one.mp3"])
        spoil(card / "Rock/one.mp3")
        #expect(try songs(memory: memory) == third)
    }

    @Test func aMemoryThatCantBeUsedDoesntMatter() throws {
        fill(card)
        let expected = try songs()
        let file = try #require(
            try { () -> String? in
                _ = try songs(memory: memory)
                return names(memory).first.map { memory / $0 }
            }())

        write(Array("not a list".utf8), to: file)
        #expect(try songs(memory: memory) == expected, "a damaged list is read again from the card")
        #expect(read(file).first == UInt8(ascii: "{"), "and written again")

        write(Array(#"{"version":99,"songs":{"four.mp3":{"size":1,"changed":1,"details":{}}}}"#.utf8), to: file)
        #expect(try songs(memory: memory) == expected, "a list from another version of the app is not trusted")

        write([1], to: folder.path / "file")
        #expect(try songs(memory: folder.path / "file/inside") == expected, "a place that can't be written is no problem")
        #expect(try songs(memory: "/dev/null/nowhere") == expected)
    }

    @Test func everyCardHasItsOwnMemory() throws {
        fill(card)
        _ = try songs(memory: memory)
        let other = folder.path / "OTHER"
        fill(other)
        makeSong(other / "Rock/one.mp3", "From the other card", "Alpha")
        let found = try CardMusic.read(volumes: .only(other), memory: memory).content.songs
        #expect(found.first { $0.path == "Rock/one.mp3" }?.title == "From the other card")
        #expect(names(memory).count == 2)
    }

    // MARK: real cards

    @Test(arguments: CardImage.Format.allCases) func realCardsAreReadAndLeftAlone(_ format: CardImage.Format) throws {
        let image = try CardImage(format)
        fill(image.mount)
        makeSong(image.mount / "Şarkılar/Gül ə 1.mp3", "Gül", "Əli")
        makeSong(image.mount / "ROCK/Upper.MP3", "Upper", "Alpha")
        let titles = { try CardMusic.read(volumes: image.volumes, memory: memory).content.songs.map(\.title).sorted() }
        let expected = ["Dört", "Four", "Gül", "One", "Two", "Upper"]
        #expect(try titles() == expected)
        #expect(Card.find(image.volumes)?.id.count == 36, "a real card is known by its own number")

        // A card with its little switch set to "lock" can only be read. That is all listening needs.
        image.detach()
        try image.attach(readOnly: true)
        #expect(try titles() == expected)
        #expect(try CardMusic.read(volumes: image.volumes).content.songs.allSatisfy { !read($0.file).isEmpty })
    }

    @Test func ejectingLetsTheCardGo() throws {
        let image = try CardImage(.exFAT)
        fill(image.mount)
        let card = try CardMusic.read(volumes: image.volumes).card
        let result = try CardMusic.eject(card, volumes: image.volumes)
        #expect(result.ejected == ["mount"] && result.isLast)
        #expect(!FileSystem.isMountPoint(image.mount))
        #expect(refusal { _ = try CardMusic.read(volumes: image.volumes) } == Card.notFound)
    }
}
