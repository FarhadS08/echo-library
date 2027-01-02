import Foundation

/// A video in the music folder. The Echo plays only sound, so the app offers to make a song from it.
public struct Video: Identifiable, Equatable, Sendable {
    public var path: String
    public var size: Int
    public var id: String { path }
}

extension Library {
    private var videosFile: String { notes / "videos.json" }
    /// Where a song is made before it gets its place in the library.
    private var unfinishedSong: String { notes / "video.m4a" }

    /// Which song was made from which video: the path of the video, and the name of the sound.
    private var songsOfVideos: [String: String] { ((try? FileSystem.load([String: String].self, from: videosFile)) ?? nil) ?? [:] }

    /// The videos whose sound is not in the library yet. A song that was deleted counts as well, because the person didn't want it.
    func withoutSong(_ videos: [String]) -> [Video] {
        if videos.isEmpty { return [] }
        let folders = Set(videos.map(\.parentFolder.folded))
        let all = Array(songs.values) + removed.values
        let sounds = Set(all.map { Self.sound(of: $0.id) })
        let made = songsOfVideos
        // Without a note the name decides. The song may have been made by another program.
        let names = Set(
            all.filter { folders.contains($0.folder.folded) }.flatMap { song in
                [song.title, VideoName(song.path.fileName).text].map { song.folder.folded + "/" + $0.letters }
            })
        return videos.compactMap { path in
            if let sound = made[path], sounds.contains(sound) { return nil }
            let letters = VideoName(path.fileName).text.letters
            if !letters.isEmpty, names.contains(path.parentFolder.folded + "/" + letters) { return nil }
            return FileSystem.info(root / path).map { Video(path: path, size: $0.size) }
        }
    }

    /// Makes a song from each of the videos and puts it next to the video, which stays as it is.
    /// - Returns: How many songs were made.
    @discardableResult public func makeSongs(from wanted: [String], _ report: ProgressReport = { _ in }) throws -> Int {
        try rules.begin()
        try checkFolder()
        try scan()
        let chosen = videos.map(\.path).filter(Set(wanted).contains).sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        guard !chosen.isEmpty else { throw Refusal("There is nothing to do. The videos are gone, or their songs are here already.") }
        for (done, video) in chosen.enumerated() {
            do { try makeSong(from: video, report) } catch {
                let others = done == 0 ? "" : " \(done) of \(chosen.count) songs are ready."
                throw Refusal("\(video.fileName): \(PlainError.text(error))\(others)")
            }
        }
        return chosen.count
    }

    private func makeSong(from video: String, _ report: ProgressReport) throws {
        guard FileSystem.isInside(root, video) else { throw Refusal("This is a link, not a file.") }
        removeUnfinishedSong()
        defer { removeUnfinishedSong() }
        let text = "Making a song from \(video.fileName)"
        report(WorkProgress(done: 0, total: 100, text: text))
        try VideoSound.write(from: root / video, to: unfinishedSong) {
            report(WorkProgress(done: Int($0 * 100), total: 100, text: text))
        }
        let (name, details) = describe(video)
        try Tags.describe(
            unfinishedSong, as: details, cover: VideoSound.picture(of: root / video), with: SongWriter(root: root, notes: notes))
        let place = Names.free(video.parentFolder / name) { FileSystem.exists(root / $0) || FileSystem.isLink(root / $0) }
        try FileSystem.move(unfinishedSong, to: root / place)
        try scan()
        guard let song = songs.values.first(where: { $0.path == place }) else { throw FileError(root / place, EIO) }
        // When this fails, the name of the song still shows where it belongs.
        do { try FileSystem.save(songsOfVideos.merging([video: Self.sound(of: song.id)]) { $1 }, to: videosFile) } catch {
            Log.write("videos: \(error)", in: notes)
        }
        videos = withoutSong(videos.map(\.path))
    }

    /// What is left when the app was stopped in the middle.
    func removeUnfinishedSong() { if FileSystem.exists(unfinishedSong) { try? FileSystem.remove(unfinishedSong) } }

    /// The name and the details of the new song. What all songs next to the video have in common is true for it as well, so a new lecture
    /// becomes the next one of its album.
    private func describe(_ video: String) -> (file: String, details: Details) {
        let others = songs.values.filter { $0.folder == video.parentFolder }
        func common(_ field: KeyPath<Details, String>) -> String? {
            let values = Set(others.map { $0.details[keyPath: field] })
            return values.count == 1 ? values.first! : nil
        }
        let own = (try? M4ATags(OpenFile(reading: root / video), picturesToo: false).details) ?? Details()
        let name = VideoName(video.fileName)
        var details = Details()
        details.artist = common(\.artist) ?? own.artist
        details.title = own.title.isEmpty ? name.text : own.title
        // "Queen - One Vision"
        let parts = details.title.split(separator: #/\s+[-–]\s+/#, maxSplits: 1).map(String.init)
        let namesArtist = parts.count == 2 && (details.artist.isEmpty || parts[0].letters == details.artist.letters)
        if namesArtist {
            if details.artist.isEmpty { details.artist = Names.shortened(parts[0]) }
            details.title = parts[1]
        }
        details.title = Names.shortened(details.title)
        if details.title.isEmpty { details.title = "Video" }
        details.album = common(\.album) ?? own.album
        if others.isEmpty, details.album.isEmpty { details.album = Names.shortened(video.parentFolder.fileName) }
        details.albumArtist = common(\.albumArtist) ?? own.albumArtist
        details.genre = common(\.genre) ?? own.genre
        details.disc = others.allSatisfy { $0.details.disc == others.first?.details.disc } ? others.first?.details.disc ?? 0 : 0

        // Files like "09 - Title.m4a" are counted on.
        let numbers = others.map { VideoName($0.path.fileName) }
        let isNumbered = !numbers.isEmpty && numbers.allSatisfy { $0.number != nil }
        let number = name.number ?? (isNumbered ? numbers.compactMap(\.number).max()! + 1 : nil)
        let isAlbum = !details.album.isEmpty && !others.isEmpty && others.allSatisfy { $0.details.track > 0 }
        // An album that grows over the years goes on with the year of its last part.
        let last = isAlbum ? others.max { $0.details.track < $1.details.track } : nil
        details.year = common(\.year) ?? (own.year.isEmpty ? String(last?.details.year.prefix(4) ?? "") : own.year)
        details.track = min(number ?? (isAlbum ? others.map(\.details.track).max()! + 1 : 0), 9999)
        var file = Names.fileName(namesArtist ? "\(details.artist) - \(details.title)" : details.title)
        if file.isEmpty { file = "Video" }
        if let number {
            let digits = String(number)
            let width = max(numbers.map(\.digits).max() ?? 0, name.digits)
            file = String(repeating: "0", count: max(0, width - digits.count)) + digits + " - " + file
        }
        return (file + ".m4a", details)
    }
}

/// What the name of a file says: "09 - Kabbalah #9_  Iron Man.mp4" is number 9 with the text "Kabbalah #9: Iron Man".
struct VideoName {
    var number: Int?
    var digits = 0
    var text: String

    init(_ fileName: String) {
        text = fileName.composed.nameAndEnding.name
        if let start = text.prefixMatch(of: #/(\d{1,4})(\s+[-–]|\.)\s+/#) {
            number = Int(start.1)
            digits = start.1.count
            text = String(text[start.range.upperBound...])
        }
        // Programs that save videos write "_" for the characters that can't be in file names. Before a space that was a colon.
        text = text.replacing(#/(\S)_\s+/#) { "\($0.1): " }.replacing("_", with: " ")
        text = text.split(separator: " ").joined(separator: " ")
    }
}

extension String {
    /// Only letters and digits, for comparing names that were written by different programs.
    fileprivate var letters: String { String(folded.filter { $0.isLetter || $0.isNumber }) }
}
