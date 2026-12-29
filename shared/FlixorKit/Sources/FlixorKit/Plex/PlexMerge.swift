//
//  PlexMerge.swift
//  FlixorKit
//
//  Turns what several servers returned for one request into one list: the
//  same title on two servers (or twice on one) becomes one entry that knows
//  all its copies, best first (PlexTitleIdentity, PlexCopyRanker).
//
//  Items are expected to be scoped already (PlexMediaItem.scoped), so each
//  one says which server it is on.
//

import Foundation

/// One title of a merged list.
public struct PlexMergedTitle {
    /// The copy that plays by default.
    public var item: PlexMediaItem
    /// Every copy, best first; `item` is the first. One element when nothing was folded.
    public let copies: [PlexMediaItem]
}

public enum PlexMerge {
    public enum Order {
        /// As the servers returned them, servers in the viewer's order (search results, hubs).
        case asReturned
        /// Most recently watched first (Continue Watching, On Deck).
        case lastViewed
        /// Most recently added first.
        case added
    }

    /// What the ranker needs to know about a server.
    public struct ServerFacts {
        public let rank: Int
        public let viaRelay: Bool
        public init(rank: Int, viaRelay: Bool) {
            self.rank = rank
            self.viaRelay = viaRelay
        }
    }

    /// - Parameters:
    ///   - items: scoped items of all servers that answered, servers in the viewer's order.
    ///   - facts: by server id; `nil` key is the home server.
    public static func merge(
        _ items: [PlexMediaItem],
        order: Order = .asReturned,
        preference: PlexCopyPreference = .current,
        facts: (String?) -> ServerFacts
    ) -> [PlexMergedTitle] {
        var titles = fold(PlexTitleIdentity.group(items) { PlexTitleIdentity.keys(for: $0) }, preference: preference, facts: facts)
        switch order {
        case .asReturned: break
        case .lastViewed: titles = stableSorted(titles) { $0.item.lastViewedAt ?? 0 }
        case .added: titles = stableSorted(titles) { $0.copies.compactMap(\.addedAt).max() ?? 0 }
        }
        return titles
    }

    /// One title per group of copies already known to be the same thing (the episodes of one
    /// season of one show, by number): the best copy, carrying where it was last left on any server.
    public static func fold(
        _ groups: [[PlexMediaItem]],
        preference: PlexCopyPreference = .current,
        facts: (String?) -> ServerFacts
    ) -> [PlexMergedTitle] {
        groups.filter { !$0.isEmpty }.map { group -> PlexMergedTitle in
            guard group.count > 1 else { return PlexMergedTitle(item: group[0], copies: group) }
            let candidates = group.map { copy -> PlexCopyCandidate<PlexMediaItem> in
                let server = facts(copy.ratingKey.flatMap { PlexRef.split($0).serverId })
                return PlexCopyCandidate(payload: copy, quality: PlexCopyQuality(copy), serverRank: server.rank, viaRelay: server.viaRelay)
            }
            let ranked = PlexCopyRanker.ranked(candidates, preference: preference).map(\.payload)
            var best = ranked[0]
            // The card shows, and playback resumes from, where the title was last left on any server
            // (only between copies of the same length: another cut has other positions).
            if let latest = group.max(by: { ($0.lastViewedAt ?? 0) < ($1.lastViewedAt ?? 0) }),
               (latest.lastViewedAt ?? 0) > (best.lastViewedAt ?? 0), sameLength(latest, best) {
                best.viewOffset = latest.viewOffset
                best.viewCount = latest.viewCount
                best.lastViewedAt = latest.lastViewedAt
            }
            return PlexMergedTitle(item: best, copies: ranked)
        }
    }

    /// Two copies run the same length within 1% (or one of them does not say).
    public static func sameLength(_ a: PlexMediaItem, _ b: PlexMediaItem) -> Bool {
        guard let first = a.duration, let second = b.duration, first > 0, second > 0 else { return true }
        return abs(Double(first - second)) <= Double(max(first, second)) * 0.01
    }

    private static func stableSorted(_ titles: [PlexMergedTitle], by key: (PlexMergedTitle) -> Int) -> [PlexMergedTitle] {
        titles.enumerated().sorted { a, b in
            let ka = key(a.element), kb = key(b.element)
            return ka != kb ? ka > kb : a.offset < b.offset
        }.map(\.element)
    }
}

// MARK: - An order that holds while servers fill in

/// Keeps titles where they first appeared while later snapshots of the same request add more
/// (search results: what is on screen stays put, a slower server's titles go after it). A title
/// that gains a better copy keeps its place.
public struct PlexStableOrder {
    /// The place of every copy seen so far, by its scoped key.
    private var places: [String: Int] = [:]
    private var next = 0

    public init() {}

    public mutating func arrange(_ titles: [PlexMergedTitle]) -> [PlexMergedTitle] {
        var placed: [(place: Int, title: PlexMergedTitle)] = []
        for title in titles {
            let keys = title.copies.compactMap(\.ratingKey)
            let place: Int
            if let known = keys.compactMap({ places[$0] }).min() {
                place = known
            } else {
                place = next
                next += 1
            }
            for key in keys { places[key] = place }
            placed.append((place, title))
        }
        return placed.sorted { $0.place < $1.place }.map(\.title)
    }
}

// MARK: - Collections

/// A collection as Home and its settings show it: one entry for a name, with the collection of that
/// name on each server that has one.
public struct PlexMergedCollection: Identifiable {
    public let title: String
    /// Scoped keys, servers in the viewer's order. Never empty.
    public let keys: [String]
    /// The largest of the servers' counts (the merged count is known only once the items are loaded).
    public let childCount: Int
    public let thumb: String?

    /// The first server's key: for one server, the collection's own rating key as before.
    public var id: String { keys[0] }
}

public extension PlexMerge {
    /// Collections of the same name on different servers become one entry. Two of the same name on
    /// one server (a movie and a show library) stay two, as they always were.
    /// - Parameter collections: scoped, servers in the viewer's order.
    static func collections(_ collections: [(serverId: String, item: PlexCollection)]) -> [PlexMergedCollection] {
        var groups: [(name: String, servers: Set<String>, members: [PlexCollection])] = []
        for entry in collections {
            let name = (entry.item.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !name.isEmpty, let index = groups.firstIndex(where: { $0.name == name && !$0.servers.contains(entry.serverId) }) {
                groups[index].servers.insert(entry.serverId)
                groups[index].members.append(entry.item)
            } else {
                groups.append((name, [entry.serverId], [entry.item]))
            }
        }
        return groups.map { group in
            PlexMergedCollection(
                title: group.members[0].title ?? "Collection",
                keys: group.members.map(\.ratingKey),
                childCount: group.members.compactMap(\.childCount).max() ?? 0,
                thumb: group.members.lazy.compactMap(\.thumb).first
            )
        }
    }
}

public extension PlexServerPool {
    /// The ranker's facts about a server of this pool (nil: the home server).
    func facts(for serverId: String?) -> PlexMerge.ServerFacts {
        let id = serverId ?? PlexRef.homeServerId
        let status = id.flatMap { self.status($0) }
        return PlexMerge.ServerFacts(rank: rank(of: serverId), viaRelay: status?.route == .relay)
    }

    /// A snapshot of every server's facts, for merging off the main actor.
    var factsSnapshot: @Sendable (String?) -> PlexMerge.ServerFacts {
        var table: [String: PlexMerge.ServerFacts] = [:]
        for (index, status) in servers.enumerated() {
            table[status.id] = PlexMerge.ServerFacts(rank: index, viaRelay: status.route == .relay)
        }
        let home = PlexRef.homeServerId
        return { [table] serverId in
            (serverId ?? home).flatMap { table[$0] } ?? PlexMerge.ServerFacts(rank: Int.max, viaRelay: false)
        }
    }
}
