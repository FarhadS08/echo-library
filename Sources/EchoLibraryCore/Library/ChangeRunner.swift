import Foundation

/// Carries out changes of song files so that in the end either every song of a change is changed, or none.
///
/// The whole change is written down before the first song is touched, and the old details of every song before it is edited. When the app
/// was stopped in the middle (the drive was pulled out, the Mac lost power), `finish` goes on where it was. If that is not possible, because
/// one of the songs is write-protected for example, everything is taken back.
final class ChangeRunner {
    private struct Journal: Codable {
        var change: Change
        /// Something didn't work, so the songs get their old names and details.
        var isTakenBack = false
        var tries = 0
    }

    private let root: String
    private let notes: String
    private let removedFolder: String
    private let writer: SongWriter
    /// The name of the sound in a file, which says whether it is still the same song.
    private let sound: (_ file: String) -> String?
    private let log: (String) -> Void
    private let journal: String
    private let oldDetails: String

    init(root: String, notes: String, removedFolder: String, sound: @escaping (String) -> String?) {
        self.root = root
        self.notes = notes
        self.removedFolder = removedFolder
        self.sound = sound
        writer = SongWriter(root: root, notes: notes)
        log = { Log.write($0, in: notes) }
        journal = notes / "change.json"
        oldDetails = notes / "change"
    }

    // MARK: doing and undoing

    /// - Parameter record: The last step, when all songs are ready.
    /// - Returns: What `undo` needs, and the result of `record`.
    func run<T>(_ change: Change, then record: () throws -> T) throws -> (old: [TagChange], result: T) {
        try begin(change)
        do {
            let old = try change.steps.indices.map { try carryOut(change, $0, root / change.steps[$0].from) }
            let result = try record()
            try? end()  // when this fails, the next start finds a change that is complete already
            return (old, result)
        } catch {
            try takeBack(change, because: error)
            throw error
        }
    }

    /// Whether every song is still where the change left it. Otherwise the change can't be undone, now or later.
    func check(undoOf change: Change) throws {
        for step in change.steps where find(step) != root / step.to {
            throw Refusal("\(step.to.fileName) is no longer where it was, so this can't be undone.")
        }
    }

    /// If this is interrupted or doesn't work, all songs keep their new details.
    /// - Parameters:
    ///   - revert: The last step, when all songs have their old details again.
    ///   - record: Called when it didn't work, because `revert` may have been called already.
    func undo(_ change: Change, _ old: [TagChange], then revert: () throws -> Void, otherwise record: () throws -> Void) throws {
        try check(undoOf: change)
        try begin(change)
        do {
            for (i, old) in old.enumerated() { try keep(old, i) }
            try takeBack(change)
            try revert()
            try FileSystem.save(Journal(change: change, isTakenBack: true), to: journal)
        } catch {
            try finish(change)
            try record()
            try? end()
            throw error
        }
        try? end()  // when this fails, the next start finds a change that is taken back already
    }

    private func begin(_ change: Change) throws {
        // Places also come from the list of removed songs and from what was typed. A linked folder would lead out of the music folder.
        let isInside = { FileSystem.isInside(self.root, $0, orLinkItself: true) }
        guard change.steps.allSatisfy({ isInside($0.from) && isInside($0.to) }) else {
            throw Refusal("That would put a song outside of your music folder, so nothing was changed.")
        }
        removeOldDetails()
        try FileSystem.save(Journal(change: change), to: journal)
    }

    private func end() throws {
        if FileSystem.exists(journal) { try FileSystem.remove(journal) }
        removeOldDetails()
    }

    /// Can be repeated: a step that is already done changes nothing.
    /// - Parameter file: Where the song is now.
    private func carryOut(_ change: Change, _ i: Int, _ file: String) throws -> TagChange {
        let step = change.steps[i]
        var edit = step.edit
        if step.getsCover, let cover = change.cover { edit.cover = [UInt8](cover) }
        let old = edit.isEmpty ? [:] : try Tags.edit(file, edit, with: writer) { try keep($0, i) }
        try move(file, from: root / step.from, to: root / step.to)
        return old
    }

    private func takeBack(_ change: Change) throws {
        for (i, step) in change.steps.enumerated().reversed() {
            guard let file = find(step) else {
                log("not found, so it was not taken back: \(step.from) -> \(step.to)")
                continue
            }
            if let old = try kept(i) { try Tags.undo(file, old, with: writer) }
            try move(file, from: root / step.to, to: root / step.from)
        }
    }

    private func takeBack(_ change: Change, because error: Error) throws {
        do {
            try? FileSystem.save(Journal(change: change, isTakenBack: true), to: journal)
            try takeBack(change)
            try end()
        } catch let second {
            log("\(error), and it could not be taken back: \(second)")
            throw Refusal(
                "\(PlainError.text(error)) Only some of the songs may be changed now. Echo Library puts that right before your next change."
            )
        }
    }

    private func finish(_ change: Change) throws {
        for (i, step) in change.steps.enumerated() {
            if let file = find(step) {
                _ = try carryOut(change, i, file)
            } else {
                log("not found, so it was not changed: \(step.from) -> \(step.to)")
            }
        }
    }

    /// - Parameters:
    ///   - file: Where the song is. After an interruption that can be the new place already, but with the old capital letters.
    ///   - old: The place it leaves. A folder that is empty now is removed.
    private func move(_ file: String, from old: String, to place: String) throws {
        let isThere = file.utf8.elementsEqual(place.utf8) && FileSystem.spelling(of: file).fileName == place.fileName
        if !isThere { try FileSystem.move(file, to: place) }
        if old.parentFolder == place.parentFolder { return }
        let removed = root / removedFolder
        FileSystem.removeEmptyFolders(from: old.parentFolder, upTo: old.hasPrefix(removed + "/") ? removed : root)
    }

    /// Where the song of a step is right now. Another file can have taken its place since then.
    ///
    /// Nothing is ever moved to a place that is taken. So when there is the same sound in both places, the old one was filled later.
    private func find(_ step: Change.Step) -> String? {
        [step.to, step.from].map { root / $0 }.first { FileSystem.exists($0) && sound($0) == Library.sound(of: step.id) }
    }

    // MARK: after an interruption

    var isInterrupted: Bool { FileSystem.exists(journal) || writer.isInterrupted }

    /// Goes on with a change that was interrupted. Call this before reading or changing songs.
    /// - Parameter isLastChance: After three of them, a change that can't be finished is given up.
    func finish(isLastChance: Bool, record: (Change) throws -> Void) throws {
        for file in try FileSystem.entries(of: notes) where file.name.hasSuffix(".part") {
            try? FileSystem.remove(notes / file.name)
        }
        try writer.recover()
        guard FileSystem.exists(journal) else { return removeOldDetails() }
        guard var note = (try? FileSystem.load(Journal.self, from: journal)) ?? nil else { return try end() }
        // The journal is a file like any other, so it is not believed blindly: every place in it has to be inside the music folder.
        guard note.change.steps.allSatisfy({ FileSystem.isInside(root, $0.from) && FileSystem.isInside(root, $0.to) }) else {
            log("the journal names places outside of the music folder, so it is not carried out")
            return try end()
        }
        do {
            if !note.isTakenBack {
                do {
                    try finish(note.change)
                    try record(note.change)
                    return try end()
                } catch {
                    log("could not be finished, so it is taken back: \(error)")
                    note.isTakenBack = true
                    try FileSystem.save(note, to: journal)
                }
            }
            try takeBack(note.change)
            try end()
        } catch {
            guard isLastChance else { return }
            note.tries += 1
            log("could not be taken back: \(error)")
            if note.tries < 3 {
                try? FileSystem.save(note, to: journal)
                throw Refusal("An earlier change has to be taken back first, but that didn't work. \(PlainError.text(error))")
            }
            try FileSystem.replace(journal + ".old", with: journal)
            removeOldDetails()
        }
    }

    // MARK: old details

    private func place(_ i: Int) -> String { oldDetails / "\(i).json" }

    /// After an interruption a song can have its new details already. So what was written down first stays.
    private func keep(_ old: TagChange, _ i: Int) throws {
        if old.isEmpty || FileSystem.exists(place(i)) { return }
        try FileSystem.makeFolder(oldDetails)
        try FileSystem.save(old.mapValues { $0.map { Data($0) } }, to: place(i), fully: false)  // writing the song waits for the drive
    }

    private func kept(_ i: Int) throws -> TagChange? {
        try FileSystem.load([String: [Data]].self, from: place(i))?.mapValues { $0.map { [UInt8]($0) } }
    }

    private func removeOldDetails() {
        for entry in (try? FileSystem.entries(of: oldDetails)) ?? [] { try? FileSystem.remove(oldDetails / entry.name) }
        if FileSystem.exists(oldDetails) { try? FileSystem.remove(oldDetails) }
    }
}
