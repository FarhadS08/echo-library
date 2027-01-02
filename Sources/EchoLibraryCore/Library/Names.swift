import Foundation

/// Texts and file names that the Echo, the Mac and the card can all handle.
package enum Names {
    /// Characters that cards (exFAT and FAT32) don't allow in names.
    private static let forbidden = CharacterSet(charactersIn: "\\/:*?\"<>|").union(.controlCharacters)
    private static let longest = 120

    /// A text for a tag: one line, composed accents, and only characters the Echo's font can have.
    static func text(_ text: String, for field: String) throws -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.composed.unicodeScalars {
            let kind = scalar.properties.generalCategory
            let isPicture = scalar.value > 0xFFFF || (0xFE00...0xFE0F).contains(scalar.value)
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                kept.append(" ")
            } else if !isPicture, ![.control, .format, .privateUse, .unassigned, .surrogate].contains(kind) {
                let isAccent = [.nonspacingMark, .spacingMark, .enclosingMark].contains(kind)
                if !isAccent || !(kept.last ?? " ").properties.isWhitespace { kept.append(scalar) }  // an accent needs a letter
            }
        }
        let clean = String(kept).split(separator: " ").joined(separator: " ")
        if clean.isEmpty { throw Refusal("The \(field) can't be empty.") }
        if clean.utf8.count > longest {
            throw Refusal(
                "This \(field) is too long for the Echo. Please make it about \(100 - 100 * longest / clean.utf8.count)% shorter.")
        }
        return clean
    }

    /// A text that nobody typed, for example the name of a video. What doesn't fit is left out instead of refused.
    static func shortened(_ text: String) -> String {
        var rest = Substring(text)
        while !rest.isEmpty {
            if let clean = try? self.text(String(rest), for: "title") { return clean }
            rest = rest.dropLast()
        }
        return ""
    }

    static func year(_ text: String) throws -> String {
        let year = text.trimmingCharacters(in: .whitespaces)
        guard year.isEmpty || year.wholeMatch(of: #/(1[5-9]|20)\d\d(-\d\d(-\d\d)?)?/#) != nil else {
            throw Refusal("The year needs four digits, for example 1994.")
        }
        return year
    }

    /// The text as a part of a file name.
    package static func fileName(_ text: String) -> String {
        let kept = String(String.UnicodeScalarView(text.composed.unicodeScalars.filter { !forbidden.contains($0) }))
        return ends(kept.split(separator: " ").joined(separator: " ").prefix(200))
    }

    static func ends(_ text: some StringProtocol) -> String { text.trimmingCharacters(in: CharacterSet(charactersIn: " .")) }

    static func isFolderName(_ name: String) -> Bool {
        !name.isEmpty && FileSystem.isOrdinaryFolder(name) && fileName(name) == name && (try? text(name, for: "folder name")) == name
    }

    /// The name of a file after an edit. Everybody names files differently, so the old title and artist are only replaced where they are.
    static func renamed(_ name: String, from old: Details, to new: Edit) -> String {
        let (stem, ending) = name.composed.nameAndEnding
        let title = place(of: old.title, in: stem, last: true)
        let artist = place(of: old.artist, in: stem, last: false, notIn: title)
        var changes: [(place: Range<String.Index>, text: String)] = []
        if let title, let text = new.title { changes.append((title, fileName(text))) }
        if let artist, let text = new.artist { changes.append((artist, fileName(text))) }
        if changes.isEmpty { return name }

        var result = ""
        var end = stem.startIndex
        for (place, text) in changes.sorted(by: { $0.place.lowerBound < $1.place.lowerBound }) {
            result += stem[end..<place.lowerBound] + text
            end = place.upperBound
        }
        result = ends(result + stem[end...])
        // Disks allow 255 bytes. A few of them are kept for a number behind the name.
        return result.isEmpty || result.utf8.count + ending.utf8.count > 245 ? name : result + ending
    }

    /// Where a text is in a file name, as whole words. Characters that can't be in file names may have been left out or replaced.
    private static func place(of text: String, in name: String, last: Bool, notIn other: Range<String.Index>? = nil)
        -> Range<String.Index>?
    {
        func isPartOfWord(_ character: Character?) -> Bool { character.map { $0.isLetter || $0.isNumber } ?? false }
        let replaced = String(text.composed.map { $0.unicodeScalars.contains(where: forbidden.contains) ? "_" : $0 })
        for form in [text.composed, fileName(text), replaced] where !form.isEmpty {
            var area = name.startIndex..<name.endIndex
            while let range = name.range(of: form, options: last ? [.caseInsensitive, .backwards] : .caseInsensitive, range: area) {
                let isFree = other.map { !$0.overlaps(range) } ?? true
                if isFree, !isPartOfWord(name[..<range.lowerBound].last), !isPartOfWord(name[range.upperBound...].first) { return range }
                area = last ? name.startIndex..<range.lowerBound : range.upperBound..<name.endIndex
            }
        }
        return nil
    }

    /// The first free name: "Song.mp3", "Song (2).mp3" and so on.
    static func free(_ path: String, isTaken: (String) -> Bool) -> String {
        if !isTaken(path) { return path }
        let folder = path.parentFolder
        let (stem, ending) = path.fileName.nameAndEnding
        for number in 2... {
            let next = folder / "\(stem) (\(number))\(ending)"
            if !isTaken(next) { return next }
        }
        return path
    }

    /// The path of a song on the card. Cards don't allow some characters that a Mac does.
    package static func onCard(_ path: String) -> String {
        path.composed.split(separator: "/").map { part in
            var name = String(part.map { $0.unicodeScalars.contains(where: forbidden.contains) ? "_" : $0 })
            while name.hasSuffix(".") || name.hasSuffix(" ") { name.removeLast() }  // FAT disks drop them silently
            return name.isEmpty ? "_" : name
        }.joined(separator: "/")
    }
}
