//
//  PlexLibraryFilter.swift
//  FlixorKit
//
//  Which libraries show (Settings > Libraries), now that the list covers
//  several servers.
//
//  The apps store the keys of the libraries that are on; an empty list means
//  all of them. Keys are scoped (PlexRef), so a key written before the app
//  knew several servers names a library of the home server.
//
//  A server none of whose libraries is in the list is one the list was never
//  edited for (a server that joined later): all its libraries show.
//

import Foundation

public struct PlexLibraryFilter: Sendable {
    private let enabled: Set<String>
    /// Servers named by at least one stored key ("" is the home server).
    private let listed: Set<String>

    public init(enabledKeys: [String]) {
        enabled = Set(enabledKeys)
        listed = Set(enabledKeys.map(Self.server))
    }

    public func shows(_ key: String) -> Bool {
        enabled.isEmpty || enabled.contains(key) || !listed.contains(Self.server(key))
    }

    /// The list to store after one library was switched: `all` are the keys on screen.
    /// Keys of servers that are not on screen (offline or off) are kept as they were.
    public func storing(_ key: String, on: Bool, all: [String]) -> [String] {
        var visible = Set(all.filter(shows))
        if on { visible.insert(key) } else { visible.remove(key) }
        // Everything on, or nothing on, is stored as "no restriction", as before.
        guard visible.count != all.count, !visible.isEmpty else { return keptElsewhere(all) }
        // A server left with no library on is still named (by a key without a library), or it
        // would read as a server the list was never edited for.
        var servers: [String] = []
        for key in all where !servers.contains(Self.server(key)) { servers.append(Self.server(key)) }
        let markers = servers
            .filter { server in !visible.contains { Self.server($0) == server } }
            .map { $0.isEmpty ? "" : "\($0):" }
        return all.filter(visible.contains) + markers + keptElsewhere(all)
    }

    private func keptElsewhere(_ all: [String]) -> [String] {
        let onScreen = Set(all.map(Self.server))
        return enabled.filter { !onScreen.contains(Self.server($0)) }.sorted()
    }

    private static func server(_ key: String) -> String { PlexRef.split(key).serverId ?? "" }
}
