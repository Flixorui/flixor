//
//  StageComponents.swift
//  FlixorTV
//
//  Shared pieces of the new UI: the single focus treatment, cards, buttons and
//  the crossfading image used for backdrops.
//

import FlixorKit
import SwiftUI

// MARK: - Focus treatment

/// The one focus treatment for cards: spring scale, white edge (the Mac hover
/// stroke) and a deeper shadow. Reduce Motion keeps the edge and drops the scale.
struct StageCardFocus: ViewModifier {
    let focused: Bool
    let scale: CGFloat
    let radius: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject private var preferences = StagePreferences.shared

    func body(content: Content) -> some View {
        content
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(focused ? 0.95 : 0.14), lineWidth: focused ? 4 : 1.5)
            )
            .scaleEffect(focused && !reduceMotion && preferences.focusScaleEnabled ? scale : 1)
            .shadow(color: .black.opacity(focused ? 0.62 : 0), radius: focused ? 28 : 0, x: 0, y: focused ? 22 : 0)
            .animation(StageMotion.focusSpring, value: focused)
    }
}

extension View {
    func stageCardFocus(_ focused: Bool, scale: CGFloat, radius: CGFloat) -> some View {
        modifier(StageCardFocus(focused: focused, scale: scale, radius: radius))
    }

    /// Clips like `.clipped()`, but to the bounds grown by `x` and `y`, so a
    /// focused row or card that scales, nudges or casts its outline past its
    /// resting bounds is not cut off. The layout does not change. On the edges
    /// in `fade` the room fades out, for content scrolled past that edge.
    func stageClip(x: CGFloat = 0, y: CGFloat = 0, fade: Edge.Set = []) -> some View {
        padding(.horizontal, x)
            .padding(.vertical, y)
            .mask(StageRoomMask(x: x, y: y, fade: fade))
            .padding(.horizontal, -x)
            .padding(.vertical, -y)
    }
}

/// Opaque in the middle; the `x`/`y` room on each side is opaque, or a fade
/// on the edges in `fade`.
private struct StageRoomMask: View {
    let x: CGFloat
    let y: CGFloat
    let fade: Edge.Set

    var body: some View {
        VStack(spacing: 0) {
            ramp(fade.contains(.top), from: .top, to: .bottom).frame(height: y)
            Color.black
            ramp(fade.contains(.bottom), from: .bottom, to: .top).frame(height: y)
        }
        .mask(
            HStack(spacing: 0) {
                ramp(fade.contains(.leading), from: .leading, to: .trailing).frame(width: x)
                Color.black
                ramp(fade.contains(.trailing), from: .trailing, to: .leading).frame(width: x)
            }
        )
    }

    @ViewBuilder private func ramp(_ fades: Bool, from: UnitPoint, to: UnitPoint) -> some View {
        if fades {
            LinearGradient(colors: [.clear, .black], startPoint: from, endPoint: to)
        } else {
            Color.black
        }
    }
}

// MARK: - Images

/// Loads through the app's image cache and crossfades from the previous image,
/// so the backdrop never drops to black between titles.
struct StageCrossfadeImage: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var animation: Animation = StageMotion.stageFade

    @State private var front: UIImage?
    @State private var back: UIImage?
    @State private var frontOpacity: Double = 1
    @State private var shownURL: URL?

    var body: some View {
        ZStack {
            if let back { image(back) }
            if let front { image(front).opacity(frontOpacity) }
        }
        .task(id: url) { await load() }
    }

    private func image(_ uiImage: UIImage) -> some View {
        Image(uiImage: uiImage)
            .resizable()
            .aspectRatio(contentMode: contentMode)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
    }

    private func load() async {
        guard let url else { return }
        guard url != shownURL else { return }
        guard let loaded = await StageImageLoader.image(for: url) else { return }
        if Task.isCancelled { return }
        back = front
        front = loaded
        shownURL = url
        frontOpacity = back == nil ? 1 : 0
        withAnimation(animation) { frontOpacity = 1 }
    }
}

enum StageImageLoader {
    static func image(for url: URL) async -> UIImage? {
        if let cached = await Task.detached(priority: .userInitiated, operation: { ImageCache.shared.get(url: url) }).value {
            return cached
        }
        guard let data = try? await ImageRequestCoordinator.shared.data(for: url) else { return nil }
        let image = await Task.detached(priority: .userInitiated) { ImageDecoding.image(from: data) }.value
        if let image {
            ImageCache.shared.set(image: image, url: url, rawData: data)
        }
        return image
    }

    /// Warms the cache for images about to come on screen.
    static func prefetch(_ urls: [URL?]) {
        for case let url? in urls {
            Task.detached(priority: .utility) { _ = await image(for: url) }
        }
    }
}

// MARK: - Artwork URLs

@MainActor
enum StageArt {
    static func poster(_ item: MediaItem) -> URL? {
        if item.type == "episode", let show = item.grandparentThumb {
            if show.hasPrefix("http") { return URL(string: show) }
            return ImageService.shared.plexImageURL(path: show, width: 480, height: 720)
        }
        return ImageService.shared.thumbURL(for: item, width: 480, height: 720)
    }

    static func landscape(_ item: MediaItem) -> URL? {
        ImageService.shared.continueWatchingURL(for: item, width: 840, height: 472)
    }

    static func backdrop(_ item: MediaItem) -> URL? {
        if item.type == "episode", let show = item.grandparentArt {
            if show.hasPrefix("http") { return URL(string: show) }
            return ImageService.shared.plexImageURL(path: show, width: 1920, height: 1080)
        }
        if let art = item.art, art.hasPrefix("http") {
            // TMDB originals are several megabytes; 1280 wide is plenty behind the scrims.
            return URL(string: art.replacingOccurrences(of: "/original/", with: "/w1280/"))
        }
        return ImageService.shared.artURL(for: item, width: 1920, height: 1080)
    }

    static func ambient(_ item: MediaItem) -> URL? {
        if let art = item.art, art.hasPrefix("http") {
            // TMDB backdrops: ask for a small rendition for the blurred wash.
            return URL(string: art.replacingOccurrences(of: "/w1280/", with: "/w300/").replacingOccurrences(of: "/original/", with: "/w300/"))
        }
        let path = item.type == "episode" ? (item.grandparentArt ?? item.art) : item.art
        return ImageService.shared.plexImageURL(path: path, width: 320, height: 180)
    }

    static func logo(_ item: MediaItem) -> URL? {
        item.logo.flatMap(URL.init(string:))
    }
}

// MARK: - Cards

struct StagePosterCard: View {
    let item: MediaItem
    let focused: Bool
    /// A short label over the bottom of the poster (a release date).
    var badge: String?
    @Environment(\.flixorTheme) private var theme
    @ObservedObject private var style = CardStyleStore.shared

    var body: some View {
        CachedAsyncImage(url: StageArt.poster(item), contentMode: .fill, showsErrorView: false) {
            StageArtPlaceholder(title: item.grandparentTitle ?? item.title)
        }
        .frame(width: StageMetrics.posterSize.width, height: StageMetrics.posterSize.height)
        .background(theme.surfaceElevated)
        .overlay(alignment: .bottomLeading) {
            if let badge {
                // Up to two lines, so a longer label (an AI mood pick's reason) is not cut.
                Text(badge)
                    .font(.stage(18, .bold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .frame(minHeight: 34)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(theme.accent))
                    .padding(12)
            }
        }
        .overlay(alignment: .topTrailing) {
            if style.showRatingBadges, let rating = item.rating, rating > 0 {
                StageRatingBadge(rating: rating)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: StageMetrics.posterRadius, style: .continuous))
        .stageCardFocus(focused, scale: StageMotion.focusScalePoster, radius: StageMetrics.posterRadius)
    }
}

/// A Top 10 card: the place in the chart as a large outlined numeral, tucked
/// behind the poster's leading edge.
struct StageRankedCard: View {
    let item: MediaItem
    let rank: Int
    let focused: Bool

    private var rankWidth: CGFloat { StageHomeController.RowKind.rankWidth }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            Text("\(rank)")
                .font(.system(size: rank >= 10 ? 210 : 260, weight: .black, design: .rounded))
                .tracking(rank >= 10 ? -22 : 0)
                .foregroundStyle(Color.white.opacity(focused ? 0.34 : 0.16))
                .overlay(
                    Text("\(rank)")
                        .font(.system(size: rank >= 10 ? 210 : 260, weight: .black, design: .rounded))
                        .tracking(rank >= 10 ? -22 : 0)
                        .foregroundStyle(.clear)
                )
                .fixedSize()
                .frame(width: rankWidth + 70, height: StageMetrics.posterSize.height, alignment: .bottomLeading)
                .offset(x: rank >= 10 ? -14 : 4, y: 40)
                .animation(.easeInOut(duration: 0.2), value: focused)

            StagePosterCard(item: item, focused: focused)
                .offset(x: rankWidth)
        }
        .frame(width: StageMetrics.posterSize.width + rankWidth, height: StageMetrics.posterSize.height, alignment: .bottomLeading)
    }
}

struct StageLandscapeCard: View {
    let item: MediaItem
    let focused: Bool
    /// Continue Watching: the Mac's info bar along the bottom (play, progress,
    /// episode and runtime).
    var showsProgress = false
    @Environment(\.flixorTheme) private var theme
    @ObservedObject private var style = CardStyleStore.shared
    @State private var resolved: URL?

    /// The looked-up TMDB backdrop (English, with the title on it, first),
    /// else the item's own artwork.
    private var imageURL: URL? {
        StageArtworkLookup.cachedURL(for: item) ?? resolved ?? StageArt.landscape(item)
    }

    /// The looked-up backdrop carries the title. A textless one (TMDB has
    /// nothing else) or the item's own artwork gets the logo or title on top.
    private var hasTitledArt: Bool {
        (resolved != nil || StageArtworkLookup.cachedURL(for: item) != nil) && !StageArtworkLookup.isTextless(item)
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            CachedAsyncImage(url: imageURL, contentMode: .fill, showsErrorView: false) {
                StageArtPlaceholder(title: item.grandparentTitle ?? item.title)
            }
            .frame(width: StageMetrics.landscapeSize.width, height: StageMetrics.landscapeSize.height)
            .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.4), .black.opacity(0.7)], startPoint: .center, endPoint: .bottom)

            if !showsProgress, style.showRatingBadges, let rating = item.rating, rating > 0 {
                StageRatingBadge(rating: rating).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
            }

            if showsProgress {
                infoBar
            } else if !hasTitledArt {
                // No artwork with the title on it: add the logo, or the title.
                if let logo = StageArt.logo(item) {
                    CachedAsyncImage(url: logo, contentMode: .fit, showsErrorView: false) { Color.clear }
                        .frame(width: 210, height: 76, alignment: .bottomLeading)
                        .padding(20)
                } else {
                    Text(item.grandparentTitle ?? item.title)
                        .font(.stage(26, .bold))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .padding(20)
                }
            }
        }
        .frame(width: StageMetrics.landscapeSize.width, height: StageMetrics.landscapeSize.height)
        .background(theme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: StageMetrics.landscapeRadius, style: .continuous))
        .stageCardFocus(focused, scale: StageMotion.focusScaleLandscape, radius: StageMetrics.landscapeRadius)
        .task(id: item.id) {
            // A card reused for another title (rows keyed by position) drops the last one's art.
            resolved = nil
            guard StageArtworkLookup.cachedURL(for: item) == nil else { return }
            let url = await StageArtworkLookup.resolve(for: item)
            if !Task.isCancelled, let url { resolved = url }
        }
    }

    /// Play icon, progress, then "S7, E8 · 40m" (or the runtime for a movie).
    private var infoBar: some View {
        HStack(spacing: 16) {
            Image(systemName: "play.fill").font(.stage(18, .semibold))
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.3)).frame(width: 88, height: 8)
                Capsule().fill(Color.white).frame(width: 88 * progress, height: 8)
            }
            Text(infoText).font(.stage(22, .medium)).lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(Rectangle().fill(.ultraThinMaterial).opacity(0.3))
        .frame(width: StageMetrics.landscapeSize.width)
    }

    private var progress: CGFloat {
        guard let offset = item.viewOffset, let duration = item.duration, duration > 0 else { return 0 }
        return min(1, max(0, CGFloat(offset) / CGFloat(duration)))
    }

    private var infoText: String {
        var parts: [String] = []
        if item.type == "episode", let season = item.parentIndex, let episode = item.index {
            parts.append("S\(season), E\(episode)")
        }
        if let duration = item.duration, duration > 0 {
            let minutes = duration / 60_000
            if item.type == "episode" || minutes < 60 {
                parts.append("\(minutes)m")
            } else {
                parts.append(minutes % 60 == 0 ? "\(minutes / 60)h" : "\(minutes / 60)h \(minutes % 60)m")
            }
        }
        return parts.joined(separator: " · ")
    }
}

/// The Mac's Wide Continue Watching card: the episode's own still with the
/// episode, show, episode title, progress and time left over it. Stills of
/// episodes not started yet can be blurred (Blur Next-Up Thumbnails).
struct StageWideCard: View {
    let item: MediaItem
    let focused: Bool
    var blurNextUp = false
    @Environment(\.flixorTheme) private var theme
    @ObservedObject private var style = CardStyleStore.shared

    private var stillURL: URL? {
        if item.type == "episode", let thumb = item.thumb {
            if thumb.hasPrefix("http") { return URL(string: thumb) }
            return ImageService.shared.plexImageURL(path: thumb, width: 840, height: 472)
        }
        return StageArt.landscape(item)
    }

    private var label: String? {
        guard item.type == "episode", let season = item.parentIndex, let episode = item.index else { return nil }
        return "S\(season) · E\(episode)"
    }

    private var timeText: String {
        let duration = item.duration ?? 0
        let offset = item.viewOffset ?? 0
        if item.isUpNextEpisode {
            return duration > 0 ? "Up next · \(Self.minutes(duration))" : "Up next"
        }
        guard duration > 0 else { return "" }
        return "\(Self.minutes(max(0, duration - offset))) left"
    }

    private static func minutes(_ ms: Int) -> String {
        let minutes = ms / 60_000
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    private var progress: CGFloat {
        guard let offset = item.viewOffset, let duration = item.duration, duration > 0 else { return 0 }
        return min(1, max(0, CGFloat(offset) / CGFloat(duration)))
    }

    var body: some View {
        let size = StageMetrics.landscapeSize
        let radius = StageMetrics.landscapeRadius
        ZStack(alignment: .bottomLeading) {
            CachedAsyncImage(url: stillURL, contentMode: .fill, showsErrorView: false) {
                StageArtPlaceholder(title: item.grandparentTitle ?? item.title)
            }
            .frame(width: size.width, height: size.height)
            .blur(radius: blurNextUp && item.isUpNextEpisode ? 24 : 0)
            .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.55), .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 3) {
                if let label {
                    Text(label).font(.stage(17, .bold)).foregroundStyle(Color.white.opacity(0.85))
                }
                Text(item.grandparentTitle ?? item.title).font(.stage(23, .bold)).foregroundStyle(.white).lineLimit(1)
                if item.type == "episode" {
                    Text(item.title).font(.stage(19, .medium)).foregroundStyle(Color.white.opacity(0.75)).lineLimit(1)
                }
                HStack(spacing: 10) {
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.3))
                        Capsule().fill(theme.accent).frame(width: max(0, (size.width - 160) * progress))
                    }
                    .frame(width: size.width - 160, height: 6)
                    Text(timeText).font(.stage(17, .semibold)).foregroundStyle(Color.white.opacity(0.85)).lineLimit(1).fixedSize()
                }
                .padding(.top, 4)
            }
            .padding(18)
        }
        .frame(width: size.width, height: size.height)
        .background(theme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
        .stageCardFocus(focused, scale: StageMotion.focusScaleLandscape, radius: radius)
    }
}

/// Quiet tile shown while artwork loads or when a title has none.
struct StageArtPlaceholder: View {
    let title: String
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        ZStack {
            LinearGradient(colors: [theme.surfaceElevated, theme.surface], startPoint: .topLeading, endPoint: .bottomTrailing)
            Text(title)
                .font(.stage(22, .semibold))
                .foregroundStyle(theme.textTertiary)
                .multilineTextAlignment(.center)
                .lineLimit(3)
                .padding(16)
        }
    }
}

// MARK: - Buttons

/// Primary and secondary action buttons (hero, Details). White when focused,
/// the Mac's white Play button at TV scale.
struct StagePillButton: View {
    let title: String
    let systemImage: String
    let focused: Bool
    var prominent = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: systemImage).font(.stage(26, .semibold))
            Text(title).font(StageType.button)
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
        .padding(.horizontal, 40)
        .frame(height: 78)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(focused ? Color.white : Color.white.opacity(prominent ? 0.3 : 0.2))
        )
        .scaleEffect(focused && !reduceMotion ? StageMotion.focusScaleControl : 1)
        .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 24, x: 0, y: 18)
        .animation(StageMotion.focusSpring, value: focused)
    }
}
