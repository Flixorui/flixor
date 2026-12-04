//
//  StageHomeArrangement.swift
//  FlixorTV
//
//  What Home shows and in which order, following the Mac's Home settings:
//  rows registered with HomeRowsStore (reorder, rename, hide), the hero source
//  and layout, the Continue Watching card style and sort, addon catalog rows,
//  and the Stremio-only Home.
//

import Combine
import FlixorKit
import SwiftUI

extension StageHomeController {
    var isStremioOnly: Bool { AppModeStore.shared.isStremioOnly }

    /// "Billboard" frames the hero as an inset card; "Carousel" (the default)
    /// runs it to the screen edges. Either way the stage follows focus.
    var heroIsBillboard: Bool { StagePreferences.shared.heroLayout == "billboard" }

    /// Which featured title the hero is on, for the UI tests.
    var heroPlaceSuffix: String {
        heroItems.count > 1 ? " hero=\(heroIndex + 1)/\(heroItems.count)" : ""
    }

    // MARK: Observing

    func observeHomeSources() {
        guard isHomeScreen else { return }
        observeContinueWatchingSource()
        // Anything that changes the rows, the hero or card geometry rebuilds Home.
        let changes: [AnyPublisher<Void, Never>] = [
            catalogRows.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            stremioHome.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            rowsStore.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
            cardStyle.objectWillChange.map { _ in () }.eraseToAnyPublisher(),
        ]
        Publishers.MergeMany(changes)
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &homeCancellables)
        // Switching between Plex and Stremio-only loads the other Home.
        AppModeStore.shared.$mode.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                Task { await self.load() }
            }
            .store(in: &homeCancellables)
        // Installing or removing an addon changes the catalog rows.
        StageStremioSettingsModel.shared.objectWillChange
            .debounce(for: .milliseconds(600), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.catalogRows.reload() }
            .store(in: &homeCancellables)
    }

    private var isHomeScreen: Bool { rowsOverride == nil }

    // MARK: Rows in their default order

    /// Every row Home could show, in the Mac's default order, before the row
    /// list's order, names and hidden rows are applied.
    func homeRows() -> [Row] {
        var built = isStremioOnly ? stremioOnlyRows() : plexRows()
        // Top 10 Lists rows (Settings > Top 10 Lists; worker details' StageTop10Rows).
        // They wait for Home's own first rows, so a launch does not open on a
        // cached chart and then jump when Continue Watching arrives.
        let charts = StageTop10Rows.homeRows(for: self)
        let ownRowsPending = !isStremioOnly && [viewModel.continueWatchingState, viewModel.recentlyAddedState, viewModel.extraSectionsState]
            .allSatisfy { $0 == .idle || $0 == .loading }
        if !built.isEmpty || !ownRowsPending { built.append(contentsOf: charts) }
        #if DEBUG
        let existing = Set(built.map(\.id))
        built.append(contentsOf: demoRows.filter { !existing.contains($0.id) })
        #endif
        // The AI mood picks row, after Continue Watching (Stage/AI/StageMoodPicks.swift).
        return StageMoodPicks.shared.insert(into: built)
    }

    private var catalogKind: RowKind {
        TVProfileSettings.shared.defaultRailCardShape == .landscape ? .landscape : .poster
    }

    private var continueWatchingKind: RowKind {
        switch StagePreferences.shared.continueWatchingStyle {
        case .landscape: return .continueWatching
        case .poster: return .poster
        case .wide: return .wide
        }
    }

    private func continueWatchingRow(_ items: [MediaItem]) -> Row? {
        guard TVProfileSettings.shared.showContinueWatching, !items.isEmpty else { return nil }
        let sorted = rowsStore.continueWatchingSort.apply(to: items)
        return Row(id: homeContinueWatchingRowId, title: "Continue Watching", kind: continueWatchingKind, items: sorted)
    }

    private var addonRows: [Row] {
        catalogRows.rows.map { Row(id: $0.id, title: $0.title, kind: catalogKind, items: $0.items, detail: $0.addonName) }
    }

    /// Continue Watching, then Upcoming (the Mac's first rows).
    private func leadingRows(primary: [MediaItem], activity: [String: Date]) -> [Row] {
        var rows: [Row] = []
        if let row = continueWatchingRow(continueWatchingItems(primary: primary, activity: activity)) { rows.append(row) }
        if let upcoming = upcomingRow() { rows.append(upcoming) }
        return rows
    }

    private func plexRows() -> [Row] {
        var rows = leadingRows(primary: viewModel.continueWatching, activity: [:])
        for section in viewModel.homeSections where !section.items.isEmpty {
            // Continue Watching is built above, with Trakt folded in.
            if section.usesContinueWatchingStyle { continue }
            let kind: RowKind = section.preferredRowKind == .landscape ? .landscape : .poster
            rows.append(Row(id: Self.stableID(section.id), title: section.title, kind: kind, items: section.items))
        }
        // Addon catalogs follow the discovery and watchlist rows, before the
        // genre and Trakt rows (the Mac's Plex-mode order).
        let addon = addonRows
        if !addon.isEmpty {
            let anchors: Set<String> = ["tmdb-popular-movies", "tmdb-trending", homeWatchlistRowId]
            let insertAt = rows.lastIndex { anchors.contains($0.id) }.map { $0 + 1 }
                ?? rows.lastIndex { $0.id.hasPrefix("collection-") || $0.id.hasPrefix("recently-added-") || $0.id == "on-deck" }.map { $0 + 1 }
                ?? rows.count
            rows.insert(contentsOf: addon, at: insertAt)
        }
        return rows
    }

    /// The Mac's Stremio-only Home: Continue Watching from this device's
    /// history, addon catalogs first (the user's own sources), then TMDB lists.
    private func stremioOnlyRows() -> [Row] {
        var rows: [Row] = []
        rows.append(contentsOf: leadingRows(primary: stremioHome.continueWatching, activity: stremioHome.activity))
        rows.append(contentsOf: addonRows)
        rows.append(contentsOf: stremioHome.sections.map { Row(id: $0.id, title: $0.title, kind: catalogKind, items: $0.items) })
        return rows
    }

    /// The Mac's row ids for the rows the Apple TV builds under other names,
    /// so the hero source and the row list treat them the same way.
    static func stableID(_ id: String) -> String {
        if id == "plex-watchlist" { return homeWatchlistRowId }
        if id.hasPrefix("recent-") { return "recently-added-" + id.dropFirst("recent-".count) }
        return id
    }

    // MARK: Registering with the row list

    /// Tells HomeRowsStore which rows exist, a group at a time and only once
    /// that group has loaded, so the list in Settings never loses rows while
    /// Home is still loading (HomeViewModel.registerRows on the Mac).
    func registerRows(_ available: [Row]) {
        guard isHomeScreen else { return }
        func descriptors(_ rows: [Row], _ group: HomeRowGroup) -> [HomeRowDescriptor] {
            rows.map { HomeRowDescriptor(id: $0.id, defaultTitle: $0.title, kind: Self.rowKind(for: $0.id), group: group, detail: $0.detail ?? Self.rowDetail(for: $0.id)) }
        }
        func settled(_ state: HomeSectionLoadState) -> Bool { state == .loaded || state == .empty }

        // Continue Watching, Upcoming and Tonight are always listed, as on the
        // Mac (HomeViewModel.registerContinueWatchingRow).
        var first = [
            HomeRowDescriptor(id: homeContinueWatchingRowId, defaultTitle: "Continue Watching", kind: .continueWatching, group: .continueWatching),
            HomeRowDescriptor(id: homeUpcomingRowId, defaultTitle: "Upcoming", kind: .upcoming, group: .continueWatching),
            HomeRowDescriptor(id: homeMoodPicksRowId, defaultTitle: "Tonight", kind: .aiPicks, group: .continueWatching),
        ]
        let leading: Set<String> = [homeContinueWatchingRowId, homeUpcomingRowId, homeMoodPicksRowId]
        if isStremioOnly {
            rowsStore.register(first, group: .continueWatching)
            rowsStore.register([], group: .recentlyAdded)
            rowsStore.register([], group: .collections)
            if stremioHome.isLoaded && catalogRows.isLoaded {
                rowsStore.register(descriptors(available.filter { !leading.contains($0.id) && !$0.id.hasPrefix("demo-") }, .extras), group: .extras)
            }
            return
        }

        if let onDeck = available.first(where: { $0.id == "on-deck" }) { first += descriptors([onDeck], .continueWatching) }
        rowsStore.register(first, group: .continueWatching)
        if settled(viewModel.recentlyAddedState) {
            rowsStore.register(descriptors(available.filter { $0.id.hasPrefix("recently-added-") }, .recentlyAdded), group: .recentlyAdded)
        }
        if settled(viewModel.collectionRowsState) || !TVProfileSettings.shared.showCollectionRows {
            rowsStore.register(descriptors(available.filter { $0.id.hasPrefix("collection-") }, .collections), group: .collections)
        }
        #if DEBUG
        let demo = StageDemo.isEnabled
        #else
        let demo = false
        #endif
        if (settled(viewModel.extraSectionsState) && catalogRows.isLoaded) || demo {
            let extras = available.filter {
                !leading.contains($0.id) && $0.id != "on-deck" && !$0.id.hasPrefix("recently-added-") && !$0.id.hasPrefix("collection-")
            }
            rowsStore.register(descriptors(extras, .extras), group: .extras)
        }
    }

    static func rowKind(for id: String) -> HomeRowKind {
        if id == homeMoodPicksRowId { return .aiPicks }
        if id == homeUpcomingRowId { return .upcoming }
        if id == homeContinueWatchingRowId || id == "on-deck" { return .continueWatching }
        if id == homeWatchlistRowId || id == "trakt-watchlist" { return .watchlist }
        if id.hasPrefix("recently-added-") { return .recentlyAdded }
        if id.hasPrefix("collection-") { return .collection }
        if id.hasPrefix("stremio-catalog-") { return .stremioCatalog }
        if id.hasPrefix("trakt-") { return .trakt }
        if id.hasPrefix("genre-") || id.hasPrefix("tmdb-genre-") { return .genre }
        return .discovery
    }

    /// A second line in the row list where the kind alone is not enough.
    static func rowDetail(for id: String) -> String? {
        id == "on-deck" ? "Next episodes of shows you're watching" : nil
    }

    // MARK: The row list's order, names and hidden rows

    func arranged(_ available: [Row]) -> [Row] {
        let visible = available.filter { $0.id == homeContinueWatchingRowId || !rowsStore.isHidden($0.id) }
        let renamed = visible.map { row -> Row in
            let title = rowsStore.title(for: row.id, default: row.title)
            guard title != row.title else { return row }
            return Row(id: row.id, title: title, kind: row.kind, items: row.items, badges: row.badges, detail: row.detail)
        }
        return HomeRowsStore.ordered(renamed, id: \.id, userOrder: rowsStore.order)
    }

    // MARK: Hero

    /// The hero's titles from the source chosen in Settings > Home > Hero
    /// Source, falling back to the default when that source is empty
    /// (HomeViewModel.itemsForHeroSource / defaultHeroCandidates on the Mac).
    func heroItems(from available: [Row]) -> [MediaItem] {
        func items(_ id: String) -> [MediaItem] { available.first { $0.id == id }?.items ?? [] }
        var chosen: [MediaItem] = []
        switch rowsStore.heroSource {
        case .automatic: break
        case .continueWatching: chosen = items(homeContinueWatchingRowId)
        case .myList: chosen = items(homeWatchlistRowId)
        case .row(let id): chosen = items(id)
        }
        if chosen.isEmpty { chosen = defaultHeroCandidates(available) }
        return Self.oneItemPerTitle(Self.preferringArt(chosen), limit: 5)
    }

    /// Continue Watching, then On Deck, then Recently Added, then the first
    /// discovery row with artwork.
    private func defaultHeroCandidates(_ available: [Row]) -> [MediaItem] {
        for id in [homeContinueWatchingRowId, "on-deck"] {
            if let row = available.first(where: { $0.id == id }), !row.items.isEmpty { return row.items }
        }
        if let recent = available.first(where: { $0.id.hasPrefix("recently-added-") && !$0.items.isEmpty }) { return recent.items }
        let withArt = available.first { row in row.items.contains { $0.art?.isEmpty == false } }
        return withArt?.items.filter { $0.art?.isEmpty == false } ?? []
    }

    private static func preferringArt(_ items: [MediaItem]) -> [MediaItem] {
        let withArt = items.filter { $0.art?.isEmpty == false || $0.grandparentArt?.isEmpty == false }
        return withArt.isEmpty ? items : withArt
    }

    /// Up to `limit` items, one per show, so five new episodes of one series
    /// don't fill every hero page.
    static func oneItemPerTitle(_ items: [MediaItem], limit: Int) -> [MediaItem] {
        var seen = Set<String>()
        var result: [MediaItem] = []
        for item in items {
            let key: String
            switch item.type {
            case "episode": key = item.grandparentTitle.map { "title:\($0)" } ?? item.id
            case "season": key = item.parentRatingKey.map { "show:\($0)" } ?? item.parentTitle.map { "title:\($0)" } ?? item.id
            default: key = item.id
            }
            guard seen.insert(key).inserted else { continue }
            result.append(item)
            if result.count == limit { break }
        }
        return result
    }

    /// Play starts a Plex title; anything else (a TMDB or addon title, a show,
    /// everything in Stremio-only mode) goes to Details, whose Play finds a
    /// source (HomeViewModel.playItem on the Mac).
    func playsDirectly(_ item: MediaItem) -> Bool {
        guard rowsOverride != nil || !isStremioOnly else { return false }
        if item.id.hasPrefix("tmdb:") || item.id.hasPrefix("stremio:") { return false }
        return item.type != "show" && item.type != "season"
    }

    /// Left past Play or right past More Info moves to the previous or next
    /// featured title.
    func stepHero(_ direction: RemoteDirection) -> Bool {
        guard heroItems.count > 1 else { return false }
        let next = heroIndex + direction.step
        guard heroItems.indices.contains(next) else { return false }
        withAnimation(StageMotion.swap) { heroIndex = next }
        followFocus(immediately: true)
        startRotation()
        return true
    }
}
