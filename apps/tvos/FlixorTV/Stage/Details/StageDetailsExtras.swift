//
//  StageDetailsExtras.swift
//  FlixorTV
//
//  The data behind the Details sections the Apple TV gained from the Mac:
//  the TMDB collection, MyBluray (age ratings, Common Sense, IMDb parents
//  guide, digital and physical releases, Apple TV trailers), Trakt comments
//  and TMDB episode ratings. Loading follows the Mac's DetailsViewModel and
//  section models; every switch is the Mac's MyBluray option.
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageDetailsExtras: ObservableObject {
    enum Phase: Equatable {
        case idle, loading, loaded, empty
        case failed(String)
    }

    /// The facts the loads need, taken from the Details view model once it settled.
    struct Identity: Equatable {
        var imdbId: String?
        var tmdbId: Int?
        var isMovie: Bool
        var isSeason: Bool
        var isEpisode: Bool
        var season: Int?
        var episode: Int?
    }

    // Collection (DetailsCollectionModel)
    @Published private(set) var collection: TMDBCollectionDetails?
    // MyBluray title record and parents guide (DetailsViewModel+Ratings)
    @Published private(set) var title: MBTitle?
    @Published private(set) var guide: MBParentsGuide?
    @Published private(set) var whereToWatch: WhereToWatch?
    // Physical releases (DetailsPhysicalModel)
    @Published private(set) var physicalPhase: Phase = .idle
    @Published private(set) var editions: [MBEditionSummary] = []
    @Published private(set) var physicalCountry: String?
    @Published private(set) var physicalUsedFallback = false
    // Trakt comments (DetailsCommentsModel)
    @Published private(set) var commentsPhase: Phase = .idle
    @Published private(set) var comments: [TraktComment] = []
    @Published private(set) var commentsTotal = 0
    // Apple TV trailers, best first (TrailerService)
    @Published private(set) var appleTrailers: [TVTrailer] = []
    @Published private(set) var appleThumbnails: [String: URL] = [:]
    // TMDB rating of each episode of the season showing
    @Published private(set) var episodeRatings: [Int: Double] = [:]

    private(set) var identity: Identity?
    private var tasks: [Task<Void, Never>] = []
    private var ratingsKey: String?
    private let store = MyBluraySettingsStore.shared

    // MARK: Loading

    func load(_ identity: Identity) {
        guard identity != self.identity else { return }
        self.identity = identity
        tasks.forEach { $0.cancel() }
        tasks = []
        reset()

        tasks.append(Task { await loadCollection(identity) })
        tasks.append(Task { await loadMyBluray(identity) })
        tasks.append(Task { await loadPhysical(identity) })
        tasks.append(Task { await loadComments(identity) })
    }

    /// Settings changed (MyBluray options, the key): load again.
    func reload() {
        guard let identity else { return }
        self.identity = nil
        load(identity)
    }

    private func reset() {
        collection = nil
        title = nil
        guide = nil
        whereToWatch = nil
        physicalPhase = .idle
        editions = []
        physicalCountry = nil
        physicalUsedFallback = false
        commentsPhase = .idle
        comments = []
        commentsTotal = 0
        appleTrailers = []
        appleThumbnails = [:]
    }

    private func loadCollection(_ identity: Identity) async {
        guard identity.isMovie, !identity.isEpisode, let id = identity.tmdbId else { return }
        let result = try? await FlixorCore.shared.tmdb.getCollection(forMovieId: id)
        guard !Task.isCancelled, self.identity == identity else { return }
        collection = (result?.parts.count ?? 0) > 1 ? result : nil
    }

    private var defaults: UserDefaults { .standard }

    private func loadMyBluray(_ identity: Identity) async {
        var imdb = identity.imdbId.flatMap(MyBlurayService.normalizedImdbId)
        if imdb == nil, let tmdb = identity.tmdbId {
            imdb = await MediaIdentityResolver.shared.imdbId(tmdbId: tmdb, isShow: !identity.isMovie)
        }
        guard let imdb, !Task.isCancelled else { return }
        let wantsTitle = [.ratings, .ageRatings, .commonSense, .appleTrailers].contains { defaults.myblurayOptionActive($0) }
        let wantsGuide = defaults.myblurayOptionActive(.imdbGuide)
        let wantsStores = defaults.myblurayOptionActive(.whereToWatch) && !identity.isSeason && !identity.isEpisode

        async let titleResult: MBTitle? = wantsTitle ? (try? await MyBlurayService.shared.title(imdbId: imdb)) : nil
        async let guideResult: MBParentsGuide? = wantsGuide ? (try? await MyBlurayService.shared.parentsGuide(imdbId: imdb)) : nil
        async let storesResult: WhereToWatch? = wantsStores ? await MyBlurayService.whereToWatch(imdbId: imdb, isMovie: identity.isMovie) : nil
        let (fetchedTitle, fetchedGuide, fetchedStores) = await (titleResult, guideResult, storesResult)
        guard !Task.isCancelled, self.identity == identity else { return }
        title = fetchedTitle
        guide = fetchedGuide
        whereToWatch = fetchedStores
        buildAppleTrailers(fetchedTitle)
    }

    /// Apple TV trailers before YouTube ones, as the Mac's TrailerService ranks them.
    private func buildAppleTrailers(_ title: MBTitle?) {
        guard let title, defaults.myblurayOptionActive(.appleTrailers) else {
            appleTrailers = []
            return
        }
        let includeBonus = defaults.myblurayOptionActive(.bonusVideos)
        var thumbnails: [String: URL] = [:]
        let ranked = title.directAppleVideos.compactMap { video -> (rank: Int, trailer: TVTrailer)? in
            guard let raw = video.playbackUrl, let url = URL(string: raw) else { return nil }
            let kind = (video.kind ?? "trailer").lowercased()
            let label = (video.title ?? "").trimmingCharacters(in: .whitespaces)
            let type = label.lowercased() == "teaser" ? "Teaser" : kind.capitalized
            let rank = type == "Trailer" ? 0 : (type == "Teaser" ? 1 : 2)
            guard includeBonus || rank <= 1 else { return nil }
            let name = label.isEmpty || label.caseInsensitiveCompare(title.title ?? "") == .orderedSame ? type : label
            let id = "apple:\(video.providerId ?? raw)"
            if let thumb = video.thumbnailUrl.flatMap(URL.init(string:)) { thumbnails[id] = thumb }
            return (rank, TVTrailer(id: id, name: name, key: video.providerId ?? raw, site: "Apple TV", type: type,
                                    official: true, publishedAt: nil, previewPlaybackURL: url))
        }
        appleThumbnails = thumbnails
        appleTrailers = ranked.enumerated()
            .sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
            .map(\.element.trailer)
    }

    private func loadPhysical(_ identity: Identity) async {
        guard identity.isMovie, !identity.isEpisode, store.isOn(.physicalReleases) else { return }
        var formats: [String] = []
        if store.isOn(.uhdFormat) { formats.append("4k") }
        if store.isOn(.blurayFormat) { formats.append("bluray") }
        guard !formats.isEmpty else { return }
        var imdb = identity.imdbId.flatMap(MyBlurayService.normalizedImdbId)
        if imdb == nil, let tmdb = identity.tmdbId {
            imdb = await MediaIdentityResolver.shared.imdbId(tmdbId: tmdb, isShow: false)
        }
        guard let imdb, !Task.isCancelled else { return }
        physicalPhase = .loading
        let market = store.effectiveDiscCountry
        let boxSets = store.isOn(.boxSets)
        let service = MyBlurayService.shared
        let movie: MBMovie?
        do {
            movie = try await service.movie(imdbId: imdb)
        } catch {
            guard self.identity == identity else { return }
            physicalPhase = .failed(MyBluraySettingsStore.message(for: error))
            return
        }
        guard self.identity == identity else { return }
        guard let movie else {
            physicalPhase = .empty
            return
        }
        var found = (try? await service.editions(movieId: movie.id, country: market, formats: formats)) ?? []
        var shown = market
        var fallback = false
        if !boxSets { found = found.filter { $0.bundle != true } }
        if found.isEmpty, market != nil {
            // Some films only came out elsewhere.
            found = (try? await service.editions(movieId: movie.id, country: nil, formats: formats)) ?? []
            if !boxSets { found = found.filter { $0.bundle != true } }
            shown = nil
            fallback = !found.isEmpty
        }
        guard !Task.isCancelled, self.identity == identity else { return }
        editions = found.sorted { a, b in
            let fa = a.format == "4k" ? 0 : 1, fb = b.format == "4k" ? 0 : 1
            if fa != fb { return fa < fb }
            return (a.releaseDate ?? "") > (b.releaseDate ?? "")
        }
        physicalCountry = shown
        physicalUsedFallback = fallback
        physicalPhase = editions.isEmpty ? .empty : .loaded
    }

    // MARK: Comments

    func retryComments() {
        guard let identity else { return }
        tasks.append(Task { await loadComments(identity) })
    }

    private func loadComments(_ identity: Identity) async {
        commentsPhase = .loading
        let isShow = !identity.isMovie
        var traktID: String?
        if !identity.isEpisode && !identity.isSeason, let imdb = identity.imdbId, imdb.lowercased().hasPrefix("tt") {
            traktID = imdb
        } else if let id = await MediaIdentityResolver.shared.traktId(tmdbId: identity.tmdbId, imdbId: nil, isShow: isShow) {
            traktID = String(id)
        }
        guard !Task.isCancelled, self.identity == identity else { return }
        guard let traktID else {
            commentsPhase = .failed("Couldn't find this title on Trakt")
            return
        }
        let target: TraktCommentTarget
        if identity.isEpisode, let season = identity.season, let episode = identity.episode {
            target = .episode(showId: traktID, season: season, episode: episode)
        } else if identity.isSeason, let season = identity.season {
            target = .season(showId: traktID, season: season)
        } else {
            target = isShow ? .show(id: traktID) : .movie(id: traktID)
        }
        do {
            let page = try await FlixorCore.shared.trakt.getComments(for: target, sort: .likes, page: 1, limit: 20)
            guard !Task.isCancelled, self.identity == identity else { return }
            comments = page.items
            commentsTotal = page.itemCount
            commentsPhase = page.items.isEmpty ? .empty : .loaded
        } catch {
            guard self.identity == identity else { return }
            commentsPhase = .failed("Couldn't load comments from Trakt")
        }
    }

    // MARK: Episode ratings

    func loadEpisodeRatings(tmdbShowId: Int?, season: Int?) {
        guard DetailsSectionsStore.shared.showEpisodeRatings, let tmdbShowId, let season else {
            if !episodeRatings.isEmpty { episodeRatings = [:] }
            ratingsKey = nil
            return
        }
        let key = "\(tmdbShowId):\(season)"
        guard key != ratingsKey else { return }
        ratingsKey = key
        Task {
            let list = await EpisodeRatingsService.shared.ratings(tmdbShowId: tmdbShowId, season: season)
            guard ratingsKey == key else { return }
            episodeRatings = Dictionary(list.map { ($0.episode, $0.rating) }, uniquingKeysWith: { a, _ in a })
        }
    }

    // MARK: Season posters (Settings > Details > Season Picker > Posters)

    struct SeasonArt: Equatable {
        let poster: URL?
        let episodeCount: Int?
    }

    /// Poster and episode count by season number, from TMDB.
    @Published private(set) var seasonArt: [Int: SeasonArt] = [:]
    private var seasonArtShow: Int?

    func loadSeasonArt(tmdbShowId: Int?) {
        guard DetailsSectionsStore.shared.seasonPickerStyle == .posters, let tmdbShowId, tmdbShowId != seasonArtShow else { return }
        seasonArtShow = tmdbShowId
        Task {
            guard let details = try? await FlixorCore.shared.tmdb.getTVDetails(id: tmdbShowId), seasonArtShow == tmdbShowId else { return }
            var art: [Int: SeasonArt] = [:]
            for season in details.seasons {
                guard let number = season.seasonNumber else { continue }
                art[number] = SeasonArt(poster: season.posterPath.flatMap { URL(string: "https://image.tmdb.org/t/p/w342\($0)") },
                                        episodeCount: season.episodeCount)
            }
            seasonArt = art
        }
    }

    // MARK: Parents guide

    var guidance: StageGuidanceContent { StageGuidanceContent(title: title, guide: guide, settings: store) }
}

/// Age rating, Common Sense and the IMDb parents guide, as far as Settings
/// allows (the Mac's DetailsGuidanceContent).
struct StageGuidanceContent {
    struct Certificate {
        let rating: String
        let reason: String?
        let advisories: [String]
    }

    var certificate: Certificate?
    var commonSense: MBGuidance?
    var imdb: MBParentsGuide?

    var isEmpty: Bool { certificate == nil && commonSense == nil && imdb == nil }

    /// One card each: the age rating, Common Sense, then each IMDb category.
    var cardCount: Int { (certificate == nil ? 0 : 1) + (commonSense == nil ? 0 : 1) + (imdb?.categories.count ?? 0) }

    enum Card {
        case certificate(Certificate)
        case commonSense(MBGuidance)
        case imdb(MBParentsGuide.Category)
    }

    var cards: [Card] {
        var list: [Card] = []
        if let certificate { list.append(.certificate(certificate)) }
        if let commonSense { list.append(.commonSense(commonSense)) }
        for category in imdb?.categories ?? [] { list.append(.imdb(category)) }
        return list
    }

    @MainActor
    init(title: MBTitle?, guide: MBParentsGuide?, settings: MyBluraySettingsStore) {
        if settings.isOn(.ageRatings) {
            let certificates = title?.certifications ?? []
            let best = certificates.first(where: { ($0.explanation ?? "").isEmpty == false }) ?? certificates.first
            var candidate: Certificate?
            if let value = best?.value, !value.isEmpty {
                candidate = Certificate(rating: value, reason: best?.explanation ?? guide?.certification?.reason, advisories: best?.advisories ?? [])
            } else if let rating = guide?.certification?.rating, !rating.isEmpty, rating.lowercased() != "not rated" {
                candidate = Certificate(rating: rating, reason: guide?.certification?.reason, advisories: [])
            }
            // A bare "PG" repeats the hero's badge; the card needs a reason or advisories.
            if let candidate, !(candidate.reason ?? "").isEmpty || !candidate.advisories.isEmpty {
                certificate = candidate
            }
        }
        if settings.isOn(.commonSense) {
            commonSense = title?.parentalGuidance.first(where: { $0.recommendedAge != nil || !$0.categories.isEmpty })
        }
        if settings.isOn(.imdbGuide), let guide, !guide.isEmpty {
            imdb = guide
        }
    }
}
