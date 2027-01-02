import Foundation

/// The songs in one music folder, and every change the app can make to them.
///
/// The folder is used the way it is. The app only adds one hidden folder for its notes and for songs that were removed.
///
/// A change is planned completely before the first file is touched. Then `ChangeRunner` carries it out.
public final class Library {
    public let root: String
    public private(set) var songs: [String: Song] = [:]
    public private(set) var removed: [String: Song] = [:]
    public private(set) var skipped: [SkippedFile] = []
    /// Videos whose sound is not in the library yet.
    public internal(set) var videos: [Video] = []
    public let rules: LibraryRules

    let notes: String
    /// Tests don't fill the Trash.
    var trash: (String) throws -> Void = { try FileManager.default.trashItem(at: URL(fileURLWithPath: $0), resultingItemURL: nil) }
    private lazy var runner = ChangeRunner(root: root, notes: notes, removedFolder: rules.removedFolder) { [unowned self] in sound(of: $0) }
    /// The rules refused a change, because something else is working on the songs. So the lists may be old.
    private var isOutdated = false
    private var history: [Done] = []
    private struct Done {
        var change: Change
        var old: [TagChange]
        var memo: Any?
    }

    public init(_ root: String, rules: LibraryRules = NoRules()) throws {
        self.root = root
        self.rules = rules
        notes = root / rules.notesFolder
        guard FileSystem.isDirectory(root) else { throw Refusal("I can't find the music folder. Is its drive connected?") }
        // The app writes and tidies up in its notes. If they were a link, that would happen in a folder that has nothing to do with music.
        let inNotes = (try? FileManager.default.contentsOfDirectory(atPath: notes)) ?? []
        guard FileSystem.isInside(root, rules.notesFolder), !inNotes.contains(where: { FileSystem.isLink(notes / $0) }) else {
            throw Refusal(Self.linkedNotes)
        }
        do { try FileSystem.makeFolder(notes) } catch { throw Refusal("I can't write in this folder, so Echo Library can't use it.") }
    }

    static let linkedNotes =
        "The notes of Echo Library in this folder are links to another place, so the folder is not used. Remove the links first."

    public var canUndo: Bool { !history.isEmpty }

    /// Every folder with songs in it, and the folders around them.
    public var folders: [String] {
        var all: Set<String> = []
        for song in songs.values {
            var folder = song.folder
            while !folder.isEmpty, all.insert(folder).inserted { folder = folder.parentFolder }
        }
        return all.sorted { $0.folded < $1.folded }
    }

    // MARK: reading

    /// Reads the folder. Songs that didn't change since the last time are not opened again.
    public func scan(_ report: ProgressReport = { _ in }) throws {
        try checkFolder()
        removeUnfinishedSong()
        if !runner.isInterrupted || (try? rules.begin()) != nil {
            try runner.finish(isLastChance: false) { _ = try rules.record($0, in: self) }
        }
        let known = Dictionary(songs.values.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
        var skipped: [SkippedFile] = []
        var paths: [String] = []
        var videos: [String] = []
        let isWanted = { (name: String) in
            Tags.isSong(name) || Tags.isOtherSound(name) || VideoSound.isVideo(name) || VideoSound.isOtherVideo(name)
        }
        let files = try FileSystem.files(below: root, where: isWanted) { skipped.append(SkippedFile($0, $1)) }
        for file in files.sorted(by: { $0.folded < $1.folded }) {
            if Tags.isSong(file) {
                paths.append(file)
            } else if VideoSound.isVideo(file) {
                videos.append(file)
            } else if VideoSound.isOtherVideo(file) {
                skipped.append(SkippedFile(path: file, reason: "the Mac can't open this kind of video"))
            } else {
                skipped.append(SkippedFile(path: file, reason: "the Echo doesn't play this kind of file"))
            }
        }
        var found: [Song] = []
        for (path, result) in zip(paths, readAll(paths, known, report)) {
            switch result {
            case .success(let song): found.append(song)
            case .failure(let error as FileError) where error.code == ENOENT:
                // Either it was removed just now, or the disk can't find what it has listed itself. FAT disks do that with a few letters.
                let isListed = try FileSystem.entries(of: root / path.parentFolder).contains {
                    $0.name.utf8.elementsEqual(path.fileName.utf8)
                }
                if isListed { skipped.append(SkippedFile(path: path, reason: "the Mac can't open it because of the letters in its name")) }
            case .failure(let error): skipped.append(SkippedFile(path: path, reason: error.localizedDescription))
            }
        }
        isOutdated = false
        name(found)
        self.skipped = skipped.sorted { $0.path.folded < $1.path.folded }
        findRemoved()
        self.videos = withoutSong(videos)
    }

    func checkFolder() throws {
        guard FileSystem.isDirectory(root) else { throw Refusal("The music folder is no longer there. Connect its drive again.") }
        guard FileSystem.isDirectory(notes) else { throw Refusal(MusicFolder.replaced) }
    }

    /// The same recording can be in the library more than once. Then the others get "~2", "~3" and so on behind its name. Which one is which
    /// is written down, because favorites and the notes about the cards use these names.
    private func name(_ found: [Song]) {
        let copies = Dictionary(grouping: found, by: { Self.sound(of: $0.id) }).filter { $0.value.count > 1 }
        let writtenDown = ((try? FileSystem.load([String: String].self, from: copiesFile)) ?? nil) ?? [:]
        let old = writtenDown.merging(songs.values.map { ($0.path, $0.id) }) { a, _ in a }
        var new: [String: Song] = [:]
        for song in found where copies[Self.sound(of: song.id)] == nil {
            new[Self.sound(of: song.id)] = song
        }
        for (sound, songs) in copies {
            let known = songs.filter { old[$0.path].map(Self.sound) == sound }
            for song in known + songs.filter({ song in !known.contains { $0.path == song.path } }) {
                let last = old[song.path].flatMap { Self.sound(of: $0) == sound && new[$0] == nil ? $0 : nil }
                let taken = Set(songs.compactMap { old[$0.path] })
                new[last ?? freeID(sound) { new[$0] != nil || taken.contains($0) }] = song
            }
        }
        songs = new
        for id in new.keys { songs[id]!.id = id }
        writeDownCopies()
    }

    private var copiesFile: String { notes / "copies.json" }

    private func writeDownCopies() {
        let sounds = Dictionary(grouping: songs.keys, by: Self.sound).filter { $0.value.count > 1 }.values.joined()
        let copies = Dictionary(sounds.map { (songs[$0]!.path, $0) }, uniquingKeysWith: { a, _ in a })
        if copies == ((try? FileSystem.load([String: String].self, from: copiesFile)) ?? nil) ?? [:] { return }
        do { try FileSystem.save(copies, to: copiesFile) } catch { Log.write("copies: \(error)", in: notes) }
    }

    /// Whether there may be a song at this place that just can't be read. Such songs are never taken off the card.
    func isUnsure(_ path: String) -> Bool {
        skipped.contains { file in
            let place = Names.onCard(file.path).folded
            return path.folded == place || path.folded.hasPrefix(place + "/")
        }
    }

    private func readAll(_ paths: [String], _ known: [String: Song], _ report: ProgressReport) -> [Result<Song, Error>] {
        var results = [Result<Song, Error>](repeating: .failure(TagError.damaged("")), count: paths.count)
        let batch = 100
        let reader = SongReader(root: root, rules: rules)
        for start in stride(from: 0, to: paths.count, by: batch) {
            report(WorkProgress(done: start, total: paths.count, text: "Reading your music"))
            let end = min(start + batch, paths.count)
            results.withUnsafeMutableBufferPointer { buffer in
                nonisolated(unsafe) let buffer = buffer
                DispatchQueue.concurrentPerform(iterations: end - start) { i in
                    let path = paths[start + i]
                    if let song = known[path], let info = FileSystem.info(song.file), info.size == song.size, info.modified == song.changed
                    {
                        buffer[start + i] = .success(song)
                    } else {
                        buffer[start + i] = Result { try reader.read(path) }
                    }
                }
            }
        }
        return results
    }

    private func read(_ path: String, file: String? = nil, id: String? = nil) throws -> Song {
        try SongReader(root: root, rules: rules).read(path, file: file, id: id)
    }

    private func freeID(_ id: String, isTaken: (String) -> Bool) -> String {
        if !isTaken(id) { return id }
        return (2...).lazy.map { "\(id)~\($0)" }.first { !isTaken($0) }!
    }

    /// The name of the sound without the "~2" of a second copy.
    package static func sound(of id: String) -> String { id.split(separator: "~", maxSplits: 1).first.map(String.init) ?? id }

    /// The sound of any file, as it is used in the names of songs. Nil when the file can't be read.
    func sound(of file: String) -> String? {
        guard let details = try? Tags.details(of: file) else { return nil }
        return try? rules.identity(of: details) ?? Tags.fingerprint(of: file)
    }

    func song(withSoundOf file: String) -> Song? { sound(of: file).flatMap { songs[$0] } }

    /// Removed songs lie in a folder with the time of their removal, in the same folders as before.
    private func findRemoved() {
        removed = [:]
        let top = root / rules.removedFolder
        for place in (try? FileSystem.files(below: top, where: Tags.isSong)) ?? [] {
            let parts = place.split(separator: "/", maxSplits: 1).map(String.init)
            let file = rules.removedFolder / place
            guard var song = try? read(parts.last!, file: file) else { continue }
            song.removed = Self.removalTime.date(from: String(parts[0].prefix(19))) ?? Date(timeIntervalSince1970: song.changed)
            song.lock = nil
            song.id = freeID(song.id) { songs[$0] != nil || removed[$0] != nil }
            removed[song.id] = song
        }
    }

    private static let removalTime: DateFormatter = {
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.dateFormat = "yyyy-MM-dd HH.mm.ss"
        return format
    }()

    // MARK: changing

    /// The songs that were chosen, if they can be changed right now.
    private func choose(_ ids: [String], from list: KeyPath<Library, [String: Song]>) throws -> [Song] {
        do { try rules.begin() } catch {
            isOutdated = true
            throw error
        }
        try checkFolder()
        if runner.isInterrupted {
            try runner.finish(isLastChance: true) { _ = try rules.record($0, in: self) }
            isOutdated = true
        }
        if isOutdated { try scan() }
        let all = self[keyPath: list]
        var seen: Set<String> = []
        let chosen = ids.filter { seen.insert($0).inserted }.compactMap { all[$0] }
        guard !chosen.isEmpty else { throw Refusal("Choose at least one song first.") }
        if let reason = chosen.compactMap(\.lock).first { throw Refusal(reason) }
        if let lost = chosen.first(where: { !FileSystem.exists($0.file) }) {
            throw Refusal("\(lost.path.fileName) is no longer where it was. Something else moved or deleted it.")
        }
        return chosen.sorted { $0.path.folded < $1.path.folded }
    }

    /// The places in the library while a change is planned.
    private struct Places {
        let root: String
        /// Which song has which place now.
        let owners: [String: String]
        /// The places this change has already given away.
        var taken: Set<String> = []

        init(_ library: Library) {
            root = library.root
            owners = Dictionary(library.songs.values.map { ($0.path.folded, $0.id) }, uniquingKeysWith: { a, _ in a })
        }

        mutating func free(_ path: String, for song: Song) -> String {
            let place = Names.free(path) { path in
                let name = path.folded
                if taken.contains(name) { return true }
                if let owner = owners[name] { return owner != song.id }
                // The song's own file may have this name already, with other capital letters. Any other file is in the way, also one
                // that is no song.
                return FileSystem.exists(root / path) && !FileSystem.isSameFile(root / path, song.file)
            }
            taken.insert(place.folded)
            return place
        }
    }

    /// - Returns: How many songs were changed. Songs that already have these values are left alone.
    @discardableResult public func edit(_ ids: [String], _ wanted: Edit) throws -> Int {
        let chosen = try choose(ids, from: \.songs)
        if wanted.title != nil, chosen.count > 1 { throw Refusal("The title can only be changed for one song at a time.") }
        if let song = chosen.first(where: { !$0.details.isEditable }) {
            throw Refusal(
                "\(song.path.fileName) can be played, moved and deleted, but not edited. Titles can be changed in MP3, FLAC and M4A files.")
        }
        var new = Edit()
        new.title = try wanted.title.map { try Names.text($0, for: "title") }
        new.artist = try wanted.artist.map { try Names.text($0, for: "artist") }
        new.album = try wanted.album.map { try Names.text($0, for: "album") }
        new.year = try wanted.year.map(Names.year)
        new.cover = wanted.cover
        if let cover = new.cover, JPEG(cover)?.suitsEcho != true { throw Refusal("The Echo can't show this picture.") }

        var change = Change(kind: .edit, cover: new.cover.map { Data($0) })
        var places = Places(self)
        let bands = albumsOfOneArtist(chosen)
        for song in chosen {
            let now = try Tags.details(of: song.file)
            var edit = new
            if edit.title == now.title { edit.title = nil }
            if edit.artist == now.artist { edit.artist = nil }
            if edit.artist != nil, bands.contains(Album(now)) { edit.albumArtist = new.artist }
            if edit.album == now.album { edit.album = nil }
            if edit.year == now.year { edit.year = nil }
            if let cover = edit.cover, now.cover?.read(from: song.file) == Data(cover) { edit.cover = nil }
            if edit.isEmpty { continue }
            let name = Names.renamed(song.path.fileName, from: now, to: edit)
            let getsCover = edit.cover != nil
            let place = name == song.path.fileName ? song.path : places.free(song.folder / name, for: song)
            edit.cover = nil
            change.steps.append(.init(id: song.id, from: song.path, to: place, edit: edit, getsCover: getsCover))
        }
        return try perform(change)
    }

    private struct Album: Hashable {
        let title, artist: String
        init(_ details: Details) {
            title = details.album
            artist = details.albumArtist
        }
    }

    /// The Echo groups songs by album and album artist. So the album artist only changes together with the artist when that is the same name
    /// and the whole album is changed. Otherwise the album would fall into two.
    private func albumsOfOneArtist(_ chosen: [Song]) -> Set<Album> {
        let all = Dictionary(grouping: songs.values, by: { Album($0.details) })
        let parts = Dictionary(grouping: chosen, by: { Album($0.details) })
        return Set(
            parts.filter { album, songs in
                let isComplete = album.title.isEmpty || songs.count == all[album]?.count
                return isComplete && !album.artist.isEmpty && songs.contains { $0.details.artist == album.artist }
            }.keys)
    }

    /// - Parameter folder: Folders inside each other are separated by "/". The folder can be a new one.
    @discardableResult public func move(_ ids: [String], to folder: String) throws -> Int {
        let chosen = try choose(ids, from: \.songs)
        let folder = try target(folder)
        var change = Change(kind: .move)
        var places = Places(self)
        for song in chosen where song.folder != folder {
            change.steps.append(.init(id: song.id, from: song.path, to: places.free(folder / song.path.fileName, for: song)))
        }
        return try perform(change)
    }

    /// The folder in the spelling it already has.
    private func target(_ folder: String) throws -> String {
        let known = Dictionary(folders.map { ($0.folded, $0) }, uniquingKeysWith: { a, _ in a })
        var path = ""
        for part in folder.composed.split(separator: "/").map({ $0.trimmingCharacters(in: .whitespaces) }) {
            guard Names.isFolderName(part) else { throw Refusal("This folder name can't be used on the card: \(part)") }
            path = known[(path / part).folded] ?? path / part
            if FileSystem.isLink(root / path) { throw Refusal("\(part) is a link to another folder, so songs can't be moved there.") }
        }
        return path
    }

    /// Takes songs out of the library. They stay in a hidden folder until they are put back or moved to the Trash.
    @discardableResult public func remove(_ ids: [String]) throws -> Int {
        let chosen = try choose(ids, from: \.songs)
        var change = Change(kind: .remove)
        let time = Self.removalTime.string(from: change.date)
        let top = rules.removedFolder
        // Two removals within one second: the number goes behind the whole time, which `findRemoved` reads from the front.
        var folder = top / time
        var number = 2
        while FileSystem.exists(root / folder) {
            folder = top / "\(time) (\(number))"
            number += 1
        }
        change.steps = chosen.map { .init(id: $0.id, from: $0.path, to: folder / $0.path) }
        return try perform(change)
    }

    /// - Parameter folder: Where to put them. Without it they go back to where they were.
    @discardableResult public func restore(_ ids: [String], to folder: String? = nil) throws -> Int {
        let chosen = try choose(ids, from: \.removed)
        let folder = try folder.map(target)
        var change = Change(kind: .restore)
        var places = Places(self)
        for song in chosen {
            let place = places.free(folder.map { $0 / song.path.fileName } ?? song.path, for: song)
            change.steps.append(.init(id: song.id, from: String(song.file.dropFirst(root.count + 1)), to: place))
        }
        return try perform(change)
    }

    /// Moves removed songs to the Trash of the Mac.
    @discardableResult public func throwAway(_ ids: [String]) throws -> Int {
        let chosen = try choose(ids, from: \.removed)
        for (gone, song) in chosen.enumerated() {
            do { try trash(song.file) } catch {
                let others = gone == 0 ? "" : " \(gone) of \(chosen.count) songs are in the Trash already."
                throw Refusal("\(song.path.fileName) could not be moved to the Trash.\(others)")
            }
            // What happened to this song can't be undone without its file. Everything else still can.
            let sound = Self.sound(of: song.id)
            history.removeAll { $0.change.steps.contains { Self.sound(of: $0.id) == sound } }
            FileSystem.removeEmptyFolders(from: song.file.parentFolder, upTo: root / rules.removedFolder)
            removed[song.id] = nil
        }
        return chosen.count
    }

    @discardableResult public func undo() throws -> Change {
        guard let last = history.last else { throw Refusal("There is nothing to undo.") }
        try rules.begin()
        try checkFolder()
        do { try runner.check(undoOf: last.change) } catch {
            // A song is no longer where this change left it, so it can never be undone. The changes before it stay within reach.
            history.removeLast()
            isOutdated = true
            throw error
        }
        do {
            try runner.undo(last.change, last.old) {
                try rules.revert(last.change, last.memo, in: self)
            } otherwise: {
                _ = try rules.record(last.change, in: self)
            }
        } catch {
            // The reason must not get lost when the lists can't be brought up to date either.
            if (try? readAgain(last.change)) == nil { isOutdated = true }
            throw error
        }
        history.removeLast()
        try readAgain(last.change, isUndo: true)
        return last.change
    }

    private func perform(_ planned: Change) throws -> Int {
        var change = planned
        if change.steps.isEmpty { return 0 }
        try rules.review(&change, in: self)
        try checkRoom(for: change)
        let (old, memo) = try runner.run(change) { try rules.record(change, in: self) }
        history.append(Done(change: change, old: old, memo: memo))
        try readAgain(change)
        return change.steps.count
    }

    /// New pictures need room, and so do the old ones, which are kept until the change is complete.
    private func checkRoom(for change: Change) throws {
        let edited = change.steps.filter { !$0.edit.isEmpty || $0.getsCover }.compactMap { songs[$0.id] ?? removed[$0.id] }
        guard let largest = edited.map(\.size).max(), let free = FileSystem.space(root)?.free else { return }
        let needed = edited.reduce(largest) { $0 + 2 * ($1.details.cover?.length ?? 0) + (change.cover?.count ?? 0) + (1 << 15) }
        guard needed <= free else {
            throw Refusal("The drive with your music is too full for this. \((needed - free) / 1_000_000 + 1) MB more space is needed.")
        }
    }

    /// Brings the lists up to date after a change.
    private func readAgain(_ change: Change, isUndo: Bool = false) throws {
        let isGone = change.kind == .remove && !isUndo || change.kind == .restore && isUndo
        for step in change.steps {
            songs[step.id] = nil
            removed[step.id] = nil
            if !isGone {
                let path = isUndo ? step.from : step.to
                songs[step.id] = try read(path, id: step.id)
            }
        }
        if change.kind == .remove || change.kind == .restore { findRemoved() }
        writeDownCopies()
    }
}

/// A short text file next to the notes, for finding out what went wrong.
public enum Log {
    public static func write(_ text: String, in folder: String) {
        let path = folder / "log.txt"
        let old = FileSystem.info(path)?.size ?? 0
        if old > 1 << 20 { try? FileSystem.replace(path + ".old", with: path) }
        guard let file = old > 1 << 20 || !FileSystem.exists(path) ? try? OpenFile(creating: path) : try? OpenFile(updating: path) else {
            return
        }
        try? file.write(Array("\(Date().formatted(.iso8601))  \(text)\n".utf8), at: file.size)
    }
}

/// Reads one song. It holds nothing that changes, so many songs can be read at the same time.
private struct SongReader: Sendable {
    let root: String
    let rules: LibraryRules

    /// - Parameters:
    ///   - path: The place in the library.
    ///   - file: Where the file really is, relative to the music folder. Only removed songs are somewhere else.
    func read(_ path: String, file: String? = nil, id: String? = nil) throws -> Song {
        let file = root / (file ?? path)
        guard let info = FileSystem.info(file) else { throw FileError(file, ENOENT) }
        guard info.size > 0 else { throw TagError.damaged("the file is empty") }
        let details = try Tags.details(of: file)
        let name = try id ?? rules.identity(of: details) ?? Tags.fingerprint(of: file)
        return Song(
            id: name, path: path, file: file, details: details, size: info.size, changed: info.modified,
            lock: rules.lock(for: path, details))
    }
}
