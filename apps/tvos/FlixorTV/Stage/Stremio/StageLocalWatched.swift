//
//  StageLocalWatched.swift
//  FlixorTV
//
//  "Mark watched" without Plex: the Mac's WatchStateService writes titles
//  that have no Plex copy to the local store (LocalLibraryStore with
//  LocalWatchedEntry). Details uses this in Stremio-only mode, for the movie,
//  the whole show (every aired episode) and single episodes. Marking watched
//  also clears the title's resume points and Continue Watching entries, as
//  on the Mac.
//

import FlixorKit
import SwiftUI

@MainActor
final class StageLocalWatchState {
    /// Details redraws when this changes.
    var onChange: (() -> Void)?

    private(set) var titleWatched = false
    private var watchedEpisodes: Set<String> = []
    private var tmdbId: Int?
    private var imdbId: String?
    private var isShow = false

    private let store = LocalLibraryStore.shared

    /// Without Plex there is no other place to keep watched state.
    static var applies: Bool { isStremioOnlyMode }

    private static func key(_ season: Int, _ episode: Int) -> String { "\(season):\(episode)" }

    func isEpisodeWatched(season: Int?, episode: Int) -> Bool {
        guard let season else { return false }
        return watchedEpisodes.contains(Self.key(season, episode))
    }

    func load(isShow: Bool, tmdbId: Int?, imdbId: String?) async {
        self.isShow = isShow
        self.tmdbId = tmdbId
        self.imdbId = imdbId?.isEmpty == true ? nil : imdbId
        await reload()
    }

    private func reload() async {
        guard tmdbId != nil || imdbId != nil else { return }
        if isShow {
            let entries = await store.watchedEpisodes(tmdbId: tmdbId, imdbId: imdbId)
            watchedEpisodes = Set(entries.compactMap { entry in
                guard let s = entry.seasonNumber, let e = entry.episodeNumber else { return nil }
                return Self.key(s, e)
            })
            // The whole show reads as watched once every aired episode is.
            if watchedEpisodes.isEmpty {
                titleWatched = false
            } else if let tmdbId, let aired = try? await Self.airedEpisodes(showTmdbId: tmdbId) {
                titleWatched = !aired.isEmpty && aired.allSatisfy { watchedEpisodes.contains(Self.key($0.season, $0.episode)) }
            }
        } else {
            titleWatched = await store.isWatched(mediaType: .movie, tmdbId: tmdbId, imdbId: imdbId)
        }
        onChange?()
    }

    /// The hero's Mark Watched: the movie, or every aired episode of the show.
    /// Returns the message to show.
    func toggleTitle() async -> String {
        guard tmdbId != nil || imdbId != nil else { return "Couldn't update the watched state: no TMDB or IMDb id" }
        if titleWatched {
            let removed = isShow
                ? await store.removeWatched(mediaType: .episode, tmdbId: tmdbId, imdbId: imdbId)
                : await store.removeWatched(mediaType: .movie, tmdbId: tmdbId, imdbId: imdbId)
            await reload()
            return removed > 0 ? "Marked as unwatched" : "Nothing to change"
        }
        let now = Date()
        var entries: [LocalWatchedEntry] = []
        if isShow {
            guard let tmdbId, let aired = try? await Self.airedEpisodes(showTmdbId: tmdbId), !aired.isEmpty else {
                return "Couldn't update the watched state: no aired episodes found"
            }
            entries = aired.compactMap {
                LocalWatchedEntry(mediaType: .episode, tmdbId: tmdbId, imdbId: imdbId, seasonNumber: $0.season, episodeNumber: $0.episode, watchedAt: now)
            }
        } else {
            entries = [LocalWatchedEntry(mediaType: .movie, tmdbId: tmdbId, imdbId: imdbId, watchedAt: now)].compactMap { $0 }
        }
        await store.markWatched(entries)
        await clearProgress(season: nil, episode: nil)
        await reload()
        return "Marked as watched"
    }

    func toggleEpisode(season: Int, episode: Int) async -> String {
        if isEpisodeWatched(season: season, episode: episode) {
            await store.removeWatched(mediaType: .episode, tmdbId: tmdbId, imdbId: imdbId, season: season, episode: episode)
            await reload()
            return "Marked as unwatched"
        }
        guard let entry = LocalWatchedEntry(mediaType: .episode, tmdbId: tmdbId, imdbId: imdbId, seasonNumber: season, episodeNumber: episode) else {
            return "Couldn't update the watched state: no TMDB or IMDb id"
        }
        await store.markWatched([entry])
        await clearProgress(season: season, episode: episode)
        await reload()
        return "Marked as watched"
    }

    /// Resume points and Continue Watching entries go once a title is watched.
    private func clearProgress(season: Int?, episode: Int?) async {
        let isMovie = !isShow
        _ = await StremioResumeStore.shared.removeAll(isMovie: isMovie, tmdbId: tmdbId, imdbId: imdbId, season: season, episode: episode)
        await store.removeHistory(mediaType: isMovie ? .movie : .episode, tmdbId: tmdbId, imdbId: imdbId, season: season, episode: episode)
    }

    /// Every episode that has aired (air date today or earlier), specials left out.
    private static func airedEpisodes(showTmdbId: Int) async throws -> [(season: Int, episode: Int)] {
        let tmdb = FlixorCore.shared.tmdb
        let details = try await tmdb.getTVDetails(id: showTmdbId)
        let today = dayFormatter.string(from: Date())
        var result: [(Int, Int)] = []
        for season in details.seasons.compactMap(\.seasonNumber).filter({ $0 > 0 }) {
            guard let detail = try? await tmdb.getSeasonDetails(tvId: showTmdbId, seasonNumber: season) else { continue }
            for episode in detail.episodes {
                guard let number = episode.episodeNumber, let air = episode.airDate, !air.isEmpty, air <= today else { continue }
                result.append((season, number))
            }
        }
        return result
    }

    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return f
    }()
}
