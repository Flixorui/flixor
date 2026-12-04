//
//  StageNowPlayingCenter.swift
//  FlixorTV
//
//  The system's Now Playing card and remote commands for the Stage player
//  (Control Centre on the TV, the Remote app on an iPhone, Siri "pause"),
//  in one engine-independent place driven by StagePlayerSession.
//
//  AetherEngine publishes the card and answers the commands itself
//  (ownsVideoNowPlayingSession / ownsVideoNowPlayingCommands /
//  ownsSoftwareNowPlaying, set in StageAetherShared): this file only hands it
//  the title's identity and the episode commands. Its docs forbid writing
//  MPNowPlayingInfoCenter on its native route, so nothing here does then.
//  For mpv and Apple's plain player this file writes the shared info center
//  and registers the command targets itself. Never both at once.
//
//  Buttons on the card: the system shows either the skip pair or the track
//  pair. A movie gets skip back / forward; an episode with a neighbour gets
//  previous / next episode (the engine turns its skip pair off then, and the
//  own route does the same).
//

import AVFoundation
import Combine
import FlixorAether
import FlixorKit
import MediaPlayer
import UIKit

@MainActor
final class StageNowPlayingCenter {
    static let shared = StageNowPlayingCenter()

    private weak var session: StagePlayerSession?
    private var cancellables: Set<AnyCancellable> = []
    /// Our own command targets (mpv / Apple's player only).
    private var targets: [(MPRemoteCommand, Any)] = []
    private var identity: [String: Any] = [:]
    private var identityKey = ""
    private var artworkTask: Task<Void, Never>?
    private var engineOwned = false
    private var lastPublished: (elapsed: Double, rate: Double, duration: Double) = (-1, -1, -1)
    private var lastLog = ""

    private init() {}

    // MARK: Session hooks

    /// The session started (before its first load).
    func attach(_ session: StagePlayerSession) {
        if self.session !== session { detachEverything() }
        self.session = session
        cancellables = []
        engineChanged()
        session.$item
            .sink { [weak self, weak session] item in
                guard let self, let session else { return }
                self.setIdentity(for: item, session: session)
            }
            .store(in: &cancellables)
        Publishers.CombineLatest(session.$nextEpisode.map { $0 != nil }, session.$previousEpisode.map { $0 != nil })
            .removeDuplicates { $0 == $1 }
            .sink { [weak self] hasNext, hasPrevious in self?.updateTrackCommands(next: hasNext, previous: hasPrevious) }
            .store(in: &cancellables)
        // Position, pause, rate and duration: republished on change (the system extrapolates in between).
        Publishers.CombineLatest4(session.$currentTime, session.$isPaused, session.$rate, session.$duration)
            .throttle(for: .milliseconds(500), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.publishPlayback(force: false) }
            .store(in: &cancellables)
        session.$engineGeneration
            .dropFirst()
            .sink { [weak self] _ in
                // AetherEngine replaced by MPV: our own card and commands take over.
                Task { @MainActor in self?.engineChanged() }
            }
            .store(in: &cancellables)
    }

    /// The file loaded: the engine and its route are known now.
    func loaded(_ session: StagePlayerSession) {
        guard session === self.session else { return }
        engineChanged()
        publishPlayback(force: true)
        logCard(reason: "loaded")
        #if DEBUG
        runProbe()
        #endif
    }

    /// The player closed for good: nothing stale may stay on the card.
    func detach(_ session: StagePlayerSession) {
        guard session === self.session else { return }
        detachEverything()
        print("[Player] now playing card: cleared (player closed)")
    }

    // MARK: Routes

    private var aether: StageAetherEngine? { session?.engine as? StageAetherEngine }

    private func engineChanged() {
        guard let session else { return }
        let owned = session.engine.backend == .aether
        if owned {
            removeOwnTargets()
            if engineOwned == false { MPNowPlayingInfoCenter.default().nowPlayingInfo = nil }
            engineOwned = true
            aether?.setNowPlaying(identity: identity, skipInterval: Double(session.profile.seekTimeSmall))
            updateTrackCommands(next: session.nextEpisode != nil, previous: session.previousEpisode != nil)
        } else {
            engineOwned = false
            registerOwnTargets()
            updateTrackCommands(next: session.nextEpisode != nil, previous: session.previousEpisode != nil)
            publishPlayback(force: true)
        }
    }

    private func detachEverything() {
        artworkTask?.cancel()
        artworkTask = nil
        cancellables = []
        removeOwnTargets()
        if engineOwned { aether?.clearNowPlaying() }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        identity = [:]
        identityKey = ""
        engineOwned = false
        lastPublished = (-1, -1, -1)
        lastLog = ""
        session = nil
    }

    // MARK: Identity

    private func setIdentity(for item: MediaItem, session: StagePlayerSession) {
        var info: [String: Any] = [:]
        let isEpisode = item.type == "episode"
        info[MPMediaItemPropertyTitle] = item.title
        if isEpisode {
            var line = [item.grandparentTitle].compactMap { $0 }
            if let season = item.parentIndex, let episode = item.index { line.append("S\(season), E\(episode)") }
            if !line.isEmpty { info[MPMediaItemPropertyArtist] = line.joined(separator: " · ") }
            if let show = item.grandparentTitle { info[MPMediaItemPropertyAlbumTitle] = show }
        } else if let year = item.year {
            info[MPMediaItemPropertyArtist] = "\(year)"
        }
        info[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.video.rawValue
        info[MPNowPlayingInfoPropertyIsLiveStream] = false
        let key = item.id
        let sameItem = key == identityKey
        identityKey = key
        if sameItem, let artwork = identity[MPMediaItemPropertyArtwork] { info[MPMediaItemPropertyArtwork] = artwork }
        identity = info
        pushIdentity()
        guard !sameItem else { return }
        artworkTask?.cancel()
        let url = StageArt.landscape(item) ?? StageArt.poster(item)
        artworkTask = Task { [weak self] in
            guard let url, let artwork = await Self.artwork(from: url) else { return }
            guard let self, !Task.isCancelled, self.identityKey == key else { return }
            self.identity[MPMediaItemPropertyArtwork] = artwork
            self.pushIdentity()
            self.logCard(reason: "artwork")
        }
    }

    private func pushIdentity() {
        if engineOwned {
            aether?.setNowPlaying(identity: identity, skipInterval: Double(session?.profile.seekTimeSmall ?? 10))
        } else {
            publishPlayback(force: true)
        }
    }

    /// Downloaded and decoded up front, at most 800 px wide: MediaPlayer asks for it off the main thread.
    private nonisolated static func artwork(from url: URL) async -> MPMediaItemArtwork? {
        guard let (data, response) = try? await URLSession.shared.data(from: url),
              (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
              let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: 800,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cgImage)
        let size = image.size
        return MPMediaItemArtwork(boundsSize: size) { @Sendable _ in image }
    }

    // MARK: Our own card (mpv, Apple's player)

    private func publishPlayback(force: Bool) {
        guard !engineOwned, let session, !session.isClosed else { return }
        let elapsed = session.currentTime
        let rate = session.isPaused || session.phase != .playing ? 0 : Double(session.rate)
        let duration = session.effectiveDuration
        let expected = lastPublished.elapsed + (lastPublished.rate > 0 ? 0.5 * lastPublished.rate : 0)
        let jumped = abs(elapsed - expected) > 2
        guard force || jumped || rate != lastPublished.rate || duration != lastPublished.duration else { return }
        lastPublished = (elapsed, rate, duration)
        var info = identity
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        info[MPNowPlayingInfoPropertyPlaybackRate] = rate
        info[MPNowPlayingInfoPropertyDefaultPlaybackRate] = Double(session.rate)
        if duration > 0 { info[MPMediaItemPropertyPlaybackDuration] = duration }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        if rate != lastLoggedRate { lastLoggedRate = rate; logCard(reason: rate == 0 ? "paused" : "playing") }
    }

    private var lastLoggedRate: Double = -1
    /// The registered handlers by name, so the DEBUG probe runs exactly what a remote command runs.
    private var handlers: [String: @MainActor (MPRemoteCommandEvent?) -> MPRemoteCommandHandlerStatus] = [:]

    private func registerOwnTargets() {
        guard targets.isEmpty, let session else { return }
        let center = MPRemoteCommandCenter.shared()
        func add(_ command: MPRemoteCommand, _ name: String, _ handler: @escaping @MainActor (MPRemoteCommandEvent?) -> MPRemoteCommandHandlerStatus) {
            command.isEnabled = true
            let run: @MainActor (MPRemoteCommandEvent?) -> MPRemoteCommandHandlerStatus = { event in
                print("[Player] now playing remote command: \(name) (own, engine=\(StageNowPlayingCenter.shared.session?.engine.backend.shortName ?? "-"))")
                return handler(event)
            }
            let target = command.addTarget { event in MainActor.assumeIsolated { run(event) } }
            targets.append((command, target))
            handlers[name] = run
        }
        let skip = NSNumber(value: session.profile.seekTimeSmall)
        center.skipForwardCommand.preferredIntervals = [skip]
        center.skipBackwardCommand.preferredIntervals = [skip]
        add(center.playCommand, "play") { [weak self] _ in self?.perform { if $0.isPaused { $0.togglePause() } } ?? .noActionableNowPlayingItem }
        add(center.pauseCommand, "pause") { [weak self] _ in self?.perform { if !$0.isPaused { $0.togglePause() } } ?? .noActionableNowPlayingItem }
        add(center.togglePlayPauseCommand, "toggle") { [weak self] _ in self?.perform { $0.togglePause() } ?? .noActionableNowPlayingItem }
        add(center.skipForwardCommand, "skip+") { [weak self] event in
            let seconds = (event as? MPSkipIntervalCommandEvent)?.interval ?? skip.doubleValue
            return self?.perform { $0.seek(to: $0.currentTime + seconds) } ?? .noActionableNowPlayingItem
        }
        add(center.skipBackwardCommand, "skip-") { [weak self] event in
            let seconds = (event as? MPSkipIntervalCommandEvent)?.interval ?? skip.doubleValue
            return self?.perform { $0.seek(to: $0.currentTime - seconds) } ?? .noActionableNowPlayingItem
        }
        add(center.changePlaybackPositionCommand, "position") { [weak self] event in
            guard let position = (event as? MPChangePlaybackPositionCommandEvent)?.positionTime else { return .commandFailed }
            return self?.perform { $0.seek(to: position) } ?? .noActionableNowPlayingItem
        }
        add(center.nextTrackCommand, "next episode") { [weak self] _ in
            self?.perform { session in
                guard session.nextEpisode != nil else { return }
                session.playNext()
            } ?? .noActionableNowPlayingItem
        }
        add(center.previousTrackCommand, "previous episode") { [weak self] _ in
            self?.perform { session in
                guard session.previousEpisode != nil else { return }
                session.playPrevious()
            } ?? .noActionableNowPlayingItem
        }
    }

    private func perform(_ action: (StagePlayerSession) -> Void) -> MPRemoteCommandHandlerStatus {
        guard let session, !session.isClosed, session.phase == .playing else { return .noActionableNowPlayingItem }
        action(session)
        publishPlayback(force: true)
        return .success
    }

    private func removeOwnTargets() {
        handlers = [:]
        guard !targets.isEmpty else { return }
        for (command, target) in targets {
            command.removeTarget(target)
            command.isEnabled = false
        }
        targets = []
    }

    private func updateTrackCommands(next hasNext: Bool, previous hasPrevious: Bool) {
        guard let session else { return }
        if engineOwned {
            var next: (@MainActor @Sendable () -> Void)?
            var previous: (@MainActor @Sendable () -> Void)?
            if hasNext { next = { [weak session] in session?.playNext() } }
            if hasPrevious { previous = { [weak session] in session?.playPrevious() } }
            aether?.setNowPlayingTracks(next: next, previous: previous)
        } else {
            let center = MPRemoteCommandCenter.shared()
            let registered = !targets.isEmpty
            center.nextTrackCommand.isEnabled = hasNext && registered
            center.previousTrackCommand.isEnabled = hasPrevious && registered
            // One pair on the card: episode buttons when there is a neighbour, else the skip pair.
            let skip = registered && !hasNext && !hasPrevious
            center.skipForwardCommand.isEnabled = skip
            center.skipBackwardCommand.isEnabled = skip
        }
        logCard(reason: "episode buttons")
    }

    // MARK: Console

    /// One line for the console when the card changes: what the system was handed. No addresses.
    private func logCard(reason: String) {
        guard let session else { return }
        let info: [String: Any]
        let route: String
        if engineOwned, let published = aether?.publishedNowPlayingInfo {
            info = published.info
            route = published.route
        } else {
            info = MPNowPlayingInfoCenter.default().nowPlayingInfo ?? [:]
            route = "own(shared center)"
        }
        func number(_ key: String) -> String {
            (info[key] as? NSNumber).map { String(format: "%.1f", $0.doubleValue) } ?? "-"
        }
        var commands = engineOwned ? (aether?.nowPlayingCommandsSummary ?? "-") : enabledCommands
        if engineOwned {
            // The engine only registers the track pair when it was handed one; an unregistered command still reads as enabled.
            let absent = [session.nextEpisode == nil ? "next" : nil, session.previousEpisode == nil ? "previous" : nil].compactMap { $0 }
            commands = commands.split(separator: ",").filter { !absent.contains(String($0)) }.joined(separator: ",")
        }
        let title = info[MPMediaItemPropertyTitle] as? String ?? identity[MPMediaItemPropertyTitle] as? String ?? "-"
        let artist = info[MPMediaItemPropertyArtist] as? String ?? identity[MPMediaItemPropertyArtist] as? String ?? "-"
        let hasArtwork = info[MPMediaItemPropertyArtwork] != nil || identity[MPMediaItemPropertyArtwork] != nil
        let engineName = session.engine.backend.shortName
        var parts: [String] = ["engine=\(engineName)", "route=\(route)", "title=\"\(title)\"", "line=\"\(artist)\""]
        parts.append("artwork=\(hasArtwork ? "yes" : "no")")
        parts.append("duration=\(number(MPMediaItemPropertyPlaybackDuration))")
        parts.append("elapsed=\(number(MPNowPlayingInfoPropertyElapsedPlaybackTime))")
        parts.append("rate=\(number(MPNowPlayingInfoPropertyPlaybackRate))")
        parts.append("commands=\(commands)")
        let line = parts.joined(separator: " ")
        guard line != lastLog || reason == "probe" else { return }
        lastLog = line
        print("[Player] now playing card (\(reason)): \(line)")
    }

    private var enabledCommands: String {
        let center = MPRemoteCommandCenter.shared()
        let list: [(String, MPRemoteCommand)] = [("play", center.playCommand), ("pause", center.pauseCommand), ("toggle", center.togglePlayPauseCommand),
                                                 ("skip", center.skipForwardCommand), ("position", center.changePlaybackPositionCommand),
                                                 ("next", center.nextTrackCommand), ("previous", center.previousTrackCommand)]
        let on = list.filter { $0.1.isEnabled }.map(\.0)
        return on.isEmpty ? "none" : on.joined(separator: ",")
    }

    #if DEBUG
    /// `-stageNowPlayingProbe`: logs the card a few seconds after load and runs the own route's
    /// command handlers (pause, play, skip forward) so the console shows them working.
    func runProbe() {
        guard ProcessInfo.processInfo.arguments.contains("-stageNowPlayingProbe") else { return }
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self else { return }
            self.logCard(reason: "probe")
            for name in self.engineOwned ? [] : ["pause", "play", "skip+"] {
                guard let handler = self.handlers[name] else { continue }
                print("[Player] now playing probe: invoking \(name) -> \(handler(nil).rawValue)")
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                self.logCard(reason: "probe")
            }
        }
    }
    #endif
}
