import Foundation

/// The memory card of the Echo, in the Mac's card slot or in the connected Echo.
public struct Card: Equatable, Sendable {
    public var path: String
    /// Every card has its own number, so that the app can tell several cards apart.
    public var id: String
    public var free: Int
    public var total: Int
    public var isWritable: Bool
    /// The smallest amount of room that a file takes.
    let block: Int

    init(_ path: String) {
        var s = statfs()
        statfs(path, &s)
        let number =
            FileSystem.isMountPoint(path)
            ? try? URL(fileURLWithPath: path).resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString : nil
        self.path = path
        id = number ?? Checksum.hex(Array(path.utf8))
        free = Int(s.f_bavail) * Int(s.f_bsize)
        total = Int(s.f_blocks) * Int(s.f_bsize)
        block = max(Int(s.f_bsize), 512)
        isWritable = s.f_flags & UInt32(MNT_RDONLY) == 0
    }

    static let unplugged = "The card is no longer connected. Connect it and press Update card again."
    static let notFound =
        "I can't find the Echo's card. Connect the Echo with the cable and choose Drive on its screen, or put the card into the Mac. A new card has to be in the Echo once first."

    /// The card when there is no library to compare it with: the first drive that the Echo has used. This only asks whether the hidden folder
    /// is there and reads no list of files, so that macOS doesn't ask for access to drives that have nothing to do with the Echo.
    public static func find(_ volumes: Volumes) -> Card? {
        volumes.paths().first { !EchoDrive.isEcho($0) && FileSystem.isDirectory($0 / ".echo") }.map { Card($0) }
    }

    /// The name of a card says nothing. But the Echo makes a hidden folder called ".echo" on every card it has used, so only a drive with that
    /// folder is a card. Similar folders alone are not enough: that could be somebody's backup.
    /// - Parameter id: Only the card with this number.
    static func find(_ volumes: Volumes, for library: Library, id: String? = nil) -> Card? {
        let tops = Set(
            library.songs.values.compactMap { $0.path.split(separator: "/").dropLast().first.map { Names.onCard(String($0)).folded } })
        var best: (score: Int, path: String)?
        for path in volumes.paths() where !isPlace(of: library.root, in: path) && !EchoDrive.isEcho(path) {
            guard let names = try? FileSystem.entries(of: path).filter(\.isDirectory).map(\.name) else { continue }
            guard names.contains(".echo"), id == nil || Card(path).id == id else { continue }
            let score = Set(names.map(\.folded)).intersection(tops).count
            if score > best?.score ?? -1 { best = (score, path) }
        }
        return best.map { Card($0.path) }
    }

    static func isPlace(of folder: String, in volume: String) -> Bool { folder == volume || folder.hasPrefix(volume + "/") }
}
