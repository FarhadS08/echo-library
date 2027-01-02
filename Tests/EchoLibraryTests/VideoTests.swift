import AVFoundation
import Foundation
import Testing

@testable import EchoLibrary
@testable import EchoLibraryCore

/// Songs that are made from videos, with real videos and the video parts of macOS.
@Suite(.serialized) struct VideoTests {
    let folder = TemporaryFolder()
    var root: String { folder.path / "Music" }

    private func open() async throws -> (engine: Engine, content: Engine.Snapshot) { try await Engine.open(root, volumes: .only([])) }
    private func add(_ fixture: String, _ place: String) { write(Fixture.bytes(fixture), to: root / place) }
    private func message(_ work: () async throws -> Void) async -> String? {
        do {
            try await work()
            return nil
        } catch { return (error as? Refusal)?.message ?? "not a refusal: \(error)" }
    }
    /// A song with a number and an album, like the lectures of a course.
    private func addLecture(_ number: Int, _ title: String, year: String = "2026") throws {
        let place = root / "Course/Kabbalah/0\(number) - \(title).m4a"
        makeSong(place, from: "untagged.m4a")
        var details = Details()
        details.title = title
        (details.artist, details.albumArtist, details.album) = ("History", "History", "Kabbalah")
        (details.year, details.genre, details.track, details.disc) = (year, "Lectures", number, 1)
        try Tags.describe(place, as: details, cover: nil, with: SongWriter(root: root, notes: folder.folder("notes")))
    }

    /// A video was put next to nine lectures. It used to be left out without a word.
    @Test func aNewLectureBecomesTheNextOfItsAlbum() async throws {
        for number in 7...9 { try addLecture(number, "Kabbalah #\(number) Part") }
        let video = "Course/Kabbalah/Kabbalah #10_  Twilight of the Meritocracy.mp4"
        add("film.mp4", video)
        let (engine, content) = try await open()
        #expect(content.videos == [Video(path: video, size: Fixture.bytes("film.mp4").count)])
        #expect(content.skipped.isEmpty && content.songs.count == 3)

        let (count, after) = try await engine.makeSongs(from: [video])
        #expect(count == 1 && after.videos.isEmpty && after.songs.count == 4)
        let song = try #require(after.songs.first { $0.details.track == 10 })
        #expect(song.path == "Course/Kabbalah/10 - Kabbalah #10 Twilight of the Meritocracy.m4a")
        #expect(song.title == "Kabbalah #10: Twilight of the Meritocracy")
        #expect(song.details.artist == "History" && song.details.albumArtist == "History" && song.details.album == "Kabbalah")
        #expect(song.details.year == "2026" && song.details.genre == "Lectures" && song.details.disc == 1)
        #expect(song.details.seconds == 4 && song.details.isEditable)
        let cover = try #require(song.details.cover?.read(from: song.file))
        #expect(JPEG([UInt8](cover))?.suitsEcho == true && JPEG([UInt8](cover))?.width == 500)
        #expect(read(root / video) == Fixture.bytes("film.mp4"), "the video stays as it is")

        // The Mac's own player agrees.
        let mac = try await MacReader(song.file)
        #expect(mac.title == song.title && mac.artist == "History" && mac.album == "Kabbalah" && mac.cover == cover)
        #expect(try MacReader.sound(song.file).count >= 4 * 44100 - 2048)
        #expect(try FileSystem.entries(of: root / ".echo-library").map(\.name).sorted() == ["lock", "videos.json"])
        await engine.close()
    }

    /// The pieces of the sound are the same bytes as in the video, and not a second, worse version.
    @Test func soundThatTheEchoPlaysIsCopied() async throws {
        add("film.mp4", "film.mp4")
        let (engine, _) = try await open()
        let song = try #require(try await engine.makeSongs(from: ["film.mp4"]).content.songs.first)
        #expect(try await pieces(song.file) == pieces(root / "film.mp4"))
    }
    private func pieces(_ path: String) async throws -> [UInt8] {
        let asset = AVURLAsset(url: URL(fileURLWithPath: path))
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .audio)[0], outputSettings: nil)
        reader.add(output)
        reader.startReading()
        var all: [UInt8] = []
        while let piece = output.copyNextSampleBuffer() {
            if let block = CMSampleBufferGetDataBuffer(piece) { all += [UInt8](try block.dataBytes()) }
        }
        #expect(!all.isEmpty)
        return all
    }

    @Test(arguments: [("surround.mp4", 4, 2), ("plain.mov", 2, 1)]) func otherSoundIsTurnedIntoAAC(
        _ name: String, _ seconds: Int, _ channels: Int
    )
        async throws
    {
        add(name, name)
        let (engine, _) = try await open()
        let song = try #require(try await engine.makeSongs(from: [name]).content.songs.first)
        #expect(song.details.seconds == seconds && song.details.isEditable && song.details.cover != nil)
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: song.file))
        #expect(Int(file.fileFormat.channelCount) == channels)
        #expect(file.fileFormat.streamDescription.pointee.mFormatID == kAudioFormatMPEG4AAC)
        #expect(try MacReader.sound(song.file).contains { abs($0) > 0.02 }, "it is not silent")
    }

    @Test func detailsOfTheVideoAreUsed() async throws {
        add("surround.mp4", "New/whatever.MP4")
        let (engine, content) = try await open()
        #expect(content.videos.count == 1)
        let song = try #require(try await engine.makeSongs(from: ["New/whatever.MP4"]).content.songs.first)
        #expect(song.title == "Own Title" && song.details.artist == "Own Artist" && song.details.album == "New")
    }

    @Test func theNameSaysWhoSingsIt() async throws {
        makeSong(root / "Rock/a.mp3", "A", "Alpha", album: "One")
        makeSong(root / "Rock/b.mp3", "B", "Beta", album: "Two")
        add("film.mp4", "Rock/Queen - One Vision.mp4")
        let (engine, _) = try await open()
        let songs = try await engine.makeSongs(from: ["Rock/Queen - One Vision.mp4"]).content.songs
        let song = try #require(songs.first { $0.title == "One Vision" })
        #expect(song.path == "Rock/Queen - One Vision.m4a" && song.details.artist == "Queen")
        #expect(song.details.album == "" && song.details.track == 0, "the others have nothing in common")
    }

    @Test func namesOfFilesAreUnderstood() {
        func check(_ file: String, _ text: String, _ number: Int? = nil) {
            let name = VideoName(file)
            #expect(name.text == text && name.number == number, "\(file)")
        }
        check("Kabbalah #10_  Twilight.mp4", "Kabbalah #10: Twilight")
        check("09 - Kabbalah #9.mp4", "Kabbalah #9", 9)
        check("3. Third.mov", "Third", 3)
        check("my_holiday_film.mp4", "my holiday film")
        check("1984.mp4", "1984")
        check("99 Luftballons.mp4", "99 Luftballons")
        check("311 - Amber.mp4", "Amber", 311)
        check("_.mp4", "")
    }

    @Test(arguments: [String(repeating: "Çox uzun ad ", count: 18), "🎬🎬", "_", "- -"]) func strangeNamesWork(_ name: String) async throws {
        add("film.mp4", "A/\(name).mp4")
        let (engine, content) = try await open()
        let (count, after) = try await engine.makeSongs(from: content.videos.map(\.path))
        #expect(count == 1 && after.videos.isEmpty)
        let song = try #require(after.songs.first)
        #expect(!song.details.title.isEmpty && song.details.title.utf8.count <= 120)
        #expect(Names.onCard(song.path) == song.path)
    }

    @Test func aLongCourseGoesOnWithItsLastYear() async throws {
        try addLecture(7, "Seven", year: "2025-11-30")
        try addLecture(8, "Eight", year: "2026-01-02")
        add("film.mp4", "Course/Kabbalah/Nine.mp4")
        let (engine, _) = try await open()
        let songs = try await engine.makeSongs(from: ["Course/Kabbalah/Nine.mp4"]).content.songs
        #expect(songs.first { $0.title == "Nine" }?.details.year == "2026")
    }

    @Test func severalVideosAreMadeInTheirOrder() async throws {
        try addLecture(8, "Eight")
        for number in [11, 9, 10] { add("film.mp4", "Course/Kabbalah/Talk \(number).mp4") }
        let (engine, content) = try await open()
        let (count, after) = try await engine.makeSongs(from: content.videos.map(\.path))
        #expect(count == 3 && after.videos.isEmpty)
        #expect(
            after.songs.map(\.path.fileName).sorted() == ["08 - Eight.m4a", "09 - Talk 9.m4a", "10 - Talk 10.m4a", "11 - Talk 11.m4a"])
    }

    /// The song was made by hand before the app could do it.
    @Test func videosWithASongAreNotOffered() async throws {
        try addLecture(9, "Kabbalah #9 Iron Man Becomes Dr. Doom")
        add("film.mp4", "Course/Kabbalah/Kabbalah #9_  Iron Man Becomes Dr. Doom.mp4")
        add("film.mp4", "Course/Kabbalah #9_  Iron Man Becomes Dr. Doom.mp4")
        let (_, content) = try await open()
        #expect(content.videos.map(\.path) == ["Course/Kabbalah #9_  Iron Man Becomes Dr. Doom.mp4"], "another folder is another matter")
    }

    /// The song can be renamed, moved and deleted, and the video is not offered again.
    @Test func aVideoIsOfferedOnce() async throws {
        add("film.mp4", "film.mp4")
        var (engine, _) = try await open()
        var content = try await engine.makeSongs(from: ["film.mp4"]).content
        let id = content.songs[0].id
        _ = try await engine.edit([id], Edit(title: "Something else", artist: "Somebody"))
        content = try await engine.move([id], to: "Elsewhere").content
        #expect(content.songs[0].title == "Something else" && content.videos.isEmpty)
        #expect(try await engine.refresh().videos.isEmpty)
        #expect(try await engine.remove([id]).content.removed.count == 1)
        await engine.close()
        (engine, content) = try await open()
        #expect(content.videos.isEmpty)
        #expect(await message { _ = try await engine.makeSongs(from: ["film.mp4"]) }?.hasPrefix("There is nothing to do.") == true)
        #expect(try await engine.restore([id]).content.songs.count == 1)
    }

    @Test func videosThatDontWorkSayWhy() async throws {
        add("silent.mp4", "silent.mp4")
        write(Array("this is a web page".utf8), to: root / "page.mp4")
        write([], to: root / "empty.mov")
        let long = Fixture.bytes("long.mp4")
        write(Array(long.prefix(long.count / 2)), to: root / "half.mp4")  // the download is still running
        write(Array(Fixture.bytes("film.mp4").prefix(20_000)), to: root / "start.mp4")
        write([1, 2, 3], to: root / "other.mkv")
        let (engine, content) = try await open()
        #expect(content.skipped == [SkippedFile(path: "other.mkv", reason: "the Mac can't open this kind of video")])
        #expect(content.videos.count == 5)
        let before = names(root)
        for (video, reason) in [
            ("silent.mp4", "This video has no sound."), ("page.mp4", "can't open this video"), ("empty.mov", "can't open this video"),
            ("half.mp4", "The video is not complete"), ("start.mp4", "can't open this video"),
        ] {
            let text = await message { _ = try await engine.makeSongs(from: [video]) }
            #expect(text?.hasPrefix(video + ": ") == true && text?.contains(reason) == true, "\(text ?? "no message")")
        }
        #expect(names(root) == before)
        #expect(try await engine.refresh().videos.count == 5)
        #expect(!FileSystem.exists(root / ".echo-library/video.m4a"))
    }

    /// A MOV file can say that its sound is in another file. Somebody else's video must not fetch private files into the music.
    @Test func aVideoCantTakeTheSoundOfOtherFiles() async throws {
        let other = folder.path / "private.mp4"
        write(Fixture.bytes("film.mp4"), to: other)
        let source = AVMovie(url: URL(fileURLWithPath: other))
        let movie = try AVMutableMovie(settingsFrom: source, options: nil)
        try movie.insertTimeRange(
            CMTimeRange(start: .zero, duration: try await source.load(.duration)), of: source, at: .zero, copySampleData: false)
        try FileSystem.makeFolder(root)
        try movie.writeHeader(to: URL(fileURLWithPath: root / "trap.mov"), fileType: .mov, options: [])
        let (engine, content) = try await open()
        #expect(content.videos.map(\.path) == ["trap.mov"])
        let text = await message { _ = try await engine.makeSongs(from: ["trap.mov"]) }
        #expect(text?.hasPrefix("trap.mov: The sound of this video is in another file.") == true, "\(text ?? "it made a song")")
        #expect(names(root) == ["trap.mov"])
        #expect(VideoSound.picture(of: root / "trap.mov") == nil)
    }

    /// One bad video doesn't undo the good ones before it.
    @Test func theFirstSongsStay() async throws {
        add("film.mp4", "a.mp4")
        add("silent.mp4", "b.mp4")
        let (engine, _) = try await open()
        #expect(
            await message { _ = try await engine.makeSongs(from: ["a.mp4", "b.mp4"]) }
                == "b.mp4: This video has no sound. 1 of 2 songs are ready.")
        let content = try await engine.refresh()
        #expect(content.songs.map(\.path) == ["a.m4a"] && content.videos.map(\.path) == ["b.mp4"])
    }

    @Test func anotherFileIsNeverReplaced() async throws {
        add("film.mp4", "film.mp4")
        write(Array("not a song".utf8), to: root / "film.m4a")
        let (engine, _) = try await open()
        let content = try await engine.makeSongs(from: ["film.mp4"]).content
        #expect(content.songs.map(\.path) == ["film (2).m4a"])
        #expect(read(root / "film.m4a") == Array("not a song".utf8))
    }

    @Test(arguments: DiskTrouble.Kind.allCases) fileprivate func troubleLeavesNothingHalf(_ kind: DiskTrouble.Kind) async throws {
        let root = root
        let film = Fixture.bytes("film.mp4")
        // Not on a thread of Swift's `async` code, because the work waits for such a thread itself.
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global().async {
                continuation.resume(
                    with: Result {
                        var after = 0
                        while true {
                            try #require(after < 200)
                            try? FileManager.default.removeItem(atPath: root)
                            write(film, to: root / "A/film.mp4")
                            let library = try Library(root)
                            try library.scan()
                            let trouble = DiskTrouble(kind, after: after)
                            var error: Error?
                            DiskTrouble.$current.withValue(trouble) {
                                do { try library.makeSongs(from: ["A/film.mp4"]) } catch let problem { error = problem }
                            }
                            let moment = "\(kind) after \(after): \(error?.localizedDescription ?? "no error")"
                            let again = try Library(root)
                            try again.scan()
                            #expect(read(root / "A/film.mp4") == film, "\(moment)")
                            #expect(again.skipped.isEmpty && again.songs.count + again.videos.count == 1, "\(moment)")
                            if error == nil { #expect(again.songs.count == 1, "\(moment)") }
                            if let song = again.songs.values.first {
                                #expect(song.details.seconds == 4 && song.title == "film", "\(moment)")
                            }
                            let left = try FileSystem.entries(of: root / ".echo-library").map(\.name)
                            #expect(Set(left).isSubset(of: ["log.txt", "videos.json"]), "\(moment): \(left)")
                            if !trouble.hasHappened { return }
                            after += 1
                        }
                    })
            }
        }
    }
}
