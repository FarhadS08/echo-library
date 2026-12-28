import Foundation

/// The building blocks of ID3 tags, versions 2.2, 2.3 and 2.4.
enum ID3 {
    /// The names a version uses for the entries this app knows.
    struct Names {
        let title, artist, album, year, genre, track, disc, albumArtist, picture: String
        /// Entries that repeat an edited one in another form, such as the sorting name of the artist. They would be wrong after an edit.
        let staleTitle, staleArtist, staleAlbum, staleYear: [String]
        /// A second place for the year that other programs use.
        let otherYear: String?

        static func version(_ version: Int) -> Names {
            switch version {
            case 2:
                Names(
                    title: "TT2", artist: "TP1", album: "TAL", year: "TYE", genre: "TCO", track: "TRK", disc: "TPA", albumArtist: "TP2",
                    picture: "PIC",
                    staleTitle: ["TST"], staleArtist: ["TSP"], staleAlbum: ["TSA"], staleYear: ["TDA", "TIM"], otherYear: nil)
            case 4:
                Names(
                    title: "TIT2", artist: "TPE1", album: "TALB", year: "TDRC", genre: "TCON", track: "TRCK", disc: "TPOS",
                    albumArtist: "TPE2", picture: "APIC",
                    staleTitle: ["TSOT"], staleArtist: ["TSOP"], staleAlbum: ["TSOA"], staleYear: ["TYER", "TDAT", "TIME"],
                    otherYear: "TYER")
            default:
                Names(
                    title: "TIT2", artist: "TPE1", album: "TALB", year: "TYER", genre: "TCON", track: "TRCK", disc: "TPOS",
                    albumArtist: "TPE2", picture: "APIC",
                    staleTitle: ["TSOT"], staleArtist: ["TSOP"], staleAlbum: ["TSOA"], staleYear: ["TDRC", "TDAT", "TIME"],
                    otherYear: "TDRC")
            }
        }
    }

    struct Frame {
        var name: String
        var data: Range<Int>  // inside the tag
    }

    static func headerLength(_ version: Int) -> Int { version == 2 ? 6 : 10 }

    /// Takes the tag apart.
    /// - Returns: The frames, and whether nothing but empty space follows them. If not, the tag is damaged.
    static func frames(in body: [UInt8], version: Int, sevenBitSizes: Bool) -> (frames: [Frame], isClean: Bool) {
        let width = version == 2 ? 3 : 4
        let header = headerLength(version)
        var frames: [Frame] = []
        var at = 0
        while at + header <= body.count, body[at] != 0 {
            let name = body[at..<at + width]
            let size = body[at + width..<at + 2 * width]
            let letters = name.allSatisfy { (0x41...0x5A).contains($0) || (0x30...0x39).contains($0) || $0 == 0x20 }
            guard letters, name.first! >= 0x41, !(sevenBitSizes && size.contains { $0 > 0x7F }) else { return (frames, false) }
            let start = at + header
            let end = start + (sevenBitSizes ? size.sevenBit : size.bigEndian)
            guard end <= body.count else { return (frames, false) }
            frames.append(Frame(name: String(decoding: name, as: UTF8.self), data: start..<end))
            at = end
        }
        return (frames, at >= body.count || body[at...].isZero)
    }

    /// A whole frame with its header.
    static func frame(_ name: String, _ data: [UInt8], version: Int) -> [UInt8] {
        let size: [UInt8] = version == 2 ? .init(big: data.count, 3) : version == 4 ? .init(sevenBit: data.count) : .init(big: data.count)
        return [UInt8](name.utf8) + size + (version == 2 ? [] : [0, 0]) + data
    }

    static func textFrame(_ name: String, _ text: String, version: Int) -> [UInt8] {
        let data: [UInt8]
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            data = [0] + Array(text.utf8)
        } else if version == 4 {
            data = [3] + Array(text.utf8)
        } else {
            data = [1, 0xFF, 0xFE] + text.utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] }
        }
        return frame(name, data, version: version)
    }

    static func pictureFrame(_ jpeg: [UInt8], version: Int) -> [UInt8] {
        let kind = Array((version == 2 ? "JPG" : "image/jpeg\0").utf8)
        let front: UInt8 = 3
        return frame(Names.version(version).picture, [0] + kind + [front, 0] + jpeg, version: version)
    }

    /// The flags in a frame's header say how its content is packed.
    struct Packing {
        var skip = 0  // bytes in front of the content
        var isPadded = false, isCompressed = false, isEncrypted = false

        init(_ frame: [UInt8], version: Int) {
            guard version > 2 else { return }
            let flags = frame[9]
            if version == 3 {
                isCompressed = flags & 0x80 != 0
                isEncrypted = flags & 0x40 != 0
                skip = (isCompressed ? 4 : 0) + (flags & 0x20 != 0 ? 1 : 0)
            } else {
                isCompressed = flags & 0x08 != 0
                isEncrypted = flags & 0x04 != 0
                isPadded = flags & 0x02 != 0
                skip = (flags & 0x40 != 0 ? 1 : 0) + (flags & 0x01 != 0 ? 4 : 0)
            }
        }
    }

    /// What is inside a frame, or nil when it is locked.
    static func content(of frame: [UInt8], version: Int) -> [UInt8]? {
        let packing = Packing(frame, version: version)
        let start = headerLength(version) + packing.skip
        guard !packing.isEncrypted, start <= frame.count else { return nil }
        let stored = Array(frame[start...])
        let bytes = packing.isPadded ? withoutPadding(stored) : stored
        guard packing.isCompressed else { return bytes }
        guard bytes.count <= 1 << 20 else { return nil }  // a small file can hold gigabytes of zeros
        // Apple's "zlib" is without the two bytes in front that all others write.
        return (try? NSData(data: Data(bytes.dropFirst(2))).decompressed(using: .zlib)).map { [UInt8]($0 as Data) }
    }

    /// The first text of a text frame.
    static func text(of content: [UInt8]) -> String {
        guard let encoding = content.first else { return "" }
        let bytes = Array(content.dropFirst())
        let text: String
        switch encoding {
        case 1, 2:
            var units = stride(from: 0, to: bytes.count - 1, by: 2).map { UInt16(bytes[$0]) | UInt16(bytes[$0 + 1]) << 8 }
            if units.first == 0xFFFE || (encoding == 2 && units.first != 0xFEFF) { units = units.map(\.byteSwapped) }
            text = String(decoding: units.drop { $0 == 0xFEFF }.prefix { $0 != 0 }, as: UTF16.self)
        case 3: text = String(decoding: bytes.prefix { $0 != 0 }, as: UTF8.self)
        default: text = latin(bytes)
        }
        return text.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FEFF}")))
    }

    /// Text in the old one-byte alphabet, up to the first zero.
    static func latin(_ bytes: some Sequence<UInt8>) -> String {
        String(String.UnicodeScalarView(bytes.prefix { $0 != 0 }.map { Unicode.Scalar($0) }))
    }

    /// The kind of a picture (3 is the front cover) and where its first byte is. Nil when the frame only links to a picture.
    static func picture(in content: [UInt8], version: Int) -> (kind: UInt8, start: Int)? {
        guard content.count > 6 else { return nil }
        var at = 4
        if version > 2 {
            guard let end = content[1...].firstIndex(of: 0) else { return nil }
            at = end + 1
        }
        guard !content[1...].hasPrefix("-->"), at + 1 < content.count else { return nil }
        let kind = content[at]
        at += 1
        if content[0] == 1 || content[0] == 2 {  // a description with two bytes per letter ends with two zeros
            while at + 1 < content.count, content[at] != 0 || content[at + 1] != 0 { at += 2 }
            at += 2
        } else {
            guard let end = content[at...].firstIndex(of: 0) else { return nil }
            at = end + 1
        }
        return at < content.count ? (kind, at) : nil
    }

    // MARK: padding ("unsynchronisation")

    /// Very old players took FF followed by a high byte for sound. Some programs therefore put a zero behind every FF.
    static func withoutPadding(_ bytes: [UInt8]) -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(bytes.count)
        var i = 0
        while i < bytes.count {
            out.append(bytes[i])
            i += bytes[i] == 0xFF && i + 1 < bytes.count && bytes[i + 1] == 0 ? 2 : 1
        }
        return out
    }

    /// Where a byte of the text without padding is in the padded text.
    static func paddedPosition(of position: Int, in padded: [UInt8]) -> Int {
        var plain = 0
        var i = 0
        while i < padded.count, plain < position {
            i += padded[i] == 0xFF && i + 1 < padded.count && padded[i + 1] == 0 ? 2 : 1
            plain += 1
        }
        return i
    }
}
