//
//  StageSearch.swift
//  FlixorTV
//
//  Search: a field across the whole screen, one line of keys under it that
//  searches as you type, and rows of results below (the Mac's rows: your Plex
//  library first, then movies, TV shows and genres). Artwork follows the Mac:
//  Trending and Plex results are landscape cards with the backdrop that
//  carries the title (or the logo or title over a textless one), the other
//  rows posters, which carry the title themselves. Selecting the field opens
//  the system keyboard, where the remote's microphone dictates. Text that reads
//  like a description offers Search by description (StageDescribedSearch.swift).
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageSearchController: ObservableObject, StageTab {
    enum Key: Equatable {
        case character(Character)
        case space, delete, clear

        var label: String {
            switch self {
            case .character(let character): return String(character).uppercased()
            case .space: return "space"
            case .delete: return "delete"
            case .clear: return "clear"
            }
        }

        var systemImage: String? {
            switch self {
            case .character: return nil
            case .space: return "space"
            case .delete: return "delete.left"
            case .clear: return "xmark"
            }
        }
    }

    struct Row: Identifiable, Equatable {
        let id: String
        let title: String
        let items: [TVSearchViewModel.SearchResult]
        /// Landscape cards (the Mac's LandscapeCard rows) instead of posters.
        var landscape = false
    }

    enum RowID {
        static let field = "field"
        static let keys = "keys"
        static let describe = "describe"
        static let describedClear = "described.clear"
        static let describedChips = "described.chips"
    }

    static let keys: [Key] = "abcdefghijklmnopqrstuvwxyz0123456789".map(Key.character) + [.space, .delete, .clear]

    let viewModel: TVSearchViewModel
    let described = StageDescribedSearchModel()
    let addons = StageAddonSearch()
    let board = FocusBoard()
    weak var navigator: StageNavigator?

    @Published private(set) var hasFocus = false
    @Published private(set) var rows: [Row] = []
    private var cancellables: Set<AnyCancellable> = []
    private var hasLoaded = false
    private var isActive = false
    private let settings = TVProfileSettings.shared
    /// The remote's microphone is offered (Settings > Content > Dictation).
    var offersDictation: Bool { settings.voiceInputEnabled }

    init(viewModel: TVSearchViewModel) {
        self.viewModel = viewModel
        viewModel.objectWillChange
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        board.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        // Search by description follows its own state and Settings > AI; addon hits arrive on their own.
        addons.follow(viewModel.$query)
        Publishers.Merge3(described.objectWillChange.map { _ in () }, AISettings.shared.objectWillChange.map { _ in () },
                          addons.objectWillChange.map { _ in () })
            .receive(on: RunLoop.main)
            .sink { [weak self] in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        settings.objectWillChange
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.loadSuggestions()
                self.rebuild()
                self.objectWillChange.send()
            }
            .store(in: &cancellables)
        rebuild()
        board.focus(row: RowID.keys)
    }

    var query: String { viewModel.query }
    var isTyping: Bool { !viewModel.query.trimmingCharacters(in: .whitespaces).isEmpty }

    /// Shown in place of rows: searching, nothing found, or what to do.
    var message: (title: String, detail: String?)? {
        guard rows.isEmpty else { return nil }
        if described.isActive {
            if described.isLoadingResults { return ("Finding matches…", nil) }
            if let error = described.resultsError { return ("Search unavailable", error) }
            return ("Nothing matches all of that", "Remove a filter to see more")
        }
        if isTyping {
            if viewModel.isLoading || viewModel.searchMode == .searching || addons.isSearching { return ("Searching…", nil) }
            if let error = viewModel.searchErrorMessage { return ("Search unavailable", error) }
            return ("No results for \u{201C}\(viewModel.query)\u{201D}", "Try searching for something else")
        }
        if settings.showSearchDiscoverContent, let error = viewModel.discoveryErrorMessage { return ("Search Your Library", error) }
        return ("Search Your Library", "Type to search for movies and TV shows in your Plex library")
    }

    private func rebuild() {
        var built: [Row] = []
        let hidesUnreleased = settings.hideUnreleasedContent
        func add(_ id: String, _ title: String, _ all: [TVSearchViewModel.SearchResult], landscape: Bool = false) {
            let items = hidesUnreleased ? all.filter { !TitleReleases.isUnreleased(id: $0.id, year: $0.year.flatMap(Int.init)) } : all
            if !items.isEmpty { built.append(Row(id: id, title: title, items: items, landscape: landscape)) }
        }
        if described.isActive {
            add("described", "Matches", described.results)
        } else if isTyping {
            add("plex", "Results from Your Plex", viewModel.plexResults, landscape: true)
            add("addons", "From Your Addons", addons.results)
            add("movies", viewModel.plexResults.isEmpty && addons.results.isEmpty ? "Top Results" : "Movies", viewModel.tmdbMovies)
            add("shows", "TV Shows", viewModel.tmdbShows)
            for genre in viewModel.genreRows { add("genre-\(genre.id)", genre.title, genre.items) }
        } else if settings.showSearchDiscoverContent {
            // The Mac's order: Trending (landscape) first, then Popular (posters).
            add("trending", "Trending This Week", viewModel.trendingItems, landscape: true)
            add("popular", "Popular Movies & TV", viewModel.popularItems)
        }
        if built != rows { rows = built }
        var top = [
            BoardRow(id: RowID.field, count: 1),
            BoardRow(id: RowID.keys, count: Self.keys.count),
        ]
        if showsDescribeOffer { top.append(BoardRow(id: RowID.describe, count: 1)) }
        if described.isActive {
            top.append(BoardRow(id: RowID.describedClear, count: 1))
            top.append(BoardRow(id: RowID.describedChips, count: described.chips.count))
        }
        board.setRows(top + built.map { BoardRow(id: $0.id, count: $0.items.count) })
    }

    /// The offer under the keys, for text that reads like a description.
    var showsDescribeOffer: Bool {
        isTyping && (described.offers(for: viewModel.query) || described.isWorking)
    }

    /// The result row that has focus, if focus is in the results.
    var focusedRowIndex: Int? {
        guard let row = board.currentRow else { return nil }
        return rows.firstIndex { $0.id == row.id }
    }

    // MARK: StageTab

    var hidesBar: Bool { (focusedRowIndex ?? 0) >= 1 }

    var focusPlace: String {
        guard let row = board.currentRow else { return "search" }
        if let index = focusedRowIndex { return "search.row.\(index).\(board.currentColumn)" }
        if row.id == RowID.describe { return "search.describe" }
        return "search.\(row.id).\(board.currentColumn)"
    }

    func setHasFocus(_ focused: Bool) { hasFocus = focused }

    func activate() {
        isActive = true
        loadSuggestions()
    }

    /// Trending and popular titles, for the page before anything is typed.
    private func loadSuggestions() {
        guard isActive, !hasLoaded, settings.showSearchDiscoverContent else { return }
        hasLoaded = true
        Task { await viewModel.loadInitialContent() }
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome { board.move(direction) }

    func select() {
        guard let row = board.currentRow else { return }
        switch row.id {
        case RowID.field:
            #if DEBUG
            if let typed = StageAIDebugTyping.next() {
                viewModel.query = typed
                return
            }
            #endif
            navigator?.textEntry = StageTextEntryRequest(title: "Search", text: viewModel.query, placeholder: "Movies, TV shows and people", secure: false) { [weak self] text in
                self?.viewModel.query = text
            }
        case RowID.keys:
            press(Self.keys[board.currentColumn])
        case RowID.describe:
            described.run(viewModel.query) { [weak self] in
                guard let self else { return }
                self.viewModel.query = ""
                self.rebuild()
                self.board.focus(row: RowID.describedChips)
            }
        case RowID.describedClear:
            described.clear()
            board.focus(row: RowID.keys)
        case RowID.describedChips:
            let chips = described.chips
            if chips.indices.contains(board.currentColumn) { described.remove(chips[board.currentColumn]) }
        default:
            guard let index = focusedRowIndex, rows[index].items.indices.contains(board.currentColumn) else { return }
            navigator?.openDetails(rows[index].items[board.currentColumn].mediaItem)
        }
    }

    func back() -> Bool {
        if focusedRowIndex != nil {
            withAnimation(StageMotion.rowTravel) { board.focus(row: RowID.keys) }
            return true
        }
        if isTyping {
            viewModel.query = ""
            return true
        }
        if described.isActive {
            described.clear()
            board.focus(row: RowID.keys)
            return true
        }
        return false
    }

    /// Play/Pause is a quick space while typing.
    func playPause() {
        if focusedRowIndex == nil { press(.space) }
    }

    private func press(_ key: Key) {
        var text = viewModel.query
        described.dismissError()
        switch key {
        case .character(let character): text.append(character)
        case .space: if !text.isEmpty, !text.hasSuffix(" ") { text.append(" ") }
        case .delete: if !text.isEmpty { text.removeLast() }
        case .clear: text = ""
        }
        viewModel.query = text
    }
}

struct StageSearchView: View {
    @ObservedObject var controller: StageSearchController
    @ObservedObject private var board: FocusBoard
    @Environment(\.flixorTheme) private var theme

    init(controller: StageSearchController) {
        self.controller = controller
        _board = ObservedObject(wrappedValue: controller.board)
    }

    private typealias Rows = StageSearchController.RowID
    @ObservedObject private var cardStyle = CardStyleStore.shared
    /// Settings > Home > Cards sizes these posters, as it does Library and My List.
    private var posterSize: CGSize { StageCardMetrics.scaled(CGSize(width: 220, height: 330)) }
    /// Under the keys, and under the description offer or filters when they show.
    private var rowsTop: CGFloat {
        372 + (controller.showsDescribeOffer ? 104 : 0) + (controller.described.isActive ? 150 : 0)
    }
    private var landscapeSize: CGSize { StageMetrics.landscapeSize }
    private func rowHeight(_ row: StageSearchController.Row) -> CGFloat {
        60 + (row.landscape ? landscapeSize.height : posterSize.height) + 104
    }
    /// Where each row starts, from the top of the first.
    private var rowTops: [CGFloat] {
        var tops: [CGFloat] = []
        var y: CGFloat = 0
        for row in controller.rows {
            tops.append(y)
            y += rowHeight(row)
        }
        return tops
    }
    private var width: CGFloat { StageMetrics.screen.width - StageMetrics.gutter * 2 }

    var body: some View {
        let focusedRow = controller.focusedRowIndex
        ZStack(alignment: .topLeading) {
            theme.background
            LinearGradient(colors: [theme.surface, theme.background], startPoint: .top, endPoint: .center)

            results(focusedRow: focusedRow)

            // The field and keys stay put over the results.
            VStack(alignment: .leading, spacing: 18) {
                field
                keys
                if controller.showsDescribeOffer {
                    StageDescribeOffer(isWorking: controller.described.isWorking, error: controller.described.error,
                                       focused: controller.hasFocus && board.isFocused(Rows.describe, 0), width: width, nudge: board.nudge)
                        .padding(.top, 2)
                }
                if controller.described.isActive {
                    StageDescribedHeader(prompt: controller.described.prompt, chips: controller.described.chips,
                                         focusedRow: controller.hasFocus ? board.currentRow?.id : nil, focusedColumn: board.currentColumn,
                                         width: width, nudge: board.nudge)
                        .padding(.top, 8)
                }
            }
            .padding(.top, 150)
            .padding(.bottom, 30)
            .padding(.horizontal, StageMetrics.gutter)
            .frame(width: StageMetrics.screen.width, alignment: .topLeading)
            .background { pinnedBackdrop(visible: (focusedRow ?? 0) >= 1) }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
    }

    /// Keeps the field readable once results scroll under it.
    private func pinnedBackdrop(visible: Bool) -> some View {
        let fade: Double = visible ? 1 : 0
        return Rectangle()
            .fill(LinearGradient(
                stops: [.init(color: theme.background, location: 0), .init(color: theme.background.opacity(0.94), location: 0.8), .init(color: .clear, location: 1)],
                startPoint: .top, endPoint: .bottom
            ))
            .opacity(fade)
    }

    // MARK: Field

    private var field: some View {
        let focused = controller.hasFocus && board.isFocused(Rows.field, 0)
        let ink = focused ? Color(hex: 0x0A0A0A) : theme.textPrimary
        let dim = focused ? Color(hex: 0x0A0A0A).opacity(0.6) : theme.textTertiary
        return HStack(alignment: .center, spacing: 20) {
            Image(systemName: "magnifyingglass").font(.stage(30, .semibold)).foregroundStyle(dim)
            if controller.query.isEmpty {
                Text("Movies, TV shows and people").font(.stage(32, .medium)).foregroundStyle(dim)
            } else {
                HStack(spacing: 2) {
                    Text(controller.query).font(.stage(32, .semibold)).foregroundStyle(ink).lineLimit(1)
                    StageCaret(color: focused ? Color(hex: 0x0A0A0A) : theme.accentBright)
                }
            }
            Spacer(minLength: 20)
            // One line, centred with the text: the hint the system search field gives.
            HStack(alignment: .center, spacing: 10) {
                Text(controller.offersDictation ? "Select to type, or hold" : "Select to type").font(.stage(22, .medium))
                if controller.offersDictation {
                    Image(systemName: "mic.fill").font(.stage(20, .semibold))
                    Text("to dictate").font(.stage(22, .medium))
                }
            }
            .foregroundStyle(dim)
            .fixedSize()
        }
        .padding(.horizontal, 32)
        .frame(width: width, height: 88)
        .background {
            if focused {
                RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white)
            } else {
                RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1.5))
            }
        }
        .scaleEffect(focused ? 1.012 : 1)
        .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 24, x: 0, y: 16)
        .edgeNudge(board.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    private var keys: some View {
        let all = StageSearchController.keys
        let keyWidth = (width / CGFloat(all.count)).rounded(.down)
        return HStack(spacing: 0) {
            ForEach(Array(all.enumerated()), id: \.offset) { index, key in
                let focused = controller.hasFocus && board.isFocused(Rows.keys, index)
                Group {
                    if let image = key.systemImage {
                        Image(systemName: image).font(.stage(focused ? 24 : 20, .semibold))
                    } else {
                        Text(key.label).font(.stage(focused ? 30 : 25, focused ? .bold : .medium))
                    }
                }
                .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textSecondary)
                .frame(width: keyWidth, height: 60)
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(focused ? Color.white : Color.clear)
                        .frame(width: 58, height: 60)
                        .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 14, x: 0, y: 10)
                )
                .scaleEffect(focused ? 1.16 : 1)
                .zIndex(focused ? 2 : 0)
                .edgeNudge(board.nudge, active: focused)
                .animation(StageMotion.focusSpring, value: focused)
            }
        }
        .frame(width: width, height: 60, alignment: .leading)
    }

    // MARK: Results

    private func results(focusedRow: Int?) -> some View {
        let tops = rowTops
        let offset = rowsTop - (tops.indices.contains(focusedRow ?? 0) ? tops[focusedRow ?? 0] : 0)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(controller.rows.enumerated()), id: \.element.id) { index, row in
                // Only the rows near focus are built.
                if abs(index - (focusedRow ?? 0)) <= 2 {
                    rowView(row, isCurrent: focusedRow == index)
                        .frame(width: StageMetrics.screen.width, height: rowHeight(row), alignment: .topLeading)
                        .offset(y: tops[index])
                        .opacity(index < (focusedRow ?? 0) ? 0 : 1)
                }
            }
            if let message = controller.message {
                VStack(spacing: 12) {
                    Text(message.title).font(.stage(34, .bold)).foregroundStyle(theme.textPrimary)
                    if let detail = message.detail {
                        Text(detail).font(.stage(24, .medium)).foregroundStyle(theme.textSecondary)
                    }
                }
                .frame(width: StageMetrics.screen.width, height: 400)
            }
        }
        .frame(width: StageMetrics.screen.width, alignment: .topLeading)
        .offset(y: offset)
        .animation(StageMotion.rowTravel, value: focusedRow)
    }

    private func rowView(_ row: StageSearchController.Row, isCurrent: Bool) -> some View {
        let column = board.column(row.id)
        let pitch = (row.landscape ? landscapeSize.width : posterSize.width) + StageMetrics.cardGap
        let lower = max(0, column - 2)
        let upper = min(row.items.count - 1, column + 10)
        return VStack(alignment: .leading, spacing: 0) {
            Text(row.title)
                .font(StageType.rowHeader)
                .tracking(-0.4)
                .foregroundStyle(isCurrent ? theme.textPrimary : Color.white.opacity(0.62))
                .frame(height: 40, alignment: .leading)
                .padding(.leading, StageMetrics.gutter)
                .padding(.bottom, 20)

            ZStack(alignment: .topLeading) {
                if lower <= upper {
                    ForEach(lower...upper, id: \.self) { index in
                        let focused = controller.hasFocus && board.isFocused(row.id, index)
                        StageSearchCard(result: row.items[index], focused: focused, size: row.landscape ? landscapeSize : posterSize, landscape: row.landscape)
                            .opacity(index < column ? 0.28 : 1)
                            .edgeNudge(board.nudge, active: focused)
                            .offset(x: CGFloat(index) * pitch)
                            .zIndex(focused ? 2 : 0)
                    }
                }
            }
            .frame(width: StageMetrics.screen.width, alignment: .topLeading)
            .offset(x: StageMetrics.gutter - CGFloat(column) * pitch)
        }
    }
}

/// A card in the search results: in-library titles carry the Mac's badge.
/// Landscape cards are Home's (backdrop with the title, else logo or title
/// over it); a poster card whose only artwork is a backdrop (no TMDB
/// poster) gets the logo or title too, so every card names its title.
struct StageSearchCard: View {
    let result: TVSearchViewModel.SearchResult
    let focused: Bool
    let size: CGSize
    var landscape = false
    @Environment(\.flixorTheme) private var theme

    /// TMDB backdrops are fetched at w780 and carry no title; posters at w500.
    private var posterIsBackdrop: Bool {
        result.imageURL?.absoluteString.contains("image.tmdb.org/t/p/w780") == true
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if landscape {
                StageLandscapeCard(item: result.mediaItem, focused: focused)
            } else {
                poster
            }

            VStack(alignment: .leading, spacing: 2) {
                Text(result.title).font(.stage(20, .semibold)).foregroundStyle(theme.textPrimary).lineLimit(2)
                Text([result.type == .tv ? "TV Show" : (result.type == .collection ? "Collection" : "Movie"), result.year].compactMap { $0 }.joined(separator: " · "))
                    .font(.stage(18, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
            }
            .frame(width: size.width, alignment: .leading)
            .padding(.top, 24)
            // Cards > Titles Under Posters "Always" shows every title; otherwise the
            // focused one only (Search has no stage to name the title).
            .opacity(StageCardMetrics.titleMode == .always || focused ? 1 : 0)
            .animation(.easeInOut(duration: 0.2), value: focused)
        }
    }

    private var poster: some View {
        CachedAsyncImage(url: result.imageURL, contentMode: .fill, showsErrorView: false) {
            StageArtPlaceholder(title: result.title)
        }
        .frame(width: size.width, height: size.height)
        .background(theme.surfaceElevated)
        .overlay(alignment: .bottomLeading) {
            if posterIsBackdrop {
                ZStack(alignment: .bottomLeading) {
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                    if let logo = result.logoURL {
                        CachedAsyncImage(url: logo, contentMode: .fit, showsErrorView: false) { Color.clear }
                            .frame(width: size.width - 32, height: size.height * 0.22, alignment: .bottomLeading)
                            .padding(16)
                    } else {
                        Text(result.title).font(.stage(24, .bold)).foregroundStyle(.white).lineLimit(3).padding(16)
                    }
                }
            }
        }
        .overlay(alignment: .topLeading) {
            if result.available {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.seal.fill").foregroundStyle(Color(hex: 0x34C759))
                    Text("In Library")
                }
                .font(.stage(16, .bold))
                .foregroundStyle(.white)
                .padding(.horizontal, 10)
                .frame(height: 30)
                .background(RoundedRectangle(cornerRadius: 7, style: .continuous).fill(Color.black.opacity(0.6)))
                .padding(10)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: StageMetrics.posterRadius, style: .continuous))
        .stageCardFocus(focused, scale: StageMotion.focusScalePoster, radius: StageMetrics.posterRadius)
    }
}

/// The blinking insertion point after the typed text.
private struct StageCaret: View {
    let color: Color
    @State private var visible = true

    var body: some View {
        RoundedRectangle(cornerRadius: 1.5)
            .fill(color)
            .frame(width: 3, height: 36)
            .opacity(visible ? 1 : 0.15)
            .onAppear {
                withAnimation(.easeInOut(duration: 0.55).repeatForever(autoreverses: true)) { visible = false }
            }
    }
}
