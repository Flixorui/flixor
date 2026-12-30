//
//  TMDBService.swift
//  FlixorKit
//
//  Handles TMDB API calls
//  Reference: packages/core/src/services/TMDBService.ts
//

import Foundation

// MARK: - TMDBService

public class TMDBService {
    private let apiKey: String
    private let cache: CacheManager
    private let language: String

    private let baseUrl = "https://api.themoviedb.org/3"
    private let imageBaseUrl = "https://image.tmdb.org/t/p"

    public init(apiKey: String, cache: CacheManager, language: String = "en-US") {
        self.apiKey = apiKey
        self.cache = cache
        self.language = language
    }

    // MARK: - Generic Request

    /// - Parameter cacheTag: Extra namespace for the cache key. The cache stores the
    ///   decoded `T` (not the raw body), so two callers decoding the same URL into
    ///   different types must use different tags or they would read each other's
    ///   re-encoded value.
    func get<T: Codable>(
        path: String,
        params: [String: String]? = nil,
        ttl: TimeInterval = CacheTTL.trending,
        skipLanguage: Bool = false,
        cacheTag: String? = nil
    ) async throws -> T {
        var queryParams: [String: String] = [
            "api_key": apiKey
        ]
        // Only add language param if not skipped (image endpoints need all languages)
        if !skipLanguage {
            queryParams["language"] = language
        }

        if let params = params {
            for (key, value) in params {
                queryParams[key] = value
            }
        }

        // Sorted so the URL (and cache key) is the same on every launch
        let sortedParams = queryParams.sorted { $0.key < $1.key }
        func query(_ items: [(key: String, value: String)]) -> String {
            items.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }.joined(separator: "&")
        }
        let urlString = "\(baseUrl)\(path)?\(query(sortedParams))"

        // The API key stays out of the cache key
        let keyUrl = "\(baseUrl)\(path)?\(query(sortedParams.filter { $0.key != "api_key" }))"
        let cacheKey = cacheTag.map { "tmdb:\($0):\(keyUrl)" } ?? "tmdb:\(keyUrl)"

        // Check cache first
        if ttl > 0 {
            if let cached: T = await cache.get(cacheKey) {
                return cached
            }
        }

        guard let url = URL(string: urlString) else {
            throw TMDBError.invalidURL
        }

        // Concurrent identical requests share one fetch
        let flightKey = "\(ttl > 0 ? "cached" : "fresh")|\(String(reflecting: T.self))|\(cacheKey)"
        let cache = self.cache
        return try await cache.deduplicated(flightKey) { (epoch: Int) async throws -> T in
            var request = URLRequest(url: url)
            request.httpMethod = "GET"
            request.setValue("application/json", forHTTPHeaderField: "Accept")

            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw TMDBError.invalidResponse
            }

            guard httpResponse.statusCode == 200 else {
                throw TMDBError.httpError(statusCode: httpResponse.statusCode)
            }

            let result = try JSONDecoder().decode(T.self, from: data)

            // Cache the response
            if ttl > 0 {
                await cache.set(cacheKey, value: result, ttl: ttl, ifUnchangedSince: epoch)
            }

            return result
        }
    }

    /// Whether TMDB rejects the API key. An unreachable server doesn't count.
    public func refusesKey() async -> Bool {
        struct Answer: Codable {}
        do {
            let _: Answer = try await get(path: "/configuration", ttl: 0, skipLanguage: true)
            return false
        } catch TMDBError.httpError(statusCode: 401) {
            return true
        } catch {
            return false
        }
    }

    // MARK: - Image URLs

    /// Get poster URL
    public func getPosterUrl(path: String?, size: String = "w500") -> String? {
        guard let path = path, !path.isEmpty else { return nil }
        return "\(imageBaseUrl)/\(size)\(path)"
    }

    /// Get backdrop URL
    public func getBackdropUrl(path: String?, size: String = "w1280") -> String? {
        guard let path = path, !path.isEmpty else { return nil }
        return "\(imageBaseUrl)/\(size)\(path)"
    }

    /// Get profile URL (for cast/crew)
    public func getProfileUrl(path: String?, size: String = "w185") -> String? {
        guard let path = path, !path.isEmpty else { return nil }
        return "\(imageBaseUrl)/\(size)\(path)"
    }

    // MARK: - Movies

    /// Get movie details
    public func getMovieDetails(id: Int) async throws -> TMDBMovieDetails {
        return try await get(
            path: "/movie/\(id)",
            params: ["append_to_response": "external_ids"],
            ttl: CacheTTL.trending
        )
    }

    /// Get movie credits (cast & crew)
    public func getMovieCredits(id: Int) async throws -> TMDBCredits {
        return try await get(path: "/movie/\(id)/credits", ttl: CacheTTL.trending)
    }

    /// Get movie external IDs (IMDB, etc.)
    public func getMovieExternalIds(id: Int) async throws -> TMDBExternalIds {
        return try await get(path: "/movie/\(id)/external_ids", ttl: CacheTTL.`static`)
    }

    /// Get movie images
    /// Returns all language variants to allow proper prioritization (en > any language > textless)
    public func getMovieImages(id: Int) async throws -> TMDBImages {
        return try await get(
            path: "/movie/\(id)/images",
            ttl: CacheTTL.trending,
            skipLanguage: true
        )
    }

    /// Get similar movies
    public func getSimilarMovies(id: Int, page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/movie/\(id)/similar",
            params: ["page": String(page)],
            ttl: CacheTTL.trending
        )
    }

    /// Get movie recommendations
    public func getMovieRecommendations(id: Int, page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/movie/\(id)/recommendations",
            params: ["page": String(page)],
            ttl: CacheTTL.trending
        )
    }

    /// Get movie videos (trailers, teasers, etc.)
    public func getMovieVideos(id: Int) async throws -> TMDBVideosResponse {
        return try await get(path: "/movie/\(id)/videos", ttl: CacheTTL.trending)
    }

    /// Get movie videos without a TMDB language filter.
    public func getMovieVideosAllLanguages(id: Int) async throws -> TMDBVideosResponse {
        return try await get(
            path: "/movie/\(id)/videos",
            ttl: CacheTTL.trending,
            skipLanguage: true
        )
    }

    // MARK: - TV Shows

    /// Get TV show details
    public func getTVDetails(id: Int) async throws -> TMDBTVDetails {
        return try await get(
            path: "/tv/\(id)",
            params: ["append_to_response": "external_ids"],
            ttl: CacheTTL.trending
        )
    }

    /// Get TV show credits
    public func getTVCredits(id: Int) async throws -> TMDBCredits {
        return try await get(path: "/tv/\(id)/credits", ttl: CacheTTL.trending)
    }

    /// Get TV external IDs
    public func getTVExternalIds(id: Int) async throws -> TMDBExternalIds {
        return try await get(path: "/tv/\(id)/external_ids", ttl: CacheTTL.`static`)
    }

    /// Get TV images
    /// Returns all language variants to allow proper prioritization (en > any language > textless)
    public func getTVImages(id: Int) async throws -> TMDBImages {
        return try await get(
            path: "/tv/\(id)/images",
            ttl: CacheTTL.trending,
            skipLanguage: true
        )
    }

    /// Get similar TV shows
    public func getSimilarTV(id: Int, page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/tv/\(id)/similar",
            params: ["page": String(page)],
            ttl: CacheTTL.trending
        )
    }

    /// Get TV recommendations
    public func getTVRecommendations(id: Int, page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/tv/\(id)/recommendations",
            params: ["page": String(page)],
            ttl: CacheTTL.trending
        )
    }

    /// Get TV videos (trailers, teasers, etc.)
    public func getTVVideos(id: Int) async throws -> TMDBVideosResponse {
        return try await get(path: "/tv/\(id)/videos", ttl: CacheTTL.trending)
    }

    /// Get TV videos without a TMDB language filter.
    public func getTVVideosAllLanguages(id: Int) async throws -> TMDBVideosResponse {
        return try await get(
            path: "/tv/\(id)/videos",
            ttl: CacheTTL.trending,
            skipLanguage: true
        )
    }

    /// Get season details
    public func getSeasonDetails(tvId: Int, seasonNumber: Int) async throws -> TMDBSeason {
        return try await get(path: "/tv/\(tvId)/season/\(seasonNumber)", ttl: CacheTTL.dynamic)
    }

    /// Get episode details (includes guest_stars and crew)
    public func getEpisodeDetails(tvId: Int, seasonNumber: Int, episodeNumber: Int) async throws -> TMDBEpisodeDetails {
        return try await get(path: "/tv/\(tvId)/season/\(seasonNumber)/episode/\(episodeNumber)", ttl: CacheTTL.dynamic)
    }

    // MARK: - Generic Media

    /// Get images for movie or TV
    /// Returns all language variants to allow proper prioritization (en > any language > textless)
    public func getImages(mediaType: String, id: Int) async throws -> TMDBImages {
        return try await get(
            path: "/\(mediaType)/\(id)/images",
            ttl: CacheTTL.trending,
            skipLanguage: true
        )
    }

    /// Get external IDs for movie or TV
    public func getExternalIds(mediaType: String, id: Int) async throws -> TMDBExternalIds {
        return try await get(path: "/\(mediaType)/\(id)/external_ids", ttl: CacheTTL.`static`)
    }

    // MARK: - Discover & Trending

    /// Get trending movies
    public func getTrendingMovies(timeWindow: String = "week", page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/trending/movie/\(timeWindow)",
            params: ["page": String(page)],
            ttl: CacheTTL.trending
        )
    }

    /// Get trending TV shows
    public func getTrendingTV(timeWindow: String = "week", page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/trending/tv/\(timeWindow)",
            params: ["page": String(page)],
            ttl: CacheTTL.trending
        )
    }

    /// Get trending all (movies + TV)
    public func getTrendingAll(timeWindow: String = "week", page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/trending/all/\(timeWindow)",
            params: ["page": String(page)],
            ttl: CacheTTL.trending
        )
    }

    /// Get popular movies
    public func getPopularMovies(page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(path: "/movie/popular", params: ["page": String(page)], ttl: CacheTTL.trending)
    }

    /// Get popular TV shows
    public func getPopularTV(page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(path: "/tv/popular", params: ["page": String(page)], ttl: CacheTTL.trending)
    }

    /// Get top rated movies
    public func getTopRatedMovies(page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(path: "/movie/top_rated", params: ["page": String(page)], ttl: CacheTTL.trending)
    }

    /// Get top rated TV shows
    public func getTopRatedTV(page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(path: "/tv/top_rated", params: ["page": String(page)], ttl: CacheTTL.trending)
    }

    /// Get upcoming movies
    public func getUpcomingMovies(region: String? = nil, page: Int = 1) async throws -> TMDBResultsResponse {
        var params: [String: String] = ["page": String(page)]
        if let region = region {
            params["region"] = region
        }
        return try await get(path: "/movie/upcoming", params: params, ttl: CacheTTL.trending)
    }

    // MARK: - Discover

    /// Discover movies by genre and other filters
    public func discoverMovies(withGenres: String? = nil, sortBy: String = "popularity.desc", page: Int = 1) async throws -> TMDBResultsResponse {
        var params: [String: String] = [
            "sort_by": sortBy,
            "page": String(page)
        ]
        if let genres = withGenres {
            params["with_genres"] = genres
        }
        return try await get(path: "/discover/movie", params: params, ttl: CacheTTL.trending)
    }

    /// Discover TV shows by genre and other filters
    public func discoverTV(withGenres: String? = nil, sortBy: String = "popularity.desc", page: Int = 1) async throws -> TMDBResultsResponse {
        var params: [String: String] = [
            "sort_by": sortBy,
            "page": String(page)
        ]
        if let genres = withGenres {
            params["with_genres"] = genres
        }
        return try await get(path: "/discover/tv", params: params, ttl: CacheTTL.trending)
    }

    // MARK: - Search

    /// Search for movies, TV shows, and people
    public func searchMulti(query: String, page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/search/multi",
            params: ["query": query, "page": String(page)],
            ttl: CacheTTL.short
        )
    }

    /// Search for movies
    public func searchMovies(query: String, page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/search/movie",
            params: ["query": query, "page": String(page)],
            ttl: CacheTTL.short
        )
    }

    /// Search for TV shows
    public func searchTV(query: String, page: Int = 1) async throws -> TMDBResultsResponse {
        return try await get(
            path: "/search/tv",
            params: ["query": query, "page": String(page)],
            ttl: CacheTTL.short
        )
    }

    // MARK: - External IDs

    /// Look a title up by an external id, e.g. an IMDb id from a Stremio catalog.
    /// Cached for a long time - these mappings don't change.
    public func findByExternalId(
        _ externalId: String,
        source: String = "imdb_id"
    ) async throws -> TMDBFindResponse {
        return try await get(
            path: "/find/\(externalId)",
            params: ["external_source": source],
            ttl: CacheTTL.static
        )
    }

    /// Every name a movie or show goes by: title, original title, alternative titles
    /// and translations, plus its release year. For matching release file names.
    public func getTitleNames(mediaType: String, id: Int) async throws -> TMDBTitleNames {
        return try await get(
            path: "/\(mediaType)/\(id)",
            params: ["append_to_response": "alternative_titles,translations"],
            ttl: CacheTTL.static
        )
    }

    // MARK: - Watch Providers

    /// Every streaming service and store TMDB knows in a region, with its
    /// official logo. Ids match JustWatch's provider ids.
    public func getWatchProviders(mediaType: String, region: String = "US") async throws -> TMDBWatchProvidersResponse {
        return try await get(
            path: "/watch/providers/\(mediaType)",
            params: ["watch_region": region],
            ttl: CacheTTL.static
        )
    }

    // MARK: - Person

    /// Get person details
    public func getPersonDetails(id: Int) async throws -> TMDBPersonDetails {
        return try await get(path: "/person/\(id)", ttl: CacheTTL.trending)
    }

    /// Get person combined credits
    public func getPersonCredits(id: Int) async throws -> TMDBPersonCredits {
        return try await get(path: "/person/\(id)/combined_credits", ttl: CacheTTL.trending)
    }
}

// MARK: - TMDB Models

/// `/{movie|tv}/{id}` with alternative titles and translations. Movies use
/// title / original_title / release_date, shows name / original_name / first_air_date.
public struct TMDBTitleNames: Codable {
    public struct NamedTitle: Codable {
        public let title: String?
    }
    public struct NamedList: Codable {
        /// Movies list them under "titles", shows under "results".
        public let titles: [NamedTitle]?
        public let results: [NamedTitle]?
    }
    public struct Translation: Codable {
        public struct Data: Codable {
            public let title: String?
            public let name: String?
        }
        public let data: Data?
    }
    public struct Translations: Codable {
        public let translations: [Translation]?
    }

    public let title: String?
    public let name: String?
    public let originalTitle: String?
    public let originalName: String?
    public let releaseDate: String?
    public let firstAirDate: String?
    public let alternativeTitles: NamedList?
    public let translations: Translations?

    private enum CodingKeys: String, CodingKey {
        case title, name, translations
        case originalTitle = "original_title"
        case originalName = "original_name"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
        case alternativeTitles = "alternative_titles"
    }

    /// Every distinct non-empty name.
    public var allNames: [String] {
        let alternative = (alternativeTitles?.titles ?? []) + (alternativeTitles?.results ?? [])
        let translated = (translations?.translations ?? []).flatMap { [$0.data?.title, $0.data?.name] }
        let names = [title, name, originalTitle, originalName] + alternative.map(\.title) + translated
        var seen = Set<String>()
        return names.compactMap { $0?.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
    }

    /// Release year (movies) or first-air year (shows).
    public var year: Int? {
        (releaseDate ?? firstAirDate).flatMap { Int($0.prefix(4)) }
    }
}

/// Response from `/watch/providers/{movie|tv}`.
public struct TMDBWatchProvidersResponse: Codable {
    public struct Provider: Codable {
        public let providerId: Int
        public let providerName: String?
        public let logoPath: String?

        private enum CodingKeys: String, CodingKey {
            case providerId = "provider_id"
            case providerName = "provider_name"
            case logoPath = "logo_path"
        }
    }
    public let results: [Provider]
}

/// Response from `/find/{external_id}`. Only the movie and TV buckets are used.
public struct TMDBFindResponse: Codable {
    public let movieResults: [TMDBMedia]
    public let tvResults: [TMDBMedia]

    private enum CodingKeys: String, CodingKey {
        case movieResults = "movie_results"
        case tvResults = "tv_results"
    }
}

public struct TMDBResultsResponse: Codable {
    public let page: Int
    public let results: [TMDBMedia]
    public let totalPages: Int?
    public let totalResults: Int?

    private enum CodingKeys: String, CodingKey {
        case page, results
        case totalPages = "total_pages"
        case totalResults = "total_results"
    }
}

public struct TMDBMedia: Codable, Identifiable {
    public let id: Int
    public let title: String?
    public let name: String?
    public let overview: String?
    public let posterPath: String?
    public let backdropPath: String?
    public let releaseDate: String?
    public let firstAirDate: String?
    public let voteAverage: Double?
    public let voteCount: Int?
    public let mediaType: String?
    public let adult: Bool?
    public let genreIds: [Int]?
    /// Crew job, in a person's crew credits ("Director", "Screenplay").
    public let job: String?

    private enum CodingKeys: String, CodingKey {
        case id, title, name, overview, adult, job
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case releaseDate = "release_date"
        case firstAirDate = "first_air_date"
        case voteAverage = "vote_average"
        case voteCount = "vote_count"
        case mediaType = "media_type"
        case genreIds = "genre_ids"
    }
}

public struct TMDBMovieDetails: Codable {
    public let id: Int
    public let title: String?
    public let overview: String?
    public let posterPath: String?
    public let backdropPath: String?
    public let releaseDate: String?
    public let runtime: Int?
    public let voteAverage: Double?
    public let voteCount: Int?
    public let adult: Bool?
    public let genres: [TMDBGenre]
    public let externalIds: TMDBExternalIds?
    // Extended fields
    public let tagline: String?
    public let status: String?
    public let budget: Int?
    public let revenue: Int?
    public let originalLanguage: String?
    public let productionCompanies: [TMDBProductionCompany]?

    private enum CodingKeys: String, CodingKey {
        case id, title, overview, runtime, adult, genres, tagline, status, budget, revenue
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case releaseDate = "release_date"
        case voteAverage = "vote_average"
        case voteCount = "vote_count"
        case externalIds = "external_ids"
        case originalLanguage = "original_language"
        case productionCompanies = "production_companies"
    }
}

public struct TMDBTVDetails: Codable {
    public let id: Int
    public let name: String?
    public let overview: String?
    public let posterPath: String?
    public let backdropPath: String?
    public let firstAirDate: String?
    public let lastAirDate: String?
    public let numberOfSeasons: Int?
    public let numberOfEpisodes: Int?
    public let episodeRunTime: [Int]?
    public let voteAverage: Double?
    public let voteCount: Int?
    public let genres: [TMDBGenre]
    public let seasons: [TMDBSeasonSummary]
    public let externalIds: TMDBExternalIds?
    // Extended fields
    public let tagline: String?
    public let status: String?
    public let originalLanguage: String?
    public let networks: [TMDBProductionCompany]?
    public let productionCompanies: [TMDBProductionCompany]?
    public let createdBy: [TMDBCreator]?
    /// The next announced episode, if any.
    public let nextEpisodeToAir: TMDBAiringEpisode?
    /// The most recent episode that has aired.
    public let lastEpisodeToAir: TMDBAiringEpisode?

    private enum CodingKeys: String, CodingKey {
        case id, name, overview, genres, seasons, tagline, status
        case nextEpisodeToAir = "next_episode_to_air"
        case lastEpisodeToAir = "last_episode_to_air"
        case posterPath = "poster_path"
        case backdropPath = "backdrop_path"
        case firstAirDate = "first_air_date"
        case lastAirDate = "last_air_date"
        case numberOfSeasons = "number_of_seasons"
        case numberOfEpisodes = "number_of_episodes"
        case episodeRunTime = "episode_run_time"
        case voteAverage = "vote_average"
        case voteCount = "vote_count"
        case externalIds = "external_ids"
        case originalLanguage = "original_language"
        case networks
        case productionCompanies = "production_companies"
        case createdBy = "created_by"
    }
}

/// `next_episode_to_air` / `last_episode_to_air` of a TV show. `airDate` is a
/// day ("2026-11-20") with no time.
public struct TMDBAiringEpisode: Codable {
    public let id: Int?
    public let name: String?
    public let overview: String?
    public let airDate: String?
    public let seasonNumber: Int?
    public let episodeNumber: Int?
    public let stillPath: String?
    public let runtime: Int?
    /// "standard", "finale" or "mid_season".
    public let episodeType: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, overview, runtime
        case airDate = "air_date"
        case seasonNumber = "season_number"
        case episodeNumber = "episode_number"
        case stillPath = "still_path"
        case episodeType = "episode_type"
    }
}

public struct TMDBGenre: Codable {
    public let id: Int
    public let name: String
}

public struct TMDBProductionCompany: Codable {
    public let id: Int?
    public let name: String?
    public let logoPath: String?
    public let originCountry: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case logoPath = "logo_path"
        case originCountry = "origin_country"
    }
}

public struct TMDBCreator: Codable {
    public let id: Int?
    public let name: String?
    public let profilePath: String?

    private enum CodingKeys: String, CodingKey {
        case id, name
        case profilePath = "profile_path"
    }
}

public struct TMDBSeasonSummary: Codable {
    public let id: Int
    public let name: String?
    public let overview: String?
    public let posterPath: String?
    public let seasonNumber: Int?
    public let episodeCount: Int?
    public let airDate: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, overview
        case posterPath = "poster_path"
        case seasonNumber = "season_number"
        case episodeCount = "episode_count"
        case airDate = "air_date"
    }
}

public struct TMDBSeason: Codable {
    public let id: Int
    public let name: String?
    public let overview: String?
    public let posterPath: String?
    public let seasonNumber: Int?
    public let airDate: String?
    public let episodes: [TMDBEpisode]

    private enum CodingKeys: String, CodingKey {
        case id, name, overview, episodes
        case posterPath = "poster_path"
        case seasonNumber = "season_number"
        case airDate = "air_date"
    }
}

public struct TMDBEpisode: Codable, Identifiable {
    public let id: Int
    public let name: String
    public let overview: String?
    public let stillPath: String?
    public let airDate: String?
    public let episodeNumber: Int?
    public let seasonNumber: Int?
    public let runtime: Int?
    public let voteAverage: Double?

    private enum CodingKeys: String, CodingKey {
        case id, name, overview, runtime
        case stillPath = "still_path"
        case airDate = "air_date"
        case episodeNumber = "episode_number"
        case seasonNumber = "season_number"
        case voteAverage = "vote_average"
    }
}

/// Full episode details including guest stars and crew
public struct TMDBEpisodeDetails: Codable, Identifiable {
    public let id: Int
    public let name: String
    public let overview: String?
    public let stillPath: String?
    public let airDate: String?
    public let episodeNumber: Int?
    public let seasonNumber: Int?
    public let runtime: Int?
    public let voteAverage: Double?
    public let voteCount: Int?
    public let guestStars: [TMDBGuestStar]?
    public let crew: [TMDBCrewMember]?

    private enum CodingKeys: String, CodingKey {
        case id, name, overview, runtime, crew
        case stillPath = "still_path"
        case airDate = "air_date"
        case episodeNumber = "episode_number"
        case seasonNumber = "season_number"
        case voteAverage = "vote_average"
        case voteCount = "vote_count"
        case guestStars = "guest_stars"
    }
}

public struct TMDBGuestStar: Codable, Identifiable {
    public let id: Int
    public let name: String?
    public let character: String?
    public let profilePath: String?
    public let order: Int?

    private enum CodingKeys: String, CodingKey {
        case id, name, character, order
        case profilePath = "profile_path"
    }
}

public struct TMDBCredits: Codable {
    public let id: Int?
    public let cast: [TMDBCastMember]
    public let crew: [TMDBCrewMember]
}

public struct TMDBCastMember: Codable, Identifiable {
    public let id: Int
    public let name: String
    public let character: String?
    public let profilePath: String?
    public let order: Int?

    private enum CodingKeys: String, CodingKey {
        case id, name, character, order
        case profilePath = "profile_path"
    }
}

public struct TMDBCrewMember: Codable, Identifiable {
    public let id: Int
    public let name: String
    public let job: String?
    public let department: String?
    public let profilePath: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, job, department
        case profilePath = "profile_path"
    }
}

public struct TMDBExternalIds: Codable {
    public let imdbId: String?
    public let tvdbId: Int?
    public let facebookId: String?
    public let instagramId: String?
    public let twitterId: String?

    private enum CodingKeys: String, CodingKey {
        case imdbId = "imdb_id"
        case tvdbId = "tvdb_id"
        case facebookId = "facebook_id"
        case instagramId = "instagram_id"
        case twitterId = "twitter_id"
    }
}

public struct TMDBImages: Codable {
    public let id: Int?
    public let backdrops: [TMDBImage]
    public let posters: [TMDBImage]
    public let logos: [TMDBImage]
}

public struct TMDBImage: Codable {
    public let filePath: String?
    public let width: Int?
    public let height: Int?
    public let aspectRatio: Double?
    public let voteAverage: Double?
    public let iso6391: String?

    private enum CodingKeys: String, CodingKey {
        case width, height
        case filePath = "file_path"
        case aspectRatio = "aspect_ratio"
        case voteAverage = "vote_average"
        case iso6391 = "iso_639_1"
    }
}

public struct TMDBPersonDetails: Codable {
    public let id: Int
    public let name: String
    public let biography: String?
    public let birthday: String?
    public let deathday: String?
    public let placeOfBirth: String?
    public let profilePath: String?
    public let knownForDepartment: String?

    private enum CodingKeys: String, CodingKey {
        case id, name, biography, birthday, deathday
        case placeOfBirth = "place_of_birth"
        case profilePath = "profile_path"
        case knownForDepartment = "known_for_department"
    }
}

public struct TMDBPersonCredits: Codable {
    public let id: Int
    public let cast: [TMDBMedia]
    public let crew: [TMDBMedia]
}

// MARK: - Videos

public struct TMDBVideosResponse: Codable {
    public let id: Int?
    public let results: [TMDBVideo]
}

public struct TMDBVideo: Codable, Identifiable {
    public let id: String
    public let key: String?
    public let name: String?
    public let site: String?
    public let type: String?
    public let official: Bool?
    public let publishedAt: String?

    private enum CodingKeys: String, CodingKey {
        case id, key, name, site, type, official
        case publishedAt = "published_at"
    }
}

// MARK: - Errors

public enum TMDBError: Error, LocalizedError {
    case invalidURL
    case invalidResponse
    case httpError(statusCode: Int)

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid URL"
        case .invalidResponse:
            return "Invalid response from server"
        case .httpError(let statusCode):
            return "HTTP error: \(statusCode)"
        }
    }
}
