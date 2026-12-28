import EchoLibraryCore
import Foundation

/// What the lists show of a song. Files that don't say who made them get a readable name instead of an empty line.
extension Song {
    static let unknownArtist = "Unknown artist"
    static let unknownAlbum = "Unknown album"

    var artist: String { details.artist.isEmpty ? Self.unknownArtist : details.artist }
    var album: String { details.album.isEmpty ? Self.unknownAlbum : details.album }
    var year: String { details.year }
    var seconds: Int { details.seconds }
    var isLocked: Bool { lock != nil }
    var isEditable: Bool { !isLocked && details.isEditable }
    var cover: CoverSource? { details.cover.map { CoverSource(file: file, place: $0, changed: changed) } }

    /// Podium sorts songs into albums by the name of the album and who the whole album is by, and so does this app.
    var albumArtist: String { details.albumArtist.isEmpty ? artist : details.albumArtist }
    var albumID: String { album + "\u{1}" + albumArtist }

    /// The order of the songs inside an album.
    var trackOrder: (Int, Int) { (details.disc, details.track) }
}

/// One cover picture inside a song file.
struct CoverSource: Hashable {
    var file: String
    var place: CoverPlace
    /// The time of the last change, so that a new cover is not mistaken for the old one.
    var changed: Double
}

struct Album: Identifiable, Equatable {
    var id: String
    var name: String
    var artist: String
    var cover: CoverSource?
    var songCount: Int

    static func name(of id: String) -> String { String(id.prefix { $0 != "\u{1}" }) }
}

// MARK: texts

/// For searching: capital letters and accents don't matter.
func searchForm(_ text: String) -> String {
    text.folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: nil)
        .replacingOccurrences(of: "ı", with: "i")
        .replacingOccurrences(of: "ə", with: "e")
}

/// Compares names the way the Finder does. Nil when they are the same, so that the next criterion can decide.
func isBefore(_ a: String, _ b: String) -> Bool? {
    let order = a.localizedStandardCompare(b)
    return order == .orderedSame ? nil : order == .orderedAscending
}

func isBefore(_ a: (Int, Int), _ b: (Int, Int)) -> Bool? { a == b ? nil : a < b }

/// "1 song", "2 songs"
func counted(_ count: Int, _ noun: String) -> String { "\(count.formatted()) \(noun)\(count == 1 ? "" : "s")" }

/// "3:07" or "1:02:45"
func clock(_ seconds: Int) -> String {
    seconds >= 3600
        ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
        : String(format: "%d:%02d", seconds / 60, seconds % 60)
}

func fileSize(_ bytes: Int) -> String { Int64(bytes).formatted(.byteCount(style: .file)) }

/// "Rock/Live" as "Rock › Live"
func readable(folder: String) -> String { folder.isEmpty ? "Not in a folder" : folder.replacingOccurrences(of: "/", with: " › ") }
