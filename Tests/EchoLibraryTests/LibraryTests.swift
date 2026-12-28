import Foundation
import Testing

@testable import EchoLibraryCore

@Suite struct LibraryTests {
    let folder = TemporaryFolder()
    var root: String { folder.path / "Music" }

    /// Somebody's folder: different depths, different ways to name files, several formats.
    private func makeLibrary() throws -> Library {
        makeSong(root / "Rock/Queen - One Vision.mp3", "One Vision", "Queen", album: "A Kind of Magic")
        makeSong(root / "Rock/Queen - Innuendo.mp3", "Innuendo", "Queen", album: "Innuendo")
        makeSong(root / "Rock/Live/1986/03 One Vision.flac", "One Vision", "Queen", album: "Live", from: "untagged.flac")
        makeSong(root / "Pop/untitled.m4a", from: "untagged.m4a")
        makeSong(root / "loose.mp3", "Loose", "Nobody")
        return try open()
    }
    private func open() throws -> Library {
        let library = try Library(root)
        try library.scan()
        return library
    }
    private func id(_ library: Library, _ path: String) throws -> String {
        try #require(library.songs.values.first { $0.path == path }, "\(path) is missing").id
    }
    private var files: [String] { names(root) }

    // MARK: reading

    @Test func readsAnyFolder() throws {
        let library = try makeLibrary()
        #expect(library.songs.count == 5)
        #expect(library.folders == ["Pop", "Rock", "Rock/Live", "Rock/Live/1986"])
        #expect(library.songs[try id(library, "loose.mp3")]?.folder == "")
        #expect(library.songs[try id(library, "Pop/untitled.m4a")]?.title == "untitled")
    }

    @Test func leavesOtherFilesAlone() throws {
        _ = try makeLibrary()
        write([1, 2, 3], to: root / "Rock/notes.txt")
        write(Fixture.cover, to: root / "Rock/cover.jpg")
        write([0, 5, 0x16, 7, 0], to: root / "Rock/._Queen - Innuendo.mp3")
        write(Fixture.bytes("untagged.mp3"), to: root / ".hidden/song.mp3")
        let library = try open()
        #expect(library.songs.count == 5)
        #expect(library.skipped.isEmpty)
        try library.remove(library.songs.values.filter { $0.folder == "Rock" }.map(\.id))
        #expect(files.contains("Rock/notes.txt"))
        #expect(files.contains("Rock/cover.jpg"))
    }

    @Test func filesThatCantBeReadAreListed() throws {
        _ = try makeLibrary()
        write([], to: root / "Rock/empty.mp3")
        write(Array("this is a web page".utf8), to: root / "Rock/page.flac")
        let library = try open()
        #expect(library.songs.count == 5)
        #expect(library.skipped.map(\.path) == ["Rock/empty.mp3", "Rock/page.flac"])
        #expect(library.skipped.allSatisfy { !$0.reason.isEmpty })
    }

    @Test func theSameRecordingCanBeThereTwice() throws {
        makeSong(root / "A/song.mp3", "Song", "A")
        try FileSystem.makeFolder(root / "B")
        write(read(root / "A/song.mp3"), to: root / "B/copy.mp3")
        let library = try open()
        let ids = library.songs.keys.sorted { $0.count < $1.count }
        #expect(ids.count == 2)
        #expect(ids[1] == ids[0] + "~2")
        try library.edit([ids[1]], Edit(title: "Other"))
        #expect(library.songs[ids[0]]?.title == "Song")
        #expect(library.songs[ids[1]]?.title == "Other")
    }

    /// Which copy is which must not depend on the order of their names, because stars and the card know them by their ids.
    @Test func copiesKeepTheirIds() throws {
        for place in ["A", "B", "C"] {
            try FileSystem.makeFolder(root / place)
            makeSong(root / "A/song.mp3", "Song", "A")
            if place != "A" { write(read(root / "A/song.mp3"), to: root / place / "song.mp3") }
        }
        var library = try open()
        let first = try id(library, "A/song.mp3")
        let second = try id(library, "B/song.mp3")
        #expect(second == first + "~2")
        try library.move([first], to: "Z")
        library = try open()
        #expect(library.songs[first]?.path == "Z/song.mp3")
        #expect(library.songs[second]?.path == "B/song.mp3")
        try library.remove([first])
        library = try open()
        #expect(library.songs[second]?.path == "B/song.mp3", "it is still the second one")
        try library.remove([second])
        #expect(try open().songs.values.map(\.id) == [first], "alone it needs no number")
        #expect(!FileSystem.exists(root / ".echo-library/copies.json") || read(root / ".echo-library/copies.json") == Array("{}".utf8))
    }

    @Test func soundsThatTheEchoDoesNotPlayAreListed() throws {
        write(Fixture.bytes("sound.wav"), to: root / "old.aiff")
        write([1], to: root / "A/book.AAX")
        let library = try open()
        #expect(library.songs.isEmpty)
        #expect(library.skipped.map(\.path) == ["A/book.AAX", "old.aiff"])
        #expect(library.skipped.allSatisfy { $0.reason == "the Echo doesn't play this kind of file" })
    }

    @Test func emptyFolderIsFine() throws {
        try FileSystem.makeFolder(root)
        let library = try open()
        #expect(library.songs.isEmpty)
        #expect(library.folders.isEmpty)
        #expect(!library.canUndo)
        #expect(refusal { try library.undo() } == "There is nothing to undo.")
        #expect(refusal { try library.remove([]) } != nil)
    }

    @Test func changesFromOtherProgramsAreSeen() throws {
        let library = try makeLibrary()
        try FileSystem.move(root / "Rock/Queen - Innuendo.mp3", to: root / "Rock/renamed.mp3")
        try FileSystem.remove(root / "loose.mp3")
        makeSong(root / "New/new.mp3", "New", "New")
        let gone = try id(library, "loose.mp3")
        let message = refusal { try library.edit([gone], Edit(title: "x")) }
        #expect(message?.contains("no longer where it was") == true)
        try library.scan()
        #expect(
            library.songs.values.map(\.path).sorted() == [
                "New/new.mp3", "Pop/untitled.m4a", "Rock/Live/1986/03 One Vision.flac", "Rock/Queen - One Vision.mp3", "Rock/renamed.mp3",
            ])
    }

    // MARK: editing

    @Test(arguments: [
        ("Queen - One Vision.mp3", "One Vision", "Queen", Edit(title: "Two Visions"), "Queen - Two Visions.mp3"),
        ("Queen - One Vision.mp3", "One Vision", "Queen", Edit(artist: "King"), "King - One Vision.mp3"),
        ("03 One Vision.mp3", "One Vision", "Queen", Edit(title: "New", artist: "King"), "03 New.mp3"),
        ("Queen - Queen.mp3", "Queen", "Queen", Edit(title: "King"), "Queen - King.mp3"),
        ("Queen - Queen.mp3", "Queen", "Queen", Edit(artist: "King"), "King - Queen.mp3"),
        ("track01.mp3", "One Vision", "Queen", Edit(title: "New"), "track01.mp3"),
        ("Oneness.mp3", "One", "Queen", Edit(title: "Two"), "Oneness.mp3"),
        ("AC_DC - T.N.T.mp3", "T.N.T.", "AC/DC", Edit(title: "Thunderstruck"), "AC_DC - Thunderstruck.mp3"),
        ("AC_DC - T.N.T.mp3", "T.N.T", "AC/DC", Edit(artist: "ACDC"), "ACDC - T.N.T.mp3"),
        ("A - What.mp3", "What?", "A", Edit(title: "Why? \"Because\""), "A - Why Because.mp3"),
        ("a - song.mp3", "Song", "A", Edit(title: "???"), "a -.mp3"),
        ("Song.mp3", "Song", "A", Edit(title: "???"), "Song.mp3"),
        ("A - Song.mp3", "Song", "A", Edit(album: "Album", year: "1999"), "A - Song.mp3"),
        ("Etc..mp3", "Etc", "A", Edit(album: "Album"), "Etc..mp3"),
        (" Song .mp3", "Song", "A", Edit(album: "Album"), " Song .mp3"),
        ("Queen Live - Queen.mp3", "Queen Live", "Queen", Edit(title: "Live", artist: "King"), "Live - King.mp3"),
        ("Beyonce\u{301} - Halo.mp3", "Halo", "Beyoncé", Edit(artist: "Rihanna"), "Rihanna - Halo.mp3"),
        ("A - Song.mp3", "Song", "A", Edit(title: "\u{301}abc"), "A - \u{301}abc.mp3"),
    ]) func fileNamesFollow(_ name: String, _ title: String, _ artist: String, _ edit: Edit, _ expected: String) {
        var old = Details()
        old.title = title
        old.artist = artist
        #expect(Names.renamed(name, from: old, to: edit) == expected)
    }

    @Test func editChangesOnlyTheChosenSongs() throws {
        let library = try makeLibrary()
        let before = content(of: root)
        let chosen = try id(library, "Rock/Queen - One Vision.mp3")
        #expect(try library.edit([chosen], Edit(title: "Bir Baxış", year: "1986", cover: Fixture.cover)) == 1)
        let song = try #require(library.songs[chosen])
        #expect(song.path == "Rock/Queen - Bir Baxış.mp3")
        #expect(song.title == "Bir Baxış")
        #expect(song.details.year == "1986")
        var after = content(of: root)
        after["Rock/Queen - Bir Baxış.mp3"] = nil
        #expect(after == before.filter { $0.key != "Rock/Queen - One Vision.mp3" })
        #expect(try open().songs[chosen]?.title == "Bir Baxış", "it is the same song after opening the folder again")
        try library.undo()
        #expect(files == before.keys.sorted())
        #expect(library.songs[chosen]?.title == "One Vision")
        #expect(library.songs[chosen]?.details.cover == nil)
    }

    @Test func nothingToChangeIsNotAChange() throws {
        let library = try makeLibrary()
        let before = content(of: root)
        let all = library.songs.values.filter { $0.details.artist == "Queen" }.map(\.id)
        #expect(try library.edit(all, Edit(artist: "Queen")) == 0)
        #expect(try library.move([id(library, "loose.mp3")], to: "") == 0)
        #expect(!library.canUndo)
        #expect(content(of: root) == before)
    }

    @Test func editManySongs() throws {
        let library = try makeLibrary()
        let all = library.songs.values.filter { $0.details.artist == "Queen" }.map(\.id)
        #expect(refusal { try library.edit(all, Edit(title: "Same")) } != nil)
        #expect(try library.edit(all, Edit(artist: "KRALIÇA", album: "Best")) == 3)
        #expect(files.contains("Rock/KRALIÇA - Innuendo.mp3"))
        #expect(files.contains("Rock/Live/1986/03 One Vision.flac"))
        try library.undo()
        #expect(library.songs.values.filter { $0.details.artist == "Queen" }.count == 3)
    }

    @Test func twoSongsNeverGetTheSameName() throws {
        let library = try makeLibrary()
        try library.edit([id(library, "Rock/Queen - Innuendo.mp3")], Edit(title: "ONE vision"))
        #expect(files.contains("Rock/Queen - ONE vision (2).mp3"))
        #expect(files.contains("Rock/Queen - One Vision.mp3"))
        try library.move([id(library, "Rock/Live/1986/03 One Vision.flac")], to: "Rock")
        #expect(files.count == 5)
    }

    @Test func onlyCapitalLettersChange() throws {
        let library = try makeLibrary()
        let song = try id(library, "Rock/Queen - Innuendo.mp3")
        try library.edit([song], Edit(title: "INNUENDO"))
        #expect(files.contains("Rock/Queen - INNUENDO.mp3"))
        #expect(files.count == 5)
        try library.undo()
        #expect(files.contains("Rock/Queen - Innuendo.mp3"))
    }

    @Test(arguments: [
        Edit(title: "  "), Edit(title: "🎵"), Edit(title: String(repeating: "ə", count: 61)), Edit(year: "94"), Edit(year: "3021"),
        Edit(year: "1994-1"), Edit(cover: Fixture.bytes("too-big.jpg")), Edit(cover: Fixture.bytes("cover.png")), Edit(cover: []),
    ])
    func badValuesAreRefused(_ edit: Edit) throws {
        let library = try makeLibrary()
        let before = content(of: root)
        let song = try id(library, "loose.mp3")
        #expect(refusal { try library.edit([song], edit) }?.hasPrefix("not a refusal") == false)
        #expect(content(of: root) == before)
        #expect(!library.canUndo)
    }

    @Test func textsAreTidied() throws {
        #expect(try Names.text(" A\u{301}  b\n\tc 🎵\u{200B}", for: "title") == "Á b c")
        #expect(try Array(Names.text("\u{1F3B5}\u{FE0E} \u{301}Love", for: "title").unicodeScalars) == Array("Love".unicodeScalars))
    }

    /// Programs that download songs cut long titles at 255 bytes.
    @Test func veryLongNamesCanBeEdited() throws {
        let name = String(repeating: "ə", count: 125) + ".mp3"
        makeSong(root / name, "Title", "A")
        let library = try open()
        #expect(try library.edit(Array(library.songs.keys), Edit(title: "Other", cover: Fixture.cover)) == 1)
        #expect(files == [name])
        makeSong(root / "A - Song.mp3", "Song", "A")
        try library.scan()
        try library.edit([id(library, "A - Song.mp3")], Edit(title: String(repeating: "ş", count: 60)))
        #expect(files.contains("A - \(String(repeating: "ş", count: 60)).mp3"))
    }

    /// The Echo groups songs by album and album artist, so an edit must not cut an album in two.
    @Test func albumArtistFollowsOnlyWithTheWholeAlbum() throws {
        func add(_ path: String, _ artist: String, album: String, band: String) throws {
            makeSong(root / path, path.fileName, artist, album: album, from: "v2.3.mp3")
            var edit = Edit()
            edit.albumArtist = band
            try Tags.edit(root / path, edit, with: SongWriter(root: root, notes: folder.path))
        }
        for i in 1...3 { try add("A/\(i).mp3", "Queen", album: "Jazz", band: "Queen") }
        try add("B/1.mp3", "Queen", album: "Hits", band: "Various Artists")
        try add("B/2.mp3", "Abba", album: "Hits", band: "Various Artists")
        try add("C/1.mp3", "Queen", album: "Guests", band: "Queen")
        try add("C/2.mp3", "Bowie", album: "Guests", band: "Queen")
        let library = try open()
        func bands(_ folder: String) -> [String] {
            library.songs.values.filter { $0.folder == folder }.sorted { $0.path < $1.path }.map(\.details.albumArtist)
        }
        try library.edit([id(library, "A/1.mp3")], Edit(artist: "Queen & Bowie"))
        #expect(bands("A") == ["Queen", "Queen", "Queen"])
        for folder in ["A", "B", "C"] {
            try library.edit(library.songs.values.filter { $0.folder == folder }.map(\.id), Edit(artist: "King"))
        }
        #expect(bands("A") == ["King", "King", "King"])
        #expect(bands("B") == ["Various Artists", "Various Artists"])
        #expect(bands("C") == ["King", "King"])
    }

    // MARK: moving

    @Test func moveKeepsTheSpellingOfFolders() throws {
        let library = try makeLibrary()
        try library.move([id(library, "loose.mp3")], to: "rock/ live ")
        #expect(files.contains("Rock/Live/loose.mp3"))
        try library.move(library.songs.values.filter { $0.path == "Pop/untitled.m4a" }.map(\.id), to: "New/Deep/Deeper")
        #expect(files.contains("New/Deep/Deeper/untitled.m4a"))
        #expect(!FileSystem.exists(root / "Pop"), "empty folders go away")
        try library.undo()
        try library.undo()
        #expect(files.contains("Pop/untitled.m4a"))
        #expect(files.contains("loose.mp3"))
        #expect(!FileSystem.exists(root / "New"))
    }

    @Test(arguments: ["a:b", "../outside", ".hidden", "x/..", "what?", "🎵", "Rock.band", "Best of.app", "$RECYCLE.BIN"])
    func badFoldersAreRefused(_ name: String) throws {
        let library = try makeLibrary()
        let song = try id(library, "loose.mp3")
        #expect(refusal { try library.move([song], to: name) } != nil)
        #expect(files.contains("loose.mp3"))
    }

    // MARK: removing

    @Test func removeAndPutBack() throws {
        let library = try makeLibrary()
        let before = content(of: root)
        let rock = library.songs.values.filter { $0.path.hasPrefix("Rock") }.map(\.id)
        #expect(try library.remove(rock) == 3)
        #expect(files == ["Pop/untitled.m4a", "loose.mp3"])
        #expect(library.removed.count == 3)
        #expect(!FileSystem.exists(root / "Rock"))
        let again = try open()
        #expect(Set(again.removed.keys) == Set(rock))
        #expect(again.removed.values.allSatisfy { $0.removed != nil })
        #expect(try again.restore(rock) == 3)
        #expect(content(of: root) == before)
        #expect(again.removed.isEmpty)
        #expect(names(root / ".echo-library/removed").isEmpty)
        try again.undo()
        #expect(again.removed.count == 3)
        try again.restore([rock[0]], to: "Back")
        #expect(files.contains { $0.hasPrefix("Back/") })
    }

    /// Even when the song in its place has the same sound.
    @Test func putBackWhenThePlaceIsTaken() throws {
        let library = try makeLibrary()
        let song = try id(library, "Rock/Queen - Innuendo.mp3")
        let copy = read(root / "Rock/Queen - Innuendo.mp3")
        try library.remove([song])
        write(copy, to: root / "Rock/Queen - Innuendo.mp3")
        try library.scan()
        #expect(library.songs[song] != nil)
        #expect(Array(library.removed.keys) == [song + "~2"])
        try library.restore([song + "~2"])
        #expect(files.contains("Rock/Queen - Innuendo (2).mp3"))
        #expect(files.contains("Rock/Queen - Innuendo.mp3"))
    }

    /// A file that is no song lies where the removed song was, for example a download that broke off.
    @Test func putBackWhenAnUnknownFileIsInThePlace() throws {
        let library = try makeLibrary()
        let song = try id(library, "loose.mp3")
        try library.remove([song])
        let broken = [UInt8](repeating: 60, count: 900)
        write(broken, to: root / "loose.mp3")
        try library.scan()
        #expect(library.songs.isEmpty == false && library.songs[song] == nil, "it can't be read, so it is no song")
        try library.restore([song])
        #expect(files.contains("loose (2).mp3"))
        #expect(read(root / "loose.mp3") == broken)
    }

    /// Two deletions within one second. Both keep the time of their removal, so that the newest ones are on top of the list.
    @Test func twoRemovalsInOneSecond() throws {
        let library = try makeLibrary()
        let songs = [try id(library, "loose.mp3"), try id(library, "Pop/untitled.m4a")]
        let longAgo = [timeval(tv_sec: 1_000_000_000, tv_usec: 0), timeval(tv_sec: 1_000_000_000, tv_usec: 0)]
        for path in ["loose.mp3", "Pop/untitled.m4a"] { utimes(root / path, longAgo) }
        try library.scan()
        var isSameSecond = false
        for _ in 0..<8 where !isSameSecond {
            try library.remove([songs[0]])
            try library.remove([songs[1]])
            let folders = try FileSystem.entries(of: root / ".echo-library/removed").map(\.name)
            isSameSecond = folders.contains { $0.contains("(2)") }
            if isSameSecond {
                for library in [library, try open()] {
                    for id in songs { #expect(abs(try #require(library.removed[id]?.removed).timeIntervalSinceNow) < 60, "\(folders)") }
                }
            } else {
                try library.restore(songs)
            }
        }
        #expect(isSameSecond)
    }

    /// Only what can't work any more is forgotten: the changes of the song that is in the Trash now.
    @Test func trashKeepsTheUndoOfOtherSongs() throws {
        let library = try makeLibrary()
        library.trash = { try FileSystem.remove($0) }
        let (loose, vision) = (try id(library, "loose.mp3"), try id(library, "Rock/Queen - One Vision.mp3"))
        try library.edit([vision], Edit(title: "Two Visions"))
        try library.edit([loose], Edit(title: "Tight"))
        try library.remove([loose])
        try library.throwAway([loose])
        #expect(library.canUndo)
        try library.undo()
        #expect(library.songs[vision]?.title == "One Vision")
        #expect(!library.canUndo, "the edit of the song in the Trash is gone with it")
    }

    /// Another program renamed the edited song. The words say what is the matter.
    @Test func undoSaysWhenTheSongIsGone() throws {
        let library = try makeLibrary()
        let vision = try id(library, "Rock/Queen - One Vision.mp3")
        try library.edit([vision], Edit(title: "Two Visions"))
        let file = try #require(library.songs[vision]).file
        try FileSystem.move(file, to: root / "Rock/elsewhere.mp3")
        #expect(refusal { try library.undo() } == "\(file.fileName) is no longer where it was, so this can't be undone.")
    }

    /// An undo that can never work doesn't stand in the way of the ones before it.
    @Test func undoGoesOnAfterOneThatCantWork() throws {
        let library = try makeLibrary()
        let (loose, vision) = (try id(library, "loose.mp3"), try id(library, "Rock/Queen - One Vision.mp3"))
        try library.move([loose], to: "Pop")
        try library.edit([vision], Edit(title: "Two Visions"))
        try FileSystem.remove(try #require(library.songs[vision]).file)
        #expect(refusal { try library.undo() }?.hasSuffix("so this can't be undone.") == true)
        #expect(library.canUndo)
        try library.undo()
        #expect(files.contains("loose.mp3"))
        #expect(!library.canUndo)
    }

    @Test func throwAwayUsesTheTrash() throws {
        let library = try makeLibrary()
        let song = try id(library, "loose.mp3")
        var trash: [String] = []
        library.trash = {
            trash.append($0)
            try FileSystem.remove($0)
        }
        try library.remove([song])
        try library.throwAway([song])
        #expect(trash.count == 1)
        #expect(library.removed.isEmpty)
        #expect(!library.canUndo)
        #expect(try open().removed.isEmpty)
    }

    /// The first song is gone already, so the message says it, and nothing pretends that it can be put back.
    @Test func trashThatStopsHalfway() throws {
        let library = try makeLibrary()
        let songs = try [id(library, "loose.mp3"), id(library, "Rock/Queen - Innuendo.mp3")]
        try library.remove(songs)
        var count = 0
        library.trash = {
            count += 1
            if count == 2 { throw FileError($0, EACCES) }
            try FileSystem.remove($0)
        }
        let message = refusal { try library.throwAway(songs) }
        #expect(message?.hasSuffix("could not be moved to the Trash. 1 of 2 songs are in the Trash already.") == true, "\(message ?? "")")
        #expect(library.removed.count == 1)
        #expect(!library.canUndo)
        #expect(try open().removed.count == 1)
    }

    // MARK: own rules

    @Test func rulesCanLockSongs() throws {
        makeSong(root / "Books/one.mp3", "One", "A")
        let library = try Library(root, rules: Locked())
        try library.scan()
        #expect(refusal { try library.remove(Array(library.songs.keys)) } == "Books stay as they are.")
        #expect(files == ["Books/one.mp3"])
    }

    private struct Locked: LibraryRules { func lock(for path: String, _ details: Details) -> String? { "Books stay as they are." } }
}
