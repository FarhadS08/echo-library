import Foundation

/// How long an MP3 plays. The first frame of the sound either counts all frames, or its bit rate is good for an estimate.
enum MP3Sound {
    private struct Header {
        var perFrame: Int, rate: Int, kilobits: Int, length: Int, isMono: Bool, isVersion1: Bool

        init?(_ b: ArraySlice<UInt8>) {
            let b = Array(b)
            guard b.count == 4, b[0] == 0xFF, b[1] & 0xE6 == 0xE2 else { return nil }  // the start of a frame, layer III
            let version = Int(b[1] >> 3 & 3)
            let speed = Int(b[2] >> 4)
            let clock = Int(b[2] >> 2 & 3)
            guard version != 1, speed != 0, speed != 15, clock != 3 else { return nil }
            isVersion1 = version == 3
            isMono = b[3] >> 6 == 3
            rate = [44100, 48000, 32000][clock] >> (version == 3 ? 0 : version == 2 ? 1 : 2)
            perFrame = isVersion1 ? 1152 : 576
            kilobits =
                (isVersion1
                ? [0, 32, 40, 48, 56, 64, 80, 96, 112, 128, 160, 192, 224, 256, 320]
                : [0, 8, 16, 24, 32, 40, 48, 56, 64, 80, 96, 112, 128, 144, 160])[speed]
            length = perFrame / 8 * kilobits * 1000 / rate + Int(b[2] >> 1 & 1)
        }
    }

    /// - Returns: Nil when there is no MP3 sound at all, for example in a web page that was saved under the wrong name.
    static func seconds(in file: OpenFile, sound: Range<Int>) throws -> Int? {
        let piece = 1 << 18
        let overlap = 1 << 12  // longer than any frame, so that none is missed between two pieces
        for start in stride(from: sound.lowerBound, to: sound.upperBound, by: piece) {
            let bytes = try file.read(at: start, count: min(piece + overlap, sound.upperBound - start))
            if let seconds = seconds(in: bytes, upTo: piece, size: sound.upperBound - start) { return seconds }
        }
        return nil
    }

    /// The same as a loop over the bytes, but much faster in files that are not sound.
    private static func place(of byte: UInt8, in b: [UInt8], from start: Int, to end: Int) -> Int? {
        b.withUnsafeBytes { bytes in
            guard start < end, let found = memchr(bytes.baseAddress! + start, Int32(byte), end - start) else { return nil }
            return UnsafeRawPointer(found) - bytes.baseAddress!
        }
    }

    /// - Parameters:
    ///   - end: Frames behind this place belong to the next piece.
    ///   - size: How long the sound is from the start of this piece.
    private static func seconds(in b: [UInt8], upTo end: Int, size: Int) -> Int? {
        guard b.count > 200 else { return nil }
        let end = min(end, b.count - 200)
        var next = 0
        while let i = place(of: 0xFF, in: b, from: next, to: end) {
            next = i + 1
            guard let head = Header(b[i..<i + 4]) else { continue }
            // A real frame is followed by the next one.
            if i + head.length + 4 <= b.count, Header(b[i + head.length..<i + head.length + 4]) == nil { continue }
            func seconds(_ frames: Int) -> Int { Int((Double(frames) * Double(head.perFrame) / Double(head.rate)).rounded()) }
            let xing = i + 4 + (head.isVersion1 ? (head.isMono ? 17 : 32) : (head.isMono ? 9 : 17))
            if b[xing...].hasPrefix("Xing") || b[xing...].hasPrefix("Info"), b[xing + 7] & 1 != 0 {
                return seconds(b[xing + 8..<xing + 12].bigEndian)
            }
            if b[(i + 36)...].hasPrefix("VBRI") { return seconds(b[i + 50..<i + 54].bigEndian) }
            return Int((Double(size - i) * 8 / Double(head.kilobits * 1000)).rounded())
        }
        return nil
    }
}
