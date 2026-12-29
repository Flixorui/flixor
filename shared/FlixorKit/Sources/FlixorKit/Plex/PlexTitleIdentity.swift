//
//  PlexTitleIdentity.swift
//  FlixorKit
//
//  Decides whether two Plex items, on the same server or on two, are the same
//  title. Only strong ids count: a TMDb, IMDb or TVDb id, or the `plex://`
//  guid Plex gives a title on every server. A name never matches.
//
//  Films with different edition names ("Extended") are different copies and
//  stay apart. An episode matches by its own ids, or by its show's guid with
//  its season and episode number.
//

import Foundation

public enum PlexTitleIdentity {
    /// The keys two copies of one title share. Empty: the item can't be matched to anything.
    public static func keys(for item: PlexMediaItem) -> Set<String> {
        keys(
            type: item.type,
            guid: item.guid,
            guids: item.guids,
            grandparentGuid: item.grandparentGuid,
            season: item.parentIndex,
            episode: item.index,
            edition: item.editionTitle ?? item.media.first?.editionTitle
        )
    }

    public static func keys(
        type: String?,
        guid: String?,
        guids: [String],
        grandparentGuid: String? = nil,
        season: Int? = nil,
        episode: Int? = nil,
        edition: String? = nil
    ) -> Set<String> {
        let kind: String
        switch type {
        case "movie": kind = "movie"
        case "show": kind = "show"
        case "season": kind = "season"
        case "episode": kind = "episode"
        default: return []
        }
        var keys = Set<String>()
        for raw in guids + [guid].compactMap({ $0 }) {
            if let id = externalId(raw) { keys.insert("\(kind):\(id)") }
        }
        if kind == "episode", let show = grandparentGuid.flatMap(externalId), let season, let episode {
            keys.insert("episode:\(show):s\(season)e\(episode)")
        }
        if kind == "movie", let edition = edition?.trimmingCharacters(in: .whitespaces).lowercased(), !edition.isEmpty {
            keys = Set(keys.map { "\($0)|\(edition)" })
        }
        return keys
    }

    /// `tmdb:603`, `imdb:tt0133093`, `tvdb:290434` or `plex:movie/5d77…` from any guid form; nil for local or unmatched items.
    public static func externalId(_ guid: String) -> String? {
        let value = guid.trimmingCharacters(in: .whitespaces)
        guard let range = value.range(of: "://") else { return nil }
        let scheme = value[value.startIndex..<range.lowerBound].lowercased()
        // Legacy agents append "?lang=en"; legacy episodes append "/<season>/<episode>".
        var rest = String(value[range.upperBound...])
        if let query = rest.firstIndex(of: "?") { rest = String(rest[..<query]) }
        guard !rest.isEmpty else { return nil }
        switch scheme {
        case "tmdb", "com.plexapp.agents.themoviedb": return "tmdb:\(rest.lowercased())"
        case "imdb", "com.plexapp.agents.imdb": return "imdb:\(rest.lowercased())"
        case "tvdb", "com.plexapp.agents.thetvdb": return "tvdb:\(rest.lowercased())"
        case "plex": return "plex:\(rest.lowercased())"
        default: return nil // local://, com.plexapp.agents.none://, …
        }
    }

    /// Groups items that share a key, directly or through a third item. Groups
    /// and their members keep the order of first appearance; an item without
    /// keys is a group of its own.
    public static func group<Item>(_ items: [Item], keys: (Item) -> Set<String>) -> [[Item]] {
        var parent = Array(items.indices)
        func find(_ index: Int) -> Int {
            var root = index
            while parent[root] != root { root = parent[root] }
            var node = index
            while parent[node] != root { (parent[node], node) = (root, parent[node]) }
            return root
        }
        var owner: [String: Int] = [:]
        for (index, item) in items.enumerated() {
            for key in keys(item) {
                if let other = owner[key] {
                    let a = find(other), b = find(index)
                    if a != b { parent[max(a, b)] = min(a, b) }
                } else {
                    owner[key] = index
                }
            }
        }
        var slots: [Int: Int] = [:]
        var groups: [[Item]] = []
        for (index, item) in items.enumerated() {
            let root = find(index)
            if let slot = slots[root] {
                groups[slot].append(item)
            } else {
                slots[root] = groups.count
                groups.append([item])
            }
        }
        return groups
    }
}
