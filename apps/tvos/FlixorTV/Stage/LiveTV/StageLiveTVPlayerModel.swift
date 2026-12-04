//
//  StageLiveTVPlayerModel.swift
//  FlixorTV
//
//  Personal build only (FLIXOR_LIVE_TV). Live playback on AVPlayer, with the
//  same source failover as the Mac's LiveTVPlayerModel (xtream-web's
//  docs/stream-failover.md): Auto moves to the next verified source after a
//  fatal error or 25 seconds without startup or progress, tries each source
//  once, then shows an error. A pinned source surfaces its error instead.
//  Pause never counts as a stall.
//

#if FLIXOR_LIVE_TV
import AVFoundation
import Combine
import Foundation
import UIKit

@MainActor
final class StageLiveTVPlayerModel: ObservableObject {
    enum State: Equatable { case idle, starting, playing, failed(String) }

    struct Track: Identifiable, Equatable {
        let id: Int
        let title: String
        let selected: Bool
    }

    let player = AVPlayer()

    @Published private(set) var channel: LiveChannel?
    @Published private(set) var state: State = .idle
    @Published private(set) var isPaused = false
    @Published private(set) var isBuffering = false
    @Published private(set) var currentSourceId: String?
    /// nil = Auto.
    @Published private(set) var pinnedSourceId: String?
    @Published private(set) var audioTracks: [Track] = []
    @Published private(set) var subtitleTracks: [Track] = []
    @Published var isMuted = false { didSet { player.isMuted = isMuted } }

    static let stallTimeout: TimeInterval = 25

    private var failed: Set<String> = []
    private var lastProgressAt = Date()
    private var startedPlayback = false
    private var lastTime: Double?
    private var watchdog: Timer?
    private var loadGeneration = 0
    private var timeObserver: Any?
    private var itemObservers: Set<AnyCancellable> = []
    private var playerObservers: Set<AnyCancellable> = []
    private var audioGroup: AVMediaSelectionGroup?
    private var subtitleGroup: AVMediaSelectionGroup?
    /// tvOS pauses video while the app is in the background; that is not a stall.
    private var inBackground = false

    init() {
        player.allowsExternalPlayback = false
        NotificationCenter.default.publisher(for: UIApplication.didEnterBackgroundNotification)
            .sink { [weak self] _ in self?.inBackground = true }
            .store(in: &playerObservers)
        // Coming back, rejoin the live edge rather than resuming a stale buffer.
        NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)
            .sink { [weak self] _ in
                guard let self, self.inBackground else { return }
                self.inBackground = false
                self.lastProgressAt = Date()
                if (self.state == .playing || self.state == .starting), !self.isPaused { self.goLive() }
            }
            .store(in: &playerObservers)
        player.publisher(for: \.timeControlStatus)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self else { return }
                self.isBuffering = status == .waitingToPlayAtSpecifiedRate && !self.isPaused
            }
            .store(in: &playerObservers)
        timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.5, preferredTimescale: 600), queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in self?.progressed(to: time.seconds) }
        }
    }

    var sourceIds: [String] { channel?.sourceIds ?? [] }

    var sourceIndexLabel: String? {
        guard let channel, channel.sources.count > 1, let current = currentSourceId,
              let index = channel.sourceIds.firstIndex(of: current) else { return nil }
        return "\(index + 1) of \(channel.sources.count)"
    }

    // MARK: Lifecycle

    func play(_ channel: LiveChannel) {
        let sameChannel = self.channel?.id == channel.id && self.channel?.referenceName == channel.referenceName
        if sameChannel, state == .playing || state == .starting { return }
        self.channel = channel
        failed = []
        pinnedSourceId = nil
        audioTracks = []
        subtitleTracks = []
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
        try? AVAudioSession.sharedInstance().setActive(true)
        guard let first = LiveTVLineupBuilder.nextSource(channel.sourceIds, failed: failed) else {
            state = .failed("This channel has no playable source.")
            return
        }
        load(sourceId: first)
    }

    /// Retry resets the attempted set (stream-failover.md).
    func retry() {
        guard let channel else { return }
        failed = []
        if let pinned = pinnedSourceId { load(sourceId: pinned) }
        else if let first = channel.sourceIds.first { load(sourceId: first) }
    }

    /// Source menu: nil = Auto, otherwise pin that source.
    func selectSource(_ id: String?) {
        guard let channel else { return }
        pinnedSourceId = id
        failed = []
        load(sourceId: id ?? currentSourceId ?? channel.sourceIds.first ?? channel.id)
    }

    /// Jumps back to the live edge by reopening the current source.
    func goLive() {
        guard let current = currentSourceId else { return }
        load(sourceId: current)
    }

    func togglePause() {
        guard state == .playing || state == .starting else { return }
        isPaused.toggle()
        if isPaused { player.pause() } else { player.play() }
    }

    func stop() {
        loadGeneration += 1
        watchdog?.invalidate(); watchdog = nil
        itemObservers = []
        player.pause()
        player.replaceCurrentItem(with: nil)
        channel = nil
        currentSourceId = nil
        isPaused = false
        isBuffering = false
        state = .idle
    }

    // MARK: Tracks

    func selectAudio(_ id: Int) {
        guard let group = audioGroup, group.options.indices.contains(id), let item = player.currentItem else { return }
        item.select(group.options[id], in: group)
        refreshTracks()
    }

    func selectSubtitle(_ id: Int?) {
        guard let group = subtitleGroup, let item = player.currentItem else { return }
        if let id, group.options.indices.contains(id) {
            item.select(group.options[id], in: group)
        } else {
            item.select(nil, in: group)
        }
        refreshTracks()
    }

    private func loadTracks(generation: Int) {
        guard let item = player.currentItem else { return }
        let asset = item.asset
        Task { [weak self] in
            let audio = try? await asset.loadMediaSelectionGroup(for: .audible)
            let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard let self, generation == self.loadGeneration else { return }
            self.audioGroup = audio
            self.subtitleGroup = legible
            self.refreshTracks()
        }
    }

    private func refreshTracks() {
        guard let item = player.currentItem else { return }
        let selection = item.currentMediaSelection
        func tracks(_ group: AVMediaSelectionGroup?, kind: String) -> [Track] {
            guard let group else { return [] }
            let selected = selection.selectedMediaOption(in: group)
            return group.options.enumerated().map { index, option in
                let name = option.displayName.isEmpty ? "\(kind) \(index + 1)" : option.displayName
                return Track(id: index, title: name, selected: option == selected)
            }
        }
        let audio = tracks(audioGroup, kind: "Audio")
        // One audio option is not a choice: the Mac shows "one audio track" then.
        audioTracks = audio.count > 1 ? audio : []
        subtitleTracks = tracks(subtitleGroup, kind: "Subtitles")
    }

    // MARK: Loading and failover

    private func load(sourceId: String) {
        guard let account = LiveTVStore.shared.account,
              let url = XtreamClient(account: account).streamURL(sourceId: sourceId) else {
            state = .failed(LiveTVError.notConfigured.localizedDescription)
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        currentSourceId = sourceId
        state = .starting
        startedPlayback = false
        lastTime = nil
        lastProgressAt = Date()
        isPaused = false
        audioTracks = []
        subtitleTracks = []
        audioGroup = nil
        subtitleGroup = nil
        startWatchdog()

        // The URL carries the account credentials: log only the source id.
        AppLogger.shared.info("[LiveTV] Playing \(channel?.displayName ?? "") source \(sourceId)")
        let item = AVPlayerItem(url: url)
        itemObservers = []
        item.publisher(for: \.status)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] status in
                guard let self, generation == self.loadGeneration else { return }
                switch status {
                case .failed: self.sourceFailed(reason: "stream error")
                case .readyToPlay: self.loadTracks(generation: generation)
                default: break
                }
            }
            .store(in: &itemObservers)
        NotificationCenter.default.publisher(for: .AVPlayerItemFailedToPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, generation == self.loadGeneration else { return }
                self.sourceFailed(reason: "stream error")
            }
            .store(in: &itemObservers)
        // A live stream that "ends" has dropped.
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime, object: item)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, generation == self.loadGeneration else { return }
                if self.state == .playing || self.state == .starting { self.sourceFailed(reason: "stream ended") }
            }
            .store(in: &itemObservers)
        player.replaceCurrentItem(with: item)
        player.isMuted = isMuted
        player.play()
    }

    private func progressed(to seconds: Double) {
        guard state == .starting || state == .playing, seconds.isFinite else { return }
        if let last = lastTime, seconds > last {
            lastProgressAt = Date()
            if !startedPlayback {
                startedPlayback = true
                state = .playing
            }
        }
        lastTime = seconds
    }

    /// A fatal error or a stall on the current source.
    private func sourceFailed(reason: String) {
        guard let channel, let current = currentSourceId, state == .starting || state == .playing else { return }
        watchdog?.invalidate(); watchdog = nil
        AppLogger.shared.info("[LiveTV] Source \(current) failed: \(reason)")
        if pinnedSourceId != nil {
            state = .failed("This source is not playing (\(reason)). Choose another source or Retry.")
            return
        }
        failed.insert(current)
        if let next = LiveTVLineupBuilder.nextSource(channel.sourceIds, failed: failed) {
            load(sourceId: next)
        } else {
            state = .failed(channel.sources.count > 1
                ? "None of the \(channel.sources.count) verified sources is playing right now."
                : "This channel is not playing right now. The provider may be down or at its connection limit.")
            itemObservers = []
            player.replaceCurrentItem(with: nil)
        }
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.checkStall() }
        }
    }

    private func checkStall() {
        guard state == .starting || state == .playing else { return }
        // Paused playback does not trigger stall switching.
        if isPaused || inBackground { lastProgressAt = Date(); return }
        if Date().timeIntervalSince(lastProgressAt) >= Self.stallTimeout {
            sourceFailed(reason: startedPlayback ? "no progress for 25 seconds" : "no startup within 25 seconds")
        }
    }
}
#endif
