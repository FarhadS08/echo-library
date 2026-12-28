import Foundation

public struct Song: Identifiable, Equatable, Sendable {
    /// Made from the sound, so it stays the same when the song is edited, renamed or copied to the card.
    public var id: String
    /// The place in the music folder, for example "Rock/Queen - One Vision.mp3".
    public var path: String
    /// Where the file is right now. Removed songs are somewhere else than `path`.
    public var file: String
    public var details: Details
    public var size: Int
    public var changed: Double
    /// Why this song can't be changed, or nil.
    public var lock: String?
    public var removed: Date?

    public var folder: String { path.parentFolder }
    /// Songs without a title are shown with the name of their file.
    public var title: String { details.title.isEmpty ? path.fileName.nameAndEnding.name : details.title }
}

/// A file that looks like a song but can't be read. It is shown to the person and never copied to the card.
public struct SkippedFile: Equatable, Sendable {
    public var path: String
    public var reason: String
}

extension SkippedFile {
    /// A link, or a folder that could not be opened while looking for songs.
    init(_ path: String, _ problem: FileSystem.FolderProblem) {
        switch problem {
        case .isLink: self.init(path: path, reason: "this is a link, not a file")
        case .cantBeOpened(let error): self.init(path: path, reason: "can't be opened: \(error.reason)")
        }
    }
}

public struct WorkProgress: Equatable, Sendable {
    public var done: Int
    /// 0 when nobody can say how much there is to do.
    public var total: Int
    public var text: String
    public init(done: Int, total: Int, text: String) {
        self.done = done
        self.total = total
        self.text = text
    }
}

public typealias ProgressReport = (WorkProgress) -> Void

/// One change to some songs. It is completely planned before the first file is touched.
public struct Change: Codable, Sendable {
    public enum Kind: String, Codable, Sendable { case edit, move, remove, restore }

    public struct Step: Codable, Sendable {
        public var id: String
        /// Both places are relative to the music folder.
        public var from: String
        public var to: String
        /// Without the cover, because all steps of a change share the same one.
        public var edit = Edit()
        public var getsCover = false
    }

    public var kind: Kind
    public var steps: [Step] = []
    public var cover: Data?
    public var date = Date()
}

/// Rules that a library can have on top of the general ones. See docs/development.md, "Your own rules".
public protocol LibraryRules: Sendable {
    /// Folders for the notes of the app and for removed songs, relative to the music folder.
    var notesFolder: String { get }
    var removedFolder: String { get }
    /// A name for the song that is better than the fingerprint of its sound.
    func identity(of song: Details) -> String?
    /// Why this song can't be changed.
    func lock(for path: String, _ details: Details) -> String?
    /// Throws a `Refusal` when nothing may be changed right now.
    func begin() throws
    /// Checks a change and can adjust names and details before anything is written.
    func review(_ change: inout Change, in library: Library) throws
    /// Called when all files are in place. It can be called twice for the same change if the Mac was switched off in between.
    /// - Returns: Whatever `revert` needs.
    func record(_ change: Change, in library: Library) throws -> Any?
    func revert(_ change: Change, _ memo: Any?, in library: Library) throws
    /// Last work on the songs before the card is updated. The library is read again afterwards.
    func beforeCardUpdate(_ report: ProgressReport) throws
}

extension LibraryRules {
    public var notesFolder: String { ".echo-library" }
    public var removedFolder: String { ".echo-library/removed" }
    public func identity(of song: Details) -> String? { nil }
    public func lock(for path: String, _ details: Details) -> String? { nil }
    public func begin() throws {}
    public func review(_ change: inout Change, in library: Library) throws {}
    public func record(_ change: Change, in library: Library) throws -> Any? { nil }
    public func revert(_ change: Change, _ memo: Any?, in library: Library) throws {}
    public func beforeCardUpdate(_ report: ProgressReport) throws {}
}

public struct NoRules: LibraryRules { public init() {} }
