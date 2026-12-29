//
//  StageDetailsView.swift
//  FlixorTV
//
//  Details as one page: the hero with its actions, then sections that travel
//  up under a glass header carrying the title logo. The focused card of every
//  row sits at the leading edge, as on Home.
//

import FlixorKit
import SwiftUI

struct StageDetailsView: View {
    @ObservedObject var controller: StageDetailsController
    @ObservedObject private var viewModel: TVDetailsViewModel
    @ObservedObject private var board: FocusBoard
    @ObservedObject private var metadata: StageMetadataStore
    @ObservedObject private var trailer: StageTrailerPlayer
    @ObservedObject private var extras: StageDetailsExtras
    @Environment(\.flixorTheme) private var theme

    init(controller: StageDetailsController) {
        _trailer = ObservedObject(wrappedValue: controller.trailer)
        _extras = ObservedObject(wrappedValue: controller.extras)
        self.controller = controller
        _viewModel = ObservedObject(wrappedValue: controller.viewModel)
        _board = ObservedObject(wrappedValue: controller.board)
        _metadata = ObservedObject(wrappedValue: controller.metadata)
    }

    private typealias Rows = StageDetailsController.RowID

    /// Where the focused section sits under the header.
    private let sectionTop: CGFloat = 176
    /// Where the first section peeks in while focus is on the hero.
    private let restingTop: CGFloat = 968
    private let headerHeight: CGFloat = 128

    var body: some View {
        let scrolled = controller.isScrolled
        ZStack(alignment: .topLeading) {
            theme.background

            backdrop(scrolled: scrolled)

            hero
                .offset(y: scrolled ? -260 : 0)
                .opacity(scrolled ? 0 : 1)

            sections(scrolled: scrolled)

            header
                .offset(y: scrolled ? 0 : -headerHeight - 20)
                .opacity(scrolled ? 1 : 0)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
        .animation(StageMotion.settle, value: scrolled)
        .animation(StageMotion.rowTravel, value: controller.focusedSection?.id)
    }

    // MARK: Backdrop

    private func backdrop(scrolled: Bool) -> some View {
        ZStack {
            StageCrossfadeImage(url: controller.backdropURL)
                .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
                .clipped()
            if let player = trailer.player {
                // Black bars baked into the trailer are zoomed out of the frame.
                StageTrailerSurface(player: player) { trailer.markDisplaying() }
                    .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
                    .scaleEffect(trailer.letterboxZoom)
                    .animation(.easeInOut(duration: 0.8), value: trailer.letterboxZoom)
                    .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
                    .clipped()
                    .opacity(controller.trailerShowing ? 1 : 0)
                    .animation(.easeInOut(duration: 0.6), value: controller.trailerShowing)
            }
            LinearGradient(
                stops: [
                    .init(color: .black.opacity(0.86), location: 0),
                    .init(color: .black.opacity(0.55), location: 0.36),
                    .init(color: .clear, location: 0.7),
                ],
                startPoint: .leading, endPoint: .trailing
            )
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0.42),
                    .init(color: theme.background.opacity(0.82), location: 0.86),
                    .init(color: theme.background, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            theme.background.opacity(scrolled ? 0.82 : 0)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
    }

    // MARK: Hero

    private var hero: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.isInLibrary {
                StageAvailabilityChip()
                    .padding(.bottom, 22)
            }

            title
                .padding(.bottom, 20)

            // The title and the facts step back while the trailer plays.
            metaRow
                .scaleEffect(controller.trailerShowing ? StageMetrics.quietFactsScale : 1, anchor: .bottomLeading)
                .animation(StageMotion.settle, value: controller.trailerShowing)
                .padding(.bottom, 14)

            if !controller.techBadges.isEmpty || viewModel.rating != nil {
                HStack(spacing: 10) {
                    if let rating = viewModel.rating, !rating.isEmpty { StageTechBadge(text: rating) }
                    ForEach(controller.techBadges.prefix(5), id: \.self) { StageTechBadge(text: $0) }
                }
                .scaleEffect(controller.trailerShowing ? StageMetrics.quietFactsScale : 1, anchor: .topLeading)
                .animation(StageMotion.settle, value: controller.trailerShowing)
                .padding(.bottom, 18)
            }

            if !controller.overview.isEmpty {
                // The synopsis steps aside while the trailer plays.
                Text(controller.overview)
                    .font(StageType.body)
                    .lineSpacing(6)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(3)
                    .frame(width: 880, alignment: .leading)
                    .frame(maxHeight: controller.trailerShowing ? 0 : 124, alignment: .top)
                    .opacity(controller.trailerShowing ? 0 : 1)
                    .clipped()
                    .padding(.bottom, 30)
                    .animation(StageMotion.settle, value: controller.trailerShowing)
            }

            StageAIWhyLine(model: controller.ai)
                .padding(.bottom, controller.ai.whyLine == nil ? 0 : 26)

            HStack(spacing: 20) {
                ForEach(Array(controller.actions.enumerated()), id: \.offset) { index, action in
                    let focused = board.isFocused(Rows.actions, index)
                    actionButton(action, focused: focused)
                        .edgeNudge(board.nudge, active: focused)
                }
            }
            // Buttons keep their labels on one line, as the Mac's row does (fixedSize).
            .fixedSize()
        }
        .frame(width: 1100, height: 900, alignment: .bottomLeading)
        .offset(x: StageMetrics.gutter, y: 10)
    }

    @ViewBuilder
    private func actionButton(_ action: StageDetailsController.Action, focused: Bool) -> some View {
        switch action {
        case .play:
            StagePillButton(title: controller.playTitle, systemImage: controller.playIsAvailable ? "play.fill" : "xmark.circle", focused: focused, prominent: true)
        case .myList:
            StagePillButton(title: "My List", systemImage: controller.isInMyList ? "checkmark" : "plus", focused: focused)
        case .watched:
            let watched = viewModel.isWatchedState || controller.localWatched.titleWatched
            StagePillButton(title: watched ? "Watched" : "Mark Watched", systemImage: watched ? "checkmark.circle.fill" : "checkmark.circle", focused: focused)
        case .trailer:
            StagePillButton(title: "Trailer", systemImage: "film", focused: focused)
        case .sources:
            StagePillButton(title: "Sources", systemImage: "square.3.layers.3d", focused: focused)
        case .copies:
            StagePillButton(title: "Play From", systemImage: "server.rack", focused: focused)
        case .catchUp, .ask:
            StageAIActionPill(action: action, catchUpTitle: controller.ai.catchUpTitle, focused: focused, compact: controller.actions.count >= 6)
        case .request:
            StagePillButton(title: controller.requestTitle, systemImage: controller.canRequest ? "arrow.down.circle" : "checkmark.circle", focused: focused)
        }
    }

    @ViewBuilder private var title: some View {
        if let logo = controller.logoURL {
            let scale = controller.trailerShowing ? StageMetrics.quietTitleScale : 1
            // The logo takes the room its own shape needs, so what sits above it (the library chip)
            // rests on it: a wide, low logo is not left with empty space over it.
            StageFitted(within: CGSize(width: 620 * scale, height: 200 * scale)) {
                CachedAsyncImage(url: logo, contentMode: .fit, showsErrorView: false) { titleText }
            }
            .shadow(color: .black.opacity(0.55), radius: 18, x: 0, y: 4)
            .animation(StageMotion.settle, value: controller.trailerShowing)
        } else {
            StageShrunk(to: controller.trailerShowing ? StageMetrics.quietTitleScale : 1) { titleText }
                .animation(StageMotion.settle, value: controller.trailerShowing)
        }
    }

    private var titleText: some View {
        Text(controller.title)
            .font(.stage(76, .heavy))
            .tracking(-1.5)
            .foregroundStyle(theme.textPrimary)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: 900, alignment: .bottomLeading)
    }

    private var metaRow: some View {
        HStack(spacing: 16) {
            // Settings > Details > Ratings, each from its chosen source; else the one score.
            let ratings = controller.ratings
            if !ratings.isEmpty {
                ForEach(ratings) { StageRatingPill(rating: $0) }
            } else if let score = controller.score {
                HStack(spacing: 6) {
                    Image(systemName: "star.fill").foregroundStyle(theme.warning)
                    Text(score)
                }
            }
            if let year = viewModel.year, !year.isEmpty { Text(year) }
            if let length = controller.lengthLabel { Text(length) }
            if !viewModel.genres.isEmpty {
                Text(viewModel.genres.prefix(3).joined(separator: " · "))
                    .font(StageType.metaDim)
                    .foregroundStyle(theme.textSecondary)
            }
        }
        .font(StageType.meta)
        .foregroundStyle(theme.textPrimary)
        .lineLimit(1)
    }

    // MARK: Header

    /// The glass band that carries the title once the hero has scrolled away.
    private var header: some View {
        HStack(spacing: 36) {
            Group {
                if let logo = controller.logoURL {
                    CachedAsyncImage(url: logo, contentMode: .fit, showsErrorView: false) { headerTitle }
                        .frame(width: 280, height: 76, alignment: .leading)
                } else {
                    headerTitle
                }
            }

            HStack(spacing: 30) {
                ForEach(headerItems, id: \.id) { section in
                    let current = controller.isTabbed ? controller.selectedTab == section.key : controller.focusedSection?.key == section.key
                    Text(section.title)
                        .fixedSize()
                        .font(.stage(23, current ? .bold : .medium))
                        .foregroundStyle(current ? theme.textPrimary : theme.textTertiary)
                        .overlay(alignment: .bottom) {
                            Capsule().fill(theme.accent).frame(height: 4).offset(y: 14).opacity(current ? 1 : 0)
                        }
                }
            }
            .lineLimit(1)

            Spacer(minLength: 20)

            if controller.canPlay {
                HStack(spacing: 12) {
                    Image(systemName: "playpause.fill").font(.stage(20, .bold))
                    Text(controller.playTitle).font(.stage(22, .semibold))
                }
                .foregroundStyle(theme.textPrimary)
                .padding(.horizontal, 24)
                .frame(height: 54)
                .background(Capsule().fill(Color.white.opacity(0.14)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.16), lineWidth: 1))
            }
        }
        .padding(.horizontal, StageMetrics.gutter)
        .padding(.top, 26)
        .frame(width: StageMetrics.screen.width, height: headerHeight)
        .background { headerGlass }
    }

    /// Section names in the glass header, by their short tab labels (the Mac's
    /// tabs bar): one per section key, on one page and when tabbed.
    private var headerItems: [StageDetailsController.Section] {
        controller.availableSectionKeys.map { StageDetailsController.Section(id: $0.rawValue, key: $0, title: $0.tabLabel, rows: [], height: 0) }
    }

    private var headerTitle: some View {
        Text(controller.title)
            .font(.stage(34, .heavy))
            .tracking(-0.6)
            .foregroundStyle(theme.textPrimary)
            .lineLimit(1)
            .frame(maxWidth: 420, alignment: .leading)
    }

    @ViewBuilder private var headerGlass: some View {
        if #available(tvOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: Rectangle())
                .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1) }
        } else {
            Rectangle()
                .fill(.ultraThinMaterial)
                .overlay(Rectangle().fill(theme.background.opacity(0.35)))
                .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1) }
        }
    }

    // MARK: Sections

    private func sections(scrolled: Bool) -> some View {
        let focused = controller.focusedSection
        let offset = focused.map { sectionTop - controller.sectionTop($0) } ?? restingTop
        return ZStack(alignment: .topLeading) {
            ForEach(controller.sections) { section in
                let top = controller.sectionTop(section)
                let above = focused.map { top < controller.sectionTop($0) } ?? false
                sectionView(section, isCurrent: focused?.id == section.id)
                    .frame(width: StageMetrics.screen.width, height: section.height, alignment: .topLeading)
                    .offset(y: top)
                    // Sections above the focused one would sit under the header.
                    .opacity(above ? 0 : 1)
            }
            if viewModel.isLoading && controller.sections.isEmpty {
                ProgressView().scaleEffect(1.4).frame(width: StageMetrics.screen.width, height: 80)
            }
        }
        .frame(width: StageMetrics.screen.width, alignment: .topLeading)
        .offset(y: offset)
    }

    @ViewBuilder
    private func sectionView(_ section: StageDetailsController.Section, isCurrent: Bool) -> some View {
        if section.id == "tabs" {
            StageDetailsTabBar(controller: controller)
        } else {
            VStack(alignment: .leading, spacing: 0) {
                Text(section.title)
                    .font(StageType.rowHeader)
                    .tracking(-0.4)
                    .foregroundStyle(isCurrent ? theme.textPrimary : Color.white.opacity(0.62))
                    .lineLimit(1)
                    .frame(height: 40, alignment: .leading)
                    .padding(.leading, StageMetrics.gutter)
                    .padding(.bottom, 20)

                switch section.id {
                case "episodes": episodes
                case "cast": cast
                case "related": suggested(viewModel.related, row: Rows.related)
                case "similar": suggested(viewModel.similar, row: Rows.similar)
                case "trailers": trailers
                case "collection": collection
                case "whereToWatch": whereToWatch
                case "physical": physical
                case "guidance": guidance
                case "comments": comments
                default: about
                }
            }
        }
    }

    // MARK: Sections from the Mac (collection, releases, parents guide, comments)

    private var collection: some View {
        let parts = extras.collection?.parts ?? []
        let current = controller.tmdbNumber
        return track(row: Rows.collection, count: parts.count, pitch: StageMetrics.posterSize.width + StageMetrics.cardGap) { index, focused in
            StageCollectionPartCard(part: parts[index], isCurrent: parts[index].id == current, focused: focused)
        }
        .padding(.top, 10)
    }

    private var whereToWatch: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("United States")
                .font(.stage(21, .medium))
                .foregroundStyle(theme.textTertiary)
                .padding(.leading, StageMetrics.gutter)
                .frame(height: 26, alignment: .leading)
                .padding(.top, -14)
                .padding(.bottom, 24)
            if let content = extras.whereToWatch {
                StageWhereToWatchCard(content: content, focused: board.isFocused(Rows.whereToWatch, 0))
                    .edgeNudge(board.nudge, active: board.isFocused(Rows.whereToWatch, 0))
                    .padding(.leading, StageMetrics.gutter)
            }
        }
    }

    private var physical: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(physicalCaption)
                .font(.stage(21, .medium))
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
                .padding(.leading, StageMetrics.gutter)
                .frame(height: 26, alignment: .leading)
                .padding(.top, -14)
                .padding(.bottom, 24)
            track(row: Rows.physical, count: extras.editions.count, pitch: StageEditionCoverCard.size.width + StageMetrics.cardGap) { index, focused in
                StageEditionCoverCard(edition: extras.editions[index], focused: focused)
            }
        }
    }

    private var physicalCaption: String {
        let count = extras.editions.count
        let editions = count == 1 ? "1 edition" : "\(count) editions"
        if extras.physicalUsedFallback { return "\(editions) · none in your market, showing every country" }
        guard let code = extras.physicalCountry else { return "\(editions) · every country" }
        let name = MyBluraySettingsStore.discCountries.first { $0.code == code }?.name ?? code
        return "\(editions) · \(name)"
    }

    private var guidance: some View {
        let cards = extras.guidance.cards
        return track(row: Rows.guidance, count: cards.count, pitch: StageGuidanceCard.size.width + StageMetrics.cardGap) { index, focused in
            StageGuidanceCard(card: cards[index], focused: focused)
        }
        .padding(.top, 10)
    }

    @ViewBuilder private var comments: some View {
        switch extras.commentsPhase {
        case .loaded:
            track(row: Rows.comments, count: extras.comments.count, pitch: StageCommentCard.size.width + StageMetrics.cardGap) { index, focused in
                StageCommentCard(comment: extras.comments[index], focused: focused)
            }
            .padding(.top, 10)
        default:
            StageCommentStateCard(phase: extras.commentsPhase, focused: board.isFocused(Rows.comments, 0))
                .edgeNudge(board.nudge, active: board.isFocused(Rows.comments, 0))
                .padding(.leading, StageMetrics.gutter)
                .padding(.top, 10)
        }
    }

    /// A row with the fixed focus position: the track slides under the leading edge.
    private func track<Card: View>(row: String, count: Int, pitch: CGFloat, @ViewBuilder card: @escaping (Int, Bool) -> Card) -> some View {
        let column = board.column(row)
        let visible = Int((StageMetrics.screen.width / pitch).rounded(.up)) + 1
        let lower = max(0, column - 2)
        let upper = min(count - 1, column + visible)
        return ZStack(alignment: .topLeading) {
            if lower <= upper {
                ForEach(lower...upper, id: \.self) { index in
                    let focused = board.isFocused(row, index)
                    card(index, focused)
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

    // MARK: Episodes

    private var episodes: some View {
        VStack(alignment: .leading, spacing: 0) {
            if controller.seasonPosters {
                seasonPosters
                    .frame(height: StageSeasonPosterCard.size.height + 70, alignment: .topLeading)
                    .padding(.bottom, 24)
            } else {
                seasonChips
                    .frame(height: 54)
                    .padding(.bottom, 24)
            }

            if viewModel.episodes.isEmpty {
                Text(viewModel.episodesLoading ? "Loading episodes…" : "No episodes in this season")
                    .font(.stage(24, .medium))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.leading, StageMetrics.gutter)
            } else if controller.episodesVertical {
                verticalEpisodes
                    .opacity(viewModel.episodesLoading ? 0.4 : 1)
            } else {
                track(row: Rows.episodes, count: viewModel.episodes.count, pitch: StageMetrics.landscapeSize.width + StageMetrics.cardGap) { index, focused in
                    StageEpisodeCard(episode: viewModel.episodes[index], number: index + 1, focused: focused,
                                     locallyWatched: controller.localWatched.isEpisodeWatched(season: controller.selectedSeasonNumber, episode: index + 1),
                                     hidesSpoilers: controller.hidesSpoilers && !viewModel.episodes[index].isWatched && !focused,
                                     rating: extras.episodeRatings[index + 1])
                }
                .opacity(viewModel.episodesLoading ? 0.4 : 1)
            }
        }
    }

    /// Episode Layout > Vertical: a list of rows; the focused one stays in the
    /// first rows of the window, as the list moves under it.
    private var verticalEpisodes: some View {
        let count = viewModel.episodes.count
        let column = board.column(Rows.episodes)
        let visible = StageDetailsController.verticalEpisodeRows
        let first = max(0, min(column - 1, count - visible))
        let last = min(count - 1, first + visible)
        return ZStack(alignment: .topLeading) {
            ForEach(first...max(first, last), id: \.self) { index in
                if viewModel.episodes.indices.contains(index) {
                    let focused = board.isFocused(Rows.episodes, index)
                    StageEpisodeRow(episode: viewModel.episodes[index], number: index + 1, focused: focused,
                                    hidesSpoilers: controller.hidesSpoilers && !viewModel.episodes[index].isWatched && !focused,
                                    rating: extras.episodeRatings[index + 1])
                        .edgeNudge(board.nudge, active: focused)
                        .offset(y: CGFloat(index - first) * StageEpisodeRow.height)
                        .opacity(index - first >= visible ? 0 : 1)
                }
            }
        }
        .frame(width: StageMetrics.screen.width - StageMetrics.gutter * 2, height: CGFloat(visible) * StageEpisodeRow.height, alignment: .topLeading)
        .padding(.leading, StageMetrics.gutter)
        .animation(StageMotion.rowTravel, value: first)
    }

    /// Season Picker > Posters: each season's poster and its episode count.
    private var seasonPosters: some View {
        track(row: Rows.seasons, count: viewModel.seasons.count, pitch: StageSeasonPosterCard.size.width + StageMetrics.cardGap) { index, focused in
            let number = controller.seasonNumber(at: index)
            let art = number.flatMap { extras.seasonArt[$0] }
            StageSeasonPosterCard(title: viewModel.seasons[index].title, poster: art?.poster, episodeCount: art?.episodeCount,
                                  selected: viewModel.selectedSeasonKey == viewModel.seasons[index].id, focused: focused)
        }
    }

    private var seasonChips: some View {
        let column = board.column(Rows.seasons)
        // Long lists of seasons start a few chips before the focused one.
        let first = max(0, column - 5)
        return HStack(spacing: 14) {
            ForEach(Array(viewModel.seasons.enumerated()).filter { $0.offset >= first }, id: \.element.id) { index, season in
                let focused = board.isFocused(Rows.seasons, index)
                StageChip(title: season.title, selected: viewModel.selectedSeasonKey == season.id, focused: focused)
                    .edgeNudge(board.nudge, active: focused)
            }
        }
        .padding(.leading, StageMetrics.gutter)
    }

    // MARK: Cast

    private var cast: some View {
        let people = controller.people
        return track(row: Rows.cast, count: people.count, pitch: StagePersonCard.diameter + 34) { index, focused in
            StagePersonCard(person: people[index], focused: focused)
        }
        .padding(.top, 10)
    }

    // MARK: Posters

    /// Settings > Home > Cards > Titles Under Posters: always, or for the focused poster.
    @ViewBuilder
    private func posterCaption(_ item: MediaItem, focused: Bool) -> some View {
        let mode = CardStyleStore.shared.titleMode
        if mode == .always || (mode == .hover && focused) {
            StagePosterCaption(item: item, width: StageMetrics.posterSize.width)
                .offset(y: StageMetrics.posterSize.height)
                .transition(.opacity)
        }
    }

    /// Related and similar titles as landscape cards or posters (Suggested Rows > Card Shape).
    @ViewBuilder
    private func suggested(_ items: [MediaItem], row: String) -> some View {
        if controller.suggestedIsLandscape {
            track(row: row, count: items.count, pitch: StageMetrics.landscapeSize.width + StageMetrics.cardGap) { index, focused in
                StageLandscapeCard(item: items[index], focused: focused)
            }
            .padding(.top, 10)
        } else {
            track(row: row, count: items.count, pitch: StageMetrics.posterSize.width + StageMetrics.cardGap) { index, focused in
                StagePosterCard(item: items[index], focused: focused)
                    .overlay(alignment: .topLeading) { posterCaption(items[index], focused: focused) }
            }
            .padding(.top, 10)
        }
    }

    // MARK: Trailers

    private var trailers: some View {
        let trailers = controller.allTrailers
        return track(row: Rows.trailers, count: trailers.count, pitch: StageMetrics.landscapeSize.width + StageMetrics.cardGap) { index, focused in
            StageTrailerCard(trailer: trailers[index], focused: focused, thumbnail: extras.appleThumbnails[trailers[index].id])
        }
        .padding(.top, 10)
    }

    // MARK: About

    private var about: some View {
        let focused = board.isFocused(Rows.about, 0)
        return HStack(alignment: .top, spacing: 60) {
            VStack(alignment: .leading, spacing: 14) {
                if let tagline = viewModel.tagline, !tagline.isEmpty {
                    Text(tagline).font(.stage(26, .semibold)).italic().foregroundStyle(theme.textPrimary)
                }
                Text(controller.overview)
                    .font(.stage(24))
                    .lineSpacing(6)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(7)
            }
            .frame(width: 900, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 12) {
                ForEach(controller.facts, id: \.label) { fact in
                    HStack(alignment: .firstTextBaseline, spacing: 16) {
                        Text(fact.label)
                            .font(.stage(21, .semibold))
                            .foregroundStyle(theme.textTertiary)
                            .frame(width: 170, alignment: .leading)
                        Text(fact.value)
                            .font(.stage(22, .medium))
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(2)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .padding(36)
        .frame(width: StageMetrics.screen.width - StageMetrics.gutter * 2, height: 300, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(focused ? 0.1 : 0.05)))
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .strokeBorder(Color.white.opacity(focused ? 0.95 : 0.1), lineWidth: focused ? 4 : 1.5)
        )
        .animation(StageMotion.focusSpring, value: focused)
        .edgeNudge(board.nudge, active: focused)
        .padding(.leading, StageMetrics.gutter)
        .padding(.top, 10)
    }
}

// MARK: - Pieces

/// Offers its content at most `within`, and is as large as the content then is (a fixed frame
/// would keep the whole box, used or not).
struct StageFitted: Layout {
    let within: CGSize

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(ProposedViewSize(within))
        return CGSize(width: min(size.width, within.width), height: min(size.height, within.height))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: ProposedViewSize(bounds.size))
    }
}

/// Content drawn smaller from its bottom leading corner, taking only the room it then fills
/// (a scale effect alone keeps the full-size room).
struct StageShrunk<Content: View>: View {
    let scale: CGFloat
    let content: Content

    init(to scale: CGFloat, @ViewBuilder content: () -> Content) {
        self.scale = scale
        self.content = content()
    }

    var body: some View {
        Room(scale: scale) { content.scaleEffect(scale, anchor: .bottomLeading) }
    }

    private struct Room: Layout {
        let scale: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            guard let content = subviews.first else { return .zero }
            let size = content.sizeThatFits(proposal)
            return CGSize(width: size.width * scale, height: size.height * scale)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            // At its full size, from the bottom leading corner: the scale effect brings it into the room.
            let full = scale > 0 ? CGSize(width: bounds.width / scale, height: bounds.height / scale) : bounds.size
            subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.maxY), anchor: .bottomLeading, proposal: ProposedViewSize(full))
        }
    }
}

/// The Mac's availability chip (`DetailsAvailabilityBadge`) at TV scale.
struct StageAvailabilityChip: View {
    var body: some View {
        HStack(spacing: 9) {
            Image(systemName: "checkmark.seal.fill")
                .font(.stage(19, .semibold))
                .foregroundStyle(Color(hex: 0x34C759))
            Text("In your Plex library")
                .font(.stage(20, .semibold))
                .foregroundStyle(Color.white.opacity(0.92))
        }
        .padding(.horizontal, 16)
        .frame(height: 42)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.45)))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
    }
}

/// 4K, HDR, Atmos and the content rating: outlined, as on the Mac.
struct StageTechBadge: View {
    let text: String

    var body: some View {
        Text(text.uppercased())
            .font(.stage(18, .bold))
            .tracking(0.5)
            .foregroundStyle(Color.white.opacity(0.88))
            .padding(.horizontal, 12)
            .frame(height: 34)
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.white.opacity(0.42), lineWidth: 1.5))
    }
}

struct StageEpisodeCard: View {
    let episode: TVDetailsViewModel.Episode
    let number: Int
    let focused: Bool
    /// Marked watched on this Apple TV (Stremio-only mode).
    var locallyWatched = false
    /// Blurs the still and hides the description (unwatched, spoilers hidden).
    var hidesSpoilers = false
    /// TMDB rating (Settings > Details > Episode Ratings).
    var rating: Double?
    @Environment(\.flixorTheme) private var theme

    private let size = StageMetrics.landscapeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CachedAsyncImage(url: episode.image, contentMode: .fill, showsErrorView: false) {
                StageArtPlaceholder(title: episode.title)
            }
            .frame(width: size.width, height: size.height)
            .blur(radius: hidesSpoilers ? 26 : 0)
            .clipped()
            .background(theme.surfaceElevated)
            .overlay(alignment: .topLeading) {
                Text("\(number)")
                    .font(.stage(20, .bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 40, minHeight: 36)
                    .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.black.opacity(0.6)))
                    .padding(12)
            }
            .overlay(alignment: .topTrailing) {
                if episode.isWatched || locallyWatched {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.stage(26, .semibold))
                        .foregroundStyle(.white, Color(hex: 0x34C759))
                        .padding(12)
                }
            }
            .overlay(alignment: .bottom) {
                if let progress = episode.progressPct, progress > 0, progress < 100 {
                    GeometryReader { proxy in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.white.opacity(0.28))
                            Rectangle().fill(theme.accent).frame(width: proxy.size.width * CGFloat(progress) / 100)
                        }
                    }
                    .frame(height: 6)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: StageMetrics.landscapeRadius, style: .continuous))
            .stageCardFocus(focused, scale: StageMotion.focusScaleLandscape, radius: StageMetrics.landscapeRadius)

            VStack(alignment: .leading, spacing: 6) {
                // Two lines: long titles stay whole on small cards.
                Text(episode.title)
                    .font(.stage(23, .semibold))
                    .foregroundStyle(focused ? theme.textPrimary : Color.white.opacity(0.82))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                // Rating and length on their own line, so the title keeps the width.
                if (rating ?? 0) > 0 || (episode.durationMin ?? 0) > 0 {
                    HStack(spacing: 12) {
                        if let rating, rating > 0 {
                            HStack(spacing: 4) {
                                Image(systemName: "star.fill").font(.stage(15, .bold)).foregroundStyle(theme.warning)
                                Text(String(format: "%.1f", rating))
                            }
                        }
                        if let minutes = episode.durationMin, minutes > 0 { Text("\(minutes)m") }
                    }
                    .font(.stage(19, .medium))
                    .foregroundStyle(theme.textTertiary)
                }
                if let overview = episode.overview, !overview.isEmpty, !hidesSpoilers {
                    Text(overview)
                        .font(.stage(19))
                        .lineSpacing(3)
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(2)
                }
            }
            .frame(width: size.width, alignment: .leading)
            .padding(.top, 24)
        }
    }
}

struct StagePersonCard: View {
    /// 190 points at Medium, scaled with Settings > Home > Card Poster Size.
    static var diameter: CGFloat { (190 * StageCardMetrics.scale).rounded() }
    let person: TVDetailsViewModel.Person
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(spacing: 0) {
            CachedAsyncImage(url: person.profile, contentMode: .fill, showsErrorView: false) {
                ZStack {
                    theme.surfaceElevated
                    Image(systemName: "person.fill").font(.stage(64)).foregroundStyle(theme.textTertiary)
                }
            }
            .frame(width: Self.diameter, height: Self.diameter)
            .background(theme.surfaceElevated)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(focused ? 0.95 : 0.14), lineWidth: focused ? 4 : 1.5))
            .scaleEffect(focused ? StageMotion.focusScalePoster : 1)
            .shadow(color: .black.opacity(focused ? 0.55 : 0), radius: 24, x: 0, y: 16)
            .animation(StageMotion.focusSpring, value: focused)

            Text(person.name)
                .font(.stage(21, .semibold))
                .foregroundStyle(focused ? theme.textPrimary : Color.white.opacity(0.82))
                .lineLimit(1)
                .padding(.top, 24)
            if let role = person.role, !role.isEmpty {
                Text(role)
                    .font(.stage(18, .medium))
                    .foregroundStyle(theme.textTertiary)
                    .lineLimit(1)
                    .padding(.top, 2)
            }
        }
        .frame(width: Self.diameter)
    }
}

struct StageTrailerCard: View {
    let trailer: TVTrailer
    let focused: Bool
    /// Artwork for trailers that are not on YouTube (Apple TV, from MyBluray).
    var thumbnail: URL?
    @Environment(\.flixorTheme) private var theme

    private let size = StageMetrics.landscapeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CachedAsyncImage(url: thumbnail ?? trailer.thumbnailURL, contentMode: .fill, showsErrorView: false) {
                StageArtPlaceholder(title: trailer.name)
            }
            .frame(width: size.width, height: size.height)
            .background(theme.surfaceElevated)
            .overlay {
                Image(systemName: "play.fill")
                    .font(.stage(30, .bold))
                    .foregroundStyle(.white)
                    .frame(width: 76, height: 76)
                    .background(Circle().fill(Color.black.opacity(0.55)))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 1.5))
                    .opacity(focused ? 1 : 0.75)
            }
            .clipShape(RoundedRectangle(cornerRadius: StageMetrics.landscapeRadius, style: .continuous))
            .stageCardFocus(focused, scale: StageMotion.focusScaleLandscape, radius: StageMetrics.landscapeRadius)

            Text(trailer.name)
                .font(.stage(22, .semibold))
                .foregroundStyle(focused ? theme.textPrimary : Color.white.opacity(0.82))
                .lineLimit(1)
                .frame(width: size.width, alignment: .leading)
                .padding(.top, 24)
            Text(trailer.site.lowercased() == "youtube" ? trailer.type : "\(trailer.type) · \(trailer.site)")
                .font(.stage(18, .medium))
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
                .padding(.top, 2)
        }
    }
}

// MARK: - Episode layout and season picker options

/// Episode Layout > Vertical: still, number and title, rating and length, description.
struct StageEpisodeRow: View {
    static var height: CGFloat { (StageMetrics.landscapeSize.height * 0.62).rounded() + 34 }
    let episode: TVDetailsViewModel.Episode
    let number: Int
    let focused: Bool
    var hidesSpoilers = false
    var rating: Double?
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        let still = CGSize(width: (StageMetrics.landscapeSize.width * 0.62).rounded(), height: (StageMetrics.landscapeSize.height * 0.62).rounded())
        HStack(alignment: .top, spacing: 30) {
            CachedAsyncImage(url: episode.image, contentMode: .fill, showsErrorView: false) { StageArtPlaceholder(title: episode.title) }
                .frame(width: still.width, height: still.height)
                .blur(radius: hidesSpoilers ? 22 : 0)
                .clipped()
                .background(theme.surfaceElevated)
                .overlay(alignment: .bottom) {
                    if let progress = episode.progressPct, progress > 0, progress < 100 {
                        GeometryReader { proxy in
                            ZStack(alignment: .leading) {
                                Rectangle().fill(Color.white.opacity(0.28))
                                Rectangle().fill(theme.accent).frame(width: proxy.size.width * CGFloat(progress) / 100)
                            }
                        }
                        .frame(height: 5)
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: StageMetrics.landscapeRadius, style: .continuous))
                .stageCardFocus(focused, scale: StageMotion.focusScaleLandscape, radius: StageMetrics.landscapeRadius)

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 14) {
                    Text("\(number). \(episode.title)")
                        .font(.stage(25, .semibold))
                        .foregroundStyle(focused ? theme.textPrimary : Color.white.opacity(0.82))
                        .lineLimit(1)
                    if episode.isWatched {
                        Image(systemName: "checkmark.circle.fill").font(.stage(22, .semibold)).foregroundStyle(.white, Color(hex: 0x34C759))
                    }
                }
                HStack(spacing: 14) {
                    if let rating, rating > 0 {
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill").font(.stage(15, .bold)).foregroundStyle(theme.warning)
                            Text(String(format: "%.1f", rating))
                        }
                    }
                    if let minutes = episode.durationMin, minutes > 0 { Text("\(minutes) min") }
                }
                .font(.stage(19, .medium))
                .foregroundStyle(theme.textTertiary)
                if let overview = episode.overview, !overview.isEmpty, !hidesSpoilers {
                    Text(overview).font(.stage(20)).lineSpacing(3).foregroundStyle(theme.textTertiary).lineLimit(2)
                }
            }
            .frame(maxWidth: 1000, alignment: .leading)
        }
    }
}

/// Season Picker > Posters: the season's poster, its name and episode count.
struct StageSeasonPosterCard: View {
    /// Follows Card Poster Size up to Medium: larger, the episodes under it would not fit on screen.
    static var size: CGSize {
        let scale = min(1, StageCardMetrics.scale)
        return CGSize(width: (150 * scale).rounded(), height: (225 * scale).rounded())
    }
    let title: String
    let poster: URL?
    let episodeCount: Int?
    let selected: Bool
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CachedAsyncImage(url: poster, contentMode: .fill, showsErrorView: false) { StageArtPlaceholder(title: title) }
                .frame(width: Self.size.width, height: Self.size.height)
                .background(theme.surfaceElevated)
                .clipShape(RoundedRectangle(cornerRadius: StageMetrics.posterRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: StageMetrics.posterRadius, style: .continuous)
                    .strokeBorder(theme.accent, lineWidth: selected && !focused ? 4 : 0))
                .stageCardFocus(focused, scale: StageMotion.focusScalePoster, radius: StageMetrics.posterRadius)
            Text(title)
                .font(.stage(20, selected ? .bold : .semibold))
                .foregroundStyle(selected || focused ? theme.textPrimary : Color.white.opacity(0.75))
                .lineLimit(1)
                .padding(.top, 18)
            if let episodeCount {
                Text(episodeCount == 1 ? "1 episode" : "\(episodeCount) episodes").font(.stage(17, .medium)).foregroundStyle(theme.textTertiary)
            }
        }
        .frame(width: Self.size.width, alignment: .leading)
    }
}

/// One rating in the hero (the Mac's RatingsStrip pill): the source's mark and the score.
struct StageRatingPill: View {
    let rating: MergedRating
    @Environment(\.flixorTheme) private var theme

    private var mark: String {
        switch rating.kind {
        case .imdb: return "IMDb"
        case .rtCritics: return rating.value >= 60 ? "🍅" : "🤢"
        case .rtAudience: return "🍿"
        case .letterboxd: return "Letterboxd"
        case .metacritic: return "Metacritic"
        case .tmdb: return "TMDB"
        case .trakt: return "Trakt"
        }
    }

    var body: some View {
        HStack(spacing: 7) {
            if rating.kind == .imdb {
                Text("IMDb").font(.stage(17, .heavy)).foregroundStyle(.black)
                    .padding(.horizontal, 6).frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 5).fill(Color(hex: 0xF5C518)))
            } else {
                Text(mark).font(.stage(rating.kind == .rtCritics || rating.kind == .rtAudience ? 22 : 18, .bold)).foregroundStyle(theme.textSecondary)
            }
            Text(rating.text).font(StageType.meta).foregroundStyle(theme.textPrimary)
        }
        .fixedSize()
    }
}
