import Foundation

/// Something was not done, and this is the message for the person using the app. Work with many steps says in it how far it came.
public struct Refusal: LocalizedError, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}

/// A file could not be read or written.
public struct FileError: LocalizedError {
    public let path: String
    public let code: Int32
    init(_ path: String, _ code: Int32 = errno) {
        self.path = path
        self.code = code
    }
    var reason: String { String(cString: strerror(code)) }
    public var errorDescription: String? { "\(path.fileName): \(reason)" }
}

/// File access by the exact bytes of a name.
///
/// A name with accents can be written in more than one way ("é", or "e" and "´"). For Swift all of them are equal, but some disks only find
/// a file by the form that is stored. So names that were read from a disk are used as they are. New names are always composed, because the
/// Echo shows them the way they are stored.
package enum FileSystem {
    struct Info: Equatable {
        var size: Int
        var modified: Double
        var isDirectory: Bool
        var mode: mode_t
    }

    struct Entry {
        var name: String
        var isDirectory: Bool
        var isLink = false
    }

    static func info(_ path: String) -> Info? {
        var s = stat()
        guard stat(path, &s) == 0 else { return nil }
        let modified = Double(s.st_mtimespec.tv_sec) + Double(s.st_mtimespec.tv_nsec) / 1e9
        return Info(size: Int(s.st_size), modified: modified, isDirectory: s.st_mode & S_IFMT == S_IFDIR, mode: s.st_mode & 0o7777)
    }

    package static func exists(_ path: String) -> Bool { info(path) != nil }

    static func isDirectory(_ path: String) -> Bool { info(path)?.isDirectory == true }

    static func isLink(_ path: String) -> Bool {
        var s = stat()
        return lstat(path, &s) == 0 && s.st_mode & S_IFMT == S_IFLNK
    }

    /// Whether a place that was read from a file really is inside a folder: it doesn't lead up or start anywhere else, and no part of it is
    /// a link. A music folder or a card can come from somebody else, and its notes must not name other files of the Mac.
    /// - Parameter orLinkItself: The last part may be a link. Moving a file never follows a link with the name it is to get.
    static func isInside(_ folder: String, _ place: String, orLinkItself: Bool = false) -> Bool {
        // Byte by byte, like the Mac itself reads a path: to Swift a "/" with an accent after it is one letter, and not a "/".
        let parts = place.utf8.split(separator: UInt8(ascii: "/"), omittingEmptySubsequences: false).map { [UInt8]($0) }
        let up: [[UInt8]] = [[], Array(".".utf8), Array("..".utf8)]
        guard !place.isEmpty, !place.utf8.contains(0), !parts.contains(where: up.contains) else { return false }
        var path = [UInt8](folder.utf8)
        for (index, part) in parts.enumerated() {
            path += [UInt8(ascii: "/")] + part
            var s = stat()
            let isLink = (path + [0]).withUnsafeBufferPointer { name in
                name.withMemoryRebound(to: CChar.self) { lstat($0.baseAddress!, &s) == 0 && s.st_mode & S_IFMT == S_IFLNK }
            }
            if isLink, !(orLinkItself && index == parts.count - 1) { return false }
        }
        return true
    }

    /// The visible and hidden files and folders in a folder, without "." and "..". Special files are left out, and links as well unless they
    /// are asked for.
    static func entries(of folder: String, linksToo: Bool = false) throws -> [Entry] {
        guard let handle = opendir(folder) else { throw FileError(folder) }
        defer { closedir(handle) }
        var found: [Entry] = []
        while true {
            errno = 0
            guard let next = readdir(handle) else {
                if errno != 0 { throw FileError(folder) }  // not the end of the folder, but a drive that can't be read any more
                break
            }
            let kind = Int32(next.pointee.d_type)
            let name = withUnsafePointer(to: &next.pointee.d_name) {
                $0.withMemoryRebound(to: CChar.self, capacity: Int(next.pointee.d_namlen) + 1) { String(cString: $0) }
            }
            if name == "." || name == ".." { continue }
            if kind == DT_DIR || kind == DT_REG {
                found.append(Entry(name: name, isDirectory: kind == DT_DIR))
            } else if kind == DT_LNK {
                if linksToo { found.append(Entry(name: name, isDirectory: isDirectory(folder / name), isLink: true)) }
            } else if kind == DT_UNKNOWN, let info = info(folder / name) {
                found.append(Entry(name: name, isDirectory: info.isDirectory))
            }
        }
        return found
    }

    /// Folders that macOS shows as one file, and that hold sounds of their own.
    private static let packages = [".app", ".band", ".logicx", ".musiclibrary", ".photoslibrary", ".bundle", ".framework"]
    /// Folders in which Windows and network drives keep deleted files and their own notes.
    private static let systemFolders: Set = [
        "$recycle.bin", "recycler", "system volume information", "lost+found", "#recycle", "#snapshot", "@eadir", "@recycle",
    ]

    /// Whether `files` looks into a folder with this name.
    static func isOrdinaryFolder(_ name: String) -> Bool {
        let name = name.lowercased()
        return !name.hasPrefix(".") && !systemFolders.contains(name) && !packages.contains(where: name.hasSuffix)
    }

    /// Every file below a folder, as a path relative to it. Hidden files, hidden folders, packages and folders of the system are skipped.
    /// - Parameters:
    ///   - leftOut: Called for links and for folders that can't be opened. Without it, such a folder is an error.
    static func files(
        below root: String, where wanted: (String) -> Bool, leftOut: ((_ path: String, _ problem: FolderProblem) -> Void)? = nil
    ) throws -> [String] {
        var found: [String] = []
        func visit(_ relative: String) throws {
            for entry in try entries(of: root / relative, linksToo: leftOut != nil) where !entry.name.hasPrefix(".") {
                let path = relative / entry.name
                if entry.isLink {
                    if entry.isDirectory || wanted(entry.name) { leftOut?(path, .isLink) }
                } else if !entry.isDirectory {
                    if wanted(entry.name) { found.append(path) }
                } else if isOrdinaryFolder(entry.name) {
                    do { try visit(path) } catch let error as FileError {
                        guard let leftOut, error.path == root / path else { throw error }
                        if error.code != ENOENT { leftOut(path, .cantBeOpened(error)) }  // otherwise it was removed just now
                    }
                }
            }
        }
        try visit("")
        return found
    }

    enum FolderProblem {
        case isLink
        case cantBeOpened(FileError)
    }

    static func makeFolder(_ path: String) throws {
        if isDirectory(path) { return }
        let parent = path.parentFolder
        if !parent.isEmpty, parent != path { try makeFolder(parent) }
        try DiskTrouble.check(path, needsRoom: true)
        if mkdir(path, 0o755) != 0, errno != EEXIST { throw FileError(path) }
    }

    /// The same path with the last name spelled the way macOS has it in memory.
    ///
    /// On exFAT and FAT disks a file can be opened with composed and with split accents, but it can only be renamed, replaced and removed
    /// with this spelling. With another one the change fails, and exFAT even keeps both the old and the new name.
    static func spelling(of path: String) -> String {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_NAME)
        // The answer has its own length first, then where the name is, counted from there.
        var answer = [UInt8](zeros: 2048)
        guard getattrlist(path, &wanted, &answer, answer.count, UInt32(FSOPT_NOFOLLOW)) == 0 else { return path }
        let start = 4 + Int(answer.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int32.self) })
        return path.parentFolder / String(decoding: answer[start...].prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Removes a file, a link, or an empty folder.
    package static func remove(_ path: String) throws {
        try DiskTrouble.check(path)
        let known = spelling(of: path)
        if (isDirectory(path) && !isLink(path) ? rmdir(known) : unlink(known)) != 0 { throw FileError(path) }
    }

    /// Moves a file and creates the folders it needs. It never replaces another file.
    static func move(_ from: String, to: String) throws {
        try makeFolder(to.parentFolder)
        // The place can be taken by the same file, when only capital letters change.
        if exists(to) || isLink(to), !isSameFile(from, to) { throw FileError(to, EEXIST) }
        try DiskTrouble.check(from)
        if rename(spelling(of: from), to) != 0 { throw FileError(from) }
    }

    /// Puts a finished file into the place of another one.
    static func replace(_ path: String, with finished: String) throws {
        try DiskTrouble.check(path)
        if rename(spelling(of: finished), spelling(of: path)) != 0 { throw FileError(path) }
    }

    /// Removes a folder and its parents, up to `top`, as long as nothing but macOS's own hidden files is left in them. If an earlier try was
    /// interrupted, some of them are gone already.
    static func removeEmptyFolders(from folder: String, upTo top: String) {
        var folder = folder
        while folder != top, folder.hasPrefix(top + "/") {
            if exists(folder) {
                guard let rest = try? entries(of: folder) else { return }
                guard rest.allSatisfy({ !$0.isDirectory && ($0.name == ".DS_Store" || $0.name.hasPrefix("._")) }) else { return }
                for file in rest where exists(folder / file.name) { try? remove(folder / file.name) }
                guard (try? remove(folder)) != nil else { return }
            }
            folder = folder.parentFolder
        }
    }

    /// Whether two paths lead to the same file, for example because the disk doesn't care about capital letters.
    static func isSameFile(_ a: String, _ b: String) -> Bool {
        var first = stat()
        var second = stat()
        return lstat(a, &first) == 0 && lstat(b, &second) == 0 && first.st_ino == second.st_ino && first.st_dev == second.st_dev
    }

    /// Whether macOS knows nothing about a file but where it came from. Colors, comments and icons are remarks. A file that is gone has none.
    static func hasNoRemarks(_ path: String) -> Bool {
        let count = listxattr(path, nil, 0, XATTR_NOFOLLOW)
        if count <= 0 { return count == 0 || errno == ENOENT }
        var names = [CChar](repeating: 0, count: count)
        guard listxattr(path, &names, count, XATTR_NOFOLLOW) == count else { return false }
        let own: Set = ["com.apple.provenance", "com.apple.quarantine", "com.apple.lastuseddate#PS", "com.apple.macl"]
        return names.split(separator: 0).allSatisfy { own.contains(String(decoding: $0.map(UInt8.init(bitPattern:)), as: UTF8.self)) }
    }

    /// Whether nothing is in the way. A file can always get other capital letters.
    static func canMove(_ from: String, to: String) -> Bool {
        var folder = to.parentFolder
        while !folder.isEmpty, !exists(folder) { folder = folder.parentFolder }
        return isDirectory(folder) && (!exists(to) || isSameFile(from, to))
    }

    static func isMountPoint(_ path: String) -> Bool {
        var a = stat()
        var b = stat()
        return stat(path, &a) == 0 && stat(path + "/..", &b) == 0 && a.st_dev != b.st_dev
    }

    static func mountPoint(_ drive: statfs) -> String {
        withUnsafePointer(to: drive.f_mntonname) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MAXPATHLEN)) { String(cString: $0) }
        }
    }

    /// The kind of disk a file is on, for example "apfs" or "exfat".
    static func diskFormat(_ path: String) -> String {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return "" }
        return withUnsafePointer(to: &s.f_fstypename) {
            $0.withMemoryRebound(to: CChar.self, capacity: Int(MFSTYPENAMELEN)) { String(cString: $0) }
        }
    }

    static func space(_ path: String) -> (free: Int, total: Int)? {
        var s = statfs()
        guard statfs(path, &s) == 0 else { return nil }
        return (Int(s.f_bavail) * Int(s.f_bsize), Int(s.f_blocks) * Int(s.f_bsize))
    }

    // MARK: small files that belong to the app

    static func load<T: Decodable>(_ type: T.Type, from path: String) throws -> T? {
        guard exists(path) else { return nil }
        let file = try OpenFile(reading: path)
        return try JSONDecoder().decode(type, from: Data(file.read(at: 0, count: file.size)))
    }

    /// Writes the file next to the old one and swaps them, so that there is always one complete version.
    static func save<T: Encodable>(_ value: T, to path: String, fully: Bool = true) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        try save([(path, [UInt8](encoder.encode(value)))], fully: fully)
    }

    /// When there is no room for one of the files, none of them is changed.
    package static func save(_ files: [(path: String, bytes: [UInt8])], fully: Bool = true) throws {
        let unfinished = files.map { $0.path + ".part" }
        do {
            for (path, file) in zip(unfinished, files) {
                let new = try OpenFile(creating: path)
                try new.write(file.bytes, at: 0)
                try new.flush(fully: fully)
            }
            for (path, file) in zip(unfinished, files) { try replace(file.path, with: path) }
        } catch {
            for path in unfinished where exists(path) { try? remove(path) }
            throw error
        }
    }
}

/// An open file, read and written at given places.
final class OpenFile {
    let path: String
    private let descriptor: Int32

    private init(_ path: String, _ flags: Int32) throws {
        descriptor = open(path, flags | O_CLOEXEC, 0o644)
        self.path = path
        if descriptor < 0 { throw FileError(path) }
    }

    /// - Parameter uncached: Read from the disk itself instead of the Mac's memory. This is how copies are checked.
    convenience init(reading path: String, uncached: Bool = false) throws {
        try self.init(path, O_RDONLY)
        if uncached { _ = fcntl(descriptor, F_NOCACHE, 1) }
    }
    /// Never through a link: what is written would land in the file that the link names.
    convenience init(updating path: String) throws { try self.init(path, O_RDWR | O_NOFOLLOW) }
    /// A link with this name is taken away, like any file that was there before.
    convenience init(creating path: String) throws {
        try DiskTrouble.check(path, needsRoom: true)
        if FileSystem.isLink(path) { unlink(path) }
        try self.init(path, O_RDWR | O_CREAT | O_TRUNC | O_NOFOLLOW)
    }
    deinit { close(descriptor) }

    var size: Int {
        var s = stat()
        return fstat(descriptor, &s) == 0 ? Int(s.st_size) : 0
    }

    /// Fewer bytes come back only at the end of the file.
    func read(at offset: Int, count: Int) throws -> [UInt8] {
        guard count > 0 else { return [] }
        return try [UInt8](unsafeUninitializedCapacity: count) { buffer, filled in
            while filled < count {
                let got = pread(descriptor, buffer.baseAddress! + filled, count - filled, off_t(offset + filled))
                if got < 0 {
                    if errno == EINTR { continue }
                    throw FileError(path)
                }
                if got == 0 { break }
                filled += got
            }
        }
    }

    func write(_ bytes: [UInt8], at offset: Int) throws {
        try DiskTrouble.check(path, needsRoom: offset + bytes.count > size) { try put(bytes.prefix(bytes.count / 2), at: offset) }
        try put(bytes[...], at: offset)
    }

    private func put(_ bytes: ArraySlice<UInt8>, at offset: Int) throws {
        try bytes.withUnsafeBytes { buffer in
            var done = 0
            while done < buffer.count {
                let put = pwrite(descriptor, buffer.baseAddress! + done, buffer.count - done, off_t(offset + done))
                if put < 0 {
                    if errno == EINTR { continue }
                    throw FileError(path)
                }
                done += put
            }
        }
    }

    /// Hands everything over to the drive.
    /// - Parameter fully: Wait until the drive has really stored it, and not only in its own memory.
    func flush(fully: Bool = true) throws {
        if fully, fcntl(descriptor, F_FULLFSYNC) == 0 { return }
        if fsync(descriptor) != 0 { throw FileError(path) }
    }
}

infix operator / : MultiplicationPrecedence
extension String {
    /// Joins two parts of a path. An empty part adds nothing.
    package static func / (a: String, b: String) -> String { a.isEmpty ? b : b.isEmpty ? a : a.hasSuffix("/") ? a + b : a + "/" + b }

    /// The same text with composed accents.
    package var composed: String { precomposedStringWithCanonicalMapping }

    package var parentFolder: String {
        guard let slash = lastIndex(of: "/") else { return "" }
        return slash == startIndex ? "/" : String(self[..<slash])
    }
    package var fileName: String { lastIndex(of: "/").map { String(self[index(after: $0)...]) } ?? self }

    /// "Song.mp3" as "Song" and ".mp3".
    package var nameAndEnding: (name: String, ending: String) {
        guard let dot = lastIndex(of: "."), dot != startIndex else { return (self, "") }
        return (String(self[..<dot]), String(self[dot...]))
    }

    /// For comparing names the way Mac, exFAT and FAT disks do.
    package var folded: String { folding(options: .caseInsensitive, locale: nil).composed }
}
