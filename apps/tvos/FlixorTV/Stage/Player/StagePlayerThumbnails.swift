//
//  StagePlayerThumbnails.swift
//  FlixorTV
//
//  Scrub thumbnails: the picture above the scrubber while Left / Right move
//  the target (the Mac's seek-bar hover preview, at TV scale). The player asks
//  `StageScrubPreview` for "the picture at t"; it asks its providers, best
//  first:
//    1. Plex titles: the server's BIF index (`/library/parts/{id}/indexes/sd`),
//       downloaded once into Caches, read memory-mapped, one JPEG decoded per
//       request. Works on every engine.
//    2. AetherEngine, any source: stills from the session's own segment cache
//       (`scrubThumbnail`, no second connection), else a `FrameExtractor` over
//       the session's source (its request headers, nearest keyframe). Not for
//       full-disc releases (each still would open a 30-90 GB file at a new
//       offset), as on the Mac.
//  mpv has no provider here (the Mac's second mpv instance is too heavy for an
//  Apple TV's memory): non-Plex titles on mpv show the time label only.
//
//  One request in flight, the newest waiting target replaces older ones, a
//  small cache of decoded pictures keyed by time bucket, everything dropped
//  when the title changes and torn down when the player closes.
//

import Combine
import CoreGraphics
import FlixorAether
import Foundation
import UIKit

enum StageThumbnailSource: String { case plex, engine }

struct StageThumbnail {
    let image: CGImage
    /// Position of the picture (the BIF frame's own time, else the requested time).
    let time: Double
    /// For the timing line: "bif", "cache", "extractor".
    let via: String
}

/// One way of getting a picture for a time.
@MainActor
protocol StageThumbnailProvider: AnyObject {
    var source: StageThumbnailSource { get }
    /// True once it is known this provider has nothing for the title (no BIF, engine gone).
    var isUnavailable: Bool { get }
    /// Optional early work (Plex: fetch the BIF a few seconds into playback).
    func prepare()
    func picture(at seconds: Double, maxWidth: Int) async -> StageThumbnail?
    /// The scrub ended: let go of decoders (cached pictures may stay).
    func scrubEnded()
    func close()
}

extension StageThumbnailProvider {
    func prepare() {}
    func scrubEnded() {}
}

// MARK: - Coordinator

@MainActor
final class StageScrubPreview: ObservableObject {
    /// Picture size on screen (the mockup's 360 × 203) and the width decoded for it.
    static let size = CGSize(width: 360, height: 203)
    static let decodeWidth = 480
    private static let cacheLimit = 24

    @Published private(set) var image: UIImage?
    @Published private(set) var imageTime: Double?
    @Published private(set) var shownSource: StageThumbnailSource?
    /// A picture for the current target is being made.
    @Published private(set) var loading = false
    /// Whether any provider may give pictures for this title (else the label shows alone).
    @Published private(set) var available = false

    private var key = ""
    private var providers: [any StageThumbnailProvider] = []
    private var cache: [Int: (StageThumbnail, StageThumbnailSource)] = [:]
    private var cacheOrder: [Int] = []
    private var bucketSize: Double = 10
    private var target: Double?
    private var inFlight: Task<Void, Never>?
    private var active = false
    private var lastTimingLog = Date.distantPast
    private var closed = false

    /// Called on every session change: a new title, source, episode or engine starts over.
    func sync(with session: StagePlayerSession) {
        guard !closed else { return }
        let newKey = "\(session.item.id)|\(session.stream?.uri ?? "")|\(session.engineGeneration)"
        guard newKey != key else { return }
        key = newKey
        reset()
        var list: [any StageThumbnailProvider] = []
        if let ratingKey = session.ratingKey { list.append(StagePlexBIFProvider(ratingKey: ratingKey)) }
        #if DEBUG
        // Tests: the Plex provider beside a stand-in file, without playing a Plex title.
        // `-stageThumbBIFURL <address>` reads a BIF from that address (no Plex lookup);
        // `-stageThumbPlexKey <ratingKey>` looks up that Plex item's BIF (read-only).
        if session.ratingKey == nil {
            let defaults = UserDefaults.standard
            if let address = defaults.string(forKey: "stageThumbBIFURL"), let url = URL(string: address) {
                list.append(StagePlexBIFProvider(debugURL: url))
            } else if let key = defaults.string(forKey: "stageThumbPlexKey"), !key.isEmpty {
                list.append(StagePlexBIFProvider(ratingKey: key))
            }
        }
        #endif
        if let adapter = session.engine as? StageAetherEngine {
            list.append(StageEngineStillProvider(adapter: adapter, allowsSecondConnection: !Self.isDisc(session)))
        }
        providers = list
        available = !list.isEmpty
    }

    /// Playback is running: providers may start their early work.
    func prepare() {
        providers.forEach { $0.prepare() }
    }

    /// The scrub target moved.
    func request(_ seconds: Double, duration: Double) {
        guard !closed, available else { return }
        active = true
        bucketSize = duration > 0 ? max(1, duration / 240) : 10
        target = seconds
        if let hit = cache[bucket(seconds)] {
            show(hit.0, source: hit.1)
            loading = false
            touch(bucket(seconds))
            return
        }
        if image == nil || bucket(imageTime ?? -1) != bucket(seconds) { if !loading { loading = true } }
        if inFlight == nil { runNext() }
    }

    /// The scrub ended (landed, dropped or the controls hid): hide and release decoders.
    func end() {
        guard active else { return }
        active = false
        target = nil
        loading = false
        image = nil
        imageTime = nil
        shownSource = nil
        providers.forEach { $0.scrubEnded() }
    }

    /// The player is closing.
    func close() {
        closed = true
        reset()
        available = false
    }

    /// Focus readout: `thumb=plex|engine|none|loading` and `thumbt=<seconds of the picture>`.
    var readout: String {
        let state: String
        if !available {
            state = "none"
        } else if loading {
            state = "loading"
        } else {
            state = image == nil ? "none" : (shownSource?.rawValue ?? "none")
        }
        return " thumb=\(state)" + (imageTime.map { " thumbt=\(Int($0))" } ?? "")
    }

    // MARK: Internals

    private func reset() {
        inFlight?.cancel()
        inFlight = nil
        providers.forEach { $0.close() }
        providers = []
        cache = [:]
        cacheOrder = []
        target = nil
        active = false
        loading = false
        image = nil
        imageTime = nil
        shownSource = nil
    }

    private func bucket(_ seconds: Double) -> Int { Int(floor(max(0, seconds) / bucketSize)) }

    private func runNext() {
        guard let wanted = target, active else { inFlight = nil; return }
        let wantedBucket = bucket(wanted)
        if let hit = cache[wantedBucket] {
            show(hit.0, source: hit.1)
            loading = false
            inFlight = nil
            return
        }
        let requestKey = key
        let list = providers
        inFlight = Task { [weak self] in
            let started = Date()
            var result: (StageThumbnail, StageThumbnailSource)?
            for provider in list where !provider.isUnavailable {
                if let picture = await provider.picture(at: wanted, maxWidth: Self.decodeWidth) {
                    result = (picture, provider.source)
                    break
                }
                if Task.isCancelled { return }
            }
            guard let self, !Task.isCancelled, self.key == requestKey else { return }
            let took = Int(Date().timeIntervalSince(started) * 1000)
            if let result {
                self.logTiming(result.0, source: result.1, took: took)
                self.store(result, bucket: wantedBucket)
                if self.active { self.show(result.0, source: result.1) }
            } else {
                if let current = self.target, self.bucket(current) == wantedBucket {
                    // Nothing for this position: no picture rather than one from elsewhere.
                    self.image = nil
                    self.imageTime = nil
                    self.shownSource = nil
                }
                // No provider can give pictures for this title: the label shows alone from now on.
                if self.cache.isEmpty, list.allSatisfy(\.isUnavailable) { self.available = false }
            }
            self.inFlight = nil
            if let next = self.target, self.bucket(next) != wantedBucket {
                self.runNext()
            } else {
                self.loading = false
            }
        }
    }

    private func show(_ thumbnail: StageThumbnail, source: StageThumbnailSource) {
        image = UIImage(cgImage: thumbnail.image)
        imageTime = thumbnail.time
        shownSource = source
    }

    private func store(_ entry: (StageThumbnail, StageThumbnailSource), bucket: Int) {
        if cache[bucket] == nil, cache.count >= Self.cacheLimit, let oldest = cacheOrder.first {
            cache[oldest] = nil
            cacheOrder.removeFirst()
        }
        cache[bucket] = entry
        touch(bucket)
    }

    private func touch(_ bucket: Int) {
        cacheOrder.removeAll { $0 == bucket }
        cacheOrder.append(bucket)
    }

    /// One line at most every 5 s, for reading timings from a real Apple TV's console.
    private func logTiming(_ thumbnail: StageThumbnail, source: StageThumbnailSource, took: Int) {
        guard Date().timeIntervalSince(lastTimingLog) > 5 else { return }
        lastTimingLog = Date()
        AppLogger.shared.info("[Player] thumbnail: source=\(source.rawValue)/\(thumbnail.via) took=\(took)ms size=\(thumbnail.image.width)x\(thumbnail.image.height) memory=\((StagePlaybackEngines.appMemoryBytes() ?? 0) / 1_048_576)MB")
    }

    private static func isDisc(_ session: StagePlayerSession) -> Bool {
        guard let stream = session.stream else { return false }
        if let source = stream.availableStreams.first(where: { $0.url == stream.uri }) { return StremioSourceRanking.isDiscRelease(source) }
        return StremioSourceRanking.isDiscRelease(text: stream.streamLabel ?? "")
    }
}

// MARK: - Plex BIF

@MainActor
final class StagePlexBIFProvider: StageThumbnailProvider {
    let source = StageThumbnailSource.plex
    private let ratingKey: String
    private var debugURL: URL?
    private var loadTask: Task<PlexThumbnailIndex?, Never>?
    private var index: PlexThumbnailIndex?
    private(set) var isUnavailable = false
    private var closed = false

    init(ratingKey: String) { self.ratingKey = ratingKey }

    /// DEBUG harness: a BIF at a plain address instead of the Plex server's.
    init(debugURL: URL) {
        self.ratingKey = ""
        self.debugURL = debugURL
    }

    /// Fetches the index a few seconds into playback, so it does not compete with the start.
    func prepare() {
        guard loadTask == nil, !isUnavailable else { return }
        startLoad(after: 6)
    }

    func picture(at seconds: Double, maxWidth: Int) async -> StageThumbnail? {
        if index == nil {
            if loadTask == nil { startLoad(after: 0) }
            index = await loadTask?.value
            if index == nil { isUnavailable = true; return nil }
        }
        guard !closed, let frame = index?.frame(at: seconds) else { return nil }
        let image = await Task.detached(priority: .userInitiated) { ThumbnailDecode.jpeg(frame.jpeg, maxWidth: maxWidth) }.value
        guard let image, !closed else { return nil }
        return StageThumbnail(image: image, time: frame.time, via: "bif")
    }

    func close() {
        closed = true
        loadTask?.cancel()
        index = nil
    }

    private func startLoad(after delay: Double) {
        let key = ratingKey
        let debugURL = debugURL
        loadTask = Task {
            if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
            guard !Task.isCancelled else { return nil }
            if let debugURL { return await PlexThumbnailIndexStore.index(download: debugURL, headers: [:], name: "debug-\(debugURL.deletingPathExtension().lastPathComponent)") }
            guard let connection = try? await StagePlexPlayback.resolveConnection(for: key, errorDomain: "Thumbnails") else { return nil }
            return await PlexThumbnailIndexStore.index(baseURL: connection.baseUrl, token: connection.token,
                                                       ratingKey: connection.ratingKey ?? key, mediaIndex: connection.mediaIndex)
        }
    }
}

// MARK: - AetherEngine stills

@MainActor
final class StageEngineStillProvider: StageThumbnailProvider {
    let source = StageThumbnailSource.engine
    private weak var adapter: StageAetherEngine?
    private let allowsSecondConnection: Bool
    private var extractor: FrameExtractor?
    private var releaseTask: Task<Void, Never>?
    private var closed = false

    init(adapter: StageAetherEngine, allowsSecondConnection: Bool) {
        self.adapter = adapter
        self.allowsSecondConnection = allowsSecondConnection
    }

    /// The shared engine, only while it plays this adapter's title.
    private var engine: AetherEngine? {
        guard !closed, let adapter, StageAetherShared.owner === adapter else { return nil }
        return StageAetherShared.engine()
    }

    /// No engine, nothing loaded, or Dolby Vision Profile 5 without reshaped stills
    /// (no correct CGImage of it can exist: AetherEngine docs, "Scrub previews for
    /// Dolby Vision Profile 5").
    var isUnavailable: Bool {
        guard let engine else { return true }
        // AVPlayer playing a Plex HLS stream itself holds no media the engine can decode.
        if engine.videoRoute == .remoteBypass, !engine.supportsCacheBackedStills { return true }
        return engine.scrubPreviewDrawsInView
    }

    func picture(at seconds: Double, maxWidth: Int) async -> StageThumbnail? {
        releaseTask?.cancel()
        guard let engine, !engine.scrubPreviewDrawsInView else { return nil }
        let generation = engine.scrubPreviewSourceGeneration
        if engine.supportsCacheBackedStills, let image = await engine.scrubThumbnail(atSeconds: seconds, maxWidth: maxWidth) {
            guard engine.scrubPreviewSourceGeneration == generation, !closed else { return nil }
            return StageThumbnail(image: image, time: seconds, via: "cache")
        }
        guard allowsSecondConnection, !closed else { return nil }
        if extractor == nil { extractor = engine.makeFrameExtractor() }
        guard let extractor else { return nil }
        let image = await extractor.thumbnail(at: seconds, maxWidth: maxWidth)
        guard let image, engine.scrubPreviewSourceGeneration == generation, self.extractor === extractor, !closed else { return nil }
        return StageThumbnail(image: image, time: seconds, via: "extractor")
    }

    /// Decoders hold 25-160 MB on an Apple TV (AE#1059): closed a few seconds after the scrub.
    func scrubEnded() {
        releaseTask?.cancel()
        releaseTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled else { return }
            await self.releaseNow()
        }
    }

    func close() {
        closed = true
        releaseTask?.cancel()
        let extractor = self.extractor
        self.extractor = nil
        let engine = adapter.flatMap { StageAetherShared.owner === $0 ? StageAetherShared.engine() : nil }
        Task {
            await extractor?.shutdown()
            await engine?.releaseScrubPreviewDecoders()
        }
    }

    private func releaseNow() async {
        let extractor = self.extractor
        self.extractor = nil
        await extractor?.shutdown()
        await engine?.releaseScrubPreviewDecoders()
    }
}
