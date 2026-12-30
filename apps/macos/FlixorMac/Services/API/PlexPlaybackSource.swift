//
//  PlexPlaybackSource.swift
//  FlixorMac
//
//  Where a Plex title plays from: the server its id names (see PlexRef; no server means the home
//  server), the address the app reaches that server on, that server's access token, and which of
//  the entry's files plays. Also finds the same title on another server when this one fails.
//

import FlixorKit
import Foundation

struct PlexPlaybackSource {
    /// Server address without a trailing slash.
    let baseURL: String
    let token: String
    /// nil for the home server.
    let serverId: String?
    let serverName: String?
    /// The title's key on that server: for requests made straight to `baseURL`.
    let ratingKey: String
    /// Which of the entry's files plays.
    let mediaIndex: Int

    /// The title's key with its server: for `/api/plex/…` requests through APIClient.
    var scopedKey: String { PlexRef.scopedKey(ratingKey, serverId: serverId) }
    /// `plex:<key>` or `plex:<server>:<key>`.
    var itemId: String { PlexRef.id(ratingKey: ratingKey, serverId: serverId) }

    /// The key for APIClient requests of a Plex id or a bare (scoped) key; nil for any other id.
    static func scopedKey(of id: String) -> String? {
        if PlexRef.isPlex(id) { return PlexRef.scopedKey(of: id) }
        return PlexRef.isKey(id) ? id : nil
    }

    /// - Parameters:
    ///   - id: a Plex id, a scoped key or a rating key.
    ///   - mediaIndex: the file the viewer picked; nil: the pick made in Details, else the best file.
    @MainActor
    static func resolve(_ id: String, mediaIndex: Int? = nil) async throws -> PlexPlaybackSource {
        guard let key = scopedKey(of: id) else { throw failure(String(localized: "Invalid item ID: \(id)")) }
        let pool = FlixorCore.shared.plexPool
        let (serverId, ratingKey) = PlexRef.split(key)
        // The home server also plays before the pool knows it, or with it switched off.
        guard let service = pool.service(for: serverId) ?? (serverId == nil ? FlixorCore.shared.plexServer : nil) else {
            guard serverId != nil else { throw failure(String(localized: "No active Plex server configured")) }
            throw failure(String(localized: "\(pool.name(of: serverId) ?? "Plex") is not connected"))
        }
        var index = mediaIndex ?? 0
        // A pick carried over from another episode may name a file this one does not have.
        if mediaIndex != 0, let item = try? await service.getMetadata(ratingKey: ratingKey), !item.media.indices.contains(mediaIndex ?? -1) {
            index = item.media.count > 1 ? PlexVersions.index(for: key, in: item) : 0
        }
        return PlexPlaybackSource(
            baseURL: service.address.trimmingCharacters(in: CharacterSet(charactersIn: "/")), token: service.accessToken,
            serverId: serverId, serverName: pool.name(of: serverId) ?? FlixorCore.shared.currentServer?.name,
            ratingKey: ratingKey, mediaIndex: index
        )
    }

    /// The server's name when the account shows several (player details), else nil.
    @MainActor
    var shownServerName: String? { FlixorCore.shared.plexPool.showsServerNames ? serverName : nil }

    // MARK: - Another server's copy

    /// Learns where else a title is, so another copy is known even once its own server stops
    /// answering. Call when playback starts; the result can be ignored.
    @MainActor @discardableResult
    static func findCopies(of id: String) async -> [PlexCopy] {
        guard let key = scopedKey(of: id), FlixorCore.shared.plexPool.active.count > 1 else { return [] }
        return await FlixorCore.shared.plexPool.allCopies(of: key)
    }

    /// The best copy that has not been tried, on a server that is connected: play its `itemId` with its
    /// `mediaIndex` from the same position. nil when no other server has the title.
    /// - Parameter tried: ids or keys already tried for this title; `id` counts as tried.
    @MainActor
    static func nextCopy(after id: String, tried: Set<String> = []) async -> PlexPlaybackSource? {
        guard let key = scopedKey(of: id) else { return nil }
        let pool = FlixorCore.shared.plexPool
        let used = Set(tried.compactMap { scopedKey(of: $0) } + [key])
        let failed = Set(used.map { PlexRef.split($0).serverId })
        for copy in await findCopies(of: key) where !used.contains(copy.key) && pool.status(copy.serverId)?.isActive == true {
            let (serverId, ratingKey) = PlexRef.split(copy.key)
            guard !failed.contains(serverId), let service = pool.service(for: serverId) else { continue }
            return PlexPlaybackSource(
                baseURL: service.address.trimmingCharacters(in: CharacterSet(charactersIn: "/")), token: service.accessToken,
                serverId: serverId, serverName: copy.serverName, ratingKey: ratingKey, mediaIndex: copy.mediaIndex
            )
        }
        return nil
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
