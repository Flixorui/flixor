//
//  StageAetherEngine.swift
//  FlixorTV
//
//  The third playback engine: AetherEngine (FFmpeg reads the file,
//  VideoToolbox decodes, AVPlayer presents), through the FlixorAether
//  framework (apps/tvos/Packages/FlixorAether). The system then owns audio and
//  the display: Dolby Atmos passes through and the TV switches to HDR10 or
//  Dolby Vision, which mpv's audio output and tone mapping cannot do here.
//
//  The engine draws no subtitles of its own: it publishes the cues and this
//  file draws them (text in the viewer's subtitle style, image subtitles where
//  the disc placed them), which also gives subtitle delay and Sync by Line.
//
//  Plex items play the original file directly (the part on the connection the
//  app uses, the token as a request header) while Prefer Direct Play is on;
//  when that fails, or it is off, Plex's HLS stream (DirectStream, else
//  Transcode) plays instead.
//

import AVFoundation
import FlixorKit
import AVKit
import Combine
import FlixorAether
import MediaPlayer
import SwiftUI

/// The app's one AetherEngine (the engine is made to be created once and reused for every title).
@MainActor
enum StageAetherShared {
    private static var instance: AetherEngine?
    private static var failed = false
    /// The adapter whose title the engine is playing; only it may stop the engine.
    static weak var owner: StageAetherEngine?

    static func engine() -> AetherEngine? {
        if let instance { return instance }
        guard !failed else { return nil }
        // The engine explains each Profile 7 routing decision in one line; the player's info shows it.
        EngineLog.handler = { line in
            if StageAetherDualLayerNote.record(line) { print("[Player] aether: \(line)") }
            #if DEBUG
            print("[Aether] \(line)")
            #endif
        }
        do {
            let engine = try AetherEngine()
            // No AVPlayerViewController: the engine activates the audio session itself,
            // after the TV's mode switch and right before play() (AE#1110).
            engine.nativeAudioSessionActivationEnabled = true
            // The engine owns the system Now Playing card and the remote commands on every
            // route (StageNowPlayingCenter hands it the identity); read at host creation.
            engine.ownsVideoNowPlayingSession = true
            engine.ownsVideoNowPlayingCommands = true
            engine.ownsSoftwareNowPlaying = true
            engine.ownsAudioNowPlaying = true
            engine.nowPlayingCommandInterceptor = { command in
                print("[Player] now playing remote command: \(command) (engine)")
                return false
            }
            print("[Player] aether components: \(AetherEngine.OptionalComponent.allCases.filter(\.isBuiltIn).map(\.traitName).joined(separator: ","))")
            instance = engine
            return engine
        } catch {
            failed = true
            AppLogger.shared.error("[Player] AetherEngine could not start", data: ["error": error.localizedDescription])
            return nil
        }
    }
}

@MainActor
final class StageAetherEngine: StagePlaybackEngine {
    let backend = PlayerBackend.aether
    var onEvent: ((StageEngineEvent) -> Void)?
    /// The session reports Plex progress and the timeline (as for mpv).
    let reportsPlexProgress = false

    /// On AVPlayer's own HLS route (a Plex transcode can end up there) AVPlayer draws
    /// subtitles and ignores the audio delay, so those controls are hidden then.
    var capabilities: StageEngineCapabilities {
        let overlay = engine?.videoRoute != .remoteBypass
        return StageEngineCapabilities(
            subtitleDelay: overlay, audioDelay: overlay, subtitleStyling: overlay, chapters: true,
            quality: plexKey != nil, externalSubtitleTracks: true, aspect: true, liveSubtitleText: overlay,
            pictureInPicture: engine?.nativePlayerLayer != nil
        )
    }

    let subtitles = StageAetherSubtitleModel()
    private let engine: AetherEngine?
    /// The engine itself, for Picture in Picture (StagePlayerPiP.swift).
    var aetherCore: AetherEngine? { engine }
    private var cancellables: Set<AnyCancellable> = []
    private var loadTask: Task<Void, Never>?
    private var generation = 0
    private var didLoad = false
    private var reportedFailure = false
    private var externalTrackIDs: [Int] = []
    private var rate: Float = 1
    private var lastShownCueID: Int?
    private var phaseBuffering = false
    /// The connection dropped. The title plays on from what is already loaded, so by itself
    /// this is not buffering: that starts when the clock stops.
    private var sourceDropped = false
    private var wantsPause = false
    private var secondsStopped = 0
    private var checkedTime = -1.0
    private var clockStopped: Bool { secondsStopped >= (sourceDropped ? 1 : 2) }
    private var pictureStalled = false
    private var reportedBuffering = false
    private var framelessSeconds = 0
    private var stallTimer: Timer?
    /// A Plex DirectStream / Transcode session to stop when playback ends.
    private var plexSession: (baseUrl: String, token: String, id: String)?

    private struct Source {
        let url: URL
        let headers: [String: String]
        let plexKey: String?
        let isPlexDirect: Bool
    }

    init() {
        engine = StageAetherShared.engine()
        StageAudioSession.prepareForSystemAudio()
        guard let engine else { return }
        bind(engine)
    }

    private func bind(_ engine: AetherEngine) {
        engine.$state
            .sink { [weak self] state in self?.stateChanged(state) }
            .store(in: &cancellables)
        engine.clock.$currentTime
            .sink { [weak self] time in
                guard let self, self.didLoad else { return }
                self.onEvent?(.time(time))
                #if DEBUG
                self.simulateMidPlaybackFailure(at: time)
                #endif
            }
            .store(in: &cancellables)
        engine.clock.$sourceTime
            .sink { [weak self] time in
                guard let self else { return }
                self.subtitles.sourceTime = time
                self.subtitles.refresh()
                self.reportShownCue()
            }
            .store(in: &cancellables)
        engine.clock.$bufferedPosition
            .sink { [weak self] position in
                guard let self, self.didLoad, let engine = self.engine else { return }
                self.onEvent?(.buffered(max(0, position - engine.clock.currentTime)))
            }
            .store(in: &cancellables)
        engine.$duration
            .removeDuplicates()
            .sink { [weak self] total in
                guard let self, self.didLoad, total > 0 else { return }
                self.onEvent?(.duration(total))
            }
            .store(in: &cancellables)
        engine.$playbackPhase
            .sink { [weak self] phase in
                guard let self else { return }
                if case .rebuffering = phase { self.phaseBuffering = true } else { self.phaseBuffering = false }
                if case .stalled = phase { self.sourceDropped = true } else { self.sourceDropped = false }
                self.reportBuffering()
            }
            .store(in: &cancellables)
        Publishers.CombineLatest4(engine.$audioTracks, engine.$subtitleTracks, engine.$activeAudioTrackIndex, engine.$activeSubtitleTrackIndex)
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.didLoad else { return }
                self.onEvent?(.tracksChanged)
            }
            .store(in: &cancellables)
        engine.$mediaChapters
            .sink { [weak self] _ in
                guard let self, self.didLoad else { return }
                self.onEvent?(.chaptersChanged)
            }
            .store(in: &cancellables)
        engine.$subtitleCues
            .sink { [weak self] cues in
                guard let self else { return }
                self.subtitles.cues = cues
                self.subtitles.refresh()
            }
            .store(in: &cancellables)
        engine.$sourceVideoWidth.combineLatest(engine.$sourceVideoHeight)
            .sink { [weak self] width, height in
                guard let self else { return }
                let ratio = self.engine?.sourceVideoPixelAspectRatio ?? 1
                self.subtitles.videoSize = CGSize(width: Double(width) * (ratio > 0 ? ratio : 1), height: Double(height))
            }
            .store(in: &cancellables)
        Publishers.CombineLatest3(engine.$videoRoute, engine.$audioDelivery, engine.$videoFormat)
            .dropFirst()
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self, self.didLoad else { return }
                print("[Player] aether session changed: \(self.sessionSummary)")
            }
            .store(in: &cancellables)
        stallTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPictureFlow() }
        }
    }

    private func reportBuffering() {
        let buffering = phaseBuffering || pictureStalled || clockStopped
        guard buffering != reportedBuffering else { return }
        reportedBuffering = buffering
        onEvent?(.buffering(buffering))
    }

    /// A source that stops delivering mid-file can leave the engine's software path
    /// running its clock over a frozen picture without reporting a stall (seen with a
    /// server that drops every connection). No frames for 4 s while playing counts as
    /// buffering, so the session's stall watchdog can move to another source.
    private func checkPictureFlow() {
        defer { checkDirectPlayStall() }
        checkClock()
        guard let engine, didLoad, engine.state == .playing, engine.sourceVideoWidth > 0,
              let fps = engine.liveTelemetry?.observedFps else {
            framelessSeconds = 0
            if pictureStalled { pictureStalled = false; reportBuffering() }
            return
        }
        framelessSeconds = fps < 0.5 ? framelessSeconds + 1 : 0
        let stalled = framelessSeconds >= 4
        guard stalled != pictureStalled else { return }
        pictureStalled = stalled
        AppLogger.shared.info("[Player] AetherEngine picture \(stalled ? "stopped" : "flowing again")")
        reportBuffering()
    }

    /// The clock standing still while the title should be playing is buffering, whatever the engine calls it.
    private func checkClock() {
        if let engine, didLoad, engine.state == .playing || (sourceDropped && !wantsPause) {
            let time = engine.clock.currentTime
            secondsStopped = abs(time - checkedTime) < 0.1 ? secondsStopped + 1 : 0
            checkedTime = time
        } else {
            secondsStopped = 0
            checkedTime = -1
        }
        reportBuffering()
    }

    private func stateChanged(_ state: PlaybackState) {
        switch state {
        case .playing: if didLoad { onEvent?(.paused(false)) }
        case .paused: if didLoad { onEvent?(.paused(true)) }
        case .ended: if didLoad { onEvent?(.ended) }
        case .error(let message):
            // A failure during load() is reported by the load (it also throws).
            guard didLoad, !reportedFailure else { return }
            reportedFailure = true
            onEvent?(.failed(Self.failureText(message, kind: engine?.errorInfo?.kind.rawValue)))
        default: break
        }
    }

    func makeView(aspect: PlayerAspectMode) -> AnyView {
        guard let engine else { return AnyView(Color.black) }
        subtitles.aspect = aspect
        return AnyView(StageAetherSurface(engine: engine, subtitles: subtitles))
    }

    // MARK: Loading

    // MARK: Plex playback mode and quality

    /// How a Plex title reaches the engine: the original file, or a Plex HLS session.
    enum PlexMode: String {
        case direct, directstream, transcode

        var label: String {
            switch self {
            case .direct: return "Direct Play"
            case .directstream: return "Direct Stream by Plex"
            case .transcode: return "Transcoded by Plex"
            }
        }
    }

    private var plexKey: String?
    private var plexWidth: Int?
    private var quality: PlaybackQuality = .original
    private(set) var plexMode: PlexMode?
    /// Why the mode is not what the quality asked for ("the server chose to stream it").
    private var modeReason: String?
    /// Original quality played through Plex's stream (direct play refused, failed or stalled).
    private var forceStream = false
    private var directStallSeconds = 0
    /// Track choices carried over a quality reload (the engine starts a new session).
    private var pendingRestore: TrackRestore?
    private var externalTracks: [Int: ExternalSubtitleTrack] = [:]

    private struct TrackRestore {
        var audioLanguage: String?
        var audioIndex: Int?
        var subtitleLanguage: String?
        var subtitleIndex: Int?
        var subtitlesOff: Bool
        var external: [ExternalSubtitleTrack]
        var activeExternalURL: URL?
        var paused: Bool
        var sameSource: Bool
    }

    /// Settings > Player > Default Quality (TVProfileSettings), as mpv starts with it.
    private static var defaultQuality: PlaybackQuality {
        let index = TVProfileSettings.shared.defaultQuality
        return PlaybackQuality.allCases.indices.contains(index) ? PlaybackQuality.allCases[index] : .original
    }

    // MARK: Loading

    func load(_ url: String, headers: [String: String]) {
        let key = Self.plexRatingKey(url)
        if key != plexKey {
            // A new title starts at the default quality.
            plexKey = key
            plexWidth = nil
            quality = Self.defaultQuality
            forceStream = false
        }
        pendingRestore = nil
        externalTracks = [:]
        // The viewer's Dolby Vision choice for this file, if they made one (Options > Dolby Vision).
        let file = Self.dolbyVisionFileKey(url)
        if file != dolbyVisionFile {
            dolbyVisionFileFacts = nil
            dolbyVisionProbedFile = nil
        }
        dolbyVisionFile = file
        dolbyVisionChoice = StageDolbyVisionOverrides.entry(for: file)?.choice ?? .automatic
        begin(url, headers: headers, start: nil)
    }

    private func begin(_ url: String, headers: [String: String], start: Double?) {
        loadTask?.cancel()
        generation += 1
        let generation = generation
        didLoad = false
        reportedFailure = false
        framelessSeconds = 0
        directStallSeconds = 0
        pictureStalled = false
        sourceDropped = false
        wantsPause = false
        secondsStopped = 0
        checkedTime = -1
        externalTrackIDs = []
        lastShownCueID = nil
        subtitles.reset()
        stopPlexSession()
        plexMode = nil
        modeReason = nil
        StageAetherShared.owner = self
        guard engine != nil else {
            reportedFailure = true
            onEvent?(.failed("AetherEngine could not start on this Apple TV"))
            return
        }
        loadTask = Task { [weak self] in
            await self?.performLoad(url, headers: headers, start: start, generation: generation)
        }
    }

    /// The options the current session was loaded with (Settings > Player > AetherEngine).
    private var activeOptions = LoadOptions()
    /// Options > Dolby Vision: the file the choice belongs to, the choice, and what a look at the file found.
    private var dolbyVisionFile: String?
    private(set) var dolbyVisionChoice: StageDolbyVisionChoice = .automatic
    private var dolbyVisionFileFacts: (hdr10Plus: Bool, layer: DolbyVisionEnhancementLayer?)?
    private var dolbyVisionProbedFile: String?
    private var lastSource: Source?
    private var lastAddress = ""
    private var lastHeaders: [String: String] = [:]

    private func performLoad(_ address: String, headers: [String: String], start: Double?, generation: Int) async {
        lastAddress = address
        lastHeaders = headers
        do {
            #if DEBUG
            // `-stageAetherFailLoad`: the load fails before the first frame (tests the fall back to MPV).
            if ProcessInfo.processInfo.arguments.contains("-stageAetherFailLoad") {
                try? await Task.sleep(nanoseconds: 600_000_000)
                throw NSError(domain: "AetherEngine", code: -1, userInfo: [NSLocalizedDescriptionKey: "Simulated load failure (-stageAetherFailLoad)"])
            }
            #endif
            if let plexKey = Self.plexRatingKey(address) {
                try await loadPlex(plexKey, start: start, generation: generation)
            } else {
                guard let url = URL(string: address), url.scheme != nil else {
                    throw NSError(domain: "AetherEngine", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid address"])
                }
                try await self.start(Source(url: url, headers: headers, plexKey: nil, isPlexDirect: false), at: start, generation: generation)
            }
        } catch is CancellationError {
            return
        } catch {
            guard generation == self.generation else { return }
            fail(error)
        }
    }

    /// Original quality with Prefer Direct Play: the server is asked first (a remote
    /// connection over its bitrate limit is refused direct play and gets a stream);
    /// a file that then fails to open falls back to Plex's stream. Any other quality
    /// is a Plex transcode at that resolution and bitrate.
    private func loadPlex(_ ratingKey: String, start: Double?, generation: Int) async throws {
        let connection = try await StagePlexPlayback.resolveConnection(for: ratingKey, errorDomain: "AetherEngine")
        let manager = PlexStreamingManager(baseUrl: connection.baseUrl, token: connection.token, mediaIndex: connection.mediaIndex)
        let part = try? await manager.directPlayPart(ratingKey: ratingKey)
        if let width = part?.width { plexWidth = width }
        guard generation == self.generation else { return }

        if quality == .original, UserDefaults.standard.preferDirectPlay, !forceStream, let part {
            let decision = try await manager.getStreamingDecision(
                ratingKey: ratingKey,
                options: PlexStreamingManager.StreamingOptions(
                    streamingProtocol: "hls", directPlay: true, directStream: UserDefaults.standard.allowDirectStream,
                    wideDirectPlayProfile: true
                )
            )
            guard generation == self.generation else { return }
            print("[Player] aether: Plex decision directPlay=\(decision.canDirectPlay) video=\(decision.videoDecision) audio=\(decision.audioDecision) (\(decision.reason))")
            AppLogger.shared.info("[Player] AetherEngine Plex decision", data: ["directPlay": decision.canDirectPlay, "video": decision.videoDecision, "audio": decision.audioDecision, "reason": decision.reason])
            if decision.canDirectPlay {
                guard let url = URL(string: connection.baseUrl + part.key) else {
                    throw NSError(domain: "AetherEngine", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Plex part address"])
                }
                var headers = manager.clientHeaders
                headers["X-Plex-Token"] = connection.token
                do {
                    plexMode = .direct
                    try await self.start(Source(url: url, headers: headers, plexKey: ratingKey, isPlexDirect: true), at: start, generation: generation)
                    return
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    guard generation == self.generation else { return }
                    AppLogger.shared.warn("[Player] AetherEngine direct play failed, trying Plex's stream", data: ["error": Self.withoutSecrets(error.localizedDescription)])
                    print("[Player] aether: direct play failed (\(Self.withoutSecrets(error.localizedDescription))), falling back to Plex's stream")
                    modeReason = "direct play failed"
                }
            } else {
                // The server's own decision (for example its remote bitrate limit): use its stream.
                modeReason = Self.refusalReason(decision.reason)
                try await startStream(decision, connection: connection, ratingKey: ratingKey, start: start, generation: generation)
                return
            }
        } else if quality == .original, forceStream, modeReason == nil {
            modeReason = "direct play stalled"
        } else if quality == .original, !UserDefaults.standard.preferDirectPlay {
            modeReason = "Prefer Direct Play is off"
        }

        let options: PlexStreamingManager.StreamingOptions
        if quality == .original {
            options = PlexStreamingManager.StreamingOptions(streamingProtocol: "hls", directPlay: false, directStream: UserDefaults.standard.allowDirectStream)
        } else {
            options = PlexStreamingManager.StreamingOptions(
                streamingProtocol: "hls", directPlay: false, directStream: false,
                maxVideoBitrate: quality.bitrate, videoResolution: quality.resolution, autoAdjustQuality: false
            )
        }
        let decision = try await manager.getStreamingDecision(ratingKey: ratingKey, options: options)
        guard generation == self.generation else { return }
        try await startStream(decision, connection: connection, ratingKey: ratingKey, start: start, generation: generation)
    }

    private func startStream(_ decision: PlexStreamingManager.StreamingDecision, connection: StagePlexPlayback.Connection,
                             ratingKey: String, start: Double?, generation: Int) async throws {
        let address: String
        switch decision.method {
        case .directPlay(let url):
            address = url
            plexMode = .direct
        case .directStream(let url):
            address = url.contains("start.m3u8")
                ? try await PlexStreamingManager.sessionPlaylistURL(startURL: url, sessionId: decision.sessionId, errorDomain: "AetherEngine")
                : url
            plexSession = (connection.baseUrl, connection.token, decision.sessionId)
            plexMode = .directstream
        case .transcode(let url):
            address = url.contains("start.m3u8")
                ? try await PlexStreamingManager.sessionPlaylistURL(startURL: url, sessionId: decision.sessionId, errorDomain: "AetherEngine")
                : url
            plexSession = (connection.baseUrl, connection.token, decision.sessionId)
            plexMode = .transcode
        }
        guard generation == self.generation else { return }
        guard let url = URL(string: address) else {
            throw NSError(domain: "AetherEngine", code: -1, userInfo: [NSLocalizedDescriptionKey: "Invalid Plex stream address"])
        }
        try await self.start(Source(url: url, headers: [:], plexKey: ratingKey, isPlexDirect: false), at: start, generation: generation)
    }

    private func start(_ source: Source, at position: Double?, generation: Int) async throws {
        guard let engine else { return }
        var options = LoadOptions()
        options.httpHeaders = source.headers
        StageAetherOptions.apply(to: &options)
        Self.apply(dolbyVisionChoice, to: &options)
        activeOptions = options
        lastSource = source
        StageAetherDualLayerNote.reset()
        options.matchContentEnabled = Self.matchContentEnabled
        options.preferredAudioLanguages = pendingRestore?.audioLanguage.map { [$0] } ?? Self.preferredAudioLanguages
        // Subtitles as native renditions, so they reach a PiP window (StagePlayerPiP.swift).
        options.prepareNativeSubtitles = true
        options.nativeSubtitlePreferredLanguages = StagePiPCoordinator.nativeSubtitleLanguages
        if let restore = pendingRestore, restore.sameSource, let index = restore.subtitleIndex { options.initialSubtitleTrackID = index }
        let audioIndex = (pendingRestore?.sameSource ?? false) ? pendingRestore?.audioIndex.map(Int32.init) : nil
        StageAudioSession.prepareForSystemAudio()
        AppLogger.shared.info("[Player] AetherEngine loading \(source.plexKey.map { "\(PlexRef.scheme)\($0) \(plexMode?.rawValue ?? "-") quality=\(quality.shortName)" } ?? (source.url.host ?? "file"))")
        _ = try await engine.load(url: source.url, startPosition: position.flatMap { $0 > 1 ? $0 : nil }, options: options, audioSourceStreamIndex: audioIndex)
        guard generation == self.generation else {
            // The player closed (or fell back to MPV) while this load ran: nothing may keep playing.
            if StageAetherShared.owner == nil {
                print("[Player] aether: load finished after the player let go of it; stopping the engine")
                engine.stop()
            }
            return
        }
        didLoad = true
        engine.setRate(rate)
        applyGravity()
        restoreTracks()
        AppLogger.shared.info("[Player] AetherEngine loaded: \(sessionSummary)")
        if engine.duration > 0 { onEvent?(.duration(engine.duration)) }
        onEvent?(.loaded)
        onEvent?(.paused(engine.state == .paused))
        announceMode()
    }

    /// Tells the viewer when Plex streams the title instead of the file they asked for,
    /// and confirms a quality they picked.
    private var announceNext = false
    private func announceMode() {
        guard plexKey != nil, let mode = plexMode else { return }
        let text: String
        if let reason = modeReason {
            text = "\(mode.label) (\(reason))"
        } else if announceNext {
            text = quality == .original ? mode.label : "\(quality.rawValue) · \(mode.label)"
        } else {
            return
        }
        announceNext = false
        print("[Player] aether: \(text)")
        // Shown once the picture is up, so the short toast is not lost behind the spinner.
        let generation = generation
        Task { @MainActor [weak self] in
            for _ in 0..<50 {
                guard let self, generation == self.generation else { return }
                if self.engine?.hasFirstFrameReadyForDisplay == true { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            guard let self, generation == self.generation else { return }
            self.onEvent?(.notice(text))
        }
    }

    /// Options > Quality: reload at the current position in the new mode. The previous
    /// Plex session is stopped on the server first (in `begin`).
    private func reload(keepPosition: Bool, sameSource: Bool) {
        guard let engine else { return }
        let position = didLoad && keepPosition ? engine.clock.currentTime : nil
        pendingRestore = captureTracks(sameSource: sameSource)
        begin(lastAddress, headers: lastHeaders, start: position)
    }

    private func captureTracks(sameSource: Bool) -> TrackRestore? {
        guard let engine, didLoad else { return nil }
        let audio = engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }
        let subtitleID = engine.isSubtitleActive ? engine.activeSubtitleTrackIndex : nil
        let subtitle = engine.subtitleTracks.first { $0.id == subtitleID }
        let activeExternal = subtitleID.flatMap { externalTracks[$0] }
        return TrackRestore(
            audioLanguage: audio.flatMap(Self.language), audioIndex: audio?.id,
            subtitleLanguage: subtitle.flatMap(Self.language), subtitleIndex: subtitle?.isExternal == false ? subtitle?.id : nil,
            subtitlesOff: subtitleID == nil, external: Array(externalTracks.values), activeExternalURL: activeExternal?.url,
            paused: engine.state == .paused, sameSource: sameSource
        )
    }

    private func restoreTracks() {
        guard let engine, let restore = pendingRestore else { return }
        pendingRestore = nil
        externalTracks = [:]
        for track in restore.external {
            let info = engine.addExternalSubtitleTrack(track)
            externalTracks[info.id] = track
            externalTrackIDs.append(info.id)
            if track.url == restore.activeExternalURL { engine.selectSubtitleTrack(index: info.id) }
        }
        if restore.activeExternalURL == nil {
            if restore.subtitlesOff {
                engine.clearSubtitle()
            } else if !restore.sameSource, let language = restore.subtitleLanguage,
                      let match = engine.subtitleTracks.first(where: { !$0.isExternal && Self.language($0) == language }) {
                engine.selectSubtitleTrack(index: match.id)
            }
        }
        if restore.paused { engine.pause() }
    }

    private func fail(_ error: Error) {
        guard !reportedFailure else { return }
        reportedFailure = true
        let message = engine?.errorInfo?.message ?? error.localizedDescription
        onEvent?(.failed(Self.failureText(message, kind: engine?.errorInfo?.kind.rawValue)))
    }

    private static func failureText(_ message: String, kind: String?) -> String {
        let text = withoutSecrets(message)
        guard let kind, !kind.isEmpty else { return text }
        return "\(text) [\(kind)]"
    }

    /// Plex tokens never reach the screen or the log.
    private static func withoutSecrets(_ text: String) -> String {
        text.replacingOccurrences(of: #"X-Plex-Token=[^&\s]+"#, with: "X-Plex-Token=…", options: .regularExpression)
    }

    /// The server's refusal in a few words: "server limit 2000 kbps" for its remote
    /// bandwidth limit, otherwise "Plex chose to stream it".
    private static func refusalReason(_ text: String) -> String {
        if let range = text.range(of: #"only (\d+) ?kbps"#, options: .regularExpression) {
            let digits = text[range].filter(\.isNumber)
            return "server limit \(digits) kbps"
        }
        return text.localizedCaseInsensitiveContains("bandwidth") ? "server bandwidth limit" : "Plex chose to stream it"
    }

    private static func plexRatingKey(_ address: String) -> String? {
        if PlexRef.isPlex(address) { return PlexRef.scopedKey(of: address) }
        if let range = address.range(of: "/library/metadata/") {
            let key = address[range.upperBound...].prefix { $0.isNumber }
            return key.isEmpty ? nil : String(key)
        }
        return nil
    }

    /// Direct play that stops delivering (picture frozen or the engine stalled for
    /// 10 s) moves to Plex's stream at the same position, once per title.
    private func checkDirectPlayStall() {
        guard plexKey != nil, plexMode == .direct, didLoad, !forceStream, engine?.state == .playing else {
            directStallSeconds = 0
            return
        }
        directStallSeconds = (pictureStalled || phaseBuffering || clockStopped) ? directStallSeconds + 1 : 0
        guard directStallSeconds >= 10 else { return }
        print("[Player] aether: direct play stalled for 10 s, falling back to Plex's stream")
        forceStream = true
        modeReason = "direct play stalled"
        let reason = modeReason
        reload(keepPosition: true, sameSource: false)
        modeReason = reason
    }

    private func stopPlexSession() {
        guard let session = plexSession else { return }
        plexSession = nil
        guard var components = URLComponents(string: "\(session.baseUrl)/video/:/transcode/universal/stop") else { return }
        components.queryItems = [URLQueryItem(name: "session", value: session.id), URLQueryItem(name: "X-Plex-Token", value: session.token)]
        guard let url = components.url else { return }
        AppLogger.shared.info("[Player] AetherEngine stopping the previous Plex session")
        Task.detached { _ = try? await URLSession.shared.data(from: url) }
    }

    /// The Apple TV's Match Content setting, which the engine mirrors for its HDR route.
    private static var matchContentEnabled: Bool {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first
        return window?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? true
    }

    /// The audio track is chosen at load (a later switch costs a reload). Remembered
    /// per-title choices are still applied by the session afterwards.
    private static var preferredAudioLanguages: [String] {
        let preference = UserDefaults.standard.preferredAudioLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !preference.isEmpty, preference.lowercased() != PlaybackLanguagePreference.original else { return [] }
        return [preference]
    }

    // MARK: Transport

    func play() {
        wantsPause = false
        engine?.play()
    }

    func pause() {
        wantsPause = true
        engine?.pause()
    }

    func seek(to seconds: Double) {
        guard let engine else { return }
        lastShownCueID = nil
        Task { await engine.seek(to: seconds) }
    }

    func setRate(_ rate: Float) {
        self.rate = rate
        engine?.setRate(rate)
    }

    // MARK: Tracks

    var audioTracks: [StageTrack] {
        guard let engine, didLoad else { return [] }
        let active = engine.activeAudioTrackIndex
        return engine.audioTracks.enumerated().map { index, track in
            StageTrack(
                id: "ae-a-\(track.id)", title: Self.title(track, fallback: "Audio \(index + 1)"),
                detail: Self.detail(track, audio: true), language: Self.language(track),
                isSelected: track.id == active, isForced: track.isForced, isDefault: track.isDefault
            )
        }
    }

    var subtitleTracks: [StageTrack] {
        guard let engine, didLoad else { return [] }
        let active = engine.isSubtitleActive ? engine.activeSubtitleTrackIndex : nil
        return engine.subtitleTracks.enumerated().map { index, track in
            StageTrack(
                id: "ae-s-\(track.id)", title: Self.title(track, fallback: "Subtitles \(index + 1)"),
                detail: Self.detail(track, audio: false), language: Self.language(track),
                isSelected: track.id == active, isExternal: track.isExternal,
                isForced: track.isForced, isDefault: track.isDefault
            )
        }
    }

    private static func language(_ track: TrackInfo) -> String? {
        guard let language = track.language?.trimmingCharacters(in: .whitespaces), !language.isEmpty, language != "und" else { return nil }
        return language
    }

    /// The track's own name, else its language ("English" rather than "eng").
    private static func title(_ track: TrackInfo, fallback: String) -> String {
        let name = track.name.trimmingCharacters(in: .whitespaces)
        if !name.isEmpty { return name }
        if let language = language(track) { return LanguageMatcher.displayName(for: language) }
        return fallback
    }

    private static func detail(_ track: TrackInfo, audio: Bool) -> String? {
        var parts: [String] = []
        if !track.name.trimmingCharacters(in: .whitespaces).isEmpty, let language = language(track) {
            parts.append(LanguageMatcher.displayName(for: language))
        }
        if audio {
            if track.isAtmos { parts.append("Dolby Atmos") } else if track.isDTSX { parts.append("DTS:X") } else if !track.codec.isEmpty { parts.append(codecName(track.codec)) }
            switch track.channels {
            case 0: break
            case 1: parts.append("Mono")
            case 2: parts.append("Stereo")
            case 6: parts.append("5.1")
            case 8: parts.append("7.1")
            default: parts.append("\(track.channels) ch")
            }
            if track.isCommentary { parts.append("Commentary") }
            if track.isVisualImpaired { parts.append("Audio Description") }
        } else {
            if !track.codec.isEmpty { parts.append(codecName(track.codec)) }
            if track.isForced { parts.append("Forced") }
            if track.isHearingImpaired { parts.append("SDH") }
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private static func codecName(_ codec: String) -> String {
        switch codec {
        case "eac3": return "E-AC-3"
        case "ac3": return "AC-3"
        case "truehd": return "TrueHD"
        case "dts": return "DTS"
        case "subrip": return "SRT"
        case "hdmv_pgs_subtitle": return "PGS"
        case "dvd_subtitle": return "VobSub"
        case "dvb_subtitle": return "DVB"
        case "webvtt": return "WebVTT"
        default: return codec.uppercased()
        }
    }

    private static func trackID(_ id: String, prefix: String) -> Int? {
        id.hasPrefix(prefix) ? Int(id.dropFirst(prefix.count)) : nil
    }

    func selectAudio(_ id: String) {
        guard let engine, let index = Self.trackID(id, prefix: "ae-a-"), index != engine.activeAudioTrackIndex else { return }
        engine.selectAudioTrack(index: index)
    }

    func selectSubtitle(_ id: String?) {
        guard let engine else { return }
        lastShownCueID = nil
        guard let id, let index = Self.trackID(id, prefix: "ae-s-") else {
            engine.clearSubtitle()
            return
        }
        engine.selectSubtitleTrack(index: index)
    }

    /// The engine decodes the downloaded file itself and lists it as a track.
    func addExternalSubtitle(file: URL, title: String, language: String) -> Bool {
        guard let engine, didLoad else { return false }
        let external = ExternalSubtitleTrack(url: file, name: title, language: language)
        let track = engine.addExternalSubtitleTrack(external)
        externalTrackIDs.append(track.id)
        externalTracks[track.id] = external
        lastShownCueID = nil
        engine.selectSubtitleTrack(index: track.id)
        return true
    }

    func removeExternalSubtitles() {
        guard let engine else { return }
        if let active = engine.activeSubtitleTrackIndex, externalTrackIDs.contains(active) { engine.clearSubtitle() }
        externalTrackIDs.forEach { engine.removeExternalSubtitleTrack(id: $0) }
        externalTrackIDs = []
        externalTracks = [:]
    }

    // MARK: Sync, appearance, picture

    func setSubtitleDelay(_ seconds: Double) {
        subtitles.delay = seconds
        subtitles.refresh()
    }

    /// Clamped by the engine to ±2 s; applies on its own routes (not on AVPlayer's HLS route).
    func setAudioDelay(_ seconds: Double) { engine?.setAudioDelay(seconds) }

    func applySubtitleAppearance(_ appearance: SubtitleAppearance, filterSDH: Bool) {
        subtitles.appearance = appearance
        subtitles.filterSDH = filterSDH
    }

    func applyAspect(_ mode: PlayerAspectMode, zoomStep: Int) {
        subtitles.aspect = mode
        subtitles.zoom = PlayerAspectMode.zoomFactors[min(max(0, zoomStep), PlayerAspectMode.zoomFactors.count - 1)]
        applyGravity()
    }

    private func applyGravity() {
        switch subtitles.aspect {
        case .fit, .zoom: engine?.videoGravity = .resizeAspect
        case .fill: engine?.videoGravity = .resizeAspectFill
        case .stretch: engine?.videoGravity = .resize
        }
    }

    func liftSubtitles(_ lifted: Bool, position: Int) { subtitles.lifted = lifted }

    var chapters: [PlayerChapter] {
        guard let engine else { return [] }
        return engine.mediaChapters.enumerated().map { index, chapter in
            PlayerChapter(index: index, title: chapter.name.isEmpty ? nil : chapter.name, time: chapter.startSeconds)
        }
    }

    /// Plex titles: the same choices mpv offers (up to the file's width).
    var availableQualities: [PlaybackQuality] {
        plexKey == nil ? [] : PlaybackQuality.availableQualities(sourceWidth: plexWidth)
    }

    var selectedQuality: PlaybackQuality { quality }

    /// What the selected quality turned into, for the Quality panel ("Transcoded by Plex").
    var playbackModeLabel: String? {
        guard plexKey != nil, let mode = plexMode else { return nil }
        return modeReason.map { "\(mode.label) · \($0)" } ?? mode.label
    }

    /// "Original" is direct play of the file; any other choice is a Plex transcode.
    /// The position, track choices and pause are kept across the reload.
    func changeQuality(_ quality: PlaybackQuality) {
        guard plexKey != nil else { return }
        let sameSource = quality == .original && self.quality == .original && plexMode == .direct
        self.quality = quality
        forceStream = false
        announceNext = true
        reload(keepPosition: true, sameSource: sameSource)
    }

    // MARK: Diagnostics

    /// What the engine reports: source format, decoders and its 1 Hz telemetry.
    func performanceStats() -> PerformanceStats {
        var stats = PerformanceStats()
        stats.appMemoryBytes = StagePlaybackEngines.appMemoryBytes()
        guard let engine, didLoad else { return stats }
        stats.videoCodec = engine.sourceVideoCodecName
        stats.videoFormat = "\(engine.videoFormat)"
        if engine.sourceVideoWidth > 0 {
            stats.videoWidth = Int(engine.sourceVideoWidth)
            stats.videoHeight = Int(engine.sourceVideoHeight)
        }
        stats.videoFps = engine.sourceVideoFrameRate
        stats.hwdecCurrent = [engine.activeVideoDecoder, "\(engine.videoRoute)"].compactMap { $0 }.joined(separator: " · ")
        if let track = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex }) {
            stats.audioCodec = [Self.codecName(track.codec), "\(engine.audioDelivery)"].joined(separator: " · ")
            if track.channels > 0 { stats.audioChannels = track.channels }
            if track.sampleRate > 0 { stats.audioSampleRate = track.sampleRate }
            if track.bitrate > 0 { stats.audioBitrate = Double(track.bitrate) }
        }
        if let telemetry = engine.liveTelemetry {
            if let mbps = telemetry.averageBitrateMbps ?? telemetry.instantBitrateMbps { stats.videoBitrate = mbps * 1_000_000 }
            stats.frameDropCount = telemetry.droppedFrameCount
            stats.estimatedVfFps = telemetry.observedFps
            stats.demuxerCacheDuration = telemetry.forwardBufferSeconds
            if let mbps = telemetry.networkThroughputMbps { stats.cacheSpeed = mbps * 1_000_000 / 8 }
            if let gap = telemetry.avSyncGapMs { stats.avsync = gap / 1000 }
            if let bytes = telemetry.cachedBytes { stats.cacheUsed = Int(bytes) }
        }
        return stats
    }

    /// "aid"/"sid" for the UI tests' readout, "time-pos"/"sub-start"/"sub-end"/"sub-delay"
    /// for Sync by Line, and the engine's route for diagnostics.
    func debugValue(_ name: String) -> String? {
        guard let engine else { return nil }
        switch name {
        // Numbered per type from 1, in list order (external tracks last), as mpv numbers
        // its aid / sid, so the same UI tests read both engines.
        case "aid":
            guard didLoad else { return nil }
            guard let id = engine.activeAudioTrackIndex, let index = engine.audioTracks.firstIndex(where: { $0.id == id }) else { return "no" }
            return "\(index + 1) \(Self.language(engine.audioTracks[index]) ?? "")"
        case "sid":
            guard didLoad else { return nil }
            guard engine.isSubtitleActive, let id = engine.activeSubtitleTrackIndex,
                  let index = engine.subtitleTracks.firstIndex(where: { $0.id == id }) else { return "no" }
            return "\(index + 1) \(Self.language(engine.subtitleTracks[index]) ?? "")"
        case "time-pos":
            return String(engine.clock.currentTime)
        case "sub-start", "sub-end":
            guard let cue = subtitles.visible.first(where: { $0.text != nil }) else { return nil }
            let offset = engine.clock.sourceTime - engine.clock.currentTime
            return String((name == "sub-start" ? cue.startTime : cue.endTime) - offset)
        case "sub-delay":
            return String(subtitles.delay)
        case "speed":
            return String(rate)
        case "route":
            return "\(engine.videoRoute)"
        case "audio-delivery":
            return "\(engine.audioDelivery)"
        case "playback-mode":
            guard plexKey != nil, let mode = plexMode else { return nil }
            return "mode=\(mode.rawValue) quality=\(quality.shortName)"
        case "session-summary":
            return didLoad ? sessionSummary : nil
        default:
            return nil
        }
    }

    /// One line for the console (the engine's own log goes to os_log only): route,
    /// audio delivery, video format and the Plex mode. No addresses or tokens.
    var sessionSummary: String {
        guard let engine else { return "aether=unavailable" }
        let route: String
        switch engine.videoRoute {
        case .loopback: route = "native(loopback)"
        case .remoteBypass: route = "native(remote-hls)"
        case .software: route = "software"
        case .audio: route = "audio-only"
        default: route = "\(engine.videoRoute)"
        }
        let delivery: String
        switch engine.audioDelivery {
        case .streamCopy: delivery = "passthrough"
        case .bridged: delivery = "bridged"
        case .decoded: delivery = "pcm"
        case .playerManaged: delivery = "avplayer"
        case .noAudioInSource: delivery = "none"
        case .droppedNoPipeline: delivery = "dropped"
        default: delivery = "\(engine.audioDelivery)"
        }
        var audio = "audio=\(delivery)"
        if let track = engine.audioTracks.first(where: { $0.id == engine.activeAudioTrackIndex }) {
            audio += " \(track.codec)\(track.isAtmos ? "+atmos" : "") \(track.channels)ch"
        }
        let size = engine.sourceVideoWidth > 0 ? " \(engine.sourceVideoWidth)x\(engine.sourceVideoHeight)" : ""
        var source = "source=\(engine.sourceVideoFormat)"
        if let profile = engine.sourceDVProfile { source += " dv=P\(profile)\(engine.dolbyVisionConversion == .profile7ToProfile81 ? "->8.1" : "")" }
        var parts = ["route=\(route)", audio, "video=\(engine.videoFormat)\(size) \(engine.sourceVideoCodecName ?? "-")", source]
        if let mode = debugValue("playback-mode") { parts.append(mode) }
        if let objects = engine.liveTelemetry?.objectAudio {
            parts.append("objects=\(objects.layout.rawValue)(heights=\(objects.heightChannels) objects=\(objects.objects))")
        }
        if let route = dolbyVisionP7Route { parts.append("dvp7=\(route)") }
        if dolbyVisionChoice != .automatic { parts.append("dv-file=\(dolbyVisionChoice.rawValue)") }
        parts.append("opts[\(StageAetherOptions.summary(activeOptions))]")
        return parts.joined(separator: " ")
    }

    /// Sync by Line: each new text line is reported as it shows.
    private func reportShownCue() {
        guard didLoad, let cue = subtitles.visible.first(where: { $0.text != nil }), cue.id != lastShownCueID else { return }
        lastShownCueID = cue.id
        onEvent?(.subtitleText(cue.text ?? ""))
    }

    #if DEBUG
    /// `-stageAetherFailAt <seconds>`: the engine reports a failure once playback passes that time
    /// (a mid-playback failure, which must not switch engines).
    private func simulateMidPlaybackFailure(at time: Double) {
        let at = UserDefaults.standard.double(forKey: "stageAetherFailAt")
        guard at > 0, time >= at, !reportedFailure else { return }
        reportedFailure = true
        print("[Player] aether: simulated mid-playback failure at \(Int(time)) s (-stageAetherFailAt)")
        onEvent?(.failed("Simulated failure (-stageAetherFailAt)"))
    }
    #endif

    /// What the engine published for this session: the source's format, what the panel shows
    /// (`videoFormat`), the route and how the selected audio track is delivered.
    func playbackFacts() -> StagePlaybackFacts {
        var facts = StagePlaybackFacts()
        guard let engine, didLoad else { return facts }
        if engine.sourceVideoWidth > 0 {
            facts.width = Int(engine.sourceVideoWidth)
            facts.height = Int(engine.sourceVideoHeight)
        }
        facts.videoCodec = StagePlayerInfoFormat.codec(engine.sourceVideoCodecName)
        facts.videoProfile = engine.sourceVideoStreamFormat?.profile
        facts.bitDepth = engine.sourceVideoStreamFormat?.bitDepth
        facts.frameRate = engine.sourceVideoFrameRate
        if facts.width != nil {
            let source = Self.range(engine.sourceVideoFormat)
            let shown = Self.range(engine.videoFormat)
            facts.range = source
            if source == .dolbyVision, let profile = engine.sourceDVProfile {
                var text = "\(profile)"
                if profile == 8, let compat = engine.sourceDVBLCompatID, compat > 0 { text = "8.\(compat)" }
                if activeOptions.dolbyVisionHandling == .baseLayerOnly {
                    // Dolby Vision is off for this file: the line names the profile in the file, the note says what plays.
                } else if profile == 7, let route = dolbyVisionP7Route {
                    // A MEL title has an empty enhancement layer: 8.1 is the whole picture.
                    let mel = StageAetherDualLayerNote.isMEL || dolbyVisionFileFacts?.layer == .mel
                    switch route {
                    case "dual-layer": text = "7 (dual-layer composed)"
                    case _ where mel: text = "7 → 8.1 (MEL, nothing lost)"
                    case "curve-fold": text = "7 → 8.1 (curve fold)"
                    default: text = "7 → 8.1 (enhancement layer dropped)"
                    }
                } else if engine.dolbyVisionConversion == .profile7ToProfile81 {
                    text = "7 → 8.1"
                }
                facts.dolbyVisionProfile = text
                facts.dolbyVisionNote = dolbyVisionNote(profile: profile)
            }
            if source.isHDR {
                switch engine.videoRoute {
                case .software:
                    facts.display = shown.isHDR ? "\(shown.name) output (software path)" : "Shown in SDR (software path)"
                default:
                    if !shown.isHDR {
                        facts.display = "Shown in SDR (this display can't show \(source.name))"
                    } else if Self.matchContentEnabled {
                        facts.display = shown == source ? "TV switched to \(shown.name)" : "TV switched to \(shown.name) (base layer)"
                    } else {
                        facts.display = "\(shown.name) output (Match Content is off)"
                    }
                }
            }
        }
        if let telemetry = engine.liveTelemetry, let mbps = telemetry.averageBitrateMbps ?? telemetry.instantBitrateMbps, mbps > 0 {
            facts.videoBitrate = mbps * 1_000_000
        } else if let event = engine.currentAVPlayerItem?.accessLog()?.events.last, event.indicatedBitrate > 0 {
            // AVPlayer's own HLS route (a Plex stream): the variant it plays.
            facts.videoBitrate = event.indicatedBitrate
        } else if engine.sourceVideoBitrate > 0 {
            facts.videoBitrate = Double(engine.sourceVideoBitrate)
        }

        let track = engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }
        if let track {
            facts.audioCodec = StagePlayerInfoFormat.codec(track.codec)
            if track.channels > 0 { facts.audioChannels = track.channels }
            let profile = track.profile?.lowercased() ?? ""
            if track.isAtmos || profile.contains("atmos") { facts.audioObjects = "Atmos" } else if track.isDTSX || profile.contains("dts:x") { facts.audioObjects = "DTS:X" }
        }
        let layout = track.map { $0.channels > 0 ? StagePlayerInfoFormat.layout($0.channels) : "multichannel" } ?? "multichannel"
        switch engine.audioDelivery {
        case .streamCopy:
            switch facts.audioObjects {
            case "Atmos": facts.audioDelivery = "Passed through as Dolby Atmos"
            case "DTS:X": facts.audioDelivery = "Passed through as DTS:X"
            default: facts.audioDelivery = "Passed through unchanged (\(facts.audioCodec ?? "bitstream") \(layout))"
            }
        case .bridged:
            if let objects = engine.liveTelemetry?.objectAudio {
                facts.audioDelivery = "Decoded to \(objects.layout.rawValue) PCM (\(facts.audioObjects ?? "object") heights)"
            } else {
                let channels = track?.channels ?? 0
                let heights = facts.audioObjects.map { " (no \($0) heights)" } ?? ""
                if engine.videoRoute == .software {
                    facts.audioDelivery = "Decoded to \(layout) PCM\(heights)"
                } else if activeOptions.audioBridgeMode == .lossless {
                    facts.audioDelivery = "Lossless \(layout) PCM\(heights)"
                } else if channels > 2 {
                    facts.audioDelivery = "E-AC-3 5.1 bridge (lossy)\(heights)"
                } else {
                    facts.audioDelivery = "Lossless \(layout) PCM"
                }
            }
        case .decoded:
            facts.audioDelivery = "Decoded to \(layout) PCM by the engine"
        case .playerManaged:
            facts.audioDelivery = "Handled by Apple's player"
        case .droppedNoPipeline:
            facts.audioDelivery = "No sound: this track could not be played"
        case .noAudioInSource:
            facts.audioDelivery = "No audio in this file"
        default:
            break
        }
        return facts
    }

    private static func range(_ format: VideoFormat) -> StageDynamicRange {
        switch format {
        case .sdr: return .sdr
        case .hdr10: return .hdr10
        case .hdr10Plus: return .hdr10Plus
        case .dolbyVision: return .dolbyVision
        case .hlg: return .hlg
        }
    }

    /// What the viewer should know about how this file's Dolby Vision is played: off for this file,
    /// or why a Profile 7 title is not on the route that was asked for. nil when there is nothing to say.
    private func dolbyVisionNote(profile: Int) -> String? {
        if activeOptions.dolbyVisionHandling == .baseLayerOnly {
            return "Off for this file (Options > Dolby Vision): the base layer plays"
        }
        guard profile == 7 else { return nil }
        let loadedWith: StageDolbyVisionP7Mode = activeOptions.preferDualLayerDolbyVision ? .dualLayer : (activeOptions.foldsDolbyVisionFEL ? .curveFold : .baseLayer)
        if dolbyVisionChoice == .automatic {
            let wanted = UserDefaults.standard.aetherDolbyVisionP7
            if wanted != loadedWith {
                return "\(wanted.shortName) applies from the next title (this one started with \(loadedWith.shortName))"
            }
        }
        guard loadedWith == .dualLayer, dolbyVisionP7Route != "dual-layer" else { return nil }
        return "Dual-Layer not used: \(StageAetherDualLayerNote.reason ?? "the engine gave no reason")"
    }

    // MARK: Dolby Vision for this file (Options > Dolby Vision)

    /// What the choice is remembered under: the Plex item, or the file's name (an addon link's
    /// address changes from one visit to the next, its file name does not).
    private static func dolbyVisionFileKey(_ address: String) -> String {
        if let key = plexRatingKey(address) { return PlexRef.id(ratingKey: key) }
        guard let url = URL(string: address) else { return address }
        let name = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        if !url.pathExtension.isEmpty, name.count > 4 { return "file:\(name)" }
        return "\(url.host ?? "")\(url.path)"
    }

    private static func apply(_ choice: StageDolbyVisionChoice, to options: inout LoadOptions) {
        switch choice {
        case .automatic:
            break
        case .dualLayer:
            options.dolbyVisionHandling = .automatic
            options.foldsDolbyVisionFEL = true
            options.preferDualLayerDolbyVision = true
        case .curveFold:
            options.dolbyVisionHandling = .automatic
            options.foldsDolbyVisionFEL = true
            options.preferDualLayerDolbyVision = false
        case .plain81:
            options.dolbyVisionHandling = .automatic
            options.foldsDolbyVisionFEL = false
            options.preferDualLayerDolbyVision = false
        case .baseLayer:
            options.dolbyVisionHandling = .baseLayerOnly
            options.preferDualLayerDolbyVision = false
        }
    }

    /// The file's Dolby Vision profile and base-layer compatibility: as the engine reads them, else as
    /// remembered with the viewer's choice (the row must stay so the choice can be undone).
    private var dolbyVisionSource: (profile: Int, compatibility: Int?)? {
        #if DEBUG
        // UI tests: `-stageDolbyVisionDemo <profile>` offers the rows on stand-in media that has no Dolby Vision.
        let demo = UserDefaults.standard.integer(forKey: "stageDolbyVisionDemo")
        if demo > 0 { return (demo, 1) }
        #endif
        guard didLoad else { return nil }
        if let profile = engine?.sourceDVProfile { return (profile, engine?.sourceDVBLCompatID) }
        if dolbyVisionChoice != .automatic, let file = dolbyVisionFile, let entry = StageDolbyVisionOverrides.entry(for: file), let profile = entry.profile {
            return (profile, entry.compatibility)
        }
        return nil
    }

    var dolbyVisionOptions: [StageDolbyVisionOption] {
        guard dolbyVisionFile != nil, let source = dolbyVisionSource else { return [] }
        let facts = dolbyVisionFileFacts
        let isProfile7 = source.profile == 7
        // A base layer to fall back to: Profile 7 (HDR10), 8.1 / AV1 10.1 (HDR10), 8.4 / 10.4 (HLG). Profile 5 has none.
        let hasBase = isProfile7 || ([8, 10].contains(source.profile) && [1, 4].contains(source.compatibility ?? 0))
        guard isProfile7 || hasBase else { return [] }

        var options: [StageDolbyVisionOption] = []
        let fromSettings = isProfile7 ? "From Settings: \(UserDefaults.standard.aetherDolbyVisionP7.shortName)" : "Dolby Vision as the file carries it"
        options.append(.init(choice: .automatic, title: "Automatic", detail: fromSettings))
        if isProfile7 {
            if AetherEngine.OptionalComponent.dualLayerDolbyVision.isBuiltIn {
                let detail: String
                switch facts?.layer {
                case .mel: detail = "This file is MEL (empty enhancement layer): plays as 8.1, nothing lost"
                case .fel: detail = "This file is FEL: full detail, no Picture in Picture"
                case nil: detail = "Both layers composed · FEL titles only"
                }
                options.append(.init(choice: .dualLayer, title: "Profile 7 Dual-Layer", detail: detail))
            }
            if AetherEngine.OptionalComponent.dolbyVisionFelCurves.isBuiltIn {
                options.append(.init(choice: .curveFold, title: "Profile 7 → 8.1 Curve Fold", detail: "Enhancement layer's brightness folded in"))
            }
            options.append(.init(choice: .plain81, title: "Profile 7 → 8.1 Plain", detail: "Enhancement layer dropped"))
        }
        if hasBase {
            if source.compatibility == 4 {
                options.append(.init(choice: .baseLayer, title: "HLG Only", detail: "Dolby Vision off"))
            } else if facts?.hdr10Plus == true {
                options.append(.init(choice: .baseLayer, title: "HDR10+ Only", detail: "Dolby Vision off · this file carries HDR10+"))
            } else if facts != nil {
                options.append(.init(choice: .baseLayer, title: "HDR10 Only", detail: "Dolby Vision off · no HDR10+ in this file"))
            } else {
                options.append(.init(choice: .baseLayer, title: "HDR10 Only", detail: "Dolby Vision off · HDR10+ when the file carries it"))
            }
        }
        return options
    }

    func setDolbyVisionChoice(_ choice: StageDolbyVisionChoice) {
        guard let file = dolbyVisionFile, choice != dolbyVisionChoice else { return }
        let source = dolbyVisionSource
        StageDolbyVisionOverrides.set(choice, for: file, profile: source?.profile, compatibility: source?.compatibility)
        dolbyVisionChoice = choice
        print("[Player] dolby vision for this file: \(choice.rawValue) (reloading at the current position)")
        // A Plex stream is cut afresh by the server, so its track numbers may differ.
        reload(keepPosition: true, sameSource: plexKey == nil || plexMode == .direct)
    }

    func prepareDolbyVisionOptions() {
        guard let file = dolbyVisionFile, let source = lastSource, didLoad, dolbyVisionProbedFile != file,
              engine?.sourceDVProfile != nil, !source.url.pathExtension.lowercased().hasPrefix("m3u") else { return }
        dolbyVisionProbedFile = file
        let url = source.url
        let headers = source.headers
        Task.detached(priority: .utility) { [weak self] in
            var options = LoadOptions()
            options.httpHeaders = headers
            // A bounded read of the head of the file on its own connection; playback is not touched.
            guard let probe = try? AetherEngine.probe(url: url, options: options, detecting: [.hdr10Plus, .dolbyVisionEnhancementLayer]) else {
                print("[Player] dolby vision for this file: the file could not be read for HDR10+ / FEL")
                return
            }
            let hdr10Plus = probe.carriesHDR10PlusMetadata
            let layer = probe.dolbyVisionEnhancementLayer
            await MainActor.run {
                guard let self, self.dolbyVisionFile == file else { return }
                self.dolbyVisionFileFacts = (hdr10Plus, layer)
                print("[Player] dolby vision for this file: hdr10+=\(hdr10Plus ? "yes" : "no") enhancement layer=\(layer?.rawValue ?? "unknown")")
                self.onEvent?(.optionsChanged)
            }
        }
    }

    /// How a Profile 7 source is being played: "dual-layer", "curve-fold" or "plain"; nil otherwise.
    private var dolbyVisionP7Route: String? {
        guard let engine, didLoad, engine.sourceDVProfile == 7 else { return nil }
        if engine.videoRoute == .software, activeOptions.preferDualLayerDolbyVision,
           AetherEngine.OptionalComponent.dualLayerDolbyVision.isBuiltIn { return "dual-layer" }
        if engine.dolbyVisionConversion == .profile7ToProfile81, activeOptions.foldsDolbyVisionFEL,
           AetherEngine.OptionalComponent.dolbyVisionFelCurves.isBuiltIn { return "curve-fold" }
        return "plain"
    }

    // MARK: Now Playing (StageNowPlayingCenter)

    /// The title's identity for the card the engine publishes; elapsed, rate and duration are the engine's.
    func setNowPlaying(identity: [String: Any], skipInterval: Double) {
        guard let engine else { return }
        engine.remoteSkipInterval = skipInterval
        engine.setNowPlayingInfo(identity)
    }

    /// Next and previous episode on the card (the system then shows track buttons instead of the skip pair).
    func setNowPlayingTracks(next: (@MainActor @Sendable () -> Void)?, previous: (@MainActor @Sendable () -> Void)?) {
        engine?.setNowPlayingTrackCommands(next: next, previous: previous)
    }

    func clearNowPlaying() {
        guard let engine, StageAetherShared.owner == nil || StageAetherShared.owner === self else { return }
        engine.setNowPlayingTrackCommands(next: nil, previous: nil)
        engine.setNowPlayingInfo([:])
    }

    /// What the engine has published, read back for the console.
    var publishedNowPlayingInfo: (info: [String: Any], route: String)? {
        guard let engine else { return nil }
        if let session = engine.videoNowPlayingSession {
            return (session.nowPlayingInfoCenter.nowPlayingInfo ?? [:], "engine(MPNowPlayingSession\(session.isActive ? ",active" : ""))")
        }
        if engine.softwareNowPlayingActive {
            return (MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:], "engine(shared center, software)")
        }
        return ([:], "engine(not published yet)")
    }

    var nowPlayingCommandsSummary: String {
        guard let engine else { return "-" }
        let center = engine.videoNowPlayingSession?.remoteCommandCenter ?? MPRemoteCommandCenter.shared()
        let list: [(String, MPRemoteCommand)] = [("play", center.playCommand), ("pause", center.pauseCommand), ("toggle", center.togglePlayPauseCommand),
                                                 ("skip", center.skipForwardCommand), ("position", center.changePlaybackPositionCommand),
                                                 ("next", center.nextTrackCommand), ("previous", center.previousTrackCommand)]
        let on = list.filter { $0.1.isEnabled }.map(\.0)
        return on.isEmpty ? "none" : on.joined(separator: ",")
    }

    func shutdown() {
        loadTask?.cancel()
        loadTask = nil
        generation += 1
        cancellables.removeAll()
        stallTimer?.invalidate()
        stallTimer = nil
        stopPlexSession()
        if let engine, StageAetherShared.owner === self {
            removeExternalSubtitles()
            engine.stop()
            StageAetherShared.owner = nil
        }
        onEvent = nil
    }
}

extension PlaybackQuality {
    /// For the readout and the console: original, 4k, 1080p, 720p, 480p, 360p.
    var shortName: String {
        switch self {
        case .original: return "original"
        case .ultraHD: return "4k"
        case .fullHD: return "1080p"
        case .hd: return "720p"
        case .sd: return "480p"
        case .low: return "360p"
        }
    }
}

// MARK: - Picture and subtitles

/// What the subtitle layer draws: the cues showing now and the viewer's style.
@MainActor
final class StageAetherSubtitleModel: ObservableObject {
    @Published private(set) var visible: [AetherSubtitleCue] = []
    @Published var appearance = SubtitleAppearance.fromDefaults()
    @Published var filterSDH = UserDefaults.standard.subtitleFilterSDH
    @Published var lifted = false
    @Published var aspect: PlayerAspectMode = .fit
    @Published var zoom: Double = 1
    /// The presented picture size (coded size times pixel aspect), for image subtitles.
    @Published var videoSize: CGSize = .zero

    var cues: [AetherSubtitleCue] = []
    var sourceTime: Double = 0
    var delay: Double = 0

    func reset() {
        cues = []
        delay = 0
        if !visible.isEmpty { visible = [] }
    }

    /// Cues are on the source timeline; a positive delay shows them later.
    func refresh() {
        let t = sourceTime - delay
        let now = cues.filter { $0.startTime <= t && t < $0.endTime }
        if now != visible { visible = now }
    }
}

/// The engine's picture (AetherPlayerSurface) with the subtitles over it.
private struct StageAetherSurface: View {
    let engine: AetherEngine
    @ObservedObject var subtitles: StageAetherSubtitleModel

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                Color.black
                AetherPlayerSurface(engine: engine)
                    .scaleEffect(subtitles.aspect == .zoom ? subtitles.zoom : 1)
                StageAetherSubtitleLayer(subtitles: subtitles, bounds: geometry.size)
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }
}

private struct StageAetherSubtitleLayer: View {
    @ObservedObject var subtitles: StageAetherSubtitleModel
    let bounds: CGSize

    var body: some View {
        let lines = textLines
        ZStack {
            ForEach(imageCues, id: \.id) { cue in
                if case .image(let image) = cue.body { imageView(image) }
            }
            if !lines.isEmpty {
                VStack {
                    Spacer()
                    textView(lines)
                }
                .frame(maxWidth: 1500)
                .animation(StageMotion.settle, value: subtitles.lifted)
            }
        }
        .frame(width: bounds.width, height: bounds.height)
        .allowsHitTesting(false)
    }

    private var imageCues: [AetherSubtitleCue] {
        subtitles.visible.filter { if case .image = $0.body { return true } else { return false } }
    }

    /// Text cues, one entry per cue, styled runs kept (SDH text removed when asked).
    private var textLines: [AttributedString] {
        subtitles.visible.compactMap { cue -> AttributedString? in
            switch cue.body {
            case .text(let text):
                let clean = clean(text)
                return clean.isEmpty ? nil : AttributedString(clean)
            case .richText(let runs):
                var result = AttributedString()
                for run in runs {
                    var part = AttributedString(run.text)
                    if let color = run.color { part.foregroundColor = Color(red: Double(color.r) / 255, green: Double(color.g) / 255, blue: Double(color.b) / 255) }
                    if run.isItalic { part.inlinePresentationIntent = .emphasized }
                    if run.isBold { part.inlinePresentationIntent = (part.inlinePresentationIntent ?? []).union(.stronglyEmphasized) }
                    if run.isUnderlined { part.underlineStyle = .single }
                    if run.isStruckThrough { part.strikethroughStyle = .single }
                    result += part
                }
                if subtitles.filterSDH {
                    let clean = clean(String(result.characters))
                    if clean.isEmpty { return nil }
                    if clean != String(result.characters) { return AttributedString(clean) }
                }
                return result.characters.isEmpty ? nil : result
            case .image:
                return nil
            }
        }
    }

    /// Hearing-impaired text: [MUSIC], (laughs), ♪ lines and SPEAKER: labels.
    private func clean(_ text: String) -> String {
        guard subtitles.filterSDH else { return text.trimmingCharacters(in: .whitespacesAndNewlines) }
        var result = text
        for pattern in [#"\[[^\]]*\]"#, #"\([^)]*\)"#, #"(?m)^\s*[-–]?\s*[A-Z][A-Z0-9 .'’-]{1,30}:\s*"#, #"(?m)^\s*♪.*♪?\s*$"#] {
            result = result.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        return result.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "-" }.joined(separator: "\n")
    }

    /// The Stage overlay's subtitle look (StagePlayerView's cueText) with the viewer's style.
    private func textView(_ lines: [AttributedString]) -> some View {
        let a = subtitles.appearance
        let size = CGFloat(a.fontSize) * 0.9
        let font: Font = a.fontName.trimmingCharacters(in: .whitespaces).isEmpty
            ? .system(size: size, weight: a.bold ? .bold : .semibold)
            : .custom(a.fontName, size: size).weight(a.bold ? .bold : .semibold)
        let joined = lines.dropFirst().reduce(lines[0]) { $0 + AttributedString("\n") + $1 }
        let border = Color(hex: a.borderColor)
        let outline = CGFloat(max(0, a.borderSize))
        return Text(joined)
            .font(font)
            .foregroundStyle(Color(hex: a.textColor))
            .multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true)
            .shadow(color: outline > 0 ? border : .clear, radius: 0, x: outline, y: outline)
            .shadow(color: outline > 0 ? border : .clear, radius: 0, x: -outline, y: -outline)
            .shadow(color: outline > 0 ? border : .clear, radius: 0, x: outline, y: -outline)
            .shadow(color: outline > 0 ? border : .clear, radius: 0, x: -outline, y: outline)
            .padding(.horizontal, 24).padding(.vertical, 10)
            .background(Color(hex: a.backgroundColor).opacity(min(1, max(0, a.backgroundOpacity))), in: RoundedRectangle(cornerRadius: 8))
            .padding(.bottom, subtitles.lifted ? 330 : 80 + CGFloat(100 - min(100, max(0, a.position))) * 6)
    }

    /// Image subtitles where the disc placed them: `position` is normalised against the
    /// subtitle canvas, mapped width-aligned and centred onto the picture.
    private func imageView(_ image: SubtitleImage) -> some View {
        let picture = pictureRect
        var canvas = picture
        if image.canvasSize.width > 0, image.canvasSize.height > 0 {
            canvas.size.height = picture.width * image.canvasSize.height / image.canvasSize.width
            canvas.origin.y = picture.midY - canvas.height / 2
        }
        let frame = CGRect(
            x: canvas.minX + image.position.minX * canvas.width, y: canvas.minY + image.position.minY * canvas.height,
            width: image.position.width * canvas.width, height: image.position.height * canvas.height
        )
        let lift: CGFloat = subtitles.lifted && frame.maxY > bounds.height - 330 ? frame.maxY - (bounds.height - 330) : 0
        return Image(decorative: image.cgImage, scale: 1)
            .resizable()
            .frame(width: max(1, frame.width), height: max(1, frame.height))
            .position(x: frame.midX, y: frame.midY - lift)
    }

    /// Where the picture lands in the view for the current aspect mode.
    private var pictureRect: CGRect {
        let full = CGRect(origin: .zero, size: bounds)
        let video = subtitles.videoSize
        guard video.width > 0, video.height > 0, bounds.width > 0, bounds.height > 0 else { return full }
        let fit = min(bounds.width / video.width, bounds.height / video.height)
        let fill = max(bounds.width / video.width, bounds.height / video.height)
        let scale: CGFloat
        switch subtitles.aspect {
        case .stretch: return full
        case .fit: scale = fit
        case .fill: scale = fill
        case .zoom: scale = fit * subtitles.zoom
        }
        let size = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }
}

/// The engine's one line per Profile 7 load ("DV P7 dual-layer route: taken (…)" or
/// "… not taken (<reason>), keeps …"), kept so the player's info can say why Dual-Layer
/// Composition was not used. Written from the engine's logging thread.
enum StageAetherDualLayerNote {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: String?

    static func reset() {
        lock.lock(); stored = nil; lock.unlock()
    }

    /// True when the line was the routing decision (the caller prints it in every build).
    static func record(_ line: String) -> Bool {
        guard let marker = line.range(of: "DV P7 dual-layer route: ") else { return false }
        let rest = line[marker.upperBound...]
        var reason: String?
        if rest.hasPrefix("not taken ("), let close = rest.range(of: "), ", options: .backwards) ?? rest.range(of: ")", options: .backwards) {
            reason = String(rest[rest.index(rest.startIndex, offsetBy: "not taken (".count)..<close.lowerBound])
        }
        lock.lock(); stored = reason; lock.unlock()
        return true
    }

    /// The engine found an empty enhancement layer (it only looks when Dual-Layer is asked for).
    static var isMEL: Bool {
        lock.lock(); defer { lock.unlock() }
        return stored?.contains("el_type=MEL") ?? false
    }

    /// The reason in the viewer's words; nil when the route was taken or nothing was logged.
    static var reason: String? {
        lock.lock(); let raw = stored; lock.unlock()
        guard let raw else { return nil }
        if raw.contains("el_type=MEL") { return "this title's enhancement layer is empty (MEL), so there is nothing to compose and nothing is lost" }
        if raw.contains("el_type unknown") { return "the enhancement layer's type could not be read from the file" }
        if raw.contains("own PID or track") { return "the enhancement layer is on a separate track that could not be joined" }
        if raw.contains("over the real-time budget") { return "too many pixels per second to compose in real time (4K up to 30 fps)" }
        if raw.contains("live or non-seekable") { return "the source is live or cannot seek" }
        if raw.contains("no hardware HEVC") { return "no hardware decoder for this stream" }
        if raw.contains("base-layer size unknown") { return "the picture size is unknown" }
        if raw.contains("AirPlay") { return "AirPlay video is in use" }
        if raw.contains("preferDualLayerDolbyVision is off") { return "it was off when this title started" }
        return raw
    }
}

