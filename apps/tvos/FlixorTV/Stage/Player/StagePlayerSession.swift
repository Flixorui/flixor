//
//  StagePlayerSession.swift
//  FlixorTV
//
//  One playback: the engine, where it is, its tracks and subtitles (embedded
//  and from Stremio subtitle addons), Plex progress and Trakt scrobbling, and
//  the addon resume hooks. The Mac's PlayerViewModel (+Tracks, +StreamLoading)
//  is the reference; markers, skipping and episodes are in
//  StagePlayerSession+Episodes.swift.
//

import AVFoundation
import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StagePlayerSession: ObservableObject {
    enum Phase: Equatable {
        case loading
        case playing
        /// Text without addresses (StageSourcesController.withoutAddresses).
        case failed(String)
    }

    // MARK: Published state

    @Published private(set) var item: MediaItem
    @Published private(set) var stream: StreamPlaybackItem?
    @Published var phase: Phase = .loading
    @Published private(set) var isPaused = false {
        didSet { if oldValue != isPaused { pauseChanged() } }
    }
    @Published private(set) var isBuffering = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var bufferedAhead: Double = 0
    @Published private(set) var rate: Float = 1

    @Published private(set) var audioTracks: [StageTrack] = []
    /// Embedded subtitle tracks (an added addon subtitle is listed under External).
    @Published private(set) var subtitleTracks: [StageTrack] = []
    @Published private(set) var externalSubtitles: [StremioSubtitleCandidate] = []
    @Published private(set) var selectedExternalId: String?
    @Published private(set) var loadingExternalId: String?
    /// Addon subtitle drawn by the overlay (engines that cannot add a file).
    @Published private(set) var overlayCueText: String?
    @Published private(set) var subtitleDelay: Double = 0
    @Published private(set) var audioDelay: Double = 0
    @Published private(set) var appearance = SubtitleAppearance.fromDefaults()
    @Published private(set) var filterSDH = UserDefaults.standard.subtitleFilterSDH
    @Published private(set) var aspect = UserDefaults.standard.playerAspectMode
    @Published private(set) var chapters: [PlayerChapter] = []
    @Published private(set) var availableQualities: [PlaybackQuality] = []
    /// Options > Dolby Vision for the playing file (empty: no row).
    @Published private(set) var dolbyVisionOptions: [StageDolbyVisionOption] = []
    @Published private(set) var dolbyVisionChoice: StageDolbyVisionChoice = .automatic
    @Published private(set) var selectedQuality: PlaybackQuality = .original
    /// The engine's own word for the selected quality's mode (AetherEngine: "Transcoded by Plex").
    @Published private(set) var playbackModeLabel: String?
    /// Background work shown under the spinner ("Finding a source for S1E2…").
    @Published var statusMessage: String?

    // Markers, skipping and episodes (StagePlayerSession+Episodes.swift).
    @Published var markers: [PlayerMarker] = []
    @Published var currentMarker: PlayerMarker?
    @Published var autoSkipCountdown: Int?
    @Published var nextEpisode: EpisodeMetadata?
    /// The episode before the playing one in its season (the Now Playing card's previous button).
    @Published var previousEpisode: EpisodeMetadata?
    @Published var nextCountdown: Int?
    @Published var isResolvingNextEpisode = false
    @Published var episodeSeasons: [Int] = []
    @Published var episodeSeason: Int?
    @Published var seasonEpisodes: [EpisodeMetadata] = []
    @Published var isLoadingEpisodes = false

    // MARK: Wiring

    private(set) var engine: any StagePlaybackEngine
    /// Leaves the player (set by the screen).
    var onClose: (() -> Void)?
    /// Opens Choose a Source for a title or episode, leaving the player.
    var onOpenSources: ((StremioSourcesDestination) -> Void)?
    var onToast: ((String) -> Void)?

    let profile = TVProfileSettings.shared
    let scrobbler = TVTraktScrobbler.shared
    let progressReporter = TVPlaybackProgressReporter()
    let api = APIClient.shared

    var hasStarted = false
    var isClosed = false
    private var didApplyStart = false
    private var didApplyTracks = false
    private var scrobbleStarted = false
    private var externalCues: [SubtitleCue] = []
    /// Every line of the addon subtitle in use (Sync by Line).
    private var externalFileCues: [SubtitleCue] = []
    /// Lines mpv has shown from an embedded track (Sync by Line).
    @Published private(set) var observedCues: [SubtitleCue] = []
    @Published private(set) var zoomStep = UserDefaults.standard.playerZoomStep
    @Published private(set) var showStats = false
    @Published private(set) var stats: PerformanceStats?
    private var statsTimer: Timer?
    /// Options > Now Playing (StagePlayerInfo.swift), refreshed every second while playing.
    @Published private(set) var nowPlaying: StageNowPlaying?
    private var nowPlayingTimer: Timer?
    private var lastNowPlayingLog = ""
    /// Seconds actually played in this file (seeks and the resume jump do not count): a
    /// failure before any real playback is a failure to start.
    private(set) var playedSeconds: Double = 0
    private var lastTimeEvent: Double?
    var hasStartedPlaying: Bool { playedSeconds >= 1 }
    private var externalFiles: [URL] = []
    private var engineObservers: [NSObjectProtocol] = []
    private var subtitlesLifted = false

    // Used by the episodes extension.
    var plexMarkersSnapshot: [PlayerMarker] = []
    var communitySegments: [SkipSegment] = []
    var communityAwaitDuration = false
    var autoSkipTriggered: Set<String> = []
    var autoSkipTimer: Timer?
    var nextCountdownTimer: Timer?
    var countdownDismissed = false
    var lastCountdownCheck: Double?
    var nextPlexItem: MediaItem?
    var streamNextInfo: StreamEpisodeInfo?
    var nextSourceTask: Task<StreamEpisodeSourceOutcome, Never>?
    var nextSourceKey: String?
    var episodeTasks: [Task<Void, Never>] = []
    var plexSeasonKeys: [Int: String] = [:]
    // Dead-link recovery (StagePlayerSession+Recovery.swift).
    var recovery = StageStreamRecovery()

    // Another server's copy when this one fails (StagePlayerSession+Copies.swift).
    var knownCopies: [PlexCopy] = []
    var triedCopyKeys: Set<String> = []
    var isFindingCopy = false
    var copiesTask: Task<Void, Never>?
    /// The server a Plex title plays from, when the account shows several (Player Info).
    @Published var plexServerName: String?
    // X-Ray (StageXRay.swift).
    @Published var xray: XRayController?
    var xrayTask: Task<Void, Never>?
    var lastRecoveryTier: String?

    init(item: MediaItem) {
        self.item = item
        self.engine = StagePlaybackEngines.make(UserDefaults.standard.playerBackend)
        if let current = StageStreamSession.shared.currentStream, current.uri == item.id {
            stream = current
            externalSubtitles = current.externalSubtitles
        }
        rate = Float(profile.defaultPlaybackSpeed)
        bindEngine()
        // Settings changed elsewhere apply to the running player (the Mac's notification).
        engineObservers.append(NotificationCenter.default.addObserver(forName: .playbackEngineSettingsDidChange, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reloadEngineSettings() }
        })
    }

    deinit {
        engineObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    var capabilities: StageEngineCapabilities { engine.capabilities }
    var isStream: Bool { stream != nil }
    var isEpisode: Bool { item.type == "episode" }

    /// Plex rating key of the item, nil for addon sources.
    var ratingKey: String? {
        guard stream == nil else { return nil }
        if PlexRef.isPlex(item.id) { return PlexRef.scopedKey(of: item.id) }
        return PlexRef.isKey(item.id) ? item.id : nil
    }

    /// The id remembered track choices are stored under (the Mac's item.id).
    var preferenceMediaId: String { stream.map { "stream:\($0.contentKey)" } ?? item.id }

    var preferenceSeriesId: String? {
        if let stream { return StreamSeriesRef(item: stream)?.baseId }
        return showRatingKey
    }

    /// Plex show key (learnt from metadata while loading episodes).
    var showRatingKey: String?

    var effectiveDuration: Double {
        if duration > 0 { return duration }
        if let ms = item.duration, ms > 0 { return Double(ms) / 1000 }
        return 0
    }

    // MARK: Lifecycle

    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        resetRecoveryForUserLoad()
        StageNowPlayingCenter.shared.attach(self)
        load()
        loadTitleData()
        if UserDefaults.standard.showDebugInfo { setStatsShown(true) }
    }

    private func load() {
        phase = .loading
        didApplyStart = false
        didApplyTracks = false
        scrobbleStarted = false
        currentTime = 0
        duration = 0
        playedSeconds = 0
        lastTimeEvent = nil
        nowPlaying = nil
        lastNowPlayingLog = ""
        dolbyVisionOptions = []
        dolbyVisionChoice = .automatic
        let headers = Dictionary((stream?.headers ?? []).map { ($0.name, $0.value) }, uniquingKeysWith: { _, b in b })
        // Plex items come as "plex:<key>" (Details) or a bare rating key (Home's
        // Continue Watching); both engines resolve Plex only from "plex:<key>".
        let url = stream?.uri ?? ratingKey.map { PlexRef.id(ratingKey: $0) } ?? item.id
        let quality = PlaybackQuality.allCases.indices.contains(profile.defaultQuality) ? PlaybackQuality.allCases[profile.defaultQuality] : .original
        if let mpv = engine as? StageMPVEngine, stream == nil, quality != .original {
            Task {
                await mpv.controller.changeQuality(to: quality)
                engine.load(url, headers: headers)
                engine.play()
            }
        } else {
            engine.load(url, headers: headers)
            // mpv keeps "pause" across files (a lookup for the next episode paused it).
            engine.play()
        }
        isPaused = false
        if stream != nil { armLoadWatchdog() }
        AppLogger.shared.info("[Player] Loading \(stream != nil ? "addon source" : item.id) on \(engine.backend.rawValue)", data: headers.isEmpty ? nil : "with \(headers.count) request header(s)")
    }

    private func bindEngine() {
        engine.onEvent = { [weak self] event in self?.handle(event) }
    }

    /// Bumped when the engine is replaced, so the view asks the new one for its picture.
    @Published private(set) var engineGeneration = 0
    /// The session replaced AetherEngine with MPV (Now Playing says "MPV (fallback)").
    private(set) var engineFallbackUsed = false

    /// Called where the player would otherwise give up. AetherEngine is the
    /// default engine; a title it cannot start at all is tried once on MPV,
    /// which reads a few things it does not. True when that retry has begun.
    /// A failure after playback really started never switches engines.
    func fallBackToMPV(reason: String = "") -> Bool {
        guard engine.backend == .aether, !engineFallbackUsed, !isClosed else { return false }
        guard !hasStartedPlaying else {
            print("[Player] engine fallback: not used, aether failed after \(Int(playedSeconds)) s of playback")
            return false
        }
        engineFallbackUsed = true
        AppLogger.shared.warn("[Player] AetherEngine could not start this title; trying MPV", data: ["reason": reason])
        print("[Player] engine fallback: aether -> mpv (\(isStream ? "addon source" : "plex"); \(reason.isEmpty ? "failed to start" : reason))")
        engine.onEvent = nil
        engine.shutdown()
        engine = StagePlaybackEngines.make(.mpv)
        bindEngine()
        engineGeneration += 1
        statusMessage = nil
        onToast?("AetherEngine couldn't play this. Trying MPV.")
        resetRecoveryForUserLoad()
        load()
        return true
    }

    /// Tries the same source again (error card).
    func retry() {
        guard !isClosed else { return }
        resetRecoveryForUserLoad()
        load()
    }

    /// Leaves for good: final progress, Trakt stop, addon resume point.
    func close() {
        guard !isClosed else { return }
        isClosed = true
        cancelTimers()
        copiesTask?.cancel()
        stopXRay()
        statsTimer?.invalidate()
        statsTimer = nil
        nowPlayingTimer?.invalidate()
        nowPlayingTimer = nil
        let time = currentTime
        let total = effectiveDuration
        let key = ratingKey
        let reportsItself = engine.reportsPlexProgress
        if let stream { StageStreamSession.shared.finish(itemID: stream.uri, currentTime: time, duration: total) }
        Task { [scrobbler, progressReporter] in
            await scrobbler.stopScrobble(progress: total > 0 ? min(max(time / total * 100, 0), 100) : 0)
            if !reportsItself {
                await progressReporter.flush(ratingKey: key, currentTime: time, duration: total, state: "stopped")
            }
        }
        StageNowPlayingCenter.shared.detach(self)
        engine.shutdown()
        cleanupExternalFiles()
    }

    func cancelTimers() {
        recovery.cancelWatchdogs()
        autoSkipTimer?.invalidate(); autoSkipTimer = nil
        nextCountdownTimer?.invalidate(); nextCountdownTimer = nil
        nextSourceTask?.cancel()
        episodeTasks.forEach { $0.cancel() }
        episodeTasks = []
    }

    // MARK: Engine events

    private func handle(_ event: StageEngineEvent) {
        guard !isClosed else { return }
        switch event {
        case .loaded:
            if isStream { sourceStarted() }
            phase = .playing
            startNowPlayingUpdates()
            StageNowPlayingCenter.shared.loaded(self)
            audioRecoveryAttempts = 0
            audioRecoveryPending = false
            print("[Player] loaded: engine=\(engine.backend.shortName) \(StageAudioSession.summary)\(engine.debugValue("session-summary").map { " \($0)" } ?? "")")
            applyStartPosition()
            engine.setRate(rate)
            reloadEngineSettings()
            refreshTracks()
            chapters = engine.chapters
            availableQualities = engine.availableQualities
            selectedQuality = engine.selectedQuality
            playbackModeLabel = engine.playbackModeLabel
            refreshDolbyVisionOptions()
            applyTrackSelectionOnce()
            startScrobbleIfNeeded()
            startXRayIfNeeded()
        case .ended:
            if isStream, streamEndLooksInterrupted() {
                handleStreamFailure(early: !hasStartedPlaying)
            } else {
                Task { await self.playbackEnded() }
            }
        case .failed(let message):
            print("[Player] failed: engine=\(engine.backend.shortName) played=\(Int(playedSeconds))s \(StageSourcesController.withoutAddresses(message))")
            if isStream {
                lastFailureMessage = message
                handleStreamFailure(early: !hasStartedPlaying)
            } else if !fallBackToMPV(reason: StageSourcesController.withoutAddresses(message)),
                      !fallBackToAnotherCopy(reason: StageSourcesController.withoutAddresses(message)) {
                phase = .failed("Playback failed (\(StageSourcesController.withoutAddresses(message))).")
            }
        case .time(let time):
            guard time.isFinite else { return }
            if let last = lastTimeEvent, time > last, time - last < 2 { playedSeconds += time - last }
            lastTimeEvent = time
            currentTime = time
            if phase == .loading, time > 0, !recovery.isRecovering { phase = .playing }
            if time > 0, recovery.loadWatchdog != nil { sourceStarted() }
            if !didApplyStart, duration > 0 { applyStartPosition() }
            updateMarkers()
            updateNextCountdown()
            updateOverlayCue()
            reportProgress()
        case .duration(let total):
            duration = max(0, total)
            if !didApplyStart { applyStartPosition() }
            refreshCommunityMarkersIfNeeded()
        case .paused(let paused):
            if paused != isPaused { isPaused = paused }
        case .buffering(let buffering):
            isBuffering = buffering
            streamBuffering(buffering)
        case .buffered(let ahead):
            bufferedAhead = ahead
        case .tracksChanged:
            refreshTracks()
            recoverDroppedAudioIfNeeded()
        case .chaptersChanged:
            chapters = engine.chapters
        case .subtitleText(let text):
            recordShownCue(text)
        case .optionsChanged:
            refreshDolbyVisionOptions()
        case .notice(let text):
            onToast?(text)
        }
    }

    /// Trakt follows pause and resume.
    private func pauseChanged() {
        guard scrobbleStarted, !isClosed else { return }
        let paused = isPaused
        let progress = progressPercent
        Task { [scrobbler] in
            if paused { await scrobbler.pauseScrobble(progress: progress) } else { await scrobbler.resumeScrobble(progress: progress) }
        }
    }

    var progressPercent: Double {
        let total = effectiveDuration
        guard total > 0 else { return 0 }
        return min(max(currentTime / total * 100, 0), 100)
    }

    /// Addon sources start where the title was left (StageStreamSession); Plex
    /// items at their view offset, unless that is almost the end (the Mac starts
    /// over then).
    private func applyStartPosition() {
        // Only once the file has loaded: AVPlayer drops a seek made before it is ready.
        guard !didApplyStart, phase == .playing else { return }
        var start: Double?
        if let stream {
            start = StageStreamSession.shared.startPosition(forItemID: stream.uri)
        } else if let offset = item.viewOffset, offset > 5_000 {
            let seconds = Double(offset) / 1000
            let total = effectiveDuration
            guard total > 0 else { return }  // wait for the duration
            if seconds < total * 0.95 { start = seconds }
        }
        didApplyStart = true
        if let start, start > 0 {
            engine.seek(to: start)
            currentTime = start
        }
    }

    private func startScrobbleIfNeeded() {
        guard !scrobbleStarted, stream == nil, profile.traktScrobbleEnabled else { return }
        scrobbleStarted = true
        let item = item
        let progress = progressPercent
        Task { [scrobbler] in await scrobbler.startScrobble(for: item, initialProgress: progress) }
    }

    private func reportProgress() {
        // Not before the resume position is applied: a 0 s report would reset the server's offset.
        guard !engine.reportsPlexProgress, let key = ratingKey, didApplyStart, phase == .playing, currentTime > 1 else { return }
        let time = currentTime, total = effectiveDuration, state = isPaused ? "paused" : "playing"
        Task { [progressReporter] in
            await progressReporter.reportIfNeeded(ratingKey: key, currentTime: time, duration: total, state: state)
        }
    }

    func playbackEndedFromRecovery() async { await playbackEnded() }

    private func playbackEnded() async {
        let time = max(currentTime, effectiveDuration)
        let total = effectiveDuration
        if let stream { StageStreamSession.shared.finish(itemID: stream.uri, currentTime: time, duration: total) }
        await scrobbler.stopScrobble(progress: 100)
        scrobbleStarted = false
        if !engine.reportsPlexProgress {
            await progressReporter.flush(ratingKey: ratingKey, currentTime: time, duration: total, state: "stopped")
        }
        if stream == nil, profile.traktAutoSyncWatched {
            await TVTraktSyncCoordinator.shared.markWatchedIfNeeded(item: item)
        }
        if profile.autoPlayNext, nextEpisode != nil {
            playNext()
        } else {
            onClose?()
        }
    }

    // MARK: Transport

    func togglePause() {
        guard phase == .playing else { return }
        // Set first: AVKit reports the change synchronously.
        let pause = !isPaused
        isPaused = pause
        if pause { engine.pause() } else { engine.play() }
    }

    func seek(to seconds: Double) {
        let total = effectiveDuration
        let target = total > 0 ? min(max(0, seconds), max(0, total - 1)) : max(0, seconds)
        engine.seek(to: target)
        currentTime = target
        lastCountdownCheck = nil
    }

    func setRate(_ value: Float) {
        rate = value
        engine.setRate(value)
    }

    private func refreshDolbyVisionOptions() {
        dolbyVisionOptions = engine.dolbyVisionOptions
        dolbyVisionChoice = engine.dolbyVisionChoice
    }

    /// The Dolby Vision panel opened: the engine may look at the file for the rows' wording.
    func prepareDolbyVisionOptions() {
        engine.prepareDolbyVisionOptions()
    }

    /// Options > Dolby Vision: for this file only; the title reloads where it is.
    func changeDolbyVision(_ choice: StageDolbyVisionChoice) {
        guard choice != dolbyVisionChoice else { return }
        dolbyVisionChoice = choice
        phase = .loading
        engine.setDolbyVisionChoice(choice)
    }

    func changeQuality(_ quality: PlaybackQuality) {
        guard quality != selectedQuality else { return }
        selectedQuality = quality
        phase = .loading
        engine.changeQuality(quality)
    }

    // MARK: Tracks

    /// mpv deselects the audio track when it cannot open the audio output, and
    /// then plays silent. When that happens on a file that has audio, fall back
    /// to stereo output (see StageAudioSession) and select the track again.
    /// What mpv and the session report goes to the log each time.
    private var audioRecoveryAttempts = 0
    private var audioRecoveryPending = false
    private func recoverDroppedAudioIfNeeded() {
        guard engine.backend == .mpv, phase == .playing, !audioTracks.isEmpty, !audioRecoveryPending else { return }
        guard engine.debugValue("aid") == "no" else { return }
        let output = engine.debugValue("current-ao") ?? "none"
        AppLogger.shared.warn("[Player] no audio track selected", data: ["ao": output, "tracks": audioTracks.count, "session": StageAudioSession.summary, "attempt": audioRecoveryAttempts])
        print("[Player] audio dropped: ao=\(output) tracks=\(audioTracks.count) \(StageAudioSession.summary) attempt=\(audioRecoveryAttempts)")
        guard audioRecoveryAttempts < 3 else { return }
        audioRecoveryAttempts += 1
        audioRecoveryPending = true
        let attempt = audioRecoveryAttempts
        let track = audioTracks.first(where: \.isDefault) ?? audioTracks[0]
        StageAudioSession.fallBackToStereo()
        engine.setEngineOption("audio-channels", "stereo")
        // The route needs a moment to follow the new channel count.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: attempt == 1 ? 500_000_000 : 1_200_000_000)
            guard let self else { return }
            print("[Player] audio retry \(attempt): \(StageAudioSession.summary)")
            self.audioRecoveryPending = false
            self.engine.selectAudio(track.id)
        }
    }

    func refreshTracks() {
        audioTracks = engine.audioTracks
        subtitleTracks = engine.subtitleTracks.filter { !$0.isExternal }
        if selectedExternalId != nil, capabilities.externalSubtitleTracks,
           !engine.subtitleTracks.contains(where: { $0.isExternal && $0.isSelected }), loadingExternalId == nil {
            // An embedded track or Off was chosen in the engine.
            if subtitleTracks.contains(where: \.isSelected) { selectedExternalId = nil }
        }
    }

    var selectedSubtitleTrack: StageTrack? {
        selectedExternalId == nil ? subtitleTracks.first(where: \.isSelected) : nil
    }

    var subtitlesOff: Bool { selectedExternalId == nil && subtitleTracks.first(where: \.isSelected) == nil }

    /// The user picked an audio track: switch and remember its language.
    func selectAudio(_ track: StageTrack) {
        engine.selectAudio(track.id)
        rememberAudio(track.language)
        markAudioSelected(track.id)
    }

    func selectSubtitle(_ track: StageTrack) {
        clearExternal()
        observedCues = []
        engine.selectSubtitle(track.id)
        UserDefaults.standard.playerSubtitlesEnabled = true
        rememberSubtitle(track.language)
        subtitleTracks = subtitleTracks.map { var t = $0; t.isSelected = t.id == track.id; return t }
    }

    func subtitlesOffChosen() {
        clearExternal()
        engine.selectSubtitle(nil)
        UserDefaults.standard.playerSubtitlesEnabled = false
        rememberSubtitle("none")
        subtitleTracks = subtitleTracks.map { var t = $0; t.isSelected = false; return t }
    }

    private func markAudioSelected(_ id: String) {
        audioTracks = audioTracks.map { var t = $0; t.isSelected = t.id == id; return t }
    }

    /// Languages are stored normalised ("es", not "spa" or "es-ES"'s raw form) so a
    /// choice made on one engine is found on the other.
    private static func normalized(_ language: String) -> String {
        language == "none" ? language : (LanguageMatcher.parse(language)?.identifier ?? language)
    }

    private func rememberAudio(_ raw: String?) {
        guard let raw, !raw.isEmpty else { return }
        let language = Self.normalized(raw)
        TrackPreferenceService.shared.saveAudioPreference(for: preferenceMediaId, languageCode: language)
        if let series = preferenceSeriesId { TrackPreferenceService.shared.saveSeriesAudioPreference(for: series, languageCode: language) }
    }

    private func rememberSubtitle(_ raw: String?) {
        guard let raw, !raw.isEmpty else { return }
        let language = Self.normalized(raw)
        TrackPreferenceService.shared.saveSubtitlePreference(for: preferenceMediaId, languageCode: language)
        if let series = preferenceSeriesId { TrackPreferenceService.shared.saveSeriesSubtitlePreference(for: series, languageCode: language) }
    }

    /// Once per file: remembered choices for this title or show, then the
    /// preferred languages and automatic subtitle selection (the Mac's
    /// applyRememberedTrackPreferences + applyStreamTrackAutoSelectionIfNeeded).
    private func applyTrackSelectionOnce() {
        guard !didApplyTracks else { return }
        didApplyTracks = true
        refreshTracks()
        let service = TrackPreferenceService.shared
        var rememberedAudio = false
        var rememberedSubtitle = false

        // The Mac's per-title then per-show choice (no global "most used"), matched with
        // LanguageMatcher so "spa" (mpv) and "es" (AVKit) are the same language.
        let remember = UserDefaults.standard.rememberTrackSelections
        let rememberedAudioLanguage = remember
            ? (service.getAudioPreference(for: preferenceMediaId) ?? preferenceSeriesId.flatMap { service.getSeriesAudioPreference(for: $0) })
            : nil
        let audioCandidates = instantAudioTracks
        if let language = rememberedAudioLanguage,
           let index = LanguageMatcher.bestMatch(in: audioCandidates, preference: language, lang: { $0.language }, title: { $0.title }, isDefault: { $0.isDefault }) {
            if !audioCandidates[index].isSelected { engine.selectAudio(audioCandidates[index].id); markAudioSelected(audioCandidates[index].id) }
            rememberedAudio = true
        }
        let rememberedSubtitleLanguage = remember
            ? (service.getSubtitlePreference(for: preferenceMediaId) ?? preferenceSeriesId.flatMap { service.getSeriesSubtitlePreference(for: $0) })
            : nil
        if rememberedSubtitleLanguage == "none" {
            engine.selectSubtitle(nil)
            rememberedSubtitle = true
        } else if let language = rememberedSubtitleLanguage,
                  case let candidates = instantSubtitleTracks,
                  let index = LanguageMatcher.bestMatch(in: candidates, preference: language, lang: { $0.language }, title: { $0.title },
                                                        isForced: { $0.isForced }, isDefault: { $0.isDefault }) {
            engine.selectSubtitle(candidates[index].id)
            rememberedSubtitle = true
        }

        Task { await applyPreferredLanguages(skipAudio: rememberedAudio, skipSubtitles: rememberedSubtitle) }
    }

    private func applyPreferredLanguages(skipAudio: Bool, skipSubtitles: Bool) async {
        let defaults = UserDefaults.standard
        if !skipAudio {
            let audioAtStart = audioTracks.first(where: \.isSelected)?.id
            if let language = await resolvedPreferredAudioLanguage(),
               audioTracks.first(where: \.isSelected)?.id == audioAtStart,
               case let candidates = instantAudioTracks,
               let index = LanguageMatcher.bestMatch(in: candidates, preference: language, lang: { $0.language }, title: { $0.title }, isDefault: { $0.isDefault }),
               !candidates[index].isSelected {
                engine.selectAudio(candidates[index].id)
                markAudioSelected(candidates[index].id)
            }
        }
        guard !skipSubtitles, !isClosed else { return }
        // "Subtitles off" wins over automatic selection.
        if defaults.playerSubtitlesEnabled == false {
            engine.selectSubtitle(nil)
            refreshTracks()
            return
        }
        guard defaults.enableSubtitleAutoSelect else { return }
        let internalMatch = preferredInternalSubtitle()
        let externalMatch = preferredExternalSubtitle()
        // Plex: only embedded tracks, and only while subtitles are on.
        if stream == nil {
            if defaults.playerSubtitlesEnabled == true, let internalMatch, !internalMatch.isSelected { engine.selectSubtitle(internalMatch.id) }
            return
        }
        switch defaults.subtitleSourcePreference {
        case .external:
            if let externalMatch { await attachExternal(externalMatch, remember: false) } else if let internalMatch { engine.selectSubtitle(internalMatch.id) }
        case .internal, .any:
            if let internalMatch { engine.selectSubtitle(internalMatch.id) } else if let externalMatch { await attachExternal(externalMatch, remember: false) }
        }
        refreshTracks()
    }

    private func resolvedPreferredAudioLanguage() async -> String? {
        let preference = UserDefaults.standard.preferredAudioLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !preference.isEmpty else { return nil }
        guard preference.lowercased() == PlaybackLanguagePreference.original else { return preference }
        let item = item, stream = stream
        let lookup = Task { await OriginalLanguageResolver.shared.originalLanguage(for: item, stream: stream) }
        return await awaitResult(of: lookup, within: 4) ?? nil
    }

    /// Tracks the engine can switch to at once. Plex streams the file does not carry
    /// in this session (ids "plex-…") need the stream rebuilt, which automatic
    /// choices never trigger; the user can still pick them.
    private var instantSubtitleTracks: [StageTrack] { subtitleTracks.filter { !$0.id.hasPrefix("plex-") } }
    private var instantAudioTracks: [StageTrack] { audioTracks.filter { !$0.id.hasPrefix("plex-") } }

    private func preferredInternalSubtitle() -> StageTrack? {
        let subtitleTracks = instantSubtitleTracks
        let preferred = UserDefaults.standard.preferredSubtitleLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !preferred.isEmpty else { return subtitleTracks.first }
        return LanguageMatcher.bestMatch(
            in: subtitleTracks, preference: preferred, lang: { $0.language }, title: { $0.title },
            isForced: { $0.isForced }, isDefault: { $0.isDefault }
        ).map { subtitleTracks[$0] }
    }

    private func preferredExternalSubtitle() -> StremioSubtitleCandidate? {
        let preferred = UserDefaults.standard.preferredSubtitleLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !preferred.isEmpty else { return externalSubtitles.first }
        return LanguageMatcher.bestMatch(in: externalSubtitles, preference: preferred, lang: { $0.lang }, title: { _ in nil })
            .map { externalSubtitles[$0] }
    }

    // MARK: Addon subtitles

    func selectExternal(_ subtitle: StremioSubtitleCandidate) {
        Task { await attachExternal(subtitle, remember: true) }
    }

    /// Downloads the addon subtitle and loads it as a track (mpv), or parses it
    /// for the overlay to draw (AVKit).
    private func attachExternal(_ subtitle: StremioSubtitleCandidate, remember: Bool) async {
        guard let remote = URL(string: subtitle.url) else { return }
        loadingExternalId = subtitle.id
        defer { loadingExternalId = nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: remote)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                throw URLError(.badServerResponse)
            }
            guard !isClosed else { return }
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlixorTV-StremioSubs", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let ext = subtitle.format.flatMap { $0.isEmpty ? nil : $0 } ?? (remote.pathExtension.isEmpty ? "srt" : remote.pathExtension)
            let safeId = subtitle.id.replacingOccurrences(of: "/", with: "_")
            let file = folder.appendingPathComponent("\(safeId).\(ext)")
            try data.write(to: file, options: .atomic)
            clearExternal()
            externalFiles = [file]
            let title = "\(subtitle.lang.uppercased()) · \(subtitle.addonName ?? "Stremio")"
            let parsed = SubtitleCueParser.parse(SubtitleCueParser.decode(data) ?? "", formatHint: ext)
            externalFileCues = parsed
            externalCues = engine.addExternalSubtitle(file: file, title: title, language: subtitle.lang) ? [] : parsed
            observedCues = []
            selectedExternalId = subtitle.id
            subtitleTracks = subtitleTracks.map { var t = $0; t.isSelected = false; return t }
            if remember {
                UserDefaults.standard.playerSubtitlesEnabled = true
                rememberSubtitle(subtitle.lang)
            }
            AppLogger.shared.info("[Player] Addon subtitle loaded", data: ["language": subtitle.lang, "addon": subtitle.addonName ?? ""])
        } catch {
            onToast?("Couldn't load the \(LanguageMatcher.displayName(for: subtitle.lang)) subtitles")
            AppLogger.shared.error("[Player] Addon subtitle failed", data: ["error": error.localizedDescription])
        }
    }

    private func clearExternal() {
        guard selectedExternalId != nil || !externalFiles.isEmpty else { return }
        engine.removeExternalSubtitles()
        selectedExternalId = nil
        externalCues = []
        externalFileCues = []
        overlayCueText = nil
        cleanupExternalFiles()
    }

    private func cleanupExternalFiles() {
        externalFiles.forEach { try? FileManager.default.removeItem(at: $0) }
        externalFiles = []
    }

    private func updateOverlayCue() {
        guard !externalCues.isEmpty else {
            if overlayCueText != nil { overlayCueText = nil }
            return
        }
        let t = currentTime - subtitleDelay
        let text = externalCues.first { t >= $0.start && t <= $0.end }?.text
        if text != overlayCueText { overlayCueText = text }
    }

    // MARK: Sync and appearance

    func setSubtitleDelay(_ seconds: Double) {
        subtitleDelay = (seconds * 1000).rounded() / 1000
        engine.setSubtitleDelay(subtitleDelay)
        updateOverlayCue()
    }

    func setAudioDelay(_ seconds: Double) {
        audioDelay = min(2, max(-2, (seconds * 1000).rounded() / 1000))
        engine.setAudioDelay(audioDelay)
    }

    /// Saves one change to the profile's appearance (shared with Settings) and applies it.
    func updateAppearance(_ change: (inout SubtitleAppearance) -> Void) {
        var next = appearance
        change(&next)
        let defaults = UserDefaults.standard
        defaults.subtitleFontSize = next.fontSize
        defaults.subtitleFontName = next.fontName
        defaults.subtitleBold = next.bold
        defaults.subtitleTextColor = next.textColor
        defaults.subtitleBorderSize = next.borderSize
        defaults.subtitleBorderColor = next.borderColor
        defaults.subtitleBackgroundColor = next.backgroundColor
        defaults.subtitleBackgroundOpacity = next.backgroundOpacity
        defaults.subtitlePosition = next.position
        appearance = next
        engine.applySubtitleAppearance(next, filterSDH: filterSDH)
        if subtitlesLifted { engine.liftSubtitles(true, position: next.position) }
    }

    func setFilterSDH(_ on: Bool) {
        filterSDH = on
        UserDefaults.standard.subtitleFilterSDH = on
        if let mpv = engine as? StageMPVEngine { mpv.controller.setString("sub-filter-sdh", on ? "yes" : "no") } else { engine.applySubtitleAppearance(appearance, filterSDH: on) }
    }

    /// Subtitles move above the controls while they show (not saved).
    func liftSubtitles(_ lifted: Bool) {
        guard subtitlesLifted != lifted else { return }
        subtitlesLifted = lifted
        engine.liftSubtitles(lifted, position: appearance.position)
    }

    func setAspect(_ mode: PlayerAspectMode) {
        aspect = mode
        UserDefaults.standard.playerAspectMode = mode
        engine.applyAspect(mode, zoomStep: zoomStep)
    }

    /// The Mac's zoomIn: switches to Zoom at its first step, then steps in.
    func zoomIn() { setZoomStep(aspect != .zoom ? 0 : zoomStep + 1) }

    /// The Mac's zoomOut: stepping out of the first step returns to Fit.
    func zoomOut() {
        guard aspect == .zoom else { return }
        if zoomStep <= 0 { setAspect(.fit) } else { setZoomStep(zoomStep - 1) }
    }

    func setZoomStep(_ step: Int) {
        zoomStep = min(max(0, step), PlayerAspectMode.zoomFactors.count - 1)
        UserDefaults.standard.playerZoomStep = zoomStep
        setAspect(.zoom)
    }

    var zoomFactor: Double { PlayerAspectMode.zoomFactors[min(max(0, zoomStep), PlayerAspectMode.zoomFactors.count - 1)] }

    // MARK: Playback Stats

    /// The Mac's "Playback Stats" (per session; Settings > Player > Playback
    /// Statistics turns it on for new sessions).
    func setStatsShown(_ shown: Bool) {
        showStats = shown
        statsTimer?.invalidate()
        statsTimer = nil
        guard shown else { stats = nil; return }
        stats = engine.performanceStats()
        statsTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed else { return }
                self.stats = self.engine.performanceStats()
            }
        }
    }

    // MARK: Now Playing

    /// The last engine failure of an addon source (for the fallback's log line).
    var lastFailureMessage: String? {
        get { recovery.lastFailure }
        set { recovery.lastFailure = newValue }
    }

    private func startNowPlayingUpdates() {
        refreshNowPlaying()
        guard nowPlayingTimer == nil else { return }
        nowPlayingTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isClosed, self.phase == .playing else { return }
                self.refreshNowPlaying()
            }
        }
    }

    /// Re-reads what the engine plays; the console gets a line when the stable facts change.
    func refreshNowPlaying() {
        let info = makeNowPlaying()
        if info != nowPlaying { nowPlaying = info }
        // Logged once the picture size is known, then on each change (route, delivery, format).
        guard info.lines.contains(where: { $0.label == "Video" || $0.label == "Audio" }), info.logLine != lastNowPlayingLog else { return }
        lastNowPlayingLog = info.logLine
        print("[Player] now playing: \(info.logLine)")
    }

    // MARK: Sync by Line (the Mac's PlayerViewModel+SubtitleEngine)

    /// Where the line list comes from: the whole file (addon subtitles), lines
    /// already shown (embedded tracks in mpv), or nothing.
    var cueSource: SubtitleCueSource {
        if selectedExternalId != nil { return externalFileCues.isEmpty ? .none : .fullFile }
        if capabilities.liveSubtitleText, selectedSubtitleTrack != nil { return .observedOnly }
        return .none
    }

    /// Position in the subtitle's own timeline that is on screen now.
    var subtitleTimelinePosition: Double { currentTime - subtitleDelay }

    /// Up to five lines before now and five after (only shown ones for embedded tracks).
    func nearbySubtitleCues(before: Int = 5, after: Int = 5) -> [SubtitleCue] {
        let position = subtitleTimelinePosition
        switch cueSource {
        case .fullFile:
            let split = externalFileCues.firstIndex { $0.start > position } ?? externalFileCues.count
            return Array(externalFileCues[max(0, split - before)..<min(externalFileCues.count, split + after)])
        case .observedOnly:
            return Array(observedCues.filter { $0.start <= position + 0.5 }.suffix(before))
        case .none:
            return []
        }
    }

    var activeSubtitleCue: SubtitleCue? {
        let position = subtitleTimelinePosition
        let pool = cueSource == .fullFile ? externalFileCues : observedCues
        return pool.last { $0.start <= position && position < $0.end }
    }

    /// Sets the offset so this line appears right now.
    func syncSubtitle(to cue: SubtitleCue) {
        let position = engine.debugValue("time-pos").flatMap(Double.init) ?? currentTime
        setSubtitleDelay(min(3600, max(-3600, position - cue.start)))
    }

    /// Records a line the engine just showed (embedded tracks expose no cue list).
    private func recordShownCue(_ raw: String) {
        let text = SubtitleCueParser.cleanMarkup(raw)
        guard !text.isEmpty, capabilities.liveSubtitleText, selectedExternalId == nil,
              let start = engine.debugValue("sub-start").flatMap(Double.init) else { return }
        let delay = engine.debugValue("sub-delay").flatMap(Double.init) ?? 0
        let now = engine.debugValue("time-pos").flatMap(Double.init) ?? currentTime
        // sub-start is in the subtitle timeline or already shifted, depending on mpv.
        let shifted = delay != 0 && abs(start - now) < abs(start + delay - now)
        let cueStart = shifted ? start - delay : start
        let end = engine.debugValue("sub-end").flatMap(Double.init).map { shifted ? $0 - delay : $0 } ?? cueStart + 2
        if let last = observedCues.last, last.text == text, abs(last.start - cueStart) < 0.05 { return }
        var cues = observedCues.filter { !(abs($0.start - cueStart) < 0.05 && $0.text == text) }
        cues.append(SubtitleCue(start: cueStart, end: end, text: text))
        cues.sort { $0.start < $1.start }
        observedCues = Array(cues.suffix(50))
    }

    /// Re-reads appearance, SDH filter and aspect (file loaded, or Settings changed them).
    func reloadEngineSettings() {
        let defaults = UserDefaults.standard
        appearance = SubtitleAppearance.fromDefaults()
        filterSDH = defaults.subtitleFilterSDH
        aspect = defaults.playerAspectMode
        engine.applySubtitleAppearance(appearance, filterSDH: filterSDH)
        if subtitlesLifted { engine.liftSubtitles(true, position: appearance.position) }
        engine.applyAspect(aspect, zoomStep: zoomStep)
        if subtitleDelay != 0 { engine.setSubtitleDelay(subtitleDelay) }
        if audioDelay != 0 { engine.setAudioDelay(audioDelay) }
    }

    // MARK: Switching what plays

    /// Replaces the playing item in this player (next episode, an episode from
    /// the list, another source). Progress for the old one is saved first.
    func replace(with newItem: MediaItem, stream newStream: StreamPlaybackItem?, fromRecovery: Bool = false) {
        if !fromRecovery { resetRecoveryForUserLoad() }
        let time = currentTime, total = effectiveDuration, key = ratingKey
        if let stream { StageStreamSession.shared.finish(itemID: stream.uri, currentTime: time, duration: total) }
        let reportsItself = engine.reportsPlexProgress
        Task { [scrobbler, progressReporter] in
            await scrobbler.stopScrobble(progress: total > 0 ? min(time / total * 100, 100) : 0)
            if !reportsItself { await progressReporter.flush(ratingKey: key, currentTime: time, duration: total, state: "stopped") }
        }
        cancelTimers()
        clearExternal()
        if let newStream { StageStreamSession.shared.begin(newStream) }
        let sameTitle = newStream != nil && newStream?.contentKey == stream?.contentKey
        item = newItem
        stream = newStream
        externalSubtitles = newStream?.externalSubtitles ?? []
        subtitleDelay = 0
        audioDelay = 0
        nextCountdown = nil
        if !fromRecovery { statusMessage = nil }
        if !sameTitle {
            markers = []
            currentMarker = nil
            plexMarkersSnapshot = []
            communitySegments = []
            nextEpisode = nil
            previousEpisode = nil
            nextPlexItem = nil
            streamNextInfo = nil
            countdownDismissed = false
            autoSkipTriggered = []
        }
        load()
        if !sameTitle { loadTitleData() }
    }

    /// Another addon source of the same title, from where this one is (the Mac's
    /// replaceCurrentStremioSource).
    func switchSource(_ source: StremioPlayableStream) {
        guard let current = stream, let uri = source.url, uri != current.uri else { return }
        var headers = source.headers ?? [:]
        for (key, value) in source.behaviorHints?.proxyHeaders?.request ?? [:] { headers[key] = value }
        let replacement = StreamPlaybackItem(
            id: "stremio-\(current.contentKey)-\(source.id)", provider: .stremio, uri: uri,
            headers: headers.keys.sorted().map { HTTPHeaderField(name: $0, value: headers[$0] ?? "") },
            title: current.title, showTitle: current.showTitle, mediaType: current.mediaType, contentKey: current.contentKey,
            imdbId: current.imdbId, tmdbId: current.tmdbId, seasonNumber: current.seasonNumber, episodeNumber: current.episodeNumber,
            episodeTitle: current.episodeTitle, backdropURL: current.backdropURL, posterURL: current.posterURL,
            streamLabel: source.title ?? source.name ?? current.streamLabel, addonId: source.addonId, addonName: source.addonName,
            availableStreams: current.availableStreams, externalSubtitles: current.externalSubtitles,
            resumePositionMs: Int(currentTime * 1000)
        )
        replace(with: Self.mediaItem(for: replacement), stream: replacement)
    }

    /// The MediaItem the player shows for an addon source (as playStream builds it).
    static func mediaItem(for stream: StreamPlaybackItem) -> MediaItem {
        MediaItem(
            id: stream.uri, title: stream.title, type: stream.mediaType == .movie ? "movie" : "episode",
            thumb: stream.posterURL, art: stream.backdropURL, year: nil, rating: nil, duration: nil,
            viewOffset: stream.resumePositionMs, summary: nil, grandparentTitle: stream.showTitle,
            grandparentThumb: stream.posterURL, grandparentArt: stream.backdropURL,
            parentIndex: stream.seasonNumber, index: stream.episodeNumber
        )
    }

    /// Choose a Source for the title playing now (error card, "Sources").
    func openSourcesForCurrentTitle() {
        guard let current = stream, let identity = StreamRecoveryService.identity(for: current, source: "player") else { return }
        let destination = StremioSourcesDestination(
            identity: identity,
            title: current.mediaType == .episode ? (current.showTitle ?? current.title) : current.title,
            backdropURL: current.backdropURL, posterURL: current.posterURL, mediaType: current.mediaType,
            imdbId: identity.imdbId, tmdbId: identity.tmdbId, seasonNumber: current.seasonNumber,
            episodeNumber: current.episodeNumber, episodeTitle: current.episodeTitle
        )
        onOpenSources?(destination)
    }

    /// For the focus readout in the UI tests: what the engine really has selected.
    var engineSummary: String {
        let aid = engine.debugValue("aid") ?? "-"
        let sid = engine.debugValue("sid") ?? "-"
        var parts = ["aid=\(aid.replacingOccurrences(of: " ", with: "_"))", "sid=\(sid.replacingOccurrences(of: " ", with: "_"))"]
        if let ext = selectedExternalId { parts.append("ext=\(ext.replacingOccurrences(of: " ", with: "_"))") }
        if overlayCueText != nil { parts.append("cue=on") }
        if recovery.attempts > 0 { parts.append("recovery=\(recovery.attempts)\(lastRecoveryTier.map { ":\($0)" } ?? "")") }
        if let engineDelay = engine.debugValue("sub-delay").flatMap(Double.init), engineDelay != 0 {
            parts.append("subdelay=\(Int((engineDelay * 1000).rounded()))")
        } else if subtitleDelay != 0 {
            parts.append("subdelay=\(Int(subtitleDelay * 1000))")
        }
        if let pos = engine.debugValue("sub-pos") { parts.append("subpos=\(pos)") }
        if let mode = engine.debugValue("playback-mode") { parts.append(mode) }
        let speed = engine.debugValue("speed").flatMap(Double.init).map { String(format: "%g", $0) } ?? String(format: "%g", rate)
        parts.append("rate=\(speed)")
        return parts.joined(separator: " ")
    }
}
