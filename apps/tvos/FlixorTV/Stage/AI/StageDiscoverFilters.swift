//
//  StageDiscoverFilters.swift
//  FlixorTV
//
//  The filter model from the Mac's ViewModels/DiscoverViewModel.swift (the
//  model part only, unchanged), which the shared DescribedSearch.swift turns a
//  description into. The Apple TV shows the results in Search
//  (StageDescribedSearch.swift); it has no Discover grid of its own.
//

import Foundation
import FlixorKit

// MARK: - Filter model

enum DiscoverMediaType: String, Codable, CaseIterable, Identifiable {
    case movie
    case tv

    var id: String { rawValue }

    var label: String {
        switch self {
        case .movie: return String(localized: "Movies")
        case .tv: return String(localized: "TV Shows")
        }
    }

    var tmdb: TMDBDiscoverMediaType {
        switch self {
        case .movie: return .movie
        case .tv: return .tv
        }
    }
}

enum DiscoverSortOption: String, Codable, CaseIterable, Identifiable {
    case popular
    case topRated
    case newest
    case oldest
    case title

    var id: String { rawValue }

    var label: String {
        switch self {
        case .popular: return String(localized: "Popular")
        case .topRated: return String(localized: "Top Rated")
        case .newest: return String(localized: "Newest")
        case .oldest: return String(localized: "Oldest")
        case .title: return String(localized: "Title (A-Z)")
        }
    }
}

struct DiscoverGenre: Identifiable, Hashable {
    let id: Int
    let name: String
}

struct DiscoverFilters: Codable, Equatable {
    var mediaType: DiscoverMediaType = .movie
    var genreId: Int?
    /// Kept with the id so the chip has a label before the genre list loads.
    var genreName: String?
    var sort: DiscoverSortOption = .popular
    var yearFrom: Int?
    var yearTo: Int?
    var minimumRating: Double?
    /// Filters from Search by description (AI), on top of the ones above.
    var described: DescribedFilters?

    static let `default` = DiscoverFilters()

    init() {}

    init(from decoder: Decoder) throws {
        // Tolerant decoding: unknown or missing values fall back to defaults.
        let container = try decoder.container(keyedBy: CodingKeys.self)
        mediaType = (try? container.decodeIfPresent(DiscoverMediaType.self, forKey: .mediaType)) ?? .movie
        genreId = try? container.decodeIfPresent(Int.self, forKey: .genreId)
        genreName = try? container.decodeIfPresent(String.self, forKey: .genreName)
        sort = (try? container.decodeIfPresent(DiscoverSortOption.self, forKey: .sort)) ?? .popular
        yearFrom = try? container.decodeIfPresent(Int.self, forKey: .yearFrom)
        yearTo = try? container.decodeIfPresent(Int.self, forKey: .yearTo)
        minimumRating = try? container.decodeIfPresent(Double.self, forKey: .minimumRating)
        described = try? container.decodeIfPresent(DescribedFilters.self, forKey: .described)
        normalize()
    }

    /// True when nothing but the media type differs from the defaults.
    var hasActiveFilters: Bool {
        genreId != nil || sort != .popular || yearFrom != nil || yearTo != nil || minimumRating != nil || described != nil
    }

    /// Keeps the year range ordered.
    mutating func normalize() {
        if let from = yearFrom, let to = yearTo, from > to {
            yearFrom = to
            yearTo = from
        }
    }

    /// TMDB discover query for one page.
    func query(page: Int) -> TMDBDiscoverQuery {
        var query = TMDBDiscoverQuery(
            mediaType: mediaType.tmdb,
            page: page,
            genreIds: (genreId.map { [$0] } ?? []) + (described?.extraGenres.map(\.id) ?? []),
            yearFrom: yearFrom,
            yearTo: yearTo,
            minimumRating: minimumRating
        )
        // Minimum vote counts keep unrated placeholders out of the less
        // popularity-driven orders.
        var minimumVotes: Int?
        switch sort {
        case .popular:
            query.sort = .popularity
        case .topRated:
            query.sort = .rating // FlixorKit applies 200 votes by default
        case .newest:
            query.sort = .newest
        case .oldest:
            query.sort = .oldest
            minimumVotes = 50
        case .title:
            query.sort = .popularity
            query.sortByOverride = mediaType == .movie ? "title.asc" : "name.asc"
            minimumVotes = 100
        }
        if minimumRating != nil {
            minimumVotes = max(minimumVotes ?? 0, 50)
        }
        if let minimumVotes {
            query.minimumVoteCount = max(minimumVotes, sort == .topRated ? 200 : 0)
        }
        if let described {
            query.extraParameters = described.parameters(for: mediaType)
            // Narrow descriptions shouldn't drown in zero-vote placeholders.
            if query.minimumVoteCount == nil { query.minimumVoteCount = 20 }
        }
        return query
    }

    /// Short label for the year chip.
    var yearLabel: String {
        switch (yearFrom, yearTo) {
        case (nil, nil): return String(localized: "Any")
        case let (from?, to?) where from == to: return String(from)
        case let (from?, to?): return "\(from)-\(to)"
        case let (from?, nil): return "\(from)+"
        case let (nil, to?): return String(localized: "Before \(String(to + 1))")
        }
    }

    var ratingLabel: String {
        guard let minimumRating else { return String(localized: "Any") }
        return "\(Int(minimumRating))+"
    }
}
