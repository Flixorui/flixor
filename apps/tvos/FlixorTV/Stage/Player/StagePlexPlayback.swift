//
//  StagePlexPlayback.swift
//  FlixorTV
//
//  The Plex server connection every playback engine uses for a `plex:<key>`
//  item: the active server, the connection the app is using (the one marked
//  current, see PlexEndpointPicker), and that server's access token. Shared by
//  MPVPlayerController, AVKitPlayerController and StageAetherEngine.
//

import Foundation

enum StagePlexPlayback {
    struct Connection {
        /// Server address without a trailing slash.
        let baseUrl: String
        let token: String
    }

    /// `errorDomain` keeps each engine's error messages as they were.
    @MainActor
    static func resolveConnection(errorDomain: String) async throws -> Connection {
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
        return Connection(baseUrl: baseUrl, token: token)
    }
}
