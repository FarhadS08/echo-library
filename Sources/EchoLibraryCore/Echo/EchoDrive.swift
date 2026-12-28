import Foundation

/// The drive inside the Echo itself. Podium reads four folders there: themes, start-up screens, equalizer settings and menus.
///
/// Only files that Podium can use get in, and nothing outside of these folders is touched. Room for a firmware update always stays free.
public struct EchoDrive: Equatable, Sendable {
    public enum Kind: String, CaseIterable, Sendable {
        case themes = "Themes"
        case startup = "Startup"
        case equalizer = "EQ"
        case menus = "Menus"
        public var ending: String {
            switch self {
            case .themes: ".pth"
            case .startup: ".pst"
            case .equalizer: ".txt"
            case .menus: ".pml"
            }
        }
    }

    public struct File: Equatable, Identifiable, Sendable {
        public var name: String
        public var size: Int
        /// The 48 bytes of a theme, for showing its colors.
        public var theme: [UInt8]?
        public var id: String { name }
    }

    public var path: String
    public var free: Int
    public var total: Int
    public var files: [Kind: [File]] = [:]

    private static let mostThemes = 16, roomForFirmware = 8 << 20, largestFile = 64 << 20, longestName = 27

    /// The Echo calls its drive ECHO. macOS adds a number when there are two. A memory card can have this name as well, but then it is much
    /// larger, was used in the Echo, and has none of Podium's folders.
    static func isEcho(_ path: String) -> Bool {
        guard path.fileName.wholeMatch(of: #/ECHO( \d+)?/#) != nil else { return false }
        let isCard =
            FileSystem.isDirectory(path / ".echo") && !Kind.allCases.contains { FileSystem.isDirectory(path / $0.rawValue) }
            && (FileSystem.space(path)?.total ?? 0) > 6 << 30
        return !isCard
    }

    static func find(_ volumes: Volumes) -> EchoDrive? { volumes.paths().first(where: isEcho).map(EchoDrive.init) }

    init(_ path: String) {
        self.path = path
        (free, total) = FileSystem.space(path) ?? (0, 0)
        for kind in Kind.allCases { files[kind] = read(kind) }
    }

    private func read(_ kind: Kind) -> [File] {
        let names = ((try? FileSystem.entries(of: path / kind.rawValue)) ?? []).filter {
            !$0.isDirectory && !$0.name.hasPrefix(".") && $0.name.lowercased().hasSuffix(kind.ending)
        }.map(\.name)
        return names.sorted { $0.folded < $1.folded }.map { name in
            let file = path / kind.rawValue / name
            let size = FileSystem.info(file)?.size ?? 0
            return File(
                name: name, size: size, theme: kind == .themes && size == 48 ? try? OpenFile(reading: file).read(at: 0, count: 48) : nil)
        }
    }

    /// A theme file has 48 bytes: "PTHM", the version, flags, the colors and a checksum.
    public static func isTheme(_ bytes: [UInt8]) -> Bool {
        bytes.count == 48 && bytes.hasPrefix("PTHM\u{1}") && bytes[5] & 15 == bytes[5]
            && bytes[44...].reversed().bigEndian == checksum(bytes[..<44])
    }

    /// Why Podium can't use this file, or nil.
    static func problem(_ kind: Kind, _ bytes: [UInt8]) -> String? {
        switch kind {
        case .themes:
            return isTheme(bytes) ? nil : "This is not a Podium theme, or it is damaged."
        case .startup:
            guard bytes.count > 16, bytes.hasPrefix("PST1") else { return "This is not a start-up screen for Podium, or it is damaged." }
            let numbers = [4, 6, 8].map { bytes[$0..<$0 + 2].reversed().bigEndian }  // width, height and number of pictures
            return !numbers.contains(0) && bytes.count == 16 + numbers.reduce(2, *)
                ? nil : "This is not a start-up screen for Podium, or it is damaged."
        case .equalizer, .menus:
            guard bytes.count <= 1 << 16, !bytes.contains(0), let text = String(bytes: bytes, encoding: .utf8) else {
                return "This is not a text file that Podium can read."
            }
            let lines = text.components(separatedBy: .newlines)
            if kind == .menus {
                return lines.contains { $0.firstMatch(of: #/^\s*(\[|\w[\w .-]*[=:])/#) != nil }
                    ? nil : "This doesn't look like a Podium menu file."
            }
            let isEqualizer = lines.contains {
                $0.firstMatch(of: #/^\s*\d+(\.\d+)?[\s,;:]+[-+]?\d+(\.\d+)?\s*$/#) != nil
                    || $0.firstMatch(of: #/Fc\s+\d+.*Gain\s+[-+]?\d/#) != nil
            }
            return isEqualizer ? nil : "I can't find any equalizer values in this file. It needs lines with a frequency and a gain."
        }
    }

    /// FNV-1a, which Podium uses for its themes.
    static func checksum(_ bytes: some Sequence<UInt8>) -> Int {
        Int(bytes.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 })
    }

    func add(_ kind: Kind, from file: String) throws -> String {
        let source = try OpenFile(reading: file)
        guard source.size <= Self.largestFile else { throw Refusal("This file is too big.") }
        return try add(kind, named: file.fileName, source.read(at: 0, count: source.size))
    }

    /// A file that is there already is never replaced by a different one. The new one gets a number then.
    /// - Returns: The name on the Echo, without its ending.
    @discardableResult func add(_ kind: Kind, named name: String, _ bytes: [UInt8]) throws -> String {
        if let problem = Self.problem(kind, bytes) { throw Refusal(problem) }
        let title = name.lowercased().hasSuffix(kind.ending) ? String(name.dropLast(kind.ending.count)) : name
        let allowed = title.filter { $0.isASCII && ($0.isLetter || $0.isNumber || " _()+&,.'-".contains($0)) }
        func short(_ text: String, _ length: Int) -> String { Names.ends(Names.ends(text).prefix(length)) }
        let first = short(allowed, Self.longestName).isEmpty ? "My file" : short(allowed, Self.longestName)
        let there = Set((files[kind] ?? []).map(\.name.folded))
        var new = first
        var number = 1
        while there.contains((new + kind.ending).folded) {
            if contains(path / kind.rawValue / new + kind.ending, bytes) { return new }
            number += 1
            new = short(first, Self.longestName - " (\(number))".count) + " (\(number))"
        }
        let place = path / kind.rawValue / new + kind.ending
        if kind == .themes, there.count >= Self.mostThemes {
            throw Refusal("Podium shows 16 of your own themes at most. Remove one from the Echo first.")
        }
        guard free - bytes.count >= Self.roomForFirmware else {
            throw Refusal("The Echo's own drive is too full. Remove something there first.")
        }
        try FileSystem.makeFolder(place.parentFolder)
        try FileSystem.save([(place, bytes)])
        cleanUp(kind)
        guard contains(place, bytes) else {
            try? FileSystem.remove(place)
            throw Refusal("The file did not arrive correctly on the Echo. Please try again.")
        }
        return new
    }

    /// Whether a file has exactly this content, on the drive itself and not only in the Mac's memory.
    private func contains(_ file: String, _ bytes: [UInt8]) -> Bool {
        (try? OpenFile(reading: file, uncached: true).read(at: 0, count: bytes.count + 1)) == bytes
    }

    func remove(_ kind: Kind, _ name: String) throws {
        guard files[kind]?.contains(where: { $0.name == name }) == true else { throw Refusal("This file is no longer on the Echo.") }
        try FileSystem.remove(path / kind.rawValue / name)
        cleanUp(kind)
    }

    /// macOS leaves files that start with "._". Podium would list them.
    private func cleanUp(_ kind: Kind) {
        for entry in (try? FileSystem.entries(of: path / kind.rawValue)) ?? [] where entry.name.hasPrefix("._") {
            try? FileSystem.remove(path / kind.rawValue / entry.name)
        }
        if FileSystem.exists(path / "._" + kind.rawValue) { try? FileSystem.remove(path / "._" + kind.rawValue) }
    }
}
