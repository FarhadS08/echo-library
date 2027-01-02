import Foundation

/// M4A and M4B files (AAC and Apple Lossless): boxes inside boxes. "moov" describes the file and holds the tag, "mdat" is the sound.
///
/// "moov" also lists where every piece of the sound is in the file. When the sound moves, that list has to be corrected.
struct M4ATags: SongTags {
    var items: [TagItem] = []
    let sound: Range<Int>
    private(set) var details = Details()

    private struct Box {
        var kind: String
        var range: Range<Int>
        var header = 8
    }
    /// All boxes of the file, in order, with "moov" at `moovIndex`.
    private let boxes: [Box]
    private let moovIndex: Int
    private let moov: [UInt8]
    private let before: [UInt8], after: [UInt8]  // the file in front of the sound and behind it

    /// Free room behind the tag, so that the next edit doesn't have to write the whole file again. An edit never uses up the last of it.
    private static let spareRoom = 2048, leastRoom = 512
    private enum Key {
        static let title = "©nam", artist = "©ART", albumArtist = "aART", album = "©alb", grouping = "©grp", year = "©day", genre = "©gen",
            comment = "©cmt", track = "trkn", disc = "disk", cover = "covr"
    }

    init(_ file: OpenFile, picturesToo: Bool) throws {
        let size = file.size
        var boxes: [Box] = []
        var at = 0
        while at < size {
            let head = try file.read(at: at, count: 16)
            var length = head.prefix(4).bigEndian
            var header = 8
            if length == 1, head.count == 16 {
                length = head[8...].bigEndian
                header = 16
            }
            if length == 0 { length = size - at }  // up to the end of the file
            guard head.count >= 8, length >= header, length <= size - at else {
                // Something behind a complete song, for example a tag that another program put there. It stays where it is.
                if boxes.contains(where: { $0.kind == "moov" }), boxes.contains(where: { $0.kind == "mdat" }) { break }
                throw TagError.damaged("the file is cut off")
            }
            boxes.append(Box(kind: Self.name(head[4..<8]), range: at..<at + length, header: header))
            at += length
        }
        let sounds = boxes.filter { $0.kind == "mdat" }
        guard boxes.first?.kind == "ftyp", let moovIndex = boxes.firstIndex(where: { $0.kind == "moov" }),
            let largest = sounds.max(by: { $0.range.count < $1.range.count })
        else { throw TagError.damaged("not an M4A file") }
        self.boxes = boxes
        self.moovIndex = moovIndex
        sound = largest.range.lowerBound + largest.header..<largest.range.upperBound
        moov = try file.read(at: boxes[moovIndex].range.lowerBound, count: boxes[moovIndex].range.count)
        before = picturesToo ? try file.read(at: 0, count: sound.lowerBound) : []
        after = picturesToo ? try file.read(at: sound.upperBound, count: size - sound.upperBound) : []

        let plainFile =
            sounds.count == 1 && boxes.filter { $0.kind == "moov" }.count == 1 && !boxes.contains { $0.kind == "moof" }
            && boxes[moovIndex].header == 8
        details.isEditable = plainFile
        do { try readItems(at: boxes[moovIndex].range.lowerBound) } catch {
            items = []
            details.isEditable = false
        }
        if plainFile { details.isEditable = details.isEditable && (try? moved(moov, by: 0)) != nil }
        details.title = text(Key.title)
        details.artist = text(Key.artist)
        details.albumArtist = text(Key.albumArtist)
        details.album = text(Key.album)
        details.year = String(text(Key.year).prefix(10))
        details.genre = text(Key.genre)
        details.comment = text(Key.comment)
        if details.genre.isEmpty, let old = first("gnre"), old.count >= 26 { details.genre = Genres.name(old[24..<26].bigEndian - 1) }
        if let track = first(Key.track), track.count >= 28 { details.track = track[26..<28].bigEndian }
        if let disc = first(Key.disc), disc.count >= 28 { details.disc = disc[26..<28].bigEndian }
        details.seconds = seconds()
    }

    /// Box names are four bytes. The sign © is one byte here and not two as in ordinary text.
    private static func name(_ bytes: some Sequence<UInt8>) -> String { String(String.UnicodeScalarView(bytes.map { Unicode.Scalar($0) })) }
    private static func bytes(of name: String) -> [UInt8] { name.unicodeScalars.map { UInt8($0.value) } }
    static func box(_ kind: String, _ content: [UInt8]) -> [UInt8] { [UInt8](big: content.count + 8) + bytes(of: kind) + content }

    private static func boxes(in bytes: [UInt8], _ range: Range<Int>) throws -> [Box] {
        var found: [Box] = []
        var at = range.lowerBound
        while at + 8 <= range.upperBound {
            let length = bytes[at..<at + 4].bigEndian
            if length == 0 { break }  // some programs end a list with an empty box
            guard length >= 8, at + length <= range.upperBound else { throw TagError.damaged("a box is longer than the one around it") }
            found.append(Box(kind: name(bytes[at + 4..<at + 8]), range: at..<at + length))
            at += length
        }
        return found
    }

    // MARK: reading

    /// moov > udta > meta > ilst. "meta" has four more bytes in front of its content.
    private static let path: [(kind: String, skip: Int)] = [("udta", 0), ("meta", 4), ("ilst", 0)]

    private mutating func readItems(at moovStart: Int) throws {
        var range = 8..<moov.count
        for step in Self.path {
            guard let next = try Self.boxes(in: moov, range).first(where: { $0.kind == step.kind }) else { return }  // no tag yet
            guard next.range.lowerBound + 8 + step.skip <= next.range.upperBound else { throw TagError.damaged("a box is too short") }
            if step.kind == "meta", moov[(next.range.lowerBound + 12)...].hasPrefix("hdlr") { throw TagError.unsupported("QuickTime tags") }
            range = next.range.lowerBound + 8 + step.skip..<next.range.upperBound
            if step.kind == "meta", let kind = try Self.handler(in: moov, range), kind != "mdir" {
                throw TagError.unsupported("\(kind) tags")
            }
        }
        for entry in try Self.boxes(in: moov, range) {
            items.append(TagItem(key: entry.kind, bytes: Array(moov[entry.range])))
            if entry.kind == Key.cover, details.cover == nil, entry.range.count > 24 {
                let start = entry.range.lowerBound + 8
                let length = moov[start..<start + 4].bigEndian - 16
                if length > 0, start + 16 + length <= entry.range.upperBound {
                    details.cover = CoverPlace(offset: moovStart + start + 16, length: length)
                }
            }
        }
    }

    /// The box "hdlr" says what kind of tag this is. The usual one, which iTunes made up, is called "mdir".
    private static func handler(in bytes: [UInt8], _ range: Range<Int>) throws -> String? {
        guard let box = try boxes(in: bytes, range).first(where: { $0.kind == "hdlr" })?.range else { return nil }
        return box.count >= 20 ? name(bytes[box.lowerBound + 16..<box.lowerBound + 20]) : ""
    }
    private static let usualHandler = box("hdlr", [UInt8](zeros: 8) + Array("mdirappl".utf8) + [UInt8](zeros: 9))

    private func text(_ key: String) -> String {
        guard let item = first(key), item.count >= 24 else { return "" }
        let end = min(item.count, 8 + max(16, item[8..<12].bigEndian))
        return String(decoding: item[24..<end], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func seconds() -> Int {
        guard let head = try? Self.boxes(in: moov, 8..<moov.count).first(where: { $0.kind == "mvhd" })?.range, head.count >= 40 else {
            return 0
        }
        let b = Array(moov[head])
        let isLong = b[8] == 1
        let scale = isLong ? b[28..<32].bigEndian : b[20..<24].bigEndian
        let length = isLong ? b[32..<40].bigEndian : b[24..<28].bigEndian
        return scale > 0 && length < 1 << 48 ? Int((Double(length) / Double(scale)).rounded()) : 0
    }

    // MARK: changing

    private static func entry(_ key: String, _ type: Int, _ value: [UInt8]) -> [UInt8] {
        box(key, box("data", [UInt8](big: type) + [UInt8](big: 0) + value))
    }

    /// All entries for a file that has none yet.
    static func entries(for details: Details, cover: [UInt8]?) -> TagChange {
        let texts = [
            Key.title: details.title, Key.artist: details.artist, Key.albumArtist: details.albumArtist, Key.album: details.album,
            Key.year: details.year, Key.genre: details.genre,
        ]
        var new = texts.filter { !$0.value.isEmpty }.reduce(into: TagChange()) { $0[$1.key] = [entry($1.key, 1, Array($1.value.utf8))] }
        if details.track > 0 { new[Key.track] = [entry(Key.track, 0, [UInt8](big: details.track) + [0, 0, 0, 0])] }
        if details.disc > 0 { new[Key.disc] = [entry(Key.disc, 0, [UInt8](big: details.disc) + [0, 0])] }
        if let cover { new[Key.cover] = [entry(Key.cover, 13, cover)] }
        return new
    }

    func change(for edit: Edit) throws -> TagChange {
        var change = TagChange()
        func set(_ key: String, _ text: String) { change[key] = text.isEmpty ? [] : [Self.entry(key, 1, Array(text.utf8))] }
        if let title = edit.title {
            set(Key.title, title)
            change["sonm"] = []
        }
        if let artist = edit.artist {
            set(Key.artist, artist)
            change["soar"] = []
        }
        if let band = edit.albumArtist {
            if first(Key.albumArtist) != nil { set(Key.albumArtist, band) }
            if first(Key.grouping) != nil, [details.artist, details.albumArtist].contains(text(Key.grouping)) { set(Key.grouping, band) }
        }
        if let album = edit.album {
            set(Key.album, album)
            change["soal"] = []
        }
        if let year = edit.year { set(Key.year, year) }
        if let genre = edit.genre {
            set(Key.genre, genre)
            change["gnre"] = []
        }
        if let cover = edit.cover {
            let old = items.filter { $0.key == Key.cover }.map(\.bytes)
            let others = try old.first.map { try Self.boxes(in: $0, 8..<$0.count).dropFirst().map(\.range) } ?? []
            let new = Self.box("data", [UInt8](big: 13) + [UInt8](big: 0) + cover)
            change[Key.cover] = [Self.box(Key.cover, new + others.flatMap { old[0][$0] })] + old.dropFirst()
        }
        return change
    }

    /// The bytes with one child box replaced, or added at the end when there is none yet.
    private static func replacing(_ kind: String, in bytes: [UInt8], from start: Int, with new: (_ old: [UInt8]?) throws -> [UInt8]) throws
        -> [UInt8]
    {
        let children = try boxes(in: bytes, start..<bytes.count)
        let end = children.last?.range.upperBound ?? start
        let old = children.first { $0.kind == kind }?.range ?? end..<end
        return try Array(bytes[..<old.lowerBound]) + new(old.isEmpty ? nil : Array(bytes[old])) + Array(bytes[old.upperBound...])
    }

    private func newMoov() throws -> [UInt8] {
        let list = Self.box("ilst", items.flatMap(\.bytes))
        func sized(_ bytes: [UInt8]) -> [UInt8] { [UInt8](big: bytes.count) + bytes[4...] }
        return try sized(
            Self.replacing("udta", in: moov, from: 8) { udta in
                try sized(
                    Self.replacing("meta", in: udta ?? Self.box("udta", []), from: 8) { old in
                        var meta = old ?? Self.box("meta", [0, 0, 0, 0])
                        if try Self.handler(in: meta, 12..<meta.count) == nil { meta.insert(contentsOf: Self.usualHandler, at: 12) }
                        return try sized(Self.replacing("ilst", in: meta, from: 12) { _ in list })
                    })
            })
    }

    /// The same description for sound that starts `distance` bytes later.
    private func moved(_ moov: [UInt8], by distance: Int) throws -> [UInt8] {
        var new = moov
        for track in try Self.boxes(in: moov, 8..<moov.count) where track.kind == "trak" {
            var range = track.range.lowerBound + 8..<track.range.upperBound
            for kind in ["mdia", "minf", "stbl"] {
                guard let next = try Self.boxes(in: moov, range).first(where: { $0.kind == kind })?.range else {
                    throw TagError.damaged("the list of the sound is missing")
                }
                range = next.lowerBound + 8..<next.upperBound
            }
            for table in try Self.boxes(in: moov, range) where table.kind == "stco" || table.kind == "co64" {
                let width = table.kind == "stco" ? 4 : 8
                let start = table.range.lowerBound + 16
                guard start <= table.range.upperBound else { throw TagError.damaged("the list of the sound is cut off") }
                let count = moov[start - 4..<start].bigEndian
                guard start + count * width <= table.range.upperBound else { throw TagError.damaged("the list of the sound is cut off") }
                for i in 0..<count {
                    let at = start + i * width
                    let place = moov[at..<at + width].bigEndian
                    guard place >= sound.lowerBound, place <= sound.upperBound else {
                        throw TagError.unsupported("sound outside of the main part")
                    }
                    guard width == 8 || place + distance < 1 << 32 else { throw TagError.unsupported("a file of this size") }
                    if distance != 0 { new.replaceSubrange(at..<at + width, with: [UInt8](big: place + distance, width)) }
                }
            }
        }
        return new
    }

    func encoded() throws -> (head: [UInt8], tail: [UInt8]) {
        let new = try newMoov()
        let here = boxes[moovIndex].range
        let size = sound.upperBound + after.count
        let next =
            moovIndex + 1 < boxes.count && ["free", "skip"].contains(boxes[moovIndex + 1].kind)
            ? boxes[moovIndex + 1].range : here.upperBound..<here.upperBound
        let old = here.lowerBound..<next.upperBound
        let spare = old.count - new.count
        let isFine = spare >= Self.leastRoom || spare >= next.count && (spare == 0 || spare >= 8)

        if isFine {  // it fits where the old one is
            let block = new + (spare > 0 ? Self.box("free", [UInt8](zeros: spare - 8)) : [])
            if old.upperBound <= sound.lowerBound { return (before[..<old.lowerBound] + block + before[old.upperBound...], after) }
            let start = old.lowerBound - sound.upperBound
            return (before, after[..<start] + block + after[(start + old.count)...])
        }
        // Otherwise everything is written again, with the description in front, where players find it at once.
        let first = boxes[0].range.upperBound
        func rest(_ range: Range<Int>, _ bytes: [UInt8], from start: Int) -> [UInt8] {
            range.isEmpty ? [] : bytes.indices.filter { !old.contains($0 + start) && $0 + start >= first }.map { bytes[$0] }
        }
        let head = rest(0..<sound.lowerBound, before, from: 0)
        let tail = rest(sound.upperBound..<size, after, from: sound.upperBound)
        let start = first + new.count + Self.spareRoom + head.count
        return (
            Array(before[..<first]) + (try moved(new, by: start - sound.lowerBound)) + Self.box("free", [UInt8](zeros: Self.spareRoom - 8))
                + head, tail
        )
    }
}
