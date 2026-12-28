import Foundation

/// FLAC files: a row of blocks in front of the sound. One block holds the text, every picture has its own block.
struct FLACTags: SongTags {
    var items: [TagItem] = []
    private(set) var sound = 0..<0
    private(set) var details = Details()
    /// FLAC stores a checksum of the sound before it was packed. Nil when the program that made the file left it out.
    private(set) var checksum: String?
    private var info: [UInt8] = []
    private var vendor: [UInt8] = []

    private enum Kind { static let info = 0, padding = 1, text = 4, picture = 6 }
    private static let spareRoom = 4096
    /// Everything that is not a line of text has a key that starts with this character, because no name of a line can have it.
    private static let notText: Character = "\u{0}"
    private static let otherPicture = "\(notText)picture", id3 = "\(notText)id3"
    private static func key(_ kind: Int) -> String { "\(notText)\(kind)" }

    init(_ file: OpenFile, picturesToo: Bool) throws {
        let size = file.size
        var at = 0
        var info: [UInt8]?
        var isLast = false
        var pictures: [(item: Int, kind: Int, place: CoverPlace)] = []
        while let tag = try ID3Tag.bytes(in: file, at: at) {  // some programs put an MP3 tag in front of the file
            items.append(TagItem(key: Self.id3, bytes: tag))
            details.fill(from: ID3Tag(tag, at: at).details)
            at += tag.count
        }
        guard try file.read(at: at, count: 4).hasPrefix("fLaC") else { throw TagError.damaged("not a FLAC file") }
        at += 4
        while !isLast {
            let header = try file.read(at: at, count: 4)
            guard header.count == 4 else { throw TagError.damaged("the file is cut off") }
            let kind = Int(header[0] & 0x7F)
            let length = header[1...].bigEndian
            isLast = header[0] & 0x80 != 0
            at += 4
            guard kind != 127, at + length <= size else { throw TagError.damaged("a block is longer than the file") }
            switch kind {
            case Kind.info:
                // Zeros look like this block, too. A download that never finished can have millions of them.
                guard info == nil else { throw TagError.damaged("the file is cut off") }
                info = try file.read(at: at, count: length)
            case Kind.padding: break
            case Kind.text:
                let text = try VorbisText(file.read(at: at, count: length))
                vendor = text.vendor
                items += text.lines
            case Kind.picture:
                let bytes = try file.read(at: at, count: picturesToo ? length : min(length, 4096))
                if let (kind, start, count) = Self.picture(bytes), start + count <= length {
                    pictures.append((items.count, kind, CoverPlace(offset: at + start, length: count)))
                }
                items.append(TagItem(key: Self.otherPicture, bytes: bytes))
            default: items.append(TagItem(key: Self.key(kind), bytes: try file.read(at: at, count: length)))
            }
            at += length
        }
        guard let info, info.count >= 34 else { throw TagError.damaged("the first block is missing") }
        self.info = info
        sound = at..<size
        checksum = info[18..<34].isZero ? nil : info[18..<34].map { String($0 >> 4, radix: 16) + String($0 & 15, radix: 16) }.joined()

        var details = text.details
        if let front = pictures.first(where: { $0.kind == 3 }) ?? pictures.first {
            items[front.item].key = Tags.cover
            if front.place.length > 0 { details.cover = front.place }
        }
        details.fill(from: self.details)  // the FLAC's own text comes first
        self.details = details
        let packed = info[10..<18].bigEndian
        let rate = packed >> 44 & 0xFFFFF
        let samples = packed & 0xF_FFFF_FFFF
        self.details.seconds = rate > 0 ? Int((Double(samples) / Double(rate)).rounded()) : 0
    }

    private var text: VorbisText {
        VorbisText(vendor: vendor, lines: items.filter { $0.key.first != Self.notText && $0.key != Tags.cover })
    }

    /// The kind of the picture (3 is the front cover) and where it is inside the block.
    private static func picture(_ block: [UInt8]) -> (kind: Int, start: Int, count: Int)? {
        var reader = ByteReader(block)
        guard let kind = try? reader.big(), let mime = try? reader.big(), (try? reader.skip(mime)) != nil, let text = try? reader.big(),
            (try? reader.skip(text)) != nil,
            (try? reader.skip(16)) != nil, let count = try? reader.big()
        else { return nil }
        return (kind, reader.position, count)
    }

    private static func block(_ picture: [UInt8]) -> [UInt8] {
        let size = JPEG(picture)
        let mime = Array((picture.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "image/png" : "image/jpeg").utf8)
        let numbers = [size?.width ?? 0, size?.height ?? 0, 24, 0, picture.count]
        return [UInt8](big: 3) + [UInt8](big: mime.count) + mime + [UInt8](big: 0) + numbers.flatMap { [UInt8](big: $0) } + picture
    }

    // MARK: changing

    func change(for edit: Edit) throws -> TagChange {
        var change = try moveOutOfID3()
        func set(_ name: String, _ text: String) { change[name] = text.isEmpty ? [] : [VorbisText.line(name, text)] }
        if let title = edit.title {
            set("TITLE", title)
            change["TITLESORT"] = []
        }
        if let artist = edit.artist {
            set("ARTIST", artist)
            change["ARTISTSORT"] = []
            change["ARTISTS"] = []
        }
        if let band = edit.albumArtist {
            for name in ["ALBUMARTIST", "ALBUM ARTIST"] where first(name) != nil || change[name] != nil { set(name, band) }
        }
        if let album = edit.album {
            set("ALBUM", album)
            change["ALBUMSORT"] = []
        }
        if let year = edit.year {
            set("DATE", year)
            change["YEAR"] = []
        }
        if let genre = edit.genre { set("GENRE", genre) }
        if let cover = edit.cover { change[Tags.cover] = [Self.block(cover)] }
        return change
    }

    /// An ID3 tag doesn't belong into a FLAC file, and it would go on showing the old details. So everything that FLAC has a place for moves
    /// there. Other entries, such as the words of the song, stay in the ID3 tag.
    private func moveOutOfID3() throws -> TagChange {
        guard first(Self.id3) != nil else { return [:] }
        var change = TagChange()
        let own = text.details
        let all: [(name: String, own: String, text: String)] = [
            ("TITLE", own.title, details.title), ("ARTIST", own.artist, details.artist),
            ("ALBUMARTIST", own.albumArtist, details.albumArtist), ("ALBUM", own.album, details.album), ("GENRE", own.genre, details.genre),
            ("DATE", own.year, details.year), ("TRACKNUMBER", own.track > 0 ? "x" : "", details.track > 0 ? "\(details.track)" : ""),
            ("DISCNUMBER", own.disc > 0 ? "x" : "", details.disc > 0 ? "\(details.disc)" : ""),
        ]
        for (name, own, text) in all where own.isEmpty && !text.isEmpty { change[name] = [VorbisText.line(name, text)] }

        var rest: [[UInt8]] = []
        for item in items where item.key == Self.id3 {
            let (tag, cover) = try ID3Tag(item.bytes, at: 0).withoutDetails(item.bytes)
            if let cover, first(Tags.cover) == nil, change[Tags.cover] == nil { change[Tags.cover] = [Self.block(cover)] }
            if let tag { rest.append(tag) }
        }
        change[Self.id3] = rest
        return change
    }

    func encoded() throws -> (head: [UInt8], tail: [UInt8]) {
        let pictureKeys = [Tags.cover, Self.otherPicture]
        let front = items.filter { $0.key == Self.id3 }.flatMap(\.bytes)
        var blocks: [(kind: Int, bytes: [UInt8])] = [(Kind.info, info)]
        for item in items where item.key.first == Self.notText {
            if let kind = Int(item.key.dropFirst()) { blocks.append((kind, item.bytes)) }
        }
        blocks.append((Kind.text, text.encoded))
        blocks += items.filter { pictureKeys.contains($0.key) }.map { (Kind.picture, $0.bytes) }
        guard blocks.allSatisfy({ $0.bytes.count < 1 << 24 }) else { throw TagError.unsupported("a picture of this size") }
        var room = sound.lowerBound - front.count - 4 - blocks.reduce(0) { $0 + 4 + $1.bytes.count }
        if room != 0, !(4..<1 << 24).contains(room) { room = Self.spareRoom }
        if room > 0 { blocks.append((Kind.padding, [UInt8](zeros: room - 4))) }
        var head = front + Array("fLaC".utf8)
        for (i, block) in blocks.enumerated() {
            head += [UInt8(block.kind) | (i == blocks.count - 1 ? 0x80 : 0)] + [UInt8](big: block.bytes.count, 3) + block.bytes
        }
        return (head, [])
    }
}
