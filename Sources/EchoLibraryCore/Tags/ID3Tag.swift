import Foundation

/// One ID3 tag, taken apart. MP3 files begin with one. FLAC, WAV and DSF files can have one, too.
struct ID3Tag {
    let version: Int
    var items: [TagItem] = []
    private(set) var cover: CoverPlace?
    /// A damaged tag can be shown as far as it makes sense, but it can't be written again.
    private(set) var isDamaged = false
    /// The length in the file, with everything around the entries.
    let length: Int

    private var names: ID3.Names { .version(version) }

    /// The bytes of the tag at this place, or nil when there is none.
    static func bytes(in file: OpenFile, at start: Int) throws -> [UInt8]? {
        let head = try file.read(at: start, count: 10)
        guard head.count == 10, head.hasPrefix("ID3"), !head[6...].contains(where: { $0 > 0x7F }) else { return nil }
        let hasFooter = head[3] == 4 && head[5] & 0x10 != 0
        let length = 10 + head[6...].sevenBit + (hasFooter ? 10 : 0)
        guard start + length <= file.size else { throw TagError.damaged("the tag is longer than the file") }
        return try file.read(at: start, count: length)
    }

    /// - Parameter place: Where these bytes are in the file.
    init(_ bytes: [UInt8], at place: Int) {
        let version = Int(bytes[3])
        let flags = bytes[5]
        length = bytes.count
        guard (2...4).contains(version), version != 2 || flags & 0x40 == 0 else {
            self.version = 3
            isDamaged = true
            return
        }
        self.version = version
        read(Array(bytes[10..<10 + bytes[6..<10].sevenBit]), flags: flags, at: place + 10)
    }

    /// - Returns: Nil when there is no tag at this place.
    init?(in file: OpenFile, at start: Int) throws {
        guard let bytes = try Self.bytes(in: file, at: start) else { return nil }
        self.init(bytes, at: start)
    }

    /// The front cover, when these are the bytes of the whole tag.
    private func picture(in bytes: [UInt8]) -> [UInt8]? {
        cover.map { $0.content(in: bytes) }
    }

    /// - Parameter place: Where these bytes are in the file.
    private mutating func read(_ whole: [UInt8], flags: UInt8, at place: Int) {
        let isPadded = flags & 0x80 != 0
        let hasExtraHeader = flags & 0x40 != 0
        var body = isPadded && version < 4 ? ID3.withoutPadding(whole) : whole
        var dropped = 0
        if hasExtraHeader, body.count >= 4 {
            dropped = min(body.count, version == 4 ? body[..<4].sevenBit : 4 + body[..<4].bigEndian)
            body = Array(body[dropped...])
        }
        var (frames, isClean) = ID3.frames(in: body, version: version, sevenBitSizes: version == 4)
        if version == 4, !isClean {  // early versions of iTunes wrote the sizes in the wrong form
            let other = ID3.frames(in: body, version: 4, sevenBitSizes: false)
            if other.isClean { (frames, isClean) = other }
        }
        isDamaged = !isClean

        var pictures: [(item: Int, kind: UInt8, place: CoverPlace?)] = []
        for frame in frames {
            var bytes = Array(body[(frame.data.lowerBound - ID3.headerLength(version))..<frame.data.upperBound])
            if version == 4 {
                bytes.replaceSubrange(4..<8, with: [UInt8](sevenBit: frame.data.count))
                if isPadded { bytes[9] |= 0x02 }  // from now on every frame says so itself
            }
            if frame.name == names.picture, let content = ID3.content(of: bytes, version: version),
                let picture = ID3.picture(in: content, version: version)
            {
                let packing = ID3.Packing(bytes, version: version)
                let start = frame.data.lowerBound + packing.skip
                var cover: CoverPlace?
                if packing.isPadded {
                    let stored = Array(body[start..<frame.data.upperBound])
                    let from = ID3.paddedPosition(of: picture.start, in: stored)
                    cover = CoverPlace(offset: place + dropped + start + from, length: stored.count - from, isPadded: true)
                } else if isPadded, version < 4 {
                    let from = ID3.paddedPosition(of: dropped + start + picture.start, in: whole)
                    let to = ID3.paddedPosition(of: dropped + frame.data.upperBound, in: whole)
                    cover = CoverPlace(offset: place + from, length: to - from, isPadded: true)
                } else if !packing.isCompressed {
                    cover = CoverPlace(offset: place + dropped + start + picture.start, length: content.count - picture.start)
                }
                pictures.append((items.count, picture.kind, cover))
            }
            items.append(TagItem(key: frame.name, bytes: bytes))
        }
        if let front = pictures.first(where: { $0.kind == 3 }) ?? pictures.first {
            items[front.item].key = Tags.cover
            cover = front.place
        }
    }

    // MARK: details

    func text(_ name: String?) -> String {
        for item in items where item.key == name {
            if let content = ID3.content(of: item.bytes, version: version) {
                let text = ID3.text(of: content)
                if !text.isEmpty { return text }
            }
        }
        return ""
    }

    var details: Details {
        var d = Details()
        d.title = text(names.title)
        d.artist = text(names.artist)
        d.albumArtist = text(names.albumArtist)
        d.album = text(names.album)
        d.genre = Genres.readable(text(names.genre))
        d.year = String((text(names.year).isEmpty ? text(names.otherYear) : text(names.year)).prefix(10))
        d.track = Details.number(text(names.track))
        d.disc = Details.number(text(names.disc))
        d.cover = cover
        return d
    }

    // MARK: several tags

    /// Some files have two tags in a row, and programs read one or the other. Whatever the first one doesn't have is taken from the second.
    mutating func merge(_ other: ID3Tag) {
        guard other.version == version else {
            isDamaged = isDamaged || !other.items.isEmpty  // written in another way, so they can't become one
            return
        }
        isDamaged = isDamaged || other.isDamaged
        if cover == nil { cover = other.cover }
        let keys = Set(items.map(\.key))
        for item in other.items where !items.contains(where: { $0.bytes == item.bytes }) {
            let isPlainText = item.key.hasPrefix("T") && !item.key.hasPrefix("TXX")
            if isPlainText, keys.contains(item.key) { continue }
            let isSecondCover = item.key == Tags.cover && keys.contains(Tags.cover)
            items.append(isSecondCover ? TagItem(key: names.picture, bytes: item.bytes) : item)
        }
    }

    /// Takes the usual details out of a tag that is in the wrong kind of file.
    /// - Returns: The tag with everything else, or nil when nothing is left.
    func withoutDetails(_ bytes: [UInt8]) throws -> (tag: [UInt8]?, cover: [UInt8]?) {
        if isDamaged { return (bytes, nil) }
        let known =
            [names.title, names.artist, names.albumArtist, names.album, names.genre, names.year, names.track, names.disc, Tags.cover]
            + names.staleTitle + names.staleArtist + names.staleAlbum + names.staleYear
        let rest = items.filter { !known.contains($0.key) }.flatMap(\.bytes)
        return (rest.isEmpty ? nil : try Self.encoded(rest, version: version, room: rest.count), picture(in: bytes))
    }

    /// The tag with all its entries and some room behind them.
    static func encoded(_ frames: [UInt8], version: Int, room: Int) throws -> [UInt8] {
        guard room < 1 << 28 else { throw TagError.unsupported("a picture of this size") }
        return Array("ID3".utf8) + [UInt8(version), 0, 0] + [UInt8](sevenBit: room) + frames + [UInt8](zeros: room - frames.count)
    }
}
