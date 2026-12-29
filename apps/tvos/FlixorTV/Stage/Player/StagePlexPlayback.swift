//
//  StagePlexPlayback.swift
//  FlixorTV
//
//  The Plex server connection every playback engine uses for a Plex item: the
//  server the item is on (its id says which, see PlexRef; no server means the
//  home server), the address the app reaches that server on, and that server's
//  access token. Shared by MPVPlayerController, AVKitPlayerController,
//  StageAetherEngine and the scrub thumbnails.
//

import FlixorKit
import Foundation

enum StagePlexPlayback {
    struct Connection {
        /// Server address without a trailing slash.
        let baseUrl: String
        let token: String
        /// The item's rating key on that server (a scoped key without its server).
        var ratingKey: String?
        /// The server's name, for messages and Player Info.
        var serverName: String?
        /// Which of the item's files plays, when its entry holds several (PlexVersions).
        var mediaIndex = 0
    }

    /// - Parameters:
    ///   - keyOrId: the item to play: a rating key, a scoped key or a Plex id. nil: the home server.
    ///   - errorDomain: keeps each engine's error messages as they were.
    @MainActor
    static func resolveConnection(for keyOrId: String? = nil, errorDomain: String) async throws -> Connection {
        let pool = FlixorCore.shared.plexPool
        let (serverId, ratingKey) = keyOrId.map { PlexRef.split($0) } ?? (nil, nil)
        if let service = pool.service(for: serverId) {
            var connection = Connection(baseUrl: service.address, token: service.accessToken, ratingKey: ratingKey, serverName: pool.name(of: serverId))
            // An entry with several files: the viewer's pick, else the best one.
            if let keyOrId, let ratingKey, let item = try? await service.getMetadata(ratingKey: ratingKey), item.media.count > 1 {
                connection.mediaIndex = PlexVersions.index(for: keyOrId, in: item)
            }
            return connection
        }
        if serverId != nil {
            let name = pool.name(of: serverId) ?? "That Plex server"
            throw NSError(domain: errorDomain, code: -1, userInfo: [NSLocalizedDescriptionKey: "\(name) is not connected"])
        }

        // The home server before the pool knows it (the old path).
        let api = APIClient.shared
        let servers = try await api.getPlexServers()
        guard let activeServer = servers.first(where: { $0.isActive == true }) else {
            throw NSError(domain: errorDomain, code: -1, userInfo: [NSLocalizedDescriptionKey: "No active Plex server configured"])
        }

        let connections = try await api.getPlexConnections(serverId: activeServer.id).connections
        // The address the app is connected on (the one that answered, see PlexEndpointPicker),
        // not the first "local" one, which may be another network's.
        guard let selected = connections.first(where: { $0.isCurrent == true })
                ?? connections.first(where: { $0.local == true })
                ?? connections.first else {
            throw NSError(domain: errorDomain, code: -1, userInfo: [NSLocalizedDescriptionKey: "No Plex server connection available"])
        }
        let baseUrl = selected.uri.trimmingCharacters(in: CharacterSet(charactersIn: "/"))

        let authServers = try await api.getPlexAuthServers()
        guard let serverWithToken = authServers.first(where: {
            $0.clientIdentifier == activeServer.id || $0.clientIdentifier == activeServer.machineIdentifier
        }), let token = serverWithToken.token as String? else {
            throw NSError(domain: errorDomain, code: -1, userInfo: [NSLocalizedDescriptionKey: "Could not get Plex access token"])
        }
        return Connection(baseUrl: baseUrl, token: token, ratingKey: ratingKey, serverName: activeServer.name)
    }
}
