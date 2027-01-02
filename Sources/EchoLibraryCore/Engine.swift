import Foundation

/// Everything the window needs. All work runs one after the other on its own queue, so that the window never has to wait and two changes can
/// never get in each other's way.
public final class Engine: @unchecked Sendable {
    /// What is plugged in, and what the card still needs.
    public struct Connections: Equatable, Sendable {
        public var card: Card?
        public var echo: EchoDrive?
        /// The starred songs, in the order in which they were starred.
        public var stars: [String] = []
        /// How many changes the card doesn't have yet. Nil when the app has never updated this card.
        public var waiting: Int?
        public init() {}
    }

    /// The whole library at one moment.
    public struct Snapshot: Equatable, Sendable {
        public var root = ""
        public var songs: [Song] = []
        public var removed: [Song] = []
        public var skipped: [SkippedFile] = []
        /// Videos whose sound is not in the library yet.
        public var videos: [Video] = []
        public var canUndo = false
        public var connections = Connections()
        public init() {}
    }

    private let queue = DispatchQueue(label: "Echo Library", qos: .userInitiated)
    private let library: Library
    private let volumes: Volumes
    private var lock: FolderLock?
    private let stopSignal = StopSignal()
    private let report: ProgressReport
    private var favorites: Favorites { Favorites(library) }
    /// What was plugged in the last time somebody looked. Looking wakes up the drives, so it isn't done after every small change.
    private var connected = Connections()

    /// Opens a music folder and reads it.
    /// - Parameter trash: Where songs go that are thrown away for good, instead of the Trash of the Mac.
    public static func open(
        _ folder: String, rules: LibraryRules = NoRules(), volumes: Volumes = .mac, trash: (@Sendable (String) throws -> Void)? = nil,
        onProgress: @escaping @Sendable (WorkProgress) -> Void = { _ in }
    ) async throws -> (engine: Engine, content: Snapshot) {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(
                    with: Result {
                        do {
                            let engine = try Engine(MusicFolder.realPath(folder), rules, volumes, onProgress)
                            if let trash { engine.library.trash = trash }
                            try engine.library.scan(engine.report)
                            engine.look()
                            return (engine, engine.snapshot())
                        } catch { throw PlainError.make(error, folder: folder) }
                    })
            }
        }
    }

    private init(_ folder: String, _ rules: LibraryRules, _ volumes: Volumes, _ onProgress: @escaping @Sendable (WorkProgress) -> Void)
        throws
    {
        _ = try FileSystem.entries(of: folder)  // macOS asks the person here whether the app may use the drive
        library = try Library(folder, rules: rules)
        lock = try FolderLock(library.notes)
        self.volumes = volumes
        report = Self.throttled(onProgress)
    }

    /// The window can't show more than about ten steps in a second.
    static func throttled(_ report: @escaping @Sendable (WorkProgress) -> Void) -> ProgressReport {
        var last = Date.distantPast
        return { progress in
            if progress.total > 0, progress.done > 0, Date().timeIntervalSince(last) < 0.1 { return }
            last = Date()
            report(progress)
        }
    }

    private func run<T: Sendable>(_ work: @escaping () throws -> T) async throws -> T {
        nonisolated(unsafe) let work = work
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(
                    with: Result {
                        do { return try work() } catch {
                            throw PlainError.make(error, folder: self.library.root, notes: self.library.notes)
                        }
                    })
            }
        }
    }

    // MARK: looking

    private func snapshot() -> Snapshot {
        var content = Snapshot()
        content.root = library.root
        content.songs = Array(library.songs.values)
        content.removed = Array(library.removed.values)
        content.skipped = library.skipped
        content.videos = library.videos
        content.canUndo = library.canUndo
        count()
        content.connections = connected
        return content
    }

    /// Looks for the card and the Echo, and takes over the stars that were given on the Echo. A problem with them must never make a finished
    /// change look as if it had failed. So nothing in here throws.
    @discardableResult private func look() -> Connections {
        connected.card = Card.find(volumes, for: library)
        connected.echo = EchoDrive.find(volumes)
        if let card = connected.card {
            let old = CardNotes.load(library, card.id)
            var new = old ?? CardNotes()
            do {
                try favorites.pull(from: card, &new)
                if old != nil || !new.stars.isEmpty { try new.save(library, card.id) }
            } catch { Log.write("favorites: \(error)", in: library.notes) }
        }
        count()
        return connected
    }

    /// Counts what the card doesn't have yet, by the notes alone.
    private func count() {
        connected.stars = favorites.stars
        let notes = connected.card.map { CardNotes.load(library, $0.id) } ?? CardNotes.latest(library)
        connected.waiting = notes.flatMap { $0.songs.isEmpty ? nil : $0.waiting(library, stars: connected.stars) }
    }

    /// A card that is connected gets a new star at once, so that the Echo has it as soon as it is unplugged. Only the list of favorites
    /// is written. If that doesn't work, the star waits for the next update like every other change, so nothing in here throws.
    private func starOnCard() {
        guard let card = Card.find(volumes, for: library), card.isWritable, var notes = CardNotes.load(library, card.id),
            !notes.songs.isEmpty, notes.unfinished.isEmpty
        else { return }
        do {
            try favorites.push(to: card, &notes, CardPlaces(library, notes))
            try notes.save(library, card.id)
        } catch { Log.write("favorites: \(error)", in: library.notes) }
    }

    /// Where the app keeps its notes about this music folder.
    public var notesFolder: String { library.notes }

    /// Looks again. Call this when a drive was connected or disconnected.
    public func connections() async throws -> Connections { try await run { self.look() } }

    /// Reads the folder again, in case another program changed something in it. Only new and changed files are opened.
    public func refresh() async throws -> Snapshot {
        try await run {
            try self.library.scan(self.report)
            return self.snapshot()
        }
    }

    // MARK: changing the library

    private func change(_ work: @escaping (Library) throws -> Int) async throws -> (count: Int, content: Snapshot) {
        try await run {
            let count = try work(self.library)
            return (count, self.snapshot())
        }
    }

    public func edit(_ ids: [String], _ edit: Edit) async throws -> (count: Int, content: Snapshot) {
        try await change { try $0.edit(ids, edit) }
    }
    public func move(_ ids: [String], to folder: String) async throws -> (count: Int, content: Snapshot) {
        try await change { try $0.move(ids, to: folder) }
    }
    public func remove(_ ids: [String]) async throws -> (count: Int, content: Snapshot) { try await change { try $0.remove(ids) } }
    public func restore(_ ids: [String], to folder: String? = nil) async throws -> (count: Int, content: Snapshot) {
        try await change { try $0.restore(ids, to: folder) }
    }
    public func throwAway(_ ids: [String]) async throws -> (count: Int, content: Snapshot) { try await change { try $0.throwAway(ids) } }
    /// Makes songs from videos. The videos stay where they are.
    public func makeSongs(from videos: [String]) async throws -> (count: Int, content: Snapshot) {
        try await change { try $0.makeSongs(from: videos, self.report) }
    }
    public func undo() async throws -> (count: Int, content: Snapshot) { try await change { try $0.undo().steps.count } }

    public func star(_ ids: [String], _ isStarred: Bool) async throws -> Connections {
        try await run {
            try self.favorites.set(ids, isStarred)
            self.starOnCard()
            self.count()
            return self.connected
        }
    }

    // MARK: the card

    private func connectedCard(id: String? = nil) throws -> Card {
        if let id {
            if let card = Card.find(volumes, for: library, id: id) { return card }
            // The card from the plan was pulled out, or another one is there in its place.
            guard Card.find(volumes, for: library) != nil else { throw Refusal(Card.unplugged) }
            throw Refusal("This is not the card that was compared before. Please press Update card again.")
        }
        guard let card = Card.find(volumes, for: library) else {
            throw Refusal(Card.notFound)
        }
        return card
    }

    private func update(_ card: Card) -> CardUpdate { CardUpdate(library, card, volumes, stopSignal, report) }

    /// Finds out what has to happen on the card. Nothing on the card is changed.
    public func planCard() async throws -> (plan: CardPlan, content: Snapshot) {
        stopSignal.isSet = false
        return try await run {
            let card = try self.connectedCard()
            try self.library.rules.begin()
            try self.library.rules.beforeCardUpdate(self.report)
            try self.library.scan(self.report)
            self.look()  // takes over new favorites from the card first
            let update = self.update(card)
            let plan = try update.plan()
            if plan.count == 0 { try update.remember() }
            return (plan, self.snapshot())
        }
    }

    /// - Parameters:
    ///   - plan: The plan that the person has seen. Another card is not touched, and no other files are removed than those in the plan.
    ///   - removeOthers: Also take off the songs that the library doesn't know.
    public func updateCard(_ plan: CardPlan, removeOthers: Bool) async throws -> (result: CardResult, content: Snapshot) {
        stopSignal.isSet = false
        return try await run {
            let result = try self.update(self.connectedCard(id: plan.card)).apply(removing: removeOthers ? Set(plan.others) : [])
            self.look()
            return (result, self.snapshot())
        }
    }

    public func compareCard() async throws -> (comparison: CardComparison, connections: Connections) {
        stopSignal.isSet = false
        return try await run {
            let comparison = try self.update(self.connectedCard()).compareAll()
            return (comparison, self.look())
        }
    }

    /// Waits for the work that is still running and lets go of the folder, so that it can be opened again.
    public func close() async {
        await withCheckedContinuation { done in
            queue.async {
                self.lock = nil
                done.resume()
            }
        }
    }

    /// Stops an update or a comparison at the next safe point, also when it has not begun yet.
    public func stop() { stopSignal.isSet = true }

    /// - Returns: The names of the drives that were ejected, and whether no other drive is left that could belong to the Echo.
    public func eject() async throws -> (ejected: [String], isLast: Bool, connections: Connections) {
        try await run {
            let drives = [Card.find(self.volumes, for: self.library)?.path, EchoDrive.find(self.volumes)?.path].compactMap { $0 }
            if drives.isEmpty { throw Refusal("Nothing is connected.") }
            for drive in drives { try DiskUtility.eject(drive) }
            let isLast = self.volumes.paths().allSatisfy { Card.isPlace(of: self.library.root, in: $0) }
            return (drives.map(\.fileName), isLast, self.look())
        }
    }

    // MARK: the drive inside the Echo

    private func echo() throws -> EchoDrive {
        guard let echo = EchoDrive.find(volumes) else {
            throw Refusal("I can't find the Echo's own drive. Connect the Echo with the cable and choose Drive on its screen.")
        }
        return echo
    }

    /// - Returns: The name that the file has on the Echo.
    public func addToEcho(_ kind: EchoDrive.Kind, file: String) async throws -> (name: String, connections: Connections) {
        try await run { (try self.echo().add(kind, from: file), self.look()) }
    }
    public func addToEcho(_ kind: EchoDrive.Kind, named name: String, _ bytes: [UInt8]) async throws -> (
        name: String, connections: Connections
    ) {
        try await run { (try self.echo().add(kind, named: name, bytes), self.look()) }
    }
    public func removeFromEcho(_ kind: EchoDrive.Kind, _ name: String) async throws -> Connections {
        try await run {
            try self.echo().remove(kind, name)
            return self.look()
        }
    }
}

/// Turns any error into one sentence that says what happened.
enum PlainError {
    static func text(_ error: Error) -> String {
        if let refusal = error as? Refusal { return refusal.message }
        switch (error as? FileError)?.code {
        case ENOSPC: return "There is no room left on the drive."
        case EROFS: return "This drive can only be read, so nothing can be changed on it."
        case EPERM, EACCES: return "\((error as! FileError).path.fileName) is write-protected."
        default:
            let text = error.localizedDescription
            return "That didn't work. " + text + (text.hasSuffix(".") ? "" : ".")
        }
    }

    static func make(_ error: Error, folder: String, notes: String? = nil) -> Refusal {
        if let refusal = error as? Refusal { return refusal }
        let code = (error as? FileError)?.code
        if code == EPERM || code == EACCES, (try? FileSystem.entries(of: folder)) == nil {
            return Refusal(
                "macOS doesn't let Echo Library use this folder. Open System Settings, Privacy & Security, Files and Folders, and switch on everything under Echo Library."
            )
        }
        if !FileSystem.isDirectory(folder) { return Refusal("The music folder is not there. Connect its drive and try again.") }
        // The first thing a change writes is a note of the app. Its name would mean nothing to the person.
        if code == EPERM || code == EACCES, let notes, let path = (error as? FileError)?.path, path.hasPrefix(notes + "/") {
            return Refusal("Your music folder is write-protected, so nothing in it can be changed.")
        }
        if let notes { Log.write("\(error)", in: notes) }
        return Refusal(text(error))
    }
}

/// Makes sure that only one Echo Library works in a music folder.
final class FolderLock {
    private let descriptor: Int32

    init(_ notes: String) throws {
        descriptor = Darwin.open(notes / "lock", O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        // Other errors: some network drives can't lock.
        if descriptor >= 0, flock(descriptor, LOCK_EX | LOCK_NB) != 0, errno == EWOULDBLOCK {
            close(descriptor)
            throw Refusal("This music folder is already open in another Echo Library.")
        }
    }
    deinit { if descriptor >= 0 { close(descriptor) } }
}

/// Decides whether a folder can be used as the music folder.
public enum MusicFolder {
    /// The folder is there, but the app's notes in it are gone: an empty folder in the place where a drive was, or another folder that
    /// was given the same name.
    public static let replaced = "The music folder is empty or was replaced by another one. Open it again."

    /// The one way to write the path of a folder: no "/" at the end, and no detour through a link.
    public static func realPath(_ path: String) -> String {
        guard let real = realpath(path, nil) else {
            return path.count > 1 && path.hasSuffix("/") ? realPath(String(path.dropLast())) : path
        }
        defer { free(real) }
        return String(cString: real)
    }

    /// Why this folder is a bad choice, or nil.
    public static func problem(_ path: String, volumes: Volumes = .mac, home: String = NSHomeDirectory()) -> String? {
        let path = realPath(path)
        let home = realPath(home)
        guard FileSystem.isDirectory(path) else { return "This is not a folder." }
        let system = [
            "/", "/Users", "/Volumes", "/System", "/Library", "/Applications", "/private", "/private/var", "/private/etc", "/usr", home,
            home / "Library", home / "Applications",
        ]
        // What iCloud Drive, Dropbox, Google Drive and OneDrive show in the Finder lies in these two folders.
        if [home / "Library/Mobile Documents/", home / "Library/CloudStorage/"].contains(where: path.hasPrefix) {
            return
                "This folder is in iCloud Drive, Dropbox or another cloud service. There, songs can be online only, and other computers would get the app's notes too. Copy your music to a folder on this Mac or on a drive connected to it, then choose that folder."
        }
        if system.contains(path) || ["/System/", "/Library/", "/Applications/", home / "Library/"].contains(where: path.hasPrefix) {
            return "This folder holds more than music. Choose the folder your songs are in."
        }
        for volume in volumes.paths() where Card.isPlace(of: path, in: volume) {
            if EchoDrive.isEcho(volume) { return "This is the Echo's own drive. Choose the music folder on your Mac." }
            if FileSystem.isDirectory(volume / ".echo") {
                return
                    "This is the Echo's card. Echo Library works on a music folder on your Mac and then updates the card, so that there are always two copies. Copy your music to the Mac first, then choose that folder."
            }
        }
        if belongsToApple(path) {
            return
                "This folder belongs to Apple Music, which loses track of songs when another app renames them. Copy the songs you want on the Echo to a folder of their own, then choose that folder."
        }
        return access(path, W_OK) == 0 ? nil : "I can't write in this folder, so Echo Library can't use it."
    }

    /// Whether Music or iTunes keeps its songs in this folder, in a folder inside of it, or in one that it is inside of. An own folder next to
    /// the library of Music, as in "Music/My songs", is fine.
    private static func belongsToApple(_ path: String) -> Bool {
        func names(_ folder: String) -> [String] { ((try? FileSystem.entries(of: folder)) ?? []).map { $0.name.lowercased() } }
        let parts = path.lowercased().split(separator: "/")
        if parts.contains(where: { $0.hasSuffix(".musiclibrary") || ["media.localized", "itunes media", "itunes music"].contains($0) }) {
            return true
        }
        let isInside = [path, path / "Music", path / "iTunes"].flatMap(names).contains {
            $0.hasSuffix(".musiclibrary") || $0 == "media.localized" || $0.hasPrefix("itunes library.")
                || $0.hasPrefix("automatically add to ")
        }
        var folder = path.parentFolder
        while !isInside, folder.count > 1, folder != NSHomeDirectory(), !FileSystem.isMountPoint(folder) {
            if names(folder).contains(where: { $0.hasPrefix("itunes library.") || $0.hasPrefix("automatically add to ") }) { return true }
            folder = folder.parentFolder
        }
        return isInside
    }

    /// The same folder on a drive that now has another name.
    public static func find(_ path: String, notesFolder: String = NoRules().notesFolder, volumes: Volumes = .mac) -> String? {
        if FileSystem.isDirectory(path) { return path }
        let parts = path.split(separator: "/", maxSplits: 2).map(String.init)
        guard parts.count >= 2, parts[0] == "Volumes" else { return nil }
        return volumes.paths().map { parts.count > 2 ? $0 / parts[2] : $0 }.first { FileSystem.isDirectory($0 / notesFolder) }
    }
}
