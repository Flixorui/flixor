//
//  AetherStills.swift
//  FlixorMac
//
//  Pictures from the file AetherEngine is playing: for the seek bar, and for X-Ray.
//  Both callers have a thread of their own and work in order, so these wait for the
//  engine's async answers.
//

import AppKit
import FlixorAether

/// Runs async work and waits for it, on a thread that may block (never main).
private final class BlockingCall: @unchecked Sendable {
    private let lock = NSLock()
    private var task: Task<Void, Never>?
    private var isAborted = false

    private final class Box<Value>: @unchecked Sendable { var value: Value? }

    /// nil when it took longer than `timeout` seconds or was aborted.
    func run<Value>(timeout: Double, _ work: @escaping @Sendable () async -> Value?) -> Value? {
        let done = DispatchSemaphore(value: 0)
        let box = Box<Value>()
        lock.lock()
        guard !isAborted else { lock.unlock(); return nil }
        let task = Task {
            box.value = await work()
            done.signal()
        }
        self.task = task
        lock.unlock()
        guard done.wait(timeout: .now() + timeout) == .success else { task.cancel(); return nil }
        return box.value
    }

    /// The running call gives up, and later ones don't start.
    func abort() {
        lock.lock()
        isAborted = true
        task?.cancel()
        lock.unlock()
    }
}

/// A Plex title, for the pictures its server has made in advance.
struct PlexThumbnailTitle {
    let baseURL: String
    let token: String
    let ratingKey: String
    let mediaIndex: Int
}

/// Best first: the Plex server's own index, what the player already holds, a second reader.
final class AetherThumbnailSource: ThumbnailSource, @unchecked Sendable {
    /// The preview is 200 points wide; Plex's pictures are 320 pixels.
    private static let width = 320

    private weak var engine: AetherPlaybackEngine?
    private let plexTitle: PlexThumbnailTitle?
    private let call = BlockingCall()
    private var index: Task<PlexThumbnailIndex?, Never>?
    private var hasWaitedForIndex = false
    private var extractor: FrameExtractor?
    private(set) var loadedURL: String?

    init(engine: AetherPlaybackEngine, plexTitle: PlexThumbnailTitle?) {
        self.engine = engine
        self.plexTitle = plexTitle
    }

    func loadVideo(options: MediaLoadOptions) -> Bool {
        closeExtractor()
        loadedURL = options.url
        if index == nil, let title = plexTitle {
            index = Task {
                await PlexThumbnailIndexStore.index(baseURL: title.baseURL, token: title.token, ratingKey: title.ratingKey, mediaIndex: title.mediaIndex)
            }
        }
        return true
    }

    func generateThumbnail(at time: Double) -> NSImage? {
        guard let url = loadedURL else { return nil }
        // The first request may wait for the index, but not for long: the engine can answer too.
        let patience = hasWaitedForIndex ? 0.02 : 1.5
        hasWaitedForIndex = true
        if let index, let ready = BlockingCall().run(timeout: patience, { await index.value }) {
            if let frame = ready.frame(at: time), let image = ThumbnailDecode.jpeg(frame.jpeg, maxWidth: Self.width) { return Self.image(image) }
        }
        if let image = call.run(timeout: 5, { [engine] in await engine?.cachedStill(at: time, of: url, maxWidth: Self.width) }) { return Self.image(image) }
        if extractor == nil { extractor = call.run(timeout: 5) { [engine] in await engine?.makeFrameExtractor(for: url) } }
        guard let extractor else { return nil }
        return call.run(timeout: 20) {
            // The reader leaves the connection to the player while its buffer is filling.
            for _ in 0..<16 {
                switch await extractor.thumbnailOutcome(at: time, maxWidth: Self.width) {
                case .image(let image): return image
                case .unavailable: return nil
                case .yielded: try? await Task.sleep(nanoseconds: 250_000_000)
                }
                if Task.isCancelled { return nil }
            }
            return nil
        }.map(Self.image)
    }

    private static func image(_ image: CGImage) -> NSImage { NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height)) }

    func abort() { call.abort() }

    func shutdown() {
        index?.cancel()
        closeExtractor()
        Task { [engine] in await engine?.releaseStillDecoders() }
        loadedURL = nil
    }

    private func closeExtractor() {
        guard let extractor else { return }
        self.extractor = nil
        Task { await extractor.shutdown() }
    }
}

/// X-Ray's reader: a picture every half second of film, read forwards.
final class AetherXRaySource: XRayFrameReading, @unchecked Sendable {
    private static let width = 960
    /// Pictures the engine couldn't make in a row, before the file is opened again.
    private static let missLimit = 10

    private weak var engine: AetherPlaybackEngine?
    /// Local and Plex files are read as fast as they decode, streams at `speed`.
    private let untimed: Bool
    private let call = BlockingCall()
    private let lock = NSLock()
    private var isAborted = false
    private var reader: ForwardFrameReader?
    /// The engine's own reader, for files only it shows right (Dolby Vision profile 5). Slower.
    private var extractor: FrameExtractor?
    private(set) var loadedURL: String?
    private var next = 0.0
    private var duration = 0.0
    private var speed = 1.0
    private var isPaused = true
    private var misses = 0
    private var lastFrame = Date.distantPast

    init(engine: AetherPlaybackEngine?, untimed: Bool) {
        self.engine = engine
        self.untimed = untimed
    }

    deinit { close() }

    var isReady: Bool { engine != nil }

    func load(_ options: MediaLoadOptions) -> Bool {
        if loadedURL == options.url { return true }
        close()
        let url = options.url
        guard let source = call.run(timeout: 5, { [engine] in await engine?.source(of: url) }) else { return false }
        let reader = ForwardFrameReader(url: source.url, headers: source.headers, trustsAnyCertificate: !options.verifyTLS, width: Self.width)
        lock.lock()
        self.reader = isAborted ? nil : reader
        let isAborted = isAborted
        lock.unlock()
        guard !isAborted else { return false }
        if reader.open() {
            if next > 0 { reader.seek(to: next) }
        } else {
            closeReader()
            guard openExtractor(url) else { return false }
        }
        duration = source.duration
        misses = 0
        loadedURL = url
        return true
    }

    private func openExtractor(_ url: String) -> Bool {
        guard let extractor = call.run(timeout: 5, { [engine] in await engine?.makeFrameExtractor(for: url) }) else { return false }
        self.extractor = extractor
        // One picture shows that the file can be read a second time.
        let time = next
        guard call.run(timeout: 30, { await extractor.snapshot(at: time, maxSize: CGSize(width: 64, height: 64)) }) != nil else { close(); return false }
        return true
    }

    func seek(to time: Double) {
        next = max(0, time)
        reader?.seek(to: next)
    }

    func setPaused(_ paused: Bool) { isPaused = paused }
    func setSpeed(_ speed: Double) { self.speed = max(0.25, speed) }

    func pump(timeout: Double, wants: (Double) -> Bool) -> XRayPump {
        guard reader != nil || extractor != nil else { return .idle }
        guard !isPaused else { Thread.sleep(forTimeInterval: timeout); return .idle }
        if !untimed {
            let wait = XRayAnalyzer.sampleInterval / speed - Date().timeIntervalSince(lastFrame)
            if wait > 0 { Thread.sleep(forTimeInterval: min(timeout, wait)); if wait > timeout { return .idle } }
        }
        guard wants(next) else { next += XRayAnalyzer.sampleInterval; return .skipped }
        lastFrame = Date()
        return reader.map(readNext) ?? extractNext()
    }

    private func readNext(_ reader: ForwardFrameReader) -> XRayPump {
        switch reader.next(from: next) {
        case .picture(let picture):
            next = picture.time + XRayAnalyzer.sampleInterval
            return Self.frame(picture).map(XRayPump.frame) ?? .skipped
        case .ended:
            return .ended
        case .failed:
            // Opened again by the analyser, where it was.
            close()
            return .idle
        }
    }

    private func extractNext() -> XRayPump {
        guard let extractor else { return .idle }
        if duration > 0, next > duration - XRayAnalyzer.sampleInterval { return .ended }
        let time = next
        next += XRayAnalyzer.sampleInterval
        guard let image = call.run(timeout: 30, { await extractor.snapshot(at: time, maxSize: CGSize(width: Self.width, height: Self.width)) }) else {
            misses += 1
            // The last seconds of a file may have no picture; elsewhere the connection is gone.
            if duration > 0, time > duration - 5 { return .ended }
            if misses >= Self.missLimit { next = time - Double(misses - 1) * XRayAnalyzer.sampleInterval; close() }
            return .idle
        }
        misses = 0
        return Self.frame(image, at: time).map(XRayPump.frame) ?? .skipped
    }

    private static func frame(_ picture: ForwardFrameReader.Picture) -> XRayFrame? {
        guard let data = CGDataProvider(data: Data(picture.pixels) as CFData),
              let image = CGImage(width: picture.width, height: picture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: picture.width * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: data, decode: nil, shouldInterpolate: false, intent: .defaultIntent) else { return nil }
        return XRayFrame(time: picture.time, image: image, pixels: picture.pixels, width: picture.width, height: picture.height)
    }

    private static func frame(_ image: CGImage, at time: Double) -> XRayFrame? {
        let width = image.width, height = image.height
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> CGImage? in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return context.makeImage()
        }
        return drawn.map { XRayFrame(time: time, image: $0, pixels: pixels, width: width, height: height) }
    }

    func abort() {
        call.abort()
        lock.lock()
        isAborted = true
        let reader = reader
        lock.unlock()
        reader?.cancel()
    }

    func shutdown() { close() }

    private func close() {
        loadedURL = nil
        closeReader()
        guard let extractor else { return }
        self.extractor = nil
        Task { await extractor.shutdown() }
    }

    private func closeReader() {
        lock.lock()
        let old = reader
        reader = nil
        lock.unlock()
        old?.close()
    }
}
