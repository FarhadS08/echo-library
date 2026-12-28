import ImageIO
import SwiftUI

/// Reads covers out of the song files and keeps the last ones in memory.
final class Covers: @unchecked Sendable {
    static let shared = Covers()

    private final class Key: NSObject {
        let source: CoverSource, pixels: Int
        init(_ source: CoverSource, _ pixels: Int) {
            self.source = source
            self.pixels = pixels
        }
        override var hash: Int { source.hashValue ^ pixels }
        override func isEqual(_ other: Any?) -> Bool { (other as? Key).map { $0.source == source && $0.pixels == pixels } ?? false }
    }

    private let cache = NSCache<Key, CGImage>()
    private let queue = OperationQueue()

    private init() {
        cache.totalCostLimit = 200 << 20
        queue.maxConcurrentOperationCount = 4
        queue.qualityOfService = .userInitiated
    }

    /// A cover that is in memory already.
    func ready(_ source: CoverSource, _ pixels: Int) -> CGImage? { cache.object(forKey: Key(source, pixels)) }

    /// - Parameter done: Not called when the operation is cancelled.
    @discardableResult
    func load(_ source: CoverSource, _ pixels: Int, _ done: @escaping @MainActor (CGImage?) -> Void) -> Operation {
        let operation = BlockOperation()
        operation.addExecutionBlock { [weak operation, self] in
            guard operation?.isCancelled == false else { return }
            let image = source.place.read(from: source.file).flatMap { Self.image(from: $0, pixels) }
            if let image { cache.setObject(image, forKey: Key(source, pixels), cost: image.bytesPerRow * image.height) }
            DispatchQueue.main.async { if operation?.isCancelled != true { MainActor.assumeIsolated { done(image) } } }
        }
        queue.addOperation(operation)
        return operation
    }

    private static func image(from data: Data, _ pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: pixels,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// Makes any picture into one that the Echo can show: a plain JPEG, square, with at most 500 pixels on each side.
    static func jpegForEcho(from url: URL) -> [UInt8]? {
        let isOpened = url.startAccessingSecurityScopedResource()
        defer { if isOpened { url.stopAccessingSecurityScopedResource() } }
        guard let data = try? Data(contentsOf: url), let picture = image(from: data, 2000) else { return nil }
        let side = min(picture.width, picture.height)
        let pixels = min(500, side)
        let middle = CGRect(x: (picture.width - side) / 2, y: (picture.height - side) / 2, width: side, height: side)
        let area = CGRect(x: 0, y: 0, width: pixels, height: pixels)
        guard side > 0, let square = picture.cropping(to: middle), let colors = CGColorSpace(name: CGColorSpace.sRGB),
            let canvas = CGContext(
                data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0, space: colors,
                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        canvas.setFillColor(.white)
        canvas.fill(area)
        canvas.interpolationQuality = .high
        canvas.draw(square, in: area)
        guard let result = canvas.makeImage() else { return nil }
        return NSBitmapImageRep(cgImage: result).representation(using: .jpeg, properties: [.compressionFactor: 0.85, .progressive: false])
            .map { [UInt8]($0) }
    }
}

/// A square cover that appears as soon as it has been read.
struct Cover: View {
    var source: CoverSource?
    var pixels: Int
    var theme: Theme
    @State private var image: CGImage?
    @State private var imageSource: CoverSource?

    var body: some View {
        ZStack {
            Rectangle().fill(theme[.header])
            if let image = imageSource == source ? image : source.flatMap({ Covers.shared.ready($0, pixels) }) {
                Image(decorative: image, scale: 1).resizable().interpolation(.high).scaledToFill()
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipped()
        .task(id: source) { await load() }
    }

    private func load() async {
        guard let source else {
            image = nil
            imageSource = nil
            return
        }
        var new = Covers.shared.ready(source, pixels)
        if new == nil {
            let answer = Answer()
            new = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    answer.expect(continuation)
                    Covers.shared.load(source, pixels) { answer.give($0) }
                }
            } onCancel: {
                answer.give(nil)
            }
        }
        if Task.isCancelled { return }
        image = new
        imageSource = source
    }

    /// Passes on the first answer: the picture, or nothing when the view is gone before it has arrived.
    private final class Answer: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<CGImage?, Never>?
        private var isGiven = false

        func expect(_ new: CheckedContinuation<CGImage?, Never>) {
            let isTooLate = lock.withLock {
                if !isGiven { continuation = new }
                return isGiven
            }
            if isTooLate { new.resume(returning: nil) }
        }

        func give(_ image: CGImage?) {
            let waiting = lock.withLock {
                isGiven = true
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(returning: image)
        }
    }
}
