//
//  StagePlayerSession+Episodes.swift
//  FlixorTV
//
//  Skip markers (Plex markers plus the Mac's community skip segments), the
//  auto-skip countdown, the next-episode countdown and play-next for Plex and
//  addon series, and the season's episode list. Mac reference:
//  PlayerViewModel+Markers, +SkipSegments, +StreamNextEpisode, +EpisodeBrowser.
//

import FlixorKit
import Foundation

extension StagePlayerSession {
    /// The Mac's next-episode countdown length.
    static let nextCountdownSeconds = 5
    private static let nextEpisodeLookupLimit: TimeInterval = 15
    private static let nextEpisodeSubtitleWait: TimeInterval = 2
    private static let nextEpisodeWaitLimit: TimeInterval = 25

    /// Markers, skip data and episodes for the title (once per title).
    func loadTitleData() {
        if let key = ratingKey {
            noteCopies(of: key)
            episodeTasks.append(Task { [weak self] in await self?.loadPlexTitleData(ratingKey: key) })
        } else if let stream {
            #if DEBUG
            // UI tests: an intro marker on addon sources (stand-in media has no skip data).
            if ProcessInfo.processInfo.arguments.contains("-playerTestIntro") {
                plexMarkersSnapshot = [PlayerMarker(id: "test-intro", type: "intro", startTimeOffset: 8_000, endTimeOffset: 30_000)]
                rebuildMarkers()
            }
            #endif
            loadCommunitySegments(for: stream)
            loadStreamEpisodes(for: stream)
        }
    }

    // MARK: Plex

    private struct PlexMeta: Decodable {
        let type: String?
        let parentRatingKey: String?
        let grandparentRatingKey: String?
        let parentIndex: Int?
        let index: Int?
    }

    private struct PlexChildren: Decodable {
        let Metadata: [Child]?
        let MediaContainer: Container?
        struct Container: Decodable { let Metadata: [Child]? }
        struct Child: Decodable {
            let ratingKey: String?
            let title: String?
            let type: String?
            let thumb: String?
            let index: Int?
            let parentIndex: Int?
            let summary: String?
            let duration: Int?
            let viewOffset: Int?
            let viewCount: Int?
        }
        var items: [Child] { Metadata ?? MediaContainer?.Metadata ?? [] }
    }

    private func loadPlexTitleData(ratingKey: String) async {
        do {
            let fetched = try await api.getPlexMarkers(ratingKey: ratingKey)
            plexMarkersSnapshot = fetched.compactMap { m in
                guard let type = m.type?.lowercased(), type == "intro" || type == "credits",
                      let s = m.startTimeOffset, let e = m.endTimeOffset else { return nil }
                return PlayerMarker(id: m.id.map(String.init) ?? "\(type)-\(s)-\(e)", type: type, startTimeOffset: s, endTimeOffset: e)
            }
        } catch {
            plexMarkersSnapshot = []
        }
        rebuildMarkers()
        loadCommunitySegmentsForPlexIfNeeded(ratingKey: ratingKey)

        guard isEpisode, let meta: PlexMeta = try? await api.get("/api/plex/metadata/\(ratingKey)"),
              meta.type == "episode", let seasonKey = meta.parentRatingKey else { return }
        showRatingKey = meta.grandparentRatingKey
        // A show kept on several servers: next and previous run over every server's episodes (PlexSiblings).
        if let showKey = meta.grandparentRatingKey { await FlixorCore.shared.plexPool.linkCopies(of: showKey) }
        if let showKey = meta.grandparentRatingKey,
           let show: PlexChildren = try? await api.get("/api/plex/dir/library/metadata/\(showKey)/children") {
            let seasons = show.items.filter { ($0.type ?? "").lowercased() == "season" }.sorted { ($0.index ?? 0) < ($1.index ?? 0) }
            plexSeasonKeys = Dictionary(seasons.compactMap { s in s.index.flatMap { i in s.ratingKey.map { (i, $0) } } }, uniquingKeysWith: { a, _ in a })
            episodeSeasons = seasons.compactMap(\.index)
        }
        let episodes = await plexEpisodes(seasonKey: seasonKey)
        episodeSeason = meta.parentIndex
        seasonEpisodes = episodes
        previousEpisode = meta.index.flatMap { current in episodes.last { ($0.index ?? Int.max) < current } }
        // Next: the next one in this season, else the first of the next season.
        if let current = meta.index, let next = episodes.first(where: { ($0.index ?? -1) > current }) {
            setPlexNext(next)
        } else if let season = meta.parentIndex, let nextSeason = episodeSeasons.first(where: { $0 > season }),
                  let key = plexSeasonKeys[nextSeason], let first = await plexEpisodes(seasonKey: key).first {
            setPlexNext(first)
        }
    }

    private func plexEpisodes(seasonKey: String) async -> [EpisodeMetadata] {
        guard let children: PlexChildren = try? await api.get("/api/plex/dir/library/metadata/\(seasonKey)/children") else { return [] }
        return children.items
            .filter { ($0.type ?? "episode").lowercased() == "episode" }
            .compactMap { c in
                guard let key = c.ratingKey else { return nil }
                return EpisodeMetadata(ratingKey: key, title: c.title ?? "Episode", index: c.index, parentIndex: c.parentIndex,
                                       thumb: c.thumb, summary: c.summary, viewOffset: c.viewOffset, duration: c.duration, viewCount: c.viewCount)
            }
            .sorted { ($0.index ?? 0) < ($1.index ?? 0) }
    }

    private func setPlexNext(_ episode: EpisodeMetadata) {
        nextEpisode = episode
        nextPlexItem = plexItem(for: episode)
    }

    private func plexItem(for episode: EpisodeMetadata) -> MediaItem {
        MediaItem(
            id: PlexRef.id(ratingKey: episode.ratingKey), title: episode.title, type: "episode", thumb: episode.thumb, art: item.art,
            year: nil, rating: nil, duration: episode.duration, viewOffset: nil, summary: episode.summary,
            grandparentTitle: item.grandparentTitle, grandparentThumb: item.grandparentThumb, grandparentArt: item.grandparentArt,
            parentIndex: episode.parentIndex, index: episode.index
        )
    }

    // MARK: Community skip segments

    private func loadCommunitySegments(for stream: StreamPlaybackItem) {
        guard UserDefaults.standard.communitySkipSegmentsEnabled else { return }
        let clientId = UserDefaults.standard.animeSkipClientId
        let contentKey = stream.contentKey
        episodeTasks.append(Task { [weak self] in
            guard let request = await Self.skipRequest(for: stream, clientId: clientId) else { return }
            let segments = await SkipSegmentService.shared.segments(for: request)
            guard !Task.isCancelled, let self, self.stream?.contentKey == contentKey else { return }
            self.communitySegments = segments
            self.rebuildMarkers()
        })
    }

    private func loadCommunitySegmentsForPlexIfNeeded(ratingKey: String) {
        guard UserDefaults.standard.communitySkipSegmentsEnabled else { return }
        let types = Set(plexMarkersSnapshot.compactMap(\.segmentType))
        guard !(types.contains(.intro) && types.contains(.credits)) else { return }
        let clientId = UserDefaults.standard.animeSkipClientId
        let itemId = item.id
        episodeTasks.append(Task { [weak self] in
            guard let request = await Self.skipRequest(plexRatingKey: ratingKey, clientId: clientId) else { return }
            let segments = await SkipSegmentService.shared.segments(for: request)
            guard !Task.isCancelled, let self, self.item.id == itemId else { return }
            self.communitySegments = segments
            self.rebuildMarkers()
        })
    }

    /// Plex markers plus community segments for the types Plex did not give.
    func rebuildMarkers() {
        let plexTypes = Set(plexMarkersSnapshot.compactMap(\.segmentType))
        var result = plexMarkersSnapshot
        var awaiting = false
        for segment in communitySegments where !plexTypes.contains(segment.type) {
            if let marker = PlayerMarker(segment: segment, durationSeconds: duration) {
                result.append(marker)
            } else if segment.end == nil {
                awaiting = true
            }
        }
        communityAwaitDuration = awaiting
        markers = result.sorted { $0.startTimeOffset < $1.startTimeOffset }
        lastCountdownCheck = nil
    }

    func refreshCommunityMarkersIfNeeded() {
        guard communityAwaitDuration, duration > 0 else { return }
        rebuildMarkers()
    }

    private static func skipRequest(for stream: StreamPlaybackItem, clientId: String) async -> SkipSegmentRequest? {
        if let series = StreamSeriesRef(item: stream) {
            var imdbId = series.imdbId
            if imdbId == nil, series.kitsuId == nil, series.malId == nil, let tmdbId = series.tmdbId {
                imdbId = await MediaIdentityResolver.shared.imdbId(tmdbId: tmdbId, isShow: true)
            }
            return SkipSegmentRequest(imdbId: imdbId, tmdbId: series.tmdbId, isMovie: false, season: series.season, episode: series.episode,
                                      kitsuId: series.kitsuId, malId: series.malId, animeSkipClientId: clientId)
        }
        guard stream.mediaType == .movie else { return nil }
        let baseId = stream.contentKey.hasPrefix("movie:") ? String(stream.contentKey.dropFirst(6)) : ""
        var imdbId = stream.imdbId ?? (baseId.hasPrefix("tt") ? baseId : nil)
        let tmdbId = stream.tmdbId ?? (baseId.hasPrefix("tmdb:") ? Int(baseId.dropFirst(5)) : nil)
        if imdbId == nil, let tmdbId { imdbId = await MediaIdentityResolver.shared.imdbId(tmdbId: tmdbId, isShow: false) }
        guard let imdbId else { return nil }
        return SkipSegmentRequest(imdbId: imdbId, tmdbId: tmdbId, isMovie: true, animeSkipClientId: clientId)
    }

    private static func skipRequest(plexRatingKey: String, clientId: String) async -> SkipSegmentRequest? {
        let resolver = MediaIdentityResolver.shared
        guard let context = await resolver.plexContext(ratingKey: plexRatingKey) else { return nil }
        switch context.type {
        case "episode":
            guard let season = context.parentIndex, let episode = context.index,
                  let showIds = await resolver.titleIds(plexRatingKey: plexRatingKey) else { return nil }
            var imdbId = showIds.imdbId
            if imdbId == nil, let tmdbId = showIds.tmdbId { imdbId = await resolver.imdbId(tmdbId: tmdbId, isShow: true) }
            return SkipSegmentRequest(imdbId: imdbId, tmdbId: showIds.tmdbId, isMovie: false, season: season, episode: episode, animeSkipClientId: clientId)
        case "movie":
            var imdbId = context.ids.imdbId
            if imdbId == nil, let tmdbId = context.ids.tmdbId { imdbId = await resolver.imdbId(tmdbId: tmdbId, isShow: false) }
            guard let imdbId else { return nil }
            return SkipSegmentRequest(imdbId: imdbId, tmdbId: context.ids.tmdbId, isMovie: true, animeSkipClientId: clientId)
        default:
            return nil
        }
    }

    // MARK: Skip and auto-skip

    func updateMarkers() {
        refreshCommunityMarkersIfNeeded()
        let ms = Int(currentTime * 1000)
        let marker = markers.first { $0.isSkippable && ms >= $0.startTimeOffset && ms <= $0.endTimeOffset }
        guard marker?.id != currentMarker?.id else { return }
        if let marker { triggerAutoSkipIfEnabled(marker) } else { cancelAutoSkip() }
        currentMarker = marker
    }

    private func triggerAutoSkipIfEnabled(_ marker: PlayerMarker) {
        guard !autoSkipTriggered.contains(marker.id) else { return }
        let defaults = UserDefaults.standard
        let auto = (marker.type == "intro" && profile.skipIntroAutomatically)
            || (marker.type == "credits" && profile.skipCreditsAutomatically)
            || (marker.type == SkipSegmentType.recap.markerType && defaults.skipRecapAutomatically)
        guard auto else { return }
        autoSkipCountdown = max(1, defaults.autoSkipDelay)
        autoSkipTimer?.invalidate()
        autoSkipTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let count = self.autoSkipCountdown, count > 0 else { timer.invalidate(); return }
                // Paused: the countdown waits.
                if self.isPaused { return }
                if count == 1 {
                    guard self.currentMarker?.id == marker.id else { self.cancelAutoSkip(); return }
                    self.skipMarker()
                    self.onToast?("Skipped \(marker.segmentType?.displayName ?? marker.type.capitalized)")
                } else {
                    self.autoSkipCountdown = count - 1
                }
            }
        }
    }

    func cancelAutoSkip() {
        autoSkipTimer?.invalidate()
        autoSkipTimer = nil
        autoSkipCountdown = nil
    }

    /// Skip pill or auto-skip: to just after the marker.
    func skipMarker() {
        guard let marker = currentMarker else { return }
        autoSkipTriggered.insert(marker.id)
        cancelAutoSkip()
        seek(to: Double(marker.endTimeOffset) / 1000 + 1)
        currentMarker = nil
    }

    // MARK: Next-episode countdown

    /// Credits marker (after a post-credits scene when known), credits chapter,
    /// else "Credits Fallback" seconds before the end; 3 s early.
    private func nextTriggerTime() -> Double {
        let buffer = 3.0
        if let credits = markers.first(where: { $0.type == "credits" }) {
            if let scene = markers.first(where: { $0.segmentType == .postCredits && $0.startTimeOffset >= credits.startTimeOffset }) {
                return max(0, Double(scene.endTimeOffset) / 1000 - buffer)
            }
            return max(0, Double(credits.startTimeOffset) / 1000 - buffer)
        }
        let keywords = ["credits", "end credits", "ending credits"]
        if let chapter = chapters.first(where: { c in keywords.contains { (c.title ?? "").lowercased().contains($0) } }) {
            return max(0, chapter.time - buffer)
        }
        return max(0, effectiveDuration - Double(UserDefaults.standard.creditsCountdownFallback))
    }

    func updateNextCountdown() {
        guard isEpisode, nextEpisode != nil, effectiveDuration > 0 else {
            if nextCountdown != nil { cancelCountdown() }
            return
        }
        if let last = lastCountdownCheck, abs(currentTime - last) < 1 { return }
        lastCountdownCheck = currentTime
        // "Auto-Play Next" off: no countdown; the Next Episode button stays.
        guard profile.autoPlayNext else {
            if nextCountdown != nil { cancelCountdown() }
            return
        }
        let trigger = nextTriggerTime()
        if isStream, currentTime >= trigger - 60 { prefetchNextSource() }
        if currentTime >= trigger {
            if nextCountdown == nil, nextCountdownTimer == nil, !countdownDismissed, !isResolvingNextEpisode, !isClosed {
                startCountdown()
            }
        } else {
            countdownDismissed = false
            if nextCountdown != nil { cancelCountdown() }
        }
    }

    private func startCountdown() {
        nextCountdown = Self.nextCountdownSeconds
        nextCountdownTimer?.invalidate()
        nextCountdownTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self, let count = self.nextCountdown else { timer.invalidate(); return }
                if self.isPaused { return }
                if count <= 1 {
                    timer.invalidate()
                    self.nextCountdownTimer = nil
                    self.nextCountdown = 0
                    self.playNext()
                } else {
                    self.nextCountdown = count - 1
                }
            }
        }
    }

    func cancelCountdown() {
        nextCountdownTimer?.invalidate()
        nextCountdownTimer = nil
        nextCountdown = nil
    }

    /// "Watch Credits": the countdown stays off until a seek back before it.
    func dismissCountdown() {
        countdownDismissed = true
        cancelCountdown()
    }

    // MARK: Play next / an episode

    func playNext() {
        guard let next = nextEpisode else { return }
        cancelCountdown()
        if isStream {
            guard let season = next.parentIndex, let number = next.index else { return }
            playStreamEpisode(season: season, episode: number, title: next.title)
        } else if let nextItem = nextPlexItem {
            replace(with: nextItem, stream: nil)
        }
    }

    func playPrevious() {
        guard let previous = previousEpisode else { return }
        cancelCountdown()
        playEpisode(previous)
    }

    func playEpisode(_ episode: EpisodeMetadata) {
        if isStream {
            guard let season = episode.parentIndex, let number = episode.index else { return }
            playStreamEpisode(season: season, episode: number, title: episode.title)
        } else {
            replace(with: plexItem(for: episode), stream: nil)
        }
    }

    /// Loads another season into the episode list.
    func showSeason(_ season: Int) {
        guard season != episodeSeason else { return }
        episodeSeason = season
        seasonEpisodes = []
        isLoadingEpisodes = true
        episodeTasks.append(Task { [weak self] in
            guard let self else { return }
            var list: [EpisodeMetadata] = []
            if let stream = self.stream, let ref = StreamSeriesRef(item: stream) {
                list = await StreamEpisodeNavigator.episodes(for: ref, season: season).map { $0.episodeMetadata(baseId: ref.baseId) }
            } else if let key = self.plexSeasonKeys[season] {
                list = await self.plexEpisodes(seasonKey: key)
            }
            guard self.episodeSeason == season else { return }
            self.seasonEpisodes = list
            self.isLoadingEpisodes = false
        })
    }

    // MARK: Addon series

    private func loadStreamEpisodes(for stream: StreamPlaybackItem) {
        guard let ref = StreamSeriesRef(item: stream) else { return }
        let contentKey = stream.contentKey
        episodeTasks.append(Task { [weak self] in
            let result = await StreamEpisodeNavigator.episodes(for: ref)
            guard !Task.isCancelled, let self, self.stream?.contentKey == contentKey else { return }
            self.streamNextInfo = result.next
            self.seasonEpisodes = result.seasonEpisodes.map { $0.episodeMetadata(baseId: ref.baseId) }
            self.nextEpisode = result.next?.episodeMetadata(baseId: ref.baseId)
            self.previousEpisode = self.seasonEpisodes.last { ($0.index ?? Int.max) < ref.episode }
            self.episodeSeason = ref.season
            let seasons = await StreamEpisodeNavigator.seasonNumbers(for: ref)
            guard self.stream?.contentKey == contentKey else { return }
            self.episodeSeasons = seasons.isEmpty ? [ref.season] : seasons
        })
    }

    private func prefetchNextSource() {
        guard let next = streamNextInfo else { return }
        _ = sourceTask(season: next.season, episode: next.episode, title: next.title)
    }

    /// Finds a source for another episode of the playing series (same addon and
    /// binge group first), plays it here, or opens Choose a Source.
    func playStreamEpisode(season: Int, episode: Int, title: String?) {
        guard isStream, !isResolvingNextEpisode, !isClosed else { return }
        cancelCountdown()
        cancelAutoSkip()
        let label = "S\(season)E\(episode)"
        isResolvingNextEpisode = true
        statusMessage = "Finding a source for \(label)…"
        engine.pause()
        let task = sourceTask(season: season, episode: episode, title: title)
        episodeTasks.append(Task { [weak self] in
            let result = await awaitResult(of: task, within: Self.nextEpisodeWaitLimit)
            guard let self, !Task.isCancelled, !self.isClosed else { return }
            self.isResolvingNextEpisode = false
            self.statusMessage = nil
            let outcome = result ?? self.episodeDestination(season: season, episode: episode, title: title).map { .needsPicker($0) }
                ?? .unavailable("Couldn't find a source for \(label) in time. Try again or pick another source.")
            switch outcome {
            case .playable(let item):
                self.replace(with: Self.mediaItem(for: item), stream: item)
            case .needsPicker(let destination):
                self.onOpenSources?(destination)
            case .unavailable(let message):
                self.onToast?(message)
                self.engine.play()
            }
        })
    }

    private func sourceTask(season: Int, episode: Int, title: String?) -> Task<StreamEpisodeSourceOutcome, Never> {
        let key = "\(season):\(episode)"
        if let task = nextSourceTask, nextSourceKey == key { return task }
        nextSourceTask?.cancel()
        let task = Task { [weak self] () -> StreamEpisodeSourceOutcome in
            guard let self else { return .unavailable("Playback was closed.") }
            return await self.resolveStreamSource(season: season, episode: episode, title: title)
        }
        nextSourceTask = task
        nextSourceKey = key
        return task
    }

    private func episodeDestination(season: Int, episode: Int, title: String?) -> StremioSourcesDestination? {
        guard let current = stream, let ref = StreamSeriesRef(item: current) else { return nil }
        let identity = ref.identity(season: season, episode: episode, source: "player-next-episode")
        return StremioSourcesDestination(
            identity: identity, title: current.showTitle ?? item.grandparentTitle ?? current.title,
            backdropURL: current.backdropURL, posterURL: current.posterURL, mediaType: .episode,
            imdbId: identity.imdbId, tmdbId: identity.tmdbId, seasonNumber: season, episodeNumber: episode, episodeTitle: title
        )
    }

    /// The Mac's resolveStreamSource: stop as soon as the addon in use answers
    /// with a match; never accept a result for another show or episode.
    private func resolveStreamSource(season: Int, episode: Int, title: String?) async -> StreamEpisodeSourceOutcome {
        guard let current = stream, let destination = episodeDestination(season: season, episode: episode, title: title) else {
            return .unavailable("This episode can't be looked up from the current source.")
        }
        let identity = destination.identity
        let reference = current.availableStreams.first { $0.url == current.uri }
        let followAddonOrder = UserDefaults.standard.stremioPlayAction == .addonOrder
        let installedOrder = followAddonOrder ? await StremioService.shared.getInstalledAddons().map(\.installationId) : nil
        let orderSelector = installedOrder.flatMap { try? StreamAutoSelector(rules: nil, addonOrder: $0) }
        let matcherTask = Task { await StremioTitleMatcherStore.shared.matcher(for: identity, fallbackTitle: nil) }
        let fetched = await StremioService.shared.getStreams(identity: identity, timeLimit: Self.nextEpisodeLookupLimit) { all, pending in
            let results = await matcherTask.value?.split(all).kept ?? all
            if let orderSelector { return await orderSelector.shouldStopWaiting(in: results, pending: pending) }
            return StremioSourceRanking.bestMatch(for: reference, in: results, tiers: .nextEpisode)?.tier.isSameAddon == true
        }
        let results = await matcherTask.value?.split(fetched.results).kept ?? fetched.results
        guard let match = StremioSourceRanking.bestMatch(
            for: reference,
            in: followAddonOrder ? StremioSourceRanking.firstAddonWithPlayable(in: results) : results,
            tiers: .nextEpisode, followAddonOrder: false
        ) else {
            return .needsPicker(destination)
        }
        let sources = StremioSourcesViewModel(destination: destination)
        sources.groupedResults = results
        guard let selected = await sources.select(
            stream: match.stream, saveToCache: false, includeAlertOnFailure: false,
            subtitleDeadline: Date().addingTimeInterval(Self.nextEpisodeSubtitleWait)
        ), case .stream(let item) = selected else {
            return .needsPicker(destination)
        }
        return .playable(item)
    }
}
