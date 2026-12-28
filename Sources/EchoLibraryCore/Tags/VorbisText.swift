import Foundation

/// The text of FLAC, Ogg and Opus files: a list of lines like "TITLE=One Vision".
struct VorbisText {
    /// The name of the program that made the file.
    let vendor: [UInt8]
    /// Every line, with its name in capital letters as the key.
    var lines: [TagItem] = []

    init(vendor: [UInt8] = [], lines: [TagItem] = []) {
        self.vendor = vendor
        self.lines = lines
    }

    init(_ bytes: [UInt8]) throws {
        var reader = ByteReader(bytes)
        vendor = try reader.take(reader.little())
        for _ in 0..<(try reader.little()) {
            let line = try reader.take(reader.little())
            let name = line.prefix { $0 != UInt8(ascii: "=") }
            let isRight = name.count < line.count && name.allSatisfy { (0x20...0x7D).contains($0) }
            lines.append(TagItem(key: isRight ? ID3.latin(name).uppercased() : "?", bytes: line))
        }
    }

    var encoded: [UInt8] {
        [UInt8](little: vendor.count) + vendor + [UInt8](little: lines.count)
            + lines.flatMap { [UInt8](little: $0.bytes.count) + $0.bytes }
    }

    static func line(_ name: String, _ text: String) -> [UInt8] { Array("\(name)=\(text)".utf8) }

    /// The first value with one of these names.
    func value(_ names: String...) -> String {
        for name in names {
            for line in lines where line.key == name {
                let text = String(decoding: line.bytes.drop { $0 != UInt8(ascii: "=") }.dropFirst(), as: UTF8.self)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
            }
        }
        return ""
    }

    var details: Details {
        var d = Details()
        d.title = value("TITLE")
        d.artist = value("ARTIST")
        d.albumArtist = value("ALBUMARTIST", "ALBUM ARTIST")
        d.album = value("ALBUM")
        d.genre = value("GENRE")
        d.year = String(value("DATE", "YEAR").prefix(10))
        d.track = Details.number(value("TRACKNUMBER"))
        d.disc = Details.number(value("DISCNUMBER"))
        return d
    }
}
