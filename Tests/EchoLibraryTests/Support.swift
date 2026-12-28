import AVFoundation
import AudioToolbox
import Foundation
import Testing

@testable import EchoLibraryCore

/// A folder that is thrown away after the test.
final class TemporaryFolder: @unchecked Sendable {
    let path: String

    init() {
        let place = realpath(NSTemporaryDirectory(), nil)!  // "/var" is a link, and drives are known by their real place
        path = String(cString: place) / "EchoLibraryTests-" + UUID().uuidString
        free(place)
        try! FileSystem.makeFolder(path)
    }
    deinit { try? FileManager.default.removeItem(atPath: path) }

    func folder(_ name: String) -> String {
        try! FileSystem.makeFolder(path / name)
        return path / name
    }

    /// Settings that are kept in this folder, and not with the settings of the real app.
    func makeSettings() -> UserDefaults { UserDefaults(suiteName: path / "settings")! }
}

enum Fixture {
    static func path(_ name: String) -> String { Bundle.module.resourcePath!.composed / "Fixtures" / name }
    static func bytes(_ name: String) -> [UInt8] { read(path(name)) }

    /// A copy that a test may change.
    static func copy(_ name: String, to folder: TemporaryFolder) -> String {
        let place = folder.path / name
        write(bytes(name), to: place)
        return place
    }

    static let cover = bytes("cover.jpg")
    static let otherCover = bytes("other.jpg")
}

func read(_ path: String) -> [UInt8] { (try? OpenFile(reading: path)).flatMap { try? $0.read(at: 0, count: $0.size) } ?? [] }

func write(_ bytes: [UInt8], to path: String) {
    try! FileSystem.makeFolder(path.parentFolder)
    try! OpenFile(creating: path).write(bytes, at: 0)
}

/// A song with its own sound: the same tone, but with some changed bytes in the middle of it.
func makeSong(_ place: String, _ title: String? = nil, _ artist: String? = nil, album: String? = nil, from fixture: String = "untagged.mp3")
{
    var bytes = Fixture.bytes(fixture)
    let mark = Array(place.fileName.utf8) + [UInt8](place.utf8.count.description.utf8)
    let sound = try! Tags.sound(of: Fixture.path(fixture))
    let middle = sound.lowerBound + sound.count / 2
    for (i, byte) in mark.prefix(200).enumerated() { bytes[middle + i] = bytes[middle + i] ^ byte }
    let edit = Edit(title: title, artist: artist, album: album)
    if !edit.isEmpty {
        let folder = TemporaryFolder()
        let song = folder.path / "song" + place.nameAndEnding.ending
        write(bytes, to: song)
        _ = try! Tags.edit(song, edit, with: SongWriter(root: folder.path, notes: folder.path))
        bytes = read(song)
    }
    write(bytes, to: place)
}

/// What the Mac's own music player reads from a file. It knows nothing about this app.
struct MacReader {
    var title: String?
    var artist: String?
    var album: String?
    var cover: Data?

    init(_ path: String) async throws {
        if path.hasSuffix(".flac") {  // AVAsset doesn't report the tags of FLAC files, Core Audio does
            var file: AudioFileID?
            var size = UInt32(MemoryLayout<CFDictionary?>.size)
            var info: Unmanaged<CFDictionary>?
            guard AudioFileOpenURL(URL(fileURLWithPath: path) as CFURL, .readPermission, 0, &file) == noErr, let file else {
                throw Refusal("Core Audio can't open the file")
            }
            defer { AudioFileClose(file) }
            AudioFileGetProperty(file, kAudioFilePropertyInfoDictionary, &size, &info)
            let found = info?.takeRetainedValue() as? [String: Any]
            title = found?[kAFInfoDictionary_Title] as? String
            artist = found?[kAFInfoDictionary_Artist] as? String
            album = found?[kAFInfoDictionary_Album] as? String
            return
        }
        for item in try await AVURLAsset(url: URL(fileURLWithPath: path)).load(.commonMetadata) {
            switch item.commonKey {
            case .commonKeyTitle: title = try await item.load(.stringValue)
            case .commonKeyArtist: artist = try await item.load(.stringValue)
            case .commonKeyAlbumName: album = try await item.load(.stringValue)
            case .commonKeyArtwork: if cover == nil { cover = try await item.load(.dataValue) }
            default: break
            }
        }
    }

    /// The sound as the loudspeaker gets it.
    static func sound(_ path: String) throws -> [Float] {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
    }
}

/// All files below a folder with their content, for checking that nothing else changed.
func content(of folder: String, hiddenToo: Bool = false) -> [String: [UInt8]] {
    var all: [String: [UInt8]] = [:]
    func visit(_ path: String) {
        for entry in try! FileSystem.entries(of: folder / path) where hiddenToo || !entry.name.hasPrefix(".") {
            if entry.isDirectory { visit(path / entry.name) } else { all[path / entry.name] = read(folder / path / entry.name) }
        }
    }
    visit("")
    return all
}

func names(_ folder: String) -> [String] { content(of: folder).keys.sorted() }

/// A real disk in a file, formatted like a memory card.
final class CardImage: @unchecked Sendable {
    enum Format: String, CaseIterable {
        case exFAT = "ExFAT"
        case fat32 = "MS-DOS FAT32"
    }

    let mount: String
    private let folder = TemporaryFolder()
    private let image: String

    /// - Parameter place: The last part of the path where the drive appears, as /Volumes has it for a real one.
    init(_ format: Format, megabytes: Int = 200, name: String = "TESTCARD", place: String = "mount") throws {
        mount = folder.folder(place)
        image = folder.path / "card.sparseimage"
        try Self.run(
            "create", "-size", "\(megabytes)m", "-fs", format.rawValue, "-volname", name, "-type", "SPARSE", "-layout", "MBRSPUD", image)
        try attach()
    }
    deinit { detach() }

    func attach(readOnly: Bool = false) throws {
        try Self.run(
            readOnly
                ? ["attach", "-readonly", "-nobrowse", "-mountpoint", mount, image] : ["attach", "-nobrowse", "-mountpoint", mount, image])
    }
    /// Like pulling the card out.
    func detach() { try? Self.run("detach", "-force", mount) }

    var volumes: Volumes {
        let mount = mount
        return Volumes(paths: { FileSystem.isMountPoint(mount) ? [mount] : [] }, isConnected: { FileSystem.isMountPoint($0) })
    }

    private static func run(_ arguments: String...) throws { try run(arguments) }
    private static func run(_ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        if process.terminationStatus != 0 { throw Refusal("hdiutil \(arguments[0]) failed") }
    }
}

/// The text a person would read when something is refused.
func refusal(_ work: () throws -> Void) -> String? {
    do {
        try work()
        return nil
    } catch let error as Refusal { return error.message } catch { return "not a refusal: \(error)" }
}
