import Foundation
import Testing

@testable import EchoLibraryCore

/// Power cuts, errors of the disk, full disks, locked files, and other programs that work in the same folder.
@Suite struct TroubleTests {
    let folder = TemporaryFolder()
    var root: String { folder.path / "Music" }
    var notes: String { root / ".echo-library" }

    private func open(_ root: String? = nil) throws -> Library {
        let library = try Library(root ?? self.root)
        try library.scan()
        return library
    }

    /// Names, details and sounds of all songs. The free room inside a tag may differ.
    private func state(_ library: Library) -> [String] {
        (library.songs.values.map { ($0, "") } + library.removed.values.map { ($0, "removed ") }).map { song, mark in
            let d = song.details
            let cover = d.cover?.read(from: song.file).map { Checksum.hex([UInt8]($0)) } ?? ""
            let sound = library.sound(of: song.file) ?? "?"
            return mark + [song.path, d.title, d.artist, d.albumArtist, d.album, d.year, cover, sound].joined(separator: "|")
        }.sorted()
    }

    private static let changes: [String: @Sendable (Library, [String]) throws -> Void] = [
        "cover and names": { try $0.edit($1, Edit(artist: "New", album: "Other", cover: Fixture.otherCover)) },
        "in place": { try $0.edit($1, Edit(album: "Other", year: "2001")) },
        "capital letters": { try $0.edit($1, Edit(artist: "ARTIST")) },
        "move": { try $0.move($1, to: "Else/Where") },
        "remove": { try $0.remove($1) },
        "restore": { library, _ in try library.restore(Array(library.removed.keys)) },
        "undo of an edit": { library, _ in _ = try library.undo() },
        "undo of a move": { library, _ in _ = try library.undo() },
    ]

    private func makeSongs() throws {
        for (i, fixture) in ["v2.3.mp3", "tagged.flac", "roomy.m4a", "untagged.mp3"].enumerated() {
            let ending = fixture.nameAndEnding.ending
            makeSong(root / "Album/\(i) Artist - Song \(i)" + ending, "Song \(i)", "Artist", album: "Album", from: fixture)
        }
    }

    /// Folders that a change has left behind.
    private func emptyFolders(_ root: String) -> [String] {
        let all = FileManager.default.subpaths(atPath: root) ?? []
        return all.filter { path in
            ![".echo-library", ".echo-library/removed"].contains(path) && FileSystem.isDirectory(root / path)
                && !all.contains { $0.hasPrefix(path + "/") }
        }
    }

    /// The trouble starts after 0, 1, 2, 3 ... changes on the disk, until the work is done before it can start. After a new start either
    /// everything has to be old or everything has to be new, and nothing may be left behind.
    @Test(arguments: changes.keys.sorted(), DiskTrouble.Kind.allCases)
    func everythingOrNothing(_ name: String, _ kind: DiskTrouble.Kind) throws {
        try makeSongs()
        let first = try open()
        if name == "restore" { try first.remove(Array(first.songs.keys)) }
        let template = folder.path / "Template"
        func prepare() throws -> (library: Library, ids: [String]) {
            try? FileManager.default.removeItem(atPath: template)
            try FileManager.default.copyItem(atPath: root, toPath: template)
            let library = try open(template)
            let ids = library.songs.keys.sorted()
            if name == "undo of an edit" { try library.edit(ids, Edit(artist: "New", cover: Fixture.otherCover)) }
            if name == "undo of a move" { try library.move(ids, to: "Else/Where") }
            return (library, ids)
        }
        let change = Self.changes[name]!
        var (library, ids) = try prepare()
        let old = state(library)
        try change(library, ids)
        let new = state(library)
        #expect(Set(old).isDisjoint(with: new))

        var isDone = false
        var after = 0
        while !isDone {
            try #require(after < 400)
            (library, ids) = try prepare()
            let trouble = DiskTrouble(kind, after: after)
            var error: Error?
            DiskTrouble.$current.withValue(trouble) {
                do { try change(library, ids) } catch let problem { error = problem }
            }
            isDone = !trouble.hasHappened
            let moment = "\(name), \(kind) after \(after): \(error?.localizedDescription ?? "no error")"
            let now = state(library)
            let again = try open(template)
            let found = state(again)
            #expect(found == old || found == new, "\(moment)")
            if isDone || error == nil { #expect(error == nil && now == new && found == new, "\(moment)") }
            if kind == .singleError, error != nil { #expect(found == old && now == old, "\(moment)") }
            let left = try FileSystem.entries(of: template / ".echo-library").map(\.name).filter { $0 != "log.txt" && $0 != "removed" }
            #expect(left == [], "\(moment)")
            if kind == .powerCut { #expect(emptyFolders(template) == [], "\(moment)") }
            #expect(again.skipped.isEmpty)
            after += 1
        }
    }

    // MARK: other programs

    /// Another recording with the same name. The sound of `makeSong` depends on the place.
    private func makeOther(_ place: String) throws -> [UInt8] {
        makeSong(folder.path / "other recording.mp3", "Different", "Else", album: "Different")
        try FileSystem.move(folder.path / "other recording.mp3", to: place)
        return read(place)
    }

    /// The undo is refused, because another recording has the old name now. Later the edited song is deleted, and the other one has to stay
    /// as it is.
    @Test func failedUndoIsForgotten() throws {
        makeSong(root / "Queen - One.mp3", "One", "Queen")
        let library = try open()
        try library.edit(Array(library.songs.keys), Edit(title: "Two"))
        let other = try makeOther(root / "Queen - One.mp3")
        #expect(throws: FileError.self) { try library.undo() }
        #expect(names(root) == ["Queen - One.mp3", "Queen - Two.mp3"])
        try FileSystem.remove(root / "Queen - Two.mp3")
        #expect(try open().songs.count == 1)
        #expect(read(root / "Queen - One.mp3") == other)
    }

    /// The journal is from yesterday, and since then another recording was saved under the old name.
    @Test func journalOnlyChangesTheRightSongs() throws {
        makeSong(root / "A/one.mp3", "One", "A")
        makeSong(root / "A/two.mp3", "Two", "A")
        var library = try open()
        let ids = library.songs.keys.sorted()
        stop(library, after: 5) { try $0.move(ids, to: "B") }  // three for the journal, one for the folder, and the first song
        let first = try #require(["one.mp3", "two.mp3"].first { !FileSystem.exists(root / "A/\($0)") })
        let other = try makeOther(root / "A/\(first)")
        library = try open()
        #expect(read(root / "A/\(first)") == other)
        #expect(library.songs.values.contains { $0.path == "A/\(first)" })
        #expect(!FileSystem.exists(notes / "change.json"))
    }
    private func stop(_ library: Library, after changes: Int, _ work: (Library) throws -> Void) {
        DiskTrouble.$current.withValue(DiskTrouble(.powerCut, after: changes)) { try? work(library) }
    }

    /// The app was stopped in the middle, and then one of the songs was locked. So the others get their old details and pictures back.
    @Test func interruptedChangeWithALockedSongIsTakenBack() throws {
        try makeSongs()
        var library = try open()
        let old = state(library)
        stop(library, after: 25) { try $0.edit($0.songs.keys.sorted(), Edit(album: "Other", cover: Fixture.otherCover)) }
        #expect(FileSystem.exists(notes / "change.json"))
        let last = root / "Album/3 Artist - Song 3.mp3"
        chflags(last, UInt32(UF_IMMUTABLE))
        library = try open()
        #expect(state(library) == old)
        chflags(last, 0)
        #expect(!FileSystem.exists(notes / "change.json"))
        try library.edit(Array(library.songs.keys), Edit(album: "Next"))
        #expect(library.songs.values.allSatisfy { $0.details.album == "Next" })
    }

    /// If it can't be taken back either, the songs are shown anyway, but nothing else is changed until that works.
    @Test func changeThatCantBeTakenBackIsTriedAgain() throws {
        for unlocks in [true, false] {
            try? FileManager.default.removeItem(atPath: root)
            try makeSongs()
            var library = try open()
            let old = state(library)
            let files = library.songs.values.map(\.file)
            stop(library, after: 25) { try $0.edit($0.songs.keys.sorted(), Edit(year: "2001", cover: Fixture.otherCover)) }
            for file in files { chflags(file, UInt32(UF_IMMUTABLE)) }
            library = try open()
            #expect(library.songs.count == 4)
            #expect(FileSystem.exists(notes / "change.json"))
            let ids = library.songs.keys.sorted()
            for _ in 1...2 {
                #expect(refusal { try library.move(ids, to: "Else") }?.contains("An earlier change has to be taken back first") == true)
            }
            if unlocks {
                for file in files { chflags(file, 0) }
                try library.move(ids, to: "Else")
                #expect(state(library).map { $0.replacing("Else/", with: "Album/") } == old)
            } else {  // after the third time the app gives up, so that the library isn't blocked forever
                #expect(throws: FileError.self) { try library.move(ids, to: "Else") }
                #expect(FileSystem.exists(notes / "change.json.old"))
                for file in files { chflags(file, 0) }
                try library.move(ids, to: "Else")
                #expect(library.songs.count == 4)
            }
        }
    }

    @Test func linksAreNotReplaced() throws {
        makeSong(root / "song.mp3", "Song", "A")
        try FileSystem.makeFolder(root / "B")
        #expect(symlink("/Volumes/Not Connected/song.mp3", root / "B/song.mp3") == 0)
        #expect(symlink(folder.folder("Outside"), root / "Link") == 0)
        let library = try open()
        #expect(library.skipped.map(\.path) == ["B/song.mp3", "Link"])
        #expect(library.skipped.allSatisfy { $0.reason == "this is a link, not a file" })
        let ids = Array(library.songs.keys)
        #expect(refusal { try library.move(ids, to: "link/Deep") }?.contains("is a link to another folder") == true)
        #expect(throws: FileError.self) { try library.move(ids, to: "B") }
        #expect(FileSystem.isLink(root / "B/song.mp3"))
        #expect(library.songs.values.map(\.path) == ["song.mp3"])
    }

    @Test func oneClosedFolderDoesNotCloseTheLibrary() throws {
        makeSong(root / "Open/song.mp3", "Song", "A")
        makeSong(root / "Closed/song.mp3", "Secret", "A")
        chmod(root / "Closed", 0)
        defer { chmod(root / "Closed", 0o755) }
        let library = try open()
        #expect(library.songs.values.map(\.path) == ["Open/song.mp3"])
        #expect(library.skipped.map(\.path) == ["Closed"])
        #expect(library.isUnsure("Closed/song.mp3"))
        #expect(!library.isUnsure("Closed 2/song.mp3"))
    }

    /// Where the drive was, there is an empty folder now.
    @Test func vanishedFolderIsNotMadeAgain() throws {
        makeSong(root / "song.mp3", "Song", "A")
        let library = try open()
        try FileSystem.move(root, to: folder.path / "Elsewhere")
        try FileSystem.makeFolder(root)
        #expect(refusal { try library.scan() }?.contains("Open it again") == true)
        #expect(refusal { try library.remove(Array(library.songs.keys)) }?.contains("Open it again") == true)
        #expect(try FileSystem.entries(of: root).isEmpty)
        #expect(library.songs.count == 1)
    }

    @Test func tooLittleRoomIsSeenBefore() throws {
        let card = try CardImage(.exFAT, megabytes: 40)
        let root = card.mount / "Music"
        for i in 1...3 { makeSong(root / "\(i).mp3", "\(i)", "A") }
        let library = try open(root)
        let free = try #require(FileSystem.space(root)).free
        write([UInt8](zeros: free - 60_000), to: card.mount / "big file")
        let before = content(of: root)
        #expect(refusal { try library.edit(Array(library.songs.keys), Edit(cover: Fixture.cover)) }?.contains("too full") == true)
        #expect(content(of: root) == before)
        #expect(!library.canUndo)
    }

    /// The same letter can be stored in several ways, and these disks only find a file by the right one.
    @Test(arguments: CardImage.Format.allCases) func unusualLettersInNames(_ format: CardImage.Format) throws {
        let card = try CardImage(format, megabytes: 60)
        let root = card.mount / "Music"
        // FAT disks list some Hindi and Bengali letters in a way in which they don't find them afterwards.
        let lost = format == .fat32 ? ["\u{95C} Hindi", "\u{9DF} Bengali"] : []
        let names = [
            "\u{2126} Ohm", "\u{212B}ngstrom", "\u{95C} Hindi", "\u{9DF} Bengali", "\u{FA19} Kami", "Beyonce\u{301}", "Beyonc\u{E9} 2",
        ]
        .filter { !lost.contains($0) }
        for name in names { makeSong(root / "A/\(name).mp3", name, "Artist") }
        for name in lost { makeSong(root / "Lost/\(name).mp3") }
        card.detach()
        try card.attach()
        let library = try open(root)
        #expect(library.skipped.map(\.path).sorted() == lost.map { "Lost/\($0).mp3" }.sorted())
        #expect(library.skipped.allSatisfy { $0.reason.contains("letters") })
        try #require(library.songs.count == names.count)
        try library.edit(Array(library.songs.keys), Edit(album: "Album", cover: Fixture.cover))
        try library.move(Array(library.songs.keys), to: "B")
        #expect(try FileSystem.entries(of: root).map(\.name).filter { !$0.hasPrefix(".") && $0 != "Lost" } == ["B"])
        card.detach()
        try card.attach()
        let again = try open(root)
        #expect(Set(again.songs.values.map(\.path)) == Set(names.map { "B/\($0).mp3" }))
        #expect(again.songs.values.allSatisfy { $0.details.album == "Album" })
        try again.remove(Array(again.songs.keys))
        try again.restore(Array(again.removed.keys))
        #expect(try open(root).songs.count == names.count)
    }
}
