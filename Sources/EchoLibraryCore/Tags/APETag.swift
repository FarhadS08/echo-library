/// The tag at the end of APE files and of some MP3 files: a list of names with their values, and a footer that says how long it is.
struct APETag {
    private struct Entry {
        var name: String
        var range: Range<Int>
        var value: Range<Int>
        var isText: Bool
    }

    private let bytes: [UInt8]
    /// Nil when the list can't be understood.
    private let entries: [Entry]?
    private let hasHeader: Bool
    private static let mark = "APETAGEX", edge = 32

    /// The bytes of the tag that ends at this place, or nil.
    static func bytes(in file: OpenFile, endingAt end: Int) throws -> [UInt8]? {
        guard end >= edge else { return nil }
        let footer = try file.read(at: end - edge, count: edge)
        guard footer.hasPrefix(mark) else { return nil }
        let hasHeader = footer[23] & 0x80 != 0
        let length = footer[12..<16].reversed().bigEndian + (hasHeader ? edge : 0)
        guard length >= (hasHeader ? 2 * edge : edge), length <= end else { return nil }
        let bytes = try file.read(at: end - length, count: length)
        return hasHeader && !bytes.hasPrefix(mark) ? nil : bytes
    }

    init(_ bytes: [UInt8]) {
        self.bytes = bytes
        hasHeader = bytes[bytes.count - Self.edge + 23] & 0x80 != 0
        entries = try? Self.entries(in: bytes, (hasHeader ? Self.edge : 0)..<bytes.count - Self.edge)
    }

    private static func entries(in bytes: [UInt8], _ range: Range<Int>) throws -> [Entry] {
        var reader = ByteReader(Array(bytes[..<range.upperBound]), at: range.lowerBound)
        var found: [Entry] = []
        while reader.left > 0 {
            let start = reader.position
            let length = try reader.little()
            let flags = try reader.little()
            var name: [UInt8] = []
            while let letter = try reader.take(1).first, letter != 0 { name.append(letter) }
            let value = reader.position
            try reader.skip(length)
            found.append(
                Entry(
                    name: ID3.latin(name).lowercased(), range: start..<reader.position, value: value..<reader.position,
                    isText: flags & 6 == 0))
        }
        return found
    }

    func text(_ name: String) -> String {
        guard let entry = entries?.first(where: { $0.name == name && $0.isText }) else { return "" }
        return String(decoding: bytes[entry.value].prefix { $0 != 0 }, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The tag without some entries, or nil when nothing is left. A tag that can't be understood is left alone.
    func without(_ names: Set<String>) -> [UInt8]? {
        guard let entries, entries.contains(where: { names.contains($0.name) }) else { return bytes }
        let kept = entries.filter { !names.contains($0.name) }
        if kept.isEmpty { return nil }
        let body = kept.flatMap { bytes[$0.range] }
        func edge(_ flags: Int) -> [UInt8] {
            let start = bytes[(bytes.count - Self.edge)...].prefix(12)  // the mark and the version
            let numbers = [body.count + Self.edge, kept.count, flags].flatMap { [UInt8](little: $0) }
            return start + numbers + [UInt8](zeros: 8)
        }
        return (hasHeader ? edge(0xA000_0000) : []) + body + edge(hasHeader ? 0x8000_0000 : 0)
    }
}
