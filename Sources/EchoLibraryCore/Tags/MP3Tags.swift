import Foundation

/// MP3 files: an ID3 tag (version 2.2, 2.3 or 2.4) in front of the sound, and sometimes an older ID3v1 or APE tag behind it.
///
/// The version of the tag stays the same. Edited values are also corrected in the older tags, because some programs prefer those.
struct MP3Tags: SongTags {
    var items: [TagItem] = []
    let sound: Range<Int>
    private(set) var details: Details
    /// 0 when the file has no ID3v2 tag yet.
    private let version: Int
    /// The details come from the old tag at the end of the file, because the first one doesn't have any.
    private let hasOldDetails: Bool
    /// ID3 entries have capital letters, so these keys can't be mixed up with them.
    static let ape = "ape", old = "id3v1"
    private static let spareRoom = 2048

    init(_ file: OpenFile, picturesToo: Bool) throws {
        var tag = try ID3Tag(in: file, at: 0)
        var start = tag?.length ?? 0
        while let next = try ID3Tag(in: file, at: start) {
            tag?.merge(next)
            start += next.length
        }
        let (tail, end) = try Self.oldTags(in: file, from: start)
        version = tag?.version ?? 0
        sound = start..<end
        items = (tag?.items ?? []) + tail
        details = tag?.details ?? Details()
        details.isEditable = tag?.isDamaged != true

        let old = tail.first { $0.key == Self.old }?.bytes
        hasOldDetails = old != nil && [details.title, details.artist, details.album, details.year].allSatisfy(\.isEmpty)
        if let old, hasOldDetails { readOldDetails(old) }
        guard let seconds = try MP3Sound.seconds(in: file, sound: sound) else { throw TagError.damaged("there is no MP3 sound in it") }
        details.seconds = seconds
    }

    // MARK: reading

    /// The tags behind the sound: APE, and the 128 bytes of ID3v1. Some files have them more than once.
    private static func oldTags(in file: OpenFile, from start: Int) throws -> ([TagItem], end: Int) {
        var end = file.size
        var items: [TagItem] = []
        while true {
            if end - start >= 128 {
                let last = try file.read(at: end - 128, count: 128)
                if last.hasPrefix("TAG") {
                    items.insert(TagItem(key: old, bytes: last), at: 0)
                    end -= 128
                    continue
                }
            }
            guard let tag = try APETag.bytes(in: file, endingAt: end), tag.count <= end - start else { return (items, end) }
            items.insert(TagItem(key: ape, bytes: tag), at: 0)
            end -= tag.count
        }
    }

    private mutating func readOldDetails(_ old: [UInt8]) {
        func part(_ range: Range<Int>) -> String { ID3.latin(old[range]).trimmingCharacters(in: .whitespaces) }
        details.title = part(3..<33)
        details.artist = part(33..<63)
        details.album = part(63..<93)
        details.year = part(93..<97)
        if old[125] == 0, details.track == 0 { details.track = Int(old[126]) }
        if details.genre.isEmpty { details.genre = Genres.name(Int(old[127])) }
    }

    // MARK: changing

    func change(for edit: Edit) throws -> TagChange {
        var change = TagChange()
        let version = version == 0 ? 3 : version
        let names = ID3.Names.version(version)
        func set(_ name: String, _ text: String) { change[name] = text.isEmpty ? [] : [ID3.textFrame(name, text, version: version)] }
        if hasOldDetails {  // otherwise the first new text would hide all the old ones
            let track = details.track > 0 ? String(details.track) : ""
            for (name, text) in [
                (names.title, details.title), (names.artist, details.artist), (names.album, details.album), (names.year, details.year),
                (names.genre, details.genre), (names.track, track),
            ] where !text.isEmpty && first(name) == nil { set(name, text) }
        }
        if let title = edit.title {
            set(names.title, title)
            for name in names.staleTitle { change[name] = [] }
        }
        if let artist = edit.artist {
            set(names.artist, artist)
            for name in names.staleArtist { change[name] = [] }
        }
        if let band = edit.albumArtist, first(names.albumArtist) != nil { set(names.albumArtist, band) }
        if let album = edit.album {
            set(names.album, album)
            for name in names.staleAlbum { change[name] = [] }
        }
        if let year = edit.year {
            set(names.year, version == 4 ? year : String(year.prefix(4)))
            for name in names.staleYear { change[name] = [] }
        }
        if let genre = edit.genre { set(names.genre, genre) }
        if let cover = edit.cover { change[Tags.cover] = [ID3.pictureFrame(cover, version: version)] }
        for item in items where item.key == Self.old { change[Self.old, default: []].append(Self.corrected(item.bytes, edit)) }
        for item in items where item.key == Self.ape {
            change[Self.ape, default: []] += APETag(item.bytes).without(Self.oldNames(of: edit)).map { [$0] } ?? []
        }
        return change
    }

    private static func corrected(_ old: [UInt8], _ edit: Edit) -> [UInt8] {
        var new = old
        for (text, range) in [(edit.title, 3..<33), (edit.artist, 33..<63), (edit.album, 63..<93), (edit.year, 93..<97)] {
            guard let text else { continue }
            let letters = text.unicodeScalars.map { $0.value < 256 ? UInt8($0.value) : UInt8(ascii: "?") }.prefix(range.count)
            new.replaceSubrange(range, with: letters + [UInt8](zeros: range.count - letters.count))
        }
        return new
    }

    /// The entries of an APE tag that would go on showing the old details.
    private static func oldNames(of edit: Edit) -> Set<String> {
        var names: Set<String> = []
        if edit.title != nil { names.insert("title") }
        if edit.artist != nil { names.insert("artist") }
        if edit.albumArtist != nil { names.formUnion(["album artist", "albumartist"]) }
        if edit.album != nil { names.insert("album") }
        if edit.year != nil { names.insert("year") }
        if edit.genre != nil { names.insert("genre") }
        if edit.cover != nil { names.insert("cover art (front)") }
        return names
    }

    func encoded() throws -> (head: [UInt8], tail: [UInt8]) {
        let behind: Set = [Self.ape, Self.old]
        let frames = items.filter { !behind.contains($0.key) }.flatMap(\.bytes)
        let tail = items.filter { behind.contains($0.key) }.flatMap(\.bytes)
        if frames.isEmpty { return ([], tail) }
        let room = sound.lowerBound - 10 >= frames.count ? sound.lowerBound - 10 : frames.count + Self.spareRoom
        return (try ID3Tag.encoded(frames, version: version == 0 ? 3 : version, room: room), tail)
    }
}
