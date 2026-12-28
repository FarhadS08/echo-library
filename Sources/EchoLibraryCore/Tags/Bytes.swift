import Foundation

/// Why the details of a song can't be read or changed.
enum TagError: LocalizedError {
    case damaged(String)
    case unsupported(String)
    var errorDescription: String? {
        switch self {
        case .damaged(let why): "damaged file: \(why)"
        case .unsupported(let why): "not supported: \(why)"
        }
    }
}

/// Reads numbers and pieces from a list of bytes and throws instead of crashing when the file is cut off.
struct ByteReader {
    let bytes: [UInt8]
    private(set) var position: Int
    init(_ bytes: [UInt8], at position: Int = 0) {
        self.bytes = bytes
        self.position = position
    }

    var left: Int { bytes.count - position }

    mutating func take(_ count: Int) throws -> [UInt8] {
        guard count >= 0, count <= left else { throw TagError.damaged("a part is longer than the file") }
        defer { position += count }
        return Array(bytes[position..<position + count])
    }
    mutating func skip(_ count: Int) throws {
        _ = try peek(count)
        position += count
    }
    func peek(_ count: Int) throws -> ArraySlice<UInt8> {
        guard count >= 0, count <= left else { throw TagError.damaged("a part is longer than the file") }
        return bytes[position..<position + count]
    }
    mutating func big(_ count: Int = 4) throws -> Int { try take(count).bigEndian }
    mutating func little(_ count: Int = 4) throws -> Int { try take(count).reversed().bigEndian }
}

extension Collection where Element == UInt8 {
    /// The bytes as one number, the most important byte first.
    var bigEndian: Int { reduce(0) { $0 << 8 | Int($1) } }
    /// ID3 keeps the highest bit of every byte free.
    var sevenBit: Int { reduce(0) { $0 << 7 | Int($1 & 0x7F) } }
    var isZero: Bool { allSatisfy { $0 == 0 } }
    func hasPrefix(_ text: String) -> Bool { starts(with: text.utf8) }
}

extension Array where Element == UInt8 {
    init(big value: Int, _ count: Int = 4) { self = (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * (count - 1 - $0))) } }
    init(little value: Int, _ count: Int = 4) { self = (0..<count).map { UInt8(truncatingIfNeeded: value >> (8 * $0)) } }
    init(sevenBit value: Int) { self = (0..<4).map { UInt8(value >> (7 * (3 - $0)) & 0x7F) } }
    init(zeros count: Int) { self.init(repeating: 0, count: count) }
}
