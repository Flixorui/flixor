//
//  StageHomeView.swift
//  FlixorTV
//
//  Home: the stage at the top follows whatever has focus (backdrop, logo,
//  details, then its trailer), and rows slide under a fixed focus position.
//

import FlixorKit
import SwiftUI

struct StageHomeView: View {
    @ObservedObject var controller: StageHomeController
    @ObservedObject private var trailer: StageTrailerPlayer
    @ObservedObject private var metadata: StageMetadataStore
    @Environment(\.flixorTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(controller: StageHomeController) {
        self.controller = controller
        _trailer = ObservedObject(wrappedValue: controller.trailer)
        _metadata = ObservedObject(wrappedValue: controller.metadata)
    }

    private var trailerShowing: Bool { trailer.phase == .playing }

    /// Settings > Home > Hero > Layout: Billboard shows the hero as an inset card.
    private var billboard: Bool { controller.heroIsBillboard && controller.showsHero && !controller.isCompact }
    /// How far the text moves in from the screen edge inside the billboard card.
    private var heroInset: CGFloat { billboard ? 56 : 0 }

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.background

            backdrop
            ambient
            info
            heroActions
            pageDots
            rows

            if controller.isLoading {
                ProgressView()
                    .scaleEffect(1.6)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        .clipped()
        .task { await controller.load() }
    }

    // MARK: Backdrop

    private var backdrop: some View {
        ZStack {
            StageCrossfadeImage(url: controller.stageItem.flatMap { metadata.details(for: $0)?.backdropURL ?? StageArt.backdrop($0) })

            if let player = trailer.player {
                // Black bars baked into the trailer are zoomed out of the frame.
                StageTrailerSurface(player: player) { trailer.markDisplaying() }
                    .scaleEffect(trailer.letterboxZoom)
                    .animation(reduceMotion ? nil : .easeInOut(duration: 0.8), value: trailer.letterboxZoom)
                    .opacity(trailerShowing ? 1 : 0)
                    .animation(.easeInOut(duration: 0.6), value: trailerShowing)
            }

            // Readability: top for the bar, left for the text, bottom into the rows.
            LinearGradient(stops: [
                .init(color: theme.background.opacity(0.72), location: 0),
                .init(color: theme.background.opacity(0), location: 0.17),
            ], startPoint: .top, endPoint: .bottom)
            LinearGradient(stops: [
                .init(color: theme.background, location: 0),
                .init(color: theme.background.opacity(0.94), location: 0.10),
                .init(color: theme.background.opacity(0.72), location: 0.24),
                .init(color: theme.background.opacity(0.36), location: 0.40),
                .init(color: theme.background.opacity(0), location: 0.58),
            ], startPoint: .leading, endPoint: .trailing)
            LinearGradient(stops: [
                .init(color: theme.background, location: 0),
                .init(color: theme.background.opacity(0.9), location: 0.12),
                .init(color: theme.background.opacity(0.45), location: 0.28),
                .init(color: theme.background.opacity(0), location: 0.48),
            ], startPoint: .bottom, endPoint: .top)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        .clipped()
        // The whole group fades to nothing at its left and bottom edges. Once it
        // is scaled into the corner those edges sit in the middle of the screen,
        // and any hard boundary there, however dark, shows as a line.
        // A billboard hero shows the artwork through an inset rounded card instead.
        .mask {
            ZStack {
                LinearGradient(stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.05),
                    .init(color: .black, location: 1),
                ], startPoint: .leading, endPoint: .trailing)
                .mask(
                    LinearGradient(stops: [
                        .init(color: .clear, location: 0),
                        .init(color: .black, location: 0.05),
                        .init(color: .black, location: 1),
                    ], startPoint: .bottom, endPoint: .top)
                )
                .opacity(billboard ? 0 : 1)

                RoundedRectangle(cornerRadius: StageHomeView.billboardRadius, style: .continuous)
                    .frame(width: StageHomeView.billboardFrame.width, height: StageHomeView.billboardFrame.height)
                    .position(x: StageHomeView.billboardFrame.midX, y: StageHomeView.billboardFrame.midY)
                    .opacity(billboard ? 1 : 0)
            }
            .animation(reduceMotion ? nil : StageMotion.settle, value: billboard)
        }
        .overlay {
            RoundedRectangle(cornerRadius: StageHomeView.billboardRadius, style: .continuous)
                .strokeBorder(Color.white.opacity(0.12), lineWidth: 1.5)
                .frame(width: StageHomeView.billboardFrame.width, height: StageHomeView.billboardFrame.height)
                .position(x: StageHomeView.billboardFrame.midX, y: StageHomeView.billboardFrame.midY)
                .opacity(billboard ? 1 : 0)
                .animation(reduceMotion ? nil : StageMotion.settle, value: billboard)
        }
        .scaleEffect(controller.isCompact ? StageMetrics.compactBackdropScale : 1, anchor: .topTrailing)
        .animation(reduceMotion ? nil : StageMotion.settle, value: controller.isCompact)
    }

    /// A blurred wash of the focused title's artwork behind the rows.
    private var ambient: some View {
        StageCrossfadeImage(url: controller.ambientItem.flatMap(StageArt.ambient), animation: .easeInOut(duration: 1))
            .frame(width: StageMetrics.screen.width * 1.3, height: 700 * 1.3)
            .blur(radius: 90)
            .saturation(1.6)
            .opacity(StagePreferences.shared.ambientBackgroundEnabled ? 0.34 : 0)
            .frame(width: StageMetrics.screen.width, height: 700)
            .mask(LinearGradient(colors: [.clear, .black, .black], startPoint: .top, endPoint: .bottom))
            .offset(y: StageMetrics.screen.height - 700)
            .allowsHitTesting(false)
    }

    /// The billboard card: inside the gutters, between the top bar and the rows.
    static let billboardFrame = CGRect(x: StageMetrics.gutter, y: 128, width: StageMetrics.screen.width - StageMetrics.gutter * 2, height: 646)
    static let billboardRadius: CGFloat = 44

    // MARK: Info block

    private var info: some View {
        ZStack(alignment: .bottomLeading) {
            Color.clear
            if let item = controller.stageItem {
                StageInfoBlock(item: item, details: metadata.details(for: item), compact: controller.isCompact, hidesSynopsis: trailerShowing || controller.stageLift > 100, quiet: trailerShowing)
                    .id(item.id)
                    .transition(.asymmetric(
                        insertion: .opacity.combined(with: .offset(y: 10)).animation(StageMotion.infoIn),
                        removal: .opacity.animation(StageMotion.infoOut)
                    ))
            }
        }
        .frame(width: 820, height: 630, alignment: .bottomLeading)
        // Taller cards raise the focused row; the text moves up with it.
        .offset(x: StageMetrics.gutter + heroInset, y: controller.isCompact ? -100 - controller.stageLift : 0)
        .animation(StageMotion.settle, value: controller.isCompact)
        .animation(StageMotion.infoIn, value: controller.stageItem?.id)
    }

    private var heroActions: some View {
        HStack(spacing: 20) {
            StagePillButton(title: "Play", systemImage: "play.fill", focused: heroFocused(.play), prominent: true)
                .edgeNudge(controller.nudge, active: heroFocused(.play))
            StagePillButton(title: "More Info", systemImage: "info.circle", focused: heroFocused(.info))
                .edgeNudge(controller.nudge, active: heroFocused(.info))
        }
        .offset(x: StageMetrics.gutter + heroInset, y: controller.isCompact ? 684 : 660)
        .opacity(controller.isCompact ? 0 : 1)
        .animation(StageMotion.settle, value: controller.isCompact)
    }

    private func heroFocused(_ action: StageHomeController.HeroAction) -> Bool {
        controller.hasFocus && controller.mode == .hero && controller.heroAction == action
    }

    private var pageDots: some View {
        HStack(spacing: 10) {
            ForEach(controller.heroItems.indices, id: \.self) { index in
                Capsule()
                    .fill(Color.white.opacity(index == controller.heroIndex ? 0.92 : 0.35))
                    .frame(width: index == controller.heroIndex ? 40 : 10, height: 10)
            }
        }
        .animation(StageMotion.settle, value: controller.heroIndex)
        .frame(width: StageMetrics.screen.width - StageMetrics.gutter * 2 - heroInset * 2, alignment: .trailing)
        .offset(x: StageMetrics.gutter + heroInset, y: 716)
        .opacity(controller.isCompact || controller.heroItems.count < 2 ? 0 : 1)
        .animation(.easeInOut(duration: 0.3), value: controller.isCompact)
    }

    // MARK: Rows

    private var rows: some View {
        let focusTop = controller.isCompact ? controller.focusRowsTop : StageMetrics.heroRowsTop
        let offset = focusTop - (controller.isCompact ? controller.rowTop(controller.rowIndex) : 0)
        return ZStack(alignment: .topLeading) {
            ForEach(Array(controller.rows.enumerated()), id: \.element.id) { index, row in
                // Only the rows near focus are built.
                if abs(index - controller.rowIndex) <= 2 {
                    StageRowView(row: row, controller: controller, isCurrent: controller.isCompact && index == controller.rowIndex)
                        .offset(y: controller.rowTop(index))
                        // Rows above the focused one would sit over the stage.
                        .opacity(controller.isCompact && index < controller.rowIndex ? 0 : 1)
                }
            }
        }
        .frame(width: StageMetrics.screen.width, alignment: .topLeading)
        .offset(y: offset)
    }
}

// MARK: - Info block

private struct StageInfoBlock: View {
    let item: MediaItem
    let details: StageDetails?
    let compact: Bool
    let hidesSynopsis: Bool
    /// A trailer is playing behind the block: the title and the facts row
    /// step back so the picture has the room.
    var quiet = false
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            title
                .padding(.bottom, 18)

            HStack(spacing: 14) {
                if let rating = item.rating ?? details?.rating, rating > 0 {
                    HStack(spacing: 6) {
                        Image(systemName: "star.fill").foregroundStyle(theme.warning)
                        Text(String(format: "%.1f", rating))
                    }
                }
                if let year = item.year ?? details?.year { Text(String(year)) }
                if let runtime { Text(runtime) }
                Text(typeLabel).font(StageType.metaDim).foregroundStyle(theme.textSecondary)
            }
            .font(StageType.meta)
            .foregroundStyle(theme.textPrimary)
            .lineLimit(1)
            .scaleEffect(quiet ? StageMetrics.quietFactsScale : 1, anchor: .bottomLeading)
            .animation(StageMotion.settle, value: quiet)
            .padding(.bottom, 12)

            if let summary = summaryText, !summary.isEmpty {
                Text(summary)
                    .font(StageType.body)
                    .lineSpacing(6)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(3)
                    .frame(width: 800, alignment: .leading)
                    .frame(maxHeight: hidesSynopsis ? 0 : 124, alignment: .top)
                    .opacity(hidesSynopsis ? 0 : 1)
                    .clipped()
                    .animation(StageMotion.settle, value: hidesSynopsis)
            }
        }
    }

    /// An episode presents its series, as on the Mac.
    private var summaryText: String? {
        if item.type == "episode" || item.type == "season", let series = details?.summary, !series.isEmpty { return series }
        if let own = item.summary, !own.isEmpty { return own }
        return details?.summary
    }

    @ViewBuilder private var title: some View {
        let full = compact ? CGSize(width: 440, height: 130) : CGSize(width: 600, height: 190)
        let scale = quiet ? StageMetrics.quietTitleScale : 1
        let size = CGSize(width: full.width * scale, height: full.height * scale)
        if let logo = details?.logoURL ?? StageArt.logo(item) {
            CachedAsyncImage(url: logo, contentMode: .fit, showsErrorView: false) {
                titleText
            }
            .frame(width: size.width, height: size.height, alignment: .bottomLeading)
            .shadow(color: .black.opacity(0.55), radius: 18, x: 0, y: 4)
            .animation(StageMotion.settle, value: compact)
            .animation(StageMotion.settle, value: quiet)
        } else {
            titleText
                .scaleEffect(scale, anchor: .bottomLeading)
                .animation(StageMotion.settle, value: quiet)
        }
    }

    private var titleText: some View {
        Text(item.grandparentTitle ?? item.title)
            .font(.stage(compact ? 54 : 72, .heavy))
            .tracking(-1.5)
            .foregroundStyle(theme.textPrimary)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: 760, alignment: .bottomLeading)
    }

    private var runtime: String? {
        if let seasons = details?.seasons, seasons > 0 { return seasons == 1 ? "1 Season" : "\(seasons) Seasons" }
        let minutes = item.duration.map { $0 / 60_000 } ?? details?.runtimeMinutes ?? 0
        guard minutes > 0 else { return nil }
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    private var typeLabel: String {
        switch item.type {
        case "show":
            if let genres = details?.genres, !genres.isEmpty { return genres.joined(separator: " · ") }
            return "Series"
        case "episode":
            var parts: [String] = []
            if let season = item.parentIndex, let episode = item.index { parts.append("S\(season) · E\(episode)") }
            if let genres = details?.genres, !genres.isEmpty { parts.append(genres.joined(separator: " · ")) } else { parts.append(item.title) }
            return parts.joined(separator: "  ·  ")
        case "season": return "Season"
        case "seeAll": return "Opens the Upcoming page"
        default:
            if let genres = details?.genres, !genres.isEmpty { return genres.joined(separator: " · ") }
            return "Movie"
        }
    }
}

// MARK: - Row

private struct StageRowView: View {
    let row: StageHomeController.Row
    @ObservedObject var controller: StageHomeController
    let isCurrent: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        let column = controller.column(of: row)
        VStack(alignment: .leading, spacing: 0) {
            Text(row.title)
                .font(StageType.rowHeader)
                .tracking(-0.4)
                .foregroundStyle(isCurrent ? theme.textPrimary : Color.white.opacity(0.62))
                .frame(height: 40, alignment: .leading)
                .padding(.leading, StageMetrics.gutter)
                .padding(.bottom, StageMetrics.rowHeaderHeight - 40)
                .animation(.easeInOut(duration: 0.25), value: isCurrent)

            // The focused card stays at the leading edge; the track slides under it.
            ZStack(alignment: .topLeading) {
                ForEach(window(around: column), id: \.self) { index in
                    card(row.items[index], index: index, column: column)
                        .offset(x: CGFloat(index) * row.kind.pitch)
                        .zIndex(index == column ? 2 : 0)
                }
            }
            .frame(width: StageMetrics.screen.width, alignment: .topLeading)
            .offset(x: StageMetrics.gutter - CGFloat(column) * row.kind.pitch)
        }
    }

    /// Cards near the focus position: one before it (it peeks in at the left
    /// edge) and enough after it to fill the row.
    private func window(around column: Int) -> [Int] {
        let visible = Int((StageMetrics.screen.width / row.kind.pitch).rounded(.up)) + 1
        let lower = max(0, column - 2)
        let upper = min(row.items.count - 1, column + visible)
        return lower <= upper ? Array(lower...upper) : []
    }

    @ViewBuilder
    private func card(_ item: MediaItem, index: Int, column: Int) -> some View {
        let focused = controller.isFocused(row: row, index: index)
        Group {
            switch row.kind {
            case .poster:
                StagePosterCard(item: item, focused: focused, badge: row.badges[item.id])
            case .ranked:
                StageRankedCard(item: item, rank: index + 1, focused: focused)
            case .landscape:
                StageLandscapeCard(item: item, focused: focused)
            case .continueWatching:
                StageLandscapeCard(item: item, focused: focused, showsProgress: StagePreferences.shared.continueWatchingShowsProgress)
            case .wide:
                StageWideCard(item: item, focused: focused, blurNextUp: controller.rowsStore.continueWatchingBlurNextUp)
            case .upcoming:
                let episodes = controller.upcomingEpisodes
                if episodes.indices.contains(index) {
                    StageUpcomingCard(episode: episodes[index], focused: focused)
                } else {
                    StageSeeAllCard(focused: focused)
                }
            }
        }
        .overlay(alignment: .topLeading) {
            // Settings > Home > Cards > Titles Under Posters.
            if row.kind.captionHeight > 0, controller.cardStyle.titleMode == .always || focused {
                StagePosterCaption(item: item, width: StageMetrics.posterSize.width)
                    .offset(x: row.kind == .ranked ? StageHomeController.RowKind.rankWidth : 0, y: StageMetrics.posterSize.height)
                    .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: focused)
        .opacity(index < column ? 0.28 : 1)
        .edgeNudge(controller.nudge, active: focused)
    }
}

/// The live dot from the mockups: a two second pulse.
struct StagePulseDot: View {
    @Environment(\.flixorTheme) private var theme
    @State private var pulsing = false

    var body: some View {
        Circle()
            .fill(theme.accentBright)
            .frame(width: 10, height: 10)
            .overlay(
                Circle()
                    .stroke(theme.accentBright.opacity(pulsing ? 0 : 0.7), lineWidth: 2)
                    .scaleEffect(pulsing ? 3.2 : 1)
            )
            .onAppear {
                withAnimation(.timingCurve(0.15, 0.81, 0.37, 1, duration: 2).repeatForever(autoreverses: false)) {
                    pulsing = true
                }
            }
    }
}
