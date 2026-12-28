import Foundation

/// The drives that are connected to the Mac. Tests use their own.
public struct Volumes: Sendable {
    public var paths: @Sendable () -> [String]
    public var isConnected: @Sendable (String) -> Bool

    public init(paths: @escaping @Sendable () -> [String], isConnected: @escaping @Sendable (String) -> Bool) {
        self.paths = paths
        self.isConnected = isConnected
    }

    public static let mac = Volumes(
        paths: {
            // This list comes from the system's memory. So it wakes up no drive, and it doesn't wait for a network drive that is gone.
            var drives = Array(repeating: statfs(), count: Int(max(0, getfsstat(nil, 0, MNT_NOWAIT))) + 8)
            let count = Int(getfsstat(&drives, Int32(drives.count * MemoryLayout<statfs>.stride), MNT_NOWAIT))
            return drives.prefix(max(0, count)).filter { $0.f_flags & UInt32(MNT_LOCAL) != 0 }.map(FileSystem.mountPoint).filter {
                $0.parentFolder == "/Volumes" && !$0.fileName.hasPrefix(".")
            }.sorted()
        },
        isConnected: { FileSystem.isMountPoint($0) })

    /// Exactly these folders, whether they are drives or not.
    public static func only(_ paths: String...) -> Volumes { only(paths) }
    public static func only(_ paths: [String]) -> Volumes {
        Volumes(paths: { paths.filter { FileSystem.isDirectory($0) } }, isConnected: { FileSystem.isDirectory($0) })
    }
}

/// Calls macOS's own tool for disks.
enum DiskUtility {
    @discardableResult static func run(_ arguments: String...) -> (isDone: Bool, output: Data) {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = arguments
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return (false, Data()) }
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus == 0, output)
    }

    static func info(_ disk: String) -> [String: Any] {
        (try? PropertyListSerialization.propertyList(from: run("info", "-plist", disk).output, format: nil)) as? [String: Any] ?? [:]
    }

    static func eject(_ volume: String) throws {
        if !run("eject", volume).isDone {
            throw Refusal("Another program is still using “\(volume.fileName)”. Close Finder windows that show it and try again.")
        }
    }

    /// Takes the card off and on again and lets macOS check its file system.
    /// - Returns: Where the card is now, or nil when it could not be checked because another program is using it.
    static func check(_ volume: String) throws -> String? {
        guard let disk = info(volume)["DeviceIdentifier"] as? String, run("unmount", disk).isDone else { return nil }
        let isHealthy = run("verifyVolume", disk).isDone
        for _ in 0..<5 {
            // macOS chooses the place in /Volumes itself. Everywhere else the card has to come back where it was.
            let isMounted = volume.hasPrefix("/Volumes/") ? run("mount", disk).isDone : run("mount", "-mountPoint", volume, disk).isDone
            if isMounted, let place = info(disk)["MountPoint"] as? String, !place.isEmpty {
                if !isHealthy {
                    throw Refusal(
                        "macOS found an error on the card. Don't use the card yet. Open Disk Utility, choose the card and click First Aid.")
                }
                return place
            }
            Thread.sleep(forTimeInterval: 1)
        }
        throw Refusal("The songs are copied, but the card did not come back. Take it out, put it in again and press Update card.")
    }
}
