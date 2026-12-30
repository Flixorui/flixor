import Foundation
import FlixorKit

struct HomeSection: Identifiable {
    let id: String
    let title: String
    let items: [MediaItem]
}

enum HomeSectionLoadState: Equatable {
    case idle
    case loading
    case loaded
    case empty
    case error(String)
}

// MARK: - Trakt Models
struct TraktIDs: Codable { let tmdb: Int?; let trakt: Int?; let imdb: String?; let tvdb: Int? }
struct TraktMedia: Codable { let title: String?; let year: Int?; let ids: TraktIDs }

@MainActor
final class TVHomeViewModel: ObservableObject {
    @Published var billboardItems: [MediaItem] = []
    @Published var continueWatching: [MediaItem] = []
    @Published var onDeck: [MediaItem] = []
    @Published var recentlyAddedSections: [HomeSection] = []
    @Published var collectionSections: [HomeSection] = []
    @Published var additionalSections: [HomeSection] = []
    @Published var isLoading = true
    @Published var error: String?
    @Published var billboardUltraBlurColors: UltraBlurColors?
    @Published var continueWatchingState: HomeSectionLoadState = .idle
    @Published var onDeckState: HomeSectionLoadState = .idle
    @Published var recentlyAddedState: HomeSectionLoadState = .idle
    @Published var collectionRowsState: HomeSectionLoadState = .idle
    @Published var extraSectionsState: HomeSectionLoadState = .idle

    private var loadTask: Task<Void, Never>?
    private var dynamicPollingTask: Task<Void, Never>?
    private var additionalSectionsTask: Task<Void, Never>?
    private var logoEnrichmentTask: Task<Void, Never>?
    private var ultraBlurTask: Task<Void, Never>?
    private var ultraBlurColorCache: [String: UltraBlurColors] = [:]
    private var resolvedPlexLogoCache: [String: String] = [:]
    private var attemptedPlexLogoKeys: Set<String> = []
    private var resolvedPreviewTrailerCache: [String: TVTrailer] = [:]
    private var previewTrailerTasks: [String: Task<TVTrailer?, Never>] = [:]
    private var attemptedPreviewTrailerKeys: Set<String> = []
    private var hasLoadedOnce = false
    private var isRefreshingDynamicSections = false
    /// Requests still waiting for a slower Plex server, by row (see `follow`).
    private var fillInTasks: [String: Task<Void, Never>] = [:]
    /// Every copy of a merged card, by any copy's id: when a late server brings a better copy, the
    /// card's id changes and Home finds the focused card again through this (`sameTitle`).
    private var copyGroups: [String: Set<String>] = [:]
    private let profileSettings = TVProfileSettings.shared
    private let dynamicPollingIntervalSeconds: TimeInterval = 45

    // Default colors for row sections
    static let defaultRowColors = UltraBlurColors(
        topLeft: "3d1813",
        topRight: "1c2628",
        bottomRight: "55231f",
        bottomLeft: "4d1e1a"
    )

    var homeSections: [TVHomeSectionDescriptor] {
        var sections: [TVHomeSectionDescriptor] = []

        if profileSettings.showContinueWatching, !continueWatching.isEmpty {
            sections.append(
                TVHomeSectionDescriptor(
                    id: "continue-watching",
                    title: "Continue Watching",
                    items: continueWatching,
                    supportsSeeAll: false,
                    browseContext: .continueWatching,
                    heroEligible: true,
                    preferredRowKind: profileSettings.continueWatchingCardShape == .landscape ? .landscape : .poster,
                    usesContinueWatchingStyle: true
                )
            )
        }

        if profileSettings.showWatchlist,
           let myList = additionalSections.first(where: { $0.id == "plex-watchlist" || $0.id == "combined-watchlist" }),
           !myList.items.isEmpty {
            sections.append(
                TVHomeSectionDescriptor(
                    id: myList.id,
                    title: "My List",
                    items: myList.items,
                    supportsSeeAll: true,
                    browseContext: .watchlist,
                    heroEligible: true
                )
            )
        }

        sections.append(contentsOf: recentlyAddedSections.compactMap { section in
            guard !section.items.isEmpty else { return nil }
            let libraryKey = section.id.replacingOccurrences(of: "recently-added-", with: "")
            return TVHomeSectionDescriptor(
                id: section.id,
                title: section.title,
                items: section.items,
                supportsSeeAll: true,
                browseContext: .recentlyAdded(libraryKey: libraryKey),
                heroEligible: true
            )
        })

        if profileSettings.showCollectionRows {
            sections.append(contentsOf: collectionSections.compactMap { section in
                guard !section.items.isEmpty else { return nil }
                let collectionID = section.id.replacingOccurrences(of: "collection-", with: "")
                return TVHomeSectionDescriptor(
                    id: section.id,
                    title: section.title,
                    items: section.items,
                    supportsSeeAll: true,
                    browseContext: .collection(id: collectionID),
                    heroEligible: true
                )
            })
        }

        if let popular = additionalSections.first(where: { $0.id == "tmdb-popular-movies" }),
           !popular.items.isEmpty {
            sections.append(
                TVHomeSectionDescriptor(
                    id: popular.id,
                    title: "Popular on Plex",
                    items: popular.items,
                    supportsSeeAll: true,
                    browseContext: .tmdbPopular,
                    heroEligible: true
                )
            )
        }

        if let trending = additionalSections.first(where: { $0.id == "tmdb-trending" }),
           !trending.items.isEmpty {
            sections.append(
                TVHomeSectionDescriptor(
                    id: trending.id,
                    title: "Trending Now",
                    items: trending.items,
                    supportsSeeAll: true,
                    browseContext: .tmdbTrending,
                    heroEligible: true
                )
            )
        }

        if profileSettings.showOnDeckRow, !onDeck.isEmpty {
            sections.append(
                TVHomeSectionDescriptor(
                    id: "on-deck",
                    title: "On Deck",
                    items: onDeck,
                    supportsSeeAll: false,
                    browseContext: .onDeck,
                    heroEligible: true,
                    preferredRowKind: effectiveDefaultRowKind
                )
            )
        }

        let reservedIDs = Set(["plex-watchlist", "combined-watchlist", "tmdb-popular-movies", "tmdb-trending"])
        sections.append(contentsOf: additionalSections.compactMap { section in
            guard !reservedIDs.contains(section.id), !section.items.isEmpty else { return nil }
            let browseContext: TVBrowseContext?
            if section.id.hasPrefix("trakt-") {
                browseContext = .traktList(id: section.id)
            } else {
                browseContext = .custom(id: section.id)
            }

            return TVHomeSectionDescriptor(
                id: section.id,
                title: section.title,
                items: section.items,
                supportsSeeAll: browseContext != nil,
                browseContext: browseContext,
                heroEligible: !section.id.hasPrefix("genre-")
            )
        })

        return sections
    }

    var heroSourceOptions: [TVLayoutSourceOption] {
        homeSections.map {
            TVLayoutSourceOption(
                id: $0.id,
                title: $0.title,
                subtitle: $0.heroEligible ? "Allow this section to drive the hero" : "This section stays rail-only"
            )
        }
    }

    func heroItems(for selectedSourceIDs: [String]) -> [MediaItem] {
        if !selectedSourceIDs.isEmpty {
            let selected = homeSections.filter { selectedSourceIDs.contains($0.id) && $0.heroEligible }
            let items = deduplicatedHeroItems(from: selected.flatMap(\.items))
            if !items.isEmpty {
                return items
            }
        }

        if !billboardItems.isEmpty {
            return Array(billboardItems.prefix(5))
        }

        let fallback = deduplicatedHeroItems(from: homeSections.filter(\.heroEligible).flatMap(\.items))
        return Array(fallback.prefix(5))
    }

    func removeContinueWatching(_ item: MediaItem) async {
        continueWatching.removeAll { $0.id == item.id }
        continueWatchingState = continueWatching.isEmpty ? .empty : .loaded

        // On every server that holds a copy of the card (each id says which server), or the title
        // comes back from the other one at the next refresh.
        for id in (copyGroups[PlexRef.prefixed(item.id)] ?? copyGroups[item.id] ?? [item.id]).sorted() {
            guard let target = try? APIClient.shared.plexTarget(id), !target.key.isEmpty else { continue }
            do {
                try await target.service.updateTimeline(
                    ratingKey: target.key,
                    state: "stopped",
                    timeMs: 0,
                    durationMs: max(item.duration ?? 1, 1)
                )
            } catch {
                #if DEBUG
                print("⚠️ [Home] Failed to clear continue watching state for \(id): \(error)")
                #endif
            }
        }
    }

    func loadIfNeeded() async {
        if hasLoadedOnce,
           (!continueWatching.isEmpty || !onDeck.isEmpty || !recentlyAddedSections.isEmpty || !additionalSections.isEmpty || !collectionSections.isEmpty) {
            return
        }
        await load()
    }

    private var effectiveDefaultRowKind: TVRowCardKind {
        if profileSettings.homeLayoutMode == .modern, profileSettings.modernLandscapePostersEnabled {
            return .landscape
        }
        return profileSettings.defaultRailCardShape == .landscape ? .landscape : .poster
    }

    private func deduplicatedHeroItems(from items: [MediaItem]) -> [MediaItem] {
        var seen = Set<String>()
        var ordered: [MediaItem] = []

        for item in items {
            if seen.insert(item.id).inserted {
                ordered.append(item)
            }
            if ordered.count == 5 {
                break
            }
        }

        return ordered
    }

    func load() async {
        // Prevent duplicate loads and await the in-flight refresh.
        if let inFlight = loadTask {
            await inFlight.value
            return
        }

        additionalSectionsTask?.cancel()
        logoEnrichmentTask?.cancel()

        isLoading = true
        error = nil
        continueWatchingState = .loading
        onDeckState = .loading
        recentlyAddedState = .loading
        collectionRowsState = .loading
        extraSectionsState = .loading

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await self.performLoad()
        }
        loadTask = task
        await task.value
    }

    func startDynamicSectionPolling() {
        guard dynamicPollingTask == nil else { return }
        dynamicPollingTask = Task { [weak self] in
            guard let self else { return }
            while !Task.isCancelled {
                let interval = max(dynamicPollingIntervalSeconds, 15)
                let sleepNanos = UInt64(interval * 1_000_000_000)
                try? await Task.sleep(nanoseconds: sleepNanos)
                guard !Task.isCancelled else { break }
                await self.refreshDynamicHomeSections()
            }
        }
    }

    func stopDynamicSectionPolling() {
        dynamicPollingTask?.cancel()
        dynamicPollingTask = nil
    }

    func refreshDynamicHomeSections() async {
        if loadTask != nil || isLoading || isRefreshingDynamicSections {
            return
        }

        isRefreshingDynamicSections = true
        defer { isRefreshingDynamicSections = false }

        async let continueWatchingDone: Void = loadContinueWatching()
        async let recentlyAddedDone: Void = loadRecentlyAdded()
        _ = await (continueWatchingDone, recentlyAddedDone)
        let continueItems = continueWatching
        let recentlyAddedRows = recentlyAddedSections

        if billboardItems.isEmpty {
            if !continueItems.isEmpty {
                billboardItems = Array(continueItems.prefix(5))
            } else if let firstRecent = recentlyAddedRows.first, !firstRecent.items.isEmpty {
                billboardItems = Array(firstRecent.items.prefix(5))
            }
        }

        scheduleDeferredLogoEnrichment()
    }

    private func performLoad() async {
        defer {
            isLoading = false
            loadTask = nil
        }

        // Servers that connect while this load waits (the others, a moment after launch) start a new one.
        watchServers()
        // Each row shows what the quick servers hold and is filled in when a slower one answers.
        async let continueWatchingDone: Void = loadContinueWatching()
        async let onDeckDone: Void = loadOnDeck()
        async let recentlyAddedDone: Void = loadRecentlyAdded()
        async let collectionRowsDone: Void = loadCollectionRows()
        _ = await (continueWatchingDone, onDeckDone, recentlyAddedDone, collectionRowsDone)

        let continueItems = continueWatching
        let onDeckItems = onDeck
        let recentlyAddedRows = recentlyAddedSections

        if billboardItems.isEmpty {
            if !continueItems.isEmpty {
                billboardItems = Array(continueItems.prefix(5))
            } else if !onDeckItems.isEmpty {
                billboardItems = Array(onDeckItems.prefix(5))
            } else if let firstRecent = recentlyAddedRows.first, !firstRecent.items.isEmpty {
                billboardItems = Array(firstRecent.items.prefix(5))
            }
        }

        hasLoadedOnce = true
        scheduleDeferredLogoEnrichment()

        additionalSectionsTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let sections = await self.fetchAdditionalSections()
            guard !Task.isCancelled else { return }
            self.additionalSections = sections
            self.extraSectionsState = sections.isEmpty ? .empty : .loaded
            if self.billboardItems.isEmpty,
               let firstNonEmpty = sections.first(where: { !$0.items.isEmpty }) {
                self.billboardItems = Array(firstNonEmpty.items.prefix(3))
            }
            self.scheduleDeferredLogoEnrichment()
        }
    }

    // MARK: - Plex rows from every server

    private var poolWatch: Task<Void, Never>?

    /// Plex rows are loaded again when a server joins or leaves (the others connect a moment after
    /// launch; one is switched off in Settings; one comes back).
    private func watchServers() {
        guard poolWatch == nil else { return }
        poolWatch = Task { @MainActor [weak self] in
            var last = FlixorCore.shared.plexPool.generation
            for await generation in FlixorCore.shared.plexPool.$generation.values {
                guard generation != last else { continue }
                last = generation
                // Several servers connect within the same moment: one reload for all of them.
                try? await Task.sleep(nanoseconds: 400_000_000)
                guard let self, !Task.isCancelled else { return }
                guard FlixorCore.shared.plexPool.generation == generation else { continue }
                #if DEBUG
                print("[Home] servers changed: loading the Plex rows again")
                #endif
                async let continueDone: Void = self.loadContinueWatching()
                async let onDeckDone: Void = self.loadOnDeck()
                async let recentDone: Void = self.loadRecentlyAdded()
                async let collectionsDone: Void = self.loadCollectionRows()
                _ = await (continueDone, onDeckDone, recentDone, collectionsDone)
                self.scheduleDeferredLogoEnrichment()
            }
        }
    }

    /// Sends one request to every connected Plex server and hands `apply` what has arrived: first what
    /// the quick servers hold (this returns then), and again each time a slower server answers.
    /// Asking again for the same `row` drops what the earlier request was still waiting for.
    private func follow<Item: Sendable>(
        _ row: String,
        fetch: @escaping @Sendable (PlexServerHandle) async throws -> [Item],
        apply: @escaping @MainActor (PlexPartial<Item>, _ isFillIn: Bool) async -> Void
    ) async {
        fillInTasks[row]?.cancel()
        let stream = FlixorCore.shared.plexPool.stream(fetch)
        await withCheckedContinuation { (first: CheckedContinuation<Void, Never>) in
            fillInTasks[row] = Task { @MainActor in
                var shown = false
                for await partial in stream {
                    guard !Task.isCancelled else { break }
                    // Nothing yet from anyone (all servers past the soft deadline): keep waiting.
                    guard partial.isComplete || !partial.succeeded.isEmpty else { continue }
                    await apply(partial, shown)
                    if !shown {
                        shown = true
                        first.resume()
                    } else {
                        #if DEBUG
                        print("[Home] \(row): filled in, \(partial.succeeded.count) of \(partial.order.count) servers answered")
                        #endif
                    }
                }
                if !shown { first.resume() }
            }
        }
    }

    /// The same title on several servers as one card (its best copy), remembering the copies.
    private func merged(_ items: [FlixorKit.PlexMediaItem], order: PlexMerge.Order) -> [FlixorKit.PlexMediaItem] {
        let titles = PlexMerge.merge(items, order: order, facts: FlixorCore.shared.plexPool.factsSnapshot)
        for title in titles where title.copies.count > 1 {
            let ids = Set(title.copies.compactMap(\.ratingKey).map { PlexRef.prefixed($0) })
            for id in ids { copyGroups[id] = ids }
            #if DEBUG
            StagePlexNotes.noteCopies(title)
            #endif
        }
        return titles.map(\.item)
    }

    /// Two card ids that are the same title: the same id, or copies of it on two servers.
    func sameTitle(_ a: String, _ b: String) -> Bool {
        a == b || copyGroups[a]?.contains(b) == true
    }

    private func loadContinueWatching() async {
        guard FlixorCore.shared.plexServer != nil else {
            continueWatching = []
            continueWatchingState = .empty
            return
        }
        await follow("continue", fetch: { server in
            try await server.service.getContinueWatching().items.map { $0.scoped(to: server.id, service: server.service) }
        }) { [weak self] partial, isFillIn in
            guard let self else { return }
            let items = self.merged(partial.items.map(\.item), order: .lastViewed)
                .map { APIClient.shared.mediaItemFull($0).toMediaItem() }
            self.continueWatching = Array(items.prefix(12))
            self.continueWatchingState = items.isEmpty ? .empty : .loaded
            if isFillIn { self.scheduleDeferredLogoEnrichment() }
        }
    }

    private func loadOnDeck() async {
        guard FlixorCore.shared.plexServer != nil else {
            onDeck = []
            onDeckState = .error("No Plex server connected")
            return
        }
        await follow("ondeck", fetch: { server in
            try await server.service.getOnDeck().map { $0.scoped(to: server.id, service: server.service) }
        }) { [weak self] partial, isFillIn in
            guard let self else { return }
            let items = self.merged(partial.items.map(\.item), order: .lastViewed)
                .map { APIClient.shared.mediaItemFull($0).toMediaItem() }
            self.onDeck = Array(items.prefix(12))
            self.onDeckState = items.isEmpty ? (partial.succeeded.isEmpty ? .error("No Plex server answered") : .empty) : .loaded
            if isFillIn { self.scheduleDeferredLogoEnrichment() }
        }
    }

    /// What one server added lately to one of its libraries.
    private struct RecentLibrary: Sendable {
        let key: String
        let title: String
        let type: String
        let items: [FlixorKit.PlexMediaItem]
    }

    /// One "recently added" row per library. Libraries of the same name and kind on different servers
    /// share a row, newest first, the same title once.
    private func loadRecentlyAdded() async {
        guard FlixorCore.shared.plexServer != nil else {
            recentlyAddedSections = []
            recentlyAddedState = .error("No Plex server connected")
            return
        }
        let filter = PlexLibraryFilter(enabledKeys: profileSettings.enabledLibraryKeys)
        let shouldGroupEpisodes = profileSettings.groupRecentlyAddedEpisodes
        let limit = shouldGroupEpisodes ? 40 : 24
        await follow("recent", fetch: { server in
            var rows: [RecentLibrary] = []
            for library in try await server.service.getLibraries() where library.type == "movie" || library.type == "show" {
                let key = PlexRef.scopedKey(library.key, serverId: server.id)
                guard filter.shows(key) else { continue }
                guard let page = try? await server.service.getLibraryItemsWithPagination(
                    key: library.key, type: library.type == "movie" ? 1 : 2, sort: "addedAt:desc", limit: limit, offset: 0
                ) else { continue }
                rows.append(RecentLibrary(key: key, title: library.title, type: library.type,
                                          items: page.items.map { $0.scoped(to: server.id, service: server.service) }))
            }
            return rows
        }) { [weak self] partial, isFillIn in
            guard let self else { return }
            // Libraries of one name and kind, at most one per server in a row.
            var groups: [(name: String, servers: Set<String>, libraries: [RecentLibrary])] = []
            for entry in partial.items {
                let name = "\(entry.item.type):\(entry.item.title.trimmingCharacters(in: .whitespaces).lowercased())"
                if let index = groups.firstIndex(where: { $0.name == name && !$0.servers.contains(entry.serverId) }) {
                    groups[index].servers.insert(entry.serverId)
                    groups[index].libraries.append(entry.item)
                } else {
                    groups.append((name, [entry.serverId], [entry.item]))
                }
            }
            let sections = groups.compactMap { group -> HomeSection? in
                let raw = group.libraries.count > 1
                    ? self.merged(group.libraries.flatMap(\.items), order: .added)
                    : group.libraries[0].items
                let mapped = raw.map(self.mapRecentPlexMedia)
                let items = shouldGroupEpisodes ? self.groupEpisodesBySeries(mapped) : mapped
                guard !items.isEmpty else { return nil }
                return HomeSection(id: "recent-\(group.libraries[0].key)", title: group.libraries[0].title, items: Array(items.prefix(12)))
            }
            self.recentlyAddedSections = sections
            self.recentlyAddedState = sections.isEmpty ? (partial.succeeded.isEmpty ? .error("No Plex server answered") : .empty) : .loaded
            if isFillIn { self.scheduleDeferredLogoEnrichment() }
        }
    }

    /// Collection rows: every server's collections, one of the same name on two servers as one row.
    private func loadCollectionRows() async {
        guard profileSettings.showCollectionRows, FlixorCore.shared.plexServer != nil else {
            collectionSections = []
            collectionRowsState = .empty
            return
        }
        await follow("collections", fetch: { server in
            try await server.service.getAllCollections().map { $0.scoped(to: server.id, service: server.service) }
        }) { [weak self] partial, isFillIn in
            guard let self else { return }
            let hidden = Set(self.profileSettings.hiddenCollectionKeys)
            let collections = PlexMerge.collections(partial.items)
                .filter { $0.childCount > 0 && hidden.isDisjoint(with: $0.keys) }
                .sorted { $0.childCount > $1.childCount }
            var sections: [HomeSection] = []
            for collection in collections.prefix(5) {
                guard let items = try? await APIClient.shared.plexCollectionItems(keys: collection.keys, size: 15), !items.isEmpty else { continue }
                sections.append(HomeSection(id: "collection-\(collection.id)", title: collection.title,
                                            items: Array(items.map(self.mapCorePlexMedia).prefix(12))))
            }
            guard !Task.isCancelled else { return }
            self.collectionSections = sections
            self.collectionRowsState = sections.isEmpty ? (partial.succeeded.isEmpty ? .error("No Plex server answered") : .empty) : .loaded
            if isFillIn { self.scheduleDeferredLogoEnrichment() }
        }
    }

    private func fetchAdditionalSections() async -> [HomeSection] {
        var ordered: [HomeSection] = []
        var staticRows: [String: HomeSection] = [:]
        var traktRows: [String: HomeSection] = [:]

        if !profileSettings.discoveryDisabled, profileSettings.showPlexPopular,
           let popularMoviesSection = await fetchTMDBPopularMoviesSection() {
            staticRows["Popular on Plex"] = popularMoviesSection
        }
        if !profileSettings.discoveryDisabled, profileSettings.showTrendingRows,
           let trendingSection = await fetchTMDBTrendingSection() {
            staticRows["Trending Now"] = trendingSection
        }
        if profileSettings.showWatchlist,
           let watchlistSection = await fetchCombinedWatchlistSection() {
            staticRows["Watchlist"] = watchlistSection
        }

        do {
            let genreSections = try await fetchGenreSections()
            for section in genreSections {
                staticRows[section.title] = section
            }
        } catch {}

        if !profileSettings.discoveryDisabled, profileSettings.showTraktRows {
            do {
                for section in try await fetchTraktSections() {
                    traktRows[section.title] = section
                }
            } catch {}
        }

        func append(_ title: String, from source: [String: HomeSection]) {
            if let section = source[title], !section.items.isEmpty {
                ordered.append(section)
            }
        }

        append("Popular on Plex", from: staticRows)
        append("Trending Now", from: staticRows)
        append("Watchlist", from: staticRows)

        let desiredGenres = [
            "TV Shows - Children",
            "Movie - Music",
            "Movies - Documentary",
            "Movies - History",
            "TV Shows - Reality",
            "Movies - Drama",
            "TV Shows - Suspense",
            "Movies - Animation",
        ]
        for label in desiredGenres {
            append(label, from: staticRows)
        }

        let desiredTrakt = [
            "Trending Movies on Trakt",
            "Trending TV Shows on Trakt",
            "Your Trakt Watchlist",
            "Recently Watched",
            "Recommended for You",
            "Popular TV Shows on Trakt",
        ]
        for label in desiredTrakt {
            append(label, from: traktRows)
        }

        return ordered
    }

    // MARK: - Fetch Methods

    private func groupEpisodesBySeries(_ items: [MediaItem]) -> [MediaItem] {
        var result: [MediaItem] = []
        var seenSeriesKeys = Set<String>()
        var seriesEpisodeCounts: [String: Int] = [:]

        func seriesKey(for item: MediaItem) -> String? {
            if let key = item.parentRatingKey, !key.isEmpty {
                return key
            }
            if let title = item.grandparentTitle, !title.isEmpty {
                return "series-title:\(title.lowercased())"
            }
            return nil
        }

        for item in items where item.type == "episode" {
            if let key = seriesKey(for: item) {
                seriesEpisodeCounts[key, default: 0] += 1
            }
        }

        for item in items {
            guard item.type == "episode", let key = seriesKey(for: item) else {
                result.append(item)
                continue
            }

            if seenSeriesKeys.contains(key) {
                continue
            }
            seenSeriesKeys.insert(key)

            let episodeCount = seriesEpisodeCounts[key] ?? 1
            let seriesId: String
            if let parent = item.parentRatingKey, !parent.isEmpty {
                seriesId = PlexRef.prefixed(parent)
            } else {
                seriesId = item.id
            }

            let seriesItem = MediaItem(
                id: seriesId,
                title: item.grandparentTitle ?? item.title,
                type: "show",
                thumb: item.grandparentThumb ?? item.thumb,
                art: item.grandparentArt ?? item.art,
                logo: item.logo,
                year: item.year,
                rating: item.rating,
                duration: nil,
                viewOffset: nil,
                summary: episodeCount > 1 ? "\(episodeCount) new episodes" : "1 new episode",
                grandparentTitle: nil,
                grandparentThumb: nil,
                grandparentArt: nil,
                parentIndex: nil,
                index: nil,
                parentRatingKey: nil,
                parentTitle: nil,
                leafCount: episodeCount,
                viewedLeafCount: nil
            )
            result.append(seriesItem)
        }

        return result
    }

    // MARK: - Additional Sections

    private func fetchTMDBTrendingSection() async -> HomeSection? {
        do {
            let response = try await APIClient.shared.getTMDBTrending(mediaType: "tv", timeWindow: "week")

            // Fetch items with logos
            var items: [MediaItem] = []
            await withTaskGroup(of: MediaItem?.self) { group in
                for result in response.results.prefix(12) {
                    group.addTask {
                        TitleReleases.note("tv", result.id, result.first_air_date)
                        let logo = try? await self.fetchTMDBLogo(mediaType: "tv", id: result.id)
                        return MediaItem(
                            id: "tmdb:tv:\(result.id)",
                            title: result.name ?? result.title ?? "Untitled",
                            type: "show",
                            thumb: await ImageService.shared.tmdbImageURL(path: result.poster_path, size: .w500)?.absoluteString,
                            art: await ImageService.shared.tmdbImageURL(path: result.backdrop_path, size: .original)?.absoluteString,
                            logo: logo,
                            year: nil, rating: nil, duration: nil, viewOffset: nil, summary: nil,
                            grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil,
                            parentIndex: nil, index: nil
                        )
                    }
                }
                for await maybe in group { if let m = maybe { items.append(m) } }
            }

            return HomeSection(id: "tmdb-trending", title: "Trending Now", items: items)
        } catch { return nil }
    }

    private func fetchTMDBPopularMoviesSection() async -> HomeSection? {
        do {
            let response = try await APIClient.shared.getTMDBTrending(mediaType: "movie", timeWindow: "week")

            // Fetch items with logos
            var items: [MediaItem] = []
            await withTaskGroup(of: MediaItem?.self) { group in
                for result in response.results.prefix(12) {
                    group.addTask {
                        TitleReleases.note("movie", result.id, result.release_date)
                        let logo = try? await self.fetchTMDBLogo(mediaType: "movie", id: result.id)
                        return MediaItem(
                            id: "tmdb:movie:\(result.id)",
                            title: result.title ?? result.name ?? "Untitled",
                            type: "movie",
                            thumb: await ImageService.shared.tmdbImageURL(path: result.poster_path, size: .w500)?.absoluteString,
                            art: await ImageService.shared.tmdbImageURL(path: result.backdrop_path, size: .original)?.absoluteString,
                            logo: logo,
                            year: nil, rating: nil, duration: nil, viewOffset: nil, summary: nil,
                            grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil,
                            parentIndex: nil, index: nil
                        )
                    }
                }
                for await maybe in group { if let m = maybe { items.append(m) } }
            }

            return HomeSection(id: "tmdb-popular-movies", title: "Popular on Plex", items: items)
        } catch { return nil }
    }

    private func fetchCombinedWatchlistSection() async -> HomeSection? {
        var deduped: [String: MediaItem] = [:]

        if let envelope = try? await APIClient.shared.getPlexTvWatchlist() {
            let metadata = envelope.MediaContainer.Metadata ?? []
            for item in metadata.prefix(24) {
                let baseItem = item.toMediaItem()
                let outId = item.tmdbGuid ?? baseItem.id
                deduped[outId] = copy(baseItem, id: outId)
            }
        }

        if let traktItems = try? await fetchTraktWatchlist() {
            for item in traktItems {
                deduped[item.id] = deduped[item.id] ?? item
            }
        }

        let values = Array(deduped.values)
        guard !values.isEmpty else { return nil }
        return HomeSection(id: "plex-watchlist", title: "Watchlist", items: Array(values.prefix(12)))
    }

    private func scheduleDeferredLogoEnrichment() {
        logoEnrichmentTask?.cancel()
        let continueSnapshot = continueWatching
        let onDeckSnapshot = onDeck
        let recentSnapshot = recentlyAddedSections
        let collectionsSnapshot = collectionSections
        let additionalSnapshot = additionalSections

        logoEnrichmentTask = Task { @MainActor [weak self] in
            guard let self else { return }
            async let continueTask = self.enrichVisibleLogos(in: continueSnapshot, eagerCount: 12)
            async let onDeckTask = self.enrichVisibleLogos(in: onDeckSnapshot, eagerCount: 12)
            async let recentTask = self.enrichSectionLogos(in: recentSnapshot, eagerCount: 12)
            async let collectionTask = self.enrichSectionLogos(in: collectionsSnapshot, eagerCount: 12)
            async let additionalTask = self.enrichSectionLogos(in: additionalSnapshot, eagerCount: 12)
            let (enrichedContinue, enrichedOnDeck, enrichedRecent, enrichedCollections, enrichedAdditional) = await (continueTask, onDeckTask, recentTask, collectionTask, additionalTask)
            guard !Task.isCancelled else { return }
            continueWatching = enrichedContinue
            onDeck = enrichedOnDeck
            recentlyAddedSections = enrichedRecent
            collectionSections = enrichedCollections
            additionalSections = enrichedAdditional

            if let currentBillboard = billboardItems.first {
                if let fromContinue = enrichedContinue.first(where: { $0.id == currentBillboard.id }) {
                    billboardItems[0] = fromContinue
                } else if let fromOnDeck = enrichedOnDeck.first(where: { $0.id == currentBillboard.id }) {
                    billboardItems[0] = fromOnDeck
                } else if let fromRecent = enrichedRecent.flatMap(\.items).first(where: { $0.id == currentBillboard.id }) {
                    billboardItems[0] = fromRecent
                } else if let fromCollection = enrichedCollections.flatMap(\.items).first(where: { $0.id == currentBillboard.id }) {
                    billboardItems[0] = fromCollection
                } else {
                    for section in enrichedAdditional {
                        if let fromAdditional = section.items.first(where: { $0.id == currentBillboard.id }) {
                            billboardItems[0] = fromAdditional
                            break
                        }
                    }
                }
            }
        }
    }

    private func enrichSectionLogos(in sections: [HomeSection], eagerCount: Int) async -> [HomeSection] {
        guard !sections.isEmpty else { return sections }
        var updatedSections = sections

        for index in sections.indices {
            let section = sections[index]
            // Focus enrichment effort on Plex-backed rows.
            let isPlexBackedSection = section.id.hasPrefix("genre-")
                || section.id.hasPrefix("plex-")
                || section.id.hasPrefix("recent-")
                || section.id.hasPrefix("collection-")
            guard isPlexBackedSection else { continue }
            let enrichedItems = await enrichVisibleLogos(in: section.items, eagerCount: eagerCount)
            updatedSections[index] = HomeSection(
                id: section.id,
                title: section.title,
                items: enrichedItems
            )
        }
        return updatedSections
    }

    private func enrichVisibleLogos(in items: [MediaItem], eagerCount: Int) async -> [MediaItem] {
        guard !items.isEmpty else { return items }
        let limit = min(eagerCount, items.count)
        var updated = items

        await withTaskGroup(of: (Int, String?).self) { group in
            for idx in 0..<limit {
                let item = items[idx]
                guard item.logo?.isEmpty != false else { continue }
                group.addTask {
                    let logo = try? await self.resolveTMDBLogoForPlexItem(item)
                    return (idx, logo)
                }
            }

            for await (idx, logo) in group {
                guard let logo else { continue }
                updated[idx] = copy(updated[idx], logo: logo)
            }
        }

        return updated
    }

    private func cacheKeyForPlexLogoLookup(_ item: MediaItem) -> String? {
        if item.id.hasPrefix("tmdb:") || item.id.hasPrefix("trakt:") {
            return nil
        }

        let normalizedId: String
        if PlexRef.isPlex(item.id) {
            normalizedId = item.id
        } else {
            normalizedId = PlexRef.id(ratingKey: item.id)
        }
        return normalizedId
    }

    private func normalizedPreviewTrailerCacheKey(for item: MediaItem) -> String {
        if PlexRef.isPlex(item.id) || item.id.hasPrefix("tmdb:") || item.id.hasPrefix("trakt:") {
            return item.id
        }
        return PlexRef.id(ratingKey: item.id)
    }

    private func copy(_ item: MediaItem, id: String? = nil, logo: String? = nil) -> MediaItem {
        MediaItem(
            id: id ?? item.id,
            title: item.title,
            type: item.type,
            thumb: item.thumb,
            art: item.art,
            logo: logo ?? item.logo,
            year: item.year,
            rating: item.rating,
            duration: item.duration,
            viewOffset: item.viewOffset,
            summary: item.summary,
            grandparentTitle: item.grandparentTitle,
            grandparentThumb: item.grandparentThumb,
            grandparentArt: item.grandparentArt,
            parentIndex: item.parentIndex,
            index: item.index,
            parentRatingKey: item.parentRatingKey,
            parentTitle: item.parentTitle,
            leafCount: item.leafCount,
            viewedLeafCount: item.viewedLeafCount
        )
    }

    private func mapAPIPlexMedia(_ metadata: PlexMediaItem) -> MediaItem {
        let prefixedId = PlexRef.prefixed(metadata.ratingKey)
        return MediaItem(
            id: prefixedId,
            title: metadata.title ?? "Untitled",
            type: metadata.type ?? "movie",
            thumb: metadata.thumb ?? metadata.parentThumb,
            art: metadata.art ?? metadata.grandparentArt,
            year: metadata.year,
            rating: nil,
            duration: metadata.duration,
            viewOffset: nil,
            summary: metadata.summary,
            grandparentTitle: metadata.grandparentTitle,
            grandparentThumb: metadata.grandparentThumb,
            grandparentArt: metadata.grandparentArt,
            parentIndex: metadata.parentIndex,
            index: metadata.index,
            parentRatingKey: metadata.grandparentRatingKey ?? metadata.parentRatingKey,
            parentTitle: metadata.parentTitle,
            leafCount: metadata.leafCount,
            viewedLeafCount: metadata.viewedLeafCount
        )
    }

    /// A recently added title (as `mapAPIPlexMedia`: no progress on the card, an episode points at its show).
    private func mapRecentPlexMedia(_ metadata: FlixorKit.PlexMediaItem) -> MediaItem {
        MediaItem(
            id: PlexRef.prefixed(metadata.ratingKey ?? metadata.key ?? UUID().uuidString),
            title: metadata.title ?? "Untitled",
            type: metadata.type ?? "movie",
            thumb: metadata.thumb,
            art: metadata.art ?? metadata.grandparentArt,
            year: metadata.year,
            rating: nil,
            duration: metadata.duration,
            viewOffset: nil,
            summary: metadata.summary,
            grandparentTitle: metadata.grandparentTitle,
            grandparentThumb: metadata.grandparentThumb,
            grandparentArt: metadata.grandparentArt,
            parentIndex: metadata.parentIndex,
            index: metadata.index,
            parentRatingKey: metadata.grandparentRatingKey ?? metadata.parentRatingKey,
            parentTitle: metadata.parentTitle,
            leafCount: metadata.leafCount,
            viewedLeafCount: metadata.viewedLeafCount
        )
    }

    private func mapCorePlexMedia(_ metadata: FlixorKit.PlexMediaItem) -> MediaItem {
        let baseId = metadata.ratingKey ?? metadata.key ?? UUID().uuidString
        let prefixedId = PlexRef.prefixed(baseId)
        return MediaItem(
            id: prefixedId,
            title: metadata.title ?? "Untitled",
            type: metadata.type ?? "movie",
            thumb: metadata.thumb,
            art: metadata.art,
            year: metadata.year,
            rating: metadata.rating,
            duration: metadata.duration,
            viewOffset: metadata.viewOffset,
            summary: metadata.summary,
            grandparentTitle: metadata.grandparentTitle,
            grandparentThumb: metadata.grandparentThumb,
            grandparentArt: metadata.grandparentArt,
            parentIndex: metadata.parentIndex,
            index: metadata.index,
            parentRatingKey: metadata.parentRatingKey,
            parentTitle: metadata.parentTitle,
            leafCount: metadata.leafCount,
            viewedLeafCount: metadata.viewedLeafCount
        )
    }

    // MARK: - UltraBlur Colors

    func fetchUltraBlurColors(for item: MediaItem) async {
        if let cached = ultraBlurColorCache[item.id] {
            billboardUltraBlurColors = cached
            return
        }

        let resolvedURL = ImageService.shared.continueWatchingURL(for: item, width: 1920, height: 1080)?.absoluteString
            ?? ImageService.shared.artURL(for: item, width: 1920, height: 1080)?.absoluteString
            ?? ImageService.shared.thumbURL(for: item, width: 1920, height: 1080)?.absoluteString

        guard let resolvedURL else { return }
        ultraBlurTask?.cancel()
        ultraBlurTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else { return }
            if let colors = try? await APIClient.shared.getUltraBlurColors(imageUrl: resolvedURL) {
                guard !Task.isCancelled else { return }
                ultraBlurColorCache[item.id] = colors
                billboardUltraBlurColors = colors
            }
        }
    }

    func prefetchFocusedPreviewTrailer(for item: MediaItem, reason: String = "focus") {
        guard profileSettings.focusedPosterTrailerEnabled else {
            return
        }

        let cacheKey = normalizedPreviewTrailerCacheKey(for: item)

        if let cached = resolvedPreviewTrailerCache[cacheKey], previewTrailerReadyForInlinePlayback(cached) {
            TrailerPreviewDiagnostics.debug(
                "Prefetch ready cache hit reason=\(reason) item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(cached.key))"
            )
            return
        }

        if attemptedPreviewTrailerKeys.contains(cacheKey) {
            TrailerPreviewDiagnostics.debug("Prefetch negative cache hit reason=\(reason) item=\(item.id)")
            return
        }

        guard previewTrailerTasks[cacheKey] == nil else {
            TrailerPreviewDiagnostics.debug("Prefetch joined in-flight task reason=\(reason) item=\(item.id)")
            return
        }

        TrailerPreviewDiagnostics.debug("Prefetch start reason=\(reason) item=\(item.id)")
        let task = makePreviewTrailerTask(for: item, cacheKey: cacheKey, reason: reason)
        previewTrailerTasks[cacheKey] = task
    }

    func prefetchPreviewTrailersForInitialRows(
        sections: [TVHomeSectionDescriptor],
        maxSections: Int = 3,
        itemsPerSection: Int = 1
    ) {
        guard profileSettings.focusedPosterTrailerEnabled else {
            return
        }

        let candidates = sections
            .filter { !$0.items.isEmpty }
            .prefix(maxSections)
            .flatMap { Array($0.items.prefix(itemsPerSection)) }

        guard !candidates.isEmpty else { return }

        TrailerPreviewDiagnostics.debug(
            "Prefetch warmup start rows=\(min(maxSections, sections.count)) candidates=\(candidates.count)"
        )

        for item in candidates {
            prefetchFocusedPreviewTrailer(for: item, reason: "homeWarmup")
        }
    }

    func focusedPreviewTrailer(for item: MediaItem) async -> TVTrailer? {
        let cacheKey = normalizedPreviewTrailerCacheKey(for: item)
        TrailerPreviewDiagnostics.debug("Resolve start item=\(item.id) cacheKey=\(cacheKey)")

        if let cached = resolvedPreviewTrailerCache[cacheKey], previewTrailerReadyForInlinePlayback(cached) {
            TrailerPreviewDiagnostics.debug("Resolve cache hit item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(cached.key))")
            return cached
        }

        if let inFlight = previewTrailerTasks[cacheKey] {
            TrailerPreviewDiagnostics.debug("Resolve joined in-flight task item=\(item.id)")
            return await inFlight.value
        }

        if attemptedPreviewTrailerKeys.contains(cacheKey) {
            TrailerPreviewDiagnostics.debug("Resolve negative cache hit item=\(item.id)")
            return nil
        }

        let task = makePreviewTrailerTask(for: item, cacheKey: cacheKey, reason: "direct")
        previewTrailerTasks[cacheKey] = task
        return await task.value
    }

    private func makePreviewTrailerTask(
        for item: MediaItem,
        cacheKey: String,
        reason: String
    ) -> Task<TVTrailer?, Never> {
        Task { [weak self] in
            guard let self else { return nil }
            let trailer = await self.resolveFocusedPreviewTrailer(for: item, cacheKey: cacheKey, reason: reason)
            _ = await MainActor.run { [weak self] in
                self?.previewTrailerTasks.removeValue(forKey: cacheKey)
            }
            return trailer
        }
    }

    private func resolveFocusedPreviewTrailer(
        for item: MediaItem,
        cacheKey: String,
        reason: String
    ) async -> TVTrailer? {
        if let cached = resolvedPreviewTrailerCache[cacheKey] {
            TrailerPreviewDiagnostics.debug(
                "Resolve cache hydrate reason=\(reason) item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(cached.key))"
            )
            let hydrated = await hydratePreviewPlaybackURLIfNeeded(for: cached, item: item)
            resolvedPreviewTrailerCache[cacheKey] = hydrated
            return hydrated
        }

        if attemptedPreviewTrailerKeys.contains(cacheKey) {
            TrailerPreviewDiagnostics.debug("Resolve negative cache hit reason=\(reason) item=\(item.id)")
            return nil
        }

        do {
            guard let target = try await resolveTMDBIdentityForPreview(for: item) else {
                TrailerPreviewDiagnostics.debug("Resolve failed: no TMDB identity for item=\(item.id)")
                attemptedPreviewTrailerKeys.insert(cacheKey)
                return nil
            }

            TrailerPreviewDiagnostics.debug("Resolve TMDB identity item=\(item.id) mediaType=\(target.mediaType) tmdbId=\(target.id)")

            let fetchResult = try await APIClient.shared.getTMDBVideosPreferringEnglish(mediaType: target.mediaType, id: String(target.id))
            let response = fetchResult.response
            TrailerPreviewDiagnostics.debug(
                "Resolve TMDB videos item=\(item.id) resultCount=\(response.results.count) fallbackUsed=\(fetchResult.usedLanguageFallback)"
            )
            let candidates = response.results
                .filter { ($0.site?.lowercased() ?? "") == "youtube" && ($0.key?.isEmpty == false) }
                .sorted { a, b in
                    let aTrailer = (a.type?.lowercased() ?? "") == "trailer"
                    let bTrailer = (b.type?.lowercased() ?? "") == "trailer"
                    if aTrailer != bTrailer { return aTrailer }

                    let aOfficial = a.official ?? false
                    let bOfficial = b.official ?? false
                    if aOfficial != bOfficial { return aOfficial }

                    return (a.name ?? "") < (b.name ?? "")
                }

            guard let best = candidates.first, let key = best.key else {
                TrailerPreviewDiagnostics.debug("Resolve failed: no playable YouTube candidate for item=\(item.id)")
                attemptedPreviewTrailerKeys.insert(cacheKey)
                return nil
            }

            TrailerPreviewDiagnostics.debug(
                "Resolve selected candidate item=\(item.id) type=\(best.type ?? "unknown") official=\(best.official == true) key=\(TrailerPreviewDiagnostics.summarizeKey(key))"
            )

            let trailer = TVTrailer(
                id: best.id,
                name: best.name ?? "Trailer",
                key: key,
                site: best.site ?? "YouTube",
                type: best.type ?? "Trailer",
                official: best.official,
                publishedAt: best.publishedAt,
                previewPlaybackURL: nil
            )
            let hydrated = await hydratePreviewPlaybackURLIfNeeded(for: trailer, item: item)
            resolvedPreviewTrailerCache[cacheKey] = hydrated
            TrailerPreviewDiagnostics.debug(
                "Resolve success item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(hydrated.key)) site=\(hydrated.site)"
            )
            return hydrated
        } catch {
            TrailerPreviewDiagnostics.error("Resolve error item=\(item.id) message=\(error.localizedDescription)")
            attemptedPreviewTrailerKeys.insert(cacheKey)
            return nil
        }
    }

    private func previewTrailerReadyForInlinePlayback(_ trailer: TVTrailer) -> Bool {
        guard TrailerPreviewFeatureFlags.useNuvioResolver else {
            return true
        }
        guard trailer.site.lowercased() == "youtube" else {
            return true
        }
        return trailer.hasFreshPreviewPlaybackURL()
    }

    private func hydratePreviewPlaybackURLIfNeeded(for trailer: TVTrailer, item: MediaItem) async -> TVTrailer {
        guard TrailerPreviewFeatureFlags.useNuvioResolver else {
            TrailerPreviewDiagnostics.debug("Resolver disabled for preview item=\(item.id)")
            return trailer
        }

        if trailer.hasFreshPreviewPlaybackURL() {
            TrailerPreviewDiagnostics.debug(
                "Resolver cache hit item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(trailer.key)) url=\(TrailerPreviewDiagnostics.summarizeURL(trailer.previewPlaybackURL))"
            )
            return trailer
        }

        if let expiry = trailer.previewPlaybackExpiryDate {
            TrailerPreviewDiagnostics.debug(
                "Resolver cached URL expired item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(trailer.key)) expiredAt=\(expiry.formatted(date: .omitted, time: .standard))"
            )
        }

        guard let youtubeURL = trailer.youtubeURL else {
            TrailerPreviewDiagnostics.debug("Resolver skipped item=\(item.id) because youtubeURL is nil")
            return trailer
        }

        TrailerPreviewDiagnostics.debug(
            "Resolver request item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(trailer.key)) url=\(TrailerPreviewDiagnostics.summarizeURL(youtubeURL))"
        )

        do {
            let response = try await APIClient.shared.resolvePreviewTrailerPlayback(
                youtubeURL: youtubeURL,
                title: item.title,
                year: item.year
            )

            if let error = response.error, !error.isEmpty {
                TrailerPreviewDiagnostics.error(
                    "Resolver returned error item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(trailer.key)) message=\(error)"
                )
                return trailer
            }

            guard let urlString = response.url, let playbackURL = URL(string: urlString) else {
                TrailerPreviewDiagnostics.debug(
                    "Resolver returned no playback URL item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(trailer.key))"
                )
                return trailer
            }

            TrailerPreviewDiagnostics.debug(
                "Resolver success item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(trailer.key)) source=\(response.source ?? "unknown") cached=\(response.cached == true) url=\(TrailerPreviewDiagnostics.summarizeURL(playbackURL))"
            )

            return TVTrailer(
                id: trailer.id,
                name: trailer.name,
                key: trailer.key,
                site: trailer.site,
                type: trailer.type,
                official: trailer.official,
                publishedAt: trailer.publishedAt,
                previewPlaybackURL: playbackURL
            )
        } catch {
            TrailerPreviewDiagnostics.error(
                "Resolver request failed item=\(item.id) key=\(TrailerPreviewDiagnostics.summarizeKey(trailer.key)) message=\(error.localizedDescription)"
            )
            return trailer
        }
    }

    // MARK: - Plex Genre Sections

    private func fetchGenreSections() async throws -> [HomeSection] {
        let genreRows: [(label: String, type: String, genre: String)] = [
            ("TV Shows - Children", "show", "Children"),
            ("Movie - Music", "movie", "Music"),
            ("Movies - Documentary", "movie", "Documentary"),
            ("Movies - History", "movie", "History"),
            ("TV Shows - Reality", "show", "Reality"),
            ("Movies - Drama", "movie", "Drama"),
            ("TV Shows - Suspense", "show", "Suspense"),
            ("Movies - Animation", "movie", "Animation"),
        ]

        // Each genre row draws on the first movie (or show) library of every server.
        let filter = PlexLibraryFilter(enabledKeys: profileSettings.enabledLibraryKeys)
        var out: [HomeSection] = []
        for spec in genreRows {
            let items = await APIClient.shared.plexMergedTitles(order: .added) { (server: PlexServerHandle) in
                let service = server.service
                guard let library = try await service.getLibraries().first(where: {
                    $0.type == spec.type && filter.shows(PlexRef.scopedKey($0.key, serverId: server.id))
                }) else { return [] }
                guard let genre = try await service.getLibraryGenres(key: library.key).first(where: {
                    $0.title.lowercased() == spec.genre.lowercased()
                }) else { return [] }
                return try await service.getLibraryItems(key: library.key, type: spec.type == "movie" ? 1 : 2,
                                                         sort: "addedAt:desc", limit: 24, genre: genre.key)
            }
            if !items.isEmpty {
                out.append(HomeSection(
                    id: "genre-\(spec.genre.lowercased())",
                    title: spec.label,
                    items: Array(items.map { APIClient.shared.mediaItemFull($0.item).toMediaItem() }.prefix(12))
                ))
            }
        }
        return out
    }

    // MARK: - Trakt Sections

    private func fetchTraktSections() async throws -> [HomeSection] {
        var sections: [HomeSection] = []

        // Trending Movies
        do {
            let items = try await fetchTraktTrending(media: "movies")
            if !items.isEmpty {
                sections.append(HomeSection(
                    id: "trakt-trending-movies",
                    title: "Trending Movies on Trakt",
                    items: items
                ))
            }
        } catch {}

        // Trending TV Shows
        do {
            let items = try await fetchTraktTrending(media: "shows")
            if !items.isEmpty {
                sections.append(HomeSection(
                    id: "trakt-trending-shows",
                    title: "Trending TV Shows on Trakt",
                    items: items
                ))
            }
        } catch {}

        // Your Trakt Watchlist
        if let wl = try? await fetchTraktWatchlist() {
            if !wl.isEmpty {
                sections.append(HomeSection(
                    id: "trakt-watchlist",
                    title: "Your Trakt Watchlist",
                    items: wl
                ))
            }
        }

        // Recently Watched
        if let hist = try? await fetchTraktHistory() {
            if !hist.isEmpty {
                sections.append(HomeSection(
                    id: "trakt-history",
                    title: "Recently Watched",
                    items: hist
                ))
            }
        }

        // Recommended for You
        if let rec = try? await fetchTraktRecommendations() {
            if !rec.isEmpty {
                sections.append(HomeSection(
                    id: "trakt-recs",
                    title: "Recommended for You",
                    items: rec
                ))
            }
        }

        // Popular TV Shows on Trakt
        do {
            let items = try await fetchTraktPopular(media: "shows")
            if !items.isEmpty {
                sections.append(HomeSection(
                    id: "trakt-popular-shows",
                    title: "Popular TV Shows on Trakt",
                    items: items
                ))
            }
        } catch {}

        return sections
    }

    private func fetchTraktTrending(media: String) async throws -> [MediaItem] {
        struct TraktTrendingItem: Codable { let watchers: Int?; let movie: TraktMedia?; let show: TraktMedia? }
        let arr: [TraktTrendingItem] = try await APIClient.shared.get("/api/trakt/trending/\(media)")
        let mediaType = (media == "movies") ? "movie" : "tv"
        let limited = Array(arr.prefix(12))
        let list: [TraktMedia] = limited.compactMap { $0.movie ?? $0.show }
        return await mapTraktMediaListToMediaItems(list, mediaType: mediaType)
    }

    private func fetchTraktPopular(media: String) async throws -> [MediaItem] {
        let arr: [TraktMedia] = try await APIClient.shared.get("/api/trakt/popular/\(media)")
        let mediaType = (media == "movies") ? "movie" : "tv"
        let limited = Array(arr.prefix(12))
        return await mapTraktMediaListToMediaItems(limited, mediaType: mediaType)
    }

    private func fetchTraktWatchlist() async throws -> [MediaItem]? {
        struct TraktItem: Codable { let movie: TraktMedia?; let show: TraktMedia? }
        do {
            let arr: [TraktItem] = try await APIClient.shared.get("/api/trakt/users/me/watchlist")
            let mediaList: [TraktMedia] = arr.compactMap { $0.movie ?? $0.show }
            let items = await mapTraktMediaListToMediaItems(Array(mediaList.prefix(12)), mediaType: nil)
            return items
        } catch {
            return nil
        }
    }

    private func fetchTraktHistory() async throws -> [MediaItem]? {
        struct TraktItem: Codable { let movie: TraktMedia?; let show: TraktMedia? }
        do {
            let arr: [TraktItem] = try await APIClient.shared.get("/api/trakt/users/me/history")
            let mediaList: [TraktMedia] = arr.compactMap { $0.movie ?? $0.show }
            let items = await mapTraktMediaListToMediaItems(Array(mediaList.prefix(12)), mediaType: nil)
            return items
        } catch { return nil }
    }

    private func fetchTraktRecommendations() async throws -> [MediaItem]? {
        do {
            let arr: [TraktMedia] = try await APIClient.shared.get("/api/trakt/recommendations/movies")
            let items = await mapTraktMediaListToMediaItems(Array(arr.prefix(12)), mediaType: "movie")
            return items
        } catch { return nil }
    }

    private func mapTraktMediaListToMediaItems(_ list: [TraktMedia], mediaType: String?) async -> [MediaItem] {
        var out: [MediaItem] = []
        await withTaskGroup(of: MediaItem?.self) { group in
            for media in list {
                group.addTask {
                    guard let tmdb = media.ids.tmdb else { return nil }
                    let inferredType: String = mediaType ?? "movie"
                    let title = media.title ?? ""
                    do {
                        // Fetch backdrop, poster, and logo from TMDB
                        async let backdropTask = self.fetchTMDBBackdrop(mediaType: inferredType, id: tmdb)
                        async let posterTask = self.fetchTMDBPoster(mediaType: inferredType, id: tmdb)
                        async let logoTask = try? await self.fetchTMDBLogo(mediaType: inferredType, id: tmdb)

                        let (backdrop, poster) = try await (backdropTask, posterTask)
                        let logo = await logoTask

                        let m = MediaItem(
                            id: "tmdb:\(inferredType):\(tmdb)",
                            title: title,
                            type: inferredType == "movie" ? "movie" : "show",
                            thumb: poster,
                            art: backdrop,
                            logo: logo,
                            year: media.year,
                            rating: nil,
                            duration: nil,
                            viewOffset: nil,
                            summary: nil,
                            grandparentTitle: nil,
                            grandparentThumb: nil,
                            grandparentArt: nil,
                            parentIndex: nil,
                            index: nil
                        )
                        return m
                    } catch { return nil }
                }
            }
            for await maybe in group { if let m = maybe { out.append(m) } }
        }
        return out
    }

    private func fetchTMDBBackdrop(mediaType: String, id: Int) async throws -> String? {
        struct TMDBTitle: Codable { let backdrop_path: String?; let release_date: String?; let first_air_date: String? }
        let path = "/api/tmdb/\(mediaType)/\(id)"
        let detail: TMDBTitle = try await APIClient.shared.get(path)
        TitleReleases.note(mediaType, id, detail.release_date ?? detail.first_air_date)
        if let p = detail.backdrop_path {
            return ImageService.shared.tmdbImageURL(path: p, size: .original)?.absoluteString
        }
        return nil
    }

    private func fetchTMDBPoster(mediaType: String, id: Int) async throws -> String? {
        struct TMDBTitle: Codable { let poster_path: String? }
        let path = "/api/tmdb/\(mediaType)/\(id)"
        let detail: TMDBTitle = try await APIClient.shared.get(path)
        if let p = detail.poster_path {
            return ImageService.shared.tmdbImageURL(path: p, size: .w500)?.absoluteString
        }
        return nil
    }

    private func fetchTMDBLogo(mediaType: String, id: Int) async throws -> String? {
        struct TMDBImage: Codable { let file_path: String?; let iso_639_1: String?; let vote_average: Double? }
        struct TMDBImages: Codable { let logos: [TMDBImage]? }

        let imgs: TMDBImages = try await APIClient.shared.get("/api/tmdb/\(mediaType)/\(id)/images")
        let logos = imgs.logos ?? []

        func bestLogo(from candidates: [TMDBImage]) -> TMDBImage? {
            candidates
                .filter { ($0.file_path?.isEmpty == false) }
                .sorted { ($0.vote_average ?? 0) > ($1.vote_average ?? 0) }
                .first
        }

        // macOS parity: English > null language > any language.
        let englishLogo = bestLogo(from: logos.filter { $0.iso_639_1?.lowercased() == "en" })
        let nullLanguageLogo = bestLogo(from: logos.filter {
            let code = $0.iso_639_1?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return code.isEmpty
        })
        let anyLogo = bestLogo(from: logos)

        if let selected = englishLogo ?? nullLanguageLogo ?? anyLogo,
           let path = selected.file_path {
            return ImageService.shared.tmdbImageURL(path: path, size: .w500)?.absoluteString
        }
        return nil
    }

    /// The TMDB title for an item. An episode or season resolves to its series.
    func resolveTMDBIdentityForPreview(for item: MediaItem) async throws -> (mediaType: String, id: Int)? {
        let components = item.id.split(separator: ":")
        if components.count >= 3, components[0] == "tmdb", let tmdbID = Int(components[2]) {
            let mediaType = components[1] == "movie" ? "movie" : "tv"
            TrailerPreviewDiagnostics.debug("Identity resolved directly from item id=\(item.id) mediaType=\(mediaType) tmdbId=\(tmdbID)")
            return (mediaType, tmdbID)
        }

        let normalizedId: String
        if PlexRef.isPlex(item.id) {
            normalizedId = item.id
        } else {
            normalizedId = PlexRef.id(ratingKey: item.id)
        }

        guard PlexRef.isPlex(normalizedId) else {
            TrailerPreviewDiagnostics.debug("Identity failed: unsupported item id=\(item.id)")
            return nil
        }

        let ratingKey = PlexRef.scopedKey(normalizedId)
        TrailerPreviewDiagnostics.debug("Identity fetching Plex metadata ratingKey=\(ratingKey)")
        let fullItem: MediaItemFull = try await APIClient.shared.get("/api/plex/metadata/\(ratingKey)")

        if fullItem.type == "season", let parentRatingKey = fullItem.parentRatingKey {
            let showItem: MediaItemFull = try await APIClient.shared.get("/api/plex/metadata/\(parentRatingKey)")
            if let tmdbId = extractTMDBIdFromGuidArray(showItem.Guid) ?? extractTMDBIdFromString(showItem.guid) {
                TrailerPreviewDiagnostics.debug("Identity resolved season->show ratingKey=\(ratingKey) tmdbId=\(tmdbId)")
                return ("tv", tmdbId)
            }
        }

        if fullItem.type == "episode", let grandparentRatingKey = fullItem.grandparentRatingKey {
            let seriesItem: MediaItemFull = try await APIClient.shared.get("/api/plex/metadata/\(grandparentRatingKey)")
            if let tmdbId = extractTMDBIdFromGuidArray(seriesItem.Guid) ?? extractTMDBIdFromString(seriesItem.guid) {
                TrailerPreviewDiagnostics.debug("Identity resolved episode->series ratingKey=\(ratingKey) tmdbId=\(tmdbId)")
                return ("tv", tmdbId)
            }
        }

        if let tmdbId = extractTMDBIdFromGuidArray(fullItem.Guid) ?? extractTMDBIdFromString(fullItem.guid) {
            let mediaType = (fullItem.type == "movie") ? "movie" : "tv"
            TrailerPreviewDiagnostics.debug("Identity resolved direct Plex metadata ratingKey=\(ratingKey) mediaType=\(mediaType) tmdbId=\(tmdbId)")
            return (mediaType, tmdbId)
        }

        TrailerPreviewDiagnostics.debug("Identity failed: no TMDB guid found for ratingKey=\(ratingKey)")
        return nil
    }

    private func resolveTMDBLogoForPlexItem(_ item: MediaItem) async throws -> String? {
        guard let cacheKey = cacheKeyForPlexLogoLookup(item) else {
            return nil
        }
        if let cached = resolvedPlexLogoCache[cacheKey] {
            return cached
        }
        if attemptedPlexLogoKeys.contains(cacheKey) {
            return nil
        }

        // Extract rating key from plex: prefix or use raw ID
        let normalizedId: String
        if PlexRef.isPlex(item.id) {
            normalizedId = item.id
        } else {
            normalizedId = PlexRef.id(ratingKey: item.id)
        }

        guard PlexRef.isPlex(normalizedId) else { return nil }

        let rk = PlexRef.scopedKey(normalizedId)

        // Fetch full Plex metadata to get TMDB GUID
        do {
            let fullItem: MediaItemFull = try await APIClient.shared.get("/api/plex/metadata/\(rk)")

            // For seasons, fetch the parent show's logo instead
            if fullItem.type == "season", let parentRatingKey = fullItem.parentRatingKey {
                let showItem: MediaItemFull = try await APIClient.shared.get("/api/plex/metadata/\(parentRatingKey)")

                // Extract TMDB ID from parent show's Guid array
                if let tmdbId = extractTMDBIdFromGuidArray(showItem.Guid) ?? extractTMDBIdFromString(showItem.guid) {
                    let logo = try await fetchTMDBLogo(mediaType: "tv", id: tmdbId)
                    if let logo {
                        resolvedPlexLogoCache[cacheKey] = logo
                    }
                    attemptedPlexLogoKeys.insert(cacheKey)
                    return logo
                }
            }

            // For TV episodes, fetch the parent series metadata instead
            if fullItem.type == "episode", let grandparentRatingKey = fullItem.grandparentRatingKey {
                let seriesItem: MediaItemFull = try await APIClient.shared.get("/api/plex/metadata/\(grandparentRatingKey)")

                // Extract TMDB ID from series Guid array
                if let tmdbId = extractTMDBIdFromGuidArray(seriesItem.Guid) ?? extractTMDBIdFromString(seriesItem.guid) {
                    let logo = try await fetchTMDBLogo(mediaType: "tv", id: tmdbId)
                    if let logo {
                        resolvedPlexLogoCache[cacheKey] = logo
                    }
                    attemptedPlexLogoKeys.insert(cacheKey)
                    return logo
                }
            }

            // For movies and shows, extract TMDB ID from Guid array
            if let tmdbId = extractTMDBIdFromGuidArray(fullItem.Guid) ?? extractTMDBIdFromString(fullItem.guid) {
                let mediaType = (fullItem.type == "movie") ? "movie" : "tv"
                let logo = try await fetchTMDBLogo(mediaType: mediaType, id: tmdbId)
                if let logo {
                    resolvedPlexLogoCache[cacheKey] = logo
                }
                attemptedPlexLogoKeys.insert(cacheKey)
                return logo
            }
        } catch {}

        attemptedPlexLogoKeys.insert(cacheKey)

        return nil
    }

    private func extractTMDBIdFromGuidArray(_ guidArray: [MediaItemFull.GuidEntry]?) -> Int? {
        guard let guidArray = guidArray else { return nil }
        for guidEntry in guidArray {
            if guidEntry.id.contains("tmdb://") || guidEntry.id.contains("themoviedb://") {
                if let tmdbIdString = extractTMDBIdFromString(guidEntry.id) {
                    return tmdbIdString
                }
            }
        }
        return nil
    }

    private func extractTMDBIdFromString(_ guid: String?) -> Int? {
        guard let guid = guid else { return nil }
        let prefixes = ["tmdb://", "themoviedb://"]
        for p in prefixes {
            if let range = guid.range(of: p) {
                let tail = String(guid[range.upperBound...])
                let digits = String(tail.filter { $0.isNumber })
                if digits.count >= 3, let id = Int(digits) {
                    return id
                }
            }
        }
        return nil
    }

    deinit {
        loadTask?.cancel()
        dynamicPollingTask?.cancel()
        additionalSectionsTask?.cancel()
        logoEnrichmentTask?.cancel()
        ultraBlurTask?.cancel()
    }
}
