//
//  StageCardStyle.swift
//  FlixorTV
//
//  The Mac's card settings (Settings > Home > Cards) on the Apple TV: poster
//  size, corner style, titles under posters and rating badges. Stored under the
//  Mac's profile-scoped keys (UserDefaults+Cards.swift, plus `posterSize`), and
//  applied to every card through StageMetrics and the shared card views.
//

import Combine
import FlixorKit
import SwiftUI

/// The tvOS counterpart of the Mac's `CardStyleStore` (same API for the parts
/// that exist on a TV). The Mac's hover preview has no TV counterpart: the
/// stage behind Home already previews the focused title.
@MainActor
final class CardStyleStore: ObservableObject {
    static let shared = CardStyleStore()

    private static let posterSizeKey = "posterSize"
    private let defaults = UserDefaults.standard
    private var profileObserver: AnyCancellable?
    private var isLoading = false

    /// "Card Poster Size" (the Mac keeps it in ProfileSettings.posterSize).
    @Published var posterSize: CardPosterSize {
        didSet {
            StageCardMetrics.posterSize = posterSize
            if !isLoading, posterSize != oldValue { defaults.set(posterSize.rawValue, forKey: defaults.profileKey(Self.posterSizeKey)) }
        }
    }

    @Published var cornerStyle: CardCornerStyle {
        didSet {
            StageCardMetrics.cornerStyle = cornerStyle
            if !isLoading, cornerStyle != oldValue { defaults.cardCornerStyle = cornerStyle }
        }
    }

    @Published var titleMode: CardTitleMode {
        didSet {
            StageCardMetrics.titleMode = titleMode
            if !isLoading, titleMode != oldValue { defaults.cardTitleMode = titleMode }
        }
    }

    @Published var showRatingBadges: Bool {
        didSet { if !isLoading, showRatingBadges != oldValue { defaults.cardShowRatingBadges = showRatingBadges } }
    }

    private init() {
        posterSize = CardPosterSize(stored: defaults.string(forKey: defaults.profileKey(Self.posterSizeKey)) ?? "")
        cornerStyle = defaults.cardCornerStyle
        titleMode = defaults.cardTitleMode
        showRatingBadges = defaults.cardShowRatingBadges
        StageCardMetrics.posterSize = posterSize
        StageCardMetrics.cornerStyle = cornerStyle
        StageCardMetrics.titleMode = titleMode

        profileObserver = ProfileSettings.shared.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor [weak self] in self?.reload() } }
    }

    /// Re-reads the values for the current profile; publishes only what changed.
    func reload() {
        isLoading = true
        defer { isLoading = false }
        let size = CardPosterSize(stored: defaults.string(forKey: defaults.profileKey(Self.posterSizeKey)) ?? "")
        if size != posterSize { posterSize = size }
        let corner = defaults.cardCornerStyle
        if corner != cornerStyle { cornerStyle = corner }
        let titles = defaults.cardTitleMode
        if titles != titleMode { titleMode = titles }
        let badges = defaults.cardShowRatingBadges
        if badges != showRatingBadges { showRatingBadges = badges }
    }

    func resetToDefaults() {
        posterSize = .medium
        cornerStyle = .default
        titleMode = .default
        showRatingBadges = false
    }
}

/// Plain copies of the card settings for code that is not on the main actor
/// (StageMetrics is read from everywhere). CardStyleStore keeps them current.
enum StageCardMetrics {
    static var posterSize: CardPosterSize = .medium
    static var cornerStyle: CardCornerStyle = .rounded
    static var titleMode: CardTitleMode = .default

    /// Rows leave room for a title under their posters ("On Hover" is "On
    /// Focus" on a TV: only the focused poster shows it).
    static var showsPosterTitles: Bool { titleMode != .never }

    /// Size against the design size (Medium), as the Mac scales its rows.
    static var scale: CGFloat { posterSize.baseWidth / CardPosterSize.medium.baseWidth }

    static func scaled(_ size: CGSize) -> CGSize {
        CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
    }

    /// The Mac's radii (DS.Radius) at TV scale: 12 → 20 for posters, 14 → 22 for landscape cards.
    static var posterRadius: CGFloat {
        switch cornerStyle {
        case .sharp: return 4
        case .rounded: return 20
        case .extraRounded: return 36
        }
    }

    static var landscapeRadius: CGFloat {
        switch cornerStyle {
        case .sharp: return 4
        case .rounded: return 22
        case .extraRounded: return 38
        }
    }
}

// MARK: - Rating badge

/// The Mac's rating badge (Cards > Rating Badges) at TV scale.
struct StageRatingBadge: View {
    let rating: Double

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "star.fill").font(.stage(15, .bold)).foregroundStyle(Color(hex: 0xF5C518))
            Text(String(format: "%.1f", rating)).font(.stage(17, .bold)).monospacedDigit()
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 10)
        .frame(height: 30)
        .background(Capsule().fill(Color.black.opacity(0.62)))
        .padding(10)
    }
}

// MARK: - Title under a poster

/// Title and year under a poster in a row (Cards > Titles Under Posters).
struct StagePosterCaption: View {
    let item: MediaItem
    let width: CGFloat
    @Environment(\.flixorTheme) private var theme

    nonisolated static let height: CGFloat = 96

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            // Two lines, so a long title is not cut short under a small poster.
            Text(item.grandparentTitle ?? item.title)
                .font(.stage(21, .semibold)).foregroundStyle(theme.textPrimary).lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            if let year = item.year {
                Text(String(year)).font(.stage(18, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
            }
        }
        .frame(width: width, alignment: .leading)
        .padding(.top, 22)
    }
}
