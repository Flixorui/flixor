//
//  StageIntegrationShims.swift
//  FlixorTV
//
//  What the Mac's MyBluray, Top 10 (Streaming Availability / FlixPatrol),
//  Details-sections and identity files (compiled in from
//  Stage/Shared/Integrations) expect from the rest of the Mac app, on tvOS.
//  Each keeps the Mac API so callers read the same on both.
//

import FlixorKit
import Foundation

// MARK: - Secrets (Extensions/UserDefaults+Extensions.swift on the Mac)

extension UserDefaults {
    /// Reads a secret from the Keychain, moving any plain value saved under the
    /// same key into it first.
    func secret(forKey key: String) -> String {
        if let value = SecretStore.string(key) { return value }
        if let legacy = string(forKey: key), !legacy.isEmpty {
            SecretStore.set(legacy, for: key)
            removeObject(forKey: key)
            return legacy
        }
        return ""
    }

    func setSecret(_ value: String, forKey key: String) {
        SecretStore.set(value, for: key)
        removeObject(forKey: key)
    }
}

// MARK: - Models the shared files name

/// The Mac's `EpisodeNumber` (Services/WatchStateService.swift).
struct EpisodeNumber: Hashable {
    let season: Int
    let episode: Int
}

/// The Mac's `LibrarySection` (Models/HomeScreenData.swift): a row of titles.
struct LibrarySection: Identifiable {
    let id: String
    let title: String
    let items: [MediaItem]
    let totalCount: Int
    let libraryKey: String?

    init(id: String, title: String, items: [MediaItem], totalCount: Int, libraryKey: String?) {
        self.id = id
        self.title = title
        self.items = items
        self.totalCount = totalCount
        self.libraryKey = libraryKey
    }
}

extension MediaItem {
    /// The Mac's `MediaItem` initialiser, which also takes the show's rating key.
    /// FlixorKit's item has no such field, so it is dropped.
    init(
        id: String, title: String, type: String, thumb: String?, art: String?,
        year: Int?, rating: Double?, duration: Int?, viewOffset: Int?, summary: String?,
        grandparentTitle: String?, grandparentThumb: String?, grandparentArt: String?, grandparentRatingKey: String?,
        parentIndex: Int?, index: Int?, parentRatingKey: String?, parentTitle: String?, leafCount: Int?, viewedLeafCount: Int?
    ) {
        self.init(
            id: id, title: title, type: type, thumb: thumb, art: art, year: year, rating: rating,
            duration: duration, viewOffset: viewOffset, summary: summary,
            grandparentTitle: grandparentTitle, grandparentThumb: grandparentThumb, grandparentArt: grandparentArt,
            parentIndex: parentIndex, index: index, parentRatingKey: parentRatingKey, parentTitle: parentTitle,
            leafCount: leafCount, viewedLeafCount: viewedLeafCount
        )
    }
}

// MARK: - Plex matching for discs (Views/Library/PhysicalCollectionView.swift on the Mac)

enum PlexDiscMatcher {
    private struct Hit: Decodable {
        let ratingKey: String
        let title: String?
        let year: Int?
        let thumb: String?
        let art: String?
        let summary: String?
        let type: String?
    }

    /// The Plex movie for a disc, by title and year (Blu-ray.com titles carry
    /// extras like "4K" or "(Steelbook)", and no IMDb id).
    static func match(title rawTitle: String?, year: Int?) async -> MediaItem? {
        let title = cleaned(rawTitle ?? "")
        guard !title.isEmpty else { return nil }
        guard let hits: [Hit] = try? await APIClient.shared.get(
            "/api/plex/search",
            queryItems: [URLQueryItem(name: "query", value: title), URLQueryItem(name: "type", value: "1")]
        ) else { return nil }
        let wanted = normalized(title)
        let best = hits.first { hit in
            guard normalized(hit.title ?? "") == wanted else { return false }
            guard let year, let hitYear = hit.year else { return true }
            return abs(hitYear - year) <= 1
        }
        guard let best else { return nil }
        return MediaItem(id: "plex:\(best.ratingKey)", title: best.title ?? title, type: "movie", thumb: best.thumb, art: best.art,
                         year: best.year, rating: nil, duration: nil, viewOffset: nil, summary: best.summary,
                         grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil, parentIndex: nil, index: nil)
    }

    /// "The Dark Knight 4K (Steelbook)" → "The Dark Knight".
    static func cleaned(_ title: String) -> String {
        var text = title
        if let open = text.firstIndex(of: "(") { text = String(text[..<open]) }
        for suffix in [" 4K", " 3D", " Blu-ray", " Ultra HD"] where text.hasSuffix(suffix) {
            text = String(text.dropLast(suffix.count))
        }
        return text.trimmingCharacters(in: .whitespaces)
    }

    static func normalized(_ title: String) -> String {
        var text = title.lowercased().folding(options: .diacriticInsensitive, locale: nil)
        if text.hasPrefix("the ") { text = String(text.dropFirst(4)) }
        return text.filter { $0.isLetter || $0.isNumber }
    }

    /// The film or show an edition is of, as a TMDB item that opens its Details
    /// page (which finds the Plex copy itself).
    static func titleItem(for summary: MBEditionSummary, edition: MBEdition?) async -> MediaItem? {
        let year = summary.year ?? edition?.year
        var film: MBMovie?
        if let movieId = edition?.movieId {
            film = try? await MyBlurayService.shared.movie(id: movieId)
        }
        let title = film?.title ?? cleaned(summary.title ?? edition?.title ?? "")

        if let imdbId = film?.imdbId, !imdbId.isEmpty {
            let resolver = MediaIdentityResolver.shared
            if let id = await resolver.tmdbId(imdbId: imdbId, isShow: false) {
                return item(id: "tmdb:movie:\(id)", title: title, type: "movie", year: film?.year ?? year)
            }
            if let id = await resolver.tmdbId(imdbId: imdbId, isShow: true) {
                return item(id: "tmdb:tv:\(id)", title: title, type: "show", year: film?.year ?? year)
            }
        }

        guard !title.isEmpty,
              let results = try? await FlixorCore.shared.tmdb.searchMovies(query: title).results else { return nil }
        let wanted = normalized(title)
        let match = results.first { result in
            guard normalized(result.title ?? "") == wanted else { return false }
            guard let year, let released = result.releaseDate.flatMap({ Int($0.prefix(4)) }) else { return true }
            return abs(released - year) <= 1
        }
        guard let match else { return nil }
        return item(id: "tmdb:movie:\(match.id)", title: match.title ?? title, type: "movie", year: year)
    }

    private static func item(id: String, title: String, type: String, year: Int?) -> MediaItem {
        MediaItem(id: id, title: title, type: type, thumb: nil, art: nil, year: year, rating: nil, duration: nil,
                  viewOffset: nil, summary: nil, grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil,
                  parentIndex: nil, index: nil)
    }
}

// MARK: - TMDB identity of an item (MediaIdentityResolver.tmdbIdentity on the Mac)

/// The Mac's `TMDBMediaType` (Models/BrowseContext.swift).
enum TMDBMediaType: String, Equatable {
    case movie
    case tv
}

extension MediaIdentityResolver {
    /// The TMDB movie/show behind any item; episodes and seasons resolve to their
    /// show. The Mac reads the ids through WatchStateTarget; the same id forms
    /// are parsed here (plex:, tmdb:, stremio: and bare rating keys).
    func tmdbIdentity(for item: MediaItem) async -> (id: Int, mediaType: TMDBMediaType)? {
        let type = item.type.lowercased()
        guard ["movie", "show", "series", "tv", "season", "episode"].contains(type) else { return nil }
        let mediaType: TMDBMediaType = type == "movie" ? .movie : .tv
        let id = item.id
        var plexKey: String?
        var tmdb: Int?
        var imdb: String?
        if id.hasPrefix("plex:") {
            plexKey = String(id.dropFirst(5))
        } else if id.hasPrefix("tmdb:") {
            let parts = id.split(separator: ":")
            if parts.count == 3 { tmdb = Int(parts[2]) }
        } else if id.hasPrefix("stremio:") {
            let parts = id.split(separator: ":", maxSplits: 2)
            if parts.count == 3 {
                let addonId = String(parts[2])
                if addonId.lowercased().hasPrefix("tt") {
                    imdb = String(addonId.split(separator: ":").first ?? Substring(addonId))
                } else if addonId.hasPrefix("tmdb:") {
                    tmdb = Int(addonId.split(separator: ":").last ?? "")
                }
            }
        } else if !id.isEmpty, id.allSatisfy(\.isNumber) {
            plexKey = id
        }
        if let tmdb { return (tmdb, mediaType) }
        if let imdb, let found = await tmdbId(imdbId: imdb, isShow: mediaType == .tv) { return (found, mediaType) }
        if let plexKey, let ids = await titleIds(plexRatingKey: plexKey) {
            if let found = ids.tmdbId { return (found, mediaType) }
            if let imdb = ids.imdbId, let found = await tmdbId(imdbId: imdb, isShow: mediaType == .tv) { return (found, mediaType) }
        }
        return nil
    }
}

// MARK: - Edition names (Views/Details/DetailsPhysicalSection.swift on the Mac)

extension MBEditionSummary {
    /// "Bat-Pod Display Case | Limited Edition" from "The Dark Knight (Bat-Pod
    /// Display Case | Limited Edition)", else the title, else "Standard Edition".
    var editionName: String {
        let raw = title ?? ""
        if let open = raw.firstIndex(of: "("), raw.hasSuffix(")") {
            let inner = raw[raw.index(after: open)..<raw.index(before: raw.endIndex)]
            if !inner.isEmpty { return String(inner) }
        }
        return raw.isEmpty ? "Standard Edition" : raw
    }

    /// The film's title without the edition: "The Dark Knight Trilogy 4K".
    var baseTitle: String {
        let raw = title ?? ""
        guard let open = raw.firstIndex(of: "(") else { return raw }
        return raw[..<open].trimmingCharacters(in: .whitespaces)
    }

    var isUHD: Bool {
        format == "4k" || (title ?? "").range(of: #"\b4K\b"#, options: .regularExpression) != nil
    }

    var formatName: String { isUHD ? "4K" : "Blu-ray" }

    /// "Dec 19, 2017", the day as given (not moved into the local time zone).
    var releaseDateText: String? {
        guard let releaseDate, let date = Self.isoDay.date(from: releaseDate) else { return nil }
        return Self.display.string(from: date)
    }

    private static let isoDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    private static let display: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()
}
