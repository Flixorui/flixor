//
//  NewPopularView.swift
//  FlixorMac
//
//  New & Popular screen - 1:1 feature match with web version
//

import SwiftUI

struct NewPopularView: View {
    @StateObject private var viewModel = NewPopularViewModel()
    @EnvironmentObject private var router: NavigationRouter
    @EnvironmentObject private var watchlistController: WatchlistController

    private let horizontalPadding: CGFloat = 64
    private let gridSpacing: CGFloat = 16

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                // Hero Section
                if let hero = viewModel.hero {
                    NewPopularHero(
                        data: hero,
                        onPlay: {
                            if hero.canPlay {
                                navigateToPlayer(hero.id)
                            }
                        },
                        onMoreInfo: {
                            navigateToDetails(hero.id, mediaType: hero.mediaType)
                        }
                    )
                }

                // Tab Navigation + Filters
                VStack(alignment: .leading, spacing: DS.Space.s16) {
                    HStack(spacing: 0) {
                        // Tabs
                        tabNavigation
                        Spacer()
                        // Filters
                        filterControls
                    }
                    .padding(.horizontal, horizontalPadding)
                    .padding(.top, DS.Space.s32)

                    Divider()
                        .padding(.horizontal, horizontalPadding)
                }

                // Content Area
                if viewModel.isLoading && !activeTabHasContent {
                    loadingView
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, DS.Space.s32)
                } else if let errorMessage = viewModel.errorMessage {
                    errorView(errorMessage)
                        .padding(.horizontal, horizontalPadding)
                        .padding(.top, DS.Space.s32)
                } else {
                    contentView
                        .padding(.top, DS.Space.s32)
                }
            }
            .background(TabScrollObserver(tab: .newPopular))
        }
        .background(HomeBackground())
        .navigationTitle("")
        .task {
            await viewModel.loadIfNeeded()
        }
        .onChange(of: viewModel.activeTab) { _ in
            Task { await viewModel.loadIfNeeded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .tmdbLanguageDidChange)) { _ in
            Task { await viewModel.reloadAll() }
        }
        // Content type only filters rows in this view, so it needs no reload.
        .onChange(of: viewModel.period) { _ in
            Task { await viewModel.load() }
        }
    }

    /// Rows already on screen stay visible while the rest of the tab loads.
    private var activeTabHasContent: Bool {
        switch viewModel.activeTab {
        case .trending:
            return !viewModel.recentlyAdded.isEmpty || !viewModel.popularPlex.isEmpty
                || !viewModel.trendingMovies.isEmpty || !viewModel.trendingShows.isEmpty
        case .top10:
            return !viewModel.top10Sections.isEmpty
        case .comingSoon:
            return !viewModel.upcoming.isEmpty
        case .worthWait:
            return !viewModel.anticipated.isEmpty
        }
    }

    // MARK: - Tab Navigation

    private var tabNavigation: some View {
        HStack(spacing: DS.Space.s32) {
            ForEach(NewPopularViewModel.Tab.allCases) { tab in
                Button(action: {
                    viewModel.activeTab = tab
                }) {
                    VStack(spacing: DS.Space.s6) {
                        Text(tab.localizedRawValue)
                            .font(.flixor(.bodyLarge, weight: .semibold))
                            .foregroundStyle(viewModel.activeTab == tab ? .white : .white.opacity(0.5))

                        Rectangle()
                            .fill(viewModel.activeTab == tab ? Color.white : Color.clear)
                            .frame(height: 3)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    // MARK: - Filter Controls

    private var filterControls: some View {
        HStack(spacing: DS.Space.s16) {
            // Content Type Filter
            Picker("Type", selection: $viewModel.contentType) {
                ForEach(NewPopularViewModel.ContentType.allCases) { type in
                    Text(type.localizedRawValue).tag(type)
                }
            }
            .pickerStyle(.menu)
            .frame(width: 140)

            // Period Filter (only for Trending and Top 10)
            if viewModel.activeTab == .trending || viewModel.activeTab == .top10 {
                Picker("Period", selection: $viewModel.period) {
                    ForEach(NewPopularViewModel.Period.allCases) { period in
                        Text(period.localizedRawValue).tag(period)
                    }
                }
                .pickerStyle(.menu)
                .frame(width: 140)
            }
        }
    }

    // MARK: - Content Views

    @ViewBuilder
    private var contentView: some View {
        switch viewModel.activeTab {
        case .trending:
            trendingContent
        case .top10:
            top10Content
        case .comingSoon:
            comingSoonContent
        case .worthWait:
            worthWaitContent
        }
    }

    private var trendingContent: some View {
        VStack(alignment: .leading, spacing: DS.Space.s40) {
            // New on Plex
            if !viewModel.recentlyAdded.isEmpty {
                contentRow(title: String(localized: "New on Your Plex"), items: viewModel.recentlyAdded)
            }

            // Popular on Plex
            if !viewModel.popularPlex.isEmpty {
                contentRow(title: String(localized: "Popular on Your Plex"), items: viewModel.popularPlex)
            }

            // Trending Movies
            if (viewModel.contentType == .all || viewModel.contentType == .movies) && !viewModel.trendingMovies.isEmpty {
                contentRow(title: String(localized: "Trending Movies"), items: viewModel.trendingMovies)
            }

            // Trending TV Shows
            if (viewModel.contentType == .all || viewModel.contentType == .shows) && !viewModel.trendingShows.isEmpty {
                contentRow(title: String(localized: "Trending TV Shows"), items: viewModel.trendingShows)
            }
        }
        .padding(.bottom, DS.Space.s40)
    }

    private var top10Content: some View {
        // The two Trakt charts, then the streaming service charts from Settings (Top 10 Lists).
        let sections = viewModel.top10Sections
        return VStack(alignment: .leading, spacing: DS.Space.s40) {
            ForEach(sections) { section in
                if section.id.hasPrefix("np-top-") || section.id.hasPrefix("\(StreamingAvailabilityStore.rowIdPrefix)top-") {
                    TopTenRow(section: section) { navigateToDetails($0.id, mediaType: $0.type == "show" ? "tv" : "movie") }
                } else {
                    PosterSectionRow(section: section) { navigateToDetails($0.id, mediaType: $0.type == "show" ? "tv" : "movie") }
                }
            }
            if sections.isEmpty {
                Text("No top 10 content available")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, horizontalPadding)
            }
        }
        .padding(.bottom, DS.Space.s32)
        .onReceive(NotificationCenter.default.publisher(for: StreamingAvailabilityStore.didUpdateNotification)) { _ in
            viewModel.showSavedServiceCharts()
        }
    }

    private var comingSoonContent: some View {
        VStack(alignment: .leading, spacing: DS.Space.s24) {
            if !viewModel.upcoming.isEmpty {
                contentRow(title: String(localized: "Coming Soon"), items: viewModel.upcoming)
                    .padding(.horizontal, horizontalPadding)
            } else {
                Text("No upcoming content available")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, horizontalPadding)
            }
        }
        .padding(.bottom, DS.Space.s32)
    }

    private var worthWaitContent: some View {
        VStack(alignment: .leading, spacing: DS.Space.s24) {
            if !viewModel.anticipated.isEmpty {
                contentRow(title: String(localized: "Most Anticipated"), items: viewModel.anticipated)
                    .padding(.horizontal, horizontalPadding)
            } else {
                Text("No anticipated content available")
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, horizontalPadding)
            }
        }
        .padding(.bottom, DS.Space.s32)
    }

    // MARK: - Content Row

    private func contentRow(title: String, items: [DisplayMediaItem]) -> some View {
        VStack(alignment: .leading, spacing: DS.Space.s12) {
            // Header
            Text(title)
                .font(.title2.bold())
                .foregroundStyle(.primary)
                .padding(.horizontal, DS.Space.s20)

            // Carousel with navigation arrows
            CarouselView(
                items: items,
                itemWidth: 420,
                spacing: 16,
                rowHeight: (420 * 0.5) + 56
            ) { item in
                LandscapeCard(
                    item: item.toMediaItem(),
                    width: 420,
                    onTap: {
                        navigateToDetails(item.id, mediaType: item.mediaType)
                    }
                )
            }
            .frame(height: (420 * 0.5) + 56)
        }
    }

    // MARK: - Loading & Error States

    private var loadingView: some View {
        VStack(spacing: DS.Space.s40) {
            ForEach(0..<3, id: \.self) { _ in
                VStack(alignment: .leading, spacing: DS.Space.s12) {
                    // Title skeleton
                    SkeletonView(height: 24, cornerRadius: DS.Radius.r8)
                        .frame(width: 200)
                        .padding(.horizontal, DS.Space.s20)

                    // Cards skeleton - landscape aspect ratio (2:1) with 420px width
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(spacing: DS.Space.s16) {
                            ForEach(0..<8, id: \.self) { _ in
                                SkeletonView(height: 210, cornerRadius: DS.Radius.r14)
                                    .frame(width: 420)
                            }
                        }
                        .padding(.horizontal, DS.Space.s20)
                    }
                    .frame(height: (420 * 0.5) + 56)
                }
            }
        }
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: DS.Space.s16) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.flixorIcon(DS.Icon.huge))
                .foregroundStyle(.orange)

            Text(message)
                .font(.headline)
                .foregroundStyle(.white)

            Button("Retry") {
                Task { await viewModel.load() }
            }
            .buttonStyle(.borderedProminent)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DS.Space.s80)
    }

    // MARK: - Navigation Helpers

    private func navigateToDetails(_ id: String, mediaType: String) {
        // Convert DisplayMediaItem to MediaItem for navigation
        let item = MediaItem(
            id: id,
            title: "",
            type: mediaType == "tv" ? "show" : "movie",
            thumb: nil,
            art: nil,
            year: nil,
            rating: nil,
            duration: nil,
            viewOffset: nil,
            summary: nil,
            grandparentTitle: nil,
            grandparentThumb: nil,
            grandparentArt: nil,
            grandparentRatingKey: nil,
            parentIndex: nil,
            index: nil,
            parentRatingKey: nil,
            parentTitle: nil,
            leafCount: nil,
            viewedLeafCount: nil
        )
        router.newPopularPath.append(DetailsNavigationItem(item: item))
    }

    private func navigateToPlayer(_ id: String) {
        let item = MediaItem(
            id: id,
            title: "",
            type: "movie",
            thumb: nil,
            art: nil,
            year: nil,
            rating: nil,
            duration: nil,
            viewOffset: nil,
            summary: nil,
            grandparentTitle: nil,
            grandparentThumb: nil,
            grandparentArt: nil,
            grandparentRatingKey: nil,
            parentIndex: nil,
            index: nil,
            parentRatingKey: nil,
            parentTitle: nil,
            leafCount: nil,
            viewedLeafCount: nil
        )
        router.newPopularPath.append(PlayerDestination.plex(item))
    }
}

#if DEBUG && canImport(PreviewsMacros)
#Preview {
    NavigationStack {
        NewPopularView()
            .environmentObject(NavigationRouter())
            .environmentObject(WatchlistController())
    }
}
#endif
