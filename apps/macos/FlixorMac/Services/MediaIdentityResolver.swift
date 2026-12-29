//
//  MediaIdentityResolver.swift
//  FlixorMac
//
//  Turns the app's item ids (Plex ratingKeys, `tmdb:` ids, IMDb ids from Stremio)
//  into the external ids other services need, with in-memory caching. Shared by
//  WatchStateService, TrailerService, EpisodeRatingsService and TraktCommentsService.
//
//  These mappings never change for a given item, so results are cached for the
//  session. Failures are not cached (they may be transient).
//

import Foundation
import FlixorKit

/// External ids for a movie or show.
struct ExternalMediaIds: Hashable {
    var tmdbId: Int?
    var imdbId: String?
    var tvdbId: Int?

    var isEmpty: Bool { tmdbId == nil && (imdbId ?? "").isEmpty && tvdbId == nil }

    /// Parses Plex GUIDs like `tmdb://603`, `imdb://tt0133093`, `tvdb://81189`,
    /// plus legacy agent forms (`com.plexapp.agents.themoviedb://603?lang=en`).
    init(plexGuids: [String]) {
        for guid in plexGuids {
            let lowered = guid.lowercased()
            guard let value = guid.components(separatedBy: "://").last?
                .components(separatedBy: "?").first?
                .components(separatedBy: "/").first,
                  !value.isEmpty else { continue }
            if lowered.hasPrefix("tmdb://") || lowered.contains("themoviedb://") {
                tmdbId = tmdbId ?? Int(value)
            } else if lowered.hasPrefix("imdb://") || lowered.contains("agents.imdb://") {
                imdbId = imdbId ?? value
            } else if lowered.hasPrefix("tvdb://") || lowered.contains("thetvdb://") {
                tvdbId = tvdbId ?? Int(value)
            }
        }
    }

    init(tmdbId: Int? = nil, imdbId: String? = nil, tvdbId: Int? = nil) {
        self.tmdbId = tmdbId
        self.imdbId = imdbId
        self.tvdbId = tvdbId
    }
}

/// Structural facts about a Plex item (no view state, safe to cache).
struct PlexItemContext: Hashable {
    let ratingKey: String
    /// movie, show, season, episode
    let type: String
    let title: String?
    /// Season number for episodes (Plex `parentIndex`).
    let parentIndex: Int?
    /// Episode number for episodes, season number for seasons (Plex `index`).
    let index: Int?
    let parentRatingKey: String?
    let grandparentRatingKey: String?
    let ids: ExternalMediaIds
}

actor MediaIdentityResolver {
    static let shared = MediaIdentityResolver()

    /// Keyed by "<server machine id>:<ratingKey>". Rating keys repeat across Plex
    /// servers, so the server is part of the key and a context is only returned for
    /// the server that is connected now.
    private var plexContexts: [String: PlexItemContext] = [:]
    private var imdbToTmdb: [String: Int] = [:]
    private var tmdbToImdb: [String: String] = [:]
    private var traktIds: [String: Int] = [:]

    // MARK: - Plex

    /// Metadata context for a Plex ratingKey, or nil when its server is not connected
    /// (or in Stremio-only mode) or the lookup fails. `ratingKey` may be a scoped key
    /// (`<server>:<key>`, see PlexRef): the lookup goes to the server it names, and the
    /// context's parent keys name that server too. A plain key is the home server's.
    func plexContext(ratingKey: String) async -> PlexItemContext? {
        guard !isStremioOnlyMode,
              let homeId = await FlixorCore.shared.currentServer?.id,
              let target = await FlixorCore.shared.plexPool.resolve(ratingKey) else { return nil }
        let cacheKey = "\(target.serverId ?? homeId):\(target.ratingKey)"
        if let cached = plexContexts[cacheKey] { return cached }
        do {
            let meta = try await target.service.getMetadata(ratingKey: target.ratingKey)
            // The server may have changed while the request was in flight.
            guard await FlixorCore.shared.currentServer?.id == homeId else { return nil }
            let context = PlexItemContext(
                ratingKey: ratingKey,
                type: meta.type ?? "",
                title: meta.title,
                parentIndex: meta.parentIndex,
                index: meta.index,
                parentRatingKey: meta.parentRatingKey.map { PlexRef.scopedKey($0, serverId: target.serverId) },
                grandparentRatingKey: meta.grandparentRatingKey.map { PlexRef.scopedKey($0, serverId: target.serverId) },
                ids: ExternalMediaIds(plexGuids: meta.externalGuids)
            )
            plexContexts[cacheKey] = context
            return context
        } catch {
            AppLogger.shared.warn("[Identity] Plex metadata lookup failed", data: [
                "ratingKey": ratingKey, "error": error.localizedDescription,
            ])
            return nil
        }
    }

    /// RatingKey of the child of `parentRatingKey` whose Plex `index` is `index`
    /// (a season of a show, or an episode of a season) on the parent's server.
    /// Not cached: children change as episodes are added.
    func plexChildRatingKey(parentRatingKey: String, index: Int) async -> String? {
        guard !isStremioOnlyMode,
              let homeId = await FlixorCore.shared.currentServer?.id,
              let target = await FlixorCore.shared.plexPool.resolve(parentRatingKey),
              let children = try? await target.service.getChildren(ratingKey: target.ratingKey),
              await FlixorCore.shared.currentServer?.id == homeId else { return nil }
        return children.first { $0.index == index && $0.ratingKey != nil }?.ratingKey
            .map { PlexRef.scopedKey($0, serverId: target.serverId) }
    }

    /// Drops cached Plex contexts (e.g. after a profile switch). Server switches
    /// don't need this: entries are keyed by server.
    func clearPlexCache() {
        plexContexts.removeAll()
    }

    /// External ids of the movie/show a Plex item belongs to. For seasons and
    /// episodes this is the SHOW's ids (what Trakt and TMDB need).
    func titleIds(plexRatingKey: String) async -> ExternalMediaIds? {
        guard let context = await plexContext(ratingKey: plexRatingKey) else { return nil }
        switch context.type {
        case "episode":
            guard let show = context.grandparentRatingKey else { return nil }
            return await plexContext(ratingKey: show)?.ids
        case "season":
            guard let show = context.parentRatingKey else { return nil }
            return await plexContext(ratingKey: show)?.ids
        default:
            return context.ids
        }
    }

    // MARK: - TMDB / IMDb

    /// TMDB id for an IMDb id (movie or show).
    func tmdbId(imdbId: String, isShow: Bool) async -> Int? {
        let key = "\(isShow ? "tv" : "movie"):\(imdbId.lowercased())"
        if let cached = imdbToTmdb[key] { return cached }
        do {
            let response = try await FlixorCore.shared.tmdb.findByExternalId(imdbId)
            // No cross-type fallback: TMDB movie and TV ids are separate number spaces.
            let match = isShow ? response.tvResults.first : response.movieResults.first
            if let id = match?.id { imdbToTmdb[key] = id }
            return match?.id
        } catch {
            return nil
        }
    }

    /// IMDb id for a TMDB id (movie or show).
    func imdbId(tmdbId: Int, isShow: Bool) async -> String? {
        let key = "\(isShow ? "tv" : "movie"):\(tmdbId)"
        if let cached = tmdbToImdb[key] { return cached }
        do {
            let ext = try await FlixorCore.shared.tmdb.getExternalIds(mediaType: isShow ? "tv" : "movie", id: tmdbId)
            if let imdb = ext.imdbId, !imdb.isEmpty {
                tmdbToImdb[key] = imdb
                return imdb
            }
            return nil
        } catch {
            return nil
        }
    }

    /// Numeric Trakt id for a movie/show, looked up from IMDb (preferred) or TMDB.
    func traktId(tmdbId: Int?, imdbId: String?, isShow: Bool) async -> Int? {
        let type = isShow ? "show" : "movie"
        let key = imdbId.map { "\(type):imdb:\($0.lowercased())" } ?? tmdbId.map { "\(type):tmdb:\($0)" }
        guard let key else { return nil }
        if let cached = traktIds[key] { return cached }

        let trakt = await FlixorCore.shared.trakt
        var result: TraktLookupResult?
        if let imdbId, imdbId.lowercased().hasPrefix("tt") {
            result = try? await trakt.lookupByImdb(imdbId: imdbId, type: type)
        }
        if result == nil, let tmdbId {
            result = try? await trakt.lookupByTmdb(tmdbId: tmdbId, type: type)
        }
        guard let id = (isShow ? result?.show?.ids : result?.movie?.ids)?.trakt else { return nil }
        traktIds[key] = id
        return id
    }

    #if os(macOS)
    /// The TMDB movie/show behind any MediaItem. Episodes and seasons resolve to
    /// their show. Nil when nothing can be matched.
    func tmdbIdentity(for item: MediaItem) async -> (id: Int, mediaType: TMDBMediaType)? {
        let type = item.type.lowercased()
        let isShowLike = type != "movie"

        guard let target = WatchStateTarget(item: item) else { return nil }
        if let tmdb = target.tmdbId {
            return (tmdb, isShowLike ? .tv : .movie)
        }
        if let imdb = target.imdbId, let tmdb = await tmdbId(imdbId: imdb, isShow: isShowLike) {
            return (tmdb, isShowLike ? .tv : .movie)
        }
        if let key = target.plexRatingKey, let ids = await titleIds(plexRatingKey: key) {
            if let tmdb = ids.tmdbId { return (tmdb, isShowLike ? .tv : .movie) }
            if let imdb = ids.imdbId, let tmdb = await tmdbId(imdbId: imdb, isShow: isShowLike) {
                return (tmdb, isShowLike ? .tv : .movie)
            }
        }
        return nil
    }
    #endif
}
