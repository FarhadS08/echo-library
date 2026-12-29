import Foundation

/// The songs on the Echo's card, for looking at and listening to when no music folder is open.
///
/// Nothing on the card is changed but the list of favorites: this file opens the card's songs only for reading. What it has read is
/// remembered on the Mac, so that the next visit only opens the files that are new.
public enum CardMusic {
    /// Why a song on the card can't be changed.
    public static let lock = "This song is on the Echo's card. To change it, open your music folder and update the card from there."
    public static let unplugged = "The card was unplugged while it was being read. Connect the Echo again."

    /// - Parameters:
    ///   - memory: A folder on the Mac for remembering what was read. Without it, every song is opened each time.
    ///   - stop: Set it to give up. Then a `CancellationError` is thrown.
    /// - Returns: The card, and its songs as a library. A song is known by its place on the card, and its stars are the Echo's favorites.
    public static func read(
        volumes: Volumes = .mac, memory: String? = nil, stop: StopSignal = StopSignal(),
        onProgress: @escaping @Sendable (WorkProgress) -> Void = { _ in }
    ) throws -> (card: Card, content: Engine.Snapshot) {
        guard let card = Card.find(volumes) else { throw Refusal(Card.notFound) }
        do {
            var (content, seen) = try songs(on: card, memory, stop, Engine.throttled(onProgress))
            // A card that was pulled out in the middle looks like a card with fewer songs. That is neither shown nor remembered.
            guard volumes.isConnected(card.path) else { throw Refusal(unplugged) }
            if let memory, let seen { remember(seen, in: memory, card) }
            content.connections.stars = stars(on: card.path, content.songs)
            return (card, content)
        } catch let error as Refusal {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw volumes.isConnected(card.path) ? PlainError.make(error, folder: card.path) : Refusal(unplugged)
        }
    }

    /// - Returns: The songs, and what to remember about them when that is something new.
    private static func songs(on card: Card, _ memory: String?, _ stop: StopSignal, _ report: ProgressReport) throws -> (
        content: Engine.Snapshot, seen: [String: Entry]?
    ) {
        var content = Engine.Snapshot()
        content.root = card.path
        let files = try FileSystem.files(below: card.path, where: Tags.isSong) { content.skipped.append(SkippedFile($0, $1)) }
        let known = memory.map { remembered(in: $0, card) } ?? [:]
        var seen: [String: Entry] = [:]
        for (done, path) in files.sorted(by: { $0.folded < $1.folded }).enumerated() {
            if stop.isSet { throw CancellationError() }
            report(WorkProgress(done: done, total: files.count, text: "Reading the card"))
            let file = card.path / path
            guard let info = FileSystem.info(file) else { continue }  // it was removed just now
            do {
                var entry = known[path]
                if let known = entry, known.size == info.size, CardNotes.isSameTime(known.changed, info.modified) {
                    entry?.changed = info.modified  // another time zone, see `CardNotes.isSameTime`
                } else {
                    guard info.size > 0 else { throw TagError.damaged("the file is empty") }
                    entry = Entry(size: info.size, changed: info.modified, details: try Tags.details(of: file))
                }
                seen[path] = entry
                content.songs.append(
                    Song(id: path, path: path, file: file, details: entry!.details, size: info.size, changed: info.modified, lock: lock))
            } catch { content.skipped.append(SkippedFile(path: path, reason: error.localizedDescription)) }
        }
        content.skipped.sort { $0.path.folded < $1.path.folded }
        return (content, seen == known ? nil : seen)
    }

    /// The Echo's favorites that are on the card, in the order of its list.
    private static func stars(on card: String, _ songs: [Song]) -> [String] {
        guard let list = CardList(Favorites.place(on: card), on: card) else { return [] }
        let ids = Dictionary(songs.map { ($0.path.folded, $0.id) }, uniquingKeysWith: { first, _ in first })
        var seen: Set<String> = []
        return list.lines.compactMap(CardList.entry).compactMap { list.find($0) }.compactMap { ids[$0.folded] }.filter {
            seen.insert($0).inserted
        }
    }

    /// Gives songs on the card a star or takes it away, by writing the Echo's list of favorites. Nothing else on the card is changed.
    /// - Parameters:
    ///   - paths: The places of the songs on the card.
    ///   - songs: All songs of the card, as `read` gave them.
    /// - Returns: The favorites after that, in the order of the list.
    public static func star(_ paths: [String], _ isStarred: Bool, on card: Card, songs: [Song], volumes: Volumes = .mac) throws -> [String]
    {
        guard volumes.isConnected(card.path) else { throw Refusal(starUnplugged) }
        do {
            let place = Favorites.place(on: card.path)
            try Favorites.insist(place, isOn: card.path)
            let list = CardList(place, on: card.path)
            let old = (list?.lines ?? []).compactMap(CardList.entry)
            func song(_ line: String) -> String? { list?.find(line)?.folded }
            let lines: [String]
            if isStarred {
                let there = Set(old.compactMap(song))
                let start = Favorites.start(of: old, in: place, on: card.path)
                let known = Set(songs.map(\.path.folded))
                var added: Set<String> = []
                let new = paths.filter { known.contains($0.folded) && !there.contains($0.folded) && added.insert($0.folded).inserted }
                lines = old + new.map { start + $0 }
            } else {
                let chosen = Set(paths.map(\.folded))
                lines = old.filter { song($0).map(chosen.contains) != true }
            }
            if lines != old { try Favorites.write(lines, to: place, on: card.path) }
            return stars(on: card.path, songs)
        } catch {
            throw volumes.isConnected(card.path) ? PlainError.make(error, folder: card.path) : Refusal(starUnplugged)
        }
    }

    public static let starUnplugged = "The card is not connected any more, so the favorite was not changed. Connect the Echo again."

    /// Ejects the card and the Echo's own drive, so that the cable can be unplugged. Nothing may be playing from the card any more.
    /// - Returns: The names of the drives that were ejected, and whether no other drive is left that could belong to the Echo.
    public static func eject(_ card: Card, volumes: Volumes = .mac) throws -> (ejected: [String], isLast: Bool) {
        let drives = [card.path, EchoDrive.find(volumes)?.path].compactMap { $0 }
        for drive in drives { try DiskUtility.eject(drive) }
        return (drives.map(\.fileName), volumes.paths().isEmpty)
    }

    // MARK: what the Mac remembers

    /// A song is the same as the last time when its size and the time of its last change are.
    private struct Entry: Codable, Equatable {
        var size: Int
        var changed: Double
        var details: Details
    }

    private struct Memory: Codable {
        static let current = 1
        var version = current
        var songs: [String: Entry]
    }

    private static func file(in memory: String, _ card: Card) -> String { memory / "card-\(card.id).json" }

    private static func remembered(in memory: String, _ card: Card) -> [String: Entry] {
        guard let old = (try? FileSystem.load(Memory.self, from: file(in: memory, card))) ?? nil, old.version == Memory.current else {
            return [:]
        }
        return old.songs
    }

    /// Listening works without this file, so a full disk or a folder that can't be written doesn't matter.
    private static func remember(_ songs: [String: Entry], in memory: String, _ card: Card) {
        try? FileSystem.makeFolder(memory)
        try? FileSystem.save(Memory(songs: songs), to: file(in: memory, card))
    }
}
