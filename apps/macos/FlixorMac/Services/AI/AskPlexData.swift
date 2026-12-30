//
//  AskPlexData.swift
//  FlixorMac
//
//  What Ask Flixor, "why" and recaps read from Plex, so they work without
//  Trakt: the library by genre and length, the plex.tv watchlist, and what was
//  watched on any connected server. Shared with the Apple TV app (symlinked
//  into Stage/Shared/AI), so servers are reached through FlixorKit's pool.
//

import FlixorKit
import Foundation

enum AskPlexData {
    /// One request on every connected server, the same title on several folded into its best copy.
    private static func merged(
        order: PlexMerge.Order = .asReturned,
        _ fetch: @escaping @Sendable (PlexServerService) async throws -> [FlixorKit.PlexMediaItem]
    ) async -> [FlixorKit.PlexMediaItem] {
        let pool = await FlixorCore.shared.plexPool
        let facts = await pool.factsSnapshot
        let partial = await pool.settled { server in
            try await fetch(server.service).map { $0.scoped(to: server.id, service: server.service) }
        }
        return PlexMerge.merge(partial.items.map(\.item), order: order, facts: facts).map(\.item)
    }

    // MARK: Library search by genre and length

    /// Words in a question that name a genre, beyond the genre's own name.
    private static let genreWords: [String: [String]] = [
        "comedy": ["funny", "comedy", "comedies", "laugh", "hilarious", "light"],
        "horror": ["horror", "scary", "frightening"],
        "thriller": ["thriller", "thrillers", "tense", "suspense"],
        "action": ["action"],
        "drama": ["drama", "dramas"],
        "romance": ["romance", "romantic", "romcom"],
        "science fiction": ["sci-fi", "science fiction", "scifi"],
        "animation": ["animated", "animation", "cartoon"],
        "family": ["family", "kids"],
        "documentary": ["documentary", "documentaries"],
        "crime": ["crime", "heist", "gangster"],
        "fantasy": ["fantasy"],
        "mystery": ["mystery", "mysteries", "whodunit"],
    ]

    /// Library items for a query that names no title ("funny and short"):
    /// titles in the genres it names, short ones first when it asks for short.
    /// JSON for the shared file's own decoder; empty when nothing matches.
    static func libraryMatchesJSON(_ query: String) async -> Data {
        guard await FlixorCore.shared.plexServer != nil else { return Data("[]".utf8) }
        let lower = query.lowercased()
        let wantsShort = ["short", "quick", "under", "light"].contains { lower.contains($0) }
        let genreWords = genreWords
        // Every server's libraries; a title on two servers is listed once (its best copy).
        var items = await merged { server in
            var found: [FlixorKit.PlexMediaItem] = []
            for library in try await server.getLibraries() where library.type == "movie" || library.type == "show" {
                guard let genres = try? await server.getLibraryGenres(key: library.key) else { continue }
                let matching = genres.filter { genre in
                    let name = genre.title.lowercased()
                    if lower.contains(name) { return true }
                    return genreWords.contains { key, words in name.contains(key) && words.contains { lower.contains($0) } }
                }
                for genre in matching.prefix(2) {
                    found += (try? await server.getLibraryItems(key: library.key, type: library.type == "movie" ? 1 : 2,
                                                                 sort: "audienceRating:desc", limit: 40, genre: genre.key)) ?? []
                }
            }
            var seen = Set<String>()
            return found.filter { seen.insert($0.ratingKey ?? "").inserted }
        }
        if wantsShort {
            items = items.filter { item in
                guard let minutes = item.duration.map({ $0 / 60_000 }) else { return true }
                return item.type == "show" || minutes <= 110
            }
            items.sort { ($0.duration ?? .max) < ($1.duration ?? .max) }
        }
        return (try? JSONEncoder().encode(Array(items.prefix(8)))) ?? Data("[]".utf8)
    }

    // MARK: Watchlist

    struct WatchlistEntry {
        let tmdbId: Int
        let type: String
        let title: String
        let year: Int?
        var ref: String { "tmdb:\(type):\(tmdbId)" }
        var row: [String: Any] { ["ref": ref, "title": title, "year": year ?? 0, "type": type] }
    }

    /// The plex.tv watchlist.
    static func watchlist() async -> [WatchlistEntry] {
        guard await !isStremioOnly else { return [] }
        guard let response: PlexWatchlistContainer = try? await APIClient.shared.get("/api/plextv/watchlist") else { return [] }
        return (response.MediaContainer.Metadata ?? []).prefix(30).compactMap { item in
            guard let title = item.title, let id = tmdbId(item.tmdbGuid ?? item.guid) else { return nil }
            return WatchlistEntry(tmdbId: id, type: item.type == "show" ? "tv" : "movie", title: title, year: item.year)
        }
    }

    // MARK: History

    struct HistoryEntry {
        let row: [String: Any]
        let card: AskTitleCard
    }

    /// Continue Watching and recently watched titles from every Plex server, newest first.
    static func history() async -> [HistoryEntry] {
        guard await !isStremioOnly, await FlixorCore.shared.plexServer != nil else { return [] }
        let items = await merged(order: .lastViewed) { server in
            var items: [FlixorKit.PlexMediaItem] = (try? await server.getContinueWatching().items) ?? []
            for library in try await server.getLibraries() where library.type == "movie" || library.type == "show" {
                let watched = (try? await server.getLibraryItems(key: library.key, type: library.type == "movie" ? 1 : 4,
                                                                 sort: "lastViewedAt:desc", limit: 15)) ?? []
                items += watched.filter { ($0.lastViewedAt ?? 0) > 0 }
            }
            return items
        }
        var seen = Set<String>()
        var entries: [HistoryEntry] = []
        for item in items {
            let isEpisode = item.type == "episode"
            guard let key = isEpisode ? item.grandparentRatingKey : item.ratingKey, seen.insert(key).inserted else { continue }
            let title = isEpisode ? (item.grandparentTitle ?? item.title ?? "") : (item.title ?? "")
            var row: [String: Any] = ["ref": PlexRef.id(ratingKey: key), "title": title, "type": isEpisode || item.type == "show" ? "tv" : "movie"]
            if isEpisode, let s = item.parentIndex, let e = item.index { row["episode"] = "S\(s) E\(e)" }
            if let viewed = item.lastViewedAt { row["watched"] = String(ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: TimeInterval(viewed))).prefix(10)) }
            if let offset = item.viewOffset, let duration = item.duration, duration > 0, offset > 0 {
                let percent = Int(Double(offset) / Double(duration) * 100)
                row["progress"] = "\(percent)% watched"
            }
            let thumb = isEpisode ? (item.grandparentThumb ?? item.thumb) : item.thumb
            let media = MediaItem(id: PlexRef.id(ratingKey: key), title: title, type: isEpisode ? "show" : (item.type ?? "movie"), thumb: thumb,
                                  art: isEpisode ? item.grandparentArt : item.art, year: isEpisode ? nil : item.year, rating: nil,
                                  duration: nil, viewOffset: nil, summary: nil, grandparentTitle: nil, grandparentThumb: nil,
                                  grandparentArt: nil, grandparentRatingKey: nil, parentIndex: nil, index: nil, parentRatingKey: nil,
                                  parentTitle: nil, leafCount: nil, viewedLeafCount: nil)
            let poster = await MainActor.run { ImageService.shared.plexImageURL(path: thumb, width: 120, height: 180) }
            let first: String? = isEpisode ? row["episode"] as? String : item.year.map(String.init)
            let subtitle = [first, String(localized: "On your Plex")].compactMap { $0 }.joined(separator: " · ")
            entries.append(HistoryEntry(row: row, card: AskTitleCard(item: media, posterURL: poster, subtitle: subtitle)))
            if entries.count == 25 { break }
        }
        return entries
    }

    // MARK: Taste ("why") and recaps

    /// A title watched on a Plex server.
    private struct Watched: Sendable {
        let key: String
        let title: String
        let started: Bool
    }

    /// Titles watched on any Plex server, by "movie:<tmdb>" / "tv:<tmdb>", with the
    /// viewer's Plex rating out of 10 when there is one, and whether only started.
    static func watchedTitles() async -> [(key: String, title: String, rating: Int?, started: Bool)] {
        guard await !isStremioOnly, await FlixorCore.shared.plexServer != nil else { return [] }
        let partial = await FlixorCore.shared.plexPool.settled { server -> [Watched] in
            var result: [Watched] = []
            for library in try await server.service.getLibraries() where library.type == "movie" || library.type == "show" {
                let page = try? await server.service.getLibraryItemsWithPagination(key: library.key, type: library.type == "movie" ? 1 : 2,
                                                                                   sort: "lastViewedAt:desc", limit: 60)
                for item in page?.items ?? [] where (item.lastViewedAt ?? 0) > 0 || (item.viewedLeafCount ?? 0) > 0 {
                    guard let id = item.externalGuids.lazy.compactMap({ tmdbId($0) }).first else { continue }
                    let isShow = library.type == "show"
                    let started = isShow ? (item.viewedLeafCount ?? 0) < (item.leafCount ?? 0) : (item.viewCount ?? 0) == 0
                    result.append(Watched(key: "\(isShow ? "tv" : "movie"):\(id)", title: item.title ?? "", started: started))
                }
            }
            return result
        }
        // Once per title; finished on one server counts as finished.
        var byKey: [String: Watched] = [:]
        var order: [String] = []
        for entry in partial.items.map(\.item) {
            if let known = byKey[entry.key] {
                if known.started, !entry.started { byKey[entry.key] = entry }
            } else {
                byKey[entry.key] = entry
                order.append(entry.key)
            }
        }
        return order.compactMap { byKey[$0] }.map { ($0.key, $0.title, nil, $0.started) }
    }

    /// One server's furthest watched episode of a show.
    private struct Reached: Sendable {
        let season: Int
        let episode: Int
        let finished: Bool
    }

    /// The last episode of a show watched on any Plex server, as (season, episode).
    static func lastWatchedEpisode(tmdbId: Int) async -> (Int, Int)? {
        guard await !isStremioOnly, await FlixorCore.shared.plexServer != nil else { return nil }
        let partial = await FlixorCore.shared.plexPool.settled { server -> [Reached] in
            let service = server.service
            guard let show = await watchedShow(tmdbId: tmdbId, server: service), let key = show.ratingKey,
                  (show.viewedLeafCount ?? 0) > 0 else { return [] }
            if let total = show.leafCount, (show.viewedLeafCount ?? 0) >= total { return [Reached(season: 0, episode: 0, finished: true)] }
            var best: (Int, Int)?
            for season in (try? await service.getChildren(ratingKey: key)) ?? [] where (season.index ?? 0) > 0 && (season.viewedLeafCount ?? 0) > 0 {
                guard let seasonKey = season.ratingKey else { continue }
                for episode in (try? await service.getChildren(ratingKey: seasonKey)) ?? [] where (episode.viewCount ?? 0) > 0 {
                    let candidate = (season.index ?? 0, episode.index ?? 0)
                    if best.map({ $0 < candidate }) ?? true { best = candidate }
                }
            }
            return best.map { [Reached(season: $0.0, episode: $0.1, finished: false)] } ?? []
        }
        let reached = partial.items.map(\.item)
        // Finished shows get no recap.
        if reached.contains(where: \.finished) { return nil }
        return reached.map { ($0.season, $0.episode) }.max { $0 < $1 }
    }

    /// A show the viewer has watched, by its TMDB id (Plex can't look up a show
    /// by an external id, so this reads the recently watched shows).
    private static func watchedShow(tmdbId: Int, server: PlexServerService) async -> FlixorKit.PlexMediaItem? {
        guard let libraries = try? await server.getLibraries() else { return nil }
        for library in libraries where library.type == "show" {
            let page = try? await server.getLibraryItemsWithPagination(key: library.key, type: 2, sort: "lastViewedAt:desc", limit: 100)
            if let show = page?.items.first(where: { $0.externalGuids.contains { Self.tmdbId($0) == tmdbId } }) { return show }
        }
        return nil
    }

    @MainActor private static var isStremioOnly: Bool { AppModeStore.shared.isStremioOnly }

    /// "tmdb://123", "themoviedb://123", "tmdb:movie:123" or a bare "123" (plex.tv watchlist).
    private static func tmdbId(_ guid: String?) -> Int? {
        guard let guid else { return nil }
        if let number = Int(guid) { return number }
        if guid.hasPrefix("tmdb:"), !guid.hasPrefix("tmdb://"), let last = guid.split(separator: ":").last { return Int(last) }
        for prefix in ["tmdb://", "themoviedb://"] {
            if let range = guid.range(of: prefix) { return Int(guid[range.upperBound...].prefix { $0.isNumber }) }
        }
        return nil
    }
}
