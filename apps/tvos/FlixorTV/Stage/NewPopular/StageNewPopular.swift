//
//  StageNewPopular.swift
//  FlixorTV
//
//  New & Popular on the stage: stacked rows in the order a TV shows them
//  (what's trending, the two Top 10 charts with their numerals, what's coming
//  with its date, and what people are waiting for). The stage above follows
//  focus exactly as it does on Home. The Top 10 Lists rows from Settings
//  (FlixPatrol / Streaming Availability) follow the TMDB and Trakt charts.
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageNewPopularModel: ObservableObject {
    @Published private(set) var rows: [StageHomeController.Row] = [] {
        didSet { onChange?() }
    }
    /// Tells the page's controller that rows arrived.
    var onChange: (() -> Void)?
    private var hasLoaded = false
    private let api = APIClient.shared
    /// Top 10 Lists rows (StageTop10Rows), kept apart so they reload on their own.
    private var top10Rows: [StageHomeController.Row] = []
    private var baseRows: [StageHomeController.Row] = []
    private var top10Observer: NSObjectProtocol?

    init() {
        top10Observer = NotificationCenter.default.addObserver(forName: StageTop10Rows.didChange, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in await self?.reloadTop10() }
        }
    }

    private func publish() {
        // The service charts go after the two Top 10 charts of the page.
        var merged = baseRows
        let at = (merged.lastIndex { $0.kind == .ranked }).map { $0 + 1 } ?? min(2, merged.count)
        merged.insert(contentsOf: top10Rows, at: at)
        rows = merged
    }

    private func reloadTop10() async {
        top10Rows = StageTop10Rows.cachedRows()
        publish()
        top10Rows = await StageTop10Rows.homeRows()
        publish()
    }
    nonisolated private static let images = "https://image.tmdb.org/t/p/"

    func loadIfNeeded() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        async let trendingMovies = trending("movie")
        async let trendingShows = trending("tv")
        async let topMovies = chart("movies")
        async let topShows = chart("shows")
        async let upcoming = comingSoon()
        async let anticipated = worthTheWait()
        top10Rows = StageTop10Rows.cachedRows()

        var built: [StageHomeController.Row] = []
        func add(_ row: StageHomeController.Row?) {
            if let row, !row.items.isEmpty { built.append(row) }
        }
        add(await trendingMovies)
        add(await trendingShows)
        // Rows appear as they arrive; the charts need a lookup per title.
        baseRows = built
        publish()
        add(await topMovies)
        add(await topShows)
        baseRows = built
        publish()
        add(await upcoming)
        add(await anticipated)
        baseRows = built
        publish()
        top10Rows = await StageTop10Rows.homeRows()
        publish()
        if built.isEmpty && top10Rows.isEmpty { hasLoaded = false }
    }

    // MARK: Rows

    private func trending(_ mediaType: String) async -> StageHomeController.Row? {
        guard let response = try? await api.getTMDBTrending(mediaType: mediaType, timeWindow: "week") else { return nil }
        let items = response.results.prefix(20).map { Self.item($0, mediaType: mediaType) }
        return .init(id: "np-trending-\(mediaType)", title: mediaType == "movie" ? "Trending Movies" : "Trending TV Shows", kind: .poster, items: Array(items))
    }

    private func chart(_ media: String) async -> StageHomeController.Row? {
        guard let response = try? await api.getTraktMostWatched(media: media, period: "weekly", limit: 10) else { return nil }
        let isMovies = media == "movies"
        let references: [(id: Int, title: String, year: Int?)] = response.prefix(10).compactMap { entry in
            if isMovies, let movie = entry.movie, let id = movie.ids?.tmdb { return (id, movie.title ?? "Unknown", movie.year) }
            if !isMovies, let show = entry.show, let id = show.ids?.tmdb { return (id, show.title ?? "Unknown", show.year) }
            return nil
        }
        let items = await details(references, mediaType: isMovies ? "movie" : "tv")
        return .init(id: "np-top-\(media)", title: isMovies ? "Top 10 Movies This Week" : "Top 10 TV Shows This Week", kind: .ranked, items: items)
    }

    private func comingSoon() async -> StageHomeController.Row? {
        guard let response = try? await api.getTMDBUpcoming(region: Locale.current.region?.identifier ?? "US", page: 1) else { return nil }
        let today = Self.dayFormatter.string(from: Date())
        let upcoming = response.results
            .filter { ($0.release_date ?? "") >= today }
            .sorted { ($0.release_date ?? "") < ($1.release_date ?? "") }
        let source = upcoming.isEmpty ? response.results : upcoming
        var badges: [String: String] = [:]
        let items = source.prefix(20).map { entry -> MediaItem in
            let item = Self.item(entry, mediaType: "movie")
            if let date = entry.release_date.flatMap(Self.shortDate) { badges[item.id] = date }
            return item
        }
        return .init(id: "np-coming-soon", title: "Coming Soon", kind: .poster, items: Array(items), badges: badges)
    }

    private func worthTheWait() async -> StageHomeController.Row? {
        guard let response = try? await api.getTraktAnticipated(media: "movies", limit: 20) else { return nil }
        let references: [(id: Int, title: String, year: Int?)] = response.compactMap { entry in
            guard let movie = entry.movie, let id = movie.ids?.tmdb else { return nil }
            return (id, movie.title ?? "Unknown", movie.year)
        }
        return .init(id: "np-anticipated", title: "Worth the Wait", kind: .poster, items: await details(references, mediaType: "movie"))
    }

    // MARK: Mapping

    private static func item(_ entry: TMDBMediaItem, mediaType: String) -> MediaItem {
        TitleReleases.note(mediaType, entry.id, entry.release_date ?? entry.first_air_date)
        return MediaItem(
            id: "tmdb:\(mediaType):\(entry.id)",
            title: entry.title ?? entry.name ?? "Unknown",
            type: mediaType == "tv" ? "show" : "movie",
            thumb: entry.poster_path.map { "\(images)w500\($0)" },
            art: entry.backdrop_path.map { "\(images)w1280\($0)" },
            year: (entry.release_date ?? entry.first_air_date)?.split(separator: "-").first.flatMap { Int($0) },
            rating: entry.vote_average,
            duration: nil,
            viewOffset: nil,
            summary: entry.overview,
            grandparentTitle: nil,
            grandparentThumb: nil,
            grandparentArt: nil,
            parentIndex: nil,
            index: nil
        )
    }

    /// Trakt charts carry ids only: artwork and summaries come from TMDB, in order.
    private func details(_ references: [(id: Int, title: String, year: Int?)], mediaType: String) async -> [MediaItem] {
        await withTaskGroup(of: (Int, MediaItem).self) { group in
            for (index, reference) in references.enumerated() {
                group.addTask { [api] in
                    var poster: String?
                    var backdrop: String?
                    var overview: String?
                    var rating: Double?
                    if mediaType == "movie", let details = try? await api.getTMDBMovieDetails(id: String(reference.id)) {
                        (poster, backdrop, overview, rating) = (details.posterPath, details.backdropPath, details.overview, details.voteAverage)
                        TitleReleases.note(mediaType, reference.id, details.releaseDate)
                    } else if mediaType == "tv", let details = try? await api.getTMDBTVDetails(id: String(reference.id)) {
                        (poster, backdrop, overview, rating) = (details.posterPath, details.backdropPath, details.overview, details.voteAverage)
                        TitleReleases.note(mediaType, reference.id, details.firstAirDate)
                    }
                    let item = MediaItem(
                        id: "tmdb:\(mediaType):\(reference.id)",
                        title: reference.title,
                        type: mediaType == "tv" ? "show" : "movie",
                        thumb: poster.map { "\(Self.images)w500\($0)" },
                        art: backdrop.map { "\(Self.images)w1280\($0)" },
                        year: reference.year,
                        rating: rating,
                        duration: nil,
                        viewOffset: nil,
                        summary: overview,
                        grandparentTitle: nil,
                        grandparentThumb: nil,
                        grandparentArt: nil,
                        parentIndex: nil,
                        index: nil
                    )
                    return (index, item)
                }
            }
            var found: [(Int, MediaItem)] = []
            for await result in group { found.append(result) }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    /// "2026-12-19" as "Dec 19" (with the year when it is not this one).
    private static func shortDate(_ day: String) -> String? {
        guard let date = dayFormatter.date(from: day) else { return nil }
        let sameYear = Calendar.current.isDate(date, equalTo: Date(), toGranularity: .year)
        return date.formatted(sameYear ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
    }
}

extension StageHomeController {
    /// The New & Popular page: Home's stage and rows, fed by its own model.
    static func newPopular(homeViewModel: TVHomeViewModel, model: StageNewPopularModel) -> StageHomeController {
        let controller = StageHomeController(viewModel: homeViewModel)
        controller.placePrefix = "newpopular"
        controller.rowsOverride = { [weak model] in model?.rows ?? [] }
        controller.loader = { [weak model] in await model?.loadIfNeeded() }
        model.onChange = { [weak controller] in controller?.rebuild() }
        return controller
    }
}
