//
//  StageHomeUpcoming.swift
//  FlixorTV
//
//  Home's "Upcoming" row, after the Mac's UpcomingHomeRow: new and upcoming
//  episodes of your shows (UpcomingEpisodesStore), right after Continue
//  Watching, shown once there are some. A card opens the show; the last card,
//  "See All", opens the Upcoming page (the Mac's "See all" link).
//

import FlixorKit
import SwiftUI

/// Stable id of the Upcoming row (Views/Upcoming/UpcomingViews.swift on the Mac).
let homeUpcomingRowId = "upcoming-episodes"

extension StageHomeController {
    /// The id of the "See All" card at the end of the Upcoming row.
    static let upcomingSeeAllID = "upcoming:see-all"

    /// The episodes behind the Upcoming row's cards, in card order.
    var upcomingEpisodes: [UpcomingEpisode] { Array(UpcomingEpisodesStore.shared.episodes.prefix(20)) }

    /// The row, or nil while there is nothing upcoming.
    func upcomingRow() -> Row? {
        let episodes = upcomingEpisodes
        guard !episodes.isEmpty else { return nil }
        let seeAll = MediaItem(id: Self.upcomingSeeAllID, title: "See All", type: "seeAll", thumb: nil, art: nil,
                               year: nil, rating: nil, duration: nil, viewOffset: nil, summary: "Everything new and upcoming from your shows.",
                               grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil, parentIndex: nil, index: nil)
        return Row(id: homeUpcomingRowId, title: "Upcoming", kind: .upcoming, items: episodes.map(\.showItem) + [seeAll])
    }

    /// Select on the Upcoming row; true when it handled it.
    func selectUpcoming(_ item: MediaItem) -> Bool {
        guard currentRow?.id == homeUpcomingRowId else { return false }
        if item.id == Self.upcomingSeeAllID {
            navigator?.openUpcoming()
        } else {
            navigator?.openDetails(item)
        }
        return true
    }
}

// MARK: - Cards

/// One upcoming episode: the show's backdrop with the Mac's chip ("New · S3 E6",
/// "Tomorrow · 9:00 PM", "Premiere · Friday") and the episode under the show.
struct StageUpcomingCard: View {
    let episode: UpcomingEpisode
    let focused: Bool
    @Environment(\.flixorTheme) private var theme
    @ObservedObject private var style = CardStyleStore.shared

    var body: some View {
        let size = StageMetrics.landscapeSize
        let radius = StageMetrics.landscapeRadius
        ZStack(alignment: .bottomLeading) {
            CachedAsyncImage(url: episode.backdropURL.flatMap(URL.init(string:)), contentMode: .fill, showsErrorView: false) {
                StageArtPlaceholder(title: episode.showTitle)
            }
            .frame(width: size.width, height: size.height)
            .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 3) {
                Text(episode.showTitle).font(.stage(23, .bold)).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
                Text(UpcomingLabels.episodeLine(episode)).font(.stage(19, .medium)).foregroundStyle(Color.white.opacity(0.78)).lineLimit(1)
            }
            .padding(18)
        }
        .overlay(alignment: .topLeading) {
            Text(UpcomingLabels.chip(for: episode))
                .font(.stage(17, .bold))
                .foregroundStyle(.white)
                .lineLimit(1)
                .padding(.horizontal, 12)
                .frame(height: 32)
                .background(Capsule().fill(episode.isNewUnwatched ? theme.accent : Color.black.opacity(0.6)))
                .padding(14)
        }
        .frame(width: size.width, height: size.height)
        .background(theme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .stageCardFocus(focused, scale: StageMotion.focusScaleLandscape, radius: radius)
    }
}

/// The last card of the Upcoming row: opens the Upcoming page.
struct StageSeeAllCard: View {
    let focused: Bool
    @Environment(\.flixorTheme) private var theme
    @ObservedObject private var style = CardStyleStore.shared

    var body: some View {
        let size = StageMetrics.landscapeSize
        let radius = StageMetrics.landscapeRadius
        VStack(spacing: 14) {
            Image(systemName: "calendar").font(.stage(44, .semibold))
            Text("See All").font(.stage(28, .bold))
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textPrimary)
        .frame(width: size.width, height: size.height)
        .background(RoundedRectangle(cornerRadius: radius, style: .continuous).fill(focused ? Color.white : Color.white.opacity(0.08)))
        .stageCardFocus(focused, scale: StageMotion.focusScaleLandscape, radius: radius)
    }
}
