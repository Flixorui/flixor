//
//  StageHomeSources.swift
//  FlixorTV
//
//  Rows Home gets from outside the Plex view model, as on the Mac
//  (HomeViewModel): a row per Stremio addon catalog, and the whole Home for
//  Stremio-only mode (local Continue Watching, addon catalogs, TMDB lists).
//

import Combine
import FlixorKit
import Foundation

// MARK: - Settings shared with the Mac

extension UserDefaults {
    private enum StageCatalogKeys {
        static let showCatalogRows = "stremioShowCatalogRows"
        static let useAddonPosters = "stremioUseAddonPosters"
        static let localWatchHistory = "localWatchHistory"
    }

    /// The Mac's "Catalog Rows on Home" (Settings > Stremio). Defaults on: a
    /// user who installed a catalog addon wants to see it.
    var stageShowStremioCatalogRows: Bool {
        get { object(forKey: profileKey(StageCatalogKeys.showCatalogRows)) as? Bool ?? true }
        set { set(newValue, forKey: profileKey(StageCatalogKeys.showCatalogRows)) }
    }

    /// The Mac's "use the posters addons supply" switch. Off: plain TMDB posters.
    var stageStremioUseAddonPosters: Bool {
        bool(forKey: profileKey(StageCatalogKeys.useAddonPosters))
    }

    /// The Mac's local watch history (LocalLibraryStore), most recent first.
    /// Written by stream playback in Stremio-only mode.
    var stageLocalWatchHistory: [WatchHistoryEntry] {
        guard let data = data(forKey: profileKey(StageCatalogKeys.localWatchHistory)),
              let entries = try? JSONDecoder().decode([String: WatchHistoryEntry].self, from: data) else { return [] }
        return entries.values.sorted { $0.updatedAt > $1.updatedAt }
    }
}

// MARK: - Addon catalog rows

/// One Home row per browsable catalog of the installed addons, in addon
/// priority order, at most eight (the Mac's `fetchStremioCatalogSections`).
@MainActor
final class StageCatalogRows: ObservableObject {
    struct CatalogRow: Equatable {
        let id: String
        let title: String
        let addonName: String
        let items: [MediaItem]
    }

    @Published private(set) var rows: [CatalogRow] = []
    /// True once a load finished (rows may be empty).
    @Published private(set) var isLoaded = false
    private var loadTask: Task<Void, Never>?
    private var generation = 0

    static let maxRows = 8

    func reload() {
        loadTask?.cancel()
        generation += 1
        let generation = generation
        guard UserDefaults.standard.stageShowStremioCatalogRows else {
            rows = []
            isLoaded = true
            return
        }
        loadTask = Task { [weak self] in
            let loaded = await Self.fetchRows()
            guard let self, !Task.isCancelled, generation == self.generation else { return }
            if loaded != self.rows { self.rows = loaded }
            self.isLoaded = true
        }
    }

    private static func fetchRows() async -> [CatalogRow] {
        let catalogs = Array(await StremioService.shared.getBrowsableCatalogs().prefix(maxRows))
        guard !catalogs.isEmpty else { return [] }
        return await withTaskGroup(of: (Int, CatalogRow?).self) { group in
            for (index, entry) in catalogs.enumerated() {
                group.addTask {
                    let previews = (try? await StremioService.shared.fetchCatalog(
                        installationId: entry.installationId, type: entry.catalog.type, catalogId: entry.catalog.catalogId, limit: 20
                    )) ?? []
                    let items = await StageCatalogMapper.shared.mediaItems(from: previews)
                    guard !items.isEmpty else { return (index, nil) }
                    return (index, CatalogRow(id: "stremio-catalog-\(entry.id)", title: entry.catalog.displayName, addonName: entry.addonName, items: items))
                }
            }
            var byIndex: [Int: CatalogRow] = [:]
            for await (index, row) in group { if let row { byIndex[index] = row } }
            return catalogs.indices.compactMap { byIndex[$0] }
        }
    }
}

/// Turns addon catalog entries into items the rest of the app opens: IMDb ids
/// become `tmdb:<media>:<id>` so Details, seasons and "Choose a Source" work
/// unchanged. The Mac's StremioCatalogMapper, for the Apple TV's MediaItem.
actor StageCatalogMapper {
    static let shared = StageCatalogMapper()

    private var tmdbIdCache: [String: Int?] = [:]
    private var posterPathCache: [String: String] = [:]
    private let lookupBatchSize = 10

    func mediaItems(from previews: [StremioMetaPreview]) async -> [MediaItem] {
        guard !previews.isEmpty else { return [] }
        var resolved: [Int: MediaItem] = [:]
        let indexed = Array(previews.enumerated())
        var start = 0
        while start < indexed.count {
            let batch = indexed[start..<min(start + lookupBatchSize, indexed.count)]
            await withTaskGroup(of: (Int, MediaItem).self) { group in
                for (index, preview) in batch {
                    group.addTask { (index, await self.mediaItem(from: preview)) }
                }
                for await (index, item) in group { resolved[index] = item }
            }
            start += lookupBatchSize
        }
        return previews.indices.compactMap { resolved[$0] }
    }

    func mediaItem(from preview: StremioMetaPreview) async -> MediaItem {
        let isSeries = preview.type == "series"
        let itemId = await resolveItemId(for: preview, isSeries: isSeries)
        let tmdbPoster = preview.imdbId.flatMap { posterPathCache[$0] }.map { "https://image.tmdb.org/t/p/w500\($0)" }
        let poster = UserDefaults.standard.stageStremioUseAddonPosters ? preview.poster : (tmdbPoster ?? preview.poster)
        return MediaItem(
            id: itemId,
            title: preview.name,
            type: isSeries ? "show" : "movie",
            thumb: poster,
            art: preview.background,
            year: preview.year,
            rating: preview.imdbRating.flatMap(Double.init),
            duration: nil,
            viewOffset: nil,
            summary: preview.description,
            grandparentTitle: nil,
            grandparentThumb: nil,
            grandparentArt: nil,
            parentIndex: nil,
            index: nil
        )
    }

    private func resolveItemId(for preview: StremioMetaPreview, isSeries: Bool) async -> String {
        let media = isSeries ? "tv" : "movie"
        if preview.id.hasPrefix("tmdb:"), let numeric = preview.id.split(separator: ":").last {
            return "tmdb:\(media):\(numeric)"
        }
        if let imdbId = preview.imdbId, let tmdbId = await tmdbId(forImdbId: imdbId, isSeries: isSeries) {
            return "tmdb:\(media):\(tmdbId)"
        }
        return "stremio:\(preview.type):\(preview.id)"
    }

    private func tmdbId(forImdbId imdbId: String, isSeries: Bool) async -> Int? {
        if let cached = tmdbIdCache[imdbId] { return cached }
        guard let response = try? await FlixorCore.shared.tmdb.findByExternalId(imdbId) else { return nil }
        let match = isSeries ? (response.tvResults.first ?? response.movieResults.first) : (response.movieResults.first ?? response.tvResults.first)
        tmdbIdCache[imdbId] = match?.id
        if let match { TitleReleases.note(isSeries ? "tv" : "movie", match.id, match.releaseDate ?? match.firstAirDate) }
        if let path = match?.posterPath { posterPathCache[imdbId] = path }
        return match?.id
    }
}

// MARK: - Stremio-only Home

/// Home without Plex (the Mac's `loadStremioHomeScreen` and
/// `stremioExtraRowGroups`): Continue Watching from the local watch history,
/// then addon catalogs, TMDB trending, popular, genre, top rated and upcoming
/// lists. The Row Sources switches apply as on the Mac.
@MainActor
final class StageStremioHome: ObservableObject {
    struct Section: Equatable {
        let id: String
        let title: String
        let items: [MediaItem]
    }

    @Published private(set) var continueWatching: [MediaItem] = []
    /// When each Continue Watching item was last played, for merging Trakt in.
    private(set) var activity: [String: Date] = [:]
    @Published private(set) var sections: [Section] = []
    @Published private(set) var isLoading = false
    @Published private(set) var isLoaded = false
    private var loadTask: Task<Void, Never>?
    private var historyObserver: AnyCancellable?

    private enum Media: String { case movie, tv }
    private enum Kind { case trending, popular, topRated, upcoming, genre(String) }

    private static let genreRows: [(title: String, media: Media, genreId: String)] = [
        ("Action Movies", .movie, "28"),
        ("Comedy Movies", .movie, "35"),
        ("Sci-Fi & Fantasy Shows", .tv, "10765"),
        ("Thriller Movies", .movie, "53"),
        ("Animated Shows", .tv, "16"),
        ("Documentaries", .movie, "99"),
    ]

    init() {
        historyObserver = NotificationCenter.default.publisher(for: Notification.Name("localWatchHistoryDidChange"))
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.loadContinueWatching() }
    }

    func load(force: Bool = false) {
        guard force || (!isLoaded && loadTask == nil) else { return }
        loadContinueWatching()
        loadTask?.cancel()
        isLoading = sections.isEmpty
        loadTask = Task { [weak self] in
            guard let self else { return }
            let loaded = await self.fetchLists()
            guard !Task.isCancelled else { return }
            self.sections = loaded
            self.isLoading = false
            self.isLoaded = true
            self.loadTask = nil
        }
    }

    func loadContinueWatching() {
        let history = UserDefaults.standard.stageLocalWatchHistory
        var dates: [String: Date] = [:]
        for entry in history {
            guard let id = entry.mediaItemId else { continue }
            dates[id] = max(dates[id] ?? entry.updatedAt, entry.updatedAt)
        }
        activity = dates
        continueWatching = history.compactMap(Self.mediaItem(from:))
    }

    /// The Mac's `makeMediaItem(from:)`: episodes open their series.
    private static func mediaItem(from entry: WatchHistoryEntry) -> MediaItem? {
        guard let itemId = entry.mediaItemId else { return nil }
        let isEpisode = entry.mediaType == .episode
        return MediaItem(
            id: itemId,
            title: isEpisode ? (entry.episodeTitle ?? entry.title) : entry.title,
            type: isEpisode ? "episode" : "movie",
            thumb: entry.posterURL,
            art: entry.backdropURL,
            year: nil,
            rating: nil,
            duration: entry.durationMs,
            viewOffset: entry.positionMs,
            summary: nil,
            grandparentTitle: isEpisode ? entry.title : nil,
            grandparentThumb: isEpisode ? entry.posterURL : nil,
            grandparentArt: isEpisode ? entry.backdropURL : nil,
            parentIndex: entry.seasonNumber,
            index: entry.episodeNumber
        )
    }

    private func fetchLists() async -> [Section] {
        let settings = TVProfileSettings.shared
        var specs: [(id: String, title: String, media: Media, kind: Kind)] = []
        if settings.showTrendingRows {
            specs.append(("tmdb-trending-movies", "Trending Movies", .movie, .trending))
            specs.append(("tmdb-trending-tv", "Trending TV Shows", .tv, .trending))
        }
        if settings.showPlexPopular {
            specs.append(("tmdb-popular-movies", "Popular Movies", .movie, .popular))
            specs.append(("tmdb-popular-tv", "Popular TV Shows", .tv, .popular))
        }
        for row in Self.genreRows {
            specs.append(("tmdb-genre-\(row.media.rawValue)-\(row.genreId)", row.title, row.media, .genre(row.genreId)))
        }
        specs.append(("tmdb-top-rated-movies", "Top Rated Movies", .movie, .topRated))
        specs.append(("tmdb-upcoming", "Coming Soon", .movie, .upcoming))

        return await withTaskGroup(of: (Int, Section?).self) { group in
            for (index, spec) in specs.enumerated() {
                group.addTask {
                    let items = await Self.fetch(media: spec.media, kind: spec.kind)
                    return (index, items.isEmpty ? nil : Section(id: spec.id, title: spec.title, items: items))
                }
            }
            var byIndex: [Int: Section] = [:]
            for await (index, section) in group { if let section { byIndex[index] = section } }
            return specs.indices.compactMap { byIndex[$0] }
        }
    }

    private static func fetch(media: Media, kind: Kind) async -> [MediaItem] {
        let tmdb = FlixorCore.shared.tmdb
        let response: TMDBResultsResponse?
        switch kind {
        case .trending: response = media == .movie ? try? await tmdb.getTrendingMovies(timeWindow: "week") : try? await tmdb.getTrendingTV(timeWindow: "week")
        case .popular: response = media == .movie ? try? await tmdb.getPopularMovies() : try? await tmdb.getPopularTV()
        case .topRated: response = media == .movie ? try? await tmdb.getTopRatedMovies() : try? await tmdb.getTopRatedTV()
        case .upcoming: response = try? await tmdb.getUpcomingMovies()
        case .genre(let id): response = media == .movie ? try? await tmdb.discoverMovies(withGenres: id) : try? await tmdb.discoverTV(withGenres: id)
        }
        return (response?.results ?? []).prefix(20).map { result in
            let date = media == .movie ? result.releaseDate : result.firstAirDate
            TitleReleases.note(media.rawValue, result.id, date)
            return MediaItem(
                id: "tmdb:\(media.rawValue):\(result.id)",
                title: result.title ?? result.name ?? "",
                type: media == .movie ? "movie" : "show",
                thumb: tmdb.getPosterUrl(path: result.posterPath, size: "w500"),
                art: tmdb.getBackdropUrl(path: result.backdropPath, size: "w1280"),
                year: date.flatMap { Int($0.prefix(4)) },
                rating: result.voteAverage,
                duration: nil,
                viewOffset: nil,
                summary: result.overview,
                grandparentTitle: nil,
                grandparentThumb: nil,
                grandparentArt: nil,
                parentIndex: nil,
                index: nil
            )
        }
    }
}
