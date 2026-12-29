import Foundation

/// What the app knows about one card. There is one file for every card.
struct CardNotes: Codable, Equatable {
    /// A song on the card, as it was when it was last the same as in the library.
    struct Seen: Codable, Equatable {
        /// The file in the library.
        var path: String
        var changed: Double
        /// The file on the card.
        var place: String
        var size: Int
        var modified: Double
        /// Only parts of the file were compared.
        var isSampled = false

        init(_ song: Song, at place: String, _ file: FileSystem.Info, isSampled: Bool = false) {
            path = song.path
            changed = song.changed
            self.place = place
            size = file.size
            modified = file.modified
            self.isSampled = isSampled
        }

        func isCurrent(_ song: Song, at place: String) -> Bool {
            path == song.path && changed == song.changed && self.place == place
        }

        /// Whether nobody else has changed the file on the card since then.
        ///
        /// FAT32 cards keep the time in steps of two seconds, and without the time zone. So after a journey or a change to summer time all
        /// their files seem to be some hours older or newer. All time zones are quarters of an hour apart.
        func isUntouched(_ file: FileSystem.Info) -> Bool { file.size == size && CardNotes.isSameTime(file.modified, modified) }
    }

    /// Whether two times of a file on a card are the same, apart from the time zone and the two seconds of FAT32.
    static func isSameTime(_ a: Double, _ b: Double) -> Bool {
        let difference = abs(a - b)
        let quarter = 900.0
        let rest = difference.truncatingRemainder(dividingBy: quarter)
        return difference < 27 * 3600 && min(rest, quarter - rest) <= 2.1
    }

    /// The songs as they were when the card was complete the last time.
    var songs: [String: Seen] = [:]
    /// Songs that were compared and found the same while the card was not complete.
    var compared: [String: Seen] = [:]
    /// Songs that were written but not read back yet.
    var unchecked: Set<String> = []
    /// Places in which the app has written in an update that was not finished.
    var unfinished: Set<String> = []
    /// Where songs were before such an update, if `songs` doesn't know it: their ids by their old places. For the playlists on the card.
    var before: [String: String] = [:]
    /// The checksums of the playlists that such an update has already corrected.
    var lists: [String: String] = [:]
    /// Songs and folders of the person that have the same names as other songs of the library. They keep them.
    var theirs: Set<String> = []
    /// The favorites on the card the last time.
    var stars: [String] = []

    private static func folder(_ library: Library) -> String { library.notes / "cards" }
    private static func path(_ library: Library, _ card: String) -> String { folder(library) / card + ".json" }

    /// A damaged file counts as missing. The next update compares all songs then.
    static func load(_ library: Library, _ card: String) -> CardNotes? {
        (try? FileSystem.load(CardNotes.self, from: path(library, card))) ?? nil
    }

    func save(_ library: Library, _ card: String) throws {
        guard Self.load(library, card) != self else { return }
        try library.checkFolder()
        try FileSystem.makeFolder(Self.folder(library))
        try FileSystem.save(self, to: Self.path(library, card))
    }

    /// The notes of the card that was used last, for the time when no card is connected.
    static func latest(_ library: Library) -> CardNotes? {
        let files = (try? FileSystem.entries(of: folder(library)))?.map(\.name).filter { $0.hasSuffix(".json") && !$0.hasPrefix(".") } ?? []
        let newest = files.max {
            (FileSystem.info(folder(library) / $0)?.modified ?? 0) < (FileSystem.info(folder(library) / $1)?.modified ?? 0)
        }
        return newest.flatMap { load(library, $0.nameAndEnding.name) }
    }

    /// The songs by the places they had when the card was complete the last time. The places are `folded`.
    var byPlace: [String: String] { Dictionary(songs.map { ($0.value.place.folded, $0.key) }, uniquingKeysWith: { a, _ in a }) }

    /// Where songs were before an update that is not finished.
    var oldPlaces: [String: String] { before.merging(byPlace) { _, b in b } }

    /// How many changes the card doesn't have yet.
    func waiting(_ library: Library, stars mine: [String]) -> Int {
        let changed = CardPlaces(library, self).list.filter { path, song in
            unchecked.contains(song.id) || songs[song.id]?.isCurrent(song, at: path) != true
        }
        let gone = songs.filter { library.songs[$0.key] == nil && !library.isUnsure($0.value.place) }
        let starsOnCard = Set(mine).filter { songs[$0] != nil }
        let known = Set(stars).filter { library.songs[$0] != nil }
        return changed.count + gone.count + starsOnCard.symmetricDifference(known).count
    }
}

/// Where every song of the library belongs on one card.
///
/// This is the place in the library, apart from characters that cards don't allow. If two songs would get the same name that way, or if the
/// person has something else with this name on the card, the second one becomes "Song (2).mp3".
struct CardPlaces {
    let list: [(path: String, song: Song)]
    private let places: [String: String]

    init(_ library: Library, _ notes: CardNotes) {
        var taken = Set(notes.theirs.map(\.folded))
        // Folding a name is slow, so every song is folded once and not at each comparison.
        let inOrder = library.songs.values.map { (key: $0.path.folded, song: $0) }.sorted { $0.key < $1.key }.map(\.song)
        list = inOrder.map { song in
            let place = Names.free(Names.onCard(song.path)) { taken.contains($0.folded) }
            taken.insert(place.folded)
            return (place, song)
        }
        places = Dictionary(uniqueKeysWithValues: list.map { ($0.song.id, $0.path) })
    }

    subscript(_ id: String) -> String? { places[id] }

    /// The songs by their places, which are `folded`.
    var byPlace: [String: String] { Dictionary(uniqueKeysWithValues: list.map { ($0.path.folded, $0.song.id) }) }
}
