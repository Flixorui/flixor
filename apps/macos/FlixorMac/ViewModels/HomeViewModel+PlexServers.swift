//
//  HomeViewModel+PlexServers.swift
//  FlixorMac
//
//  The Plex rows of Home: every connected server at once, the same title on
//  several servers as one card. A row shows what the quick servers hold and is
//  filled in when a slower one answers.
//

import FlixorKit
import Foundation

extension HomeViewModel {
    // MARK: - Servers joining and leaving

    /// Plex rows load again when a server joins or leaves (the others connect a
    /// moment after launch; one is switched off in Settings; one comes back).
    func watchServers() {
        guard serverWatch == nil else { return }
        serverWatch = Task { @MainActor [weak self] in
            let pool = FlixorCore.shared.plexPool
            var last = pool.generation
            for await generation in pool.$generation.values {
                guard generation != last else { continue }
                last = generation
                // Several servers connect within the same moment: one reload for all of them.
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !Task.isCancelled else { return }
                guard pool.generation == generation else { continue }
                await self.reloadPlexRows()
            }
        }
    }

    private func reloadPlexRows() async {
        guard !AppModeStore.shared.isStremioOnly else { return }
        print("🔄 [Home] Plex servers changed; reloading their rows")
        async let continueDone: Void = loadPlexContinueWatching(refreshing: true)
        async let onDeckDone: Void = loadOnDeck(refreshing: true)
        async let recentDone: Void = loadRecentlyAdded(refreshing: true)
        async let sectionsDone: Void = loadRecentlyAddedSections(refreshing: true)
        async let collectionsDone: Void = loadCollectionRows(refreshing: true)
        async let genresDone: Void = reloadPlexGenreRows()
        _ = await (continueDone, onDeckDone, recentDone, sectionsDone, collectionsDone, genresDone)

        // The hero can't keep titles of a server that is gone.
        let pool = FlixorCore.shared.plexPool
        if billboardItems.contains(where: { PlexRef.isPlex($0.id) && pool.resolve($0.id) == nil }) {
            applyHeroSourceChange()
        }
    }

    // MARK: - Requests

    /// Sends one request to every connected server and hands `apply` what has
    /// arrived: first what the quick servers hold (this returns then), and again
    /// each time a slower one answers. A refresh waits longer for the others, so a
    /// row on screen doesn't shrink and grow again. Asking again for the same `row`
    /// drops what the earlier request was still waiting for.
    func follow<Item: Sendable>(
        _ row: String,
        refreshing: Bool = false,
        fetch: @escaping @Sendable (PlexServerHandle) async throws -> [Item],
        apply: @escaping @MainActor (PlexPartial<Item>) async -> Void
    ) async {
        serverRequests[row]?.cancel()
        let timing = refreshing ? PlexFanOut.Timing(gather: 2) : PlexFanOut.Timing()
        let stream = FlixorCore.shared.plexPool.stream(timing: timing, fetch)
        await withCheckedContinuation { (first: CheckedContinuation<Void, Never>) in
            serverRequests[row] = Task { @MainActor in
                var shown = false
                for await partial in stream {
                    guard !Task.isCancelled else { break }
                    // Nothing yet from anyone: keep waiting.
                    guard partial.isComplete || !partial.succeeded.isEmpty else { continue }
                    await apply(partial)
                    if !shown {
                        shown = true
                        first.resume()
                    }
                }
                if !shown { first.resume() }
            }
        }
    }

    /// The same title on several servers as one item (its best copy), remembering the copies.
    func merged(_ items: [FlixorKit.PlexMediaItem], order: PlexMerge.Order) -> [FlixorKit.PlexMediaItem] {
        let titles = PlexMerge.merge(items, order: order, facts: FlixorCore.shared.plexPool.factsSnapshot)
        for title in titles where title.copies.count > 1 {
            let keys = Set(title.copies.compactMap(\.ratingKey))
            for key in keys { copyGroups[key] = keys }
        }
        return titles.map(\.item)
    }

    /// Two ids that are the same title: the same one, or copies of it on two servers.
    func isSameTitle(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard let first = PlexPlaybackSource.scopedKey(of: a), let second = PlexPlaybackSource.scopedKey(of: b) else { return false }
        return first == second || copyGroups[first]?.contains(second) == true
    }

    func isLeavingContinueWatching(_ item: MediaItem) -> Bool {
        continueWatchingPendingRemovalIds.contains { isSameTitle($0, item.id) }
    }

    // MARK: - Continue Watching, On Deck, Recently Added

    private struct ContinueWatchingPart: Sendable {
        let items: [FlixorKit.PlexMediaItem]
        let versions: Set<String>
    }

    func loadPlexContinueWatching(refreshing: Bool = false) async {
        guard FlixorCore.shared.plexServer != nil else {
            continueWatchingVersions = []
            publishContinueWatching(primary: [], showPrimaryFirst: !refreshing)
            return
        }
        await follow("continue-watching", refreshing: refreshing, fetch: { server -> [ContinueWatchingPart] in
            let result = try await server.service.getContinueWatching(bypassCache: refreshing)
            return [ContinueWatchingPart(
                items: result.items.map { $0.scoped(to: server.id, service: server.service) },
                versions: Set(result.itemsWithMultipleVersions.map { PlexRef.scopedKey($0, serverId: server.id) })
            )]
        }) { [weak self] partial in
            guard let self else { return }
            guard !partial.hasNoAnswer else {
                if !refreshing { self.continueWatchingState = .error(Self.noServerAnswered) }
                return
            }
            let parts = partial.items.map(\.item)
            let items = self.merged(parts.flatMap(\.items), order: .lastViewed).map { self.toMediaItem($0) }
            let enriched = await self.enrichWithTMDBBackdrops(items)
            guard !Task.isCancelled else { return }
            self.continueWatchingVersions = parts.reduce(into: []) { $0.formUnion($1.versions) }
            // Merges Trakt too; the row only changes if the result differs.
            self.publishContinueWatching(primary: enriched, showPrimaryFirst: !refreshing)
            print("✅ [Home] Continue Watching loaded: \(enriched.count) items from \(partial.succeeded.count) server(s)")
        }
    }

    func loadOnDeck(refreshing: Bool = false) async {
        guard FlixorCore.shared.plexServer != nil else {
            onDeckItems = []
            onDeckState = .empty
            return
        }
        await follow("on-deck", refreshing: refreshing, fetch: { server in
            try await server.service.getOnDeck().map { $0.scoped(to: server.id, service: server.service) }
        }) { [weak self] partial in
            guard let self else { return }
            guard !partial.hasNoAnswer else {
                if !refreshing { self.onDeckState = .error(Self.noServerAnswered) }
                return
            }
            let items = self.merged(partial.items.map(\.item), order: .lastViewed).map { self.toMediaItem($0) }
            self.onDeckItems = items
            self.onDeckState = items.isEmpty ? .empty : .loaded
            self.offerDefaultHero(items, rank: .onDeck)
        }
    }

    func loadRecentlyAdded(refreshing: Bool = false) async {
        guard FlixorCore.shared.plexServer != nil else {
            recentlyAddedItems = []
            recentlyAddedState = .empty
            return
        }
        await follow("recently-added", refreshing: refreshing, fetch: { server in
            try await server.service.getRecentlyAdded().map { $0.scoped(to: server.id, service: server.service) }
        }) { [weak self] partial in
            guard let self else { return }
            guard !partial.hasNoAnswer else {
                if !refreshing { self.recentlyAddedState = .error(Self.noServerAnswered) }
                return
            }
            let items = self.merged(partial.items.map(\.item), order: .added).map { self.toMediaItem($0) }
            self.recentlyAddedItems = items
            self.recentlyAddedState = items.isEmpty ? .empty : .loaded
            self.offerDefaultHero(items, rank: .recentlyAdded)
        }
    }

    // MARK: - Recently Added per library

    /// What one server added lately to one of its libraries.
    private struct RecentLibrary: Sendable {
        let key: String
        let title: String
        let type: String
        let items: [FlixorKit.PlexMediaItem]
    }

    /// "Recently Added in {library}" for each enabled library. Libraries of the same
    /// name and kind on different servers share a row, newest first, each title once.
    /// - Parameter refreshing: skips the cache (polling, a changed setting).
    func loadRecentlyAddedSections(refreshing: Bool = false) async {
        guard FlixorCore.shared.plexServer != nil else {
            recentlyAddedSections = []
            recentlyAddedPerLibraryState = .empty
            registerRecentlyAddedRows()
            return
        }
        let filter = PlexLibraryFilter(enabledKeys: UserDefaults.standard.enabledLibraryKeys)
        let groupsEpisodes = UserDefaults.standard.groupRecentlyAddedEpisodes
        // More when episodes are grouped, to account for consolidation.
        let limit = groupsEpisodes ? 30 : 20

        await follow("recently-added-libraries", refreshing: refreshing, fetch: { server -> [RecentLibrary] in
            let libraries = try await server.service.getLibraries()
                .filter { filter.shows(PlexRef.scopedKey($0.key, serverId: server.id)) }
            return await concurrentMap(libraries) { library -> RecentLibrary? in
                // A library that fails is left out; the others still show.
                guard let items = try? await server.service.getRecentlyAdded(libraryKey: library.key, bypassCache: refreshing) else { return nil }
                return RecentLibrary(
                    key: PlexRef.scopedKey(library.key, serverId: server.id),
                    title: library.title,
                    type: library.type,
                    items: items.prefix(limit).map { $0.scoped(to: server.id, service: server.service) }
                )
            }.compactMap { $0 }
        }) { [weak self] partial in
            guard let self else { return }
            guard !partial.hasNoAnswer else {
                if self.recentlyAddedSections.isEmpty {
                    self.recentlyAddedPerLibraryState = .error(Self.noServerAnswered)
                } else {
                    self.recentlyAddedPerLibraryState = .loaded
                }
                return
            }
            let sections = Self.sameNamedLibraries(partial.items).compactMap { libraries -> LibrarySection? in
                self.recentlyAddedSection(libraries, groupsEpisodes: groupsEpisodes)
            }
            let ids: ([LibrarySection]) -> [[String]] = { $0.map { [$0.id] + $0.items.map(\.id) } }
            if ids(sections) != ids(self.recentlyAddedSections) {
                self.recentlyAddedSections = sections
                print("✅ [Home] Recently Added per library: \(sections.count) sections from \(partial.succeeded.count) server(s)")
            }
            self.recentlyAddedPerLibraryState = sections.isEmpty ? .empty : .loaded
            self.registerRecentlyAddedRows()
        }
    }

    /// Libraries of one name and kind together, at most one per server in a group.
    private static func sameNamedLibraries(_ libraries: [(serverId: String, item: RecentLibrary)]) -> [[RecentLibrary]] {
        var groups: [(name: String, servers: Set<String>, libraries: [RecentLibrary])] = []
        for (serverId, library) in libraries where !library.items.isEmpty {
            let name = "\(library.type):\(library.title.trimmingCharacters(in: .whitespaces).lowercased())"
            if let index = groups.firstIndex(where: { $0.name == name && !$0.servers.contains(serverId) }) {
                groups[index].servers.insert(serverId)
                groups[index].libraries.append(library)
            } else {
                groups.append((name, [serverId], [library]))
            }
        }
        return groups.map(\.libraries)
    }

    private func recentlyAddedSection(_ libraries: [RecentLibrary], groupsEpisodes: Bool) -> LibrarySection? {
        let keys = libraries.map(\.key)
        let raw = libraries.count > 1 ? merged(libraries.flatMap(\.items), order: .added) : libraries[0].items
        let mapped = raw.map { toMediaItem($0) }
        let items = Array((groupsEpisodes ? groupEpisodesBySeries(mapped, acrossServers: libraries.count > 1) : mapped).prefix(20))
        guard !items.isEmpty else { return nil }
        let title = String(localized: "Recently Added in \(libraries[0].title)")
        let key = Self.stableKey(keys)
        return LibrarySection(
            id: "recently-added-\(key)",
            title: title,
            items: items,
            totalCount: items.count,
            libraryKey: key,
            browseContext: .plexDirectory(path: "/library/sections/\(keys.joined(separator: ","))/recentlyAdded", title: title)
        )
    }

    /// The key a shared row is known by: the home server's, so a row keeps the place
    /// and name it was given in settings when other servers join it.
    nonisolated static func stableKey(_ keys: [String]) -> String {
        keys.first { PlexRef.split($0).serverId == nil } ?? keys[0]
    }

    // MARK: - Collections

    func loadCollectionRows(refreshing: Bool = false) async {
        guard UserDefaults.standard.showCollectionRows, FlixorCore.shared.plexServer != nil else {
            serverRequests["collections"]?.cancel()
            publishCollections([])
            return
        }
        await follow("collections", refreshing: refreshing, fetch: { server in
            try await server.service.getAllCollections().map { $0.scoped(to: server.id, service: server.service) }
        }) { [weak self] partial in
            guard let self else { return }
            guard !partial.hasNoAnswer else {
                if self.collectionSections.isEmpty { self.collectionSectionsState = .error(Self.noServerAnswered) }
                return
            }
            let hidden = Set(UserDefaults.standard.hiddenCollectionKeys)
            // Largest first, hidden ones left out.
            let collections = PlexMerge.collections(partial.items)
                .filter { hidden.isDisjoint(with: $0.keys) }
                .sorted { $0.childCount > $1.childCount }
            let sections = await concurrentMap(Array(collections.prefix(5))) { collection -> LibrarySection? in
                // A failed collection is left out; the others still show.
                guard let items = try? await APIClient.shared.plexCollectionItems(keys: collection.keys, size: 15), !items.isEmpty else { return nil }
                return LibrarySection(
                    id: "collection-\(Self.stableKey(collection.keys))",
                    title: collection.title,
                    items: items.prefix(15).map { self.toMediaItem($0) },
                    totalCount: max(collection.childCount, items.count),
                    libraryKey: nil,
                    browseContext: .plexCollection(ratingKey: collection.keys.joined(separator: ","), title: collection.title),
                    isCollection: true
                )
            }.compactMap { $0 }
            guard !Task.isCancelled else { return }
            self.publishCollections(sections)
        }
    }

    // MARK: - Genres

    /// Each genre row draws on the first enabled movie (or show) library of every server.
    func fetchGenreSections() async -> [LibrarySection] {
        guard FlixorCore.shared.plexServer != nil else { return [] }
        let genreRows: [(label: String, type: String, genre: String)] = [
            (String(localized: "TV Shows - Children"), "show", "Children"),
            (String(localized: "Movie - Music"), "movie", "Music"),
            (String(localized: "Movies - Documentary"), "movie", "Documentary"),
            (String(localized: "Movies - History"), "movie", "History"),
            (String(localized: "TV Shows - Reality"), "show", "Reality"),
            (String(localized: "Movies - Drama"), "movie", "Drama"),
            (String(localized: "TV Shows - Suspense"), "show", "Suspense"),
            (String(localized: "Movies - Animation"), "movie", "Animation"),
        ]
        let filter = PlexLibraryFilter(enabledKeys: UserDefaults.standard.enabledLibraryKeys)
        let partial = await FlixorCore.shared.plexPool.settled { server in
            try await server.service.getLibraries().filter { filter.shows(PlexRef.scopedKey($0.key, serverId: server.id)) }
        }
        var libraries: [String: [String]] = [:]
        for (serverId, list) in partial.lists {
            for type in ["movie", "show"] {
                guard let library = list.first(where: { $0.type == type }) else { continue }
                libraries[type, default: []].append(PlexRef.scopedKey(library.key, serverId: serverId))
            }
        }
        // Servers in the viewer's order.
        let rank: (String) -> Int = { key in
            partial.order.firstIndex(of: PlexRef.split(key).serverId ?? PlexRef.homeServerId ?? "") ?? .max
        }
        return await concurrentMap(genreRows) { row -> LibrarySection? in
            let keys = (libraries[row.type] ?? []).sorted { rank($0) < rank($1) }
            guard !keys.isEmpty else { return nil }
            let sources = Dictionary(keys.map { (PlexRef.split($0).serverId ?? PlexRef.homeServerId ?? "", PlexRef.split($0).ratingKey) }) { first, _ in first }
            let titles = await APIClient.shared.plexMergedTitles { (server: PlexServerHandle) in
                guard let key = sources[server.id] else { return [] }
                return try await server.service.getLibraryItems(key: key, limit: 20, genre: row.genre)
            }
            let items = titles.map { self.toMediaItem($0.item) }
            guard !items.isEmpty else { return nil }
            return LibrarySection(
                id: "genre-\(row.genre.lowercased())",
                title: row.label,
                items: Array(items.prefix(12)),
                totalCount: items.count,
                libraryKey: Self.stableKey(keys),
                browseContext: .plexDirectory(path: "/library/sections/\(keys.joined(separator: ","))/all?genre=\(row.genre)", title: row.label)
            )
        }.compactMap { $0 }
    }

    static var noServerAnswered: String { String(localized: "No Plex server answered") }
}

private extension PlexPartial {
    /// Servers were asked and none answered. (With every server switched off none is asked.)
    var hasNoAnswer: Bool { succeeded.isEmpty && !order.isEmpty }
}

/// Runs `transform` over `items`, at most `limit` at a time, results in input order.
func concurrentMap<T: Sendable, R: Sendable>(
    _ items: [T],
    limit: Int = 6,
    _ transform: @escaping @Sendable (T) async -> R
) async -> [R] {
    var results = [R?](repeating: nil, count: items.count)
    await withTaskGroup(of: (Int, R).self) { group in
        var next = 0
        func add() {
            guard next < items.count else { return }
            let index = next
            group.addTask { (index, await transform(items[index])) }
            next += 1
        }
        for _ in 0..<limit { add() }
        while let (index, value) = await group.next() {
            results[index] = value
            add()
        }
    }
    return results.compactMap { $0 }
}
