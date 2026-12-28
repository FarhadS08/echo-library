import AVFoundation
import EchoLibraryCore
import Observation

/// Plays songs straight from the music folder.
@MainActor @Observable
final class Player: NSObject, AVAudioPlayerDelegate {
    private(set) var song: Song?
    private(set) var isPlaying = false
    private(set) var time = 0.0
    private(set) var length = 0.0
    /// For example "FLAC" and "44.1 kHz, 900 kbps".
    private(set) var format = ""
    private(set) var quality = ""
    /// Says why a song can't be played, and whether that is because its file is gone.
    @ObservationIgnored var onProblem: ((String, Bool) -> Void)?

    private var list: [Song] = []
    private var sound: AVAudioPlayer?
    private var timer: Timer?
    /// Tests stay silent.
    @ObservationIgnored var isMuted = false

    /// A song that can't be played leaves alone what is playing.
    func play(_ song: Song, in list: [Song]) { if start(song) { self.list = list } }

    /// - Returns: False when the Mac can't play the file. Then `onProblem` has said why, and nothing else has changed.
    @discardableResult private func start(_ new: Song) -> Bool {
        // Some files can be opened, like OGG, and then stay silent. Getting ready shows that before the song before them is stopped.
        guard let player = try? AVAudioPlayer(contentsOf: URL(fileURLWithPath: new.file)), player.prepareToPlay() else {
            if !FileManager.default.fileExists(atPath: new.file) {
                onProblem?("\(new.path.fileName) is no longer where it was.", true)
                return false
            }
            let ending = new.path.nameAndEnding.ending.dropFirst().uppercased()
            onProblem?(
                "The Mac can't play \(new.path.fileName)."
                    + (["OGG", "OPUS", "WMA", "APE", "DSF", "DFF"].contains(ending) ? " The Echo can play \(ending) files." : ""), false)
            return false
        }
        player.delegate = self
        if isMuted { player.volume = 0 }
        sound = player
        song = new
        length = player.duration
        time = 0
        describe(new, player)
        isPlaying = player.play()
        timer?.invalidate()
        timer = .scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        return true
    }

    private func describe(_ song: Song, _ player: AVAudioPlayer) {
        switch (player.settings[AVFormatIDKey] as? NSNumber)?.uint32Value {
        case kAudioFormatAppleLossless: format = "ALAC"
        case kAudioFormatLinearPCM where song.path.lowercased().hasSuffix(".wav"): format = "WAV"
        default:
            format =
                song.path.lowercased().hasSuffix(".m4a") || song.path.lowercased().hasSuffix(".m4b")
                ? "AAC" : song.path.nameAndEnding.ending.dropFirst().uppercased()
        }
        let rate = (player.format.sampleRate / 1000).formatted(.number.precision(.fractionLength(0...1)))
        let soundSize = Double(song.size - (song.details.cover?.length ?? 0))
        quality =
            "\(rate) kHz, \(player.duration > 0 ? Int((soundSize * 8 / player.duration / 1000).rounded()) : 0) kbps"
            + (player.numberOfChannels == 1 ? ", mono" : "")
    }

    private func tick() {
        guard let sound else { return }
        time = sound.currentTime
        isPlaying = sound.isPlaying
    }

    func toggle() {
        guard let sound else { return }
        if sound.isPlaying { sound.pause() } else { sound.play() }
        isPlaying = sound.isPlaying
    }

    /// - Parameter part: From 0 for the beginning to 1 for the end.
    func seek(to part: Double) {
        guard let sound else { return }
        sound.currentTime = max(0, min(part, 0.999)) * sound.duration
        time = sound.currentTime
    }

    func step(_ steps: Int) {
        guard let song, let here = list.firstIndex(where: { $0.id == song.id }) else { return }
        if steps < 0, time > 3 { return seek(to: 0) }
        // Files that the Mac can't play are passed over, so that an album goes on behind them.
        var next = here + steps
        while list.indices.contains(next) {
            if start(list[next]) { return }
            next += steps.signum()
        }
        if steps > 0 { stop() }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        sound?.stop()
        sound = nil
        song = nil
        isPlaying = false
        time = 0
    }

    /// After an edit the song may have a new name or place. After a deletion it is gone.
    func update(_ songs: [String: Song]) {
        guard let old = song else { return }
        if let new = songs[old.id] { if new != old { song = new } } else { stop() }
        list = list.compactMap { songs[$0.id] }
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully: Bool) { Task { @MainActor in self.step(1) } }
}
