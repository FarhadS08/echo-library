import Foundation
import Testing

@testable import EchoLibraryCore

private let tagged = [
    "v2.2.mp3", "v2.3.mp3", "v2.4.mp3", "itunes-sizes.mp3", "unsynchronised.mp3", "ape.mp3", "tagged.flac", "id3-in-front.flac",
    "description-in-front.m4a", "description-at-end.m4a", "roomy.m4a",
    "lossless.m4a", "chapters.m4b",
]
private let untagged = ["untagged.mp3", "untagged.flac", "untagged.m4a"]

@Suite struct TagTests {
    let folder = TemporaryFolder()
    var writer: SongWriter { SongWriter(root: folder.path, notes: folder.path) }

    @Test(arguments: tagged) func readsDetails(_ name: String) {
        let path = Fixture.path(name)
        let details = try! Tags.details(of: path)
        #expect(details.title == "Gözlərin")
        #expect(details.artist == "Şahin")
        #expect(details.album == "Songs")
        #expect(details.year == "1994")
        #expect(details.cover?.read(from: path).map { [UInt8]($0) } == Fixture.cover, "the front cover, not another picture")
        #expect(details.seconds == 1)
        #expect(details.isEditable)
        if name != "v2.2.mp3" {
            #expect(details.genre == "Rock")
            #expect(details.track == 3)
        }
    }

    @Test func readsOldTagAtTheEnd() throws {
        let details = try Tags.details(of: Fixture.path("v1-only.mp3"))
        #expect(details.title == "Old Title")
        #expect(details.artist == "Old Artist")
        #expect(details.album == "Old Album")
        #expect(details.year == "1987")
        #expect(details.track == 7)
        #expect(details.genre == "Rock", "the number 17 in the list of genres")
    }

    /// The Mac's own reader has to see the new details, and the sound has to stay exactly the same.
    @Test(arguments: tagged + untagged + ["v1-only.mp3"]) func editIsUnderstoodByOtherPrograms(_ name: String) async throws {
        let path = Fixture.copy(name, to: folder)
        let before = try MacReader.sound(path)
        let fingerprint = try Tags.fingerprint(of: path)
        _ = try Tags.edit(
            path, Edit(title: "Yeni ad 日本", artist: "Someone Else", album: "Another", year: "2001", cover: Fixture.otherCover), with: writer
        )

        let mac = try await MacReader(path)
        #expect(mac.title == "Yeni ad 日本")
        #expect(mac.artist == "Someone Else")
        #expect(mac.album == "Another")
        // MacOS doesn't show pictures of FLAC files here.
        if !name.hasSuffix(".flac") { #expect(mac.cover.map { [UInt8]($0) } == Fixture.otherCover) }
        #expect(try MacReader.sound(path) == before)
        #expect(try Tags.fingerprint(of: path) == fingerprint, "a song keeps its identity")

        let own = try Tags.details(of: path)
        #expect(own.title == "Yeni ad 日本")
        #expect(own.year == "2001")
        #expect(own.cover?.read(from: path).map { [UInt8]($0) } == Fixture.otherCover)
        #expect(try FileSystem.entries(of: folder.path).map(\.name) == [name], "nothing is left behind")
    }

    @Test(arguments: tagged + untagged + ["v1-only.mp3"]) func undoBringsBackEveryEntry(_ name: String) throws {
        let path = Fixture.copy(name, to: folder)
        let format = AudioFormat(path: name)!.tags!
        let before = try format.init(OpenFile(reading: path), picturesToo: true)
        let old = try Tags.edit(path, Edit(title: "A", artist: "B", album: "C", year: "1999", cover: Fixture.otherCover), with: writer)
        let older = try Tags.edit(path, Edit(title: String(repeating: "long ", count: 20), year: ""), with: writer)
        try Tags.undo(path, older, with: writer)
        try Tags.undo(path, old, with: writer)
        let after = try format.init(OpenFile(reading: path), picturesToo: true)
        #expect(
            Dictionary(grouping: after.items, by: \.key) == Dictionary(grouping: before.items, by: \.key),
            "the order of different entries has no meaning")
        #expect(after.details.title == before.details.title)
        #expect(read(path)[after.sound] == Fixture.bytes(name)[before.sound])
    }

    @Test(arguments: tagged) func editLeavesEverythingElseAlone(_ name: String) throws {
        let path = Fixture.copy(name, to: folder)
        let format = AudioFormat(path: name)!.tags!
        let before = try format.init(OpenFile(reading: path), picturesToo: true)
        _ = try Tags.edit(path, Edit(year: "2001"), with: writer)
        let after = try format.init(OpenFile(reading: path), picturesToo: true)
        let years: Set = ["TYE", "TYER", "TDRC", "DATE", "©day", "id3v1", "\u{0}id3"]
        #expect(
            after.items.filter { !years.contains($0.key) } == before.items.filter { !years.contains($0.key) },
            "lyrics, ratings, replay gain, chapters and other pictures")
    }

    @Test func albumArtistIsOnlyChangedOnRequest() throws {
        for name in ["v2.3.mp3", "v2.4.mp3", "tagged.flac", "roomy.m4a"] {
            let path = Fixture.copy(name, to: folder)
            #expect(try Tags.details(of: path).albumArtist == "Şahin")
            _ = try Tags.edit(path, Edit(artist: "Second"), with: writer)
            #expect(try Tags.details(of: path).albumArtist == "Şahin")
            var edit = Edit(artist: "Third")
            edit.albumArtist = "Third"
            _ = try Tags.edit(path, edit, with: writer)
            #expect(try Tags.details(of: path).albumArtist == "Third")
        }
        var edit = Edit(artist: "Third")
        edit.albumArtist = "Third"
        for name in untagged {  // nothing is added where nothing was
            let path = Fixture.copy(name, to: folder)
            _ = try Tags.edit(path, edit, with: writer)
            #expect(try Tags.details(of: path).albumArtist == "", "\(name)")
        }
    }

    @Test func sortingNamesDontKeepTheOldArtist() throws {
        for (name, key) in [("v2.4.mp3", "TSOP"), ("ape.mp3", "TSOP"), ("tagged.flac", "ARTISTSORT"), ("roomy.m4a", "soar")] {
            let path = Fixture.copy(name, to: folder)
            let format = AudioFormat(path: name)!.tags!
            #expect(try format.init(OpenFile(reading: path), picturesToo: true).first(key) != nil)
            _ = try Tags.edit(path, Edit(artist: "New"), with: writer)
            #expect(try format.init(OpenFile(reading: path), picturesToo: true).first(key) == nil, "\(name)")
        }
    }

    @Test func oldTagsAreCorrectedToo() throws {
        let path = Fixture.copy("v2.4.mp3", to: folder)
        _ = try Tags.edit(path, Edit(title: "Ağ New", year: "2001"), with: writer)
        let end = Array(read(path).suffix(128))
        #expect(ID3.latin(end[3..<33]) == "A? New")
        #expect(ID3.latin(end[93..<97]) == "2001")

        let ape = Fixture.copy("ape.mp3", to: folder)
        _ = try Tags.edit(ape, Edit(title: "Right"), with: writer)
        let text = String(decoding: read(ape), as: UTF8.self)
        #expect(!text.contains("Wrong"), "the APE tag would go on showing the old title")
        #expect(text.contains("REPLAYGAIN_TRACK_GAIN"))
    }

    @Test func fileIsOnlyRewrittenWhenTheTagDoesNotFit() throws {
        for name in ["v2.3.mp3", "roomy.m4a"] {
            let path = Fixture.copy(name, to: folder)
            let size = read(path).count
            _ = try Tags.edit(path, Edit(title: "Short"), with: writer)
            #expect(read(path).count == size, "\(name): there was enough free room")
            _ = try Tags.edit(path, Edit(cover: Fixture.otherCover), with: writer)
            #expect(read(path).count > size)
        }
    }

    /// The size of the free boxes at the top level of an M4A file.
    private func freeRoom(_ path: String) -> Int {
        let bytes = read(path)
        var at = 0
        var sum = 0
        while at + 8 <= bytes.count {
            let length = bytes[at..<at + 4].bigEndian
            if String(decoding: bytes[at + 4..<at + 8], as: UTF8.self) == "free" { sum += length }
            at += max(8, length)
        }
        return sum
    }

    /// After every edit of an M4A file there is still room for a small one.
    @Test func roomForTheNextEditIsKept() throws {
        let path = Fixture.copy("description-in-front.m4a", to: folder)
        _ = try Tags.edit(path, Edit(cover: Fixture.otherCover), with: writer)  // now it has room
        var rewrites = 0
        for length in stride(from: 1, to: 119, by: 2) {
            let size = read(path).count
            _ = try Tags.edit(
                path,
                Edit(
                    title: String(repeating: "x", count: length), artist: String(repeating: "y", count: length),
                    album: String(repeating: "z", count: length)), with: writer)
            #expect(freeRoom(path) >= 512)
            if read(path).count != size { rewrites += 1 }
        }
        #expect(rewrites <= 1)
    }

    /// Some programs leave only a few bytes of room, and some of them can't read a file that has none.
    @Test func theLastRoomIsNotUsedUp() throws {
        let path = Fixture.copy("description-in-front.m4a", to: folder)
        _ = try Tags.edit(path, Edit(title: "x"), with: writer)
        while freeRoom(path) > 512 { _ = try Tags.edit(path, Edit(title: try Tags.details(of: path).title + "x"), with: writer) }
        let size = read(path).count
        let title = try Tags.details(of: path).title
        _ = try Tags.edit(path, Edit(title: title + "y"), with: writer)
        #expect(freeRoom(path) >= 512)
        #expect(read(path).count > size)
        _ = try Tags.edit(path, Edit(title: title), with: writer)
        #expect(read(path).count > size, "a shorter text fits where the old one was")
    }

    @Test func numbersInDetailsCantCrash() throws {
        let path = Fixture.copy("untagged.mp3", to: folder)
        let frames = ID3.textFrame("TRCK", "99999999999999999999", version: 3) + ID3.textFrame("TCON", "(99999999999999999999)", version: 3)
        write(Array("ID3".utf8) + [3, 0, 0] + [UInt8](sevenBit: frames.count) + frames + Fixture.bytes("untagged.mp3"), to: path)
        #expect(try Tags.details(of: path).track == 9999)
    }

    @Test func discAndAlbumArtistAreRead() throws {
        let mp3 = ID3.textFrame("TPE2", "Various Artists", version: 3) + ID3.textFrame("TPOS", "2/3", version: 3)
        write(
            Array("ID3".utf8) + [3, 0, 0] + [UInt8](sevenBit: mp3.count) + mp3 + Fixture.bytes("untagged.mp3"), to: folder.path / "a.mp3")
        let details = try Tags.details(of: folder.path / "a.mp3")
        #expect(details.albumArtist == "Various Artists")
        #expect(details.disc == 2)
    }

    @Test func otherFormatsAreShownButNotEdited() throws {
        for name in ["sound.wav", "sound.opus", "tagged.wav", "tagged.opus", "tagged.ogg", "tagged.wma", "fragmented.m4a"] {
            let path = Fixture.copy(name, to: folder)
            #expect(try !Tags.details(of: path).isEditable)
            #expect(throws: TagError.self) { try Tags.edit(path, Edit(title: "x"), with: writer) }
            #expect(read(path) == Fixture.bytes(name))
        }
    }

    /// Damaged files must lead to an error or to odd details, but never to a crash, and an edit must never destroy sound.
    @Test(arguments: tagged + untagged + ["tagged.ogg", "tagged.opus", "tagged.wav", "tagged.wma"]) func damagedFilesAreHandled(
        _ name: String
    ) throws {
        var random = SeededNumbers(seed: UInt64(name.utf8.reduce(7) { $0 &* 31 &+ Int($1) }.magnitude))
        let good = Fixture.bytes(name)
        for round in 0..<150 {
            var bytes = good
            if round % 3 == 0 { bytes.removeLast(Int.random(in: 1..<good.count, using: &random)) }
            for _ in 0..<Int.random(in: 1...6, using: &random) where !bytes.isEmpty {
                bytes[Int.random(in: 0..<min(bytes.count, 4000), using: &random)] = UInt8.random(in: 0...255, using: &random)
            }
            let path = folder.path / "damaged-\(round)-" + name
            write(bytes, to: path)
            guard (try? Tags.details(of: path)) != nil, let sound = try? Tags.sound(of: path) else { continue }
            _ = try? Tags.fingerprint(of: path)
            let before = Array(bytes[sound])
            if (try? Tags.edit(path, Edit(title: "New", cover: Fixture.cover), with: writer)) != nil {
                #expect(try read(path)[Tags.sound(of: path)].elementsEqual(before))
            } else {
                #expect(read(path) == bytes)
            }
        }
    }

    // MARK: tags of other programs

    private func save(_ bytes: [UInt8], _ name: String) -> String {
        write(bytes, to: folder.path / name)
        return folder.path / name
    }
    private func tag(_ frames: [UInt8]..., version: UInt8 = 3) -> [UInt8] {
        let all = frames.flatMap { $0 }
        return Array("ID3".utf8) + [version, 0, 0] + [UInt8](sevenBit: all.count) + all
    }
    private func text(_ name: String, _ text: String, version: Int = 3) -> [UInt8] { ID3.textFrame(name, text, version: version) }
    private func ape(_ entries: [String: String], flags: Int = 0) -> [UInt8] {
        var body: [UInt8] = []
        for (name, value) in entries.sorted(by: { $0.key < $1.key }) {
            body += [UInt8](little: value.utf8.count) + [UInt8](little: 0)
            body += Array(name.utf8) + [0] + Array(value.utf8)
        }
        return body + footer(length: body.count + 32, entries.count, flags)
    }
    private func footer(length: Int, _ count: Int, _ flags: Int) -> [UInt8] {
        Array("APETAGEX".utf8) + [2000, length, count, flags].flatMap { [UInt8](little: $0) } + [UInt8](zeros: 8)
    }

    /// The footer says that there is a header, too, but there is no room for one.
    @Test func damagedAPETagIsNoTag() throws {
        let sound = Fixture.bytes("untagged.mp3")
        for damaged in [footer(length: 32, 0, 0x8000_0000), ape(["Title": "Wrong"], flags: 0x8000_0000)] {
            let path = save(sound + damaged, "damaged.mp3")
            _ = try Tags.edit(path, Edit(title: "Right"), with: writer)
            #expect(try Tags.details(of: path).title == "Right")
            #expect(read(path).suffix(damaged.count) == damaged[...])
        }
    }

    @Test func everyRepeatedTagIsCorrected() throws {
        let old = Array("TAG".utf8) + Array("Old".utf8) + [UInt8](zeros: 121) + [17]
        let first = tag(text("TIT2", "One"), text("TALB", "Album"))
        let second = tag(text("TIT2", "Two"), text("TPE1", "Artist"), text("USLT", "words"))
        let path = save(
            first + second + Fixture.bytes("untagged.mp3") + ape(["Title": "Three", "Mood": "sad"]) + ape(["Title": "Four"]) + old + old,
            "many.mp3")
        let before = try MacReader.sound(Fixture.path("untagged.mp3"))
        let details = try Tags.details(of: path)
        #expect([details.title, details.artist, details.album] == ["One", "Artist", "Album"])
        _ = try Tags.edit(path, Edit(title: "New"), with: writer)
        let all = ID3.latin(read(path).filter { $0 != 0 })  // some texts have two bytes for every letter
        for title in ["One", "Two", "Three", "Four", "Old"] { #expect(!all.contains(title), "\(title) is still in the file") }
        #expect(all.contains("words") && all.contains("sad"))
        #expect(try Tags.details(of: path).artist == "Artist")
        #expect(try MacReader.sound(path) == before)
    }

    /// Two tags of different versions can't become one, and nobody knows which one another program shows.
    @Test func differentVersionsInARowAreNotEdited() throws {
        let path = save(
            tag(text("TIT2", "One")) + tag(text("TIT2", "Two", version: 4), version: 4) + Fixture.bytes("untagged.mp3"), "two.mp3")
        #expect(try Tags.details(of: path).title == "One")
        #expect(try !Tags.details(of: path).isEditable)
    }

    /// The new tag must not hide what only the old one knew.
    @Test func shownDetailsAreNeverLost() throws {
        let path = save(tag(text("TENC", "x")) + Fixture.bytes("v1-only.mp3"), "old.mp3")
        #expect(try Tags.details(of: path).artist == "Old Artist")
        let old = try Tags.edit(path, Edit(title: "New"), with: writer)
        let details = try Tags.details(of: path)
        #expect([details.title, details.artist, details.album, details.year] == ["New", "Old Artist", "Old Album", "1987"])
        #expect(details.track == 7)
        try Tags.undo(path, old, with: writer)
        #expect(try Tags.details(of: path).title == "Old Title")
    }

    @Test func soundCanStartLate() throws {
        let path = save([UInt8](zeros: 700_000) + Fixture.bytes("untagged.mp3"), "late.mp3")
        #expect(try Tags.details(of: path).seconds == 1)
    }

    @Test func compressedTextIsRead() throws {
        let content: [UInt8] = [3] + Array("Packed title".utf8)
        let packed = try [0x78, 0x9C] + [UInt8](NSData(data: Data(content)).compressed(using: .zlib) as Data)
        let frame = Array("TIT2".utf8) + [UInt8](sevenBit: packed.count + 4) + [0, 0x09] + [UInt8](sevenBit: content.count) + packed
        let path = save(tag(frame, text("TPE1", "Artist", version: 4), version: 4) + Fixture.bytes("untagged.mp3"), "packed.mp3")
        #expect(try Tags.details(of: path).title == "Packed title")
        _ = try Tags.edit(path, Edit(artist: "New"), with: writer)
        #expect(try Tags.details(of: path).title == "Packed title")
    }

    /// Some programs write an MP3 tag in front of a FLAC file and nothing else.
    @Test func flacTakesOverTheDetailsOfAnID3Tag() throws {
        let words = text("USLT", "words")
        let front = tag(
            text("TIT2", "Title"), text("TPE1", "Artist"), text("TALB", "Album"), text("TRCK", "5/9"),
            ID3.pictureFrame(Fixture.cover, version: 3), words)
        let path = save(front + Fixture.bytes("untagged.flac"), "id3.flac")
        let before = try Tags.details(of: path)
        #expect([before.title, before.artist, before.album] == ["Title", "Artist", "Album"])
        #expect(before.track == 5)
        #expect(before.cover?.read(from: path) == Data(Fixture.cover))

        let old = try Tags.edit(path, Edit(title: "New"), with: writer)
        let after = try Tags.details(of: path)
        #expect([after.title, after.artist, after.album] == ["New", "Artist", "Album"])
        #expect(after.track == 5)
        #expect(after.cover?.read(from: path) == Data(Fixture.cover))
        #expect(read(path).starts(with: tag(words)), "what FLAC has no place for stays")
        #expect(try MacReader.sound(path) == MacReader.sound(Fixture.path("untagged.flac")))
        try Tags.undo(path, old, with: writer)
        #expect(read(path).starts(with: front))
        #expect(try Tags.details(of: path) == before)
    }

    /// The names of the text lines come from other programs, so they must not be mixed up with this app's own names.
    @Test func flacTextCanHaveAnyName() throws {
        let path = Fixture.copy("untagged.flac", to: folder)
        var tags = try FLACTags(OpenFile(reading: path), picturesToo: true)
        let lines = ["#picture=a", "cover=b", "3=c", "id3=d", "no equals sign", "\u{0}2=e", "=f"]
        tags.items += lines.map { TagItem(key: "?", bytes: Array($0.utf8)) }
        let (head, _) = try tags.encoded()
        write(head + Fixture.bytes("untagged.flac")[tags.sound], to: path)
        _ = try Tags.edit(path, Edit(title: "New", cover: Fixture.cover), with: writer)
        for line in lines { #expect(read(path).firstRange(of: Array(line.utf8)) != nil, "\(line)") }
        #expect(try Tags.details(of: path).cover?.read(from: path) == Data(Fixture.cover))
    }

    @Test func bytesBehindAnM4AStay() throws {
        for extra in [Array("rest".utf8), [UInt8](zeros: 40), Array("TAG".utf8) + [UInt8](zeros: 125)] {
            let path = save(Fixture.bytes("description-in-front.m4a") + extra, "extra.m4a")
            #expect(try Tags.details(of: path).title == "Gözlərin")
            _ = try Tags.edit(path, Edit(title: "New", cover: Fixture.otherCover), with: writer)
            #expect(try Tags.details(of: path).title == "New")
            #expect(read(path).suffix(extra.count) == extra[...])
            #expect(try MacReader.sound(path) == MacReader.sound(Fixture.path("description-in-front.m4a")))
        }
        var cut = Fixture.bytes("description-at-end.m4a")
        cut.removeLast(10)
        #expect(throws: TagError.self, "but a file that is cut off is not complete") { try Tags.details(of: save(cut, "cut.m4a")) }
    }

    @Test func otherPicturesOfAnM4AStay() throws {
        let path = Fixture.copy("roomy.m4a", to: folder)
        func box(_ kind: String, _ content: [UInt8]) -> [UInt8] { M4ATags.box(kind, content) }
        func data(_ picture: [UInt8]) -> [UInt8] { box("data", [0, 0, 0, 13, 0, 0, 0, 0] + picture) }
        var tags = try M4ATags(OpenFile(reading: path), picturesToo: true)
        _ = tags.apply(["covr": [box("covr", data(Fixture.cover) + data(Fixture.bytes("too-big.jpg")))]])
        let (head, tail) = try tags.encoded()
        try writer.write(path, head: head, sound: tags.sound, tail: tail) { _ in }
        _ = try Tags.edit(path, Edit(cover: Fixture.otherCover), with: writer)
        #expect(try Tags.details(of: path).cover?.read(from: path) == Data(Fixture.otherCover))
        #expect(read(path).firstRange(of: Fixture.bytes("too-big.jpg")) != nil, "the back cover")
        #expect(read(path).firstRange(of: Fixture.cover) == nil)
    }

    @Test func otherKindsOfM4ATagsAreNotEdited() throws {
        var bytes = Fixture.bytes("description-in-front.m4a")
        let place = try #require(bytes.firstRange(of: Array("mdirappl".utf8)))
        bytes.replaceSubrange(place.lowerBound..<place.lowerBound + 4, with: Array("ID32".utf8))
        #expect(try !Tags.details(of: save(bytes, "other.m4a")).isEditable)
    }

    // MARK: files that are only shown

    @Test(arguments: ["tagged.ogg", "tagged.opus", "tagged.wav", "tagged.wma"]) func otherFormatsAreRead(_ name: String) throws {
        let details = try Tags.details(of: Fixture.path(name))
        #expect(
            [details.title, details.artist, details.album, details.year, details.genre] == ["Gözlərin", "Şahin", "Songs", "1994", "Rock"])
        #expect(details.track == 3)
        #expect(details.seconds == 1)
        if name != "tagged.wav" {
            #expect(details.albumArtist == "Şahin")
            #expect(details.disc == 2)
        }
    }

    /// A long text, such as a picture in letters, goes over several pages.
    @Test func longOggTextIsRead() throws {
        let lines = [
            VorbisText.line("METADATA_BLOCK_PICTURE", String(repeating: "A", count: 150_000)), VorbisText.line("TITLE", "Behind it"),
        ]
        let text = Array("OpusTags".utf8) + VorbisText(lines: lines.map { TagItem(key: "", bytes: $0) }).encoded
        var pages: [[UInt8]] = [page(Array("OpusHead".utf8) + [1, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0], isEnd: true)]
        for start in stride(from: 0, to: text.count, by: 255 * 255) {
            let end = min(start + 255 * 255, text.count)
            pages.append(page(Array(text[start..<end]), isEnd: end == text.count))
        }
        let path = save(pages.flatMap { $0 } + page([1, 2, 3], isEnd: true, position: 48000 * 61), "long.opus")
        #expect(try Tags.details(of: path).title == "Behind it")
        #expect(try Tags.details(of: path).seconds == 61)
    }
    private func page(_ content: [UInt8], isEnd: Bool, position: Int = 0) -> [UInt8] {
        let lengths = [UInt8](repeating: 255, count: content.count / 255) + (isEnd ? [UInt8(content.count % 255)] : [])
        return Array("OggS".utf8) + [0, 0] + [UInt8](little: position) + [UInt8](zeros: 16) + [UInt8(lengths.count)] + lengths + content
    }

    @Test func highResolutionFormatsAreRead() throws {
        let details = tag(text("TIT2", "Title"), text("TPE1", "Artist"))
        func little(_ number: Int, _ count: Int) -> [UInt8] { [UInt8](little: number) + [UInt8](zeros: count - 4) }

        let sound = [UInt8](zeros: 400)
        let format =
            Array("fmt ".utf8) + little(52, 8) + [1, 0, 2, 2, 2_822_400, 1].flatMap { [UInt8](little: $0) }
            + little(2_822_400 * 3, 8) + [4096, 0].flatMap { [UInt8](little: $0) }
        let data = Array("data".utf8) + little(12 + sound.count, 8) + sound
        let pointer = 28 + format.count + data.count
        let dsf = Array("DSD ".utf8) + little(28, 8) + little(pointer + details.count, 8) + little(pointer, 8) + format + data + details

        func chunk(_ name: String, _ content: [UInt8]) -> [UInt8] {
            Array(name.utf8) + [UInt8](big: content.count, 8) + content + [UInt8](zeros: content.count % 2)
        }
        let properties = Array("SND ".utf8) + chunk("FS  ", [UInt8](big: 80)) + chunk("CHNL", [0, 2] + Array("SLFTSRGT".utf8))
        let dff = chunk(
            "FRM8", Array("DSD ".utf8) + chunk("PROP", properties) + chunk("DSD ", [UInt8](zeros: 60)) + chunk("ID3 ", details))

        let numbers = [73_728 * 4, 44_100, 10, 0].flatMap { [UInt8](little: $0) }  // pieces, the last one, how many, and bits with channels
        let head = Array("MAC ".utf8) + [0x96, 0x0F, 0, 0] + [UInt8](little: 52) + [UInt8](zeros: 40)
        let ape = head + [0, 0, 0, 0] + numbers + [UInt8](little: 44_100) + sound + ape(["Title": "Title", "Artist": "Artist"])

        for (name, bytes, seconds) in [("a.dsf", dsf, 3), ("a.dff", dff, 3), ("a.ape", ape, (73_728 * 4 * 9 + 44_100) / 44_100)] {
            let found = try Tags.details(of: save(bytes, name))
            #expect([found.title, found.artist] == ["Title", "Artist"], "\(name)")
            #expect(found.seconds == seconds, "\(name)")
        }
    }

    /// Some programs make the whole file first and fill it while they download. The rest is zeros then.
    @Test(arguments: ["sound.wav", "sound.dff", "untagged.flac", "untagged.mp3", "roomy.m4a", "tagged.ogg", "tagged.wma"], [100, 3000])
    func downloadsFullOfZeros(_ name: String, _ length: Int) throws {
        let folder = TemporaryFolder()
        let file = folder.path / name
        let start = name == "sound.dff" ? Array("FRM8".utf8) + [UInt8](zeros: 8) + Array("DSD ".utf8) : Fixture.bytes(name)
        write(Array(start.prefix(length)), to: file)
        truncate(file, 40 << 20)
        let begin = Date()
        _ = try? Tags.details(of: file)
        _ = try? Tags.fingerprint(of: file)
        #expect(-begin.timeIntervalSinceNow < 5)
    }

    @Test func webPagesAreNoSongsOfAnyKind() {
        for format in AudioFormat.allCases {
            let path = save(Array(String(repeating: "<html>Not found</html>", count: 100).utf8), "page.\(format.rawValue)")
            #expect(throws: TagError.self, "\(format)") { try Tags.details(of: path) }
        }
    }

    // MARK: writing safely

    /// The note about 500 bytes at the start of a song that were going to become zeros.
    private func part(_ good: [UInt8]) -> String {
        #"{"offset":0,"old":"\#(Data(good[..<500]).base64EncodedString())","new":"\#(Data(count: 500).base64EncodedString())"}"#
    }

    @Test func interruptedWriteIsRepaired() throws {
        let path = Fixture.copy("v2.3.mp3", to: folder)
        let good = read(path)
        let notes = folder.folder("notes")
        let writer = SongWriter(root: folder.path, notes: notes)
        write(
            Array(
                #"{"path":"v2.3.mp3","size":\#(good.count),"parts":[\#(part(good))]}"#.utf8), to: notes / "pending.json")
        write([UInt8](zeros: 300) + good[300...], to: path)  // half of the new bytes had arrived
        #expect(try writer.recover() == "v2.3.mp3")
        #expect(read(path) == good)
        #expect(!FileSystem.exists(notes / "pending.json"))
    }

    /// The power is cut at every moment of a real edit that is written into the song itself.
    @Test(arguments: ["v2.3.mp3", "tagged.flac", "roomy.m4a"]) func powerCutWhileWritingInPlace(_ name: String) throws {
        let path = Fixture.copy(name, to: folder)
        let old = read(path)
        let writer = SongWriter(root: folder.path, notes: folder.folder("notes"))
        var tornFiles = 0
        for after in 0..<50 {
            let trouble = DiskTrouble(.powerCut, after: after)
            DiskTrouble.$current.withValue(trouble) { _ = try? Tags.edit(path, Edit(album: "Other", year: "2001"), with: writer) }
            if !trouble.hasHappened { break }
            let isWhole = (try? Tags.details(of: path).album) == "Other" || read(path) == old
            if !isWhole || FileSystem.exists(folder.path / "notes/pending.json") { tornFiles += 1 }
            try writer.recover()
            #expect(read(path) == old, "after \(after)")
            #expect(!FileSystem.exists(folder.path / "notes/pending.json"))
        }
        #expect(tornFiles > 0, "the power has to be cut at least once while the song is half written")
        #expect(read(path).count == old.count, "written in place")
        #expect(try Tags.details(of: path).album == "Other")
    }

    @Test func repairWorksWhenTheDriveHasAnotherName() throws {
        let old = folder.folder("Old Name")
        let notes = folder.folder("Old Name/notes")
        let good = Fixture.bytes("v2.3.mp3")
        write([UInt8](zeros: 300) + good[300...], to: old / "Rock/song.mp3")
        write(
            Array(
                #"{"path":"Rock/song.mp3","size":\#(good.count),"parts":[\#(part(good))]}"#.utf8), to: notes / "pending.json")
        let new = folder.path / "New Name"
        try FileSystem.move(old, to: new)
        try SongWriter(root: new, notes: new / "notes").recover()
        #expect(read(new / "Rock/song.mp3") == good)
    }

    @Test func oldBytesAreKeptWhenTheSongIsNotThere() throws {
        write(Array(#"{"path":"gone.mp3","size":5,"parts":[]}"#.utf8), to: folder.path / "pending.json")
        #expect(try writer.recover() == nil)
        #expect(FileSystem.exists(folder.path / "pending.json.old"), "nothing is thrown away that could still save a song")
    }

    @Test(arguments: ["chmod", "Finder"]) func protectedSongStaysAsItIs(_ how: String) throws {
        for (name, edit) in [("roomy.m4a", Edit(title: "Short")), ("v2.3.mp3", Edit(cover: Fixture.otherCover))] {
            let path = Fixture.copy(name, to: folder)
            if how == "chmod" { chmod(path, 0o444) } else { chflags(path, UInt32(UF_IMMUTABLE)) }
            #expect(throws: FileError.self) { try Tags.edit(path, edit, with: writer) }
            #expect(read(path) == Fixture.bytes(name))
            #expect(!writer.isInterrupted, "a note would be carried out later")
            chflags(path, 0)
            chmod(path, 0o644)
            try FileSystem.remove(path)
            #expect(try FileSystem.entries(of: folder.path).isEmpty)
        }
    }

    /// The note is from yesterday, and since then another program has changed the song.
    @Test func newerSongIsNotOverwrittenByAnOldNote() throws {
        let path = Fixture.copy("v2.3.mp3", to: folder)
        var bytes = read(path)
        let note = #"{"path":"v2.3.mp3","size":\#(bytes.count),"parts":[\#(part(bytes))]}"#
        bytes.replaceSubrange(100..<200, with: [UInt8](repeating: 7, count: 100))
        write(bytes, to: path)
        write(Array(note.utf8), to: folder.path / "pending.json")
        #expect(try writer.recover() == nil)
        #expect(read(path) == bytes)
        #expect(FileSystem.exists(folder.path / "pending.json.old"))
    }

    /// When the finished file isn't right, the song stays as it was.
    @Test func finishedFileIsCheckedFirst() throws {
        for (name, extra) in [("v2.3.mp3", 0), ("untagged.mp3", 100)] {
            let path = Fixture.copy(name, to: folder)
            let tags = try MP3Tags(OpenFile(reading: path), picturesToo: true)
            let head = [UInt8](zeros: tags.sound.lowerBound + extra)
            #expect(throws: Refusal.self) {
                try writer.write(path, head: head, sound: tags.sound, tail: []) { file in
                    #expect(read(file).starts(with: head))
                    throw Refusal("no")
                }
            }
            #expect(read(path) == Fixture.bytes(name))
            #expect(!writer.isInterrupted)
        }
    }

    @Test func unfinishedDownloadsOfOtherProgramsStay() throws {
        let path = Fixture.copy("untagged.mp3", to: folder)
        write([1, 2, 3], to: path + ".part")
        _ = try Tags.edit(path, Edit(title: "New"), with: writer)
        #expect(read(path + ".part") == [1, 2, 3])
    }

    @Test func damagedNoteDoesNotBlockTheApp() throws {
        write([], to: folder.path / "pending.json")
        #expect(try writer.recover() == nil)
        #expect(!FileSystem.exists(folder.path / "pending.json"))
    }

    @Test func pictures() {
        #expect(JPEG(Fixture.cover)?.suitsEcho == true)
        #expect(JPEG(Fixture.bytes("too-big.jpg"))?.suitsEcho == false)
        #expect(JPEG(Fixture.bytes("cover.png")) == nil)
        var progressive = Fixture.cover
        progressive[progressive.firstRange(of: [0xFF, 0xC0])!.lowerBound + 1] = 0xC2
        #expect(JPEG(progressive)?.suitsEcho == false, "the Echo can't show progressive pictures")
    }
}

/// The same "random" numbers every time, so that a failure can be repeated.
struct SeededNumbers: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
