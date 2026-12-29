import Foundation

/// Writes new details into a song file. This is the only place where the app changes a song.
///
/// The sound itself is never changed. When the new details have the same length as the old ones, only they are written, and a note with the
/// old bytes is kept until everything has arrived. Otherwise a new file is made in the folder of the notes, compared with the song, and then
/// takes its place.
struct SongWriter {
    /// The folder that all songs are in.
    let root: String
    /// Where the note is kept while a song is being written.
    let note: String
    /// Where a new file is made before it takes the place of the old one. It is on the same drive, so it only has to be renamed.
    private let unfinished: String

    init(root: String, notes: String) {
        self.root = root
        note = notes / "pending.json"
        unfinished = notes / "unfinished"
    }

    var isInterrupted: Bool { FileSystem.exists(note) }

    private struct Note: Codable {
        struct Part: Codable {
            var offset: Int
            var old: Data
            var new: Data
        }
        var path: String
        var size: Int
        var parts: [Part]
    }

    /// The file becomes `head`, then its own bytes `sound`, then `tail`.
    /// - Parameter check: Looks at the finished file. When it throws, the song stays as it was.
    func write(_ path: String, head: [UInt8], sound: Range<Int>, tail: [UInt8], check: (_ file: String) throws -> Void) throws {
        let file = try OpenFile(reading: path)
        let size = file.size
        guard sound.upperBound <= size else { throw TagError.damaged("the sound is cut off") }
        if head.count == sound.lowerBound, tail.count == size - sound.upperBound {
            let parts = [
                Note.Part(offset: 0, old: Data(try file.read(at: 0, count: sound.lowerBound)), new: Data(head)),
                Note.Part(offset: sound.upperBound, old: Data(try file.read(at: sound.upperBound, count: tail.count)), new: Data(tail)),
            ]
            try overwrite(path, size: size, parts.filter { $0.old != $0.new }, check)
        } else {
            try rebuild(path, from: file, head: head, sound: sound, tail: tail, check)
        }
    }

    private func overwrite(_ path: String, size: Int, _ parts: [Note.Part], _ check: (String) throws -> Void) throws {
        if parts.isEmpty { return }
        guard path.hasPrefix(root + "/") else { throw FileError(path, EINVAL) }
        let file = try OpenFile(updating: path)  // before the note, because a song that is write-protected ends here
        try recover()
        try FileSystem.save(Note(path: String(path.dropFirst(root.count + 1)), size: size, parts: parts), to: note)
        do {
            for part in parts { try file.write([UInt8](part.new), at: part.offset) }
            try file.flush()
            try check(path)
        } catch {
            // If this fails too, the drive is gone, and the note is used the next time.
            if (try? putBack(parts, into: file)) != nil { try? FileSystem.remove(note) }
            throw error
        }
        try FileSystem.remove(note)
    }

    private func putBack(_ parts: [Note.Part], into file: OpenFile) throws {
        for part in parts { try file.write([UInt8](part.old), at: part.offset) }
        try file.flush()
    }

    private func rebuild(
        _ path: String, from old: OpenFile, head: [UInt8], sound: Range<Int>, tail: [UInt8], _ check: (String) throws -> Void
    ) throws {
        guard access(path, W_OK) == 0 else { throw FileError(path) }  // a new file could replace it, but it is protected for a reason
        let step = 1 << 20
        do {
            let new = try OpenFile(creating: unfinished)
            try new.write(head, at: 0)
            for at in stride(from: sound.lowerBound, to: sound.upperBound, by: step) {
                try new.write(old.read(at: at, count: min(step, sound.upperBound - at)), at: head.count + at - sound.lowerBound)
            }
            try new.write(tail, at: head.count + sound.count)
            try new.flush()
            let copy = try OpenFile(reading: unfinished)
            guard copy.size == head.count + sound.count + tail.count else { throw FileError(path, EIO) }
            for at in stride(from: sound.lowerBound, to: sound.upperBound, by: step) {
                let count = min(step, sound.upperBound - at)
                guard try old.read(at: at, count: count) == copy.read(at: head.count + at - sound.lowerBound, count: count) else {
                    throw FileError(path, EIO)
                }
            }
            try check(unfinished)
            keepAttributes(of: path, on: unfinished)
            try FileSystem.replace(path, with: unfinished)
        } catch {
            if FileSystem.exists(unfinished) { try? FileSystem.remove(unfinished) }
            throw error
        }
    }

    /// Permissions always, Finder tags and comments only where the disk can store them inside the file.
    private func keepAttributes(of path: String, on copy: String) {
        if let mode = FileSystem.info(path)?.mode { chmod(copy, mode) }
        if ["apfs", "hfs"].contains(FileSystem.diskFormat(path)) {
            copyfile(path, copy, nil, copyfile_flags_t(COPYFILE_ACL | COPYFILE_XATTR))
        }
    }

    /// Call this before anything else: if the app or the disk stopped in the middle of `write`, the song gets its old bytes back.
    ///
    /// When that is not possible, the note is put aside. One song must never keep the whole library from opening.
    /// - Returns: The song that was repaired.
    @discardableResult func recover() throws -> String? {
        if FileSystem.exists(unfinished) { try? FileSystem.remove(unfinished) }
        guard FileSystem.exists(note) else { return nil }
        if let old = (try? FileSystem.load(Note.self, from: note)) ?? nil, let isRepaired = try? repair(old) {
            try FileSystem.remove(note)
            return isRepaired ? old.path : nil
        }
        try FileSystem.replace(note + ".old", with: note)
        return nil
    }

    /// - Returns: False when the song already has its old bytes.
    private func repair(_ note: Note) throws -> Bool {
        let path = root / note.path
        // The note is a file like any other, so it is not believed blindly: only a song of this folder, and only bytes that are in it.
        let fits =
            note.size >= 0
            && note.parts.allSatisfy {
                (0...note.size).contains($0.offset) && $0.old.count == $0.new.count && $0.old.count <= note.size - $0.offset
            }
        guard FileSystem.isInside(root, note.path), fits else { throw FileError(path, EINVAL) }
        guard FileSystem.info(path)?.size == note.size else { throw FileError(path, ENOENT) }  // not here (any more)
        let now = try OpenFile(reading: path)
        let bytes = try note.parts.map { try now.read(at: $0.offset, count: $0.old.count) }
        if zip(bytes, note.parts).allSatisfy({ $0 == [UInt8]($1.old) }) { return false }
        for (bytes, part) in zip(bytes, note.parts) {
            let isOurs = zip(bytes, zip(part.old, part.new)).allSatisfy { $0 == $1.0 || $0 == $1.1 }
            guard isOurs else { throw FileError(path, EBUSY) }  // another program has written into the song since then
        }
        try putBack(note.parts, into: OpenFile(updating: path))
        return true
    }
}
