//
//  StagePlayerSession+Recovery.swift
//  FlixorTV
//
//  Dead-link recovery for addon sources, as the Mac does it
//  (PlayerViewModel+StreamRecovery, StreamRecoveryService): when the source
//  fails at load or mid-playback, the title's streams are fetched again once,
//  the closest match (same addon and binge group, i.e. the same file on another
//  server, then same addon and quality, ...) plays from where playback stopped,
//  and the dead address leaves the stream cache. At most two replacements per
//  playback; then the error card offers Choose Another Source.
//

import Foundation

/// Recovery bookkeeping for one playback.
struct StageStreamRecovery {
    static let maxAttempts = 2
    static let loadTimeout: UInt64 = 25
    static let stallTimeout: UInt64 = 30
    static let discLoadTimeout: UInt64 = 120
    static let discStallTimeout: UInt64 = 90

    var attempts = 0
    var failedURLs: Set<String> = []
    var results: [StremioAddonStreamResult]?
    var isRecovering = false
    var loadWatchdog: Task<Void, Never>?
    var stallWatchdog: Task<Void, Never>?
    var fileStartedAt: Date?
    /// The engine's last failure text (no addresses), for the console.
    var lastFailure: String?

    mutating func cancelWatchdogs() {
        loadWatchdog?.cancel(); loadWatchdog = nil
        stallWatchdog?.cancel(); stallWatchdog = nil
    }
}

extension StagePlayerSession {
    /// The source playing now, among the item's sources (matched by address).
    var currentSource: StremioPlayableStream? {
        guard let stream else { return nil }
        return stream.availableStreams.first { $0.url == stream.uri }
    }

    private var isDiscSource: Bool {
        if let source = currentSource { return StremioSourceRanking.isDiscRelease(source) }
        return StremioSourceRanking.isDiscRelease(text: stream?.streamLabel ?? "")
    }

    /// A source that never shows a frame sends no failure for a long time: treat
    /// it as failed after 25 s (2 min for full discs) so another one is tried.
    func armLoadWatchdog() {
        recovery.cancelWatchdogs()
        recovery.fileStartedAt = Date()
        guard let uri = stream?.uri else { return }
        let timeout = isDiscSource ? StageStreamRecovery.discLoadTimeout : StageStreamRecovery.loadTimeout
        recovery.loadWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeout * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.isClosed, self.stream?.uri == uri, self.phase == .loading else { return }
            AppLogger.shared.warn("[StreamRecovery] Source did not start in time", data: ["timeoutSeconds": timeout])
            self.handleStreamFailure(early: true)
        }
    }

    func sourceStarted() {
        recovery.loadWatchdog?.cancel()
        recovery.loadWatchdog = nil
        if !recovery.isRecovering, statusMessage == StreamEngineStatus.recoveringSource(attempt: recovery.attempts, maxAttempts: StageStreamRecovery.maxAttempts).message {
            statusMessage = nil
        }
    }

    /// Waiting on the network too long moves to another source while attempts remain.
    func streamBuffering(_ buffering: Bool) {
        recovery.stallWatchdog?.cancel()
        recovery.stallWatchdog = nil
        guard buffering, isStream else { return }
        let timeout = isDiscSource ? StageStreamRecovery.discStallTimeout : StageStreamRecovery.stallTimeout
        recovery.stallWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: timeout * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.isClosed, self.phase == .playing,
                  self.recovery.attempts < StageStreamRecovery.maxAttempts else { return }
            AppLogger.shared.warn("[StreamRecovery] Source stalled", data: ["timeoutSeconds": timeout])
            self.handleStreamFailure(early: false)
        }
    }

    /// The end of an addon file: an end within 3 s of starting, or well before the
    /// known duration, is a dropped stream rather than the end of the title.
    func streamEndLooksInterrupted() -> Bool {
        if let started = recovery.fileStartedAt, Date().timeIntervalSince(started) < 3 { return true }
        return duration > 0 && duration - currentTime > max(120, duration * 0.15)
    }

    /// A user action (first load, Retry, picking a source, another episode)
    /// starts a fresh recovery budget.
    func resetRecoveryForUserLoad() {
        guard !recovery.isRecovering else { return }
        recovery.attempts = 0
        recovery.failedURLs = []
        recovery.results = nil
        triedCopyKeys = []
    }

    /// The Mac's handlePlaybackFailure for addon sources.
    func handleStreamFailure(early: Bool) {
        guard isStream, !isClosed else { return }
        // Dying in the last moments counts as finishing.
        if !recovery.isRecovering, duration > 0, currentTime / duration >= 0.98 {
            Task { await self.playbackEndedFromRecovery() }
            return
        }
        if attemptRecovery(early: early) { return }
        if recovery.attempts > 0 {
            finishRecoveryFailed(early: early)
            return
        }
        recovery.cancelWatchdogs()
        statusMessage = nil
        if early, fallBackToMPV(reason: recovery.lastFailure.map(StageSourcesController.withoutAddresses) ?? "did not start") { return }
        phase = .failed(early
            ? "This source couldn't be loaded. Go back and pick another source."
            : "The stream was interrupted. Try again or pick another source.")
    }

    private func attemptRecovery(early: Bool) -> Bool {
        guard let failed = stream else { return false }
        if recovery.isRecovering { return true }
        guard recovery.attempts < StageStreamRecovery.maxAttempts,
              let identity = StreamRecoveryService.identity(for: failed, source: "player-recovery") else { return false }
        recovery.attempts += 1
        recovery.failedURLs.insert(failed.uri)
        recovery.isRecovering = true
        recovery.cancelWatchdogs()
        let failedSource = currentSource
        let resume = currentTime > 1 ? currentTime : Double(failed.resumePositionMs ?? 0) / 1000
        statusMessage = StreamEngineStatus.recoveringSource(attempt: recovery.attempts, maxAttempts: StageStreamRecovery.maxAttempts).message
        phase = .loading
        engine.pause()
        AppLogger.shared.warn("[StreamRecovery] Source failed, looking for a replacement", data: [
            "attempt": recovery.attempts, "early": early, "addonName": failed.addonName ?? "",
        ])
        Task { [weak self] in
            await self?.performRecovery(failed: failed, failedSource: failedSource, identity: identity, resume: resume, early: early)
        }
        return true
    }

    private func performRecovery(failed: StreamPlaybackItem, failedSource: StremioPlayableStream?, identity: StremioContentIdentity, resume: Double, early: Bool) async {
        await StreamRecoveryService.removeCachedSource(contentKey: failed.contentKey, failedURL: failed.uri)
        if recovery.results == nil {
            recovery.results = await StreamRecoveryService.fetchStreams(identity: identity, title: failed.showTitle ?? failed.title)
        }
        guard !isClosed, stream?.id == failed.id else {
            recovery.isRecovering = false
            statusMessage = nil
            return
        }
        let pool = recoveryPool(failed: failed)
        guard let match = StremioSourceRanking.bestMatch(for: failedSource, in: pool, excludingURLs: recovery.failedURLs),
              let uri = match.stream.url else {
            finishRecoveryFailed(early: early)
            return
        }
        AppLogger.shared.info("[StreamRecovery] Playing replacement source", data: ["match": match.tier.rawValue, "addonName": match.stream.addonName ?? ""])
        var headers = match.stream.headers ?? [:]
        for (key, value) in match.stream.behaviorHints?.proxyHeaders?.request ?? [:] { headers[key] = value }
        let fresh = pool.flatMap(\.streams).filter { $0.playable && !recovery.failedURLs.contains($0.url ?? "") }
        let replacement = StreamPlaybackItem(
            id: "stremio-\(failed.contentKey)-\(match.stream.id)", provider: .stremio, uri: uri,
            headers: headers.keys.sorted().map { HTTPHeaderField(name: $0, value: headers[$0] ?? "") },
            title: failed.title, showTitle: failed.showTitle, mediaType: failed.mediaType, contentKey: failed.contentKey,
            imdbId: failed.imdbId, tmdbId: failed.tmdbId, seasonNumber: failed.seasonNumber, episodeNumber: failed.episodeNumber,
            episodeTitle: failed.episodeTitle, backdropURL: failed.backdropURL, posterURL: failed.posterURL,
            streamLabel: match.stream.title ?? match.stream.name ?? failed.streamLabel,
            addonId: match.stream.addonId, addonName: match.stream.addonName,
            availableStreams: fresh.isEmpty ? failed.availableStreams : fresh,
            externalSubtitles: failed.externalSubtitles,
            resumePositionMs: Int(resume * 1000)
        )
        lastRecoveryTier = match.tier.rawValue
        replace(with: Self.mediaItem(for: replacement), stream: replacement, fromRecovery: true)
        recovery.isRecovering = false
    }

    /// Fresh results when the re-fetch found something playable, else the sources already known.
    private func recoveryPool(failed: StreamPlaybackItem) -> [StremioAddonStreamResult] {
        if let results = recovery.results, results.contains(where: { $0.streams.contains(where: \.playable) }) {
            return results
        }
        var order: [String] = []
        var grouped: [String: [StremioPlayableStream]] = [:]
        for source in failed.availableStreams {
            let key = source.addonInstallationId ?? source.addonId ?? "unknown"
            if grouped[key] == nil { order.append(key) }
            grouped[key, default: []].append(source)
        }
        return order.map { key in
            let streams = grouped[key] ?? []
            return StremioAddonStreamResult(addonId: streams.first?.addonId ?? key, addonName: streams.first?.addonName ?? key,
                                            installationId: key, streams: streams, error: nil)
        }
    }

    private func finishRecoveryFailed(early: Bool) {
        recovery.isRecovering = false
        recovery.cancelWatchdogs()
        statusMessage = nil
        AppLogger.shared.warn("[StreamRecovery] No working replacement found", data: ["attempts": recovery.attempts])
        if early, fallBackToMPV(reason: "no replacement source started" + (recovery.lastFailure.map { "; \(StageSourcesController.withoutAddresses($0))" } ?? "")) { return }
        phase = .failed(early
            ? "This source couldn't be loaded and no working replacement was found. Choose another source."
            : "The stream stopped and no working replacement was found. Choose another source.")
    }
}
