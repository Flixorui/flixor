//
//  PlayerViewModel+PlexLoading.swift
//  FlixorMac
//
//  Plex playback: from the server the title is on, the original file or a stream Plex makes,
//  quality changes, and what happens when a copy stops playing. A file that fails is asked for
//  again, then streamed by Plex, then played from another server that has the title.
//

import FlixorKit
import Foundation

extension PlayerViewModel {
    /// How many times in a row a file that won't play is asked for again.
    private static let maxFileRetries = 2
    private static let directPlayStallSeconds: UInt64 = 10
    private static let plexStreamStallSeconds: UInt64 = 45

    /// Identify the app to the server.
    private func plexHeaders(token: String) -> [String: String] {
        [
            "X-Plex-Client-Identifier": "FlixorMac",
            "X-Plex-Product": "Flixor",
            "X-Plex-Version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0",
            "X-Plex-Platform": "macOS",
            "X-Plex-Client-Profile-Name": "Generic",
            "X-Plex-Token": token,
            "Accept": "application/json",
            "Accept-Charset": "utf-8",
        ]
    }

    /// The playing title's key for `/api/plex/…` requests, with its server.
    var plexKey: String { PlexPlaybackSource.scopedKey(of: item.id) ?? "" }

    // MARK: - Loading

    func loadStreamURL() async {
        isLoading = true
        error = nil
        offersMPV = false
        isPreparingLoad = true
        defer { isPreparingLoad = false }
        let id = item.id

        var reason = plexStreamReason
        do {
            guard item.id.hasPrefix("plex:") else {
                throw Self.problem(String(localized: "Cannot play non-Plex content. Item must be in your Plex library.\n\nID: \(item.id)"))
            }
            guard ["movie", "episode", "clip"].contains(item.type) else {
                throw Self.problem(String(localized: "Cannot play \(item.type) type. Only movies and episodes can be played.\n\nPlease select an episode from the show."))
            }
            let source = try await PlexPlaybackSource.resolve(item.id, mediaIndex: item.mediaIndex)
            plexSource = source
            let headers = plexHeaders(token: source.token)
            print("📺 [Player] \(item.title) from \(source.serverName ?? "Plex"), file \(source.mediaIndex + 1)")

            let file = try await PlexTitleFile.read(source, headers: headers)
            plexFile = file
            sourceWidth = file.width
            sourceHeight = file.height
            if !availableQualities.contains(selectedQuality) { selectedQuality = .original }
            loadPlexExtras(file, on: source)

            await stopTranscodeSession()
            guard item.id == id, playbackEngine?.isShutDown == false else { return }
            var request = PlexStreamSession.Request(source: source, quality: selectedQuality, allowsCopy: UserDefaults.standard.allowDirectStream, headers: headers)
            if reason == nil, selectedQuality == .original {
                reason = UserDefaults.standard.preferDirectPlay ? await PlexStreamSession.refusal(request) : String(localized: "Prefer Direct Play is off")
            }
            if reason == nil, selectedQuality == .original, let path = file.path, !path.isEmpty,
               let address = URL(string: "\(source.baseURL)\(path)?X-Plex-Token=\(source.token)") {
                streamURL = address
                currentURLIsHLS = false
                plexDelivery = PlexDelivery(mode: .directPlay)
            } else {
                await chooseStreamTracks()
                request.audioStreamId = plexStreamAudio
                request.subtitleStreamId = plexStreamSubtitle
                // Only for an engine that opens the stream there: one that reads its first piece
                // and then seeks would make Plex start the conversion three times.
                request.startAt = playbackEngine?.startsAtPosition == true ? startPosition : nil
                let session = try await PlexStreamSession.start(request)
                plexSession = session
                streamURL = session.playlist
                currentURLIsHLS = true
                plexDelivery = PlexDelivery(mode: session.delivery.mode, reason: reason)
            }

            guard item.id == id, let engine = playbackEngine, let streamURL else { return await stopTranscodeSession() }
            guard await engine.waitUntilInitialized() else { throw Self.problem(String(localized: "The player couldn’t start")) }
            // The title in the log, never the address: it holds the token.
            print("🎬 [Player] \(plexDelivery?.summary ?? ""), \(selectedQuality.rawValue)")
            fileStartTime = nil
            engine.loadFile(streamURL.absoluteString, headers: headers, verifyTLS: false, startAt: startPosition, logLabel: item.title)
            // Held while Plex got the new stream ready.
            engine.play()
            startProgressTracking()
            Task { await PlexPlaybackSource.findCopies(of: id) }
        } catch {
            guard item.id == id, playbackEngine?.isShutDown == false else { return }
            AppLogger.shared.error("[Player] A Plex title did not load", data: ["error": error.localizedDescription])
            if selectedQuality != .original {
                // The chosen quality couldn't be made: back to the file itself.
                show(notice: String(localized: "Plex couldn’t convert to \(selectedQuality.rawValue)"))
                selectedQuality = .original
                return await loadStreamURL()
            }
            if await playAnotherCopy() { return }
            let message = error.localizedDescription
            failPlayback(reason.map { String(localized: "Plex streams this title instead of sending the file (\($0)), and that failed: \(message)") }
                ?? String(localized: "Failed to load video stream: \(message)"))
        }
    }

    /// Markers and the episodes around this one, once per title and without holding up the picture.
    private func loadPlexExtras(_ file: PlexTitleFile, on source: PlexPlaybackSource) {
        let key = plexKey
        guard plexExtrasKey != key else { return }
        plexExtrasKey = key
        Task { await fetchMarkers(ratingKey: key) }
        if item.type == "episode" {
            func scoped(_ key: String?) -> String? { key.map { PlexRef.scopedKey($0, serverId: source.serverId) } }
            Task { await fetchNeighbours(of: key, season: scoped(file.seasonKey), show: scoped(file.showKey)) }
        }
    }

    private static func problem(_ message: String) -> NSError {
        NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    // MARK: - Changes while playing

    func changeQuality(_ newQuality: PlaybackQuality) {
        guard sourceKind == .plex, newQuality != selectedQuality else { return }
        selectedQuality = newQuality
        plexStreamReason = nil
        directPlayRetryCount = 0
        isChangingQuality = true
        Task {
            await reloadPlexTitle()
            isChangingQuality = false
            if error == nil, let plexDelivery {
                show(notice: selectedQuality == .original ? plexDelivery.summary : "\(selectedQuality.rawValue) · \(plexDelivery.label)")
            }
        }
    }

    /// Opens the title again where it is, with the same sound and subtitles.
    func reloadPlexTitle() async {
        carryTracks()
        resumeAtCurrentPosition()
        stopProgressTracking()
        playbackEngine?.pause()
        await loadStreamURL()
    }

    /// The next load carries on from here.
    func resumeAtCurrentPosition() {
        initialSeekApplied = false
        guard currentTime > 2 else { return }
        forcedResumeSeconds = currentTime
        forcedResumeIsExact = true
    }

    func stopTranscodeSession() async {
        let session = plexSession
        plexSession = nil
        await session?.stop()
    }

    // MARK: - Failures

    /// A failed load or an error while playing; never "finished watching".
    func handlePlaybackFailure(early: Bool) {
        let failure = playbackEngine?.lastFailure
        // Before macOS 26 the viewer decides about MPV before anything else is tried.
        if offersMPV(for: failure) {
            cancelStreamWatchdogs()
            if !early { Task { await reportProgress() } }
            return failPlayback(failure?.message ?? "")
        }
        switch sourceKind {
        case .plex:
            recoverPlexPlayback(failure, early: early)
        case .stream:
            // Dying in the last moments counts as finishing; recovering would only
            // reload a new source to show a few seconds of credits.
            if !isPerformingStreamRecovery, duration > 0, currentTime / duration >= 0.98 {
                isLoading = false
                if case .recoveringSource = streamEngineStatus { streamEngineStatus = nil }
                handlePlaybackEnd()
                return
            }
            // Dead-link recovery: re-fetch and play a matching source (bounded attempts).
            if attemptStreamRecovery(early: early) { return }
            if !early { Task { await self.reportProgress() } }
            if streamRecoveryAttempts > 0 {
                // Replacements were tried and failed too.
                finishStreamRecoveryFailed(early: early)
                return
            }
            failPlayback([failure?.message, early
                ? String(localized: "This source couldn't be loaded. Go back and pick another source.")
                : String(localized: "The stream was interrupted. Try again or pick another source.")].compactMap { $0 }.joined(separator: "\n"))
        case .offline:
            failPlayback([String(localized: "This download couldn't be played. The file may be incomplete or damaged."), failure?.message].compactMap { $0 }.joined(separator: "\n"))
        }
    }

    private func recoverPlexPlayback(_ failure: PlaybackFailure?, early: Bool) {
        guard !isRecoveringPlex, !isPreparingLoad else { return }
        if duration > 0, currentTime / duration >= 0.98 { return handlePlaybackEnd() }
        isRecoveringPlex = true
        isLoading = true
        isPlaying = false
        if !early { Task { await reportProgress() } }
        let wasDirect = !currentURLIsHLS
        // Asking again only helps when the file was out of reach, not when it can't be read.
        let retries = wasDirect && failure?.isFormat != true || !wasDirect && !early
        print("🛟 [Player] \(wasDirect ? "The file" : "Plex's stream") failed (early: \(early)); \(failure?.message ?? "no reason given")")
        Task {
            defer { isRecoveringPlex = false }
            if retries, directPlayRetryCount < Self.maxFileRetries {
                directPlayRetryCount += 1
                await reloadPlexTitle()
            } else if wasDirect {
                directPlayRetryCount = 0
                plexStreamReason = String(localized: "direct play failed")
                await reloadPlexTitle()
                announceDelivery()
            } else if await !playAnotherCopy() {
                failPlayback(failure?.message ?? (early
                    ? String(localized: "Failed to load video. Please check your network connection and try again.")
                    : String(localized: "Playback was interrupted. Check your connection and try again.")))
            }
        }
    }

    /// The same title from another connected server, where this copy was; each copy once.
    private func playAnotherCopy() async -> Bool {
        let id = item.id
        triedCopies.insert(id)
        guard let copy = await PlexPlaybackSource.nextCopy(after: id, tried: triedCopies),
              item.id == id, playbackEngine?.isShutDown == false else { return false }
        AppLogger.shared.warn("[Player] This copy failed; playing another server's", data: ["server": copy.serverName ?? ""])
        carryTracks()
        resumeAtCurrentPosition()
        // Not started yet: from where the title was left.
        if currentTime <= 2, forcedResumeSeconds == nil, let saved = startPosition { forcedResumeSeconds = saved }
        item = item.playing(id: copy.itemId, mediaIndex: copy.mediaIndex)
        plexStreamReason = nil
        directPlayRetryCount = 0
        show(notice: String(localized: "Playing from \(copy.serverName ?? "Plex")"))
        await loadStreamURL()
        return true
    }

    /// A file that stopped arriving is streamed by Plex instead; a stream that did is asked for again.
    func handlePlexBuffering(_ buffering: Bool) {
        plexStallWatchdog?.cancel()
        plexStallWatchdog = nil
        guard buffering, sourceKind == .plex else { return }
        let isDirect = !currentURLIsHLS
        plexStallWatchdog = Task { [weak self] in
            try? await Task.sleep(nanoseconds: (isDirect ? Self.directPlayStallSeconds : Self.plexStreamStallSeconds) * 1_000_000_000)
            guard !Task.isCancelled, let self, !self.isLoading, self.isPlaying, !self.isPreparingLoad, self.playbackEngine?.isShutDown == false else { return }
            if isDirect {
                print("⏱️ [Player] Direct play stalled; streaming from Plex instead")
                self.plexStreamReason = String(localized: "direct play stalled")
                await self.reloadPlexTitle()
                self.announceDelivery()
            } else {
                self.recoverPlexPlayback(nil, early: false)
            }
        }
    }

    /// Tells the viewer when Plex streams the title though the file was asked for.
    func announceDelivery() {
        guard let plexDelivery, plexDelivery.reason != nil, error == nil else { return }
        show(notice: plexDelivery.summary)
    }

    func failPlayback(_ message: String) {
        offersMPV = offersMPV(for: playbackEngine?.lastFailure)
        error = message
        isLoading = false
        isPlaying = false
        fileStartTime = nil
    }

    func fetchServerResumeOffset() async {
        guard sourceKind == .plex, !plexKey.isEmpty else { return }
        struct Meta: Decodable { let viewOffset: Int? }
        do {
            let meta: Meta = try await api.get("/api/plex/metadata/\(plexKey)")
            if let ms = meta.viewOffset, ms > 2000 { serverResumeSeconds = TimeInterval(ms) / 1000 }
        } catch {
            print("⚠️ [Player] Failed to fetch server resume offset: \(error.localizedDescription)")
        }
    }
}

extension MediaItem {
    /// The same title as another server's copy.
    func playing(id: String, mediaIndex: Int?) -> MediaItem {
        MediaItem(
            id: id, title: title, type: type, thumb: thumb, art: art, year: year, rating: rating, duration: duration,
            viewOffset: viewOffset, summary: summary, grandparentTitle: grandparentTitle, grandparentThumb: grandparentThumb,
            grandparentArt: grandparentArt, grandparentRatingKey: grandparentRatingKey, parentIndex: parentIndex, index: index,
            parentRatingKey: parentRatingKey, parentTitle: parentTitle, leafCount: leafCount, viewedLeafCount: viewedLeafCount,
            mediaIndex: mediaIndex
        )
    }
}
