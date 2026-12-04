//
//  StageDetailsSectionViews.swift
//  FlixorTV
//
//  The Details sections the Apple TV took over from the Mac, at TV scale:
//  the tab bar of the tabbed page style, the collection, Digital Releases,
//  Physical Releases, the Parents Guide and Trakt comments, plus what Select
//  on them opens (an edition, a guide category, a whole comment).
//

import FlixorKit
import SwiftUI

// MARK: - Actions

extension StageDetailsController {
    func openCollectionPart(_ part: TMDBMedia) {
        guard part.id != tmdbNumber else {
            navigator?.showToast("You're on this one")
            return
        }
        let images = "https://image.tmdb.org/t/p/"
        navigator?.openDetails(MediaItem(
            id: "tmdb:movie:\(part.id)", title: part.title ?? part.name ?? "Untitled", type: "movie",
            thumb: part.posterPath.map { "\(images)w500\($0)" }, art: part.backdropPath.map { "\(images)w1280\($0)" },
            year: part.releaseDate.flatMap { Int($0.prefix(4)) }, rating: part.voteAverage, duration: nil, viewOffset: nil,
            summary: part.overview, grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil, parentIndex: nil, index: nil
        ))
    }

    func openEdition(_ edition: MBEditionSummary) {
        navigator?.openEdition(edition)
    }

    func openGuidanceCard(_ index: Int) {
        let cards = extras.guidance.cards
        guard cards.indices.contains(index) else { return }
        switch cards[index] {
        case .certificate(let certificate):
            var paragraphs: [StageReaderSheetController.Paragraph] = []
            if let reason = certificate.reason, !reason.isEmpty { paragraphs.append(.init(text: reason)) }
            paragraphs += certificate.advisories.map { .init(text: $0) }
            present(title: "Rated \(certificate.rating)", subtitle: "Age rating", paragraphs: paragraphs)
        case .commonSense(let guidance):
            var paragraphs: [StageReaderSheetController.Paragraph] = []
            if let summary = guidance.summary, !summary.isEmpty { paragraphs.append(.init(text: summary)) }
            paragraphs += guidance.categories.map { category in
                let value = category.value.map { v in category.scale.map { "\(Int(v)) of \(Int($0))" } ?? "\(Int(v))" } ?? "–"
                return .init(text: "\(category.name): \(value)")
            }
            present(title: guidance.recommendedAge.map { "Age \($0)+" } ?? "Common Sense Media", subtitle: "Common Sense Media", paragraphs: paragraphs)
        case .imdb(let category):
            let store = MyBluraySettingsStore.shared
            guard store.isOn(.guideDescriptions) else {
                navigator?.showToast("Descriptions are off in Settings > MyBluray")
                return
            }
            let reveal = store.isOn(.revealSpoilers)
            let paragraphs = category.descriptions.map { description in
                StageReaderSheetController.Paragraph(text: description.text, isSpoiler: description.isSpoiler == true && !reveal)
            }
            let severity = category.severityLabel ?? category.severity?.capitalized ?? ""
            present(title: category.label ?? category.category, subtitle: severity.isEmpty ? "IMDb parents guide" : "IMDb parents guide · \(severity)",
                    paragraphs: paragraphs.isEmpty ? [.init(text: "IMDb has no descriptions for this.")] : paragraphs)
        }
    }

    func openComment(_ index: Int) {
        switch extras.commentsPhase {
        case .failed:
            extras.retryComments()
        case .loaded:
            guard extras.comments.indices.contains(index) else { return }
            let comment = extras.comments[index]
            let name = comment.user?.name.flatMap { $0.isEmpty ? nil : $0 } ?? comment.user?.username ?? "Trakt user"
            var facts: [String] = []
            if let rating = comment.userRating { facts.append("Rated \(rating)/10") }
            facts.append(comment.likes == 1 ? "1 like" : "\(comment.likes) likes")
            facts.append(comment.replies == 1 ? "1 reply" : "\(comment.replies) replies")
            if comment.review { facts.insert("Review", at: 0) }
            present(title: name, subtitle: facts.joined(separator: " · "),
                    paragraphs: [.init(text: comment.comment, isSpoiler: comment.spoiler)])
        default:
            break
        }
    }

    private func present(title: String, subtitle: String, paragraphs: [StageReaderSheetController.Paragraph]) {
        guard let navigator else { return }
        let sheet = StageReaderSheetController(title: title, subtitle: subtitle, paragraphs: paragraphs) { [weak navigator] in
            navigator?.dismissOverlay()
        }
        navigator.present(navigator.pushed(sheet, view: AnyView(StageReaderSheetView(controller: sheet))))
    }
}

// MARK: - Tab bar (tabbed page style)

struct StageDetailsTabBar: View {
    @ObservedObject var controller: StageDetailsController
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        let keys = controller.availableSectionKeys
        HStack(spacing: 14) {
            ForEach(Array(keys.enumerated()), id: \.element) { index, key in
                let focused = controller.board.isFocused(StageDetailsController.RowID.tabs, index)
                StageChip(title: key.tabLabel, selected: controller.selectedTab == key, focused: focused)
                    .edgeNudge(controller.board.nudge, active: focused)
            }
        }
        .padding(.leading, StageMetrics.gutter)
        .padding(.top, 20)
        .frame(width: StageMetrics.screen.width, alignment: .leading)
    }
}

// MARK: - Collection

struct StageCollectionPartCard: View {
    let part: TMDBMedia
    let isCurrent: Bool
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        let item = MediaItem(
            id: "tmdb:movie:\(part.id)", title: part.title ?? part.name ?? "Untitled", type: "movie",
            thumb: part.posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" }, art: nil,
            year: part.releaseDate.flatMap { Int($0.prefix(4)) }, rating: part.voteAverage, duration: nil, viewOffset: nil,
            summary: nil, grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil, parentIndex: nil, index: nil
        )
        VStack(alignment: .leading, spacing: 0) {
            StagePosterCard(item: item, focused: focused)
                .overlay(alignment: .topLeading) {
                    if isCurrent {
                        Text("Viewing")
                            .font(.stage(17, .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 10)
                            .frame(height: 30)
                            .background(Capsule().fill(theme.accent))
                            .padding(12)
                    }
                }
            // Titles Under Posters: the title and year; otherwise the year alone.
            let mode = CardStyleStore.shared.titleMode
            if mode == .always || (mode == .hover && focused) {
                StagePosterCaption(item: item, width: StageMetrics.posterSize.width)
            } else {
                Text(part.releaseDate.map { String($0.prefix(4)) } ?? "")
                    .font(.stage(19, .medium))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.top, 18)
            }
        }
        .frame(width: StageMetrics.posterSize.width, alignment: .leading)
    }
}

// MARK: - Digital Releases

/// The Mac's DetailsWhereToWatchSection: the digital release's specs, then a
/// line each for Stream, Rent and Buy with a pill per store. Store pages open on
/// a phone or computer, so the card is one focus stop to read, not links.
struct StageWhereToWatchCard: View {
    let content: WhereToWatch
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    private static let width = StageMetrics.screen.width - StageMetrics.gutter * 2
    private static let pillsPerLine = 5

    static func height(_ content: WhereToWatch) -> CGFloat {
        let groups = [content.stream, content.rent, content.buy].filter { !$0.isEmpty }
        let lines = groups.reduce(0) { $0 + Int((Double($1.count) / Double(pillsPerLine)).rounded(.up)) }
        return 40 + (content.specs.isEmpty ? 0 : 70) + CGFloat(lines) * 74 + CGFloat(max(0, groups.count - 1)) * 14
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !content.specs.isEmpty {
                HStack(spacing: 30) {
                    ForEach(content.specs, id: \.self) { spec in
                        HStack(spacing: 8) {
                            Text(spec.title).font(.stage(22, .semibold)).foregroundStyle(theme.textPrimary)
                            if let detail = spec.detail { Text(detail).font(.stage(22)).foregroundStyle(theme.textSecondary) }
                        }
                        .lineLimit(1)
                    }
                }
                .padding(.horizontal, 22)
                .frame(height: 56)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.06)))
            }
            group("Stream", content.stream)
            group("Rent", content.rent)
            group("Buy", content.buy)
        }
        .padding(32)
        .frame(width: Self.width, height: Self.height(content), alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Color.white.opacity(focused ? 0.1 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0.95 : 0.1), lineWidth: focused ? 4 : 1.5))
        .animation(StageMotion.focusSpring, value: focused)
    }

    @ViewBuilder
    private func group(_ label: String, _ stores: [WhereToWatch.Store]) -> some View {
        if !stores.isEmpty {
            HStack(alignment: .top, spacing: 24) {
                Text(label)
                    .font(.stage(23, .semibold))
                    .foregroundStyle(theme.textSecondary)
                    .frame(width: 90, alignment: .leading)
                    .padding(.top, 16)
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(Array(stride(from: 0, to: stores.count, by: Self.pillsPerLine)), id: \.self) { start in
                        HStack(spacing: 14) {
                            ForEach(stores[start..<min(stores.count, start + Self.pillsPerLine)]) { store in
                                pill(store)
                            }
                        }
                    }
                }
            }
        }
    }

    private func pill(_ store: WhereToWatch.Store) -> some View {
        HStack(spacing: 10) {
            if let logo = store.logo {
                CachedAsyncImage(url: logo, contentMode: .fit, showsErrorView: false) { Color.clear }
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            }
            Text(store.name).font(.stage(21, .semibold)).foregroundStyle(theme.textPrimary).lineLimit(1)
            if let price = store.priceText ?? store.price.map(WhereToWatch.money) {
                Text(price).font(.stage(20, .medium)).foregroundStyle(theme.textSecondary).lineLimit(1)
            }
            if let quality = store.quality {
                Text(quality)
                    .font(.stage(15, .bold))
                    .foregroundStyle(theme.textSecondary)
                    .padding(.horizontal, 6)
                    .frame(height: 22)
                    .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
            }
        }
        .padding(.horizontal, 16)
        .frame(height: 60)
        .background(Capsule().fill(Color.white.opacity(0.08)))
    }
}

// MARK: - Physical Releases

struct StageEditionCoverCard: View {
    /// 232 by 290 at Medium, scaled with Settings > Home > Card Poster Size.
    static var size: CGSize { StageCardMetrics.scaled(CGSize(width: 232, height: 290)) }
    let edition: MBEditionSummary
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            CachedAsyncImage(url: edition.fullCoverURL ?? edition.coverURL, contentMode: .fill, showsErrorView: false, maxPixelSize: 720) {
                ZStack {
                    theme.surfaceElevated
                    Image(systemName: "opticaldisc").font(.stage(54)).foregroundStyle(theme.textTertiary)
                }
            }
            .frame(width: Self.size.width, height: Self.size.height)
            .clipped()
            .overlay(alignment: .topLeading) {
                Text(edition.formatName)
                    .font(.stage(16, .heavy))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .frame(height: 26)
                    .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(edition.isUHD ? Color.black.opacity(0.75) : Color(hex: 0x0077B6)))
                    .padding(10)
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .stageCardFocus(focused, scale: StageMotion.focusScalePoster, radius: 14)

            Text(edition.editionName)
                .font(.stage(20, .semibold))
                .foregroundStyle(focused ? theme.textPrimary : Color.white.opacity(0.82))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 20)
            Text([edition.country?.code, edition.releaseDateText].compactMap { $0 }.joined(separator: " · "))
                .font(.stage(17, .medium))
                .foregroundStyle(theme.textTertiary)
                .lineLimit(1)
                .padding(.top, 2)
        }
        .frame(width: Self.size.width, alignment: .leading)
    }
}

// MARK: - Parents Guide

struct StageGuidanceCard: View {
    static let size = CGSize(width: 520, height: 300)
    let card: StageGuidanceContent.Card
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            switch card {
            case .certificate(let certificate):
                caption("AGE RATING")
                Text(certificate.rating).font(.stage(44, .heavy)).foregroundStyle(theme.textPrimary).lineLimit(1)
                if let reason = certificate.reason, !reason.isEmpty {
                    Text(reason).font(.stage(21)).lineSpacing(3).foregroundStyle(theme.textSecondary).lineLimit(4)
                } else {
                    Text(certificate.advisories.joined(separator: " · ")).font(.stage(21)).foregroundStyle(theme.textSecondary).lineLimit(4)
                }
            case .commonSense(let guidance):
                caption("COMMON SENSE MEDIA")
                Text(guidance.recommendedAge.map { "Age \($0)+" } ?? "Age guidance").font(.stage(40, .heavy)).foregroundStyle(theme.textPrimary)
                ForEach(Array(guidance.categories.prefix(4).enumerated()), id: \.offset) { _, category in
                    meter(category.name, value: category.value, scale: category.scale ?? 5)
                }
            case .imdb(let category):
                caption("IMDB PARENTS GUIDE")
                Text(category.label ?? category.category).font(.stage(28, .bold)).foregroundStyle(theme.textPrimary).lineLimit(2)
                if let severity = category.severityLabel ?? category.severity?.capitalized {
                    Text(severity)
                        .font(.stage(19, .bold))
                        .foregroundStyle(severityColor(category.severity))
                        .padding(.horizontal, 12)
                        .frame(height: 32)
                        .background(Capsule().fill(severityColor(category.severity).opacity(0.18)))
                }
                if let votes = category.votes, let total = category.totalVotes, total > 0 {
                    voteBar(votes, total: total)
                    Text("\(total) votes · \(category.descriptions.count) notes").font(.stage(18, .medium)).foregroundStyle(theme.textTertiary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(28)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(focused ? 0.1 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0.95 : 0.1), lineWidth: focused ? 4 : 1.5))
        .scaleEffect(focused ? 1.03 : 1)
        .animation(StageMotion.focusSpring, value: focused)
    }

    private func caption(_ text: String) -> some View {
        Text(text).font(.stage(17, .bold)).tracking(1.2).foregroundStyle(theme.textTertiary)
    }

    private func meter(_ name: String, value: Double?, scale: Double) -> some View {
        HStack(spacing: 12) {
            Text(name).font(.stage(19, .medium)).foregroundStyle(theme.textSecondary).lineLimit(1).frame(width: 220, alignment: .leading)
            GeometryReader { proxy in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.12))
                    Capsule().fill(theme.accent).frame(width: proxy.size.width * CGFloat(min(1, max(0, (value ?? 0) / max(1, scale)))))
                }
            }
            .frame(height: 8)
        }
    }

    private func voteBar(_ votes: MBParentsGuide.Votes, total: Int) -> some View {
        let parts: [(Int, Color)] = [
            (votes.none ?? 0, Color(hex: 0x34C759)), (votes.mild ?? 0, Color(hex: 0xFFD60A)),
            (votes.moderate ?? 0, Color(hex: 0xFF9F0A)), (votes.severe ?? 0, Color(hex: 0xFF453A)),
        ]
        return GeometryReader { proxy in
            HStack(spacing: 2) {
                ForEach(Array(parts.enumerated()), id: \.offset) { _, part in
                    Rectangle().fill(part.1).frame(width: max(0, proxy.size.width * CGFloat(part.0) / CGFloat(total) - 2))
                }
            }
        }
        .frame(height: 10)
        .clipShape(Capsule())
    }

    private func severityColor(_ severity: String?) -> Color {
        switch severity {
        case "none": return Color(hex: 0x34C759)
        case "mild": return Color(hex: 0xFFD60A)
        case "moderate": return Color(hex: 0xFF9F0A)
        case "severe": return Color(hex: 0xFF453A)
        default: return Color.white.opacity(0.7)
        }
    }
}

// MARK: - Comments

struct StageCommentCard: View {
    static let size = CGSize(width: 600, height: 290)
    let comment: TraktComment
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Text(comment.user?.name.flatMap { $0.isEmpty ? nil : $0 } ?? comment.user?.username ?? "Trakt user")
                    .font(.stage(22, .bold)).foregroundStyle(theme.textPrimary).lineLimit(1)
                if comment.review {
                    Text("REVIEW").font(.stage(14, .heavy)).tracking(1).foregroundStyle(theme.accentBright)
                }
                Spacer(minLength: 8)
                if let rating = comment.userRating {
                    HStack(spacing: 4) {
                        Image(systemName: "star.fill").foregroundStyle(theme.warning)
                        Text("\(rating)/10")
                    }
                    .font(.stage(19, .semibold)).foregroundStyle(theme.textSecondary)
                }
            }
            if comment.spoiler {
                Text("Contains spoilers. Select to read.")
                    .font(.stage(21, .medium)).italic()
                    .foregroundStyle(theme.textTertiary)
            } else {
                Text(comment.comment)
                    .font(.stage(21)).lineSpacing(3)
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(5)
            }
            Spacer(minLength: 0)
            HStack(spacing: 20) {
                Label("\(comment.likes)", systemImage: "hand.thumbsup")
                Label("\(comment.replies)", systemImage: "bubble.left")
            }
            .font(.stage(18, .medium))
            .foregroundStyle(theme.textTertiary)
        }
        .padding(28)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(focused ? 0.1 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0.95 : 0.1), lineWidth: focused ? 4 : 1.5))
        .scaleEffect(focused ? 1.03 : 1)
        .animation(StageMotion.focusSpring, value: focused)
    }
}

/// Loading, nothing yet, or failed (Select tries again).
struct StageCommentStateCard: View {
    let phase: StageDetailsExtras.Phase
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        HStack(spacing: 18) {
            switch phase {
            case .loading:
                ProgressView()
                Text("Loading comments from Trakt…")
            case .failed(let message):
                Image(systemName: "exclamationmark.triangle")
                Text("\(message). Select to try again.")
            default:
                Image(systemName: "text.bubble")
                Text("No comments yet")
            }
        }
        .font(.stage(23, .medium))
        .foregroundStyle(theme.textSecondary)
        .padding(.horizontal, 32)
        .frame(width: StageCommentCard.size.width, height: 120, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(focused ? 0.1 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0.95 : 0.1), lineWidth: focused ? 4 : 1.5))
        .animation(StageMotion.focusSpring, value: focused)
    }
}

// MARK: - Reader sheet

/// Long text over the page (a parents-guide category, a whole comment): Up and
/// Down scroll by paragraph, Select reveals spoilers, Back closes.
@MainActor
final class StageReaderSheetController: ObservableObject, StageScreen, StageDescribing {
    struct Paragraph: Identifiable {
        let id = UUID()
        let text: String
        var isSpoiler = false
    }

    let title: String
    let subtitle: String
    let paragraphs: [Paragraph]
    @Published private(set) var index = 0
    @Published private(set) var revealed = false
    @Published private(set) var nudge: EdgeNudge?
    private let onClose: () -> Void
    private var nudgeToken = 0

    init(title: String, subtitle: String, paragraphs: [Paragraph], onClose: @escaping () -> Void) {
        self.title = title
        self.subtitle = subtitle
        self.paragraphs = paragraphs
        self.onClose = onClose
    }

    var hasSpoilers: Bool { paragraphs.contains(where: \.isSpoiler) }
    var focusPlace: String { "reader.\(index)\(revealed ? ".revealed" : "")" }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        let next = index + (direction.isHorizontal ? 0 : direction.step)
        guard !direction.isHorizontal, paragraphs.indices.contains(next) else {
            nudgeToken += 1
            nudge = EdgeNudge(direction: direction, token: nudgeToken)
            return .edge
        }
        withAnimation(StageMotion.rowTravel) { index = next }
        return .handled
    }

    func select() {
        guard hasSpoilers else { return }
        withAnimation(StageMotion.swap) { revealed.toggle() }
    }

    func back() -> Bool {
        onClose()
        return true
    }
}

struct StageReaderSheetView: View {
    @ObservedObject var controller: StageReaderSheetController
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.55)
            VStack(alignment: .leading, spacing: 0) {
                Text(controller.title).font(.stage(38, .bold)).foregroundStyle(theme.textPrimary).lineLimit(2)
                Text(controller.subtitle).font(.stage(21, .medium)).foregroundStyle(theme.textTertiary).lineLimit(2).padding(.top, 8)
                if controller.hasSpoilers {
                    Text(controller.revealed ? "Select hides spoilers again" : "Select shows spoilers")
                        .font(.stage(19, .semibold)).foregroundStyle(theme.accentBright).padding(.top, 12)
                }
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 22) {
                            ForEach(Array(controller.paragraphs.enumerated()), id: \.element.id) { index, paragraph in
                                let hidden = paragraph.isSpoiler && !controller.revealed
                                Text(hidden ? "Spoiler" : paragraph.text)
                                    .font(.stage(24))
                                    .lineSpacing(6)
                                    .foregroundStyle(index == controller.index ? theme.textPrimary : theme.textSecondary)
                                    .italic(hidden)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .padding(.leading, 18)
                                    .overlay(alignment: .leading) {
                                        Capsule().fill(Color.white.opacity(index == controller.index ? 0.9 : 0)).frame(width: 4)
                                    }
                                    .edgeNudge(controller.nudge, active: index == controller.index)
                                    .id(index)
                            }
                        }
                        .padding(.vertical, 30)
                        // Room for the focus bar's sideways nudge inside the scroll view's clip.
                        .padding(.horizontal, 16)
                    }
                    .padding(.horizontal, -16)
                    .onChange(of: controller.index) { _, new in
                        withAnimation(StageMotion.rowTravel) { proxy.scrollTo(new, anchor: .center) }
                    }
                }
            }
            .padding(.horizontal, 56)
            .padding(.top, 80)
            .frame(width: 860, height: StageMetrics.screen.height, alignment: .topLeading)
            .background(.ultraThinMaterial)
            .background(theme.surface.opacity(0.7))
            .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1) }
            .transition(.move(edge: .trailing))
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
    }
}
