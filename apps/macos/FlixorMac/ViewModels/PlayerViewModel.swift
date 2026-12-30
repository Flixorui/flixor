//
//  PlayerViewModel.swift
//  FlixorMac
//
//  Video player view model (MPV playback engine)
//

import Foundation
import SwiftUI
import Combine
import MediaPlayer

@MainActor
class PlayerViewModel: ObservableObject {
    enum SourceKind {
        case plex
        case offline
        case stream
    }

    // MARK: - Published Properties

    @Published var isPlaying = false
    /// Playback position, updated about 4 times a second. Not published: views that
    /// show it observe `playbackClock`. For the exact position use
    /// `playbackEngine?.currentTimePosition`.
    var currentTime: TimeInterval = 0 {
        didSet {
            if playbackClock.time != currentTime { playbackClock.time = currentTime }
        }
    }
    let playbackClock = PlaybackClock()
    @Published var duration: TimeInterval = 0 {
        didSet { invalidateNextEpisodeTrigger() }
    }
    @Published var isLoading = true
    @Published var isChangingQuality = false
    @Published var error: String?
    @Published var volume: Float = 1.0
    @Published var isMuted = false
    @Published var isFullScreen = false
    @Published var playbackSpeed: Float = 1.0

    /// The picture is held up by the network (not the first load).
    @Published var isBuffering = false
    /// This title could be played with MPV instead (see PlayerViewModel+EngineSwitch.swift).
    @Published var offersMPV = false
    /// A line over the picture for a few seconds.
    @Published var notice: String?
    var noticeTask: Task<Void, Never>?

    // Stream info
    @Published var streamURL: URL?
    @Published var selectedQuality: PlaybackQuality = .original

    // Source media info
    @Published var sourceWidth: Int? = nil
    @Published var sourceHeight: Int? = nil

    // Computed: Available qualities filtered by source resolution
    var availableQualities: [PlaybackQuality] {
        return PlaybackQuality.availableQualities(sourceWidth: sourceWidth)
    }

    // MPV Track info (audio/subtitle)
    @Published var availableAudioTracks: [PlayerTrack] = []
    @Published var availableSubtitleTracks: [PlayerTrack] = []
    @Published var availableExternalSubtitleOptions: [StremioSubtitleCandidate] = []
    @Published var availableStremioSources: [StremioPlayableStream] = []
    @Published var currentAudioTrackId: Int? = nil
    @Published var currentSubtitleTrackId: Int? = nil
    @Published var selectedExternalSubtitleId: String? = nil
    @Published var currentStremioSourceId: String? = nil
    /// The subtitle file on its way, and the last one that didn't arrive (its id, or a Plex track's).
    @Published var loadingSubtitleId: String?
    @Published var failedSubtitleId: String?
    var externalSubtitleTitle: String?
    var externalSubtitleLanguage: String?

    // Subtitle preference (persisted)
    var subtitlesEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: "playerSubtitlesEnabled") }
        set { UserDefaults.standard.set(newValue, forKey: "playerSubtitlesEnabled") }
    }

    // Performance overlay
    @Published var showPerformanceOverlay = false
    /// Held by `statsModel`, which only the stats overlay observes.
    var performanceStats: PerformanceStats? {
        get { statsModel.stats }
        set { statsModel.stats = newValue }
    }
    let statsModel = PlaybackStatsModel()
    var performanceStatsTimer: Timer?

    // Chapter navigation
    @Published var chapters: [PlayerChapter] = [] {
        didSet { invalidateNextEpisodeTrigger() }
    }
    @Published var currentChapterIndex: Int?

    // Subtitle styling (persisted)
    @Published var subtitleFontSize: Int = UserDefaults.standard.integer(forKey: "subtitleFontSize") == 0 ? 55 : UserDefaults.standard.integer(forKey: "subtitleFontSize")
    @Published var subtitleBorderSize: Double = UserDefaults.standard.double(forKey: "subtitleBorderSize") == 0 ? 3.0 : UserDefaults.standard.double(forKey: "subtitleBorderSize")
    @Published var subtitleBackgroundOpacity: Double = UserDefaults.standard.double(forKey: "subtitleBackgroundOpacity")

    // Audio/Subtitle sync offset
    @Published var audioDelay: Double = 0.0
    @Published var subtitleDelay: Double = 0.0

    // Markers (intro/credits) - no high-frequency updates
    @Published var markers: [PlayerMarker] = [] {
        didSet { invalidateNextEpisodeTrigger() }
    }
    @Published var currentMarker: PlayerMarker? = nil

    // Auto-skip state
    var autoSkipTriggeredMarkers: Set<String> = []
    var autoSkipTimer: Timer?
    @Published var autoSkipCountdown: Int? = nil  // Countdown seconds shown to user

    // Next episode & season episodes
    @Published var nextEpisode: EpisodeMetadata? = nil {
        didSet { invalidateNextEpisodeTrigger() }
    }
    @Published var previousEpisode: EpisodeMetadata?
    @Published var seasonEpisodes: [EpisodeMetadata] = []
    @Published var nextEpisodeCountdown: Int? = nil
    var nextEpisodeCountdownTimer: Timer?
    /// The user cancelled the countdown. It stays off until they seek back before
    /// the trigger point or a new title loads.
    var nextEpisodeCountdownDismissed = false
    /// Cached countdown trigger point, rebuilt when markers, chapters or duration change.
    var nextEpisodeTrigger: NextEpisodeTriggerPoint?
    /// Playback position of the last countdown check (checked about once a second).
    var lastNextEpisodeCheckTime: TimeInterval?
    /// `start()` ran.
    private(set) var hasStarted = false
    /// Trailing progress report after seeks (see `seek(to:)`).
    var seekProgressReportTask: Task<Void, Never>?

    // MARK: - Stream engine state (skip segments, stream next-episode, source recovery)
    // New stored properties for that work go directly below this line.

    // Episode panel (season browsing) and the in-player sources list.
    @Published var episodeBrowserSeasons: [Int] = []
    @Published var episodeBrowserSeason: Int? = nil
    @Published var episodeBrowserEpisodes: [EpisodeMetadata] = []
    @Published var isLoadingEpisodeBrowser = false
    @Published var isLoadingStreamSources = false
    var episodeBrowserPlexSeasonKeys: [Int: String] = [:]
    var episodeBrowserTask: Task<Void, Never>?
    var streamSourcesRefreshedKey: String?
    var nextEpisodeWaitTask: Task<Void, Never>?

    /// Community skip segments (IntroDB / AniSkip / Anime-Skip) for the current item;
    /// merged into `markers` for types Plex didn't provide.
    @Published var communitySkipSegments: [SkipSegment] = []
    /// Plex markers as fetched, so community data only fills missing types.
    var plexMarkersSnapshot: [PlayerMarker] = []
    /// Open-ended community segments that become markers once the duration is known.
    var communityMarkersAwaitDuration = false
    var skipSegmentsTask: Task<Void, Never>?
    /// Content key the stream skip segments / next-episode data were loaded for.
    var streamEngineContentKey: String?

    // Next episode for addon streams
    var streamNextEpisodeTask: Task<Void, Never>?
    var streamNextEpisodeInfo: StreamEpisodeInfo?
    var streamSeasonEpisodeInfos: [StreamEpisodeInfo] = []
    /// Prefetched source lookup for the next episode, keyed by "season:episode".
    var nextEpisodeSourceTask: Task<StreamEpisodeSourceOutcome, Never>?
    var nextEpisodeSourceKey: String?
    @Published var isResolvingNextEpisode = false
    /// Opens the Stremio sources picker for an episode/title. Wired by the player
    /// view; used when no source can be picked automatically.
    var onOpenStremioSources: ((StremioSourcesDestination) -> Void)?
    /// Set when the user has to pick a source (next episode couldn't be resolved,
    /// or recovery gave up). The error overlay can offer "Choose another source",
    /// which calls `openSourcesPicker()`.
    @Published var sourcesPickerDestination: StremioSourcesDestination?

    // Dead-link recovery for addon streams
    /// Background work status (recovering a source, finding the next episode's source).
    @Published var streamEngineStatus: StreamEngineStatus?
    /// True after recovery gave up; the error overlay should offer "Choose another source".
    @Published var streamRecoveryFailed = false
    var streamRecoveryAttempts = 0
    let maxStreamRecoveryAttempts = 2
    var isPerformingStreamRecovery = false
    var streamLoadWatchdog: Task<Void, Never>?
    var streamStallWatchdog: Task<Void, Never>?
    var failedStreamURLs: Set<String> = []
    /// Sources re-fetched during recovery (fetched once per playback).
    var streamRecoveryResults: [StremioAddonStreamResult]?

    /// The player view is going away: nothing may schedule hiding the cursor.
    /// Lives here, not in @State, so it still reads true after the view is gone.
    var isLeavingPlayer = false

    // Playback metadata
    @Published var item: MediaItem
    /// This title plays with another player than the one chosen in Settings.
    var engineOverride: PlayerBackend?
    @Published var playbackEngine: PlaybackEngine?
    @Published var thumbnailGenerator: MPVThumbnailGenerator?
    /// X-Ray (who's in each scene) for the playing title; nil when off or unavailable.
    @Published var xray: XRayController?
    var xrayIdentityTask: Task<Void, Never>?
    let api = APIClient.shared

    private(set) var offlineFilePath: String?
    var streamPlaybackItem: StreamPlaybackItem?
    var externalSubtitleTempFiles: [URL] = []

    var sourceKind: SourceKind {
        if streamPlaybackItem != nil { return .stream }
        if offlineFilePath != nil { return .offline }
        return .plex
    }

    // Progress tracking
    var progressTimer: Timer?
    var lastReportedProgress: TimeInterval = 0
    var initialSeekApplied = false
    var serverResumeSeconds: TimeInterval?
    var forcedResumeSeconds: TimeInterval?
    /// `forcedResumeSeconds` continues a running playback (source recovery or
    /// switch), so the "almost finished, restart" rule doesn't apply to it.
    var forcedResumeIsExact = false

    // MPV error detection
    var fileStartTime: Date?
    var directPlayRetryCount: Int = 0

    // Plex (see PlayerViewModel+PlexLoading.swift)
    var plexSource: PlexPlaybackSource?
    var plexFile: PlexTitleFile?
    @Published var plexDelivery: PlexDelivery?
    var plexSession: PlexStreamSession?
    /// Set once the original file has failed: Plex streams this title.
    var plexStreamReason: String?
    /// The title whose markers and episodes are loaded.
    var plexExtrasKey: String?
    /// Copies of this title that failed.
    var triedCopies: Set<String> = []
    var isRecoveringPlex = false
    var plexStallWatchdog: Task<Void, Never>?
    /// The next file is being looked up; what the engine reports is still about the old one.
    var isPreparingLoad = false
    var currentURLIsHLS: Bool = false
    var isTranscoding: Bool { sourceKind == .plex && plexDelivery?.mode == .transcode }
    // The server's track ids: in the stream it makes, and the text file shown over the picture.
    var plexStreamAudio: Int?
    var plexStreamSubtitle: Int?
    var plexSubtitleFile: Int?
    var plexSubtitleToAttach: PlexTitleFile.Track?

    // Reopening a title (see PlayerViewModel+EngineSwitch.swift)
    var carriedTracks: CarriedTracks?
    var startsPaused = false

    // Trakt scrobbling
    let scrobbler = TraktScrobbler.shared
    var scrobbleStarted = false

    // Stremio resume/cache
    let streamCache = StremioStreamCache.shared
    let resumeStore = StremioResumeStore.shared

    // Navigation callback for next episode
    var onPlayNext: ((PlayerDestination) -> Void)?

    // Display sleep prevention
    var displaySleepAssertion: NSObjectProtocol?
    var remoteCommandTargets: [(MPRemoteCommand, Any)] = []

    // MARK: - Playback engine state (tracks, subtitles, aspect, speed, HDR, network)
    // New stored properties for that work go directly below this line.
    // Aspect mode (see PlayerViewModel+Aspect.swift)
    @Published var aspectMode: PlayerAspectMode = UserDefaults.standard.playerAspectMode
    @Published var zoomStep: Int = UserDefaults.standard.playerZoomStep
    // Hold-to-speed-up (see PlayerViewModel+Controls.swift)
    @Published var isSpeedBoostActive = false
    var speedBeforeBoost: Float?
    // Subtitle cues for cue-based sync (see PlayerViewModel+SubtitleEngine.swift)
    @Published var subtitleCues: [SubtitleCue] = []
    @Published var recentSubtitleCues: [SubtitleCue] = []
    /// Cues collected from embedded tracks; copied to `recentSubtitleCues` only while
    /// the sync panel is open, so a shown cue doesn't redraw the player.
    var observedSubtitleCues: [SubtitleCue] = []
    var isSubtitleSyncPanelOpen = false {
        didSet {
            if isSubtitleSyncPanelOpen { recentSubtitleCues = observedSubtitleCues }
        }
    }
    @Published var subtitleCueSource: SubtitleCueSource = .none {
        didSet { updateSubtitleCueObservation() }
    }
    @Published var subtitleFilterSDH: Bool = UserDefaults.standard.subtitleFilterSDH
    @Published var subtitleAppearance: SubtitleAppearance = SubtitleAppearance.fromDefaults()
    var subtitleCueLoadTask: Task<Void, Never>?
    /// An external subtitle file is being loaded; cues are observed meanwhile in case it fails.
    var isLoadingSubtitleCueFile = false
    var subtitleCueFilePath: String?
    var subtitleCueTrackId: Int?
    var subtitleHashTask: Task<Void, Never>?
    var subtitleHashLookupURL: String?
    var languageSelectionTask: Task<Void, Never>?
    let engineObservers = PlaybackEngineObserverBag()


    init(item: MediaItem) {
        self.item = item
    }

    /// Starts loading and registers Now Playing. Called once by the player view when
    /// it appears; the initializers do no work, so a view model SwiftUI builds and
    /// throws away never starts a load.
    func start() {
        guard !hasStarted else { return }
        hasStarted = true
        #if FLIXOR_PLAYER_TEST
        PlayerTestHarness.viewModel = self
        #endif
        if sourceKind == .plex { selectedQuality = UserDefaults.standard.plexDefaultQuality }
        setupPlayer()
        setupNowPlayingInfo()
        if UserDefaults.standard.showsPlaybackStatsAtStart, !showPerformanceOverlay { togglePerformanceOverlay() }
    }

    /// Initialize for offline playback from a local file
    init(offlineFilePath: String, title: String) {
        // Create a minimal MediaItem for offline playback
        self.item = MediaItem(
            id: "offline",
            title: title,
            type: "movie",
            thumb: nil,
            art: nil,
            year: nil,
            rating: nil,
            duration: nil,
            viewOffset: nil,
            summary: nil,
            grandparentTitle: nil,
            grandparentThumb: nil,
            grandparentArt: nil,
            grandparentRatingKey: nil,
            parentIndex: nil,
            index: nil,
            parentRatingKey: nil,
            parentTitle: nil,
            leafCount: nil,
            viewedLeafCount: nil
        )

        self.offlineFilePath = offlineFilePath
    }

    init(streamItem: StreamPlaybackItem) {
        self.item = MediaItem(
            id: "stream:\(streamItem.contentKey)",
            title: streamItem.mediaType == .episode ? (streamItem.episodeTitle ?? streamItem.title) : streamItem.title,
            type: streamItem.mediaType == .movie ? "movie" : "episode",
            thumb: streamItem.posterURL,
            art: streamItem.backdropURL,
            year: nil,
            rating: nil,
            duration: nil,
            viewOffset: streamItem.resumePositionMs,
            summary: nil,
            grandparentTitle: streamItem.mediaType == .episode ? (streamItem.showTitle ?? streamItem.title) : nil,
            grandparentThumb: streamItem.posterURL,
            grandparentArt: streamItem.backdropURL,
            grandparentRatingKey: nil,
            parentIndex: streamItem.seasonNumber,
            index: streamItem.episodeNumber,
            parentRatingKey: nil,
            parentTitle: nil,
            leafCount: nil,
            viewedLeafCount: nil
        )
        self.streamPlaybackItem = streamItem
        self.availableExternalSubtitleOptions = streamItem.externalSubtitles
        self.availableStremioSources = streamItem.availableStreams
        self.currentStremioSourceId = streamItem.availableStreams.first(where: { $0.url == streamItem.uri && $0.addonId == streamItem.addonId })?.id
        self.forcedResumeSeconds = TimeInterval(streamItem.resumePositionMs ?? 0) / 1000.0
    }

    /// Plays the downloaded file.
    func loadOfflineFile() {
        guard let offlineFilePath else { return }
        let address = offlineFilePath.hasPrefix("file://") ? offlineFilePath : "file://\(offlineFilePath)"
        isLoading = true
        Task { @MainActor in
            // The engine is ready once its view is in a window
            guard let engine = self.playbackEngine, await engine.waitUntilInitialized() else {
                self.failPlayback(String(localized: "The player couldn’t start"))
                return
            }
            engine.loadFile(address, headers: nil, startAt: startPosition)
            engine.play()
            self.startProgressTracking()
        }
    }

    deinit {
        // Cleanup synchronously in deinit
        progressTimer?.invalidate()
        progressTimer = nil
        autoSkipTimer?.invalidate()
        autoSkipTimer = nil
        nextEpisodeCountdownTimer?.invalidate()
        nextEpisodeCountdownTimer = nil
        externalSubtitleTempFiles.forEach { url in
            try? FileManager.default.removeItem(at: url)
        }
        externalSubtitleTempFiles.removeAll()

        // Clean up display sleep assertion
        #if os(macOS)
        if let activity = displaySleepAssertion {
            ProcessInfo.processInfo.endActivity(activity)
            displaySleepAssertion = nil
        }
        #endif

        print("🧹 [Player] Cleaned up")
    }

    // MARK: - Player Setup

    private func setupPlayer() {
        Task {
            switch sourceKind {
            case .plex:
                await fetchServerResumeOffset()
                setupPlaybackEngine()
                await loadStreamURL()
                announceDelivery()
            case .offline:
                setupPlaybackEngine()
                loadOfflineFile()
            case .stream:
                setupPlaybackEngine()
                if let streamPlaybackItem {
                    await loadExternalStream(streamPlaybackItem)
                }
            }
        }
    }

    func setupPlaybackEngine() {
        let controller = (engineOverride ?? UserDefaults.standard.playerBackend).makeEngine()
        print("🎬 [Player] Playing with \(controller.backend.rawValue)")

        let controllerName = controller.backend.rawValue

        // Setup property change callback
        // The controller calls back on the main thread (time-pos about 4 times a second).
        controller.onChange = { [weak self] change in
            Self.runOnMain { [weak self] in
                guard let self = self else { return }
                switch change {
                case .position(let time):
                    guard let time else { return }
                    self.currentTime = time
                    self.playbackClock.buffered = self.playbackEngine?.bufferedPosition
                    // Check for markers whenever time updates
                    self.updateCurrentMarker()
                    // Update next episode countdown
                    self.updateNextEpisodeCountdown()
                case .duration(let duration):
                    guard let duration else { return }
                    self.duration = duration
                    // Apply initial seek after duration is available
                    self.applyInitialSeekIfNeeded()
                case .paused(let paused):
                    self.isPlaying = !paused
                case .tracks:
                    // Tracks the engine added or reselected (external subtitles, selection)
                    self.refreshTrackListsFromEngine()
                case .buffering(let buffering):
                    self.isBuffering = buffering
                    self.handleStreamBuffering(buffering)
                    self.handlePlexBuffering(buffering)
                case .volume(let volume):
                    self.volume = Float(volume / 100.0)
                case .muted(let muted):
                    self.isMuted = muted
                }
            }
        }

        // Setup event callback
        controller.onEvent = { [weak self] event in
            Self.runOnMain { [weak self] in
                guard let self = self else { return }
                print("🎯 [Player] \(controllerName) event: \(event)")
                switch event {
                case .fileStarted:
                    self.isBuffering = false
                    self.fileStartTime = Date()
                case .fileLoaded:
                    self.isLoading = false
                    self.applyInitialSeekIfNeeded()
                    // Load available tracks
                    self.loadTracks()
                    // What was on before a reload, else the choices remembered for this title or show
                    let remembered: (audio: Bool, subtitle: Bool)
                    if let carried = self.applyCarriedTracks() {
                        remembered = carried
                    } else if self.sourceKind == .plex, self.currentURLIsHLS {
                        self.attachChosenPlexSubtitle()
                        remembered = (true, true)
                    } else {
                        remembered = self.applyRememberedTrackPreferences()
                    }
                    // Load chapters
                    self.loadChapters()
                    // Apply subtitle styling from persisted settings
                    self.applySubtitleStyling()
                    if self.sourceKind == .stream {
                        Task {
                            await self.applyStreamTrackAutoSelectionIfNeeded(
                                skipAudio: remembered.audio,
                                skipSubtitles: remembered.subtitle
                            )
                        }
                    }
                    // Notify thumbnail generator (no previews for full discs)
                    if let path = self.playbackEngine?.currentPath {
                        if self.sourceKind == .stream, self.isDiscSource(uri: self.streamPlaybackItem?.uri) {
                            self.thumbnailGenerator?.disableForCurrentFile()
                        } else {
                            self.thumbnailGenerator?.onVideoLoaded(url: path, plexTitle: self.plexThumbnailTitle)
                        }
                    }
                    self.startXRayIfNeeded()
                    self.refreshNowPlaying()
                case .playbackRestart:
                    self.streamLoadWatchdog?.cancel()
                    self.streamLoadWatchdog = nil
                    // mpv says this after every seek, paused or not.
                    self.isPlaying = !self.startsPaused && self.playbackEngine?.isPaused != true
                    self.startsPaused = false
                    self.isLoading = false
                    self.refreshNowPlaying()
                    self.enableDisplaySleep()
                    // Start Trakt scrobbling
                    self.startTraktScrobble()
                    // Also follows every seek: the position is current again.
                    self.updateNowPlayingInfo()
                case .fileEnded, .fileError:
                    // .fileError: the engine reported a failure.
                    // An end within 3s of start is also treated as a load failure,
                    // since some broken URLs end with EOF instead of an error.
                    let isError = event == .fileError
                    let failedEarly: Bool = {
                        guard let startTime = self.fileStartTime else { return isError }
                        return Date().timeIntervalSince(startTime) < 3.0
                    }()
                    if failedEarly || isError {
                        self.handlePlaybackFailure(early: failedEarly)
                        return
                    }
                    // An EOF well before the known duration means the stream was cut
                    // off (e.g. a dropped connection), not that the user finished it.
                    // Tolerant margin: container durations can be slightly off.
                    if self.duration > 0, self.duration - self.currentTime > max(120, self.duration * 0.15) {
                        print("⚠️ [Player] File ended at \(Int(self.currentTime))s of \(Int(self.duration))s; treating as interrupted")
                        self.handlePlaybackFailure(early: false)
                        return
                    }
                    self.directPlayRetryCount = 0  // Reset counter on successful playback
                    self.handlePlaybackEnd()
                case .fileStopped:
                    // Replaced by another file (quality/source change) or player closed:
                    // never a completion, never a failure.
                    break
                }
            }
        }

        self.playbackEngine = controller

        // Initialize thumbnail generator
        let generator = MPVThumbnailGenerator(playbackEngine: controller)
        self.thumbnailGenerator = generator

    }

    /// Runs `body` at once when called on the main thread (MPVPlayerController's
    /// callbacks are), otherwise in a main-actor task.
    nonisolated static func runOnMain(_ body: @escaping @MainActor () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { body() }
        } else {
            Task { @MainActor in body() }
        }
    }

    /// Where the server's own seek-bar pictures of this title are.
    private var plexThumbnailTitle: PlexThumbnailTitle? {
        #if FLIXOR_PLAYER_TEST
        if let server = UserDefaults.standard.string(forKey: "testIndexServer") {
            return PlexThumbnailTitle(baseURL: server, token: "test", ratingKey: "1", mediaIndex: 0)
        }
        #endif
        guard sourceKind == .plex, let plexSource else { return nil }
        return PlexThumbnailTitle(baseURL: plexSource.baseURL, token: plexSource.token, ratingKey: plexSource.ratingKey, mediaIndex: plexSource.mediaIndex)
    }

    // MARK: - Stop Playback

    func stopPlayback() {
        print("🛑 [Player] Stopping playback")

        // Stop progress tracking immediately
        stopProgressTracking()
        seekProgressReportTask?.cancel()
        seekProgressReportTask = nil

        // Cancel next episode countdown
        nextEpisodeCountdownTimer?.invalidate()
        nextEpisodeCountdownTimer = nil
        nextEpisodeCountdown = nil
        cancelStreamWatchdogs()
        plexStallWatchdog?.cancel()
        // Disable display sleep prevention
        disableDisplaySleep()

        // Clear Now Playing info
        clearNowPlayingInfo()

        // Shutdown MPV completely to stop rendering
        playbackEngine?.shutdown()
        // And the seek-bar thumbnail instance with its connection
        thumbnailGenerator?.shutdown()
        stopXRay()

        cleanupExternalSubtitleFiles()
    }

    func onDisappear() {
        // Stop performance stats polling
        stopPerformanceStatsPolling()
        // The final report below covers a pending seek report.
        seekProgressReportTask?.cancel()
        seekProgressReportTask = nil
        thumbnailGenerator?.shutdown()
        stopXRay()
        // Closed without stopPlayback() (which already did this): drop the remote-command
        // targets, whose handlers would otherwise outlive the player.
        if !remoteCommandTargets.isEmpty { clearNowPlayingInfo() }

        Task { @MainActor [weak self] in
            guard let self = self else { return }
            await self.reportProgress() // Final progress snapshot
            await self.reportStopped()

            // Stop Trakt scrobble
            let progress = self.duration > 0 ? (self.currentTime / self.duration) * 100 : 0
            await self.scrobbler.stopScrobble(progress: progress)

            if self.sourceKind == .plex {
                await self.stopTranscodeSession()
            }

            // MPV shutdown already called in stopPlayback(), just release the controller
            // Shutdown is idempotent, so it's safe to call again if not already shut down
            if let controller = self.playbackEngine, !controller.isShutDown {
                controller.shutdown()
            }
            self.playbackEngine = nil
            self.thumbnailGenerator = nil

            self.stopProgressTracking()
            self.cleanupExternalSubtitleFiles()
        }
    }

    func retry() {
        guard hasStarted else { start(); return }
        error = nil
        offersMPV = false
        isLoading = true
        // A new try starts from the file itself, with every fallback available again.
        plexStreamReason = nil
        directPlayRetryCount = 0
        triedCopies = []
        carryTracks()
        reload()
    }
}
