//
//  StageHomeController.swift
//  FlixorTV
//
//  Home on the focus stage. Holds the focus state for the hero buttons and the
//  rows, decides what the stage shows, and starts the trailer after focus has
//  rested on a title.
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageHomeController: ObservableObject, StageTab {
    enum Mode { case hero, rows }

    enum RowKind: Equatable {
        case poster, landscape, continueWatching
        /// Posters with their place in a chart beside them (Top 10).
        case ranked
        /// Continue Watching as the Mac's Wide cards (episode still and text).
        case wide
        /// New and upcoming episodes (StageHomeUpcoming.swift).
        case upcoming

        static let rankWidth: CGFloat = 130

        var isPoster: Bool { self == .poster || self == .ranked }

        var cardSize: CGSize {
            isPoster ? StageMetrics.posterSize : StageMetrics.landscapeSize
        }

        /// Distance from one card's leading edge to the next.
        var pitch: CGFloat { cardSize.width + StageMetrics.cardGap + (self == .ranked ? Self.rankWidth : 0) }

        /// Room for the title under posters (Settings > Home > Cards).
        var captionHeight: CGFloat {
            isPoster && StageCardMetrics.showsPosterTitles ? StagePosterCaption.height : 0
        }

        var blockHeight: CGFloat {
            StageMetrics.rowHeaderHeight + cardSize.height + captionHeight + StageMetrics.rowSpacing
        }
    }

    struct Row: Identifiable, Equatable {
        let id: String
        let title: String
        let kind: RowKind
        let items: [MediaItem]
        /// A short label over a card, by item id (a release date, "New").
        var badges: [String: String] = [:]
        /// Where the row comes from (an addon name), for the row editor.
        var detail: String?

        func with(items: [MediaItem]) -> Row {
            Row(id: id, title: title, kind: kind, items: items, badges: badges, detail: detail)
        }
    }

    enum HeroAction: Int, CaseIterable {
        case play, info
    }

    // MARK: State

    @Published private(set) var rows: [Row] = []
    @Published private(set) var heroItems: [MediaItem] = []
    @Published private(set) var mode: Mode = .hero
    @Published var heroIndex = 0
    @Published private(set) var heroAction: HeroAction = .play
    @Published private(set) var rowIndex = 0
    @Published private(set) var columns: [String: Int] = [:]
    /// What the stage shows. Follows focus after a short delay.
    @Published private(set) var stageItem: MediaItem?
    /// The title the ambient wash follows.
    @Published private(set) var ambientItem: MediaItem?
    @Published private(set) var nudge: EdgeNudge?
    /// False while the top bar has the remote.
    @Published private(set) var hasFocus = true
    @Published private(set) var isLoading = true

    let trailer = StageTrailerPlayer()
    let metadata = StageMetadataStore()
    let viewModel: TVHomeViewModel
    weak var navigator: StageNavigator?
    /// Addon catalog rows and the Stremio-only Home (StageHomeSources.swift).
    let catalogRows = StageCatalogRows()
    let stremioHome = StageStremioHome()
    let rowsStore = HomeRowsStore.shared
    let cardStyle = CardStyleStore.shared

    private let settings = TVProfileSettings.shared
    private let preferences = StagePreferences.shared
    private var cancellables: Set<AnyCancellable> = []
    var homeCancellables: Set<AnyCancellable> = []
    /// The last move went up or down, so the spoken focus names the row.
    var spokenEntersRow = true
    private var stageTask: Task<Void, Never>?
    private var trailerTask: Task<Void, Never>?
    private var rotationTimer: Timer?
    private var nudgeToken = 0
    private var isOnScreen = false

    /// Another page on the same stage (New & Popular) supplies its own rows
    /// and loads its own data; it has no hero.
    var rowsOverride: (() -> [Row])?
    var loader: (() async -> Void)?
    var placePrefix = "home"
    private var isHome: Bool { rowsOverride == nil }

    init(viewModel: TVHomeViewModel) {
        self.viewModel = viewModel
        viewModel.objectWillChange
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)
        // Settings that change what Home shows apply as soon as they are set.
        Publishers.Merge(settings.objectWillChange.map { _ in () }, preferences.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] in
                guard let self else { return }
                self.rebuild()
                if !self.preferences.stageTrailersEnabled { self.cancelTrailer() }
                self.objectWillChange.send()
            }
            .store(in: &cancellables)
        observeHomeSources()
    }

    /// The hero (featured titles with Play and More Info) can be turned off;
    /// Home then opens straight on its rows.
    var showsHero: Bool { isHome && settings.showHeroSection && !heroItems.isEmpty }

    // MARK: Derived

    var currentRow: Row? { rows.indices.contains(rowIndex) ? rows[rowIndex] : nil }

    func column(of row: Row) -> Int { min(columns[row.id] ?? 0, max(0, row.items.count - 1)) }

    var heroItem: MediaItem? { heroItems.indices.contains(heroIndex) ? heroItems[heroIndex] : heroItems.first }

    /// The title focus is on right now.
    var focusedItem: MediaItem? {
        switch mode {
        case .hero: return heroItem
        case .rows:
            guard let row = currentRow, !row.items.isEmpty else { return nil }
            return row.items[column(of: row)]
        }
    }

    var hidesBar: Bool { mode == .rows && (showsHero || rowIndex > 0) }

    var focusPlace: String {
        if mode == .hero { return "\(placePrefix).hero.\(heroAction)\(heroPlaceSuffix)" }
        return "\(placePrefix).row.\(rowIndex).\(currentRow.map { column(of: $0) } ?? 0)"
    }

    /// The stage is compact (backdrop in the corner, rows raised) once focus is in the rows.
    var isCompact: Bool { mode == .rows }

    /// Top of the focused row in rows mode. Larger cards (Settings > Home >
    /// Cards) raise it so the whole focused card, its focus ring and title
    /// stay on screen.
    var focusRowsTop: CGFloat {
        guard let row = currentRow else { return StageMetrics.focusRowsTop }
        let kind = row.kind
        let needed = StageMetrics.rowHeaderHeight + kind.cardSize.height * 1.04 + kind.captionHeight + 44
        return min(StageMetrics.focusRowsTop, StageMetrics.screen.height - needed)
    }

    /// How far the focused row sits above its usual place.
    var stageLift: CGFloat { isCompact ? StageMetrics.focusRowsTop - focusRowsTop : 0 }

    func rowTop(_ index: Int) -> CGFloat {
        rows.prefix(index).reduce(0) { $0 + $1.kind.blockHeight }
    }

    func isFocused(row: Row, index: Int) -> Bool {
        hasFocus && mode == .rows && currentRow?.id == row.id && column(of: row) == index
    }

    // MARK: Loading

    func load() async {
        if let loader {
            await loader()
            rebuild()
            return
        }
        catalogRows.reload()
        UpcomingEpisodesStore.shared.refreshIfStale()
        reloadTraktContinueWatching()
        if isStremioOnly {
            // No Plex: nothing to ask a server for.
            stremioHome.load()
            rebuild()
            return
        }
        await viewModel.loadIfNeeded()
        viewModel.startDynamicSectionPolling()
        #if DEBUG
        if StageDemo.isEnabled { demoRows = await StageDemo.rows() }
        #endif
        rebuild()
    }

    #if DEBUG
    var demoRows: [Row] = []
    #endif

    /// The Continue Watching row plays on Select, whichever card style it uses.
    var continueWatchingRowID: String?

    func rebuild() {
        if let rowsOverride {
            let built = released(rowsOverride())
            let rowsChanged = built != rows
            if rowsChanged { replaceRows(built) }
            isLoading = built.isEmpty
            if rowIndex >= rows.count { rowIndex = max(0, rows.count - 1) }
            if !rows.isEmpty, mode == .hero { mode = .rows }
            if stageItem == nil || rowsChanged { followFocus(immediately: stageItem == nil) }
            return
        }
        // Rows in their default order, then the row list's order, names and
        // hidden rows (Settings > Home > Rows), as on the Mac.
        let found = homeRows()
        continueWatchingRowID = found.first { $0.id == homeContinueWatchingRowId }?.id
        registerRows(found)
        let available = released(found)
        let built = arranged(available)
        let heroes = heroItems(from: available)

        let rowsChanged = built != rows
        if rowsChanged { replaceRows(built) }
        if heroes != heroItems {
            heroItems = heroes
            heroIndex = min(heroIndex, max(0, heroes.count - 1))
        }
        isLoading = (isStremioOnly ? stremioHome.isLoading : viewModel.isLoading) && built.isEmpty
        if rowIndex >= rows.count { rowIndex = max(0, rows.count - 1) }
        if rows.isEmpty, mode == .rows { mode = .hero }
        if !rows.isEmpty, mode == .hero, !settings.showHeroSection { mode = .rows }
        if stageItem == nil || rowsChanged { followFocus(immediately: stageItem == nil) }
        publishTopShelf()  // Stage/TopShelf/StageTopShelf.swift
    }

    /// Rows that are the viewer's own: they keep every title.
    private static let ownRows: Set<String> = [homeContinueWatchingRowId, homeOnDeckRowId, homeWatchlistRowId, homeUpcomingRowId, "plex-watchlist", "trakt-watchlist", "trakt-history"]
    /// Rows of titles that are still to come.
    private static let comingRows: Set<String> = ["np-coming-soon", "np-anticipated", "tmdb-upcoming"]

    /// Without what isn't out yet, when Settings > Content > Hide Unreleased Titles is on.
    private func released(_ rows: [Row]) -> [Row] {
        guard settings.hideUnreleasedContent else { return rows }
        return rows.compactMap { row in
            if Self.ownRows.contains(row.id) { return row }
            if Self.comingRows.contains(row.id) { return nil }
            let items = row.items.filter { !TitleReleases.isUnreleased(id: $0.id, year: $0.year) }
            if items.count == row.items.count { return row }
            return items.isEmpty ? nil : row.with(items: items)
        }
    }

    /// The focused row while a refresh has it out of the list (replaceRows).
    private var rowAway: (id: String, since: Date)?

    /// New rows under the viewer (a slower Plex server answered, a row was refreshed): focus stays on
    /// the row and the card it was on, wherever they are now. A card whose title is now played from
    /// another server's copy has a new id; the view model knows the two are one title.
    private func replaceRows(_ built: [Row]) {
        let old = rows
        // The row the viewer is on. A refresh can take that row away for a moment (its servers are
        // asked again): it is remembered until it is back, or until the viewer moves.
        var focusedRow = currentRow?.id
        if let away = rowAway, Date().timeIntervalSince(away.since) < 30 { focusedRow = away.id }
        rows = built
        if let focusedRow, let index = built.firstIndex(where: { $0.id == focusedRow }) {
            if index != rowIndex { rowIndex = index }
            rowAway = nil
        } else if let focusedRow, mode == .rows, rowAway?.id != focusedRow {
            rowAway = (focusedRow, Date())
        }
        for row in old {
            guard let column = columns[row.id], row.items.indices.contains(column),
                  let now = built.first(where: { $0.id == row.id }) else { continue }
            let id = row.items[column].id
            if now.items.indices.contains(column), now.items[column].id == id { continue }
            if let index = now.items.firstIndex(where: { viewModel.sameTitle($0.id, id) }), index != column {
                columns[row.id] = index
            }
        }
    }

    // MARK: StageScreen

    func activate() {
        spokenEntersRow = true
        isOnScreen = true
        hasFocus = true
        startRotation()
        followFocus(immediately: stageItem == nil)
    }

    func deactivate() {
        isOnScreen = false
        stopRotation()
        cancelTrailer()
    }

    /// The top bar took or gave back the remote.
    func setHasFocus(_ focused: Bool) {
        guard hasFocus != focused else { return }
        hasFocus = focused
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        rowAway = nil
        // VoiceOver names the row after a move up or down, not along a row.
        spokenEntersRow = !direction.isHorizontal
        switch mode {
        case .hero:
            switch direction {
            case .left, .right:
                let next = heroAction.rawValue + direction.step
                guard let action = HeroAction(rawValue: next) else {
                    // Past Play or More Info: the previous or next featured
                    // title, as the Mac's hero arrows do.
                    return stepHero(direction) ? .handled : edge(direction)
                }
                heroAction = action
            case .down:
                guard !rows.isEmpty else { return edge(direction) }
                withAnimation(StageMotion.rowTravel) {
                    mode = .rows
                    rowIndex = 0
                }
                followFocus()
            case .up:
                return .exitUp
            }
        case .rows:
            guard let row = currentRow else { return .edge }
            switch direction {
            case .left, .right:
                let next = column(of: row) + direction.step
                guard row.items.indices.contains(next) else { return edge(direction) }
                withAnimation(StageMotion.rowSlide) { columns[row.id] = next }
                followFocus()
                prefetch(row: row, around: next)
            case .down:
                guard rowIndex + 1 < rows.count else { return edge(direction) }
                withAnimation(StageMotion.rowTravel) { rowIndex += 1 }
                followFocus()
            case .up:
                if rowIndex == 0, !showsHero { return .exitUp }
                withAnimation(StageMotion.rowTravel) {
                    if rowIndex == 0 { mode = .hero } else { rowIndex -= 1 }
                }
                followFocus()
            }
        }
        return .handled
    }

    func select() {
        guard let item = focusedItem else { return }
        if StageMoodPicks.shared.handleSelect(item) {
            // A new mood: focus goes back to the first pick.
            if let row = currentRow { withAnimation(StageMotion.rowSlide) { columns[row.id] = 0 } }
            return
        }
        switch mode {
        case .hero:
            switch heroAction {
            case .play: playsDirectly(item) ? navigator?.play(item) : navigator?.openDetails(item)
            case .info: navigator?.openDetails(item)
            }
        case .rows:
            // Without Plex, Continue Watching resumes through Details and its sources.
            if selectUpcoming(item) { return }
            if currentRow?.id == continueWatchingRowID, playsDirectly(item) {
                navigator?.play(item)
            } else if currentRow?.id == continueWatchingRowID {
                openContinueWatchingDetails(item)
            } else {
                navigator?.openDetails(item)
            }
        }
    }

    func back() -> Bool {
        rowAway = nil
        guard mode == .rows else { return false }
        if showsHero {
            withAnimation(StageMotion.rowTravel) { mode = .hero }
        } else {
            guard rowIndex > 0 else { return false }
            withAnimation(StageMotion.rowTravel) { rowIndex = 0 }
        }
        followFocus()
        return true
    }

    func playPause() {
        guard let item = focusedItem else { return }
        if StageMoodPicks.shared.handleSelect(item) {
            // A new mood: focus goes back to the first pick.
            if let row = currentRow { withAnimation(StageMotion.rowSlide) { columns[row.id] = 0 } }
            return
        }
        playsDirectly(item) ? navigator?.play(item) : navigator?.openDetails(item)
    }

    func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .edge
    }

    // MARK: Stage

    /// Points the stage at the focused title after a short pause, and restarts
    /// the trailer countdown.
    func followFocus(immediately: Bool = false) {
        stageTask?.cancel()
        cancelTrailer()
        guard let target = focusedItem else { return }
        stageTask = Task { [weak self] in
            if !immediately {
                try? await Task.sleep(nanoseconds: UInt64(StageMotion.stageFollowDelay * 1_000_000_000))
            }
            guard let self, !Task.isCancelled else { return }
            if self.stageItem?.id != target.id {
                self.stageItem = target
            }
            self.metadata.load(for: target, using: self.viewModel)
            self.warmNeighbours()
            if self.ambientItem?.id != target.id {
                self.ambientItem = target
            }
            self.scheduleTrailer(for: target)
        }
    }

    /// Resolves the next titles in the focused row ahead of time, so the stage
    /// has their logo and backdrop the moment focus reaches them.
    private func warmNeighbours() {
        guard mode == .rows, let row = currentRow else { return }
        let column = column(of: row)
        for item in row.items.dropFirst(column + 1).prefix(2) {
            metadata.load(for: item, using: viewModel)
        }
    }

    private func scheduleTrailer(for item: MediaItem) {
        trailerTask?.cancel()
        guard isOnScreen, preferences.stageTrailersEnabled else { return }
        let delay = preferences.stageTrailerDelay
        trailerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard let self, !Task.isCancelled, self.isOnScreen, self.stageItem?.id == item.id else { return }
            // Apple TV trailers first (MyBluray), then YouTube, as on Details.
            if let apple = await StageTrailerLookup.appleTrailerURL(for: item) {
                guard !Task.isCancelled, self.isOnScreen, self.stageItem?.id == item.id else { return }
                print("[Trailer] stage: Apple TV trailer")
                self.trailer.play(url: apple, muted: self.preferences.stageTrailersMuted, autoplay: true)
                return
            }
            guard !Task.isCancelled, self.isOnScreen, self.stageItem?.id == item.id else { return }
            guard let key = await StageTrailerLookup.youtubeKey(for: item, using: self.viewModel) else { return }
            guard !Task.isCancelled, self.isOnScreen, self.stageItem?.id == item.id else { return }
            print("[Trailer] stage: YouTube trailer")
            self.trailer.play(youtubeKey: key, muted: self.preferences.stageTrailersMuted, loops: false, autoplay: true)
        }
    }

    private func cancelTrailer() {
        trailerTask?.cancel()
        trailerTask = nil
        trailer.stop()
    }

    private func prefetch(row: Row, around index: Int) {
        let upcoming = row.items.dropFirst(index + 6).prefix(3)
        StageImageLoader.prefetch(upcoming.map { row.kind.isPoster ? StageArt.poster($0) : StageArt.landscape($0) })
        if row.items.indices.contains(index + 1) {
            StageImageLoader.prefetch([StageArt.backdrop(row.items[index + 1])])
        }
    }

    // MARK: Hero rotation

    func startRotation() {
        stopRotation()
        rotationTimer = Timer.scheduledTimer(withTimeInterval: StageMotion.heroRotation, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.settings.heroAutoRotate, self.mode == .hero, self.heroItems.count > 1, self.trailer.phase != .playing else { return }
                self.heroIndex = (self.heroIndex + 1) % self.heroItems.count
                self.followFocus(immediately: true)
            }
        }
    }

    private func stopRotation() {
        rotationTimer?.invalidate()
        rotationTimer = nil
    }
}

// MARK: - Demo data for UI tests

#if DEBUG
/// `-stageDemo` launch argument: fills Home from TMDB so the UI tests can drive
/// the new screens in a simulator that is not signed in to Plex.
enum StageDemo {
    static var isEnabled: Bool { ProcessInfo.processInfo.arguments.contains("-stageDemo") }

    @MainActor
    static func rows() async -> [StageHomeController.Row] {
        async let trending = fetch("all", window: "week")
        async let movies = fetch("movie", window: "week")
        async let shows = fetch("tv", window: "week")
        async let today = fetch("movie", window: "day")
        let all = await [
            ("demo-trending", "Trending Now", StageHomeController.RowKind.poster, trending),
            ("demo-today", "Recently Added Movies", .poster, today),
            ("demo-movies", "Popular Movies", .landscape, movies),
            ("demo-shows", "Popular Shows", .poster, shows),
        ]
        return all.compactMap { id, title, kind, items in
            items.isEmpty ? nil : StageHomeController.Row(id: id, title: title, kind: kind, items: items)
        }
    }

    private static func fetch(_ media: String, window: String) async -> [MediaItem] {
        guard let response = try? await APIClient.shared.getTMDBTrending(mediaType: media, timeWindow: window) else { return [] }
        return await withTaskGroup(of: (Int, MediaItem?).self) { group in
            for (index, entry) in response.results.prefix(14).enumerated() {
                group.addTask {
                    let type = entry.media_type ?? (media == "tv" ? "tv" : "movie")
                    TitleReleases.note(type, entry.id, entry.release_date ?? entry.first_air_date)
                    guard type == "movie" || type == "tv", let backdrop = entry.backdrop_path, let poster = entry.poster_path else { return (index, nil) }
                    let logo = await logo(mediaType: type, id: entry.id)
                    let item = MediaItem(
                        id: "tmdb:\(type):\(entry.id)",
                        title: entry.title ?? entry.name ?? "",
                        type: type == "tv" ? "show" : "movie",
                        thumb: "https://image.tmdb.org/t/p/w500\(poster)",
                        art: "https://image.tmdb.org/t/p/w1280\(backdrop)",
                        logo: logo,
                        year: Int((entry.release_date ?? entry.first_air_date ?? "").prefix(4)),
                        rating: entry.vote_average,
                        duration: nil,
                        viewOffset: nil,
                        summary: entry.overview,
                        grandparentTitle: nil,
                        grandparentThumb: nil,
                        grandparentArt: nil,
                        parentIndex: nil,
                        index: nil
                    )
                    return (index, item)
                }
            }
            var items: [(Int, MediaItem)] = []
            for await (index, item) in group { if let item { items.append((index, item)) } }
            return items.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func logo(mediaType: String, id: Int) async -> String? {
        guard let images = try? await APIClient.shared.getTMDBImages(mediaType: mediaType, id: String(id)) else { return nil }
        let logos = (images.logos ?? []).filter { !$0.file_path.hasSuffix(".svg") }
        let best = logos.first { $0.iso_639_1 == "en" } ?? logos.first { $0.iso_639_1 == nil } ?? logos.first
        return best.map { "https://image.tmdb.org/t/p/w500\($0.file_path)" }
    }
}
#endif
