//
//  PlayerViewModel+PlexLoading.swift
//  FlixorMac
//
//  Plex playback loading: direct play, DASH/HLS transcode, quality changes, retries and failure handling
//

import Foundation

extension PlayerViewModel {
    /// Generate Plex HTTP headers for MPV streaming
    private var plexStreamHeaders: [String: String] {
        var headers: [String: String] = [
            "X-Plex-Client-Identifier": "FlixorMac",
            "X-Plex-Product": "Flixor",
            "X-Plex-Version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0",
            "X-Plex-Platform": "macOS",
            "X-Plex-Client-Profile-Name": "Generic",
            "Accept": "application/json",
            "Accept-Charset": "utf-8"
        ]
        if let token = plexToken {
            headers["X-Plex-Token"] = token
        }
        return headers
    }

    /// Handles a failed load or a mid-playback error without treating it as
    /// "finished watching". Plex retry/HLS fallback only applies to Plex sources.
    func handlePlaybackFailure(early: Bool) {
        switch sourceKind {
        case .plex where early:
            print("❌ [Player] Plex playback failed to load - likely connection error")
            // If direct play URL failed (404, expired token, etc.), try to refresh it
            if currentURLIsHLS == false {
                if directPlayRetryCount < maxDirectPlayRetries {
                    directPlayRetryCount += 1
                    print("🔄 [Player] Attempting to refresh direct play URL (attempt \(directPlayRetryCount)/\(maxDirectPlayRetries))")
                    fileStartTime = nil
                    Task {
                        let success = await self.retryDirectPlay()
                        if !success {
                            print("↩️ [Player] Direct play retry failed; falling back to HLS")
                            self.directPlayRetryCount = 0
                            await self.retryWithHLS()
                        }
                    }
                } else {
                    print("⚠️ [Player] Max direct play retries (\(maxDirectPlayRetries)) reached; falling back to HLS")
                    directPlayRetryCount = 0
                    fileStartTime = nil
                    Task {
                        await self.retryWithHLS()
                    }
                }
            } else {
                // Already using HLS, can't retry further
                failPlayback(String(localized: "Failed to load video. Please check your network connection and try again."))
            }
        case .plex:
            Task { await self.reportProgress() }
            failPlayback(String(localized: "Playback was interrupted. Check your connection and try again."))
        case .stream:
            print("❌ [Player] Stream source failed (early: \(early))")
            // Dying in the last moments counts as finishing; recovering would only
            // reload a new source to show a few seconds of credits.
            if !isPerformingStreamRecovery, duration > 0, currentTime / duration >= 0.98 {
                print("✅ [Player] Stream ended within the last 2%; treating as finished")
                isLoading = false
                if case .recoveringSource = streamEngineStatus { streamEngineStatus = nil }
                handlePlaybackEnd()
                return
            }
            // Dead-link recovery: re-fetch and play a matching source (bounded attempts).
            if attemptStreamRecovery(early: early) { return }
            if streamRecoveryAttempts > 0 {
                // Replacements were tried and failed too.
                if !early { Task { await self.reportProgress() } }
                finishStreamRecoveryFailed(early: early)
                return
            }
            if !early { Task { await self.reportProgress() } }
            failPlayback(early
                ? String(localized: "This source couldn't be loaded. Go back and pick another source.")
                : String(localized: "The stream was interrupted. Try again or pick another source."))
        case .offline:
            failPlayback(String(localized: "This download couldn't be played. The file may be incomplete or damaged."))
        }
    }

    func failPlayback(_ message: String) {
        error = message
        isLoading = false
        isPlaying = false
        fileStartTime = nil
    }

    func fetchServerResumeOffset() async {
        guard sourceKind == .plex else { return }
        // Try to get latest playstate from backend metadata if not included
        let rk = item.id.replacingOccurrences(of: "plex:", with: "")
        guard !rk.isEmpty else { return }
        do {
            struct Meta: Decodable { let viewOffset: Int? }
            let meta: Meta = try await api.get("/api/plex/metadata/\(rk)")
            if let ms = meta.viewOffset, ms > 2000 {
                serverResumeSeconds = TimeInterval(ms) / 1000.0
                print("🕑 [Player] Server resume offset: \(ms) ms")
            }
        } catch {
            print("⚠️ [Player] Failed to fetch server resume offset: \(error)")
        }
    }

    func loadStreamURL() async {
        isLoading = true
        error = nil
        directPlayRetryCount = 0  // Reset retry counter for new stream

        do {
            // Validate this is a Plex item
            guard item.id.hasPrefix("plex:") else {
                throw NSError(
                    domain: "PlayerError",
                    code: -1,
                    userInfo: [NSLocalizedDescriptionKey: String(localized: "Cannot play non-Plex content. Item must be in your Plex library.\n\nID: \(item.id)")]
                )
            }

            // Validate item type - only movies, episodes, and clips have playable media
            guard ["movie", "episode", "clip"].contains(item.type) else {
                throw NSError(
                    domain: "PlayerError",
                    code: -2,
                    userInfo: [NSLocalizedDescriptionKey: String(localized: "Cannot play \(item.type) type. Only movies and episodes can be played.\n\nPlease select an episode from the show.")]
                )
            }

            // Extract ratingKey from item.id
            let ratingKey = item.id.replacingOccurrences(of: "plex:", with: "")

            guard !ratingKey.isEmpty else {
                throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid item ID: \(item.id)")])
            }

            print("📺 [Player] Fetching stream URL for ratingKey: \(ratingKey)")
            print("📺 [Player] Item title: \(item.title) (type: \(item.type))")

            // Fetch markers (intro/credits)
            print("📺 [Player] About to call fetchMarkers...")
            await fetchMarkers(ratingKey: ratingKey)
            print("📺 [Player] fetchMarkers returned, markers count: \(markers.count)")

            // Fetch next episode if this is an episode - get parentRatingKey from metadata
            if item.type == "episode" {
                do {
                    struct EpMetadata: Decodable {
                        let parentRatingKey: String?
                    }
                    let meta: EpMetadata = try await api.get("/api/plex/metadata/\(ratingKey)")
                    if let parentKey = meta.parentRatingKey {
                        await fetchNextEpisode(parentRatingKey: parentKey, currentRatingKey: ratingKey)
                    }
                } catch {
                    print("⚠️ [Player] Failed to get parent rating key: \(error)")
                }
            }

            // Get Plex server connection details (like mobile app)
            let servers = try await api.getPlexServers()
            guard let activeServer = servers.first(where: { $0.isActive == true }) else {
                throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "No active Plex server configured")])
            }

            print("📺 [Player] Using server: \(activeServer.name)")

            let connectionsResponse = try await api.getPlexConnections(serverId: activeServer.id)
            let connections = connectionsResponse.connections

            // Prefer current/preferred connection, then local, then first available
            guard let selectedConnection = connections.first(where: { $0.isCurrent == true })
                    ?? connections.first(where: { $0.isPreferred == true })
                    ?? connections.first(where: { $0.local == true })
                    ?? connections.first else {
                throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "No Plex server connection available")])
            }

            let baseUrl = selectedConnection.uri.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            print("📺 [Player] Server URL: \(baseUrl)")

            // Store for cleanup
            self.plexBaseUrl = baseUrl

            // Get Plex access token
            let authServers = try await api.getPlexAuthServers()
            guard let serverWithToken = authServers.first(where: {
                $0.clientIdentifier == activeServer.id ||
                $0.clientIdentifier == activeServer.machineIdentifier
            }), let token = serverWithToken.token as String? else {
                throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Could not get Plex access token")])
            }

            // Store for cleanup
            self.plexToken = token

            print("📺 [Player] Got access token")

            // First try: Direct Play via Plex part URL if available (only if quality is Original)
            struct MetaMedia: Decodable {
                struct Part: Decodable { let key: String? }
                let Part: [Part]?
                let container: String?
                let videoCodec: String?
                let audioCodec: String?
                let width: Int?
                let height: Int?
            }
            struct MetaResponse: Decodable { let Media: [MetaMedia]? }
            var directURL: URL? = nil

            // Always fetch metadata to get source resolution (for quality filtering)
            do {
                // Bypass cache to get fresh part keys (they can change when Plex rescans)
                let meta: MetaResponse = try await api.get("/api/plex/metadata/\(ratingKey)", bypassCache: true)
                // Use mediaIndex from item if specified, otherwise use first version
                let mediaArray = meta.Media ?? []
                let selectedIndex = item.mediaIndex ?? 0
                let m = selectedIndex < mediaArray.count ? mediaArray[selectedIndex] : mediaArray.first
                print("📺 [Player] Using media version \(selectedIndex + 1) of \(mediaArray.count)")

                // Store source resolution for quality filtering
                if let width = m?.width {
                    self.sourceWidth = width
                    print("📺 [Player] Source resolution: \(width)x\(m?.height ?? 0)")
                }
                if let height = m?.height {
                    self.sourceHeight = height
                }

                // Skip Direct Play if user selected a specific quality (transcoding required)
                if selectedQuality == .original {
                    // MPV can handle MKV/HEVC/TrueHD directly: allow all formats
                    print("✅ [Player] MPV backend: Allowing direct play for all codecs")

                    if let key = m?.Part?.first?.key, !key.isEmpty {
                        let direct = "\(baseUrl)\(key)?X-Plex-Token=\(token)"
                        directURL = URL(string: direct)
                        if directURL != nil { print("🎯 [Player] Attempting Direct Play: \(direct)") }
                    }
                } else {
                    print("🎚️ [Player] Quality set to \(selectedQuality.rawValue) - transcoding required, skipping Direct Play")
                }
            } catch {
                print("⚠️ [Player] Could not fetch metadata: \(error)")
            }

            // A session from the quality before this one
            await stopTranscodeSession()
            if let directURL {
                self.streamURL = directURL
                self.currentURLIsHLS = false
                self.isTranscoding = false
            } else {
                print("📺 [Player] Asking Plex for an HLS stream (quality: \(selectedQuality.rawValue))")
                try await startPlexStream(ratingKey: ratingKey)
            }

            // Initialize player
            guard let finalURL = self.streamURL else {
                throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "Stream URL not set")])
            }

            // Load file in MPV
            guard let engine = self.playbackEngine else {
                throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The player isn’t ready")])
            }

            // The engine is ready once its view is in a window
            guard await engine.waitUntilInitialized() else {
                throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The player couldn’t start")])
            }

            print("🎬 [MPV] Loading file: \(finalURL.absoluteString)")
            engine.loadFile(finalURL.absoluteString, headers: plexStreamHeaders, verifyTLS: false, startAt: startPosition)

            // MPV will handle playback automatically
            // Property and event callbacks will update our @Published properties

            // Start progress tracking
            startProgressTracking()

        } catch {
            print("❌ [Player] Failed to load stream: \(error)")

            // If transcoding failed, reset to Original quality
            if selectedQuality != .original && isTranscoding {
                print("⚠️ [Player] Transcoding failed - resetting to Original quality")
                selectedQuality = .original
                isTranscoding = false

                // Retry with Direct Play
                print("🔄 [Player] Retrying with Direct Play...")
                self.error = nil
                await loadStreamURL()
                return
            }

            self.error = String(localized: "Failed to load video stream: \(error.localizedDescription)")
            self.isLoading = false
        }
    }

    func changeQuality(_ newQuality: PlaybackQuality) {
        guard sourceKind == .plex else { return }
        print("🎚️ [Player] Changing quality: \(selectedQuality.rawValue) → \(newQuality.rawValue)")

        // No change needed
        guard newQuality != selectedQuality else {
            print("   Already at \(newQuality.rawValue)")
            return
        }

        isChangingQuality = true

        resumeAtCurrentPosition()
        selectedQuality = newQuality
        isTranscoding = newQuality.requiresTranscoding

        Task {
            defer { isChangingQuality = false }
            stopProgressTracking()
            await loadStreamURL()
        }
    }

    /// The next load carries on from here (a new quality, or the same title reopened).
    private func resumeAtCurrentPosition() {
        guard currentTime > 2 else { return }
        forcedResumeSeconds = currentTime
        forcedResumeIsExact = true
        initialSeekApplied = false
    }

    /// Has Plex convert the title at the selected quality and points `streamURL` at the result.
    private func startPlexStream(ratingKey: String) async throws {
        guard let baseUrl = plexBaseUrl, let token = plexToken else {
            throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "No Plex server connection available")])
        }
        let session = try await PlexStreamSession.start(
            baseURL: baseUrl, token: token, ratingKey: ratingKey, mediaIndex: item.mediaIndex ?? 0,
            quality: selectedQuality, headers: plexStreamHeaders
        )
        sessionId = session.id
        streamURL = session.playlist
        currentURLIsHLS = true
        isTranscoding = selectedQuality.requiresTranscoding
    }

    // MARK: - Cleanup

    func stopTranscodeSession() async {
        guard let sessionId = sessionId,
              let baseUrl = plexBaseUrl,
              let token = plexToken else {
            return
        }
        self.sessionId = nil

        do {
            let stopUrl = "\(baseUrl)/video/:/transcode/universal/stop?session=\(sessionId)&X-Plex-Token=\(token)"
            guard let url = URL(string: stopUrl) else { return }

            print("🛑 [Player] Stopping transcode session: \(sessionId)")
            _ = try await URLSession.shared.data(from: url)
            print("✅ [Player] Transcode session stopped")
        } catch {
            print("⚠️ [Player] Failed to stop transcode session: \(error)")
        }
    }

    // MARK: - Retry

    /// Retry direct play with fresh metadata and token (handles URL expiration)
    private func retryDirectPlay() async -> Bool {
        print("🔄 [Player] Retrying direct play with fresh metadata and token")

        do {
            // 1. Get ratingKey
            let ratingKey = item.id.replacingOccurrences(of: "plex:", with: "")
            guard !ratingKey.isEmpty else {
                print("❌ [Player] Invalid ratingKey")
                return false
            }

            // 2. Re-fetch metadata to get fresh part key
            struct MetaMedia: Decodable {
                struct Part: Decodable { let key: String? }
                let Part: [Part]?
                let container: String?
                let videoCodec: String?
                let audioCodec: String?
            }
            struct MetaResponse: Decodable { let Media: [MetaMedia]? }
            // CRITICAL: Bypass all caching to get truly fresh part key
            let meta: MetaResponse = try await api.get("/api/plex/metadata/\(ratingKey)", bypassCache: true)

            guard let partKey = meta.Media?.first?.Part?.first?.key, !partKey.isEmpty else {
                print("❌ [Player] No part key in fresh metadata")
                return false
            }

            // Check if part key changed (indicates Plex rescanned library)
            if let oldURL = self.streamURL?.absoluteString, oldURL.contains("/library/parts/") {
                let oldPartKey = oldURL.components(separatedBy: "?").first?.components(separatedBy: "/library/parts").last ?? ""
                let newPartKey = partKey.replacingOccurrences(of: "/library/parts", with: "")
                if !oldPartKey.isEmpty && oldPartKey != newPartKey {
                    print("🔄 [Player] Part key changed: \(oldPartKey) → \(newPartKey)")
                    print("   (Plex rescanned library and reassigned file IDs)")
                }
            }

            print("✅ [Player] Fresh part key: \(partKey)")

            // 3. Re-fetch server connection and token
            let servers = try await api.getPlexServers()
            guard let activeServer = servers.first(where: { $0.isActive == true }) else {
                print("❌ [Player] No active server")
                return false
            }

            let connectionsResponse = try await api.getPlexConnections(serverId: activeServer.id)
            guard let connection = connectionsResponse.connections.first(where: { $0.isCurrent == true })
                                  ?? connectionsResponse.connections.first(where: { $0.isPreferred == true })
                                  ?? connectionsResponse.connections.first(where: { $0.local == true })
                                  ?? connectionsResponse.connections.first else {
                print("❌ [Player] No server connection")
                return false
            }

            let baseUrl = connection.uri.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

            let authServers = try await api.getPlexAuthServers()
            guard let serverWithToken = authServers.first(where: {
                $0.clientIdentifier == activeServer.id ||
                $0.clientIdentifier == activeServer.machineIdentifier
            }), let token = serverWithToken.token as String? else {
                print("❌ [Player] No fresh token")
                return false
            }

            print("✅ [Player] Fresh token obtained")

            // 4. Build new direct play URL
            let newDirectURL = "\(baseUrl)\(partKey)?X-Plex-Token=\(token)"
            guard let url = URL(string: newDirectURL) else {
                print("❌ [Player] Invalid URL")
                return false
            }

            print("✅ [Player] New direct play URL: \(newDirectURL)")

            // 5. Update state
            self.streamURL = url
            self.currentURLIsHLS = false
            self.plexBaseUrl = baseUrl
            self.plexToken = token

            // 6. Reload
            guard let engine = self.playbackEngine else {
                print("❌ [Player] MPV controller not available")
                return false
            }

            print("🎬 [MPV] Reloading file with fresh URL")
            self.fileStartTime = nil // Reset to detect new loading errors
            resumeAtCurrentPosition()
            engine.loadFile(url.absoluteString, headers: plexStreamHeaders, verifyTLS: false, startAt: startPosition)

            print("✅ [Player] Successfully retried direct play with fresh URL")
            return true

        } catch {
            print("❌ [Player] Failed to retry direct play: \(error)")
            return false
        }
    }

    /// The original file didn't open: have Plex stream it instead.
    private func retryWithHLS() async {
        print("↩️ [Player] Falling back to Plex's HLS stream (quality: \(selectedQuality.rawValue))")
        do {
            await stopTranscodeSession()
            try await startPlexStream(ratingKey: item.id.replacingOccurrences(of: "plex:", with: ""))
            guard let engine = self.playbackEngine, let streamURL else {
                throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The player isn’t ready")])
            }
            self.fileStartTime = nil
            resumeAtCurrentPosition()
            engine.loadFile(streamURL.absoluteString, headers: plexStreamHeaders, verifyTLS: false, startAt: startPosition)
        } catch {
            print("❌ [Player] HLS fallback failed: \(error)")
            self.error = String(localized: "Failed to load video: \(error.localizedDescription)")
            self.isLoading = false
            self.isPlaying = false
        }
    }
}
