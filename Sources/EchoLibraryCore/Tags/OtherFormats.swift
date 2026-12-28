import Foundation

/// Reads the details of the kinds of files that this app shows but doesn't edit: Ogg, Opus, WAV, WMA, APE, DSF and DFF.
///
/// The first bytes have to fit to the ending. A web page that was saved as "Song.ogg" is no song.
enum OtherFormats {
    static func details(of file: OpenFile, _ format: AudioFormat) throws -> Details {
        var details =
            switch format {
            case .ogg, .opus: try ogg(file)
            case .wav: try wave(file)
            case .wma: try windowsMedia(file)
            case .ape: try monkeysAudio(file)
            case .dsf: try dsf(file)
            case .dff: try dff(file)
            case .mp3, .flac, .m4a, .m4b: throw TagError.unsupported("this way of reading it")
            }
        details.isEditable = false
        return details
    }

    private static func check(_ isRight: Bool, _ name: String) throws { if !isRight { throw TagError.damaged("not \(name) file") } }

    private static func seconds(_ samples: Int, _ rate: Int) -> Int {
        rate > 0 && samples > 0 && samples < 1 << 48 ? Int((Double(samples) / Double(rate)).rounded()) : 0
    }

    // MARK: Ogg

    /// The file is cut into pages, and the first two packets, which can go over several pages, describe the sound.
    private static func ogg(_ file: OpenFile) throws -> Details {
        try check(file.read(at: 0, count: 4).hasPrefix("OggS"), "an Ogg")
        let longest = 1 << 24
        var packets: [[UInt8]] = [[]]
        var at = 0
        while packets.count < 3, at < longest {
            let head = try file.read(at: at, count: 27)
            guard head.count == 27, head.hasPrefix("OggS") else { break }
            let lengths = try file.read(at: at + 27, count: Int(head[26])).map(Int.init)
            let body = try file.read(at: at + 27 + lengths.count, count: lengths.reduce(0, +))
            var start = 0
            for length in lengths where start + length <= body.count {
                packets[packets.count - 1] += body[start..<start + length]
                start += length
                if length < 255 { packets.append([]) }  // a shorter piece ends the packet
            }
            at += 27 + lengths.count + start
        }
        guard packets.count >= 3 else { throw TagError.damaged("the file is cut off") }

        let (first, second) = (packets[0], packets[1])
        var rate = 0
        var text: [UInt8] = []
        if first.count >= 16, first.dropFirst().hasPrefix("vorbis"), second.dropFirst().hasPrefix("vorbis") {
            rate = first[12..<16].reversed().bigEndian
            text = Array(second[7...])
        } else if first.hasPrefix("OpusHead"), second.hasPrefix("OpusTags") {
            rate = 48000
            text = Array(second[8...])
        } else if first.count >= 30, first.dropFirst().hasPrefix("FLAC"), second.count >= 4 {
            rate = first[27..<30].bigEndian >> 4
            text = Array(second[4...])
        } else {
            throw TagError.unsupported("this kind of Ogg file")
        }
        var details = try VorbisText(text).details
        details.seconds = seconds(try lastPosition(in: file), rate)
        return details
    }

    /// The last page says how many samples there are in the whole file.
    private static func lastPosition(in file: OpenFile) throws -> Int {
        let end = try file.read(at: max(0, file.size - (1 << 16)), count: 1 << 16)
        for i in stride(from: end.count - 27, through: 0, by: -1) where end[i] == UInt8(ascii: "O") && end[i...].hasPrefix("OggS") {
            return end[i + 6..<i + 13].reversed().bigEndian
        }
        return 0
    }

    // MARK: WAV

    /// Pieces with a name of four letters and a length. Some hold an ID3 tag, others a list in Windows's own form.
    private static func wave(_ file: OpenFile) throws -> Details {
        let head = try file.read(at: 0, count: 12)
        try check(["RIFF", "RF64", "BW64"].contains(where: head.hasPrefix) && head.dropFirst(8).hasPrefix("WAVE"), "a WAV")
        var tag = Details()
        var list = Details()
        var bytesPerSecond = 0
        var size = 0
        var at = 12
        while at + 8 <= file.size {
            let piece = try file.read(at: at, count: 8)
            if piece[..<4].contains(0) { break }  // the rest of a download that never finished
            let length = min(piece[4..<8].reversed().bigEndian, file.size - at - 8)
            let name = String(decoding: piece[..<4], as: UTF8.self)
            switch name {
            case "fmt ":
                let format = try file.read(at: at + 8, count: min(length, 16))
                if format.count == 16 { bytesPerSecond = format[8..<12].reversed().bigEndian }
            case "data": size = length
            case "id3 ", "ID3 ": if let found = try? ID3Tag(in: file, at: at + 8) { tag = found.details }
            case "LIST": if length < 1 << 20 { list = information(try file.read(at: at + 8, count: length)) }
            default: break
            }
            at += 8 + length + length % 2
        }
        tag.fill(from: list)
        tag.seconds = seconds(size, bytesPerSecond)
        return tag
    }

    private static func information(_ list: [UInt8]) -> Details {
        var details = Details()
        guard list.hasPrefix("INFO") else { return details }
        var reader = ByteReader(list, at: 4)
        while let name = try? reader.take(4), let length = try? reader.little(), let value = try? reader.take(length) {
            let bytes = value.prefix { $0 != 0 }
            let text = (String(bytes: bytes, encoding: .utf8) ?? ID3.latin(bytes)).trimmingCharacters(in: .whitespacesAndNewlines)
            switch String(decoding: name, as: UTF8.self) {
            case "INAM": details.title = text
            case "IART": details.artist = text
            case "IPRD": details.album = text
            case "IGNR": details.genre = text
            case "ICRD": details.year = String(text.prefix(10))
            case "ITRK", "IPRT": details.track = Details.number(text)
            default: break
            }
            if length % 2 == 1 { try? reader.skip(1) }
        }
        return details
    }

    // MARK: DSF and DFF

    private static func dsf(_ file: OpenFile) throws -> Details {
        let head = try file.read(at: 0, count: 80)
        try check(head.count == 80 && head.hasPrefix("DSD ") && head.dropFirst(28).hasPrefix("fmt "), "a DSF")
        func number(_ start: Int, _ count: Int) -> Int { head[start..<start + count].reversed().bigEndian }
        let tag = number(20, 7)
        var details = Details()
        if tag > 0, tag < file.size, let found = try? ID3Tag(in: file, at: tag) { details = found.details }
        details.seconds = seconds(number(64, 7), number(56, 4))
        return details
    }

    private static func dff(_ file: OpenFile) throws -> Details {
        let head = try file.read(at: 0, count: 16)
        try check(head.hasPrefix("FRM8") && head.dropFirst(12).hasPrefix("DSD "), "a DFF")
        var details = Details()
        var rate = 0
        var channels = 0
        var size = 0
        func visit(_ range: Range<Int>) throws {
            var at = range.lowerBound
            while at + 12 <= range.upperBound {
                let piece = try file.read(at: at, count: 12)
                guard piece.count == 12, !piece[..<4].contains(0) else { return }
                let start = at + 12
                let length = min(piece[5..<12].bigEndian, range.upperBound - start)
                switch String(decoding: piece[..<4], as: UTF8.self) {
                case "PROP": try visit(start + 4..<max(start + 4, start + length))
                case "FS  ": rate = try file.read(at: start, count: 4).bigEndian
                case "CHNL": channels = try file.read(at: start, count: 2).bigEndian
                case "DSD ": size = length
                case "ID3 ": if let found = try? ID3Tag(in: file, at: start) { details = found.details }
                default: break
                }
                at = start + length + length % 2
            }
        }
        try visit(16..<file.size)
        details.seconds = seconds(channels > 0 ? size / channels * 8 : 0, rate)
        return details
    }

    // MARK: APE

    private static func monkeysAudio(_ file: OpenFile) throws -> Details {
        let head = try file.read(at: 0, count: 8)
        try check(head.count == 8 && head.hasPrefix("MAC "), "an APE")
        var details = Details()
        if let bytes = try APETag.bytes(in: file, endingAt: file.size) {
            let tag = APETag(bytes)
            details.title = tag.text("title")
            details.artist = tag.text("artist")
            details.albumArtist = tag.text("album artist").isEmpty ? tag.text("albumartist") : tag.text("album artist")
            details.album = tag.text("album")
            details.genre = tag.text("genre")
            details.year = String(tag.text("year").prefix(10))
            details.track = Details.number(tag.text("track"))
            details.disc = Details.number(tag.text("disc"))
        }
        if head[4..<6].reversed().bigEndian >= 3980 {  // older files count in another way
            let sizes = try file.read(at: 8, count: 4).reversed().bigEndian
            let sound = try file.read(at: sizes, count: 24)
            if sound.count == 24 {
                func number(_ start: Int) -> Int { sound[start..<start + 4].reversed().bigEndian }
                details.seconds = seconds(max(0, number(12) - 1) * number(4) + number(8), number(20))
            }
        }
        return details
    }

    // MARK: WMA

    /// Pieces that begin with a number of 16 bytes and a length. All of them are inside the first one.
    private static func windowsMedia(_ file: OpenFile) throws -> Details {
        let start: [UInt8] = [0x30, 0x26, 0xB2, 0x75, 0x8E, 0x66, 0xCF, 0x11]
        let head = try file.read(at: 0, count: 30)
        try check(head.count == 30 && head.starts(with: start), "a WMA")
        var reader = ByteReader(try file.read(at: 30, count: min(head[16..<23].reversed().bigEndian, 1 << 24, file.size) - 30))
        var details = Details()
        while reader.left >= 24 {
            let name = try reader.take(4)
            try reader.skip(12)
            let length = try reader.little(8)
            guard length >= 24, length - 24 <= reader.left else { break }
            let piece = try reader.take(length - 24)
            switch name {
            case [0x33, 0x26, 0xB2, 0x75]: details.fill(from: try description(piece))
            case [0x40, 0xA4, 0xD0, 0xD2]: details.fill(from: try longDescription(piece))
            case [0xA1, 0xDC, 0xAB, 0x8C] where piece.count >= 64:  // in steps of 100 nanoseconds, with some silence in front
                let steps = piece[40..<47].reversed().bigEndian - piece[56..<60].reversed().bigEndian * 10_000
                details.seconds = seconds(steps, 10_000_000)
            default: break
            }
        }
        return details
    }

    private static func wideText(_ bytes: [UInt8]) -> String { ID3.text(of: [1, 0xFF, 0xFE] + bytes) }

    /// Title and artist.
    private static func description(_ piece: [UInt8]) throws -> Details {
        var reader = ByteReader(piece)
        let lengths = try (0..<5).map { _ in try reader.little(2) }
        var details = Details()
        details.title = wideText(try reader.take(lengths[0]))
        details.artist = wideText(try reader.take(lengths[1]))
        return details
    }

    /// A list of names with their values.
    private static func longDescription(_ piece: [UInt8]) throws -> Details {
        var reader = ByteReader(piece)
        var details = Details()
        for _ in 0..<(try reader.little(2)) {
            let name = wideText(try reader.take(reader.little(2)))
            let kind = try reader.little(2)
            let value = try reader.take(reader.little(2))
            let text = kind == 0 ? wideText(value) : kind == 3 ? String(value.reversed().bigEndian) : ""
            switch name {
            case "WM/AlbumTitle": details.album = text
            case "WM/AlbumArtist": details.albumArtist = text
            case "WM/Year", "date": details.year = String(text.prefix(10))
            case "WM/Genre": details.genre = text
            case "WM/TrackNumber": details.track = Details.number(text)
            case "WM/PartOfSet": details.disc = Details.number(text)
            default: break
            }
        }
        return details
    }
}
