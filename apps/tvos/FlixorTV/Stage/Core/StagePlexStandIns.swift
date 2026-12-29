//
//  StagePlexStandIns.swift
//  FlixorTV
//
//  DEBUG `-stagePlexStandins <portA>,<portB>`: the app uses the stand-in Plex
//  servers of `apps/tvos/scripts/plex-standin.py serve` instead of the
//  account's own, the first as the home server. The UI tests for several
//  servers run on them (MultiServerFocusTests). Nothing is stored: the next
//  launch without the argument is back on the real servers.
//

#if DEBUG
import FlixorKit
import Foundation

enum StagePlexStandIns {
    /// The ports after `-stagePlexStandins`, or nil.
    static var ports: [Int]? {
        let arguments = ProcessInfo.processInfo.arguments
        guard let index = arguments.firstIndex(of: "-stagePlexStandins"), arguments.indices.contains(index + 1) else { return nil }
        let ports = arguments[index + 1].split(separator: ",").compactMap { Int($0) }
        return ports.isEmpty ? nil : ports
    }

    /// The servers as plex-standin.py describes them (`plex-standin.py resources`): Alpha is the
    /// viewer's own, Beta is shared with them. Made-up access values, not secrets.
    static func servers(_ ports: [Int]) -> [PlexServerResource] {
        let known = [("standin-alpha", "Stand-in Alpha", true, "standin-token-alpha"), ("standin-beta", "Stand-in Beta", false, "standin-token-beta")]
        return zip(known, ports).map { server, port in
            PlexServerResource(
                id: server.0, name: server.1, owned: server.2, accessToken: server.3, publicAddress: "127.0.0.1", presence: true,
                connections: [PlexConnectionResource(uri: "http://127.0.0.1:\(port)", protocol: "http", local: true, relay: false, IPv6: false)]
            )
        }
    }

    /// Called once the stored session is restored.
    @MainActor
    static func applyIfAsked() {
        guard let ports else { return }
        FlixorCore.shared.debugUsePlexServers(servers(ports))
    }
}
#endif
