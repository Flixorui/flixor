//
//  StageXRay.swift
//  FlixorTV
//
//  X-Ray (who's in each scene) for the Apple TV player, from the Mac's
//  Services/XRay (XRayCore, XRayFaceEngine, XRayStore and XRayAnalyzer are
//  shared by symlink, with the SFace model). Two parts differ on tvOS:
//
//  - XRayFrameSource: the Mac renders its hidden mpv into an OpenGL (CGL)
//    framebuffer; tvOS has no CGL or desktop OpenGL, so this one uses mpv's
//    software renderer (MPV_RENDER_API_TYPE_SW) into a 960-wide RGBA buffer.
//  - XRayController: the Mac's, driven by the Stage player session instead of
//    PlayerViewModel.
//
//  Faces are matched on the Apple TV against the cast's TMDB photos; nothing is
//  uploaded. mpv engine only (AVKit has no second reader).
//

import Combine
import CoreGraphics
import Foundation
import Libmpv

/// What the hidden player needs to open the same file as the player (the Mac's type).
struct MPVNetworkLoadOptions {
    let url: String
    /// `http-header-fields` value ("" for none).
    let headerFields: String
    let verifyTLS: Bool
    let reconnectOptions: String
}

// MARK: - Frame source (software rendering)

final class XRayFrameSource {
    struct Frame {
        let time: Double
        let image: CGImage
        /// RGBA, top row first.
        let pixels: [UInt8]
        let width: Int
        let height: Int
    }

    enum Pump {
        case frame(Frame)
        case skipped
        case idle
        case ended
    }

    static let frameWidth = 960

    private var mpv: OpaquePointer?
    private var renderContext: OpaquePointer?
    private(set) var loadedURL: String?
    private var isShutDown = false
    private let frameReady = DispatchSemaphore(value: 0)
    private let abortLock = NSLock()
    private var abortRequested = false
    private var isAborted: Bool {
        abortLock.lock(); defer { abortLock.unlock() }
        return abortRequested
    }

    init(untimed: Bool) {
        mpv = mpv_create()
        guard let mpv else { return }
        for (name, value) in [
            ("config", "no"), ("vo", "libmpv"), ("hwdec", "no"), ("pause", "yes"), ("osd-level", "0"),
            ("audio", "no"), ("vid", "1"), ("sub", "no"), ("keep-open", "yes"), ("idle", "yes"), ("cache", "no"),
            ("demuxer-max-bytes", "32MiB"), ("demuxer-max-back-bytes", "0"), ("demuxer-readahead-secs", "4"),
            ("network-timeout", "30"), ("vd-lavc-skiploopfilter", "all"), ("vd-lavc-fast", "yes"),
            ("load-scripts", "no"), ("ytdl", "no"),
        ] { mpv_set_option_string(mpv, name, value) }
        if untimed { mpv_set_option_string(mpv, "untimed", "yes") }
        mpv_request_log_messages(mpv, "error")
        guard mpv_initialize(mpv) >= 0 else {
            mpv_terminate_destroy(mpv)
            self.mpv = nil
            return
        }
        let apiType = UnsafeMutableRawPointer(mutating: (MPV_RENDER_API_TYPE_SW as NSString).utf8String)
        var params = [mpv_render_param(type: MPV_RENDER_PARAM_API_TYPE, data: apiType), mpv_render_param()]
        if mpv_render_context_create(&renderContext, mpv, &params) < 0 {
            print("❌ [XRay] Hidden player software renderer failed")
            return
        }
        if let renderContext {
            mpv_render_context_set_update_callback(renderContext, { ctx in
                guard let ctx else { return }
                Unmanaged<DispatchSemaphore>.fromOpaque(ctx).takeUnretainedValue().signal()
            }, Unmanaged.passUnretained(frameReady).toOpaque())
        }
    }

    var isReady: Bool { mpv != nil && renderContext != nil && !isShutDown }

    /// Opens the player's file with its headers. Blocking.
    func load(_ options: MPVNetworkLoadOptions) -> Bool {
        guard let mpv, isReady else { return false }
        if loadedURL == options.url { return true }
        loadedURL = nil
        mpv_set_property_string(mpv, "tls-verify", options.verifyTLS ? "yes" : "no")
        mpv_set_property_string(mpv, "http-header-fields", options.headerFields)
        drainEvents()
        let cmd = strdup("loadfile"), url = strdup(options.url), mode = strdup("replace")
        defer { free(cmd); free(url); free(mode) }
        var args: [UnsafePointer<CChar>?] = [UnsafePointer(cmd), UnsafePointer(url), UnsafePointer(mode), nil]
        guard args.withUnsafeMutableBufferPointer({ mpv_command(mpv, $0.baseAddress) }) >= 0 else { return false }
        let deadline = Date().addingTimeInterval(30)
        var started = false
        while Date() < deadline, !isAborted {
            guard let event = mpv_wait_event(mpv, 0.25) else { return false }
            switch event.pointee.event_id {
            case MPV_EVENT_START_FILE: started = true
            case MPV_EVENT_FILE_LOADED:
                loadedURL = options.url
                return true
            case MPV_EVENT_END_FILE where started, MPV_EVENT_SHUTDOWN: return false
            default: continue
            }
        }
        return false
    }

    func seek(to time: Double) {
        guard let mpv else { return }
        mpv_command_string(mpv, "seek \(String(format: "%.2f", max(0, time))) absolute+keyframes")
    }

    func setPaused(_ paused: Bool) {
        guard let mpv else { return }
        mpv_set_property_string(mpv, "pause", paused ? "yes" : "no")
    }

    func setSpeed(_ speed: Double) {
        guard let mpv else { return }
        mpv_set_property_string(mpv, "speed", String(format: "%.2f", speed))
    }

    var position: Double? {
        guard let mpv else { return nil }
        var value: Double = 0
        return mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &value) >= 0 ? value : nil
    }

    func abort() {
        abortLock.lock(); abortRequested = true; abortLock.unlock()
    }

    /// Waits up to `timeout` for the next frame, renders it into memory and returns
    /// it when `wants(time)` says so.
    func pump(timeout: Double, wants: (Double) -> Bool) -> Pump {
        guard let mpv, let renderContext, isReady else { return .ended }
        while let event = mpv_wait_event(mpv, 0), event.pointee.event_id != MPV_EVENT_NONE {
            if event.pointee.event_id == MPV_EVENT_END_FILE || event.pointee.event_id == MPV_EVENT_SHUTDOWN { return .ended }
        }
        var eof: Int32 = 0
        if mpv_get_property(mpv, "eof-reached", MPV_FORMAT_FLAG, &eof) >= 0, eof != 0 { return .ended }
        _ = frameReady.wait(timeout: .now() + timeout)
        guard mpv_render_context_update(renderContext) & UInt64(MPV_RENDER_UPDATE_FRAME.rawValue) != 0 else { return .idle }
        let (w, h) = videoSize()
        let stride = w * 4
        var pixels = [UInt8](repeating: 0, count: stride * h)
        var size: [Int32] = [Int32(w), Int32(h)]
        var strideValue = stride
        let format = strdup("rgb0")
        defer { free(format) }
        pixels.withUnsafeMutableBytes { buffer in
            size.withUnsafeMutableBufferPointer { sizePtr in
                withUnsafeMutablePointer(to: &strideValue) { stridePtr in
                    var params = [
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_SIZE, data: UnsafeMutableRawPointer(sizePtr.baseAddress)),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_FORMAT, data: UnsafeMutableRawPointer(format)),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_STRIDE, data: UnsafeMutableRawPointer(stridePtr)),
                        mpv_render_param(type: MPV_RENDER_PARAM_SW_POINTER, data: buffer.baseAddress),
                        mpv_render_param(),
                    ]
                    mpv_render_context_render(renderContext, &params)
                }
            }
        }
        guard let time = position, wants(time) else { return .skipped }
        guard let provider = CGDataProvider(data: Data(pixels) as CFData),
              let image = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: stride,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
        else { return .skipped }
        return .frame(Frame(time: time, image: image, pixels: pixels, width: w, height: h))
    }

    /// 960 wide at the video's display aspect (even height).
    private func videoSize() -> (Int, Int) {
        guard let mpv else { return (Self.frameWidth, 540) }
        var w: Int64 = 0, h: Int64 = 0
        mpv_get_property(mpv, "dwidth", MPV_FORMAT_INT64, &w)
        mpv_get_property(mpv, "dheight", MPV_FORMAT_INT64, &h)
        guard w > 0, h > 0 else { return (Self.frameWidth, 540) }
        return (Self.frameWidth, max(2, Int((Double(Self.frameWidth) * Double(h) / Double(w) / 2).rounded()) * 2))
    }

    private func drainEvents() {
        guard let mpv else { return }
        while let event = mpv_wait_event(mpv, 0), event.pointee.event_id != MPV_EVENT_NONE {}
    }

    /// Destroys mpv. Blocking; never on main.
    func shutdown() {
        guard !isShutDown else { return }
        isShutDown = true
        loadedURL = nil
        if let renderContext { mpv_render_context_free(renderContext); self.renderContext = nil }
        if let mpv { mpv_terminate_destroy(mpv); self.mpv = nil }
    }
}

// MARK: - Controller (the Mac's XRayController, on the Stage session)

@MainActor
final class XRayController: ObservableObject {
    enum State: Equatable {
        case preparing
        case working
        case unavailable(String)
    }

    static let streamAhead: Double = 600
    static let streamSpeed: Double = 4

    let identity: XRayIdentity
    let wholeFile: Bool

    @Published private(set) var state: State = .preparing
    @Published private(set) var cast: [XRayCastMember] = []
    @Published private(set) var scenes: [XRayScene] = []
    @Published private(set) var currentScene: XRayScene?
    @Published private(set) var shotPeople: [Int] = []
    @Published private(set) var coverage: [[Double]] = []
    @Published private(set) var readyUntil: Double?

    private(set) var castById: [Int: XRayCastMember] = [:]
    private var timeline: XRayTimeline?
    private var analyzer: XRayAnalyzer?
    private var tickTimer: Timer?
    private var setupTask: Task<Void, Never>?
    private var cursor: Double?
    private var dirty = false
    private var lastSave = Date()
    private var screenTimes: [Int: Double] = [:]

    private weak var session: StagePlayerSession?

    init(identity: XRayIdentity, session: StagePlayerSession, wholeFile: Bool) {
        self.identity = identity
        self.session = session
        self.wholeFile = wholeFile
    }

    func start(duration: Double) {
        setupTask = Task { [weak self] in
            guard let self else { return }
            let store = XRayStore.shared
            let saved = await store.loadTimeline(key: identity.key, duration: duration)
            let cast = saved?.cast.isEmpty == false ? saved!.cast : await store.cast(for: identity)
            guard !Task.isCancelled else { return }
            guard !cast.isEmpty else {
                state = .unavailable(String(localized: "No cast list for this title"))
                return
            }
            self.cast = cast
            castById = Dictionary(uniqueKeysWithValues: cast.map { ($0.id, $0) })
            timeline = saved ?? XRayTimeline(key: identity.key, duration: duration, cast: cast)
            refreshDerived()
            let refs = await store.references(for: cast)
            guard !Task.isCancelled else { return }
            guard !refs.isEmpty else {
                state = .unavailable(String(localized: "No cast photos to match"))
                return
            }
            AppLogger.shared.info("[XRay] Started", data: ["title": identity.key, "cast": cast.count, "references": refs.count])
            let analyzer = XRayAnalyzer(castRefs: refs, untimed: wholeFile) { [weak self] delivery in
                Task { @MainActor in self?.receive(delivery) }
            }
            self.analyzer = analyzer
            analyzer.start()
            state = .working
            tick()
            let timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.tick() }
            }
            timer.tolerance = 0.3
            tickTimer = timer
        }
    }

    func stop() {
        setupTask?.cancel()
        tickTimer?.invalidate()
        tickTimer = nil
        analyzer?.stop()
        analyzer = nil
        saveIfNeeded(force: true)
    }

    private func tick() {
        guard let session, var timeline, let analyzer else { return }
        if timeline.duration <= 0, session.duration > 0 { timeline.duration = session.duration; self.timeline = timeline }
        let playhead = session.currentTime
        updateCurrent(at: playhead)
        var target = timeline.firstUncovered(from: playhead)
        if target == nil, wholeFile { target = timeline.firstUncovered(from: 0) }
        var run = target != nil
        if let t = target, !wholeFile, t - playhead > Self.streamAhead { run = false }
        var seek: Double?
        if run, let t = target {
            if let c = cursor, c >= t - 3, c <= t + 20 {} else { seek = t; cursor = t }
        }
        analyzer.update(options: session.xrayLoadOptions, run: run, seekTo: seek, speed: Self.streamSpeed)
        saveIfNeeded()
    }

    private func receive(_ delivery: XRayAnalyzer.Delivery) {
        guard var timeline else { return }
        if let failed = delivery.failed {
            AppLogger.shared.warn("[XRay] Stopped", data: ["reason": failed])
            if timeline.shots.isEmpty { state = .unavailable(String(localized: "X-Ray couldn't read this file")) }
            return
        }
        if !delivery.shots.isEmpty { timeline.insert(delivery.shots) }
        if let (s, e) = delivery.covered {
            timeline.addCoverage(s, e)
            cursor = e
        }
        if delivery.reachedEnd {
            if let c = cursor { timeline.addCoverage(c, timeline.duration) }
            cursor = nil
        }
        self.timeline = timeline
        dirty = true
        refreshDerived()
        if let session { updateCurrent(at: session.currentTime) }
    }

    private func refreshDerived() {
        guard let timeline else { return }
        scenes = XRayScenes.group(timeline.shots)
        coverage = timeline.coverage
        var times: [Int: Double] = [:]
        for shot in timeline.shots {
            for p in shot.people { times[p, default: 0] += shot.end - shot.start }
        }
        screenTimes = times
    }

    private func updateCurrent(at t: Double) {
        let scene = scene(at: t)
        if scene != currentScene { currentScene = scene }
        let people = timeline?.shot(at: t)?.people ?? []
        if people != shotPeople { shotPeople = people }
        let until = timeline?.coveredEnd(at: t)
        if until.map({ Int($0) }) != readyUntil.map({ Int($0) }) { readyUntil = until }
    }

    private func saveIfNeeded(force: Bool = false) {
        guard dirty, let timeline, force || Date().timeIntervalSince(lastSave) > 30 else { return }
        dirty = false
        lastSave = Date()
        Task { await XRayStore.shared.save(timeline) }
    }

    func scene(at t: Double) -> XRayScene? {
        scenes.last { $0.start <= t + 0.25 && t <= $0.end + 1 }
    }

    var scenePeople: [XRayCastMember] {
        guard let scene = currentScene else { return [] }
        let order = shotPeople + scene.people.filter { !shotPeople.contains($0) }
        return order.compactMap { castById[$0] }
    }

    func people(in scene: XRayScene) -> [XRayCastMember] {
        scene.people.compactMap { castById[$0] }
    }

    func names(at t: Double) -> String? {
        guard let scene = scene(at: t), !scene.people.isEmpty else { return nil }
        let names = scene.people.prefix(3).compactMap { castById[$0]?.name }
        let more = scene.people.count - names.count
        return names.joined(separator: ", ") + (more > 0 ? " +\(more)" : "")
    }

    var seenCast: [(member: XRayCastMember, seconds: Double)] {
        screenTimes.compactMap { id, s in castById[id].map { ($0, s) } }.sorted { $0.seconds > $1.seconds }
    }

    func nextScene(with person: Int, after t: Double) -> XRayScene? {
        scenes.first { $0.start > t + 1 && $0.people.contains(person) }
    }

    var isPlayheadCovered: Bool { readyUntil != nil }
}

// MARK: - Session glue (the Mac's PlayerViewModel+XRay)

extension StagePlayerSession {
    /// What the hidden player opens: the same address and headers as the player.
    var xrayLoadOptions: MPVNetworkLoadOptions? {
        guard let mpv = engine as? StageMPVEngine, let path = mpv.controller.getString("path"), !path.isEmpty else { return nil }
        let headers = mpv.controller.getString("http-header-fields") ?? ""
        return MPVNetworkLoadOptions(url: path, headerFields: headers, verifyTLS: true, reconnectOptions: "")
    }

    /// Starts X-Ray for the loaded file when AI Features and X-Ray are on (mpv only,
    /// never for full discs or Plex transcodes); keeps it for the same title.
    func startXRayIfNeeded() {
        guard AISettings.shared.isXRayActive, engine.backend == .mpv else { stopXRay(); return }
        if let stream, StremioSourceRanking.isDiscRelease(text: stream.streamLabel ?? "") { stopXRay(); return }
        // A Plex transcode or remux session can't take a second reader (the Mac's rule).
        if stream == nil, (engine as? StageMPVEngine)?.controller.sessionMode != .directPlay { stopXRay(); return }
        let itemId = item.id
        xrayTask?.cancel()
        xrayTask = Task { [weak self] in
            guard let self, let identity = await self.xrayIdentity() else { return }
            guard !Task.isCancelled, self.item.id == itemId else { return }
            if let current = self.xray, current.identity == identity { return }
            self.xray?.stop()
            self.xray = nil
            var waited = 0
            while self.duration <= 0, waited < 40, !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                waited += 1
            }
            guard !Task.isCancelled, self.duration > 0 else { return }
            let controller = XRayController(identity: identity, session: self, wholeFile: self.stream == nil)
            self.xray = controller
            controller.start(duration: self.duration)
        }
    }

    func stopXRay() {
        xrayTask?.cancel()
        xrayTask = nil
        xray?.stop()
        xray = nil
    }

    private func xrayIdentity() async -> XRayIdentity? {
        #if DEBUG
        // UI tests: a TMDB title for the stand-in clip (-stagePlayerXRay movie:<id> or tv:<id>:<s>:<e>).
        if let raw = UserDefaults.standard.string(forKey: "stagePlayerXRay") {
            let parts = raw.split(separator: ":").map(String.init)
            if parts.count >= 2, let id = Int(parts[1]) {
                if parts[0] == "movie" { return XRayIdentity(tmdbId: id, isMovie: true, season: nil, episode: nil) }
                return XRayIdentity(tmdbId: id, isMovie: false, season: parts.count > 2 ? Int(parts[2]) : nil, episode: parts.count > 3 ? Int(parts[3]) : nil)
            }
        }
        #endif
        let resolver = MediaIdentityResolver.shared
        if let stream {
            if let series = StreamSeriesRef(item: stream) {
                var tmdb = series.tmdbId
                if tmdb == nil, let imdb = series.imdbId { tmdb = await resolver.tmdbId(imdbId: imdb, isShow: true) }
                guard let tmdb else { return nil }
                return XRayIdentity(tmdbId: tmdb, isMovie: false, season: series.season, episode: series.episode)
            }
            guard stream.mediaType == .movie else { return nil }
            let baseId = stream.contentKey.hasPrefix("movie:") ? String(stream.contentKey.dropFirst(6)) : ""
            var tmdb = stream.tmdbId ?? (baseId.hasPrefix("tmdb:") ? Int(baseId.dropFirst(5)) : nil)
            let imdb = stream.imdbId ?? (baseId.hasPrefix("tt") ? baseId : nil)
            if tmdb == nil, let imdb { tmdb = await resolver.tmdbId(imdbId: imdb, isShow: false) }
            guard let tmdb else { return nil }
            return XRayIdentity(tmdbId: tmdb, isMovie: true, season: nil, episode: nil)
        }
        guard let found = await resolver.tmdbIdentity(for: item) else { return nil }
        if found.mediaType == .movie { return XRayIdentity(tmdbId: found.id, isMovie: true, season: nil, episode: nil) }
        return XRayIdentity(tmdbId: found.id, isMovie: false, season: item.parentIndex, episode: item.index)
    }
}
