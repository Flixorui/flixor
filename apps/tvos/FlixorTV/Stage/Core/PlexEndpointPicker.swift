//
//  PlexEndpointPicker.swift
//  FlixorTV
//
//  Finds the address to reach a Plex server on. A server advertises several
//  (local network, public, relay) and often only one works from where the
//  Apple TV is. Testing them one after another with a timeout each can take a
//  quarter of a minute before the working one is tried, so they are all tested
//  at once and the best one that answers wins: local, then direct, then relay.
//

import FlixorKit
import Foundation

enum PlexEndpointPicker {
    /// The best reachable endpoint of a server, or nil when none answers.
    static func bestEndpoint(for server: PlexServerResource) async -> PlexConnectionResource? {
        let ranked = server.connections.sorted { rank($0) < rank($1) }
        guard !ranked.isEmpty else { return nil }
        let token = server.accessToken

        return await withTaskGroup(of: (Int, Bool).self) { group in
            for (index, connection) in ranked.enumerated() {
                group.addTask { (index, await answers(connection, token: token)) }
            }
            var results = [Bool?](repeating: nil, count: ranked.count)
            for await (index, reachable) in group {
                results[index] = reachable
                // Done as soon as an endpoint answered and every better one has failed.
                if let best = results.firstIndex(where: { $0 != false }), results[best] == true {
                    group.cancelAll()
                    return ranked[best]
                }
            }
            return nil
        }
    }

    /// The first of the given servers that can be reached, with its endpoint.
    static func firstReachable(among servers: [PlexServerResource]) async -> (server: PlexServerResource, endpoint: PlexConnectionResource)? {
        for server in servers {
            if let endpoint = await bestEndpoint(for: server) { return (server, endpoint) }
        }
        return nil
    }

    private static func rank(_ connection: PlexConnectionResource) -> Int {
        if connection.relay { return 2 }
        return connection.local ? 0 : 1
    }

    /// A local address answers at once or not at all, so it gets less time
    /// than a remote one and does not hold up the choice.
    private static func timeout(for connection: PlexConnectionResource) -> TimeInterval {
        if connection.relay { return 8 }
        return connection.local ? 2.5 : 6
    }

    private static func answers(_ connection: PlexConnectionResource, token: String) async -> Bool {
        guard let url = URL(string: "\(connection.uri)/identity") else { return false }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout(for: connection)
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }
}
