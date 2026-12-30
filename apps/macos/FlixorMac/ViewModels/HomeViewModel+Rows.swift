//
//  HomeViewModel+Rows.swift
//  FlixorMac
//
//  Builds the home screen's row list: every kind of row (Continue Watching,
//  Plex libraries and collections, discovery, Trakt, Stremio catalogs) in one
//  list, with the user's order, custom titles and hidden rows applied, plus
//  loading placeholders and per-row error cards.
//

import Foundation

// MARK: - Row failures

/// A Stremio catalog, enough to fetch it again.
struct StremioCatalogRef: Equatable {
    let entryId: String
    let installationId: String
    let type: String
    let catalogId: String
    let displayName: String
    let addonName: String
    let supportsPaging: Bool
}

/// How to retry a failed row.
enum HomeRowRetry: Equatable {
    case continueWatching
    case recentlyAdded
    case collections
    case extras
    case stremioCatalog(StremioCatalogRef)
}

/// A row (or group of rows) that failed to load.
struct HomeRowFailure: Identifiable, Equatable {
    /// Row id when the failure is one row, else a group id.
    let id: String
    let title: String
    /// Which source failed, shown on the card ("AIOMetadata", "TMDB", "Plex", ...).
    let source: String
    let message: String
    let retry: HomeRowRetry
}

/// One entry of the discovery / catalog rows: a loaded row or a failure in its place.
enum HomeRowSlot: Identifiable {
    case section(LibrarySection)
    case failure(HomeRowFailure)

    var id: String {
        switch self {
        case .section(let section): return section.id
        case .failure(let failure): return failure.id
        }
    }

    var title: String {
        switch self {
        case .section(let section): return section.title
        case .failure(let failure): return failure.title
        }
    }

    var section: LibrarySection? {
        if case .section(let section) = self { return section }
        return nil
    }

    var failure: HomeRowFailure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}

// MARK: - Display rows

/// A row as rendered by HomeView.
struct HomeDisplayRow: Identifiable {
    enum Content {
        case continueWatching
        case section(LibrarySection)
        case skeleton(SkeletonCarouselRow.CardType)
        case failure(HomeRowFailure)
        /// Loads itself when it scrolls into view.
        case userCollection(id: String)
        /// New and upcoming episodes of the user's shows (UpcomingEpisodesStore).
        case upcoming([UpcomingEpisode])
        /// AI picks by mood from Continue Watching and the watchlist.
        case moodPicks
    }

    let id: String
    let title: String
    var caption: String?
    let content: Content

    var isPlaceholder: Bool {
        if case .skeleton = content { return true }
        return false
    }

    var isFailure: Bool {
        if case .failure = content { return true }
        return false
    }
}

extension HomeViewModel {
    /// The ordered rows to show. Hidden rows are left out, custom titles applied,
    /// failures dropped when offline (the offline card covers them).
    func displayRows(store: HomeRowsStore, settings: ProfileSettings, isOnline: Bool) -> [HomeDisplayRow] {
        let cardType: SkeletonCarouselRow.CardType = settings.rowLayout == "poster" ? .poster : .landscape
        var rows: [HomeDisplayRow] = []

        func skeletons(_ prefix: String, count: Int) {
            for index in 0..<count {
                rows.append(HomeDisplayRow(id: "skeleton-\(prefix)-\(index)", title: "", content: .skeleton(cardType)))
            }
        }

        func add(_ section: LibrarySection) {
            let title = store.title(for: section.id, default: section.title)
            let renamed = title == section.title ? section : LibrarySection(
                id: section.id,
                title: title,
                items: section.items,
                totalCount: section.totalCount,
                libraryKey: section.libraryKey,
                browseContext: section.browseContext,
                isCollection: section.isCollection
            )
            rows.append(HomeDisplayRow(id: section.id, title: title, content: .section(renamed)))
        }

        func add(_ failure: HomeRowFailure) {
            let title = store.title(for: failure.id, default: failure.title)
            let renamed = HomeRowFailure(id: failure.id, title: title, source: failure.source, message: failure.message, retry: failure.retry)
            rows.append(HomeDisplayRow(id: failure.id, title: title, content: .failure(renamed)))
        }

        // Continue Watching
        if settings.showContinueWatching {
            let title = store.title(for: homeContinueWatchingRowId, default: String(localized: "Continue Watching"))
            switch continueWatchingState {
            case .idle, .loading, .loaded:
                rows.append(HomeDisplayRow(id: homeContinueWatchingRowId, title: title, content: .continueWatching))
            case .error(let message):
                add(HomeRowFailure(id: homeContinueWatchingRowId, title: title, source: isStremioOnlyMode ? String(localized: "Watch history") : "Plex",
                                   message: message, retry: .continueWatching))
            case .empty:
                break
            }
        }

        // New and upcoming episodes, shown once there are some.
        let upcoming = UpcomingEpisodesStore.shared.episodes
        if !upcoming.isEmpty {
            let title = store.title(for: homeUpcomingRowId, default: String(localized: "Upcoming"))
            rows.append(HomeDisplayRow(id: homeUpcomingRowId, title: title, content: .upcoming(upcoming)))
        }

        // AI mood picks (only while AI and the feature are on)
        if AISettings.shared.isMoodPicksActive {
            let title = store.title(for: homeMoodPicksRowId, default: String(localized: "Tonight"))
            rows.append(HomeDisplayRow(id: homeMoodPicksRowId, title: title, content: .moodPicks))
        }

        // On Deck (Plex): the next episodes of shows being watched
        if settings.showOnDeckRow, !isStremioOnlyMode, !onDeckItems.isEmpty {
            let items = Array(onDeckItems.prefix(12))
            add(LibrarySection(id: homeOnDeckRowId, title: String(localized: "On Deck"), items: items, totalCount: items.count, libraryKey: nil))
        }

        // Recently Added per library (Plex)
        switch recentlyAddedPerLibraryState {
        case .idle, .loading:
            skeletons("recent", count: 2)
        case .error(let message):
            add(HomeRowFailure(id: "recently-added", title: String(localized: "Recently Added"), source: "Plex", message: message, retry: .recentlyAdded))
        case .loaded, .empty:
            recentlyAddedSections.forEach(add)
        }

        // Plex collections
        if settings.showCollectionRows {
            switch collectionSectionsState {
            case .idle, .loading:
                skeletons("collections", count: 3)
            case .error(let message):
                add(HomeRowFailure(id: "collections", title: String(localized: "Collections"), source: "Plex", message: message, retry: .collections))
            case .loaded, .empty:
                collectionSections.forEach(add)
            }
        }

        // User-built collections
        for collection in UserCollectionsStore.shared.homeCollections {
            let title = store.title(for: collection.homeRowId, default: collection.name)
            rows.append(HomeDisplayRow(id: collection.homeRowId, title: title, content: .userCollection(id: collection.id)))
        }

        // Discovery, watchlist, Trakt and Stremio catalogs
        for slot in extraSlots {
            switch slot {
            case .section(let section): add(section)
            case .failure(let failure): add(failure)
            }
        }
        if extraSectionsState == .idle || extraSectionsState.isLoading {
            // Rows already back show in their place; placeholders follow for the rest.
            skeletons("extra", count: max(1, expectedExtraSectionCountForMode - extraSlots.count))
        }

        var visible = rows.filter { row in
            if row.isPlaceholder { return true }
            if row.isFailure && !isOnline { return false }
            return !store.isHidden(row.id)
        }
        visible = HomeRowsStore.ordered(visible, id: \.id, userOrder: store.order)
        visible = Self.spreadingTop10Rows(visible, userPlaced: Set(store.order))
        visible = Self.removingRepeatedTitles(visible, discoveryRowIds: Set(extraSlots.compactMap {
            if case .section(let section) = $0 { return section.id } else { return nil }
        }))

        let captions = duplicateTitleCaptions(for: visible.filter { !$0.isPlaceholder }.map { ($0.id, $0.title) })
        for index in visible.indices {
            visible[index].caption = captions[visible[index].id]
        }
        return visible
    }

    /// Other rows between two Top 10 rows, so they don't come back to back.
    static let top10Spacing = 2

    /// Spreads the Top 10 and "New on" rows down the page instead of stacking
    /// them: the first goes right after Continue Watching (at the top when that
    /// row isn't shown), then one after every `top10Spacing` other rows; any
    /// left over go at the end. Rows the user placed in Rows Settings stay put.
    /// Same rule as the mobile app's Home (HomeRows.tsx).
    static func spreadingTop10Rows(_ rows: [HomeDisplayRow], userPlaced: Set<String>, spacing: Int = top10Spacing) -> [HomeDisplayRow] {
        func isMovable(_ row: HomeDisplayRow) -> Bool {
            guard case .section(let section) = row.content else { return false }
            return section.id.hasPrefix(StreamingAvailabilityStore.rowIdPrefix) && !userPlaced.contains(row.id)
        }
        var queue = rows.filter(isMovable)
        guard !queue.isEmpty else { return rows }
        let others = rows.filter { !isMovable($0) }

        var result: [HomeDisplayRow] = []
        result.reserveCapacity(rows.count)
        var sinceTop10 = 0
        // Upcoming right below Continue Watching stays with it: the first Top 10 goes after both.
        let anchorId: String = {
            guard let cw = others.firstIndex(where: { $0.id == homeContinueWatchingRowId }),
                  others.indices.contains(cw + 1), others[cw + 1].id == homeUpcomingRowId else {
                return homeContinueWatchingRowId
            }
            return homeUpcomingRowId
        }()
        // Placing starts at Continue Watching, so rows the user put above it stay clear
        var placing = !others.contains { $0.id == anchorId }
        if placing {
            result.append(queue.removeFirst())
        }
        for row in others {
            result.append(row)
            if row.id == anchorId {
                if !queue.isEmpty { result.append(queue.removeFirst()) }
                placing = true
                sinceTop10 = 0
            } else if placing {
                sinceTop10 += 1
                if sinceTop10 >= spacing, !queue.isEmpty {
                    result.append(queue.removeFirst())
                    sinceTop10 = 0
                }
            }
        }
        result.append(contentsOf: queue)
        return result
    }

    /// Discovery rows (trending, popular, Trakt, addon catalogs) skip titles a
    /// row above already shows, so each title appears once down the page.
    /// Library and collection rows are never trimmed. A row keeps its full list
    /// if trimming would leave it with fewer than `minimumLeft` titles.
    static func removingRepeatedTitles(_ rows: [HomeDisplayRow], discoveryRowIds: Set<String>, minimumLeft: Int = 6) -> [HomeDisplayRow] {
        func key(_ item: MediaItem) -> String {
            let title = (item.type == "episode" ? (item.grandparentTitle ?? item.title) : item.title)
                .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Title only: addon and TMDB copies of a title often disagree on (or lack) the year.
            return title
        }
        var seen = Set<String>()
        var result: [HomeDisplayRow] = []
        for var row in rows {
            guard case .section(let section) = row.content else {
                result.append(row)
                continue
            }
            // Ranked lists (Top 10) keep every entry; their titles still count as shown.
            let isRanked = section.id.hasPrefix(StreamingAvailabilityStore.rowIdPrefix + "top-")
            if discoveryRowIds.contains(section.id) && !section.isCollection && !isRanked {
                let fresh = section.items.filter { !seen.contains(key($0)) }
                if fresh.count < section.items.count && fresh.count >= minimumLeft {
                    let trimmed = LibrarySection(
                        id: section.id, title: section.title, items: fresh,
                        totalCount: section.totalCount, libraryKey: section.libraryKey,
                        browseContext: section.browseContext, isCollection: section.isCollection
                    )
                    row = HomeDisplayRow(id: row.id, title: row.title, caption: row.caption, content: .section(trimmed))
                }
            }
            if case .section(let shown) = row.content {
                shown.items.forEach { seen.insert(key($0)) }
            }
            result.append(row)
        }
        return result
    }

    /// Captions for rows whose (final) title is shared with another row.
    /// Only Stremio catalog rows get one: the addon name they come from.
    func duplicateTitleCaptions(for rows: [(id: String, title: String)]) -> [String: String] {
        var counts: [String: Int] = [:]
        for row in rows {
            counts[normalizedTitle(row.title), default: 0] += 1
        }
        var captions: [String: String] = [:]
        for row in rows where (counts[normalizedTitle(row.title)] ?? 0) > 1 {
            if let addon = catalogAddonNames[row.id] {
                captions[row.id] = addon
            }
        }
        return captions
    }

    private func normalizedTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    // MARK: - Row descriptors (Rows Settings)

    /// Descriptor for a discovery / catalog row, used by Rows Settings.
    func descriptor(for slot: HomeRowSlot) -> HomeRowDescriptor {
        let id = slot.id
        let kind: HomeRowKind
        if id.hasPrefix(StreamingAvailabilityStore.rowIdPrefix) {
            kind = .streaming
        } else if id.hasPrefix("stremio-catalog-") {
            kind = .stremioCatalog
        } else if id.hasPrefix("trakt-") {
            kind = .trakt
        } else if id.hasPrefix("genre-") || id.hasPrefix("tmdb-genre-") {
            kind = .genre
        } else if id == homeWatchlistRowId {
            kind = .watchlist
        } else {
            kind = .discovery
        }
        return HomeRowDescriptor(id: id, defaultTitle: slot.title, kind: kind, group: .extras, detail: catalogAddonNames[id])
    }
}


// MARK: - Mood picks

extension HomeViewModel {
    /// Titles the mood picks row may choose from: Continue Watching, then the watchlist.
    func moodPickCandidates() -> [MoodPickCandidate] {
        var seen = Set<String>()
        var list: [MoodPickCandidate] = []
        for item in continueWatchingItems.prefix(15) where seen.insert(item.id).inserted {
            var note: String?
            if item.type == "episode", let s = item.parentIndex, let e = item.index {
                note = (item.viewOffset ?? 0) > 0 ? "S\(s) E\(e) in progress" : "Next: S\(s) E\(e)"
            } else if let offset = item.viewOffset, let duration = item.duration, duration > 0, offset > 0 {
                note = "\(Int(Double(offset) / Double(duration) * 100))% watched"
            }
            list.append(MoodPickCandidate(item: item, source: .continueWatching, note: note))
        }
        let watchlist = extraSlots.compactMap(\.section).first { $0.id == homeWatchlistRowId }?.items ?? []
        for item in watchlist.prefix(30) where seen.insert(item.id).inserted {
            list.append(MoodPickCandidate(item: item, source: .watchlist, note: nil))
        }
        return list
    }
}
