import Foundation
import Testing

@testable import EchoLibraryCore

/// A library and a card. The card is an ordinary folder, or a real disk image formatted like a memory card.
private final class Desk {
    let folder = TemporaryFolder()
    let root: String
    let place: String
    let volumes: Volumes
    let image: CardImage?
    let library: Library
    let stop = StopSignal()
    var onProgress: (WorkProgress) -> Void = { _ in }

    init(_ format: CardImage.Format? = nil, megabytes: Int = 200, rules: LibraryRules = NoRules(), _ fill: (String) -> Void) throws {
        root = folder.folder("Music")
        image = try format.map { try CardImage($0, megabytes: megabytes) }
        place = image?.mount ?? folder.folder("SOMECARD")
        let place = place
        volumes =
            image?.volumes ?? Volumes(paths: { FileSystem.isDirectory(place) ? [place] : [] }, isConnected: { FileSystem.isDirectory($0) })
        try FileSystem.makeFolder(place / ".echo")
        fill(root)
        library = try Library(root, rules: rules)
        try library.scan()
    }

    var card: Card { get throws { try #require(Card.find(volumes, for: library), "no card") } }
    var update: CardUpdate { get throws { CardUpdate(library, try card, volumes, stop) { self.onProgress($0) } } }
    var favorites: Favorites { Favorites(library) }
    @discardableResult func apply(removeOthers: Bool = false) throws -> CardResult {
        try update.apply(removing: removeOthers ? Set(plan().others) : [])
    }
    func plan() throws -> CardPlan { try update.plan() }
    func notes() throws -> CardNotes { try #require(CardNotes.load(library, try card.id)) }
    func waiting() throws -> Int { try notes().waiting(library, stars: favorites.stars) }
    func pull() throws {
        var notes = CardNotes.load(library, try card.id) ?? CardNotes()
        try favorites.pull(from: try card, &notes)
        try notes.save(library, try card.id)
    }
    /// Lets a file on the card look as if somebody had written to it some hours later.
    func makeNewer(_ path: String, by seconds: Double = 10_000) {
        let time = FileSystem.info(place / path)!.modified + seconds
        let new = timeval(tv_sec: Int(time), tv_usec: 0)
        utimes(place / path, [new, new])
    }
    func id(_ path: String) -> String { library.songs.values.first { $0.path == path }!.id }
    var list: String { place / "Playlists/Favorite Tracks.m3u" }

    /// The one thing that counts in the end: the card has exactly the songs of the library, and nothing was left behind.
    func expectSameSongs(others: [String] = [], _ location: SourceLocation = #_sourceLocation) {
        let mine = Dictionary(
            uniqueKeysWithValues: content(of: root).filter { Tags.isSong($0.key) }.map { (Names.onCard($0.key), $0.value) })
        let there = content(of: place).filter { Tags.isSong($0.key) && !others.contains($0.key) }
        #expect(Set(there.keys) == Set(mine.keys), sourceLocation: location)
        #expect(there.filter { mine[$0.key] != $0.value }.keys.sorted() == [], "different content", sourceLocation: location)
        let system = [".Trashes/", ".fseventsd/", ".Spotlight-V100/"]  // macOS makes these a moment after a card is connected
        let junk = content(of: place, hiddenToo: true).filter { file in !system.contains(where: file.key.hasPrefix) }.filter {
            $0.key.fileName.hasPrefix("._") && $0.value.starts(with: [0, 5, 0x16, 7]) || $0.key.hasSuffix(".part")
        }
        #expect(junk.isEmpty, "\(junk.keys.sorted())", sourceLocation: location)
    }
}

private func album(_ root: String) {
    for i in 1...6 { makeSong(root / "Rock/Album/\(i) Şarkı.mp3", "Şarkı \(i)", "Teoman", album: "Album") }
    makeSong(root / "Pop/Queen - Innuendo.flac", "Innuendo", "Queen", from: "untagged.flac")
    makeSong(root / "Pop/Queen - One Vision.m4a", "One Vision", "Queen", from: "roomy.m4a")
    makeSong(root / "loose.mp3", "Loose", "Nobody")
}

@Suite struct CardTests {
    /// The normal life of a card, on both kinds of file systems that the Echo can read.
    @Test(arguments: CardImage.Format.allCases) func everydayUse(_ format: CardImage.Format) throws {
        let desk = try Desk(format, album)
        let first = try desk.plan()
        #expect(first.copy.count == 9)
        #expect(first.count == 9)
        #expect(first.bytes > 0)
        let result = try desk.apply()
        #expect(result.songs == 9)
        #expect(result.checked == 9)
        #expect(result.isDiskChecked)
        desk.expectSameSongs()
        #expect(try desk.plan().count == 0)
        #expect(try desk.waiting() == 0)

        try desk.library.edit([desk.id("Pop/Queen - One Vision.m4a")], Edit(artist: "KING"))  // fits into the free room of the file
        try desk.library.edit([desk.id("Rock/Album/1 Şarkı.mp3")], Edit(cover: Fixture.otherCover))  // makes the file larger
        try desk.library.move([desk.id("Rock/Album/2 Şarkı.mp3")], to: "New/Folder")
        try desk.library.remove([desk.id("Rock/Album/3 Şarkı.mp3")])
        #expect(try desk.waiting() == 4)
        let second = try desk.plan()
        #expect(second.move.count == 2)
        #expect(second.copy.count == 1)
        #expect(second.remove == ["Rock/Album/3 Şarkı.mp3"])
        #expect(second.others.isEmpty)
        try desk.apply()
        desk.expectSameSongs()

        for _ in 0..<2 { try desk.library.undo() }
        try desk.apply()
        desk.expectSameSongs()
        #expect(try desk.waiting() == 0)
    }

    /// A card that was filled by hand, before the app knew it. Songs that changed since then must not end up on it twice.
    @Test(arguments: [false, true]) func aFullCardThatIsNewForTheApp(_ isStopped: Bool) throws {
        let desk = try Desk(nil, album)
        for path in names(desk.root) {
            try FileSystem.makeFolder((desk.place / path).parentFolder)
            write(read(desk.root / path), to: desk.place / path)
        }
        #expect(try desk.plan().count == 0)
        let moved = ["Rock/Album/1 Şarkı.mp3", "Rock/Album/2 Şarkı.mp3", "Pop/Queen - One Vision.m4a"].map(desk.id)
        try desk.library.edit([moved[0]], Edit(cover: Fixture.otherCover))  // makes the file larger
        try desk.library.move(moved, to: "New")
        try desk.library.edit([desk.id("Pop/Queen - Innuendo.flac")], Edit(title: "The Show Must Go On", cover: Fixture.otherCover))
        #expect(try desk.plan().others.isEmpty)
        if isStopped {
            desk.onProgress = { if $0.text.hasPrefix("Copying") { desk.stop.isSet = true } }
            #expect(throws: Refusal.self) { try desk.apply() }
            desk.onProgress = { _ in }
            desk.stop.isSet = false
        }
        #expect(try desk.apply().others.isEmpty)
        desk.expectSameSongs()
    }

    /// Comparing a whole card takes a while, so the app remembers what it has compared, also when nothing was updated after that.
    @Test func aCardIsComparedOnlyOnce() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        try FileManager.default.removeItem(atPath: desk.library.notes / "cards")
        try desk.library.edit([desk.id("loose.mp3")], Edit(title: "Lost"))
        #expect(try desk.plan().count == 1)
        #expect(try desk.notes().compared.count == 8)
        #expect(try desk.notes().songs.isEmpty, "the card is not up to date")
        desk.onProgress = { #expect(!$0.text.hasPrefix("Comparing"), "a second time") }
        #expect(try desk.plan().count == 1)
        desk.onProgress = { _ in }
        try desk.apply()
        #expect(try desk.notes().compared.isEmpty)
        desk.expectSameSongs()
    }

    @Test(arguments: CardImage.Format.allCases) func onlyCapitalLettersChange(_ format: CardImage.Format) throws {
        let desk = try Desk(format, album)
        try desk.apply()
        // Name and size change.
        try desk.library.edit([desk.id("Pop/Queen - Innuendo.flac")], Edit(title: "INNUENDO", cover: Fixture.otherCover))
        try desk.library.edit([desk.id("Pop/Queen - One Vision.m4a")], Edit(title: "ONE Vision"))
        try FileSystem.move(desk.root / "Rock/Album", to: desk.root / "Rock/ALBUM")
        try FileSystem.move(desk.root / "Rock", to: desk.root / "ROCK")
        try desk.library.scan()
        try desk.apply()
        desk.expectSameSongs()
        #expect(names(desk.place).contains("ROCK/ALBUM/1 Şarkı.mp3"))
        #expect(names(desk.place).contains("Pop/Queen - INNUENDO.flac"))
        #expect(try desk.plan().count == 0)
    }

    /// For FAT32 on a Mac, "ş" and "Ş" are different letters. For exFAT they are the same, but "ß" and "ss" are not.
    @Test(arguments: CardImage.Format.allCases) func similarNames(_ format: CardImage.Format) throws {
        let desk = try Desk(format) { root in
            makeSong(root / "şarkılar/şarkı.mp3", "şarkı", "A")
            makeSong(root / "Straße.mp3", "Straße", "B")
            makeSong(root / "Hello.mp3", "Hello", "C")
            makeSong(root / "Bye.mp3", "Bye", "D")
            makeSong(root / "x.mp3", "x", "E")
            makeSong(root / "y.mp3", "y", "F")
            makeSong(root / "z.mp3", "z", "G")
        }
        makeSong(desk.place / "ğ.mp3", "Another", "Somebody")
        try desk.apply()
        try desk.library.edit([desk.id("şarkılar/şarkı.mp3")], Edit(title: "Şarkı", cover: Fixture.otherCover))
        try FileSystem.move(desk.root / "şarkılar", to: desk.root / "Şarkılar")
        try desk.library.edit([desk.id("Straße.mp3")], Edit(title: "Strasse", cover: Fixture.otherCover))
        try desk.library.remove([desk.id("Hello.mp3")])
        try desk.library.edit([desk.id("Bye.mp3")], Edit(title: "hello"))
        // Three songs change places, and their capital letters.
        for (from, to) in [("x", "1"), ("y", "2"), ("z", "3"), ("1", "Y"), ("2", "Z"), ("3", "X")] {
            try FileSystem.move(desk.root / from + ".mp3", to: desk.root / to + ".mp3")
        }
        try desk.library.scan()
        try desk.library.edit([desk.id("Y.mp3")], Edit(title: "Ğ"))  // the file is still called Y.mp3
        try FileSystem.move(desk.root / "Y.mp3", to: desk.root / "Ğ.mp3")
        try desk.library.scan()
        #expect(try desk.apply().others == ["ğ.mp3"])
        let there = content(of: desk.place).filter { Tags.isSong($0.key) }
        #expect(there.keys.sorted() == ["Strasse.mp3", "X.mp3", "Z.mp3", "hello.mp3", "Ğ (2).mp3", "ğ.mp3", "Şarkılar/Şarkı.mp3"].sorted())
        #expect(there["Ğ (2).mp3"] == read(desk.root / "Ğ.mp3"))
        for name in ["Strasse.mp3", "X.mp3", "Z.mp3", "hello.mp3", "Şarkılar/Şarkı.mp3"] { #expect(there[name] == read(desk.root / name)) }
        #expect(try desk.waiting() == 0)
    }

    /// Files and folders that have the names of folders and files that are needed.
    @Test(arguments: CardImage.Format.allCases) func somethingIsInTheWay(_ format: CardImage.Format) throws {
        let desk = try Desk(format) { root in
            makeSong(root / "Live.mp3/One.mp3", "One", "A")
            makeSong(root / "Two.mp3", "Two", "A")
            makeSong(root / "loose.mp3", "Loose", "A")
            makeSong(root / "Rock/Three.mp3", "Three", "A")
        }
        // The app's own files change from a folder to a song and back.
        try desk.apply(removeOthers: true)
        try desk.library.remove([desk.id("Live.mp3/One.mp3")])
        try FileSystem.move(desk.root / "Two.mp3", to: desk.root / "Live.mp3")
        try desk.library.scan()
        try desk.apply()
        desk.expectSameSongs()
        try FileSystem.move(desk.root / "Live.mp3", to: desk.root / "x")
        try FileSystem.move(desk.root / "x", to: desk.root / "Live.mp3/Two.mp3")
        try desk.library.scan()
        try desk.apply()
        desk.expectSameSongs()

        // Those of the person stay.
        try FileSystem.remove(desk.place / "loose.mp3")
        try FileSystem.makeFolder(desk.place / "loose.mp3")
        write([1], to: desk.place / "loose.mp3/photo.png")
        try desk.apply()
        #expect(read(desk.place / "loose (2).mp3") == read(desk.root / "loose.mp3"))
        #expect(read(desk.place / "loose.mp3/photo.png") == [1])
        #expect(try desk.waiting() == 0)
        try FileSystem.remove(desk.place / "Rock/Three.mp3")
        try FileSystem.remove(desk.place / "Rock")
        write([1], to: desk.place / "Rock")
        #expect(refusal { try desk.apply() }?.contains("a file called “Rock”") == true)
        try FileSystem.remove(desk.place / "Rock")
        try desk.apply()
        #expect(FileSystem.exists(desk.place / "Rock/Three.mp3"))
    }

    @Test(arguments: CardImage.Format.allCases) func veryLongNames(_ format: CardImage.Format) throws {
        let desk = try Desk(format) { root in
            for (letter, length) in zip("abc", [251, 253, 255]) { makeSong(root / String(repeating: letter, count: length - 4) + ".mp3") }
            makeSong(root / "z.mp3")
        }
        try desk.apply()
        desk.expectSameSongs()
    }

    @Test(arguments: CardImage.Format.allCases) func namesThatCardsDontAllow(_ format: CardImage.Format) throws {
        let desk = try Desk(format) { root in
            makeSong(root / "AC:DC?/What? \"Why\".mp3", "What?", "AC/DC")
            makeSong(root / "AC:DC?/ends with dots....mp3", "Dots", "AC/DC")
            makeSong(root / "a_.mp3", "One", "A")
            makeSong(root / "a?.mp3", "Two", "A")
            makeSong(root / "Cafe\u{301}.mp3", "Accent", "A")
            makeSong(root / "Folder./x.mp3", "X", "A")
        }
        try desk.apply()
        #expect(
            names(desk.place)
                == ["AC_DC_/What_ _Why_.mp3", "AC_DC_/ends with dots....mp3", "Café.mp3", "Folder/x.mp3", "a_ (2).mp3", "a_.mp3"].sorted())
        #expect(try desk.plan().count == 0)
        #expect(try desk.waiting() == 0)
    }

    // MARK: songs the library doesn't know

    @Test func ownSongsOnTheCardStay() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        makeSong(desk.place / "Car trip/mine.mp3", "Mine", "Me")
        try FileSystem.makeFolder(desk.place / "Car trip")
        write(read(desk.root / "loose.mp3"), to: desk.place / "Car trip/loose.mp3")  // a copy of a song of the library
        let own = ["Car trip/loose.mp3", "Car trip/mine.mp3"]
        let result = try desk.apply()
        #expect(result.others == own)
        desk.expectSameSongs(others: own)
        try desk.library.edit([desk.id("loose.mp3")], Edit(title: "Changed"))
        try desk.apply()
        desk.expectSameSongs(others: own)
        try desk.library.remove(desk.library.songs.values.filter { $0.title == "Changed" }.map(\.id))
        try desk.apply()
        desk.expectSameSongs(others: own)
        try desk.apply(removeOthers: true)
        desk.expectSameSongs()
        #expect(!FileSystem.exists(desk.place / "Car trip"))
    }

    /// The first update of a card that already has the same songs in another order: they are moved, not copied a second time.
    @Test func aCardWithTheSameSongsInAnotherOrder() throws {
        let desk = try Desk(nil, album)
        for (number, song) in names(desk.root).enumerated() {
            write(read(desk.root / song), to: desk.place / "old/\(number)" + song.fileName.nameAndEnding.ending)
        }
        let plan = try desk.plan()
        #expect(plan.move.count == 9)
        #expect(plan.bytes == 0)
        #expect(plan.others.isEmpty)
        try desk.apply()
        desk.expectSameSongs()
        #expect(!FileSystem.exists(desk.place / "old"))
    }

    /// The first update of a card with other versions of the same songs. The same sound with other details is replaced, and the plan says so.
    /// Another recording is another song and stays.
    @Test func aCardWithOtherVersionsOfTheSongs() throws {
        let desk = try Desk(nil, album)
        write(read(desk.root / "loose.mp3"), to: desk.place / "old/loose.mp3")
        makeSong(desk.place / "old/Loose (Live).mp3", "Loose", "Nobody")
        makeSong(desk.root / "loose.mp3", "Loose", "Nobody", album: "New album")
        try desk.library.scan()
        #expect(try desk.plan().remove == ["old/loose.mp3"])
        #expect(try desk.apply().others == ["old/Loose (Live).mp3"])
        desk.expectSameSongs(others: ["old/Loose (Live).mp3"])
    }

    @Test func otherFilesOnTheCardAreNeverTouched() throws {
        let desk = try Desk(nil, album)
        write([1, 2, 3], to: desk.place / "photo.png")
        write([4], to: desk.place / ".echo/library.db")
        write([5], to: desk.place / "Rock/Album/notes.txt")
        write([9, 9], to: desk.place / "._mine")
        write([7], to: desk.place / "Rock/Album/new.mp3.part")  // the unfinished copy of another program
        try desk.apply(removeOthers: true)
        try desk.library.remove(desk.library.songs.values.filter { $0.path != "loose.mp3" }.map(\.id))
        try desk.apply(removeOthers: true)
        let others = ["._mine", ".echo/library.db", "Rock/Album/new.mp3.part", "Rock/Album/notes.txt", "photo.png"]
        #expect(content(of: desk.place, hiddenToo: true).keys.sorted() == (others + ["loose.mp3"]).sorted())
    }

    /// The person has put a song on the card that has the same name as another song of the library.
    @Test func anOwnSongWithTheSameNameStays() throws {
        let desk = try Desk(nil, album)
        makeSong(desk.place / "Pop/other.mp3", "Something else", "Somebody")
        try FileSystem.move(desk.place / "Pop/other.mp3", to: desk.place / "LOOSE.mp3")
        let own = read(desk.place / "LOOSE.mp3")
        let song = desk.id("loose.mp3")
        try desk.favorites.set([song], true)
        #expect(try desk.plan().others == ["LOOSE.mp3"])
        #expect(try desk.plan().replace.isEmpty)
        for _ in 1...2 {
            try desk.apply()
            #expect(read(desk.place / "LOOSE.mp3") == own)
            #expect(read(desk.place / "loose (2).mp3") == read(desk.root / "loose.mp3"))
            #expect(String(decoding: read(desk.list), as: UTF8.self) == "#EXTM3U\n../loose (2).mp3\n")
            #expect(try desk.waiting() == 0)
            try desk.pull()
            #expect(desk.favorites.stars == [song])
        }
        // It keeps its place when the song of the library is changed, too.
        try desk.library.edit([song], Edit(album: "Another", cover: Fixture.otherCover))
        try desk.apply()
        #expect(read(desk.place / "LOOSE.mp3") == own)
        // When it is gone, the song gets its real name.
        try FileSystem.remove(desk.place / "LOOSE.mp3")
        #expect(try desk.plan().move.count == 1)
        try desk.apply()
        desk.expectSameSongs()
    }

    @Test func ownSongsWithTheSameNameCanBeReplaced() throws {
        let desk = try Desk(nil, album)
        write(read(Fixture.path("v2.3.mp3")), to: desk.place / "loose.mp3")
        #expect(try desk.plan().others == ["loose.mp3"])
        try desk.apply(removeOthers: true)
        desk.expectSameSongs()
        #expect(try desk.plan().count == 0)
    }

    /// Another version of the same song is replaced, and the plan says which one.
    @Test func otherVersionsWithTheSameNameAreReplaced() throws {
        let desk = try Desk(nil, album)
        makeSong(desk.place / "other.mp3", "loose", "NOBODY")
        try FileSystem.move(desk.place / "other.mp3", to: desk.place / "loose.mp3")
        write([1, 2, 3], to: desk.place / "Pop/Queen - Innuendo.flac")  // half a copy
        let plan = try desk.plan()
        #expect(plan.replace == ["Pop/Queen - Innuendo.flac", "loose.mp3"])
        #expect(plan.others.isEmpty)
        try desk.apply()
        desk.expectSameSongs()
    }

    /// The person puts a better version of a song over the one of the app. It is theirs from then on.
    @Test func aBetterVersionStays() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        let better = desk.folder.path / "better.mp3"
        makeSong(better, "Loose", "Nobody", album: "Remastered")
        write(read(better), to: desk.place / "loose.mp3")
        try desk.library.move([desk.id("loose.mp3")], to: "Pop")
        let plan = try desk.plan()
        #expect(plan.remove.isEmpty)
        #expect(plan.others == ["loose.mp3"])
        try desk.apply()
        #expect(read(desk.place / "loose.mp3") == read(better))
        desk.expectSameSongs(others: ["loose.mp3"])
    }

    /// Finder keeps remarks and colors of files on a card in files that start with "._". Only those of the app's songs are in the way.
    @Test(arguments: CardImage.Format.allCases) func remarksOfOtherFilesStay(_ format: CardImage.Format) throws {
        let desk = try Desk(format, album)
        try desk.apply()
        makeSong(desk.place / "Mine/mine.mp3", "Mine", "Me")
        for name in ["photo.jpg", "gone.mp3"] { write([1], to: desk.place / name) }
        for name in ["Mine/mine.mp3", "photo.jpg", "loose.mp3", "Rock", "gone.mp3"] {
            #expect(setxattr(desk.place / name, "com.apple.metadata:kMDItemFinderComment", "x", 1, 0, 0) == 0)
        }
        unlink(desk.place / "gone.mp3")
        write([0, 5, 0x16, 7, 1], to: desk.place / "._gone.mp3")
        #expect(FileSystem.exists(desk.place / "._loose.mp3"))
        try desk.apply()
        let left = content(of: desk.place, hiddenToo: true).keys.filter { $0.fileName.hasPrefix("._") }
        #expect(left.sorted() == ["._Rock", "._photo.jpg", "Mine/._mine.mp3"])
    }

    // MARK: finding out what is different

    /// A card is only read once. After that the app trusts its notes, as long as nobody else has changed a file.
    @Test func whatIsComparedAgain() throws {
        let desk = try Desk(nil, album)
        for path in names(desk.root) { write(read(desk.root / path), to: desk.place / path) }
        var compared = 0
        desk.onProgress = { if $0.text.hasPrefix("Comparing") { compared += 1 } }
        #expect(try desk.plan().sampled == 9)
        #expect(compared == 9)
        #expect(try desk.apply().sampled == 9)
        #expect(compared == 9, "not a second time")
        #expect(try desk.update.compareAll().different.isEmpty)
        #expect(try desk.plan().sampled == 0, "now every byte is compared")

        // After a journey the times of all files on a FAT32 card seem to be different.
        compared = 0
        for path in names(desk.place) where Tags.isSong(path) { desk.makeNewer(path, by: -5.5 * 3600 + 1) }
        #expect(try desk.plan().count == 0)
        #expect(compared == 0)

        // Somebody has written to one of them, but it is still the same song.
        desk.makeNewer("loose.mp3")
        #expect(try desk.plan().count == 0)
        #expect(compared == 1)
    }

    /// The size stays the same, and the change is not in the parts that are compared on a new card.
    @Test func smallChangesAreFound() throws {
        let desk = try Desk(nil) { root in
            for i in 1...3 {
                makeSong(root / "\(i).wav", from: "sound.wav")
                var bytes = read(root / "\(i).wav")
                bytes.removeLast(bytes.count - 44)  // the sound becomes longer
                bytes += (0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* i &+ $0 >> 8) }
                write(bytes, to: root / "\(i).wav")
            }
        }
        try desk.apply()
        func change(_ path: String) {
            var bytes = read(path)
            bytes[300_000] ^= 1
            write(bytes, to: path)
        }
        change(desk.root / "1.wav")
        change(desk.place / "2.wav")
        desk.makeNewer("2.wav")
        try desk.library.scan()
        #expect(try Set(desk.plan().copy.map { desk.library.songs[$0]!.path }) == ["1.wav", "2.wav"])
        try desk.apply()
        desk.expectSameSongs()
    }

    /// Two Macs with the same music use the same card.
    @Test func twoMacsWithOneCard() throws {
        let desk = try Desk(nil, album)
        let other = desk.folder.folder("Other Mac")
        for path in names(desk.root) { write(read(desk.root / path), to: other / path) }
        let second = try Library(other, rules: NoRules())
        try second.scan()
        try desk.apply()
        let song = try #require(second.songs.values.first { $0.path == "loose.mp3" })
        try second.edit([song.id], Edit(album: "Other"))
        _ = try CardUpdate(second, desk.card, desk.volumes, StopSignal()) { _ in }.apply()
        #expect(read(desk.place / "loose.mp3") == read(other / "loose.mp3"))
        desk.makeNewer("loose.mp3")
        try desk.apply()
        desk.expectSameSongs()
    }

    /// A copy of a card has the same number as the first one, so the app can't tell them apart.
    @Test func aCardThatWasCopied() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        let old = read(desk.place / "loose.mp3")
        try desk.library.edit([desk.id("loose.mp3")], Edit(album: "New"))
        try desk.apply()
        write(old, to: desk.place / "loose.mp3")  // now the second card is connected
        desk.makeNewer("loose.mp3", by: -10_000)
        #expect(try desk.plan().count == 1)
        try desk.apply()
        desk.expectSameSongs()
    }

    // MARK: songs of the library that can't be read

    @Test func unreadableSongsStayOnTheCard() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        let before = content(of: desk.place)
        utimes(desk.root / "loose.mp3", nil)  // files that didn't change are not opened again
        chmod(desk.root / "loose.mp3", 0)
        chmod(desk.root / "Rock/Album", 0)
        try desk.library.scan()
        #expect(desk.library.songs.count == 2)
        #expect(try desk.waiting() == 0)
        #expect(try desk.plan().count == 0)
        #expect(try desk.plan().others.isEmpty)
        #expect(try desk.apply(removeOthers: true).others.isEmpty)
        #expect(content(of: desk.place) == before)
        #expect(try desk.update.compareAll().others.isEmpty)
        chmod(desk.root / "Rock/Album", 0o755)
        chmod(desk.root / "loose.mp3", 0o644)
        try desk.library.scan()
        #expect(try desk.plan().count == 0)
        try desk.library.remove([desk.id("loose.mp3")])
        #expect(try desk.waiting() == 1)
        #expect(try desk.plan().remove == ["loose.mp3"])
    }

    /// The music folder is empty all of a sudden. Whatever the reason is, the card must not be emptied as well.
    @Test func anEmptyLibraryNeverEmptiesTheCard() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        for path in names(desk.root) { try FileSystem.remove(desk.root / path) }
        try desk.library.scan()
        #expect(refusal { _ = try desk.plan() }?.contains("no songs") == true)
        #expect(refusal { try desk.apply(removeOthers: true) }?.contains("no songs") == true)
        #expect(names(desk.place).count == 9)
    }

    /// The drive with the music is gone, and there is an empty folder in its place.
    @Test func notesAreNotWrittenIntoAnotherFolder() throws {
        let desk = try Desk(nil, album)
        try FileSystem.move(desk.root, to: desk.folder.path / "gone")
        try FileSystem.makeFolder(desk.root)
        #expect(refusal { _ = try desk.plan() } != nil)
        #expect(try FileSystem.entries(of: desk.root).isEmpty)
    }

    // MARK: finding the card

    @Test func theNameOfTheCardDoesntMatter() throws {
        let desk = try Desk(nil, album)
        let backup = desk.folder.folder("Backup")
        let echo = desk.folder.folder("ECHO")
        for song in names(desk.root) {
            try FileSystem.makeFolder((backup / song).parentFolder)
            write([1], to: backup / song)
        }
        try FileSystem.makeFolder(echo / ".echo")
        try FileSystem.makeFolder(echo / "Themes")
        let all = [backup, echo, desk.folder.path, desk.place]
        let volumes = Volumes(paths: { all }, isConnected: { _ in true })
        #expect(
            Card.find(volumes, for: desk.library)?.path == desk.place,
            "not a backup, not the Echo's own drive, not the drive with the library")
        try FileSystem.remove(desk.place / ".echo")
        #expect(Card.find(volumes, for: desk.library) == nil)
    }

    /// Somebody has given the card the name of the Echo's own drive.
    @Test func aCardCalledEcho() throws {
        let desk = try Desk(nil, album)
        let card = desk.folder.folder("ECHO 1")
        let volumes = Volumes.only(card)
        #expect(EchoDrive.find(volumes) != nil)
        #expect(Card.find(volumes, for: desk.library) == nil)
        try FileSystem.makeFolder(card / ".echo")
        #expect(EchoDrive.find(volumes) == nil)
        #expect(Card.find(volumes, for: desk.library)?.path == card)
    }

    @Test func everyCardHasItsOwnNotes() throws {
        let desk = try Desk(nil, album)
        let other = desk.folder.folder("OTHER")
        try desk.apply()
        try FileSystem.makeFolder(other / ".echo")
        let volumes = Volumes.only(other)
        let card = try #require(Card.find(volumes, for: desk.library))
        #expect(CardNotes.load(desk.library, card.id) == nil)
        let update = CardUpdate(desk.library, card, volumes, StopSignal()) { _ in }
        #expect(try update.plan().copy.count == 9)
        _ = try update.apply()
        #expect(names(other).filter(Tags.isSong) == names(desk.root))
    }

    // MARK: when something goes wrong

    /// Pulls the card out at many different moments. After connecting it again one update has to be enough.
    @Test(arguments: CardImage.Format.allCases, [1, 3, 6, 9, 13, 18, 24]) func cardIsPulledOut(_ format: CardImage.Format, _ moment: Int)
        throws
    {
        let desk = try Desk(format, album)
        try desk.apply()
        try desk.library.edit(
            desk.library.songs.values.filter { $0.folder == "Rock/Album" }.map(\.id), Edit(artist: "Someone", cover: Fixture.otherCover))
        try desk.library.move([desk.id("loose.mp3")], to: "Pop")
        try desk.library.remove([desk.id("Pop/Queen - Innuendo.flac")])
        try desk.favorites.set([desk.id("Pop/loose.mp3")], true)
        var steps = 0
        desk.onProgress = { _ in
            steps += 1
            if steps == moment { desk.image!.detach() }
        }
        let message = refusal { try desk.apply() }
        desk.onProgress = { _ in }
        if steps >= moment {
            #expect(message?.contains("no longer connected") == true, "\(message ?? "no message")")
            #expect(!FileSystem.exists(desk.place / "Rock"), "nothing may be written into the empty folder where the card was")
            try desk.image!.attach()
        }
        try desk.apply()
        desk.expectSameSongs()
        #expect(try desk.plan().count == 0)
        #expect(desk.favorites.stars.count == 1)
    }

    @Test(arguments: [1, 2, 4, 7, 10]) func stopLeavesNothingBehind(_ moment: Int) throws {
        let desk = try Desk(nil, album)
        var steps = 0
        desk.onProgress = { _ in
            steps += 1
            if steps == moment { desk.stop.isSet = true }
        }
        #expect(refusal { try desk.apply() }?.hasPrefix("Stopped.") == true)
        let half = content(of: desk.place)
        #expect(half.allSatisfy { read(desk.root / $0.key) == $0.value }, "no half song")
        #expect(emptyFolders(desk.place).isEmpty)
        desk.stop.isSet = false
        try desk.apply()
        desk.expectSameSongs()
    }
    private func emptyFolders(_ folder: String) -> [String] {
        try! FileSystem.entries(of: folder).filter { $0.isDirectory && !$0.name.hasPrefix(".") }.flatMap { entry -> [String] in
            let path = folder / entry.name
            return try! FileSystem.entries(of: path).isEmpty ? [path] : emptyFolders(path)
        }
    }

    @Test func fullCard() throws {
        let desk = try Desk(.exFAT, megabytes: 200) { root in
            for i in 1...3 {
                makeSong(root / "\(i).wav", from: "sound.wav")
                truncate(root / "\(i).wav", 50 << 20)
            }
        }
        let third = desk.id("3.wav")
        try desk.library.remove([third])
        try desk.apply()
        try desk.library.restore([third])
        let message = refusal { try desk.apply() }
        #expect(message?.hasPrefix("The card is too full.") == true, "\(message ?? "")")
        #expect(names(desk.place) == ["1.wav", "2.wav"])
        // There is room only after the first song was removed.
        try desk.library.remove([desk.id("1.wav")])
        try desk.apply()
        #expect(names(desk.place) == ["2.wav", "3.wav"])
        desk.expectSameSongs()
    }

    /// All songs get a little larger, for example with new covers. They fit one after the other, but not a second time.
    @Test func aCardThatIsMoreThanHalfFull() throws {
        let desk = try Desk(.exFAT, megabytes: 200) { root in
            for i in 1...9 {
                makeSong(root / "\(i).wav", from: "sound.wav")
                truncate(root / "\(i).wav", 14 << 20)
            }
        }
        try desk.apply()
        for i in 1...9 { truncate(desk.root / "\(i).wav", 14 << 20 + 5000) }
        try desk.library.scan()
        #expect(try desk.plan().copy.count == 9)
        try desk.apply()
        desk.expectSameSongs()
    }

    /// A byte changes on the way to the card. Reading it back finds that out.
    @Test func everyCopyIsReadBack() throws {
        let desk = try Desk(nil, album)
        let place = desk.place / "loose.mp3"
        desk.onProgress = {
            if $0.text == "Checking the card itself" { write(read(place).dropLast() + [read(place).last! ^ 1], to: place) }
        }
        #expect(refusal { try desk.apply() } == "One song did not arrive correctly. Press Update card again.\nloose.mp3")
        #expect(try desk.waiting() > 0)
        desk.onProgress = { _ in }
        #expect(try desk.apply().checked == 1)
        desk.expectSameSongs()
    }

    /// The power is cut, the disk fails or the card is full after 0, 1, 2 ... changes. The next update has to put everything right, and
    /// nothing of the person may get lost.
    @Test(arguments: DiskTrouble.Kind.allCases) func troubleAtAnyMoment(_ kind: DiskTrouble.Kind) throws {
        for after in 0..<400 {
            let desk = try Desk(nil, album)
            makeSong(desk.place / "Mine/own.mp3", "Own", "Me")
            write(read(Fixture.path("v2.3.mp3")), to: desk.place / "loose.mp3")
            write(Array("Rock/Album/1 Şarkı.mp3\nMine/own.mp3\n".utf8), to: desk.place / "My list.m3u")
            write(Array("Rock/Album/4 Şarkı.mp3\nRock/Album/5 Şarkı.mp3\n".utf8), to: desk.place / "Swap.m3u")
            try desk.favorites.set([desk.id("loose.mp3"), desk.id("Rock/Album/2 Şarkı.mp3")], true)
            try desk.apply()
            let own = content(of: desk.place).filter { ["loose.mp3", "Mine/own.mp3"].contains($0.key) }
            try desk.library.edit([desk.id("Pop/Queen - Innuendo.flac")], Edit(artist: "KING", cover: Fixture.otherCover))
            try desk.library.move([desk.id("Rock/Album/1 Şarkı.mp3"), desk.id("Rock/Album/2 Şarkı.mp3")], to: "New")
            try desk.library.remove([desk.id("Rock/Album/3 Şarkı.mp3")])
            for (from, to) in [("4 Şarkı.mp3", "x"), ("5 Şarkı.mp3", "4 Şarkı.mp3"), ("x", "5 Şarkı.mp3")] {
                try FileSystem.move(desk.root / "Rock/Album" / from, to: desk.root / "Rock/Album" / to)
            }
            try desk.library.scan()
            let trouble = DiskTrouble(kind, after: after)
            DiskTrouble.$current.withValue(trouble) { _ = refusal { try desk.apply() } }
            #expect(try desk.pull() == ())
            try desk.apply()
            let now = content(of: desk.place)
            #expect(now.filter { own.keys.contains($0.key) } == own)
            #expect(now.filter { Tags.isSong($0.key) }.count == desk.library.songs.count + 2, "\(now.keys.sorted())")
            #expect(try desk.update.compareAll().different.isEmpty)
            #expect(String(decoding: now["My list.m3u"]!, as: UTF8.self) == "New/1 Şarkı.mp3\nMine/own.mp3\n", "\(kind) after \(after)")
            #expect(
                String(decoding: now["Swap.m3u"]!, as: UTF8.self) == "Rock/Album/5 Şarkı.mp3\nRock/Album/4 Şarkı.mp3\n",
                "\(kind) after \(after)")
            #expect(String(decoding: read(desk.list), as: UTF8.self) == "#EXTM3U\n../loose (2).mp3\n../New/2 Şarkı.mp3\n")
            #expect(try desk.waiting() == 0)
            #expect(try desk.plan().count == 0)
            if !trouble.hasHappened { return }
        }
        Issue.record("it never got through")
    }

    @Test func writeProtectedCard() throws {
        let desk = try Desk(.exFAT, album)
        desk.image!.detach()
        try desk.image!.attach(readOnly: true)
        #expect(refusal { try desk.apply() }?.contains("write-protected") == true)
    }

    /// Somebody changes a song on the card without changing its size, or the card loses a few bytes.
    @Test func damageIsFoundAndRepaired() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        for (name, at) in [("Rock/Album/1 Şarkı.mp3", 5000), ("Pop/Queen - One Vision.m4a", 9000)] {
            var bytes = read(desk.place / name)
            bytes[at] ^= 0xFF
            write(bytes, to: desk.place / name)
        }
        try FileSystem.remove(desk.place / "loose.mp3")
        let found = try desk.update.compareAll()
        #expect(found.different.sorted() == ["Pop/Queen - One Vision.m4a", "Rock/Album/1 Şarkı.mp3", "loose.mp3"])
        #expect(found.compared == 8)
        #expect(try desk.waiting() > 0, "not \"up to date\" after damage was found")
        try desk.apply()
        desk.expectSameSongs()
        #expect(try desk.update.compareAll().different.isEmpty)
        #expect(try desk.waiting() == 0)
    }

    /// One song is gone from the card and nothing else is wrong. After that was found, the card is not "up to date".
    @Test func aMissingSongWaitsForTheCard() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        #expect(try desk.waiting() == 0)
        try FileSystem.remove(desk.place / "loose.mp3")
        #expect(try desk.update.compareAll().different == ["loose.mp3"])
        #expect(try desk.waiting() == 1)
        try desk.apply()
        desk.expectSameSongs()
        #expect(try desk.waiting() == 0)
    }

    @Test func nothingToCompareWithoutSongs() throws {
        let desk = try Desk(nil) { _ in }
        let words = refusal { _ = try desk.update.compareAll() }
        #expect(words == "Your music folder has no songs, so there is nothing to compare the card with.")
    }

    @Test func aSongThatCantBeReadOnTheCard() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        chmod(desk.place / "loose.mp3", 0)
        #expect(try desk.update.compareAll().different == ["loose.mp3"])
    }

    @Test func damagedNotes() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        write([], to: desk.library.notes / "cards" / (try desk.card.id) + ".json")
        #expect(try desk.plan().count == 0, "all songs are compared again")
        try desk.apply()
        #expect(try desk.waiting() == 0)
    }

    // MARK: favorites

    @Test func starsGoBothWays() throws {
        let desk = try Desk(nil, album)
        let one = desk.id("loose.mp3")
        let two = desk.id("Rock/Album/1 Şarkı.mp3")
        let three = desk.id("Rock/Album/2 Şarkı.mp3")
        try desk.favorites.set([one, two], true)
        try desk.apply()
        #expect(String(decoding: read(desk.list), as: UTF8.self) == "#EXTM3U\n../loose.mp3\n../Rock/Album/1 Şarkı.mp3\n")
        // On the Echo: one star taken away, one given.
        write(Array("#EXTM3U\r\n../loose.mp3\r\n../Rock/Album/2 Şarkı.mp3\r\n".utf8), to: desk.list)
        try desk.pull()
        #expect(desk.favorites.stars == [one, three])
        #expect(try desk.waiting() == 0)
        try desk.favorites.set([one], false)
        #expect(try desk.waiting() == 1)
        #expect(try desk.plan().favorites)
        try desk.apply()
        #expect(String(decoding: read(desk.list), as: UTF8.self) == "#EXTM3U\n../Rock/Album/2 Şarkı.mp3\n")
    }

    /// The names of two songs are exchanged. The star belongs to the recording and not to the name.
    @Test func starsStayWithTheirSongs() throws {
        let desk = try Desk(nil) { root in
            makeSong(root / "One.mp3", "One", "A")
            makeSong(root / "Two.mp3", "Two", "A")
            makeSong(root / "a_.mp3", "a_", "B")
            makeSong(root / "a?.mp3", "a?", "B")
        }
        let (one, two, underscore) = (desk.id("One.mp3"), desk.id("Two.mp3"), desk.id("a_.mp3"))
        try desk.favorites.set([one, underscore], true)
        try desk.apply()
        try desk.library.edit([one], Edit(title: "x"))
        try desk.library.edit([two], Edit(title: "One"))
        try desk.library.edit([one], Edit(title: "Two"))
        for _ in 1...2 {
            try desk.pull()
            #expect(Set(desk.favorites.stars) == [one, underscore])
            try desk.apply()
        }
        let lines = String(decoding: read(desk.list), as: UTF8.self).split(separator: "\n").dropFirst().map { String($0.dropFirst(3)) }
        #expect(lines.map { read(desk.place / $0) } == [read(desk.root / "Two.mp3"), read(desk.root / "a_.mp3")])
    }

    /// A line without a song in the list must not bring back a star that was taken away on the Echo.
    @Test func aDeadLineInTheList() throws {
        let desk = try Desk(nil, album)
        let songs = ["loose.mp3", "Rock/Album/1 Şarkı.mp3"].map(desk.id)
        try desk.favorites.set(songs, true)
        try desk.apply()
        write(Array("#EXTM3U\n../gone.mp3\n../loose.mp3\n".utf8), to: desk.list)
        try desk.pull()
        #expect(desk.favorites.stars == [songs[0]])
        // This song is only missing on the card.
        try FileSystem.remove(desk.place / "loose.mp3")
        try desk.pull()
        #expect(desk.favorites.stars == [songs[0]])
    }

    @Test func aCardWithoutAListDoesntEraseTheStars() throws {
        let desk = try Desk(nil, album)
        let song = desk.id("loose.mp3")
        try desk.favorites.set([song], true)
        try desk.apply()
        try FileSystem.remove(desk.list)
        try desk.pull()
        #expect(desk.favorites.stars == [song])
        try desk.apply()
        #expect(FileSystem.exists(desk.list))
    }

    /// The list still has the old places when an update was interrupted after songs had moved.
    @Test func starsSurviveAnInterruptedMove() throws {
        let desk = try Desk(nil, album)
        let stars = [desk.id("loose.mp3"), desk.id("Rock/Album/1 Şarkı.mp3")]
        try desk.favorites.set(stars, true)
        try desk.apply()
        try desk.library.move(stars, to: "Moved")
        var steps = 0
        desk.onProgress = {
            if $0.text.hasPrefix("Moving") { steps += 1 }
            if steps == 2 { desk.stop.isSet = true }
        }
        #expect(refusal { try desk.apply() } != nil)
        try desk.pull()
        #expect(Set(desk.favorites.stars) == Set(stars))
        desk.stop.isSet = false
        desk.onProgress = { _ in }
        try desk.apply()
        try desk.pull()
        #expect(Set(desk.favorites.stars) == Set(stars))
        #expect(try desk.waiting() == 0)
    }

    @Test func favoritesOfOtherSongsStay() throws {
        let desk = try Desk(nil, album)
        makeSong(desk.place / "Mine/own.mp3", "Own", "Me")
        write(Array("Mine/own.mp3\nloose.mp3\nMine/gone.mp3\n".utf8), to: desk.place / "Favorite Tracks.m3u")
        write(read(desk.root / "loose.mp3"), to: desk.place / "loose.mp3")
        try desk.pull()
        #expect(desk.favorites.stars == [desk.id("loose.mp3")])
        try desk.apply()
        #expect(
            String(decoding: read(desk.place / "Favorite Tracks.m3u"), as: UTF8.self) == "#EXTM3U\nMine/own.mp3\nloose.mp3\n",
            "in the same place and the same style")
        #expect(!FileSystem.exists(desk.list))
    }

    // MARK: playlists

    /// Playlists that were made on the Echo or with another program have to find songs that get another place.
    @Test func playlistsFollowTheSongs() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        let lists: [(name: String, old: String, new: String)] = [
            (
                "top.m3u", "#EXTM3U\n#EXTINF:1,x\nloose.mp3\nRock/Album/1 Şarkı.mp3\n",
                "#EXTM3U\n#EXTINF:1,x\nNew/lost.mp3\nNew/1 Şarkı.mp3\n"
            ),
            ("Playlists/up.m3u8", "\u{FEFF}../loose.mp3\r\n../gone.mp3\r\n", "\u{FEFF}../New/lost.mp3\r\n../gone.mp3\r\n"),
            ("Playlists/slash.m3u", "/loose.mp3\n/Pop/Queen - Innuendo.flac", "/New/lost.mp3\n/Pop/Queen - Innuendo.flac"),
            ("Rock/here.m3u", "Album\\1 Şarkı.mp3\n..\\loose.mp3\n", "..\\New\\1 Şarkı.mp3\n..\\New\\lost.mp3\n"),
            ("Rock/Album/near.m3u", "1 Şarkı.mp3\n2 Şarkı.mp3\n", "../../New/1 Şarkı.mp3\n2 Şarkı.mp3\n"),
        ]
        for list in lists { write(Array(list.old.utf8), to: desk.place / list.name) }
        write("Caf\u{E9}.mp3\nloose.mp3\n".data(using: .windowsCP1252)!.map { $0 }, to: desk.place / "old.m3u")
        #expect(try desk.plan().count == 0)
        let moved = ["loose.mp3", "Rock/Album/1 Şarkı.mp3"].map(desk.id)
        try desk.library.move(moved, to: "New")
        try desk.library.edit([moved[0]], Edit(title: "Lost", cover: Fixture.otherCover))
        try FileSystem.move(desk.root / "New/Lost.mp3", to: desk.root / "New/lost.mp3")
        try desk.library.scan()
        #expect(try desk.plan().lists == 6)
        try desk.apply()
        for list in lists { #expect(String(decoding: read(desk.place / list.name), as: UTF8.self) == list.new, "\(list.name)") }
        #expect(read(desk.place / "old.m3u") == Array("Caf".utf8) + [0xE9] + Array(".mp3\nNew/lost.mp3\n".utf8), "the old alphabet stays")
        #expect(try desk.plan().count == 0)
        desk.expectSameSongs()
    }

    /// Two songs change places, so both old names are still there.
    @Test func playlistsFollowSongsThatChangePlaces() throws {
        let desk = try Desk(nil, album)
        try desk.apply()
        write(Array("Rock/Album/1 Şarkı.mp3\nRock/Album/2 Şarkı.mp3\n".utf8), to: desk.place / "list.m3u")
        let folder = desk.root / "Rock/Album"
        try FileSystem.move(folder / "1 Şarkı.mp3", to: folder / "x")
        try FileSystem.move(folder / "2 Şarkı.mp3", to: folder / "1 Şarkı.mp3")
        try FileSystem.move(folder / "x", to: folder / "2 Şarkı.mp3")
        try desk.library.scan()
        try desk.apply()
        desk.expectSameSongs()
        #expect(String(decoding: read(desk.place / "list.m3u"), as: UTF8.self) == "Rock/Album/2 Şarkı.mp3\nRock/Album/1 Şarkı.mp3\n")
    }

    // MARK: anything in any order

    /// Hundreds of random changes, updates, interruptions and undos. No song may ever get lost, and after each update card and library are the same.
    @Test(arguments: 1...12) func randomChanges(_ seed: Int) throws {
        var random = SeededNumbers(seed: UInt64(seed))
        let desk = try Desk(nil, album)
        let all = desk.library.songs.count
        let words = ["Şarkı", "şarkı", "One", "one two", "A", "Ağ", "AC/DC", "What?", "Queen", "queen", "Innuendo"]
        let folders = ["Rock", "rock/album", "Pop", "New/Deep", "", "New", "Pop/x"]
        func some(_ songs: [String: Song]) -> [String] {
            Array(songs.keys.sorted().shuffled(using: &random).prefix(Int.random(in: 1...3, using: &random)))
        }
        for _ in 0..<60 {
            let library = desk.library
            let sounds = Set((Array(library.songs.values) + Array(library.removed.values)).map { try! Tags.fingerprint(of: $0.file) })
            #expect(sounds.count == all)
            #expect(library.songs.count + library.removed.count == all)
            var steps = Int.random(in: 1...30, using: &random)
            switch Int.random(in: 0..<12, using: &random) {
            case 0, 1:
                _ = refusal { try library.edit(Array(some(library.songs).prefix(1)), Edit(title: words.randomElement(using: &random))) }
            case 2:
                _ = refusal {
                    try library.edit(
                        some(library.songs),
                        Edit(
                            artist: words.randomElement(using: &random),
                            cover: [nil, Fixture.cover, Fixture.otherCover].randomElement(using: &random)!))
                }
            case 3, 4: _ = refusal { try library.move(some(library.songs), to: folders.randomElement(using: &random)!) }
            case 5: _ = refusal { try library.remove(some(library.songs)) }
            case 6: _ = refusal { try library.restore(some(library.removed), to: Bool.random(using: &random) ? "Back" : nil) }
            case 7: _ = refusal { try library.undo() }
            case 8:
                try desk.pull()
                try desk.favorites.set(some(library.songs), Bool.random(using: &random))
            case 9: try library.scan()
            case 10 where !library.songs.isEmpty:
                desk.onProgress = { _ in
                    steps -= 1
                    if steps == 0 { desk.stop.isSet = true }
                }
                _ = refusal { try desk.apply() }
                desk.stop.isSet = false
                desk.onProgress = { _ in }
            default:
                if library.songs.isEmpty { continue }
                try desk.apply()
                desk.expectSameSongs()
                #expect(try desk.waiting() == 0)
                #expect(try desk.plan().count == 0)
            }
        }
        if desk.library.songs.isEmpty { return }
        try desk.apply()
        desk.expectSameSongs()
        #expect(try desk.update.compareAll().different.isEmpty)
    }
}
