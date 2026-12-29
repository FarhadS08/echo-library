import Foundation

/// The Echo keeps its favorites as an ordinary list on the card, "Favorite Tracks.m3u", and reads it again after every USB connection. So a
/// star given in the app shows up on the Echo, and a star given on the Echo shows up here. Both sides are compared with what they had in
/// common the last time.
struct Favorites {
    private static let fileName = "Favorite Tracks.m3u"
    private let library: Library
    private var file: String { library.notes / "favorites.json" }

    init(_ library: Library) { self.library = library }

    private var all: [String] { ((try? FileSystem.load([String].self, from: file)) ?? nil) ?? [] }
    private func save(_ ids: [String]) throws { if ids != all { try FileSystem.save(ids, to: file) } }

    /// The starred songs, in the order in which they were starred.
    var stars: [String] { all.filter { library.songs[$0] != nil } }

    func set(_ ids: [String], _ isStarred: Bool) throws {
        let chosen = ids.filter { library.songs[$0] != nil }
        let old = all
        try save(isStarred ? old + chosen.filter { !old.contains($0) } : old.filter { !chosen.contains($0) })
    }

    // MARK: the list on the card

    private struct Entry {
        var line: String
        /// Where the song is, or where it could have been.
        var places: [String]
        var song: String?
        var isThere: Bool
    }

    /// The list can lie in any folder. Without one the Echo looks for it in "Playlists".
    static func place(on card: String) -> String {
        let usual = [card / fileName, card / "Playlists" / fileName]
        if let place = usual.first(where: FileSystem.exists) { return place }
        let found = try? FileSystem.files(below: card) { $0.folded == fileName.folded }.first
        return found.flatMap { $0 }.map { card / $0 } ?? usual[1]
    }

    /// - Parameter known: Tells which song is in a place on the card. All others are recognized by their sound.
    private func entries(_ place: String, on card: String, _ known: (_ place: String) -> String?) -> [Entry] {
        guard let list = CardList(place, on: card) else { return [] }
        return list.lines.compactMap(CardList.entry).map { line in
            guard let place = list.find(line) else { return Entry(line: line, places: list.places(line), song: nil, isThere: false) }
            return Entry(line: line, places: [place], song: known(place) ?? library.song(withSoundOf: card / place)?.id, isThere: true)
        }
    }

    private func entries(_ place: String, on card: String, _ places: CardPlaces) -> [Entry] {
        let songs = places.byPlace
        return entries(place, on: card) { songs[$0.folded] }
    }

    /// Takes over what changed on the Echo. Writes nothing to the card.
    func pull(from card: Card, _ notes: inout CardNotes) throws {
        let list = Self.place(on: card.path)
        guard FileSystem.exists(list) else {
            notes.stars = []
            return
        }  // a new card has no list, which doesn't mean that all stars were taken away
        let songs = notes.byPlace
        let unfinished = Set(notes.unfinished.map(\.folded))
        let old = notes.oldPlaces
        let seen = notes.songs
        let entries = entries(list, on: card.path) { place in
            // The library may have changed since the last update, so the card is asked and not the library.
            guard !unfinished.contains(place.folded), let id = songs[place.folded], library.songs[id] != nil,
                let file = FileSystem.info(card.path / place), seen[id]!.isUntouched(file)
            else { return nil }
            return id
        }
        // An interrupted update has moved some songs, and the list still has them in their old places.
        let there = unique(
            entries.compactMap { $0.isThere ? $0.song : $0.places.lazy.compactMap { old[$0.folded] }.first }.filter {
                library.songs[$0] != nil
            })
        let before = Set(notes.stars)
        let kept = all.filter { there.contains($0) || !before.contains($0) }
        try save(kept + there.filter { !before.contains($0) && !kept.contains($0) })
        notes.stars = there
    }

    /// The list as it should be: the stars whose songs are on the card, and songs that this library doesn't know.
    private func wanted(_ old: [Entry], _ list: String, _ card: String, _ places: CardPlaces) -> (lines: [String], stars: [String]) {
        let stars = stars.filter { FileSystem.exists(card / places[$0]!) }
        let start = Self.start(of: old.map(\.line), in: list, on: card)
        return (old.filter { $0.isThere && $0.song == nil }.map(\.line) + stars.map { start + places[$0]! }, stars)
    }

    /// What comes before a song's place in a new line of the list, so that it is written the way the lines before it are: from the top of
    /// the card, with or without a slash, or from the folder of the list.
    static func start(of old: [String], in list: String, on card: String) -> String {
        let isFromTop = !old.isEmpty && old.allSatisfy { !$0.hasPrefix("..") && FileSystem.exists(card / String($0.drop { $0 == "/" })) }
        if isFromTop { return old[0].hasPrefix("/") ? "/" : "" }
        return String(repeating: "../", count: list.dropFirst(card.count + 1).filter { $0 == "/" }.count)
    }

    func isListOutdated(on card: String, _ places: CardPlaces) -> Bool {
        let list = Self.place(on: card)
        let entries = entries(list, on: card, places)
        return entries.map(\.line) != wanted(entries, list, card, places).lines
    }

    /// Writes the list to the card.
    func push(to card: Card, _ notes: inout CardNotes, _ places: CardPlaces) throws {
        let list = Self.place(on: card.path)
        try Self.insist(list, isOn: card.path)
        let old = entries(list, on: card.path, places)
        let (lines, stars) = wanted(old, list, card.path, places)
        if old.map(\.line) != lines {
            try Self.write(lines, to: list, on: card.path)
            guard entries(list, on: card.path, places).map(\.line) == lines else {
                throw Refusal("The songs are on the card, but the list of favorites is not. Press Update card again.")
            }
        }
        notes.stars = stars
    }

    static let linked = "The list of favorites on this card is a link to another place, so it was not changed."

    /// A card can come from somebody else. Its list must be a file on the card itself, and not a link that leads to other files of the Mac.
    static func insist(_ list: String, isOn card: String) throws {
        guard list.hasPrefix(card + "/"), FileSystem.isInside(card, String(list.dropFirst(card.count + 1))) else { throw Refusal(linked) }
    }

    static func write(_ lines: [String], to list: String, on card: String) throws {
        try insist(list, isOn: card)
        try FileSystem.makeFolder(list.parentFolder)
        try FileSystem.save([(list, Array((["#EXTM3U"] + lines).joined(separator: "\n").utf8) + [10])])
        // macOS puts a second file next to it on a card, which the Echo would show as a list of its own.
        let second = list.parentFolder / "._" + list.fileName
        if (try? OpenFile(reading: second).read(at: 0, count: 4)) == [0, 5, 0x16, 7] { try? FileSystem.remove(second) }
    }

    private func unique(_ ids: [String]) -> [String] {
        var seen: Set<String> = []
        return ids.filter { seen.insert($0).inserted }
    }
}
