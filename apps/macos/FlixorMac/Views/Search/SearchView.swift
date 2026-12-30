//
//  SearchView.swift
//  FlixorMac
//
//  Search screen with Popular/Trending and live search results
//

import SwiftUI
import FlixorKit

struct SearchView: View {
    @StateObject private var viewModel = SearchViewModel()
    @StateObject private var discoverViewModel = DiscoverViewModel()
    @Environment(\.windowMetrics) private var metrics
    /// Measured width of the page (the content area, excluding the nav rail).
    @State private var pageWidth: CGFloat = 0
    @EnvironmentObject private var router: NavigationRouter
    @EnvironmentObject private var mainViewState: MainViewState
    @ObservedObject private var profileSettings = ProfileSettings.shared
    @ObservedObject private var aiSettings = AISettings.shared
    @FocusState private var isSearchFieldFocused: Bool
    @State private var isDescribing = false
    @State private var describeError: String?

    var body: some View {
        ZStack(alignment: .top) {
            // Background
            SearchBackground()

            ScrollView {
                VStack(spacing: 0) {
                    // Search Input Field
                    SearchQueryInputField(
                        state: viewModel.queryState,
                        isFocused: $isSearchFieldFocused,
                        onSubmit: { viewModel.submitSearch() }
                    )
                    .frame(maxWidth: SearchLayout.fieldMaxWidth)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, SearchLayout.gutter)
                    .padding(.top, DS.Space.s20)

                    // Search by description (AI), for text that reads like one
                    if showsDescribeOffer {
                        DescribeSearchOffer(
                            isWorking: isDescribing,
                            error: describeError,
                            action: runDescribedSearch
                        )
                        .frame(maxWidth: SearchLayout.fieldMaxWidth)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, SearchLayout.gutter)
                        .padding(.top, DS.Space.s12)
                        .transition(.opacity)
                    }

                    // Content based on search mode
                    Group {
                        switch viewModel.searchMode {
                        case .idle:
                            idleContent
                        case .searching:
                            LoadingView(message: String(localized: "Searching..."))
                        case .results:
                            if viewModel.hasResults || !viewModel.failedSections.isEmpty {
                                SearchResultsView(
                                    viewModel: viewModel,
                                    onTap: { item in navigateToDetails(item: item) },
                                    onPersonTap: { person in navigateToPerson(person) }
                                )
                            } else {
                                SearchQueryEmptyState(state: viewModel.queryState)
                            }
                        }
                    }
                    .padding(.top, DS.Space.s24)
                }
                .background(TabScrollObserver(tab: .search))
            }
            // The page's width, not the grid's: a grid too wide for it would never shrink.
            .frame(minWidth: 0, maxWidth: .infinity, alignment: .leading)
            .readContentWidth(into: $pageWidth)
        }
        .background(findShortcut)
        .navigationTitle("")
        .task {
            if profileSettings.includeTmdbInSearch && viewModel.popularItems.isEmpty && viewModel.trendingItems.isEmpty {
                await viewModel.loadInitialContent()
            }
        }
        .onAppear {
            viewModel.refreshProfileScopedState()
        }
        .onChange(of: mainViewState.selectedTab) { tab in
            // The Search tab survives profile switches; pick up the new profile's state.
            if tab == .search {
                viewModel.refreshProfileScopedState()
                discoverViewModel.refreshProfileScopedState()
            }
        }
        .onChange(of: profileSettings.includeTmdbInSearch) { newValue in
            // Reload content when setting changes
            Task {
                await viewModel.loadInitialContent()
            }
        }
    }

    // MARK: Search by description

    /// Discover is TMDB-only, so the offer follows the "include TMDB" setting too.
    private var showsDescribeOffer: Bool {
        aiSettings.isDescribeSearchActive
            && profileSettings.includeTmdbInSearch
            && viewModel.searchMode != .idle
            && DescribedSearch.looksLikeDescription(viewModel.query)
    }

    private func runDescribedSearch() {
        let text = viewModel.query
        guard !isDescribing, !text.isEmpty else { return }
        isDescribing = true
        describeError = nil
        Task { @MainActor in
            defer { isDescribing = false }
            do {
                let filters = try await DescribedSearch.filters(for: text)
                discoverViewModel.applyDescribed(filters)
                viewModel.query = ""
                withAnimation(DS.Motion.quick) { viewModel.idleTab = .discover }
            } catch {
                describeError = error.localizedDescription
            }
        }
    }

    // MARK: Keyboard

    /// The Search root is on screen (every tab stays alive in RootView's ZStack,
    /// so shortcuts here must be disabled while another tab or page is shown).
    private var isSearchRootVisible: Bool {
        mainViewState.selectedTab == .search && router.searchPath.isEmpty
    }

    /// Hidden button carrying the Command-F shortcut that focuses the field.
    private var findShortcut: some View {
        Button("Find") { isSearchFieldFocused = true }
            .keyboardShortcut("f", modifiers: .command)
            .disabled(!isSearchRootVisible)
            .frame(width: 0, height: 0)
            .opacity(0)
            .accessibilityHidden(true)
    }

    // MARK: Idle (empty query)

    @ViewBuilder
    private var idleContent: some View {
        // Discover is TMDB-only, so it follows the "include TMDB" setting
        // (also off in Library Only mode).
        let showDiscover = profileSettings.includeTmdbInSearch && viewModel.idleTab == .discover
        VStack(alignment: .leading, spacing: DS.Space.s24) {
            if profileSettings.includeTmdbInSearch {
                SearchSegmentedControl(
                    options: SearchViewModel.IdleTab.allCases.map { SearchSegmentOption(value: $0, label: $0.label) },
                    selection: $viewModel.idleTab,
                    accessibilityTitle: String(localized: "Search view")
                )
                .frame(maxWidth: .infinity)
                .padding(.horizontal, SearchLayout.gutter)
                .padding(.top, -DS.Space.s8)
            }

            if showDiscover {
                SearchDiscoverView(viewModel: discoverViewModel, pageWidth: pageWidth > 0 ? pageWidth : metrics.width, onTap: { item in
                    navigateToDetails(item: item)
                })
            } else {
                VStack(alignment: .leading, spacing: DS.Space.sectionGap) {
                    if !viewModel.recentSearches.isEmpty {
                        SearchRecentSearchesView(
                            searches: viewModel.recentSearches,
                            onSelect: { viewModel.runRecentSearch($0) },
                            onRemove: { viewModel.removeRecentSearch($0) },
                            onClear: { viewModel.clearRecentSearches() }
                        )
                    }

                    if profileSettings.includeTmdbInSearch {
                        IdleStateView(
                            viewModel: viewModel,
                            onTap: { item in navigateToDetails(item: item) },
                            onGenre: { genre in
                                discoverViewModel.setMediaType(.movie)
                                discoverViewModel.setGenre(genre)
                                withAnimation(DS.Motion.quick) { viewModel.idleTab = .discover }
                            }
                        )
                    } else {
                        SearchPlaceholderView()
                    }
                }
            }
        }
    }

    // MARK: Navigation

    private func navigateToPerson(_ person: TMDBPersonSummary) {
        viewModel.commitCurrentQuery()
        router.push(
            PersonRoute(tmdbId: String(person.id), name: person.name, profilePath: person.profilePath),
            on: mainViewState.selectedTab
        )
    }

    private func navigateToDetails(item: SearchViewModel.SearchResult) {
        viewModel.commitCurrentQuery()
        let mediaItem = MediaItem(
            id: item.id,
            title: item.title,
            type: item.type.rawValue,
            thumb: item.imageURL?.absoluteString,
            art: nil,
            year: item.year.flatMap { Int($0) },
            rating: nil,
            duration: nil,
            viewOffset: nil,
            summary: item.overview,
            grandparentTitle: nil,
            grandparentThumb: nil,
            grandparentArt: nil,
            grandparentRatingKey: nil,
            parentIndex: nil,
            index: nil,
            parentRatingKey: nil,
            parentTitle: nil,
            leafCount: nil,
            viewedLeafCount: nil,
            editionTitle: item.editionTitle
        )
        router.searchPath.append(DetailsNavigationItem(item: mediaItem))
    }
}

// MARK: - Search Input Field

/// Only these small views follow the query text, so a keystroke doesn't
/// re-render the whole Search screen.
private struct SearchQueryInputField: View {
    @ObservedObject var state: SearchQueryState
    var isFocused: FocusState<Bool>.Binding
    var onSubmit: () -> Void

    var body: some View {
        SearchInputField(query: $state.text, isFocused: isFocused, onSubmit: onSubmit)
    }
}

private struct SearchQueryEmptyState: View {
    @ObservedObject var state: SearchQueryState

    var body: some View {
        EmptyStateView(query: state.text)
    }
}

struct SearchInputField: View {
    @Binding var query: String
    var isFocused: FocusState<Bool>.Binding
    var onSubmit: () -> Void = {}

    @Environment(\.flixorTheme) private var theme

    var body: some View {
        HStack(spacing: DS.Space.itemGap) {
            Image(systemName: "magnifyingglass")
                .font(.flixorIcon(DS.Icon.lg, weight: .medium))
                .foregroundStyle(theme.textSecondary)

            TextField("Search for movies, TV shows, people...", text: $query)
                .textFieldStyle(.plain)
                .font(.flixor(.headline))
                .focused(isFocused)
                .onSubmit(onSubmit)
                // Esc inside the field only clears it (or, when already empty,
                // leaves the field); it never navigates back.
                .onExitCommand {
                    if query.isEmpty {
                        isFocused.wrappedValue = false
                    } else {
                        query = ""
                    }
                }
                .accessibilityLabel(Text("Search"))
                .help("Search (Command-F)")

            if query.isEmpty && !isFocused.wrappedValue {
                Text("⌘F")
                    .flixorFont(.caption, weight: .medium)
                    .foregroundStyle(theme.textTertiary)
                    .padding(.horizontal, DS.Space.s6)
                    .padding(.vertical, 1)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(theme.separatorStrong, lineWidth: DS.Border.thin))
                    .accessibilityHidden(true)
            }

            if !query.isEmpty {
                Button(action: {
                    query = ""
                    isFocused.wrappedValue = true
                }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.flixorIcon(DS.Icon.md))
                        .foregroundStyle(theme.textSecondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Text("Clear search"))
            }
        }
        .padding(.horizontal, DS.Space.s18)
        .frame(height: 44)
        .background(Capsule(style: .continuous).fill(theme.hoverFill))
        .overlay(
            Capsule(style: .continuous)
                .stroke(isFocused.wrappedValue ? Color.white.opacity(0.4) : theme.separatorStrong,
                        lineWidth: DS.Border.thin)
        )
    }
}

// MARK: - Idle State (Grid of Trending Items with Landscape Cards)

struct IdleStateView: View {
    @ObservedObject var viewModel: SearchViewModel
    let onTap: (SearchViewModel.SearchResult) -> Void
    var onGenre: (DiscoverGenre) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sectionGap) {
            if !viewModel.trendingItems.isEmpty {
                TrendingResultsRow(items: viewModel.trendingItems, onTap: onTap)
            }
            if !viewModel.popularItems.isEmpty {
                SearchHorizontalRow(title: String(localized: "Popular Movies & TV"), items: viewModel.popularItems, onTap: onTap)
            }
            SearchGenreTiles(onSelect: onGenre)
        }
    }
}

/// "Browse by genre": each tile opens Discover with that genre picked.
struct SearchGenreTiles: View {
    let onSelect: (DiscoverGenre) -> Void

    /// TMDB movie genres, each with artwork (asset name) where there is some, and a
    /// colour for tiles without it.
    private static let genres: [(genre: DiscoverGenre, color: Color, image: String?)] = [
        (DiscoverGenre(id: 28, name: String(localized: "Action")), Color(hex: "C0392B"), "genre-action"),
        (DiscoverGenre(id: 35, name: String(localized: "Comedy")), Color(hex: "D68910"), "genre-comedy"),
        (DiscoverGenre(id: 18, name: String(localized: "Drama")), Color(hex: "1F618D"), "genre-drama"),
        (DiscoverGenre(id: 878, name: String(localized: "Science Fiction")), Color(hex: "117A65"), "genre-science-fiction"),
        (DiscoverGenre(id: 53, name: String(localized: "Thriller")), Color(hex: "4A235A"), "genre-thriller"),
        (DiscoverGenre(id: 27, name: String(localized: "Horror")), Color(hex: "641E16"), "genre-horror"),
        (DiscoverGenre(id: 16, name: String(localized: "Animation")), Color(hex: "1ABC9C"), "genre-animation"),
        (DiscoverGenre(id: 10749, name: String(localized: "Romance")), Color(hex: "C2185B"), "genre-romance"),
        (DiscoverGenre(id: 80, name: String(localized: "Crime")), Color(hex: "424949"), "genre-crime"),
        (DiscoverGenre(id: 14, name: String(localized: "Fantasy")), Color(hex: "6C3483"), "genre-fantasy"),
        (DiscoverGenre(id: 10751, name: String(localized: "Family")), Color(hex: "2E86C1"), "genre-family"),
        (DiscoverGenre(id: 99, name: String(localized: "Documentary")), Color(hex: "7D6608"), "genre-documentary"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s12) {
            Text("Browse by Genre")
                .flixorFont(.title2, weight: .bold)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 200), spacing: DS.Space.s12)], spacing: DS.Space.s12) {
                ForEach(Self.genres, id: \.genre.id) { entry in
                    GenreTile(name: entry.genre.name, color: entry.color, imageName: entry.image) { onSelect(entry.genre) }
                }
            }
        }
        .padding(.horizontal, SearchLayout.gutter)
        .padding(.bottom, DS.Space.s32)
    }

    /// A 16:9 tile: the genre's artwork (or its colour) with the name over a dark gradient.
    private struct GenreTile: View {
        let name: String
        let color: Color
        let imageName: String?
        let action: () -> Void
        @State private var hovering = false

        private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: DS.Radius.r10, style: .continuous) }

        var body: some View {
            Button(action: action) {
                Color.clear
                    .aspectRatio(16 / 9, contentMode: .fit)
                    .background {
                        if let imageName {
                            Image(imageName)
                                .resizable()
                                .aspectRatio(contentMode: .fill)
                                .scaleEffect(hovering ? 1.04 : 1)
                        } else {
                            LinearGradient(colors: [color.opacity(0.95), color.opacity(0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                        }
                    }
                    .overlay(alignment: .bottomLeading) {
                        ZStack(alignment: .bottomLeading) {
                            LinearGradient(colors: [.black.opacity(0), .black.opacity(imageName == nil ? 0 : 0.7)],
                                           startPoint: .center, endPoint: .bottom)
                            Text(name)
                                .flixorFont(.callout, weight: .bold)
                                .foregroundStyle(.white)
                                .shadow(color: .black.opacity(0.4), radius: 3, y: 1)
                                .padding(DS.Space.s12)
                        }
                    }
                    .clipShape(shape)
                    .overlay(shape.strokeBorder(Color.white.opacity(hovering ? 0.6 : 0.08), lineWidth: hovering ? 1.5 : 1))
                    .contentShape(shape)
                    .animation(.easeOut(duration: 0.2), value: hovering)
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(String(localized: "Discover \(name)"))
            .accessibilityLabel(Text(name))
        }
    }
}


struct PlexResultsRow: View {
    let items: [SearchViewModel.SearchResult]
    let onTap: (SearchViewModel.SearchResult) -> Void

    private let cardWidth: CGFloat = 420

    var body: some View {
        CarouselRow(
            title: String(localized: "Results from Your Plex"),
            items: items,
            itemWidth: cardWidth,
            spacing: 16,
            rowHeight: (cardWidth * 0.5) + 56
        ) { item in
            LandscapeCard(item: item.asMediaItem(), width: cardWidth) {
                onTap(item)
            }
        }
    }
}
/// "✦ Find titles that match this description" under the search field.
private struct DescribeSearchOffer: View {
    let isWorking: Bool
    let error: String?
    let action: () -> Void

    @Environment(\.flixorTheme) private var theme
    @State private var isHovered = false

    private static let tint = Color(hex: 0xA78BFA)

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s6) {
            Button(action: action) {
                HStack(spacing: DS.Space.s10) {
                    if isWorking {
                        ProgressView().controlSize(.small)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.flixorIcon(DS.Icon.sm, weight: .semibold))
                            .foregroundStyle(Self.tint)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text(isWorking ? "Working out what you're after…" : "Find titles that match this description")
                            .flixorFont(.callout, weight: .semibold)
                            .foregroundStyle(theme.textPrimary)
                        Text("Turns it into Discover filters you can change")
                            .flixorFont(.footnote)
                            .foregroundStyle(theme.textSecondary)
                    }
                    Spacer(minLength: DS.Space.s8)
                    Image(systemName: "arrow.right")
                        .font(.flixorIcon(DS.Icon.xs, weight: .semibold))
                        .foregroundStyle(theme.textSecondary)
                }
                .padding(.horizontal, DS.Space.s14)
                .padding(.vertical, DS.Space.s10)
                .background(
                    RoundedRectangle(cornerRadius: DS.Radius.r12, style: .continuous)
                        .fill(Self.tint.opacity(isHovered ? 0.16 : 0.10))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: DS.Radius.r12, style: .continuous)
                        .strokeBorder(Self.tint.opacity(0.35), lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(isWorking)
            .onHover { isHovered = $0 }

            if let error {
                Label(error, systemImage: "exclamationmark.triangle.fill")
                    .flixorFont(.footnote)
                    .foregroundStyle(theme.warning)
            }
        }
    }
}

struct SearchResultsView: View {
    @ObservedObject var viewModel: SearchViewModel
    let onTap: (SearchViewModel.SearchResult) -> Void
    var onPersonTap: (TMDBPersonSummary) -> Void = { _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if viewModel.peopleMatchQuery {
                peopleRow
            }

            if !viewModel.plexResults.isEmpty {
                PlexResultsRow(items: viewModel.plexResults, onTap: onTap)
                    .padding(.bottom, DS.Space.sectionGap)
            }

            if !viewModel.stremioResults.isEmpty {
                SearchHorizontalRow(
                    title: String(localized: "From Your Addons"),
                    items: viewModel.stremioResults,
                    onTap: onTap
                )
                .padding(.bottom, DS.Space.sectionGap)
            }

            if !viewModel.tmdbMovies.isEmpty {
                SearchHorizontalRow(
                    title: viewModel.plexResults.isEmpty && viewModel.stremioResults.isEmpty
                        ? String(localized: "Top Results") : String(localized: "Movies"),
                    items: viewModel.tmdbMovies,
                    onTap: onTap
                )
                .padding(.bottom, DS.Space.sectionGap)
            }

            if !viewModel.tmdbShows.isEmpty {
                SearchHorizontalRow(
                    title: String(localized: "TV Shows"),
                    items: viewModel.tmdbShows,
                    onTap: onTap
                )
                .padding(.bottom, DS.Space.sectionGap)
            }

            if !viewModel.peopleMatchQuery {
                peopleRow
            }

            // Sources that failed or are still loading, each on its own line.
            let failed = viewModel.failedSections
            let loading = viewModel.loadingSections
            if !failed.isEmpty || !loading.isEmpty {
                VStack(alignment: .leading, spacing: DS.Space.itemGap) {
                    ForEach(failed) { section in
                        SearchSectionErrorRow(message: section.failureMessage) {
                            viewModel.retry(section)
                        }
                    }
                    ForEach(loading) { section in
                        SearchSectionLoadingRow(message: section.loadingMessage + "...")
                    }
                }
                .padding(.bottom, DS.Space.sectionGap)
            }

            ForEach(viewModel.genreRows) { genreRow in
                SearchHorizontalRow(
                    title: genreRow.title,
                    items: genreRow.items,
                    onTap: onTap
                )
                .padding(.bottom, DS.Space.sectionGap)
            }
        }
    }

    @ViewBuilder
    private var peopleRow: some View {
        if !viewModel.people.isEmpty {
            SearchPeopleRow(people: viewModel.people, onTap: onPersonTap)
                .padding(.bottom, DS.Space.sectionGap)
        }
    }
}


// MARK: - Trending Results Row (Landscape Cards)

struct TrendingResultsRow: View {
    let items: [SearchViewModel.SearchResult]
    let onTap: (SearchViewModel.SearchResult) -> Void

    static let cardWidth: CGFloat = 340

    @ObservedObject private var cardStyle = CardStyleStore.shared

    /// The caption follows "Titles under posters": only "Always" shows it; otherwise
    /// the card shows the title on hover, as on Home.
    private var showsCaption: Bool { cardStyle.titleMode == .always }

    var body: some View {
        CarouselRow(
            title: String(localized: "Trending This Week"),
            items: items,
            itemWidth: Self.cardWidth,
            spacing: 14,
            rowHeight: (Self.cardWidth * 0.5) + (showsCaption ? 84 : 56)
        ) { item in
            VStack(alignment: .leading, spacing: DS.Space.s6) {
                LandscapeCard(item: item.asMediaItem(), width: Self.cardWidth) {
                    onTap(item)
                }
                if showsCaption {
                VStack(alignment: .leading, spacing: 1) {
                    Text(item.title)
                        .flixorFont(.callout, weight: .medium)
                        .lineLimit(1)
                    Text([item.type == .tv ? String(localized: "TV Show") : String(localized: "Movie"), item.year].compactMap { $0 }.joined(separator: " · "))
                        .flixorFont(.caption)
                        .foregroundStyle(.secondary)
                }
                .frame(width: Self.cardWidth, alignment: .leading)
                .accessibilityHidden(true) // Part of the card's label
                }
            }
        }
    }
}

// MARK: - Horizontal Row

struct SearchHorizontalRow: View {
    let title: String
    let items: [SearchViewModel.SearchResult]
    let onTap: (SearchViewModel.SearchResult) -> Void

    @ObservedObject private var profileSettings = ProfileSettings.shared
    @ObservedObject private var cardStyle = CardStyleStore.shared
    @Environment(\.windowMetrics) private var metrics

    private var posterWidth: CGFloat {
        metrics.posterWidth(designWidth: 150, storedSize: profileSettings.posterSize)
    }

    /// Room for the caption only when titles are always shown (as on Home rows).
    private var rowHeight: CGFloat {
        posterWidth * 1.5 + (cardStyle.titleMode == .always ? 68 : 0)
    }

    var body: some View {
        CarouselRow(
            title: title,
            items: items,
            itemWidth: posterWidth,
            spacing: 14,
            rowHeight: rowHeight
        ) { item in
            PosterCard(
                item: item.asMediaItem(imageIsPoster: true),
                width: posterWidth,
                hoverTitles: true,
                topTrailingOverlay: item.available ? AnyView(AvailableBadge().padding(DS.Space.s6)) : nil
            ) {
                onTap(item)
            }
        }
    }
}

// MARK: - SearchResult Adapter

extension SearchViewModel.SearchResult {
    /// - Parameter imageIsPoster: The result's image is a poster (portrait cards), so it
    ///   isn't passed as backdrop art: the hover preview then loads the TMDB backdrop.
    func asMediaItem(imageIsPoster: Bool = false) -> MediaItem {
        MediaItem(
            id: id,
            title: title,
            type: type.rawValue,
            thumb: imageURL?.absoluteString,
            art: imageIsPoster ? nil : imageURL?.absoluteString,
            year: year.flatMap { Int($0) },
            rating: nil,
            duration: nil,
            viewOffset: nil,
            summary: overview,
            grandparentTitle: nil,
            grandparentThumb: nil,
            grandparentArt: nil,
            grandparentRatingKey: nil,
            parentIndex: nil,
            index: nil,
            parentRatingKey: nil,
            parentTitle: nil,
            leafCount: nil,
            viewedLeafCount: nil,
            editionTitle: editionTitle
        )
    }
}
// MARK: - Available Badge

struct AvailableBadge: View {
    var body: some View {
        HStack(spacing: DS.Space.s4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.flixor(.micro))
            Text("In Library")
                .font(.flixor(.micro, weight: .semibold))
        }
        .foregroundStyle(.white)
        .padding(.horizontal, DS.Space.s6)
        .padding(.vertical, DS.Space.s4)
        .background(.green.opacity(0.9))
        .clipShape(Capsule())
    }
}

// MARK: - Placeholder Image

struct PlaceholderImage: View {
    var body: some View {
        ZStack {
            Color.white.opacity(0.08)
            Image(systemName: "film")
                .font(.system(size: 40))
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Empty State View

struct EmptyStateView: View {
    let query: String

    var body: some View {
        VStack(spacing: DS.Space.s16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 60))
                .foregroundStyle(.secondary)

            Text("No results for \"\(query)\"")
                .font(.title2.bold())

            Text("Try searching for something else")
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 120)
    }
}

// MARK: - Search Placeholder View (when TMDB is disabled)

struct SearchPlaceholderView: View {
    var body: some View {
        VStack(spacing: DS.Space.s16) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 60))
                .foregroundStyle(.secondary)

            Text("Search Your Library")
                .font(.title2.bold())

            Text("Type to search for movies and TV shows in your Plex library")
                .font(.body)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, 120)
        .padding(.horizontal, DS.Space.s40)
    }
}

// MARK: - Search Background

struct SearchBackground: View {
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        ZStack {
            if theme.pureBlack {
                Color.black
            } else {
                tintedBackground
            }
        }
        .ignoresSafeArea()
    }

    private var tintedBackground: some View {
        ZStack {
            // Base gradient
            LinearGradient(
                colors: [
                    Color(hex: 0x0a0a0a),
                    Color(hex: 0x0f0f10),
                    Color(hex: 0x0b0c0d)
                ],
                startPoint: .top,
                endPoint: .bottom
            )

            // Subtle teal accent (top-right)
            RadialGradient(
                gradient: Gradient(colors: [
                    Color(red: 20/255, green: 76/255, blue: 84/255, opacity: 0.28),
                    .clear
                ]),
                center: .init(x: 0.88, y: 0.10),
                startRadius: 0,
                endRadius: 600
            )

        }
    }
}

#if DEBUG && canImport(PreviewsMacros)
#Preview {
    SearchView()
        .environmentObject(SessionManager.shared)
        .environmentObject(APIClient.shared)
        .frame(width: 1200, height: 800)
}
#endif