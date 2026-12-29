//
//  StageLibrary.swift
//  FlixorTV
//
//  The Library tab: one entry in the top bar, and the Mac's Library header
//  (LibraryFilterBarView) inside it: each Plex library (Movies, TV Shows, ...)
//  as a large text tab with the current one's count, Collections and Physical
//  after them, then search, Genre (when the chips are off), Year, Sort and the
//  grid/list toggle on the right of the same line, and the genre chips under
//  it, over a poster grid or the Mac's list. Settings > Library (the Mac's
//  LibraryScreenSettings) sets the poster size, spacing, captions, genre
//  chips, the order of the libraries, the Collections tab, which library opens
//  first and what is remembered.
//
//  Focus places: `library.header.N` (the tabs, then the controls, left to
//  right), `library.genres.N`, `library.line.L.C` (in the list, C is 0).
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageLibraryController: ObservableObject, StageTab {
    /// The stops on the header line, left to right.
    enum Chip: Equatable {
        case section(TVLibraryViewModel.LibrarySectionSummary)
        case collections
        /// The MyBluray disc collection (Stage/Integrations/StagePhysical.swift).
        case physical
        /// In an opened collection: "Collections" (back to all of them), then its name.
        case closeCollection
        case openCollection
        case search
        case genre
        case year
        case sort
        case grid
        case list
    }

    /// Posters across, from Settings > Library > Poster Size (bigger posters, fewer across).
    static var columns: Int {
        let size = LibraryScreenSettings.shared.posterSize.resolved(homeSize: CardStyleStore.shared.posterSize.rawValue)
        switch size {
        case .small: return 8
        case .medium: return 7
        case .large: return 6
        case .xlarge: return 5
        }
    }
    static let collectionColumns = 4
    static let headerRow = "header"
    static let genresRow = "genres"

    let viewModel: TVLibraryViewModel
    let board = FocusBoard()
    let settings = LibraryScreenSettings.shared
    weak var navigator: StageNavigator?

    @Published private(set) var hasFocus = false
    private var cancellables: Set<AnyCancellable> = []
    private var startedOnPreferredTab = false
    /// A library just chosen whose remembered sort and filters wait for its genres and years.
    private var pendingRestore: String?
    private var lastSectionID: String?

    init(viewModel: TVLibraryViewModel) {
        self.viewModel = viewModel
        viewModel.objectWillChange
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.sectionMayHaveChanged()
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        // Settings > Library and Home > Cards change the grid and the chips.
        Publishers.Merge5(
            settings.objectWillChange.map { _ in () },
            CardStyleStore.shared.objectWillChange.map { _ in () },
            TVProfileSettings.shared.objectWillChange.map { _ in () },
            MyBluraySettingsStore.shared.objectWillChange.map { _ in () },
            StagePhysicalCollectionStore.shared.objectWillChange.map { _ in () }
        )
        .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
        .sink { [weak self] in
            self?.rebuild()
            self?.objectWillChange.send()
        }
        .store(in: &cancellables)
        // Settings > Library > Remember > Grid or List View.
        if settings.rememberViewMode, let mode = TVLibraryViewModel.ViewMode(rawValue: settings.lastViewMode ?? "") {
            viewModel.viewMode = mode
        }
        rebuild()
    }

    // MARK: Content

    var showsCollections: Bool { viewModel.contentTab == .collections }
    var openCollectionTitle: String? { viewModel.activeCollectionTitle }
    var entries: [TVLibraryViewModel.LibraryEntry] { viewModel.visibleItems }
    var collections: [TVLibraryViewModel.CollectionEntry] { viewModel.collections }

    /// The libraries shown as options: those turned on in Settings > Content,
    /// in the order set in Settings > Library.
    var sections: [TVLibraryViewModel.LibrarySectionSummary] {
        let filter = PlexLibraryFilter(enabledKeys: TVProfileSettings.shared.enabledLibraryKeys)
        let visible = viewModel.sections.filter { filter.shows($0.id) }
        return settings.ordered(visible) { $0.id }
    }

    /// One-click genres under the header (Settings > Library > Genre Chips).
    var showsGenreChips: Bool {
        settings.showGenreChips && !showsCollections && openCollectionTitle == nil && !viewModel.genres.isEmpty
    }

    /// "All" followed by the library's genres.
    var genreChips: [String] { ["All"] + viewModel.genres.map(\.label) }

    func isGenreSelected(_ index: Int) -> Bool {
        index == 0 ? viewModel.selectedGenre == nil : viewModel.genres.indices.contains(index - 1) && viewModel.selectedGenre?.id == viewModel.genres[index - 1].id
    }

    var headerChips: [StageHeaderChip] {
        genreChips.enumerated().map { StageHeaderChip(id: $0.offset, title: $0.element, selected: isGenreSelected($0.offset)) }
    }

    /// Search text is set (the Mac's `isSearching`): only the current tab stays.
    var isSearching: Bool { !viewModel.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty }

    /// The list layout (the Mac's grid/list toggle); Collections are always a grid.
    var showsList: Bool { viewModel.viewMode == .list && !showsCollections }

    var chips: [Chip] {
        var list: [Chip]
        if openCollectionTitle != nil {
            list = [.closeCollection, .openCollection]
        } else {
            list = sections.map(Chip.section)
            if settings.showCollectionsTab || showsCollections { list.append(.collections) }
            // The Mac's Physical tab: while MyBluray's Library option is on, hidden
            // once the key turns out to have no Blu-ray.com login.
            if showsPhysical { list.append(.physical) }
            if isSearching { list = list.filter(isSelected) }
        }
        // The Mac shows the controls for a library, not for Collections.
        if !showsCollections {
            list.append(.search)
            if openCollectionTitle == nil {
                if !viewModel.genres.isEmpty, !settings.showGenreChips { list.append(.genre) }
                if !viewModel.years.isEmpty { list.append(.year) }
            }
            list += [.sort, .grid, .list]
        }
        return list
    }

    func label(_ chip: Chip) -> String {
        switch chip {
        case .section(let section): return section.title
        case .collections, .closeCollection: return "Collections"
        case .openCollection: return openCollectionTitle ?? "Collection"
        case .physical: return "Physical"
        case .search: return "Search"
        case .genre: return "Genre"
        case .year: return "Year"
        case .sort: return "Sort"
        case .grid: return "Grid"
        case .list: return "List"
        }
    }

    func isSelected(_ chip: Chip) -> Bool {
        switch chip {
        case .section(let section): return !showsCollections && openCollectionTitle == nil && viewModel.activeSection?.id == section.id
        case .collections: return showsCollections
        case .openCollection: return true
        case .grid: return !showsList
        case .list: return showsList
        default: return false
        }
    }

    /// The count beside the current tab (the Mac's `countText`); while
    /// searching it counts the matches.
    var countText: String? {
        if viewModel.isLoading && itemCount == 0 { return nil }
        if showsCollections { return collections.isEmpty ? nil : collections.count.formatted() }
        if isSearching || openCollectionTitle != nil { return entries.count.formatted() }
        if let total = viewModel.activeTotal { return total.formatted() }
        return entries.isEmpty ? nil : entries.count.formatted()
    }

    /// The header line as drawn and spoken.
    var headerItems: [StageHeaderItem] {
        let chips = chips
        let tabCount = chips.filter(Self.isTab).count
        var tabIndex = 0
        return chips.enumerated().map { index, chip in
            let id = "\(index)-\(label(chip))"
            switch chip {
            case .section, .collections, .physical, .closeCollection, .openCollection:
                let selected = isSelected(chip)
                let count = selected ? countText : nil
                defer { tabIndex += 1 }
                let what = chip == .physical ? "your disc collection" : (chip == .closeCollection ? "back to all collections" : nil)
                return StageHeaderItem(id: id, kind: .tab(title: label(chip), count: count, selected: selected),
                                       spoken: StageSpoken.join([label(chip), count.map { "\($0) titles" }, selected ? "selected" : nil, what,
                                                                 StageSpoken.position(tabIndex, of: tabCount)]))
            case .search:
                let query = viewModel.searchQuery
                return StageHeaderItem(id: id, kind: .search(query: query),
                                       spoken: query.isEmpty ? "Search \(currentTitle), button" : StageSpoken.join(["Search", query, "select to change it, Back clears it"]))
            case .genre:
                let value = viewModel.selectedGenre?.label ?? "All"
                return StageHeaderItem(id: id, kind: .menu(label: "Genre", value: value, systemImage: nil, active: viewModel.selectedGenre != nil),
                                       spoken: StageSpoken.join(["Genre", value, "menu"]))
            case .year:
                let value = viewModel.selectedYear?.label ?? "Any"
                return StageHeaderItem(id: id, kind: .menu(label: "Year", value: value, systemImage: nil, active: viewModel.selectedYear != nil),
                                       spoken: StageSpoken.join(["Year", value, "menu"]))
            case .sort:
                let value = Self.sortLabel(viewModel.sort)
                return StageHeaderItem(id: id, kind: .menu(label: nil, value: value, systemImage: "arrow.up.arrow.down", active: false),
                                       spoken: StageSpoken.join(["Sort", value, "menu"]))
            case .grid, .list:
                let selected = isSelected(chip)
                return StageHeaderItem(id: id, kind: .segment(systemImage: chip == .grid ? "square.grid.2x2" : "list.bullet", selected: selected),
                                       spoken: StageSpoken.join([chip == .grid ? "Grid" : "List", selected ? "selected" : nil]))
            }
        }
    }

    /// The tabs the line has when not searching, so their size stays put.
    var tabTotal: Int {
        if openCollectionTitle != nil { return 2 }
        return sections.count + (settings.showCollectionsTab || showsCollections ? 1 : 0) + (showsPhysical ? 1 : 0)
    }

    private static func isTab(_ chip: Chip) -> Bool {
        switch chip {
        case .section, .collections, .physical, .closeCollection, .openCollection: return true
        default: return false
        }
    }

    /// The library's name, for "Search movies".
    private var currentTitle: String { viewModel.activeSection?.title ?? "Library" }

    /// What the sort pill shows: the Mac's `LibrarySortField.shortLabel`.
    static func sortLabel(_ option: TVLibraryViewModel.SortOption) -> String {
        switch option {
        case .dateAddedDesc: return "Newest added"
        case .dateAddedAsc: return "Oldest added"
        case .titleAsc: return "Title A–Z"
        case .titleDesc: return "Title Z–A"
        case .yearDesc: return "Newest releases"
        case .yearAsc: return "Oldest releases"
        case .ratingDesc: return "Top rated"
        case .ratingAsc: return "Lowest rated"
        }
    }

    var gridColumns: Int { showsCollections ? Self.collectionColumns : (showsList ? 1 : Self.columns) }
    var itemCount: Int { showsCollections ? collections.count : entries.count }
    var lineCount: Int { (itemCount + gridColumns - 1) / gridColumns }

    private func rebuild() {
        var rows = [BoardRow(id: Self.headerRow, count: chips.count)]
        if showsGenreChips { rows.append(BoardRow(id: Self.genresRow, count: genreChips.count)) }
        let columns = gridColumns
        for line in 0..<lineCount {
            rows.append(BoardRow(id: "line-\(line)", count: min(columns, itemCount - line * columns), isGrid: true))
        }
        board.setRows(rows)
    }

    /// The grid line that has focus, or nil while focus is on the header.
    var focusedLine: Int? {
        guard let row = board.currentRow, row.isGrid else { return nil }
        return Int(row.id.dropFirst(5))
    }

    // MARK: StageTab

    var hidesBar: Bool { (focusedLine ?? 0) >= 1 }

    var focusPlace: String {
        if let line = focusedLine { return "library.line.\(line).\(board.currentColumn)" }
        if board.currentRow?.id == Self.genresRow { return "library.genres.\(board.currentColumn)" }
        return "library.header.\(board.currentColumn)"
    }

    func setHasFocus(_ focused: Bool) { hasFocus = focused }

    var showsPhysical: Bool {
        MyBluraySettingsStore.shared.isOn(.librarySection) && StagePhysicalCollectionStore.shared.phase != .notConnected
    }

    func activate() {
        startOnPreferredTab()
        // Learn early whether the Physical option has anything to show.
        if MyBluraySettingsStore.shared.isOn(.librarySection) {
            Task { await StagePhysicalCollectionStore.shared.load() }
        }
        Task {
            await viewModel.loadIfNeeded(preferredKind: nil)
            // A remembered library that no longer exists (or is turned off) falls back to the first one.
            if let active = viewModel.activeSection, !sections.contains(where: { $0.id == active.id }), let first = sections.first {
                viewModel.selectSection(first)
            }
        }
    }

    /// The library the Library opens on (Settings > Library > Open Library On):
    /// the one used last, or a chosen one, or Collections. Set before the
    /// libraries load so the grid loads once, for the right library.
    private func startOnPreferredTab() {
        guard !startedOnPreferredTab, viewModel.activeSection == nil else { return }
        startedOnPreferredTab = true
        let tab = settings.defaultTab == LibraryScreenSettings.lastUsedTab ? (settings.lastTab ?? "") : settings.defaultTab
        if tab == LibraryScreenSettings.collectionsTab, settings.showCollectionsTab {
            viewModel.contentTab = .collections
        } else if tab.hasPrefix("section:") {
            let id = String(tab.dropFirst("section:".count))
            viewModel.activeSection = TVLibraryViewModel.LibrarySectionSummary(id: id, title: "", kind: .other)
        }
    }

    // MARK: Remembered sort and filters

    /// A different library became active: bring back its sort now, and its
    /// filters once its genres and years have loaded.
    private func sectionMayHaveChanged() {
        let id = viewModel.activeSection?.id
        if id != lastSectionID {
            lastSectionID = id
            guard let id else { return }
            if settings.rememberSort, let raw = settings.rememberedSort(section: id), let saved = TVLibraryViewModel.SortOption(rawValue: raw), saved != viewModel.sort {
                viewModel.sort = saved
            }
            pendingRestore = id
        }
        if let pending = pendingRestore, pending == id, !viewModel.isLoading {
            pendingRestore = nil
            restoreFilters(for: pending)
        }
    }

    private func restoreFilters(for id: String) {
        let saved = settings.rememberFilters ? settings.rememberedFilters(section: id) : [:]
        let genre = saved["genre"].flatMap { value in viewModel.genres.first { $0.id == value } }
        let year = saved["year"].flatMap { value in viewModel.years.first { $0.id == value } }
        // Filters belong to one library: without a remembered one, start clear.
        if viewModel.selectedGenre?.id != genre?.id { viewModel.updateGenre(genre) }
        if viewModel.selectedYear?.id != year?.id { viewModel.updateYear(year) }
    }

    private func saveFilters() {
        guard settings.rememberFilters, let id = viewModel.activeSection?.id else { return }
        var filters: [String: String] = [:]
        filters["genre"] = viewModel.selectedGenre?.id
        filters["year"] = viewModel.selectedYear?.id
        settings.setRememberedFilters(filters, section: id)
    }

    private func saveSort() {
        guard settings.rememberSort, let id = viewModel.activeSection?.id else { return }
        settings.setRememberedSort(viewModel.sort.rawValue, section: id)
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        let outcome = board.move(direction)
        if let line = focusedLine, !showsCollections, line >= lineCount - 3, let last = entries.last {
            viewModel.loadMoreIfNeeded(currentItem: last)
        }
        objectWillChange.send()
        return outcome
    }

    func select() {
        if let line = focusedLine {
            let index = line * gridColumns + board.currentColumn
            if showsCollections {
                guard collections.indices.contains(index) else { return }
                Task {
                    await viewModel.openCollection(collections[index])
                    board.focus(row: Self.headerRow, column: 1)
                }
            } else if entries.indices.contains(index) {
                navigator?.openDetails(entries[index].media)
            }
            return
        }
        if board.currentRow?.id == Self.genresRow {
            // As on the Mac, the selected genre's chip clears it again.
            let index = board.currentColumn
            let genre = index == 0 ? nil : viewModel.genres[safe: index - 1]
            viewModel.updateGenre(genre != nil && genre?.id == viewModel.selectedGenre?.id ? nil : genre)
            saveFilters()
            return
        }
        let chips = chips
        guard chips.indices.contains(board.currentColumn) else { return }
        switch chips[board.currentColumn] {
        case .section(let section):
            viewModel.contentTab = .library
            viewModel.selectSection(section)
            settings.lastTab = LibraryScreenSettings.sectionTab(section.id)
        case .collections:
            viewModel.contentTab = .collections
            settings.lastTab = LibraryScreenSettings.collectionsTab
        case .physical:
            navigator?.openPhysicalCollection()
        case .closeCollection:
            closeCollection()
        case .openCollection:
            break
        case .search:
            openSearch()
        case .sort:
            // The Mac's eight sorts (a field, then an order) as one list.
            let options = TVLibraryViewModel.SortOption.allCases
            navigator?.pick(title: "Sort by", options: options.map(Self.sortLabel), selected: options.firstIndex(of: viewModel.sort)) { [weak self] index in
                self?.viewModel.sort = options[index]
                self?.saveSort()
            }
        case .genre:
            let genres = viewModel.genres
            navigator?.pick(title: "Genre", options: ["All genres"] + genres.map(\.label),
                            selected: viewModel.selectedGenre.flatMap { genres.firstIndex(of: $0) }.map { $0 + 1 } ?? 0) { [weak self] index in
                self?.viewModel.updateGenre(index == 0 ? nil : genres[index - 1])
                self?.saveFilters()
            }
        case .year:
            let years = viewModel.years
            navigator?.pick(title: "Year", options: ["Any year"] + years.map(\.label),
                            selected: viewModel.selectedYear.flatMap { years.firstIndex(of: $0) }.map { $0 + 1 } ?? 0) { [weak self] index in
                self?.viewModel.updateYear(index == 0 ? nil : years[index - 1])
                self?.saveFilters()
            }
        case .grid:
            setViewMode(.grid)
        case .list:
            setViewMode(.list)
        }
    }

    /// The Mac's search in the header: filters the titles already loaded.
    private func openSearch() {
        func apply(_ text: String) {
            viewModel.searchQuery = text.trimmingCharacters(in: .whitespacesAndNewlines)
            rebuild()
            // The tabs shrink to the current one while searching: stay on the search control.
            if let index = chips.firstIndex(of: .search) { board.focus(row: Self.headerRow, column: index) }
            objectWillChange.send()
        }
        #if DEBUG
        if let typed = StageAIDebugTyping.next() {
            apply(typed)
            return
        }
        #endif
        let title = currentTitle
        navigator?.textEntry = StageTextEntryRequest(title: "Search \(title)", text: viewModel.searchQuery,
                                                     placeholder: "Search \(title.lowercased())", secure: false) { text in apply(text) }
    }

    private func clearSearch() {
        viewModel.searchQuery = ""
        rebuild()
        if let index = chips.firstIndex(of: .search) { board.focus(row: Self.headerRow, column: index) }
        objectWillChange.send()
    }

    private func setViewMode(_ mode: TVLibraryViewModel.ViewMode) {
        guard viewModel.viewMode != mode else { return }
        viewModel.viewMode = mode
        if settings.rememberViewMode { settings.lastViewMode = mode.rawValue }
        rebuild()
        objectWillChange.send()
    }

    func back() -> Bool {
        if focusedLine != nil {
            withAnimation(StageMotion.rowTravel) { board.focus(row: Self.headerRow) }
            objectWillChange.send()
            return true
        }
        // Back clears a search first (the Mac's Escape in the search field).
        if isSearching {
            clearSearch()
            return true
        }
        if openCollectionTitle != nil {
            closeCollection()
            return true
        }
        return false
    }

    private func closeCollection() {
        Task {
            await viewModel.retry()
            viewModel.contentTab = .collections
        }
    }
}

// MARK: - View

struct StageLibraryView: View {
    @ObservedObject var controller: StageLibraryController
    @ObservedObject private var board: FocusBoard
    @Environment(\.flixorTheme) private var theme

    init(controller: StageLibraryController) {
        self.controller = controller
        _board = ObservedObject(wrappedValue: controller.board)
    }

    /// Posters fill the row at the chosen count.
    private var posterSize: CGSize {
        let columns = CGFloat(StageLibraryController.columns)
        let width = ((StageMetrics.screen.width - StageMetrics.gutter * 2 - gap * (columns - 1)) / columns).rounded(.down)
        return CGSize(width: width, height: (width * 1.5).rounded())
    }

    @ObservedObject private var settings = LibraryScreenSettings.shared
    @ObservedObject private var cardStyle = CardStyleStore.shared
    /// Collections fill four across at the chosen spacing.
    private var collectionSize: CGSize {
        let columns = CGFloat(StageLibraryController.collectionColumns)
        let width = ((StageMetrics.screen.width - StageMetrics.gutter * 2 - gap * (columns - 1)) / columns).rounded(.down)
        return CGSize(width: width, height: (width * 9 / 16).rounded())
    }
    /// Settings > Library > Spacing (the Mac's 10 and 18 point gaps at TV scale).
    private var gap: CGFloat { settings.density == .compact ? 18 : 28 }
    /// Card, the title under it, and the space to the next line.
    private var linePitch: CGFloat {
        if controller.showsList { return StageLibraryListRow.height + gap }
        return (controller.showsCollections ? collectionSize.height : posterSize.height) + (settings.titleDisplay == .none && !controller.showsCollections ? 60 : 96)
    }
    private var headerHeight: CGFloat { StageBrowseHeaderMetrics.gridTop(hasChips: controller.showsGenreChips) }
    /// Where the focused line sits once the header has scrolled away.
    private let focusLineTop: CGFloat = 250

    var body: some View {
        let line = controller.focusedLine ?? 0
        let scroll = line >= 1 ? headerHeight + CGFloat(line) * linePitch - focusLineTop : 0
        let headerFocused = controller.hasFocus && board.currentRow?.id == StageLibraryController.headerRow
        let chipsFocused = controller.hasFocus && board.currentRow?.id == StageLibraryController.genresRow

        ZStack(alignment: .topLeading) {
            theme.background
            LinearGradient(colors: [theme.surface, theme.background], startPoint: .top, endPoint: .center)

            VStack(alignment: .leading, spacing: 0) {
                StageBrowseHeaderLine(items: controller.headerItems, focused: headerFocused ? board.currentColumn : nil, nudge: board.nudge,
                                      tabTotal: controller.tabTotal)
                    .padding(.top, StageBrowseHeaderMetrics.lineTop)

                if controller.showsGenreChips {
                    StageHeaderChipRow(chips: controller.headerChips, focused: chipsFocused ? board.currentColumn : nil, nudge: board.nudge)
                        .padding(.top, StageBrowseHeaderMetrics.chipsGap)
                }

                grid
                    .padding(.top, StageBrowseHeaderMetrics.gridGap)
            }
            .padding(.horizontal, StageMetrics.gutter)
            .frame(width: StageMetrics.screen.width, alignment: .topLeading)
            .offset(y: -scroll)

            if controller.viewModel.isLoading && controller.itemCount == 0 {
                ProgressView().scaleEffect(1.6).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if controller.itemCount == 0 {
                emptyState.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
    }

    /// The Mac's empty and no-match states.
    private var emptyState: some View {
        let viewModel = controller.viewModel
        let filtered = controller.isSearching || viewModel.selectedGenre != nil || viewModel.selectedYear != nil
        return VStack(spacing: 14) {
            if let error = viewModel.errorMessage {
                Text("Unable to load library").font(.stage(34, .bold)).foregroundStyle(theme.textPrimary)
                Text(error).font(.stage(24, .medium)).foregroundStyle(theme.textSecondary).multilineTextAlignment(.center).frame(maxWidth: 900)
            } else if controller.showsCollections {
                Text("No collections in this library").font(.stage(30, .medium)).foregroundStyle(theme.textSecondary)
            } else if filtered {
                Text("No titles found").font(.stage(34, .bold)).foregroundStyle(theme.textPrimary)
                Text("Try adjusting filters or search for a different title.").font(.stage(24, .medium)).foregroundStyle(theme.textSecondary)
            } else {
                Text("Nothing here yet").font(.stage(30, .medium)).foregroundStyle(theme.textSecondary)
            }
        }
        .offset(y: 60)
    }

    private var grid: some View {
        let focusedLine = controller.focusedLine ?? 0
        let columns = controller.gridColumns
        let size = controller.showsCollections ? collectionSize : posterSize
        // Only the lines near focus are built.
        let first = max(0, focusedLine - 2)
        let last = min(controller.lineCount - 1, focusedLine + 4)
        return ZStack(alignment: .topLeading) {
            if first <= last {
                ForEach(first...last, id: \.self) { line in
                    if controller.showsList {
                        listRow(line)
                            .offset(y: CGFloat(line) * linePitch)
                    } else {
                        HStack(alignment: .top, spacing: gap) {
                            ForEach(0..<min(columns, controller.itemCount - line * columns), id: \.self) { column in
                                cell(line: line, column: column, size: size)
                            }
                        }
                        .offset(y: CGFloat(line) * linePitch)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: CGFloat(max(1, controller.lineCount)) * linePitch, alignment: .top)
    }

    @ViewBuilder
    private func listRow(_ line: Int) -> some View {
        if controller.entries.indices.contains(line) {
            let focused = controller.hasFocus && board.isFocused("line-\(line)", 0)
            StageLibraryListRow(entry: controller.entries[line], focused: focused)
                .edgeNudge(board.nudge, active: focused)
                .zIndex(focused ? 2 : 0)
        }
    }

    @ViewBuilder
    private func cell(line: Int, column: Int, size: CGSize) -> some View {
        let index = line * controller.gridColumns + column
        let focused = controller.hasFocus && board.isFocused("line-\(line)", column)
        if controller.showsCollections {
            if controller.collections.indices.contains(index) {
                let collection = controller.collections[index]
                StageGridCell(title: collection.title, subtitle: "\(collection.count) titles", focused: focused, size: size, radius: StageMetrics.landscapeRadius) {
                    CachedAsyncImage(url: collection.artwork, contentMode: .fill, showsErrorView: false) {
                        StageArtPlaceholder(title: collection.title)
                    }
                }
                .edgeNudge(board.nudge, active: focused)
            }
        } else if controller.entries.indices.contains(index) {
            let media = controller.entries[index].media
            // Settings > Library > Under Posters, shown for the poster that has focus.
            StageGridCell(title: media.title, subtitle: settings.titleDisplay == .titleAndYear ? media.year.map(String.init) : nil, focused: focused, size: size,
                          radius: StageMetrics.posterRadius, showsTitle: settings.titleDisplay != .none) {
                CachedAsyncImage(url: StageArt.poster(media), contentMode: .fill, showsErrorView: false) {
                    StageArtPlaceholder(title: media.title)
                }
            }
            .edgeNudge(board.nudge, active: focused)
        }
    }
}

/// The Mac's list layout (LibraryListRow): poster, title, year and rating,
/// and two lines of the summary, across the page.
struct StageLibraryListRow: View {
    static let height: CGFloat = 236

    let entry: TVLibraryViewModel.LibraryEntry
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    private var facts: [(icon: String, text: String)] {
        var facts: [(String, String)] = []
        if let year = entry.year ?? entry.media.year { facts.append(("calendar", String(year))) }
        if let rating = entry.rating ?? entry.media.rating, rating > 0 { facts.append(("star.fill", String(format: "%.1f", rating))) }
        return facts
    }

    var body: some View {
        let radius: CGFloat = 20
        HStack(alignment: .center, spacing: 28) {
            CachedAsyncImage(url: StageArt.poster(entry.media), contentMode: .fill, showsErrorView: false) {
                StageArtPlaceholder(title: entry.media.title)
            }
            .frame(width: 132, height: 198)
            .background(theme.surfaceElevated)
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))

            VStack(alignment: .leading, spacing: 10) {
                Text(entry.media.title).font(.stage(30, .bold)).foregroundStyle(theme.textPrimary).lineLimit(1)
                if !facts.isEmpty {
                    HStack(spacing: 24) {
                        ForEach(facts, id: \.icon) { fact in
                            HStack(spacing: 8) {
                                Image(systemName: fact.icon).font(.stage(18, .semibold))
                                Text(fact.text).font(.stage(22, .medium))
                            }
                        }
                    }
                    .foregroundStyle(Color.white.opacity(0.7))
                }
                if let summary = entry.media.summary, !summary.isEmpty {
                    Text(summary)
                        .font(.stage(22))
                        .foregroundStyle(Color.white.opacity(0.75))
                        .lineLimit(2)
                        .lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 20)
            Image(systemName: "chevron.right").font(.stage(24, .semibold)).foregroundStyle(Color.white.opacity(0.4))
        }
        .padding(.horizontal, 19)
        .frame(width: StageMetrics.screen.width - StageMetrics.gutter * 2, height: Self.height)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(Color.white.opacity(focused ? 0.12 : 0.06)))
        .stageCardFocus(focused, scale: 1.015, radius: radius)
    }
}

/// A grid card with its title under it, shown when focused (the Mac's
/// "titles under posters", following focus on a TV).
struct StageGridCell<Art: View>: View {
    let title: String
    let subtitle: String?
    let focused: Bool
    let size: CGSize
    let radius: CGFloat
    var showsTitle = true
    @ViewBuilder var art: () -> Art
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            art()
                .frame(width: size.width, height: size.height)
                .background(theme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                .stageCardFocus(focused, scale: size.width > size.height ? StageMotion.focusScaleLandscape : StageMotion.focusScalePoster, radius: radius)

            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.stage(20, .semibold)).foregroundStyle(theme.textPrimary).lineLimit(1)
                if let subtitle {
                    Text(subtitle).font(.stage(18, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
                }
            }
            .frame(width: size.width, alignment: .leading)
            .padding(.top, 26)
            .opacity(focused && showsTitle ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: focused)
        }
        .zIndex(focused ? 2 : 0)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

/// Filter and option chip: accent tint when selected, white when focused.
struct StageChip: View {
    let title: String
    let selected: Bool
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        Text(title)
            .font(.stage(23, .semibold))
            .lineLimit(1)
            .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (selected ? theme.textPrimary : theme.textSecondary))
            .padding(.horizontal, 26)
            .frame(height: 54)
            .background(
                Capsule().fill(focused ? Color.white : (selected ? theme.accent.opacity(0.24) : Color.white.opacity(0.1)))
            )
            .overlay(Capsule().strokeBorder(selected && !focused ? theme.accent : Color.clear, lineWidth: 1.5))
            .scaleEffect(focused ? 1.08 : 1)
            .animation(StageMotion.focusSpring, value: focused)
    }
}
