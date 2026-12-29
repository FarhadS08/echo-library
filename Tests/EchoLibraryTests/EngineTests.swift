import Foundation
import Testing

@testable import EchoLibraryCore

/// The engine is what the window talks to.
@Suite struct EngineTests {
    let folder = TemporaryFolder()
    var root: String { folder.path / "Music" }
    var card: String { folder.path / "CARD" }
    var echo: String { folder.path / "ECHO" }
    private var volumes: Volumes { .only(card, echo) }

    private func open(_ other: Volumes? = nil) async throws -> (engine: Engine, content: Engine.Snapshot) {
        try await Engine.open(root, volumes: other ?? volumes)
    }
    private func fill() {
        makeSong(root / "Rock/one.mp3", "One", "A")
        makeSong(root / "Rock/two.mp3", "Two", "A")
        makeSong(root / "three.flac", "Three", "B", from: "untagged.flac")
        for place in [card / ".echo", echo] { try! FileSystem.makeFolder(place) }
    }
    private func message(_ work: () async throws -> Void) async -> String? {
        do {
            try await work()
            return nil
        } catch { return (error as? Refusal)?.message ?? "not a refusal: \(error)" }
    }

    @Test func fromTheFirstStartToAFinishedCard() async throws {
        fill()
        let (engine, content) = try await open()
        #expect(content.songs.count == 3)
        #expect(content.root == root)
        #expect(!content.canUndo)
        #expect(content.connections.card?.path == card)
        #expect(content.connections.echo?.path == echo)
        #expect(content.connections.waiting == nil)
        let one = try #require(content.songs.first { $0.title == "One" }).id
        #expect(try await engine.star([one], true).stars == [one])

        let (plan, _) = try await engine.planCard()
        #expect(plan.copy.count == 3)
        let (result, after) = try await engine.updateCard(plan, removeOthers: false)
        #expect(result.songs == 3)
        #expect(after.connections.waiting == 0)
        #expect(FileSystem.exists(card / "Playlists/Favorite Tracks.m3u"))

        let (count, edited) = try await engine.edit([one], Edit(title: "Eins"))
        #expect(count == 1)
        #expect(edited.connections.waiting == 1)
        #expect(edited.canUndo)
        #expect(edited.connections.stars == [one])
        _ = try await engine.undo()
        let (nothing, end) = try await engine.planCard()  // the song is exactly as it was, and the card already has it
        #expect(nothing.count == 0)
        #expect(end.connections.waiting == 0)
        #expect(try await engine.compareCard().comparison.different.isEmpty)
    }

    @Test func onlyOneAppPerFolder() async throws {
        fill()
        var first: (engine: Engine, content: Engine.Snapshot)? = try await open()
        #expect(await message { _ = try await open() } == "This music folder is already open in another Echo Library.")
        _ = try await first!.engine.connections()
        first = nil
        #expect(try await open().content.songs.count == 3)
    }

    /// What the reviewers did to the first version: many changes at once, from everywhere.
    @Test func manyRequestsAtTheSameTime() async throws {
        fill()
        let (engine, content) = try await open()
        let ids = content.songs.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for i in 0..<40 {
                group.addTask {
                    switch i % 5 {
                    case 0: _ = try? await engine.edit([ids[i % 3]], Edit(artist: "Artist \(i)"))
                    case 1: _ = try? await engine.move([ids[i % 3]], to: "Folder \(i % 4)")
                    case 2: _ = try? await engine.star([ids[i % 3]], i % 2 == 0)
                    case 3: _ = try? await engine.undo()
                    default: _ = try? await engine.planCard()
                    }
                }
            }
        }
        let end = try await engine.refresh()
        #expect(Set(end.songs.map(\.id)) == Set(ids))
        #expect(names(root).count == 3)
    }

    /// A star given while the card is connected is on the card at once. Everything else still waits for "Update card".
    @Test func aStarGoesToAConnectedCardAtOnce() async throws {
        fill()
        let (engine, content) = try await open()
        func id(_ title: String, in songs: [Song] = content.songs) -> String { songs.first { $0.title == title }!.id }
        let list = card / "Playlists/Favorite Tracks.m3u"
        func lines() -> [String] { String(decoding: read(list), as: UTF8.self).split(separator: "\n").map(String.init) }

        // A card that was never updated has none of the songs, so there is nothing to give a star to.
        #expect(try await engine.star([id("Two")], true).waiting == nil)
        #expect(try await engine.star([id("Two")], false).stars.isEmpty && !FileSystem.exists(list))
        _ = try await engine.updateCard(engine.planCard().plan, removeOthers: false)
        #expect(!FileSystem.exists(list))

        let first = try await engine.star([id("One")], true)
        #expect(first.stars == [id("One")] && first.waiting == 0, "nothing waits for the card")
        #expect(lines() == ["#EXTM3U", "../Rock/one.mp3"])
        #expect(try await engine.star([id("Three")], true).waiting == 0)
        #expect(try await engine.star([id("One")], false).waiting == 0)
        #expect(lines() == ["#EXTM3U", "../three.flac"])
        #expect(try await engine.planCard().plan.count == 0, "the card is complete")

        // A song the card doesn't have yet: its star waits with it.
        makeSong(root / "four.mp3", "Four", "C")
        let four = id("Four", in: try await engine.refresh().songs)
        #expect(try await engine.star([four], true).waiting == 1)
        #expect(lines() == ["#EXTM3U", "../three.flac"])
        _ = try await engine.updateCard(engine.planCard().plan, removeOthers: false)
        #expect(lines() == ["#EXTM3U", "../three.flac", "../four.mp3"])

        // The list can't be written: the star is kept and waits.
        chmod(card / "Playlists", 0o555)
        let kept = try await engine.star([id("Two")], true)
        chmod(card / "Playlists", 0o755)
        #expect(kept.stars.count == 3 && kept.waiting == 1 && lines().count == 3)

        // The card is away: the same. Back again, the next star takes the waiting one along.
        await engine.close()
        let (away, _) = try await open(.only(echo))
        #expect(try await away.star([id("One")], true).waiting == 2)
        #expect(lines().count == 3)
        await away.close()
        let (back, _) = try await open()
        #expect(try await back.star([id("One")], false).waiting == 0)
        #expect(lines() == ["#EXTM3U", "../three.flac", "../four.mp3", "../Rock/two.mp3"])
        #expect(try await back.compareCard().comparison.different.isEmpty)
    }

    /// The change is done, only the card has a problem. That must not look like a failed change.
    @Test func aProblemWithTheCardDoesntHideAFinishedChange() async throws {
        fill()
        let (engine, content) = try await open()
        let ids = content.songs.map(\.id)
        _ = try await engine.star(ids, true)
        _ = try await engine.updateCard(engine.planCard().plan, removeOthers: false)
        let list = card / "Playlists/Favorite Tracks.m3u"
        chmod(list, 0)
        #expect(try await engine.edit([ids[0]], Edit(title: "New")).count == 1)
        chmod(list, 0o644)
        chmod(card, 0)
        #expect(try await engine.edit([ids[0]], Edit(title: "Newer")).count == 1)
        #expect(try await engine.refresh().songs.count == 3)
        #expect(try await engine.connections().stars.count == 3)
        #expect(try await engine.edit([ids[0]], Edit(title: "Newest")).count == 1)
        chmod(card, 0o755)
        #expect(try await engine.connections().stars.count == 3)
    }

    /// While the person looks at the plan for one card, another card is connected. Only the first one may be changed.
    @Test func onlyTheCardFromThePlanIsUpdated() async throws {
        fill()
        makeSong(card / "old.mp3", "Old", "Somebody")
        let other = folder.path / "Other card"
        let engine = try await open(.only(card, other, echo)).engine
        let plan = try await engine.planCard().plan
        #expect(plan.name == card.fileName)
        #expect(plan.others == ["old.mp3"])
        for name in ["Rock", "Pop", ".echo"] { try FileSystem.makeFolder(other / name) }  // it looks more like the library
        for path in names(root) { try FileSystem.makeFolder(other / path.parentFolder) }
        makeSong(other / "precious.mp3", "Precious", "Somebody")
        makeSong(card / "newer.mp3", "Newer", "Somebody")
        #expect(try await engine.connections().card?.path == other)

        try FileSystem.move(card, to: folder.path / "away")
        #expect(await message { _ = try await engine.updateCard(plan, removeOthers: true) }?.contains("not the card") == true)
        try FileSystem.move(folder.path / "away", to: card)
        #expect(try await engine.updateCard(plan, removeOthers: true).result.others == ["newer.mp3"], "it was not in the plan")
        #expect(names(card).filter(Tags.isSong) == (names(root) + ["newer.mp3"]).sorted())
        #expect(names(other) == ["precious.mp3"])
    }

    /// The card is pulled out while the person looks at the plan. No other card is there, so the words are about this one.
    @Test func theCardFromThePlanIsGone() async throws {
        fill()
        let engine = try await open().engine
        let plan = try await engine.planCard().plan
        try FileSystem.move(card, to: folder.path / "away")
        let words = await message { _ = try await engine.updateCard(plan, removeOthers: false) }
        #expect(words == "The card is no longer connected. Connect it and press Update card again.")
        try FileSystem.move(folder.path / "away", to: card)
        #expect(try await engine.updateCard(plan, removeOthers: false).result.songs == 3)
    }

    @Test func ejectNamesWhatWasEjected() async throws {
        fill()
        let image = try CardImage(.fat32)
        try FileSystem.makeFolder(image.mount / ".echo")
        let engine = try await open(image.volumes).engine
        #expect(try await engine.connections().card != nil)
        let (ejected, isLast, connections) = try await engine.eject()
        #expect(ejected == [image.mount.fileName])
        #expect(isLast)
        #expect(connections.card == nil)
        #expect(!FileSystem.isMountPoint(image.mount))
        #expect(await message { _ = try await engine.eject() } == "Nothing is connected.")

        // Another drive that the app doesn't know is still there. It may be a second card.
        try image.attach()
        let mount = image.mount
        let stranger = folder.folder("STRANGER")
        let two = Volumes(
            paths: { [mount, stranger].filter { $0 == stranger || FileSystem.isMountPoint($0) } }, isConnected: { _ in true })
        await engine.close()
        let other = try await open(two).engine
        #expect(try await other.eject().isLast == false)
    }

    @Test func clearWordsWhenSomethingIsMissing() async throws {
        fill()
        #expect(
            await message { _ = try await Engine.open(folder.path / "nowhere", volumes: volumes) }
                == "The music folder is not there. Connect its drive and try again.")
        let (engine, content) = try await open()
        try FileSystem.remove(card / ".echo")
        #expect(await message { _ = try await engine.planCard() }?.hasPrefix("I can't find the Echo's card.") == true)
        try FileSystem.remove(echo)
        #expect(
            await message { _ = try await engine.addToEcho(.themes, named: "x", []) }?.hasPrefix("I can't find the Echo's own drive.")
                == true)
        try FileSystem.move(root, to: folder.path / "gone")
        #expect(await message { _ = try await engine.edit([content.songs[0].id], Edit(title: "x")) }?.contains("no longer there") == true)
        #expect(await message { _ = try await engine.refresh() } != nil)
    }

    @Test func aFolderWithoutPermission() async throws {
        fill()
        chmod(root, 0)
        defer { chmod(root, 0o755) }
        #expect(
            await message { _ = try await open() }?.contains("Files and Folders") == true,
            "says where to allow it, not that the drive is missing")
    }

    // MARK: choosing the folder

    @Test func goodFolders() throws {
        fill()
        #expect(MusicFolder.problem(root, volumes: volumes) == nil)
        #expect(MusicFolder.problem(folder.folder("Empty"), volumes: volumes) == nil)
    }

    @Test(arguments: [
        "/", "/Users", "/Volumes", "/System", "/Library", "/Applications", NSHomeDirectory(), NSHomeDirectory() + "/Library/Caches",
        "/nowhere", "/etc/hosts",
    ]) func badFolders(_ path: String) { #expect(MusicFolder.problem(path) != nil) }

    /// iCloud Drive, Dropbox and the like keep files online only, and they copy the app's notes to other Macs. The words say so.
    @Test func cloudFoldersSayWhy() throws {
        let home = folder.folder("home")
        for place in ["Library/Mobile Documents/com~apple~CloudDocs/Music", "Library/CloudStorage/Dropbox/Music", "Library/Caches/Music"] {
            try FileSystem.makeFolder(home / place)
        }
        for place in [
            "Library/Mobile Documents/com~apple~CloudDocs/Music", "Library/CloudStorage/Dropbox/Music", "Library/CloudStorage/Dropbox",
        ] {
            let words = try #require(MusicFolder.problem(home / place, volumes: volumes, home: home))
            #expect(words.hasPrefix("This folder is in iCloud Drive, Dropbox or another cloud service."), "\(place): \(words)")
        }
        for place in ["Library/Caches/Music", "Library/CloudStorage", "Library/Mobile Documents", "Library", ""] {
            #expect(
                MusicFolder.problem(home / place, volumes: volumes, home: home)?.hasPrefix("This folder holds more than music.") == true)
        }
        try FileSystem.makeFolder(home / "Music/Echo")
        #expect(MusicFolder.problem(home / "Music/Echo", volumes: volumes, home: home) == nil)
    }

    @Test func theCardAndTheEchoAreNotMusicFolders() throws {
        fill()
        for path in [card, card / "Rock", echo] {
            try FileSystem.makeFolder(path)
            for written in [path, path + "/", folder.path / "Music/.." / String(path.dropFirst(folder.path.count + 1))] {
                #expect(MusicFolder.problem(written, volumes: volumes)?.contains("Echo") == true, "\(written)")
            }
        }
        try FileManager.default.createSymbolicLink(atPath: folder.path / "Link", withDestinationPath: card)
        #expect(MusicFolder.problem(folder.path / "Link", volumes: volumes)?.contains("Echo") == true)
    }

    @Test func appleMusicIsLeftAlone() throws {
        let folders = [
            "Music/Music Library.musiclibrary", "Music/Media.localized/Music", "Music/My songs", "Old/iTunes/iTunes Media/Music/Queen",
            "Old/iTunes/More", "Else/Automatically Add to Music.localized", "Else/Music",
        ]
        for path in folders { _ = folder.folder(path) }
        write([1], to: folder.path / "Old/iTunes/iTunes Library.itl")
        #expect(MusicFolder.problem(folder.path / "Music/My songs", volumes: volumes) == nil)
        let apples = [
            "", "Music", "Music/Media.localized", "Music/Media.localized/Music", "Music/Music Library.musiclibrary", "Old", "Old/iTunes",
            "Old/iTunes/iTunes Media", "Old/iTunes/iTunes Media/Music", "Old/iTunes/iTunes Media/Music/Queen", "Old/iTunes/More", "Else",
            "Else/Music",
        ]
        for path in apples {
            #expect(MusicFolder.problem(folder.path / path, volumes: volumes)?.contains("Apple Music") == true, "\(path)")
        }
    }

    @Test func theDriveHasAnotherName() throws {
        let drive = folder.folder("Drive 1")
        try FileSystem.makeFolder(drive / "My Music/.echo-library")
        #expect(MusicFolder.find("/Volumes/Drive/My Music", volumes: .only(drive)) == drive / "My Music")
        #expect(MusicFolder.find("/Volumes/Drive/Other", volumes: .only(drive)) == nil)
        #expect(MusicFolder.find(drive) == drive)
    }
}

@Suite struct EchoDriveTests {
    let folder = TemporaryFolder()
    var echo: EchoDrive { EchoDrive.find(.only(folder.path / "ECHO"))! }

    init() throws { try FileSystem.makeFolder(folder.path / "ECHO") }

    private func theme(_ color: UInt8) -> [UInt8] {
        let bytes = Array("PTHM".utf8) + [1, 0, 0, 0] + [UInt8](repeating: color, count: 36)
        let sum = EchoDrive.checksum(bytes)
        return bytes + (0..<4).map { UInt8(sum >> (8 * $0) & 0xFF) }
    }

    @Test func addAndRemove() throws {
        write([7], to: folder.path / "ECHO/ECHOV467.IMG")
        write([0, 5, 0x16, 7], to: folder.path / "ECHO/Themes/._x.pth")
        try echo.add(.themes, named: "Çrazy/../name 🎵", theme(3))
        #expect(names(folder.path / "ECHO") == ["ECHOV467.IMG", "Themes/razy..name.pth"])
        #expect(echo.files[.themes]?.first?.theme == theme(3))
        #expect(refusal { try echo.remove(.themes, "../ECHOV467.IMG") } != nil)
        #expect(refusal { try echo.remove(.startup, "razy..name.pth") } != nil)
        try echo.remove(.themes, "razy..name.pth")
        #expect(names(folder.path / "ECHO") == ["ECHOV467.IMG"])
    }

    @Test func noMoreThanSixteenThemes() throws {
        for i in 0..<16 { try echo.add(.themes, named: "Theme \(i)", theme(UInt8(i))) }
        #expect(refusal { try echo.add(.themes, named: "One more", theme(99)) }?.contains("16") == true)
        try echo.add(.themes, named: "Theme 3", theme(3))  // it is there already
        #expect(echo.files[.themes]?.count == 16)
    }

    /// Two files with one name, and names of which nothing is left on the Echo.
    @Test func noFileIsReplaced() throws {
        let long = String(repeating: "Long ", count: 9)
        for (name, value, new) in [
            ("Bass", 1, "Bass"), ("Bass", 2, "Bass (2)"), ("bass", 3, "bass (3)"), ("Bass", 1, "Bass"), ("Bass", 2, "Bass (2)"),
            ("低音", 4, "My file"), ("高音", 5, "My file (2)"), (long, 6, "Long Long Long Long Long Lo"),
            (long, 7, "Long Long Long Long Lon (2)"),
        ] { #expect(try echo.add(.equalizer, named: name + ".txt", Array("100 \(value)".utf8)) == new) }
        let there = content(of: folder.path / "ECHO/EQ")
        #expect(there.count == 7)
        #expect(Set(there.values).count == 7)
        #expect(there["Bass.txt"] == Array("100 1".utf8))
        #expect(there.keys.allSatisfy { $0.count <= 27 + 4 })
    }

    @Test func onlyFilesThatPodiumCanUse() {
        var broken = theme(1)
        broken[20] ^= 1
        let startup = Array("PST1".utf8) + [2, 0, 3, 0, 1, 0] + [UInt8](zeros: 6) + [UInt8](zeros: 12)
        for (kind, bytes, isGood) in [
            (EchoDrive.Kind.themes, theme(1), true), (.themes, broken, false), (.themes, [], false), (.startup, startup, true),
            (.startup, startup + [0], false), (.startup, Array("PST1".utf8), false),
            (.equalizer, Array("100, -3.5\n1000 2".utf8), true),
            (.equalizer, Array("Filter 1: ON PK Fc 105 Hz Gain -3.1 dB Q 0.7".utf8), true), (.equalizer, Array("hello".utf8), false),
            (.equalizer, [0, 1, 2], false),
            (.menus, Array("[home]\ninstant_start = true".utf8), true), (.menus, Array("hello".utf8), false),
        ] { #expect((EchoDrive.problem(kind, bytes) == nil) == isGood, "\(kind) \(bytes.prefix(20))") }
    }

    @Test(arguments: [("ECHO", true), ("ECHO 1", true), ("ECHO MINI", false), ("MY ECHO", false), ("echo", false), ("Untitled", false)])
    func nameOfTheDrive(_ name: String, _ isEcho: Bool) { #expect(EchoDrive.isEcho(TemporaryFolder().folder(name)) == isEcho) }
}
