//
//  AetherPlaybackEngine.swift
//  FlixorMac
//
//  Plays with AetherEngine: FFmpeg reads the file, VideoToolbox decodes and Apple's own
//  player shows it, so HDR10, Dolby Vision and Dolby Atmos go through the system.
//  The default engine (PlayerBackend.swift).
//
//  The engine draws no subtitles; SubtitleOverlayView does, from the cues it publishes.
//

import AppKit
import Combine
import FlixorAether

/// The app's one AetherEngine (it is made to be created once and reused for every title).
@MainActor
private enum SharedAetherEngine {
    static let engine: AetherEngine? = {
        AetherTrust.install()
        // The engine explains each Profile 7 decision in one line; the player's info shows it.
        EngineLog.handler = { DualLayerNote.record($0) }
        do {
            return try AetherEngine()
        } catch {
            AppLogger.shared.error("[Player] AetherEngine could not start", data: ["error": error.localizedDescription])
            return nil
        }
    }()
    /// The adapter whose title is playing; only it may stop the engine.
    static weak var owner: AetherPlaybackEngine?
}

/// Which servers may present a certificate the system doesn't trust: the ones the player opened
/// with `verifyTLS: false` (Plex) and hosts on the local network, the rule mpv follows.
private enum AetherTrust {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var hosts: Set<String> = []

    static func install() {
        EngineTLS.serverTrustEvaluator = { space in
            let host = space.host.lowercased()
            lock.lock()
            defer { lock.unlock() }
            return hosts.contains(host) || MPVPlayerController.isLocalNetworkURL("https://\(host)/")
        }
    }

    static func allow(_ host: String?) {
        guard let host else { return }
        lock.lock()
        hosts.insert(host.lowercased())
        lock.unlock()
    }
}

@MainActor
final class AetherPlaybackEngine: @preconcurrency PlaybackEngine {
    var onChange: ((PlaybackEngineChange) -> Void)?
    var onEvent: ((PlaybackEngineEvent) -> Void)?
    var onSubtitleCueShown: ((ShownSubtitleCue) -> Void)?

    let backend = PlayerBackend.aether
    let startsAtPosition = true
    private(set) var lastFailure: PlaybackFailure?

    private(set) var isInitialized = false
    private(set) var isShutDown = false

    let engine = SharedAetherEngine.engine
    private let subtitles = SubtitleOverlayView(frame: .zero)
    fileprivate(set) weak var videoView: PlayerVideoHostView?
    private var cancellables: Set<AnyCancellable> = []
    private var settingsObserver: NSObjectProtocol?

    // The file being played
    private var loadTask: Task<Void, Never>?
    private var generation = 0
    private(set) var isLoaded = false
    /// What the file was opened with.
    private(set) var options = LoadOptions()
    private var isLive = false
    private var reportedEnd = false
    private var loadedURL: String?
    private(set) var currentLoadOptions: MediaLoadOptions?
    /// Where the current file is read from, for a second reader of it.
    private(set) var currentSource: (url: URL, headers: [String: String])?
    /// Paths of the subtitle files added while playing, by track id.
    private var externalSubtitles: [Int: String] = [:]
    private var lastAudioTracks: [TrackInfo] = []
    // Dolby Vision for this file (AetherPlaybackEngine+Info.swift)
    var dolbyVisionFile: String?
    var dolbyVisionChoice = DolbyVisionChoice.automatic
    var dolbyVisionContents: (hdr10Plus: Bool, layer: DolbyVisionEnhancementLayer?)?
    var dolbyVisionProbedFile: String?
    private var probedDuration = 0.0
    private var selectedSubtitle: Int?
    /// Chosen again once a channel opened for another audio track is up.
    private var subtitleAfterLoad: Int?

    // Transport
    private var volume = min(100, UserDefaults.standard.playerVolume)
    private var isMuted = false
    private var speed: Double
    private var wantsPause = false
    private var seekTarget: Double?
    private var seekTask: Task<Void, Never>?
    private var lastPosition: Double = -1
    /// Source time as last reported, and when: subtitles are drawn more often than it changes.
    private var sourceTime: (value: Double, at: CFTimeInterval) = (0, 0)
    private var isRunning = false

    // Buffering
    private var phaseBuffering = false
    /// The connection dropped. The title plays on from what is already loaded, so by itself
    /// this is not buffering: that starts when the clock stops.
    private var sourceDropped = false
    private var secondsStopped = 0
    private var clockStopped: Bool { secondsStopped >= (sourceDropped ? 1 : 2) }
    private var checkedTime = -1.0
    private var pictureStopped = false
    private var secondsWithoutFrames = 0
    private var reportedBuffering = false
    private var pictureTimer: Timer?

    init() {
        speed = UserDefaults.standard.defaultPlaybackSpeed
        subtitles.clock = { [weak self] in self?.subtitleClock ?? 0 }
        subtitles.onCueShown = { [weak self] text, start, end in self?.cueShown(text, start: start, end: end) }
        subtitles.filterSDH = UserDefaults.standard.subtitleFilterSDH
        guard let engine else { return }
        observe(engine)
        settingsObserver = NotificationCenter.default.addObserver(forName: .playbackEngineSettingsDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyLiveSettings() }
        }
        pictureTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPicture() }
        }
    }

    // MARK: - Engine to player

    private func observe(_ engine: AetherEngine) {
        /// Only the title being played listens: the engine is shared.
        func on<P: Publisher>(_ publisher: P, _ body: @escaping (AetherPlaybackEngine, P.Output) -> Void) where P.Failure == Never {
            publisher.sink { [weak self] value in
                guard let self, SharedAetherEngine.owner === self else { return }
                body(self, value)
            }.store(in: &cancellables)
        }
        on(engine.$state) { $0.stateChanged($1) }
        on(engine.clock.$currentTime) { $0.positionChanged($1) }
        on(engine.clock.$sourceTime) { me, time in
            me.sourceTime = (time, CACurrentMediaTime())
            me.subtitles.refresh()
        }
        on(engine.$duration.removeDuplicates()) { me, seconds in
            if me.isLoaded, seconds > 0 { me.onChange?(.duration(seconds)) }
        }
        on(engine.$playbackPhase) { me, phase in
            switch phase {
            case .rebuffering: me.phaseBuffering = true
            default: me.phaseBuffering = false
            }
            if case .stalled = phase { me.sourceDropped = true } else { me.sourceDropped = false }
            me.reportBuffering()
        }
        on(engine.$hasFirstFrameReadyForDisplay.removeDuplicates()) { me, ready in
            me.applyDynamicRange()
            // Published before the property changes, so read it on the next turn.
            if ready { DispatchQueue.main.async { me.reportPlaying() } }
        }
        on(engine.$videoRoute.removeDuplicates().receive(on: RunLoop.main)) { me, _ in me.applyDynamicRange() }
        // The engine's own reconnects are used up: the player moves to another source.
        on(engine.liveSourceReset) { me, _ in if me.isLive { me.fail("live source lost") } }
        on(engine.$subtitleCues) { $0.subtitles.setCues($1) }
        on(engine.$fontAttachments.removeDuplicates()) { $0.subtitles.setFonts($1) }
        // The header of a styled subtitle file arrives once the file has been read.
        on(engine.$sidecarASSHeader.removeDuplicates().receive(on: RunLoop.main)) { me, _ in me.beginSubtitleTrack() }
        on(engine.$sourceVideoWidth.combineLatest(engine.$sourceVideoHeight).receive(on: RunLoop.main)) { me, size in
            let shape = me.engine?.sourceVideoPixelAspectRatio ?? 1
            me.subtitles.videoSize = CGSize(width: Double(size.0) * (shape > 0 ? shape : 1), height: Double(size.1))
        }
        on(Publishers.CombineLatest4(engine.$audioTracks, engine.$subtitleTracks, engine.$activeAudioTrackIndex, engine.$activeSubtitleTrackIndex)
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)) { me, _ in
            if me.isLoaded { me.onChange?(.tracks) }
        }
    }

    private func stateChanged(_ state: PlaybackState) {
        isRunning = state == .playing
        subtitles.isPlaying = isRunning
        guard isLoaded else { return }
        switch state {
        case .playing: onChange?(.paused(false))
        case .paused:
            if !isLive || wantsPause { onChange?(.paused(true)) } else { liveRanDry() }
        case .ended: end(.fileEnded)
        case .error(let message): fail(message)
        default: break
        }
    }

    /// The engine reopens the file for an audio track or delay change; its clock reads 0 meanwhile.
    private var isSettled: Bool { engine?.state == .playing || engine?.state == .paused }

    private func positionChanged(_ time: Double) {
        // During a seek the engine still reports where it was.
        // A live channel whose picture froze makes no progress, whatever the clock says.
        guard isLoaded, isSettled, !(isLive && pictureStopped), seekTarget == nil, seekTask == nil, abs(time - lastPosition) >= 0.24 else { return }
        lastPosition = time
        onChange?(.position(time))
    }

    /// The picture is up after a load or a seek.
    private func reportPlaying() {
        guard isLoaded, engine?.hasFirstFrameReadyForDisplay == true, seekTask == nil else { return }
        onEvent?(.playbackRestart)
        if engine?.state == .paused, !isLive || wantsPause { onChange?(.paused(true)) }
    }

    /// A live channel whose source is gone plays to the end of what it holds and then reads as
    /// paused. The engine has been reconnecting since before that; it gets a few seconds more.
    private func liveRanDry() {
        let generation = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in
            guard let self, generation == self.generation, self.isLoaded, !self.wantsPause, self.engine?.state == .paused else { return }
            self.fail("live source lost")
        }
    }

    private func end(_ event: PlaybackEngineEvent) {
        guard !reportedEnd else { return }
        reportedEnd = true
        onEvent?(event)
    }

    private func fail(_ message: String) {
        guard !reportedEnd else { return }
        let info = engine?.errorInfo
        lastFailure = Self.failure(info, message: Self.withoutToken(info?.message ?? message))
        AppLogger.shared.error("[Player] AetherEngine failed", data: [
            "error": Self.withoutToken(info?.message ?? message), "kind": info?.kind.rawValue ?? "",
        ])
        end(.fileError)
    }

    /// Without Plex tokens and Live TV logins.
    private static func withoutToken(_ text: String) -> String {
        EngineLog.redacted(text).replacingOccurrences(of: #"X-Plex-Token=[^&\s"]+"#, with: "X-Plex-Token=…", options: .regularExpression)
    }

    private func reportBuffering() {
        let buffering = isLoaded && (phaseBuffering || pictureStopped || clockStopped)
        guard buffering != reportedBuffering else { return }
        reportedBuffering = buffering
        onChange?(.buffering(buffering))
    }

    /// A source that stops delivering can leave the clock running over a frozen picture. No
    /// frames for four seconds counts as buffering, so the player's own recovery starts.
    private func checkPicture() {
        if let engine, SharedAetherEngine.owner === self, isLoaded, isRunning, seekTask == nil {
            let time = engine.clock.currentTime
            secondsStopped = abs(time - checkedTime) < 0.1 ? secondsStopped + 1 : 0
            checkedTime = time
        } else {
            secondsStopped = 0
            checkedTime = -1
        }
        guard let engine, SharedAetherEngine.owner === self, isLoaded, isRunning, seekTask == nil,
              engine.sourceVideoWidth > 0, let fps = engine.liveTelemetry?.observedFps else {
            secondsWithoutFrames = 0
            pictureStopped = false
            reportBuffering()
            return
        }
        secondsWithoutFrames = fps < 0.5 ? secondsWithoutFrames + 1 : 0
        pictureStopped = secondsWithoutFrames >= 4
        reportBuffering()
    }

    // MARK: - View

    func makeVideoView() -> PlayerVideoHostView {
        let view = AetherVideoHostView(engine: self, subtitles: subtitles)
        if let engine { engine.bind(view: view.picture) }
        videoView = view
        return view
    }

    fileprivate func viewEnteredWindow() { isInitialized = engine != nil }

    fileprivate func applyDynamicRange() {
        guard #available(macOS 26, *), let picture = (videoView as? AetherVideoHostView)?.picture else { return }
        // Only the layer that shows the video honours this, and the engine replaces it between routes.
        let range: CALayer.DynamicRange = UserDefaults.standard.hdrEnabled ? .high : .standard
        picture.layer?.sublayers?.forEach { if $0.preferredDynamicRange != range { $0.preferredDynamicRange = range } }
    }

    /// Without this the picture can't be held to SDR (see `applyDynamicRange`).
    nonisolated static var canTurnOffHDR: Bool {
        if #available(macOS 26, *) { return true } else { return false }
    }

    // MARK: - Loading

    func loadFile(_ url: String, headers: [String: String]?, verifyTLS: Bool, startAt: Double?, logLabel: String?) {
        load(url, headers: headers, verifyTLS: verifyTLS, startAt: startAt, logLabel: logLabel, live: false)
    }

    func loadLive(_ url: String, logLabel: String) {
        load(url, headers: nil, verifyTLS: true, startAt: nil, logLabel: logLabel, live: true)
    }

    func seekToLive() -> Bool {
        guard let engine, isLive, isLoaded, !reportedEnd, engine.seekableLiveRange != nil else { return false }
        wantsPause = false
        Task { [weak self] in
            await engine.seekToLiveEdge()
            guard let self, SharedAetherEngine.owner === self, self.isLive, !self.wantsPause else { return }
            engine.play()
        }
        return true
    }

    private func load(_ url: String, headers: [String: String]?, verifyTLS: Bool, startAt: Double?, logLabel: String?, live: Bool, audioTrack: Int? = nil) {
        guard let engine, !isShutDown else { return }
        loadTask?.cancel()
        seekTask?.cancel()
        seekTask = nil
        seekTarget = nil
        generation += 1
        let generation = generation
        isLoaded = false
        reportedEnd = false
        lastFailure = nil
        isLive = live
        loadedURL = nil
        wantsPause = false
        // Skipping before the picture is up counts from here.
        lastPosition = startAt ?? -1
        phaseBuffering = false
        sourceDropped = false
        secondsStopped = 0
        checkedTime = -1
        pictureStopped = false
        secondsWithoutFrames = 0
        reportedBuffering = false
        lastAudioTracks = []
        probedDuration = 0
        externalSubtitles = [:]
        selectedSubtitle = nil
        subtitleAfterLoad = nil
        subtitles.delay = 0
        subtitles.beginTrack(header: nil)
        SharedAetherEngine.owner = self

        var headers = headers ?? [:]
        let address = Self.takeToken(from: url, into: &headers)
        guard let source = address.contains("://") ? URL(string: address) : URL(fileURLWithPath: address) else {
            onEvent?(.fileError)
            return
        }
        if !verifyTLS { AetherTrust.allow(source.host) }
        currentSource = (source, headers)
        currentLoadOptions = MPVPlayerController.loadOptions(url: url, headers: headers, verifyTLS: verifyTLS)

        print("📺 [Aether] Loading: \(logLabel ?? source.host ?? source.lastPathComponent)")
        onEvent?(.fileStarted)
        openDolbyVisionFile(source)
        DualLayerNote.reset()
        var options = makeOptions(headers: headers)
        if live {
            options.isLive = true
            // Pausing keeps the place for this long; "Go to live" jumps over it.
            options.dvrWindowSeconds = Self.liveWindow
        }
        self.options = options
        loadTask = Task { [weak self] in
            do {
                let probe = try await engine.load(url: source, startPosition: startAt.flatMap { $0 > 1 ? $0 : nil }, options: options, audioSourceStreamIndex: audioTrack.map(Int32.init))
                guard let self, generation == self.generation, !Task.isCancelled else { return }
                self.probedDuration = probe?.durationSeconds ?? 0
                self.finishLoading(url)
            } catch {
                guard let self, generation == self.generation, !(error is CancellationError) else { return }
                self.fail(error.localizedDescription)
            }
        }
    }

    /// Plex's token goes in the header where that is enough (plain files), which keeps it out of
    /// the engine's log. A Plex stream needs it in the address: its parts are fetched by address.
    private static func takeToken(from url: String, into headers: inout [String: String]) -> String {
        guard url.contains("/library/parts/"), var parts = URLComponents(string: url),
              let token = parts.queryItems?.first(where: { $0.name == "X-Plex-Token" })?.value else { return url }
        headers["X-Plex-Token"] = token
        let rest = parts.queryItems?.filter { $0.name != "X-Plex-Token" } ?? []
        parts.queryItems = rest.isEmpty ? nil : rest
        return parts.string ?? url
    }

    private func makeOptions(headers: [String: String]) -> LoadOptions {
        let defaults = UserDefaults.standard
        var options = LoadOptions()
        options.httpHeaders = headers
        options.preserveASSMarkup = true
        options.preferredDecodePath = defaults.hardwareDecoding ? .automatic : .software
        // Changing the audio track later costs a reload, so the preferred language is picked here.
        let language = defaults.preferredAudioLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        if !language.isEmpty, language.lowercased() != PlaybackLanguagePreference.original {
            options.preferredAudioLanguages = [language]
        }
        options.audioShaping = Self.audioShaping
        AetherOptions.apply(defaults, to: &options)
        AetherOptions.apply(dolbyVisionChoice, to: &options)
        // Macs with an HDR screen show Dolby Vision through the system; Profile 7 asks for this.
        options.panelPresentsDolbyVision = (videoView?.window?.screen ?? .main)?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1 > 1
        return options
    }

    private static let liveWindow: Double = 300

    private static var audioShaping: AudioShaping {
        UserDefaults.standard.raiseQuietAudio ? AudioShaping(loudnessTargetLUFS: -16) : AudioShaping()
    }

    private func finishLoading(_ url: String) {
        guard let engine else { return }
        isLoaded = true
        loadedURL = url
        applyVolume()
        engine.setRate(isLive ? 1 : Float(speed))
        if wantsPause { engine.pause() }
        onChange?(.paused(wantsPause))
        applyDynamicRange()
        if let duration = currentDuration { onChange?(.duration(duration)) }
        onEvent?(.fileLoaded)
        if let subtitle = subtitleAfterLoad { subtitleAfterLoad = nil; setSubtitleTrack(subtitle + 1) }
        reportPlaying()
    }

    /// Settings changed while a title plays.
    private func applyLiveSettings() {
        guard let engine, SharedAetherEngine.owner === self, isLoaded else { return }
        applyDynamicRange()
        if engine.audioShaping != Self.audioShaping { engine.setAudioShaping(Self.audioShaping) }
    }

    func stop() {
        guard let engine, SharedAetherEngine.owner === self else { return }
        loadTask?.cancel()
        generation += 1
        isLoaded = false
        engine.stop()
        end(.fileStopped)
    }

    func shutdown(completion: (() -> Void)?) {
        guard !isShutDown else { completion?(); return }
        isShutDown = true
        isInitialized = false
        onChange = nil
        onEvent = nil
        onSubtitleCueShown = nil
        loadTask?.cancel()
        seekTask?.cancel()
        generation += 1
        isLoaded = false
        cancellables.removeAll()
        pictureTimer?.invalidate()
        if let settingsObserver { NotificationCenter.default.removeObserver(settingsObserver) }
        subtitles.isPlaying = false
        subtitles.close()
        if let engine {
            if SharedAetherEngine.owner === self {
                engine.stop()
                SharedAetherEngine.owner = nil
            }
            if let view = videoView as? AetherVideoHostView { engine.unbind(view: view.picture) }
        }
        completion?()
    }

    // MARK: - Transport

    func play() { wantsPause = false; if isLoaded { engine?.play() } }
    func pause() { wantsPause = true; if isLoaded { engine?.pause() } }
    func togglePlayPause() { isPaused ? play() : pause() }
    var isPaused: Bool { isLoaded ? engine?.state == .paused : wantsPause }

    /// Holding an arrow key asks for many seeks: only the newest one runs after the current.
    func seek(to seconds: Double) {
        guard let engine, isLoaded else { return }
        let target = max(0, seconds)
        seekTarget = target
        lastPosition = target
        onChange?(.position(target))
        guard seekTask == nil else { return }
        let generation = generation
        seekTask = Task { [weak self] in
            while let self, let next = self.seekTarget, generation == self.generation {
                self.seekTarget = nil
                await engine.seek(to: next, exact: true)
            }
            guard let self, generation == self.generation else { return }
            self.seekTask = nil
            self.subtitles.refresh()
            self.reportPlaying()
        }
    }

    func seekRelative(seconds: Double) {
        guard let position = currentTimePosition else { return }
        let target = position + seconds
        seek(to: currentDuration.map { min($0, target) } ?? target)
    }

    var currentTimePosition: Double? {
        guard isLoaded, let engine else { return nil }
        return seekTask == nil && isSettled ? engine.clock.currentTime : max(0, lastPosition)
    }

    var currentDuration: Double? {
        guard let engine, isLoaded else { return nil }
        // The system player can take seconds to report a length over a slow connection.
        let duration = engine.duration > 0 ? engine.duration : probedDuration
        return duration > 0 ? duration : nil
    }
    var bufferedPosition: Double? {
        guard let engine, isLoaded, engine.clock.bufferedPosition > 0 else { return nil }
        // Reported on the file's own clock, which need not start at 0.
        return engine.clock.bufferedPosition - (engine.clock.sourceTime - engine.clock.currentTime)
    }
    var currentPath: String? { loadedURL }
    var allowsBackgroundNetworkLoads: Bool {
        isLoaded && !reportedBuffering && engine?.hasFirstFrameReadyForDisplay == true
    }

    /// The engine plays at up to 100%: "Raise quiet audio" replaces boosting.
    func setVolume(_ volume: Double) {
        self.volume = min(100, max(0, volume))
        applyVolume()
        onChange?(.volume(self.volume))
    }

    func setMute(_ muted: Bool) {
        isMuted = muted
        applyVolume()
        onChange?(.muted(muted))
    }

    private func applyVolume() {
        guard SharedAetherEngine.owner === self else { return }
        // mpv's volume is cubic; the same slider position should sound the same.
        engine?.volume = isMuted ? 0 : Float(pow(volume / 100, 3))
    }

    func setSpeed(_ speed: Double) {
        self.speed = min(2, max(0.25, speed))
        if isLoaded { engine?.setRate(Float(self.speed)) }
    }

    var currentSpeed: Double? { speed }

    // MARK: - Tracks

    // The engine numbers tracks by their place in the file, from 0. The player treats 0 as
    // "none" (mpv counts from 1), so ids here are one higher.

    private func track(_ info: TrackInfo, type: String, selected: Int?) -> PlayerTrack {
        var track = PlayerTrack()
        track.id = info.id + 1
        track.srcId = info.id
        track.type = type
        track.title = Self.ownTitle(info)
        track.lang = info.language.flatMap { $0.isEmpty || $0 == "und" ? nil : $0 }
        track.selected = info.id == selected
        track.external = info.isExternal
        track.isDefault = info.isDefault
        track.forced = info.isForced
        track.hearingImpaired = info.isHearingImpaired
        track.codec = info.codec.isEmpty ? nil : info.codec
        track.channels = info.channels > 0 ? info.channels : nil
        track.objects = info.isAtmos ? "Dolby Atmos" : info.isDTSX ? "DTS:X" : nil
        track.isCommentary = info.isCommentary
        track.isAudioDescription = info.isVisualImpaired
        track.externalFilename = externalSubtitles[info.id]
        return track
    }

    /// The name in the file. The engine makes one up ("Track 2 (ass)", "ENG (pgssub)") when there is none.
    private static func ownTitle(_ info: TrackInfo) -> String? {
        let name = info.name.trimmingCharacters(in: .whitespaces)
        return name.isEmpty || name.range(of: #"^(Track \d+|[A-Z]{2,3})( \(\w+\))?$"#, options: .regularExpression) != nil ? nil : name
    }

    func getAudioTracks() -> [PlayerTrack] {
        guard let engine, isLoaded else { return [] }
        // AVPlayer's list for an HLS stream can empty while it plays; the tracks are still there.
        if !engine.audioTracks.isEmpty { lastAudioTracks = engine.audioTracks }
        return lastAudioTracks.enumerated().map { index, info in
            var track = track(info, type: "audio", selected: activeAudioTrack)
            // Streams converted by Plex number their tracks from 400,000.
            if track.title == nil, track.lang == nil { track.title = String(localized: "Track \(index + 1)") }
            return track
        }
    }

    func getSubtitleTracks() -> [PlayerTrack] {
        guard let engine, isLoaded else { return [] }
        // A stream converted by Plex carries no subtitles; what the system lists for it (empty
        // captions, automatic transcription) shows nothing.
        let isPlexStream = loadedURL?.contains("/transcode/universal/") == true
        return engine.subtitleTracks.filter { !isPlexStream || $0.isExternal }.map { track($0, type: "sub", selected: selectedSubtitle) }
    }

    private var activeAudioTrack: Int? {
        engine?.activeAudioTrackIndex ?? (lastAudioTracks.count == 1 ? lastAudioTracks[0].id : nil)
    }

    func getCurrentAudioTrack() -> Int? { isLoaded ? activeAudioTrack.map { $0 + 1 } : nil }
    func getCurrentSubtitleTrack() -> Int? { selectedSubtitle.map { $0 + 1 } }

    func setAudioTrack(_ trackId: Int) {
        guard let engine, isLoaded, engine.activeAudioTrackIndex != trackId - 1 else { return }
        if isLive, let url = loadedURL {
            // The engine can't change the sound of a channel it is reading: it is opened again.
            let subtitle = selectedSubtitle, paused = wantsPause
            load(url, headers: nil, verifyTLS: true, startAt: nil, logLabel: "live, audio track \(trackId)", live: true, audioTrack: trackId - 1)
            subtitleAfterLoad = subtitle
            wantsPause = paused
            return
        }
        engine.selectAudioTrack(index: trackId - 1)
    }

    func setSubtitleTrack(_ trackId: Int) {
        guard let engine, isLoaded, trackId > 0 else { return disableSubtitles() }
        guard selectedSubtitle != trackId - 1 else { return }
        selectedSubtitle = trackId - 1
        beginSubtitleTrack()
        engine.selectSubtitleTrack(index: trackId - 1)
    }

    func disableSubtitles() {
        guard isLoaded, selectedSubtitle != nil else { return }
        selectedSubtitle = nil
        engine?.clearSubtitle()
        beginSubtitleTrack()
    }

    /// Tells the overlay which script header the coming cues belong to.
    private func beginSubtitleTrack() {
        guard let engine, let selected = selectedSubtitle,
              let info = engine.subtitleTracks.first(where: { $0.id == selected }) else {
            subtitles.beginTrack(header: nil)
            return
        }
        subtitles.beginTrack(header: info.isExternal ? engine.sidecarASSHeader : info.assHeader)
        subtitles.setCues(engine.subtitleCues)
    }

    func addExternalSubtitleFile(path: String, title: String?, language: String?, select: Bool) {
        guard let engine, isLoaded else { return }
        let info = engine.addExternalSubtitleTrack(ExternalSubtitleTrack(url: URL(fileURLWithPath: path), name: title, language: language))
        externalSubtitles[info.id] = path
        if select { setSubtitleTrack(info.id + 1) }
    }

    func clearExternalSubtitleTracks() {
        guard let engine, isLoaded else { return }
        if let selected = selectedSubtitle, externalSubtitles[selected] != nil { disableSubtitles() }
        externalSubtitles.keys.forEach { engine.removeExternalSubtitleTrack(id: $0) }
        externalSubtitles = [:]
    }

    // MARK: - Subtitles

    /// Source time carried on from the engine's last report (about ten a second).
    private var subtitleClock: Double {
        guard isRunning, seekTask == nil, !reportedBuffering else { return sourceTime.value }
        return sourceTime.value + min(0.25, CACurrentMediaTime() - sourceTime.at) * speed
    }

    private func cueShown(_ text: String, start: Double, end: Double) {
        guard let onSubtitleCueShown, let engine else { return }
        // Playback starts at 0 even when the file's own clock doesn't.
        let shift = engine.clock.sourceTime - engine.clock.currentTime
        onSubtitleCueShown(ShownSubtitleCue(
            text: text, start: start - shift, end: end - shift, playbackTime: engine.clock.currentTime, subDelay: subtitles.delay
        ))
    }

    private var appearance = SubtitleAppearance.fromDefaults()

    func applySubtitleAppearance(_ appearance: SubtitleAppearance) {
        self.appearance = appearance
        subtitles.setAppearance(appearance)
    }

    func changeSubtitleStyle(_ change: SubtitleStyleChange) {
        switch change {
        case .fontSize(let size): appearance.fontSize = size
        case .font(let family): appearance.fontName = family
        case .bold(let bold): appearance.bold = bold
        case .textColor(let hex): appearance.textColor = hex
        case .borderSize(let size): appearance.borderSize = size
        case .borderColor(let hex): appearance.borderColor = hex
        case .background(let color, let opacity): appearance.backgroundColor = color; appearance.backgroundOpacity = opacity
        case .position(let position): appearance.position = position
        }
        subtitles.setAppearance(appearance)
    }

    func setSubtitleFilterSDH(_ enabled: Bool) { subtitles.filterSDH = enabled }
    func setSubtitleDelay(_ seconds: Double) { subtitles.delay = seconds }
    func raiseSubtitles(above points: CGFloat) { subtitles.raise = points }
    var canDelayAudio: Bool { engine?.videoRoute != .remoteBypass }

    /// The engine allows two seconds either way.
    func setAudioDelay(_ seconds: Double) {
        guard let engine, isLoaded, engine.audioDelaySeconds != seconds else { return }
        engine.setAudioDelay(seconds)
    }

    // MARK: - Picture

    func applyAspect(_ mode: PlayerAspectMode, zoomFactor: Double) {
        switch mode {
        case .fit, .zoom: engine?.videoGravity = .resizeAspect
        case .fill: engine?.videoGravity = .resizeAspectFill
        case .stretch: engine?.videoGravity = .resize
        }
        subtitles.zoom = mode == .zoom ? zoomFactor : 1
        subtitles.aspect = mode
        (videoView as? AetherVideoHostView)?.zoom = mode == .zoom ? zoomFactor : 1
    }

    // MARK: - Stills (seek-bar pictures and X-Ray)

    /// The engine while it plays `url`.
    private func enginePlaying(_ url: String) -> AetherEngine? {
        guard let engine, SharedAetherEngine.owner === self, isLoaded, loadedURL == url else { return nil }
        return engine
    }

    /// Where `url` is read from, for a reader of our own.
    func source(of url: String) -> (url: URL, headers: [String: String], duration: Double)? {
        guard enginePlaying(url) != nil, let currentSource else { return nil }
        return (currentSource.url, currentSource.headers, currentDuration ?? 0)
    }

    /// A second reader of the file, the engine's. The caller shuts it down.
    func makeFrameExtractor(for url: String) -> FrameExtractor? {
        // A stream the server makes while it plays: reading it twice would disturb the conversion.
        guard let engine = enginePlaying(url), engine.videoRoute != .remoteBypass else { return nil }
        return engine.makeFrameExtractor()
    }

    /// A picture from what the player already holds, without another connection.
    func cachedStill(at seconds: Double, of url: String, maxWidth: Int) async -> CGImage? {
        guard let engine = enginePlaying(url), engine.supportsCacheBackedStills else { return nil }
        let source = engine.scrubPreviewSourceGeneration
        let image = await engine.scrubThumbnail(atSeconds: seconds, maxWidth: maxWidth)
        return engine.scrubPreviewSourceGeneration == source ? image : nil
    }

    func releaseStillDecoders() async {
        if SharedAetherEngine.owner === self { await engine?.releaseScrubPreviewDecoders() }
    }

    // MARK: - Chapters

    func getChapters() -> [PlayerChapter] {
        guard let engine, isLoaded else { return [] }
        return engine.mediaChapters.enumerated().map {
            PlayerChapter(index: $0.offset, title: $0.element.name.isEmpty ? nil : $0.element.name, time: $0.element.startSeconds)
        }
    }

    func getCurrentChapter() -> Int? {
        guard let position = currentTimePosition else { return nil }
        return getChapters().last { $0.time <= position + 0.05 }?.index
    }

    func seekToChapter(_ index: Int) {
        let chapters = getChapters()
        if chapters.indices.contains(index) { seek(to: chapters[index].time) }
    }

    /// Back to the start of this chapter, or to the one before within its first five seconds.
    func previousChapter() {
        guard let current = getCurrentChapter(), let position = currentTimePosition else { return }
        let start = getChapters()[current].time
        seekToChapter(position - start > 5 ? current : max(0, current - 1))
    }

    func nextChapter() { seekToChapter((getCurrentChapter() ?? -1) + 1) }

    // MARK: - Stats

    func fetchPerformanceStats(_ completion: @escaping (PerformanceStats) -> Void) {
        var stats = PerformanceStats()
        stats.appMemoryBytes = MPVPlayerController.appMemoryUsage()
        defer { completion(stats) }
        guard let engine, isLoaded else { return }

        let format = engine.sourceVideoStreamFormat
        stats.videoCodec = [PlaybackFormat.codec(engine.sourceVideoCodecName), format?.profile].compactMap { $0 }.joined(separator: " ")
        if engine.sourceVideoWidth > 0 {
            stats.videoWidth = Int(engine.sourceVideoWidth)
            stats.videoHeight = Int(engine.sourceVideoHeight)
        }
        stats.videoFps = engine.sourceVideoFrameRate
        stats.hwdecCurrent = engine.activeVideoDecoder ?? "\(engine.videoRoute)"
        stats.pixelFormat = format?.pixelFormat
        stats.colorMatrix = format?.matrix
        stats.videoParamsPrimaries = format?.colorPrimaries
        stats.videoParamsGamma = format?.transfer
        if let track = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex }) {
            stats.audioCodec = [PlaybackFormat.codec(track.codec), track.isAtmos ? "Atmos" : track.isDTSX ? "DTS:X" : nil].compactMap { $0 }.joined(separator: " ")
            if track.channels > 0 { stats.audioChannels = track.channels }
            if track.sampleRate > 0 { stats.audioSampleRate = track.sampleRate }
            if track.bitrate > 0 { stats.audioBitrate = Double(track.bitrate) }
        }
        if engine.sourceVideoBitrate > 0 { stats.videoBitrate = Double(engine.sourceVideoBitrate) }
        if let refresh = videoView?.window?.screen?.maximumFramesPerSecond { stats.displayFps = Double(refresh) }
        if let live = engine.liveTelemetry {
            if let rate = live.averageBitrateMbps ?? live.instantBitrateMbps, rate > 0 { stats.videoBitrate = rate * 1_000_000 }
            stats.frameDropCount = live.droppedFrameCount
            stats.estimatedVfFps = live.observedFps
            stats.demuxerCacheDuration = live.forwardBufferSeconds
            stats.cacheSpeed = live.networkThroughputMbps.map { $0 * 1_000_000 / 8 }
            stats.avsync = live.avSyncGapMs.map { $0 / 1000 }
            stats.cacheUsed = live.cachedBytes.map(Int.init)
        }
    }

    #if FLIXOR_PLAYER_TEST
    var debugSummary: String {
        guard let engine else { return "no engine" }
        return "behind=\(String(format: "%.1f", engine.behindLiveSeconds)) route=\(engine.videoRoute) shown=\(engine.dynamicRangeState) audio=\(engine.audioDelivery) shaping=\(engine.audioShapingState) p7=\(String(describing: engine.dolbyVisionConversion)) fold=\(String(describing: engine.dolbyVisionFoldState)) \(subtitles.debugSummary)"
    }
    #endif
}

// MARK: - View

/// The engine's picture with the subtitles over it.
@MainActor
private final class AetherVideoHostView: PlayerVideoHostView {
    let picture = AetherPlayerView(frame: .zero)
    private let subtitles: SubtitleOverlayView
    /// Enlarges the picture from its centre.
    var zoom: Double = 1 { didSet { needsLayout = true } }

    init(engine: AetherPlaybackEngine, subtitles: SubtitleOverlayView) {
        self.subtitles = subtitles
        super.init(frame: .zero)
        self.engine = engine
        wantsLayer = true
        layer?.backgroundColor = .black
        layer?.masksToBounds = true
        autoresizingMask = [.width, .height]
        addSubview(picture)
        addSubview(subtitles)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        subtitles.frame = bounds
        picture.frame = bounds.insetBy(dx: bounds.width * (1 - zoom) / 2, dy: bounds.height * (1 - zoom) / 2)
        (engine as? AetherPlaybackEngine)?.applyDynamicRange()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { (engine as? AetherPlaybackEngine)?.viewEnteredWindow() }
    }

    override func adoptWindow(scale: CGFloat) { needsLayout = true }

    override func stopRendering() {
        engine?.shutdown()
        engine = nil
    }
}
