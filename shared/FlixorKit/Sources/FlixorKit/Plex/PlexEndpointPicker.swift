//
//  PlexEndpointPicker.swift
//  FlixorKit
//
//  Finds the address to reach a Plex server on. A server advertises several
//  (local network, public, relay) and often only one works from where the
//  device is. Testing them one after another with a timeout each can take a
//  quarter of a minute before the working one is tried, so they are all tested
//  at once and the best one that answers wins: local, then direct, then relay.
//

import Foundation

public enum PlexEndpointPicker {
    /// How a server is reached, best first.
    public enum Route: Int, Sendable, Comparable {
        case local, remote, relay

        public static func < (a: Route, b: Route) -> Bool { a.rawValue < b.rawValue }

        public init(_ connection: PlexConnectionResource) {
            self = connection.relay ? .relay : (connection.local ? .local : .remote)
        }
    }

    /// An address that answered, and how long it took.
    public struct Answer: Sendable {
        public let connection: PlexConnectionResource
        public let route: Route
        public let seconds: TimeInterval
    }

    /// The best reachable endpoint of a server, or nil when none answers.
    public static func bestEndpoint(for server: PlexServerResource) async -> PlexConnectionResource? {
        await bestAnswer(for: server)?.connection
    }

    /// The best reachable endpoint with its route and response time.
    public static func bestAnswer(for server: PlexServerResource) async -> Answer? {
        let ranked = server.connections.sorted { Route($0) < Route($1) }
        guard !ranked.isEmpty else { return nil }
        let token = server.accessToken

        return await withTaskGroup(of: (Int, TimeInterval?).self) { group in
            for (index, connection) in ranked.enumerated() {
                group.addTask { (index, await answerTime(connection, token: token)) }
            }
            // nil: not answered yet; .some(nil): failed; .some(t): answered in t.
            var results = [TimeInterval??](repeating: nil, count: ranked.count)
            for await (index, seconds) in group {
                results[index] = .some(seconds)
                // Done as soon as an endpoint answered and every better one has failed.
                if let best = results.firstIndex(where: { $0 == nil || $0! != nil }),
                   let answered = results[best], let time = answered {
                    group.cancelAll()
                    return Answer(connection: ranked[best], route: Route(ranked[best]), seconds: time)
                }
            }
            return nil
        }
    }

    /// The first of the given servers that can be reached, with its endpoint.
    public static func firstReachable(among servers: [PlexServerResource]) async -> (server: PlexServerResource, endpoint: PlexConnectionResource)? {
        for server in servers {
            if let endpoint = await bestEndpoint(for: server) { return (server, endpoint) }
        }
        return nil
    }

    /// A local address answers at once or not at all, so it gets less time
    /// than a remote one and does not hold up the choice.
    private static func timeout(for connection: PlexConnectionResource) -> TimeInterval {
        if connection.relay { return 8 }
        return connection.local ? 2.5 : 6
    }

    private static func answerTime(_ connection: PlexConnectionResource, token: String) async -> TimeInterval? {
        guard let url = URL(string: "\(connection.uri)/identity") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = timeout(for: connection)
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let started = Date()
        guard let (_, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return Date().timeIntervalSince(started)
    }
}
