import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// Takes the sound and one picture out of a video, with the parts of macOS that play videos. The video itself is only read.
///
/// These functions wait for macOS, so they must run on a queue of their own, and not in the middle of `async` code.
enum VideoSound {
    /// Videos that macOS can open.
    private static let known: Set = [".mp4", ".m4v", ".mov"]
    private static let others: Set = [".mkv", ".webm", ".avi", ".wmv", ".flv", ".mpg", ".mpeg", ".ts", ".3gp", ".ogv"]

    static func isVideo(_ name: String) -> Bool { known.contains(name.nameAndEnding.ending.lowercased()) }
    static func isOtherVideo(_ name: String) -> Bool { others.contains(name.nameAndEnding.ending.lowercased()) }

    static let cutOff = Refusal(
        "The video is not complete, or it is damaged. If it is still being downloaded, wait until that is finished.")

    /// A video can name other files, or addresses on the internet, as the place of its sound and pictures. Those are never opened: a video
    /// from somebody else must not fetch private files into the music.
    private static func open(_ video: String) -> AVURLAsset {
        AVURLAsset(
            url: URL(fileURLWithPath: video),
            options: [
                AVURLAssetPreferPreciseDurationAndTimingKey: true,
                AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue,
            ])
    }

    /// Writes the sound into a new M4A file without any details. Sound that the Echo can play already is copied as it is, and everything
    /// else is turned into AAC.
    /// - Parameter report: Gets the part that is done, from 0 to 1.
    static func write(from video: String, to file: String, report: (Double) -> Void) throws {
        let asset = open(video)
        let source: Source
        do { source = try wait { try await Source(asset) } } catch let error as Refusal { throw error } catch {
            throw Refusal("The Mac can't open this video. It may be damaged or not completely downloaded.")
        }
        // Room for the sound twice: once here, and once when the details are written into it.
        let bytes = source.isReady ? source.bytes : Int(source.seconds * Double(AAC.bitRate(source.channels)) / 8)
        if let free = FileSystem.space(file.parentFolder)?.free, free < 2 * bytes + (8 << 20) { throw FileError(file, ENOSPC) }

        try DiskTrouble.check(file, needsRoom: true)
        let reader = try AVAssetReader(asset: asset)
        let output: AVAssetReaderOutput =
            source.isReady
            ? AVAssetReaderTrackOutput(track: source.track, outputSettings: nil)
            : AVAssetReaderAudioMixOutput(audioTracks: [source.track], audioSettings: AAC.plain(source))
        let writer = try AVAssetWriter(outputURL: URL(fileURLWithPath: file), fileType: .m4a)
        let input = AVAssetWriterInput(
            mediaType: .audio, outputSettings: source.isReady ? nil : AAC.settings(source),
            sourceFormatHint: source.isReady ? source.format : nil)
        guard reader.canAdd(output), writer.canAdd(input) else { throw Refusal("The Mac can't read the sound of this video.") }
        reader.add(output)
        writer.add(input)
        guard reader.startReading() else { throw unreadable(video) }
        guard writer.startWriting() else { throw problem(writer.error, file) }

        var end: Double?
        var start = 0.0
        while let piece = output.copyNextSampleBuffer() {
            guard CMSampleBufferGetNumSamples(piece) > 0 else { continue }
            let time = CMSampleBufferGetPresentationTimeStamp(piece)
            if end == nil {
                writer.startSession(atSourceTime: time)
                start = time.seconds
            }
            while !input.isReadyForMoreMediaData, writer.status == .writing { usleep(1000) }
            guard input.append(piece) else { throw problem(writer.error, file) }
            end = (time + CMSampleBufferGetDuration(piece)).seconds
            report(min(1, (end! - start) / max(1, source.seconds)))
        }
        guard reader.status == .completed else {
            writer.cancelWriting()
            throw unreadable(video)
        }
        guard let end, end - start > source.seconds - 2 else {
            writer.cancelWriting()
            throw cutOff
        }
        input.markAsFinished()
        let finished = DispatchSemaphore(value: 0)
        writer.finishWriting { finished.signal() }
        finished.wait()
        guard writer.status == .completed else { throw problem(writer.error, file) }
    }

    /// A picture from near the beginning as a square JPEG that the Echo can show. What is missing above and below is black.
    static func picture(of video: String) -> [UInt8]? {
        let asset = open(video)
        let side = 500
        let found = try? wait {
            guard try await !asset.loadTracks(withMediaType: .video).isEmpty else { return CGImage?.none }
            let maker = AVAssetImageGenerator(asset: asset)
            maker.appliesPreferredTrackTransform = true  // videos from phones are often stored lying on their side
            maker.maximumSize = CGSize(width: side, height: side)
            let seconds = try await asset.load(.duration).seconds
            return try await maker.image(at: CMTime(seconds: min(90, seconds / 10), preferredTimescale: 600)).image
        }
        guard let image = found ?? nil, let colors = CGColorSpace(name: CGColorSpace.sRGB),
            let canvas = CGContext(
                data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: colors,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        canvas.setFillColor(CGColor(gray: 0, alpha: 1))
        canvas.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let scale = Double(side) / Double(max(image.width, image.height))
        let (width, height) = (Double(image.width) * scale, Double(image.height) * scale)
        canvas.interpolationQuality = .high
        canvas.draw(image, in: CGRect(x: (Double(side) - width) / 2, y: (Double(side) - height) / 2, width: width, height: height))

        let data = NSMutableData()
        guard let square = canvas.makeImage(),
            let file = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(file, square, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        guard CGImageDestinationFinalize(file) else { return nil }
        let bytes = [UInt8](data as Data)
        return JPEG(bytes)?.suitsEcho == true ? bytes : nil
    }

    // MARK: details

    /// The sound of a video, as macOS describes it.
    private struct Source: @unchecked Sendable {
        let track: AVAssetTrack
        let format: CMFormatDescription?
        let seconds: Double
        let bytes: Int
        let rate: Double
        let channels: Int
        /// The Echo can play it as it is.
        let isReady: Bool

        init(_ asset: AVURLAsset) async throws {
            if try await asset.load(.hasProtectedContent) { throw Refusal("This video is protected against copying.") }
            let tracks = try await asset.loadTracks(withMediaType: .audio)
            guard let track = tracks.first else { throw Refusal("This video has no sound.") }
            // `AVAssetReader` reads other files in spite of the restriction in `open`.
            guard try await track.load(.isSelfContained) else {
                throw Refusal("The sound of this video is in another file. Only videos that contain their own sound can be used.")
            }
            let (formats, range, length) = try await track.load(.formatDescriptions, .timeRange, .totalSampleDataLength)
            guard let format = formats.first, let sound = CMAudioFormatDescriptionGetStreamBasicDescription(format)?.pointee else {
                throw Refusal("The Mac can't read the sound of this video.")
            }
            self.track = track
            self.format = format
            seconds = range.duration.seconds
            bytes = Int(length)
            rate = sound.mSampleRate
            channels = Int(sound.mChannelsPerFrame)
            isReady = formats.count == 1 && sound.mFormatID == kAudioFormatMPEG4AAC && (1...2).contains(channels) && rate <= 48000
        }
    }

    private enum AAC {
        static func bitRate(_ channels: Int) -> Int { channels == 1 ? 96_000 : 192_000 }
        private static func form(_ source: Source) -> [String: Any] {
            [AVSampleRateKey: source.rate == 48000 ? 48000 : 44100, AVNumberOfChannelsKey: min(2, max(1, source.channels))]
        }
        static func settings(_ source: Source) -> [String: Any] {
            form(source).merging([AVFormatIDKey: kAudioFormatMPEG4AAC, AVEncoderBitRateKey: bitRate(source.channels)]) { $1 }
        }
        static func plain(_ source: Source) -> [String: Any] {
            form(source).merging([
                AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true,
                AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
            ]) { $1 }
        }
    }

    /// The drive was pulled out, or there is something wrong with the video.
    private static func unreadable(_ video: String) -> Error { FileSystem.exists(video) ? cutOff : FileError(video, ENOENT) }

    private static func problem(_ error: Error?, _ file: String) -> Error {
        switch (error as? AVError)?.code {
        case .diskFull: FileError(file, ENOSPC)
        default: error ?? cutOff
        }
    }

    private final class Answer<T>: @unchecked Sendable { var result: Result<T, Error>? }

    private static func wait<T>(_ work: @escaping @Sendable () async throws -> T) throws -> T {
        let done = DispatchSemaphore(value: 0)
        let answer = Answer<T>()
        Task.detached(priority: .userInitiated) {
            do { answer.result = .success(try await work()) } catch { answer.result = .failure(error) }
            done.signal()
        }
        done.wait()
        return try answer.result!.get()
    }
}
