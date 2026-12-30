//
//  PlayerViewModel+EpisodeBrowser.swift
//  FlixorMac
//
//  The player's episode panel: browse other seasons (Plex and addon streams),
//  and the addon sources list for switching source during playback.
//

import Foundation

extension PlayerViewModel {
    // MARK: - Episode browser

    /// `EpisodeMetadata.ratingKey` of the episode playing now.
    var currentEpisodeListKey: String {
        if let current = streamPlaybackItem, let ref = StreamSeriesRef(item: current) {
            return "stream-episode:\(ref.baseId):\(ref.season):\(ref.episode)"
        }
        return plexKey
    }

    private var currentEpisodeSeason: Int? {
        if let current = streamPlaybackItem, let ref = StreamSeriesRef(item: current) { return ref.season }
        return item.parentIndex
    }

    /// Episodes the panel shows: the season being browsed, else the current one.
    var episodesForBrowser: [EpisodeMetadata] {
        episodeBrowserEpisodes.isEmpty ? seasonEpisodes : episodeBrowserEpisodes
    }

    /// Resets the panel to the playing season and loads the list of seasons.
    func prepareEpisodeBrowser() {
        episodeBrowserTask?.cancel()
        episodeBrowserSeason = currentEpisodeSeason
        episodeBrowserEpisodes = seasonEpisodes
        guard episodeBrowserSeasons.isEmpty else { return }

        episodeBrowserTask = Task { [weak self] in
            guard let self else { return }
            let seasons: [Int]
            if let current = self.streamPlaybackItem, let ref = StreamSeriesRef(item: current) {
                seasons = await StreamEpisodeNavigator.seasonNumbers(for: ref)
            } else {
                seasons = await self.loadPlexSeasonNumbers()
            }
            guard !Task.isCancelled else { return }
            self.episodeBrowserSeasons = seasons
        }
    }

    func selectEpisodeBrowserSeason(_ season: Int) {
        guard season != episodeBrowserSeason else { return }
        episodeBrowserTask?.cancel()
        episodeBrowserSeason = season

        // The playing season is already loaded.
        if season == currentEpisodeSeason, !seasonEpisodes.isEmpty {
            episodeBrowserEpisodes = seasonEpisodes
            isLoadingEpisodeBrowser = false
            return
        }

        isLoadingEpisodeBrowser = true
        episodeBrowserTask = Task { [weak self] in
            guard let self else { return }
            let episodes: [EpisodeMetadata]
            if let current = self.streamPlaybackItem, let ref = StreamSeriesRef(item: current) {
                episodes = await StreamEpisodeNavigator.episodes(for: ref, season: season)
                    .map { $0.episodeMetadata(baseId: ref.baseId) }
            } else {
                episodes = await self.loadPlexEpisodes(season: season)
            }
            guard !Task.isCancelled, self.episodeBrowserSeason == season else { return }
            self.episodeBrowserEpisodes = episodes
            self.isLoadingEpisodeBrowser = false
        }
    }

    private func loadPlexSeasonNumbers() async -> [Int] {
        if episodeBrowserPlexSeasonKeys.isEmpty, let show = item.grandparentRatingKey.flatMap(PlexPlaybackSource.scopedKey(of:)) {
            episodeBrowserPlexSeasonKeys = await plexSeasons(of: show)
        }
        return episodeBrowserPlexSeasonKeys.keys.sorted()
    }

    /// The show's seasons on the server(s) it is on: number and key.
    func plexSeasons(of show: String) async -> [Int: String] {
        struct Season: Decodable { let ratingKey: String?, index: Int?, type: String? }
        struct Answer: Decodable { let Metadata: [Season]? }
        let answer: Answer? = try? await api.get("/api/plex/dir/library/metadata/\(show)/children")
        let seasons = (answer?.Metadata ?? []).filter { ($0.type ?? "season") == "season" }
        return Dictionary(seasons.compactMap { season in season.index.flatMap { index in season.ratingKey.map { (index, $0) } } }, uniquingKeysWith: { first, _ in first })
    }

    func plexEpisodes(ofSeason key: String) async -> [EpisodeMetadata] {
        struct Answer: Decodable { let Metadata: [EpisodeMetadata]? }
        let answer: Answer? = try? await api.get("/api/plex/dir/library/metadata/\(key)/children")
        return (answer?.Metadata ?? []).sorted { ($0.index ?? 0) < ($1.index ?? 0) }
    }

    private func loadPlexEpisodes(season: Int) async -> [EpisodeMetadata] {
        guard let key = episodeBrowserPlexSeasonKeys[season] else { return [] }
        return await plexEpisodes(ofSeason: key)
    }

    // MARK: - Sources

    /// Refreshes the list the first time the panel opens for a title: playback can
    /// start from a cached source or before slower addons have answered.
    func refreshStreamSourcesIfNeeded() {
        guard let key = streamPlaybackItem?.contentKey, streamSourcesRefreshedKey != key else { return }
        streamSourcesRefreshedKey = key
        refreshStreamSources()
    }

    /// Fetches every addon's sources for the current title.
    func refreshStreamSources() {
        guard sourceKind == .stream, !isLoadingStreamSources,
              let current = streamPlaybackItem,
              let identity = StreamRecoveryService.identity(for: current, source: "player-sources") else { return }
        isLoadingStreamSources = true
        Task { [weak self] in
            let results = await StreamRecoveryService.fetchStreams(identity: identity, title: current.showTitle ?? current.title)
            guard let self else { return }
            self.isLoadingStreamSources = false
            var streams = (results ?? []).flatMap(\.streams).filter(\.playable)
            guard !streams.isEmpty else { return }
            let uri = self.streamPlaybackItem?.uri
            if let playing = streams.first(where: { $0.url == uri }) {
                self.currentStremioSourceId = playing.id
            } else if var playing = self.currentStremioStream {
                // The addon left the playing source out this time (aggregators vary between
                // fetches). Keep it, first in its addon's group, so it stays listed and ticked.
                // A new id: positional ids in the new list may already use its old one.
                playing.id = "playing-\(playing.id)"
                let index = streams.firstIndex { $0.addonName == playing.addonName } ?? 0
                streams.insert(playing, at: index)
                self.currentStremioSourceId = playing.id
            } else {
                self.currentStremioSourceId = nil
            }
            self.availableStremioSources = streams
        }
    }
}
