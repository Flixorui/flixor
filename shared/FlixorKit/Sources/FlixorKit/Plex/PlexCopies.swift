//
//  PlexCopies.swift
//  FlixorKit
//
//  The copies of one title across the account's servers: the title's own
//  entry, and the same film, show, season or episode wherever another
//  connected server has it. An entry that holds several files (Plex's
//  versions) is one copy per file. Details uses it to decide which copy Play
//  starts and to list them; playback uses it to move to another server's copy
//  when one stops answering.
//
//  A film or a show is found on another server by its guid, and by its name
//  when the two servers matched it with different agents. A season or an
//  episode is found through its show, by number.
//

import Foundation

/// One file of a title on one server.
public struct PlexCopy: Identifiable {
    /// Complete metadata (versions and streams), marked with its server (PlexMediaItem.scoped).
    public let item: PlexMediaItem
    public let serverId: String
    public let serverName: String
    public let route: PlexEndpointPicker.Route
    /// This file's picture.
    public let quality: PlexCopyQuality
    /// The file's place among its entry's files (PlexVersions); 0 when the entry holds one.
    public let mediaIndex: Int
    /// How many files the entry holds.
    public let versions: Int

    /// One per file: the entry's id, with the file's place when the entry holds several.
    public var id: String { versions > 1 ? "\(playId)#\(mediaIndex)" : playId }
    /// `plex:<key>` or `plex:<serverId>:<key>`: the entry that plays (which of its files: `mediaIndex`).
    public var playId: String { PlexRef.prefixed(item.ratingKey ?? "") }
    /// The entry's scoped rating key: the same for every file of one entry.
    public var key: String { item.ratingKey ?? "" }

    /// "Extended · 4K · Dolby Vision · 54 Mbps · 61.2 GB", with what is known.
    public var qualityLine: String {
        let edition = item.media.indices.contains(mediaIndex) ? item.media[mediaIndex].editionTitle : nil
        var parts = [edition ?? item.editionTitle ?? "", quality.label].filter { !$0.isEmpty }
        if quality.size > 0 {
            let gigabytes = Double(quality.size) / 1_073_741_824
            parts.append(gigabytes >= 1 ? String(format: "%.1f GB", gigabytes) : String(format: "%.0f MB", Double(quality.size) / 1_048_576))
        }
        return parts.joined(separator: " · ")
    }

    /// How the server is reached, when that is worth saying.
    public var routeNote: String? {
        switch route {
        case .local: return nil
        case .remote: return "Remote"
        case .relay: return "Plex relay"
        }
    }

    /// Under the server's name in a list of copies: "4K · Dolby Vision · 54 Mbps · 61.2 GB · Plex relay".
    public var detailLine: String {
        ([qualityLine] + [routeNote].compactMap { $0 }).filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

/// What a search for a title's copies found, and who did not say.
public struct PlexCopyLookup {
    /// Best first (PlexCopyRanker).
    public var copies: [PlexCopy] = []
    /// Connected servers that have not answered (yet, or at all: failed, or past the deadline).
    /// Whether they have the title is not known.
    public var unanswered: Set<String> = []
}

public enum PlexCopyFinder {
    /// The same title as `origin` on another server, with complete metadata (rating keys are that
    /// server's own). Empty when the server does not have it.
    /// - Parameter showKeys: for a season or an episode, the identity keys of its show (PlexTitleIdentity).
    public static func find(_ origin: PlexMediaItem, showKeys: Set<String> = [], on service: PlexServerService) async throws -> [PlexMediaItem] {
        switch origin.type {
        case "movie", "show":
            let keys = PlexTitleIdentity.keys(for: origin)
            guard !keys.isEmpty else { return [] }
            return try await top(
                type: origin.type == "movie" ? 1 : 2, guid: origin.guid, title: origin.title, year: origin.year, on: service
            ) { !PlexTitleIdentity.keys(for: $0).isDisjoint(with: keys) }

        case "season":
            guard let number = origin.index, let show = try await show(of: origin, keys: showKeys, on: service) else { return [] }
            return try await season(number, of: show, on: service).map { [$0] } ?? []

        case "episode":
            guard let seasonNumber = origin.parentIndex, let number = origin.index,
                  let show = try await show(of: origin, keys: showKeys, on: service),
                  let season = try await season(seasonNumber, of: show, on: service), let seasonKey = season.ratingKey,
                  let episode = try await service.getChildren(ratingKey: seasonKey).first(where: { $0.index == number }),
                  let key = episode.ratingKey else { return [] }
            return [try await service.getMetadata(ratingKey: key, bypassCache: true)]

        default:
            return []
        }
    }

    private static func show(of item: PlexMediaItem, keys: Set<String>, on service: PlexServerService) async throws -> PlexMediaItem? {
        let guid = item.type == "episode" ? item.grandparentGuid : item.parentGuid
        let title = item.type == "episode" ? item.grandparentTitle : item.parentTitle
        var keys = keys
        if let id = guid.flatMap(PlexTitleIdentity.externalId) { keys.insert("show:\(id)") }
        guard !keys.isEmpty else { return nil }
        return try await top(type: 2, guid: guid, title: title, year: nil, on: service) {
            !PlexTitleIdentity.keys(for: $0).isDisjoint(with: keys)
        }.first
    }

    private static func season(_ number: Int, of show: PlexMediaItem, on service: PlexServerService) async throws -> PlexMediaItem? {
        guard let key = show.ratingKey else { return nil }
        return try await service.getChildren(ratingKey: key).first { $0.type == "season" && $0.index == number }
    }

    /// A film (type 1) or a show (type 2) on `service`: by guid, else by name; kept when `matches`.
    private static func top(
        type: Int, guid: String?, title: String?, year: Int?, on service: PlexServerService,
        matches: (PlexMediaItem) -> Bool
    ) async throws -> [PlexMediaItem] {
        var candidates: [PlexMediaItem] = []
        if let guid, !guid.isEmpty {
            // Kept only when the guid is the one asked for: a server that does not know the filter
            // answers with its whole library.
            candidates = try await service.findByGuid(guid: guid, type: type).filter { $0.guid == nil || $0.guid == guid }
        }
        if candidates.isEmpty, let title, !title.isEmpty {
            let wanted = title.lowercased()
            candidates = try await service.search(query: title, type: type).filter {
                $0.title?.lowercased() == wanted && (year == nil || $0.year == nil || $0.year == year)
            }
        }
        var found: [PlexMediaItem] = []
        var seen = Set<String>()
        for candidate in candidates.prefix(6) {
            guard let key = candidate.ratingKey, seen.insert(key).inserted else { continue }
            // A list answer has no external ids and no streams: the complete entry has both. Asked
            // afresh: its watched state decides what plays from where, and what is written to it.
            let full = try await service.getMetadata(ratingKey: key, bypassCache: true)
            if matches(full) { found.append(full) }
        }
        return found
    }
}

@MainActor
public extension PlexServerPool {
    /// Every connected server's copy of a title, best first (PlexCopyRanker). The first value is the
    /// title's own entry alone; a new value follows as other servers answer. Ends when all have, or
    /// at the request deadline. When the title's own server does not answer: the copies found the last
    /// time, if any, else nothing.
    /// - Parameter keyOrId: a scoped rating key or a Plex id.
    func copies(of keyOrId: String) -> AsyncStream<[PlexCopy]> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                defer { continuation.finish() }
                guard let self else { return }
                for await lookup in self.copyLookup(of: keyOrId) { continuation.yield(lookup.copies) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// `copies(of:)`, with the servers that have not answered.
    func copyLookup(of keyOrId: String) -> AsyncStream<PlexCopyLookup> {
        AsyncStream { continuation in
            let task = Task { @MainActor [weak self] in
                defer { continuation.finish() }
                guard let self else { return }
                guard let target = self.resolve(keyOrId),
                      let own = try? await target.service.getMetadata(ratingKey: target.ratingKey, bypassCache: true) else {
                    // The title's own server does not answer: what was found the last time, if anything.
                    if let remembered = self.rememberedCopies[PlexRef.scopedKey(keyOrId)] {
                        continuation.yield(PlexCopyLookup(copies: remembered))
                    }
                    return
                }
                let ownServer = target.serverId ?? PlexRef.homeServerId ?? ""
                var found: [String: [PlexMediaItem]] = [ownServer: [own.scoped(to: target.serverId, service: target.service)]]
                let others = Set(self.active.map(\.id)).subtracting([ownServer])
                continuation.yield(PlexCopyLookup(copies: self.ranked(found), unanswered: others))
                guard !others.isEmpty else { return }
                var showKeys = Set<String>()
                if own.type == "episode" || own.type == "season" {
                    let showKey = own.type == "episode" ? own.grandparentRatingKey : own.parentRatingKey
                    if let showKey, let show = try? await target.service.getMetadata(ratingKey: showKey) {
                        showKeys = PlexTitleIdentity.keys(for: show)
                    }
                }
                let keys = showKeys
                let answers = self.stream(only: others) { handle in
                    try await PlexCopyFinder.find(own, showKeys: keys, on: handle.service).map { $0.scoped(to: handle.id, service: handle.service) }
                }
                for await partial in answers {
                    guard !Task.isCancelled else { return }
                    for (server, items) in partial.lists { found[server] = items }
                    let copies = self.ranked(found)
                    if copies.count > 1 {
                        if self.rememberedCopies.count > 400 { self.rememberedCopies = [:] }
                        for copy in copies { self.rememberedCopies[copy.key] = copies }
                    }
                    continuation.yield(PlexCopyLookup(copies: copies, unanswered: others.subtracting(partial.succeeded)))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Every copy once all servers have answered (or the request deadline has passed).
    func allCopies(of keyOrId: String) async -> [PlexCopy] {
        await finalCopyLookup(of: keyOrId).copies
    }

    /// `allCopies(of:)`, with the servers that never answered.
    func finalCopyLookup(of keyOrId: String) async -> PlexCopyLookup {
        var last = PlexCopyLookup()
        for await lookup in copyLookup(of: keyOrId) { last = lookup }
        return last
    }

    private func ranked(_ found: [String: [PlexMediaItem]]) -> [PlexCopy] {
        // Servers in the viewer's order, so equal copies fall in that order.
        let candidates = found.keys.sorted { rank(of: $0) < rank(of: $1) }.flatMap { server -> [PlexCopyCandidate<PlexCopy>] in
            let route = status(server)?.route ?? .remote
            return (found[server] ?? []).flatMap { item -> [PlexCopyCandidate<PlexCopy>] in
                // One copy per file; a show, a season or an entry without files is one copy.
                let files = item.media
                let qualities = files.count > 1 ? files.map { PlexCopyQuality($0) } : [PlexCopyQuality(item)]
                return qualities.enumerated().map { index, quality in
                    let copy = PlexCopy(item: item, serverId: server, serverName: name(of: server) ?? "Plex", route: route,
                                        quality: quality, mediaIndex: index, versions: files.count)
                    return PlexCopyCandidate(payload: copy, quality: quality, serverRank: rank(of: server), viaRelay: route == .relay)
                }
            }
        }
        return PlexCopyRanker.ranked(candidates).map(\.payload)
    }
}

public extension Array where Element == PlexCopy {
    /// Where the title was last left on any server, for a copy of the same length as `copy` (another
    /// cut has other positions): nil when `copy` itself is the most recent.
    func latestProgress(for copy: PlexCopy) -> PlexMediaItem? {
        guard let latest = self.max(by: { ($0.item.lastViewedAt ?? 0) < ($1.item.lastViewedAt ?? 0) }),
              latest.key != copy.key, (latest.item.lastViewedAt ?? 0) > (copy.item.lastViewedAt ?? 0),
              PlexMerge.sameLength(latest.item, copy.item) else { return nil }
        return latest.item
    }
}
