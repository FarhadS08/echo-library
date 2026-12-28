import Foundation

/// Lets tests find out what happens when the disk fails or the power is cut, at any moment.
///
/// Everything that changes something on a disk asks `check` first. The released app has no trouble.
final class DiskTrouble: @unchecked Sendable {
    enum Kind: CaseIterable {
        /// Nothing can be written any more, not even to tidy up.
        case powerCut
        /// One change fails, and all others work.
        case singleError
        /// There is no more room. Files can still be removed and renamed.
        case fullDisk
    }

    #if DEBUG
    @TaskLocal static var current: DiskTrouble?
    #endif

    private let kind: Kind
    private var left: Int
    var hasHappened: Bool { left < 0 }

    /// - Parameter changes: How many changes still work.
    init(_ kind: Kind, after changes: Int) {
        self.kind = kind
        left = changes
    }

    private func isNow(needsRoom: Bool) -> Bool {
        if kind == .fullDisk, !needsRoom { return false }
        left -= 1
        return kind == .singleError ? left == -1 : left < 0
    }

    /// - Parameter half: What gets done when the trouble starts in the middle of it.
    static func check(_ path: String, needsRoom: Bool = false, half: () throws -> Void = {}) throws {
        #if DEBUG
        if let current, current.isNow(needsRoom: needsRoom) {
            if current.left == -1 { try half() }
            throw FileError(path, current.kind == .fullDisk ? ENOSPC : EIO)
        }
        #endif
    }
}
