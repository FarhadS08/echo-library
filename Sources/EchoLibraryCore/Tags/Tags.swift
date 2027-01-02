import Foundation

/// What a song file says about itself.
public struct Details: Equatable, Codable, Sendable {
    public var title = ""
    public var artist = ""
    /// Who the whole album is by. On albums with many artists this is what keeps the songs together.
    public var albumArtist = ""
    public var album = ""
    public var year = ""
    public var genre = ""
    /// Only read from M4A files. Own rules can use it, see `LibraryRules.identity(of:)`.
    public var comment = ""
    public var disc = 0
    public var track = 0
    public var seconds = 0
    public var cover: CoverPlace?
    /// False when this kind of file, or this one file, can be shown and played but not edited.
    public var isEditable = true

    /// The number at the start of a text such as "3/12".
    static func number(_ text: String) -> Int { Int(text.prefix { $0.isNumber }.prefix(4)) ?? 0 }

    /// Takes over what is still empty here.
    mutating func fill(from other: Details) {
        for field in [\Details.title, \.artist, \.albumArtist, \.album, \.year, \.genre] where self[keyPath: field].isEmpty {
            self[keyPath: field] = other[keyPath: field]
        }
        if track == 0 { track = other.track }
        if disc == 0 { disc = other.disc }
        cover = cover ?? other.cover
    }
}

/// Where the cover picture is inside the song file, so that lists don't have to keep pictures in memory.
public struct CoverPlace: Equatable, Hashable, Codable, Sendable {
    public var offset: Int
    public var length: Int
    /// Some old MP3 files have extra bytes inside the picture that have to be taken out again.
    public var isPadded = false

    public func read(from path: String) -> Data? {
        guard let file = try? OpenFile(reading: path), let bytes = try? file.read(at: offset, count: length) else { return nil }
        return Data(isPadded ? ID3.withoutPadding(bytes) : bytes)
    }

    func content(in bytes: [UInt8]) -> [UInt8] {
        let stored = Array(bytes[offset..<offset + length])
        return isPadded ? ID3.withoutPadding(stored) : stored
    }
}

/// New values for a song. What is nil stays as it is.
public struct Edit: Equatable, Codable, Sendable {
    public var title: String?
    public var artist: String?
    public var album: String?
    /// Empty takes the year away.
    public var year: String?
    /// A JPEG picture.
    public var cover: [UInt8]?
    /// The window has no field for it. Only rules set it.
    package var genre: String?
    /// Who the album is by, when that changes together with the artist. `Library` decides about it, because it knows the whole album.
    package var albumArtist: String?

    public init(
        title: String? = nil, artist: String? = nil, album: String? = nil, year: String? = nil, cover: [UInt8]? = nil
    ) {
        self.title = title
        self.artist = artist
        self.album = album
        self.year = year
        self.cover = cover
    }
    public var isEmpty: Bool { self == Edit() }
}

/// The kinds of files the Echo plays.
enum AudioFormat: String, CaseIterable {
    case mp3, flac, m4a, m4b, ogg, opus, wav, wma, ape, dsf, dff

    init?(path: String) { self.init(rawValue: path.nameAndEnding.ending.dropFirst().lowercased()) }

    var tags: SongTags.Type? {
        switch self {
        case .mp3: MP3Tags.self
        case .flac: FLACTags.self
        case .m4a, .m4b: M4ATags.self
        default: nil
        }
    }
}

/// One entry of a tag, for example the title, exactly as it is stored.
struct TagItem: Equatable {
    var key: String
    var bytes: [UInt8]
}

/// New entries for some keys. An empty list takes the entry out. Applying a change gives back the change that undoes it.
typealias TagChange = [String: [[UInt8]]]

/// The details around the sound of one file.
///
/// Every format is handled in the same way: the tag is taken apart into entries, only the entries that were edited are replaced, and all
/// others (lyrics, ratings, replay gain and whatever other programs wrote) go back in exactly as they were.
protocol SongTags {
    init(_ file: OpenFile, picturesToo: Bool) throws
    var items: [TagItem] { get set }
    /// The part of the file that is the sound. It never changes.
    var sound: Range<Int> { get }
    var details: Details { get }
    func change(for edit: Edit) throws -> TagChange
    /// Everything in front of the sound and behind it, with the current items.
    func encoded() throws -> (head: [UInt8], tail: [UInt8])
}

extension SongTags {
    func first(_ key: String) -> [UInt8]? { items.first { $0.key == key }?.bytes }

    mutating func apply(_ change: TagChange) -> TagChange {
        let old = change.keys.reduce(into: TagChange()) { old, key in old[key] = items.filter { $0.key == key }.map(\.bytes) }
        var new: [TagItem] = []
        var done: Set<String> = []
        for item in items {
            guard let values = change[item.key] else {
                new.append(item)
                continue
            }
            if done.insert(item.key).inserted { new += values.map { TagItem(key: item.key, bytes: $0) } }
        }
        for key in change.keys.sorted() where !done.contains(key) { new += change[key]!.map { TagItem(key: key, bytes: $0) } }
        items = new
        return old
    }
}

/// Reads and changes the details of song files of every kind.
enum Tags {
    static let cover = "cover"

    static func isSong(_ name: String) -> Bool { AudioFormat(path: name) != nil }

    /// Sound files that the Echo doesn't play. The person should know that they are left out.
    static func isOtherSound(_ name: String) -> Bool { otherSounds.contains(name.nameAndEnding.ending.lowercased()) }
    private static let otherSounds: Set = [
        ".aac", ".aa", ".aax", ".aif", ".aifc", ".aiff", ".caf", ".m4p", ".mka", ".mp2", ".mpc", ".oga", ".tta", ".wv",
    ]

    static func details(of path: String) throws -> Details {
        guard let format = AudioFormat(path: path) else { throw TagError.unsupported("this kind of file") }
        let file = try OpenFile(reading: path)
        guard let tags = format.tags else { return try OtherFormats.details(of: file, format) }
        return try tags.init(file, picturesToo: false).details
    }

    /// The part of the file that stays the same whatever is edited.
    static func sound(of path: String) throws -> Range<Int> {
        let file = try OpenFile(reading: path)
        guard let format = AudioFormat(path: path)?.tags else { return 0..<file.size }
        return try format.init(file, picturesToo: false).sound
    }

    /// - Parameter keep: Gets the change that brings the old details back, before anything is written.
    /// - Returns: The same change.
    @discardableResult static func edit(
        _ path: String, _ edit: Edit, with writer: SongWriter, keep: (TagChange) throws -> Void = { _ in }
    ) throws -> TagChange {
        guard let format = AudioFormat(path: path)?.tags else { throw TagError.unsupported("this kind of file") }
        return try write(path, format, writer, keep) { try $0.change(for: edit) }
    }

    /// Gives a new M4A file its first details.
    static func describe(_ path: String, as details: Details, cover: [UInt8]?, with writer: SongWriter) throws {
        _ = try write(path, M4ATags.self, writer, { _ in }, { _ in M4ATags.entries(for: details, cover: cover) })
    }

    static func undo(_ path: String, _ change: TagChange, with writer: SongWriter) throws {
        guard !change.isEmpty, let format = AudioFormat(path: path)?.tags else { return }
        let nothing = { (_: TagChange) in }
        _ = try write(path, format, writer, nothing, { _ in change })
    }

    private static func write(
        _ path: String, _ format: SongTags.Type, _ writer: SongWriter, _ keep: (TagChange) throws -> Void,
        _ change: (SongTags) throws -> TagChange
    ) throws -> TagChange {
        var tags = try format.init(OpenFile(reading: path), picturesToo: true)
        guard tags.details.isEditable else { throw TagError.unsupported("the details of this file") }
        let before = tags.items
        let old = tags.apply(try change(tags))
        if tags.items == before { return old }
        try keep(old)
        let (head, tail) = try tags.encoded()
        try writer.write(path, head: head, sound: tags.sound, tail: tail) { file in
            let new = try format.init(OpenFile(reading: file), picturesToo: true)
            guard new.items.sorted(by: order) == tags.items.sorted(by: order), new.sound == head.count..<head.count + tags.sound.count
            else { throw TagError.unsupported("the way the details are stored in this file") }
        }
        return old
    }
    private static func order(_ a: TagItem, _ b: TagItem) -> Bool {
        a.key != b.key ? a.key < b.key : a.bytes.lexicographicallyPrecedes(b.bytes)
    }

    /// A name for the sound that stays the same when the file is edited, renamed or copied.
    ///
    /// It is made from the length of the sound and two pieces of it. FLAC files already bring a checksum of their sound.
    static func fingerprint(of path: String) throws -> String {
        let file = try OpenFile(reading: path)
        var sound = 0..<file.size
        if let format = AudioFormat(path: path)?.tags, let tags = try? format.init(file, picturesToo: false) {
            if let known = (tags as? FLACTags)?.checksum { return "flac-" + known }
            sound = tags.sound
        }
        let piece = 1 << 16
        let middle = sound.lowerBound + sound.count / 2
        return try Checksum.hex(
            [UInt8](big: sound.count, 8) + file.read(at: sound.lowerBound, count: min(piece, sound.count))
                + file.read(at: middle, count: min(piece, sound.upperBound - middle)))
    }
}
