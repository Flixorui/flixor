//
//  StageMyList.swift
//  FlixorTV
//
//  The My List tab, with the Mac's Library-style header (MyListView): "My
//  List" as a large text tab with its count, search and sort on the right of
//  the same line, and the Mac's small chips under it (All, Movies, TV Shows,
//  In your library, Added this month) over the poster grid. Play/Pause on a
//  title removes it, standing in for the Mac's hover button and Select mode.
//
//  Focus places: `mylist.header.N` (the tab, then search and sort),
//  `mylist.chips.N`, `mylist.line.L.C`.
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageMyListController: ObservableObject, StageTab {
    /// Posters across follow Settings > Library > Poster Size, as on the Mac.
    static var columns: Int { StageLibraryController.columns }
    static let headerRow = "header"
    static let chipsRow = "chips"

    enum Chip: Equatable {
        case all, movies, shows, inLibrary, recent
    }

    let viewModel: TVMyListViewModel
    let board = FocusBoard()
    weak var navigator: StageNavigator?

    @Published private(set) var hasFocus = false
    /// The Mac's "In your library" and "Added this month" chips (for this visit, as on the Mac).
    @Published private(set) var inLibraryOnly = false
    @Published private(set) var recentOnly = false
    private var cancellables: Set<AnyCancellable> = []

    init(viewModel: TVMyListViewModel) {
        self.viewModel = viewModel
        viewModel.attach(TVWatchlistController.shared)
        viewModel.objectWillChange
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        board.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        Publishers.Merge(LibraryScreenSettings.shared.objectWillChange.map { _ in () }, CardStyleStore.shared.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        rebuild()
    }

    /// The view model's filter, sort and search, then the two Mac chips it lacks.
    var items: [TVMyListViewModel.WatchlistItem] {
        var items = viewModel.visibleItems
        if inLibraryOnly { items = items.filter { $0.source == .plex || $0.source == .both } }
        if recentOnly {
            let cutoff = Calendar.current.date(byAdding: .day, value: -30, to: Date()) ?? .distantPast
            items = items.filter { ($0.dateAdded ?? .distantPast) >= cutoff }
        }
        return items
    }

    private var movieCount: Int { viewModel.items.filter { $0.mediaType == .movie }.count }
    private var showCount: Int { viewModel.items.filter { $0.mediaType == .show }.count }
    var isSearching: Bool { !viewModel.searchQuery.trimmingCharacters(in: .whitespaces).isEmpty }

    var chips: [Chip] {
        var chips: [Chip] = [.all]
        if movieCount > 0 { chips.append(.movies) }
        if showCount > 0 { chips.append(.shows) }
        if viewModel.items.contains(where: { $0.source == .plex || $0.source == .both }) { chips.append(.inLibrary) }
        chips.append(.recent)
        return chips
    }

    var headerChips: [StageHeaderChip] {
        chips.enumerated().map { index, chip in
            switch chip {
            case .all: return StageHeaderChip(id: index, title: "All", selected: viewModel.filter == .all)
            case .movies: return StageHeaderChip(id: index, title: "Movies", count: movieCount.formatted(), selected: viewModel.filter == .movies)
            case .shows: return StageHeaderChip(id: index, title: "TV Shows", count: showCount.formatted(), selected: viewModel.filter == .shows)
            case .inLibrary: return StageHeaderChip(id: index, title: "In your library", selected: inLibraryOnly)
            case .recent: return StageHeaderChip(id: index, title: "Added this month", selected: recentOnly)
            }
        }
    }

    /// "My List" with its count, then search and sort.
    var headerItems: [StageHeaderItem] {
        let count = viewModel.isLoading && viewModel.items.isEmpty ? nil : viewModel.items.count.formatted()
        let query = viewModel.searchQuery
        return [
            StageHeaderItem(id: "tab", kind: .tab(title: "My List", count: count, selected: true),
                            spoken: StageSpoken.join(["My List", count.map { "\($0) titles" }, "selected"])),
            StageHeaderItem(id: "search", kind: .search(query: query),
                            spoken: query.isEmpty ? "Search My List, button" : StageSpoken.join(["Search", query, "select to change it, Back clears it"])),
            StageHeaderItem(id: "sort", kind: .menu(label: nil, value: viewModel.sort.title, systemImage: "arrow.up.arrow.down", active: false),
                            spoken: StageSpoken.join(["Sort", viewModel.sort.title, "menu"])),
        ]
    }

    private func rebuild() {
        var rows = [BoardRow(id: Self.headerRow, count: headerItems.count), BoardRow(id: Self.chipsRow, count: chips.count)]
        let items = items.count
        let columns = Self.columns
        for line in 0..<((items + columns - 1) / columns) {
            rows.append(BoardRow(id: StageChipGrid.lineRow(line), count: min(columns, items - line * columns), isGrid: true))
        }
        board.setRows(rows)
    }

    var focusedLine: Int? { StageChipGrid.focusedLine(board) }

    var focusedItem: TVMyListViewModel.WatchlistItem? {
        guard let line = focusedLine else { return nil }
        let index = line * Self.columns + board.currentColumn
        let items = items
        return items.indices.contains(index) ? items[index] : nil
    }

    // MARK: StageTab

    var hidesBar: Bool { (focusedLine ?? 0) >= 1 }

    var focusPlace: String {
        if let line = focusedLine { return "mylist.line.\(line).\(board.currentColumn)" }
        if board.currentRow?.id == Self.chipsRow { return "mylist.chips.\(board.currentColumn)" }
        return "mylist.header.\(board.currentColumn)"
    }

    func setHasFocus(_ focused: Bool) { hasFocus = focused }

    func activate() {
        Task { await viewModel.load() }
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome { board.move(direction) }

    func select() {
        if let item = focusedItem {
            navigator?.openDetails(item.mediaItem)
            return
        }
        guard focusedLine == nil else { return }
        let column = board.currentColumn
        if board.currentRow?.id == Self.chipsRow {
            let chips = chips
            guard chips.indices.contains(column) else { return }
            // As on the Mac, Movies and TV Shows turn back to All when chosen again.
            switch chips[column] {
            case .all: viewModel.filter = .all
            case .movies: viewModel.filter = viewModel.filter == .movies ? .all : .movies
            case .shows: viewModel.filter = viewModel.filter == .shows ? .all : .shows
            case .inLibrary: inLibraryOnly.toggle()
            case .recent: recentOnly.toggle()
            }
            rebuild()
            return
        }
        switch column {
        case 1: openSearch()
        case 2:
            let options = TVMyListViewModel.SortOption.allCases
            navigator?.pick(title: "Sort", options: options.map(\.title), selected: options.firstIndex(of: viewModel.sort)) { [weak self] index in
                self?.viewModel.sort = options[index]
            }
        default: break
        }
    }

    private func openSearch() {
        let apply: (String) -> Void = { [weak self] text in
            self?.viewModel.searchQuery = text.trimmingCharacters(in: .whitespacesAndNewlines)
            self?.rebuild()
        }
        #if DEBUG
        if let typed = StageAIDebugTyping.next() {
            apply(typed)
            return
        }
        #endif
        navigator?.textEntry = StageTextEntryRequest(title: "Search My List", text: viewModel.searchQuery, placeholder: "Search My List", secure: false, commit: apply)
    }

    func back() -> Bool {
        if focusedLine != nil {
            withAnimation(StageMotion.rowTravel) { board.focus(row: Self.chipsRow) }
            return true
        }
        // Back clears a search first (the Mac's Escape in the search field).
        if isSearching {
            viewModel.searchQuery = ""
            rebuild()
            return true
        }
        return false
    }

    /// Play/Pause offers to remove the focused title, and asks first.
    func playPause() {
        guard let item = focusedItem else { return }
        navigator?.pick(title: item.title, options: ["Remove from My List", "Keep"], selected: 1) { [weak self] index in
            guard index == 0 else { return }
            Task {
                await self?.viewModel.remove(item: item)
                self?.navigator?.showToast("Removed \(item.title) from My List")
            }
        }
    }
}

struct StageMyListView: View {
    @ObservedObject var controller: StageMyListController
    @ObservedObject private var board: FocusBoard
    @ObservedObject private var settings = LibraryScreenSettings.shared
    @Environment(\.flixorTheme) private var theme

    init(controller: StageMyListController) {
        self.controller = controller
        _board = ObservedObject(wrappedValue: controller.board)
    }

    /// Settings > Library > Spacing, as on the Mac (the same grid as the Library).
    private var gap: CGFloat { settings.density == .compact ? 18 : 28 }

    /// Posters fill the row at the chosen count.
    private var posterSize: CGSize {
        let columns = CGFloat(StageMyListController.columns)
        let width = ((StageMetrics.screen.width - StageMetrics.gutter * 2 - gap * (columns - 1)) / columns).rounded(.down)
        return CGSize(width: width, height: (width * 1.5).rounded())
    }

    private var linePitch: CGFloat { posterSize.height + 96 }
    private let focusLineTop: CGFloat = 250

    var body: some View {
        let items = controller.items
        let line = controller.focusedLine ?? 0
        let scroll = line >= 1 ? StageBrowseHeaderMetrics.gridTop(hasChips: true) + CGFloat(line) * linePitch - focusLineTop : 0
        let row = controller.hasFocus ? board.currentRow?.id : nil

        ZStack(alignment: .topLeading) {
            theme.background
            LinearGradient(colors: [theme.surface, theme.background], startPoint: .top, endPoint: .center)

            VStack(alignment: .leading, spacing: 0) {
                ZStack(alignment: .trailing) {
                    StageBrowseHeaderLine(items: controller.headerItems,
                                          focused: row == StageMyListController.headerRow ? board.currentColumn : nil, nudge: board.nudge)
                }
                .padding(.top, StageBrowseHeaderMetrics.lineTop)

                HStack(spacing: 0) {
                    StageHeaderChipRow(chips: controller.headerChips, focused: row == StageMyListController.chipsRow ? board.currentColumn : nil, nudge: board.nudge)
                }
                .overlay(alignment: .trailing) {
                    if !items.isEmpty {
                        Text("Play/Pause to remove a title").font(.stage(20, .medium)).foregroundStyle(theme.textTertiary)
                    }
                }
                .padding(.top, StageBrowseHeaderMetrics.chipsGap)

                grid(items, focusedLine: line)
                    .padding(.top, StageBrowseHeaderMetrics.gridGap)
            }
            .padding(.horizontal, StageMetrics.gutter)
            .frame(width: StageMetrics.screen.width, alignment: .topLeading)
            .offset(y: -scroll)
            .animation(StageMotion.rowTravel, value: scroll)

            if items.isEmpty {
                VStack(spacing: 14) {
                    if controller.viewModel.isLoading {
                        ProgressView().scaleEffect(1.6)
                    } else {
                        Text(controller.viewModel.items.isEmpty ? "Your list is empty" : "No matching titles")
                            .font(.stage(34, .bold)).foregroundStyle(theme.textPrimary)
                        Text(controller.viewModel.errorMessage
                             ?? (controller.viewModel.items.isEmpty ? "Add movies and TV shows to My List from the details screen." : "Try a different search or chip."))
                            .font(.stage(24, .medium)).foregroundStyle(theme.textSecondary)
                    }
                }
                .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
                .offset(y: 80)
            }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
    }

    private func grid(_ items: [TVMyListViewModel.WatchlistItem], focusedLine: Int) -> some View {
        let columns = StageMyListController.columns
        let lineCount = (items.count + columns - 1) / columns
        // Only the lines near focus are built.
        let first = max(0, focusedLine - 2)
        let last = min(lineCount - 1, focusedLine + 4)
        return ZStack(alignment: .topLeading) {
            if first <= last {
                ForEach(first...last, id: \.self) { line in
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(0..<min(columns, items.count - line * columns), id: \.self) { column in
                            let item = items[line * columns + column]
                            let focused = controller.hasFocus && board.isFocused(StageChipGrid.lineRow(line), column)
                            StageGridCell(title: item.title, subtitle: item.year, focused: focused, size: posterSize, radius: StageMetrics.posterRadius) {
                                CachedAsyncImage(url: item.imageURL ?? StageArt.poster(item.mediaItem), contentMode: .fill, showsErrorView: false) {
                                    StageArtPlaceholder(title: item.title)
                                }
                            }
                            .edgeNudge(board.nudge, active: focused)
                        }
                    }
                    .offset(y: CGFloat(line) * linePitch)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: CGFloat(max(1, lineCount)) * linePitch, alignment: .top)
    }
}
