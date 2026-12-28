import Foundation

/// A playlist on the card, an .m3u or .m3u8 file. Every line that doesn't start with "#" is the place of a song.
struct CardList {
    /// The whole path of the list, and of the card it is on.
    let path: String
    let card: String
    private(set) var lines: [String]
    private let encoding: String.Encoding

    static func isList(_ name: String) -> Bool { [".m3u", ".m3u8"].contains(name.nameAndEnding.ending.lowercased()) }

    /// - Returns: Nil when there is no such file, or when it is much too large for a list.
    init?(_ path: String, on card: String) {
        guard let file = try? OpenFile(reading: path), file.size < 1 << 24, let bytes = try? file.read(at: 0, count: file.size) else {
            return nil
        }
        self.path = path
        self.card = card
        // Foundation would drop the invisible mark at the start of some files, so UTF-8 is read without it.
        let text = String(decoding: bytes, as: UTF8.self)
        if text.utf8.elementsEqual(bytes) {
            encoding = .utf8
            lines = Self.lines(text)
        } else {
            encoding = String(bytes: bytes, encoding: .windowsCP1252) == nil ? .isoLatin1 : .windowsCP1252
            lines = Self.lines(String(bytes: bytes, encoding: encoding)!)
        }
    }

    /// Swift counts "\r\n" as one character, so the text is taken apart by its scalars. The "\r" stays in the line.
    private static func lines(_ text: String) -> [String] {
        text.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private var bytes: [UInt8] {
        let text = lines.joined(separator: "\n")
        return text.data(using: encoding).map { [UInt8]($0) } ?? Array(text.utf8)
    }
    var checksum: String { Checksum.hex(bytes) }

    func save() throws { try FileSystem.save([(path, bytes)]) }

    /// The place in a line, or nil for an empty line or a comment.
    static func entry(_ line: String) -> String? {
        let text = line.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
        return text.isEmpty || text.hasPrefix("#") ? nil : text
    }

    /// The places on the card that an entry can mean, in the order in which the Echo tries them: first from the folder of the list, then from
    /// the top of the card.
    private func meanings(of entry: String) -> [(start: String, place: String)] {
        let entry = entry.replacingOccurrences(of: "\\", with: "/")
        return [path.parentFolder, card].compactMap { start in
            var parts: [Substring] = []
            for part in (start / String(entry.drop { $0 == "/" })).split(separator: "/") where part != "." {
                if part == ".." { _ = parts.popLast() } else { parts.append(part) }
            }
            let whole = "/" + parts.joined(separator: "/").composed
            return whole.hasPrefix(card + "/") ? (start, String(whole.dropFirst(card.count + 1))) : nil
        }
    }

    /// All places that an entry can mean, whether something is there or not.
    func places(_ entry: String) -> [String] { meanings(of: entry).map(\.place) }

    /// The place of the song on the card, or nil when it is not there.
    func find(_ entry: String) -> String? {
        meanings(of: entry).map(\.place).first { FileSystem.info(card / $0)?.isDirectory == false }
    }

    /// Changes the lines of songs that were moved or renamed. Everything else in the list stays the way it is.
    /// - Parameter moved: The new places by the old ones, which are `folded`.
    /// - Returns: Whether anything was changed.
    mutating func follow(_ moved: [String: String]) -> Bool {
        var isChanged = false
        for (i, line) in lines.enumerated() {
            guard let entry = Self.entry(line) else { continue }
            let meanings = meanings(of: entry)
            let there = meanings.first { FileSystem.info(card / $0.place)?.isDirectory == false }
            guard let old = there ?? meanings.first(where: { moved[$0.place.folded] != nil }), let new = moved[old.place.folded] else {
                continue
            }
            var text = entry.hasPrefix("/") || entry.hasPrefix("\\") ? "/" + new : old.start == card ? new : way(to: new)
            if entry.contains("\\"), !entry.contains("/") { text = text.replacingOccurrences(of: "/", with: "\\") }
            lines[i] = line.replacingOccurrences(of: entry, with: text)
            isChanged = true
        }
        return isChanged
    }

    /// From the folder of the list to a place on the card, for example "../Rock/Song.mp3".
    private func way(to place: String) -> String {
        let folder = path.parentFolder.dropFirst(card.count).split(separator: "/")
        let target = place.split(separator: "/")
        let common = zip(folder, target.dropLast()).prefix { $0 == $1 }.count
        return String(repeating: "../", count: folder.count - common) + target.dropFirst(common).joined(separator: "/")
    }
}
