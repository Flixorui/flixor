//
//  StageLiveTVSupport.swift
//  FlixorTV
//
//  Personal build only (FLIXOR_LIVE_TV). What Live TV on the Apple TV shares
//  between its screens: the lineup file that ships in the app, artwork from the
//  xtream-web server, and the Mac's small pieces (logo tile, LIVE badge,
//  progress line, time formatting) at TV scale.
//
//  The services underneath (LiveTVStore, the lineup builder, the Xtream and
//  guide clients) are the Mac's own files, compiled in from Stage/Shared/LiveTV.
//

import SwiftUI

/// Whether this build has Live TV at all, for code outside the flag.
enum StageLiveTVAvailability {
    #if FLIXOR_LIVE_TV
    static let isCompiledIn = true
    #else
    static let isCompiledIn = false
    #endif
}

#if FLIXOR_LIVE_TV
import UIKit

enum StageLiveTVBootstrap {
    /// The Mac reads the curated lineup from Application Support, where the
    /// xtream-web export writes it. An Apple TV has no such export, so the
    /// personal build carries the file and puts it where the shared store looks.
    /// Runs before the store is first used; a newer bundled file replaces an
    /// older copy.
    static func installBundledLineup() {
        guard let bundled = Bundle.main.url(forResource: "curated-lineup", withExtension: "json"),
              let data = try? Data(contentsOf: bundled) else { return }
        let destination = LiveTVStore.rulesURL
        if let existing = try? Data(contentsOf: destination), existing == data { return }
        do {
            try FileManager.default.createDirectory(at: LiveTVStore.supportDirectory, withIntermediateDirectories: true)
            try data.write(to: destination, options: [.atomic])
        } catch {
            AppLogger.shared.error("[LiveTV] Could not install the bundled lineup: \(error.localizedDescription)")
        }
    }
}

// MARK: - Artwork

/// Channel logos and airing-program artwork from the xtream-web server
/// (`/logos/…`, `/api/image/{id}`, `/api/thumbnail/{id}`), which need its
/// session cookie. The Mac's LiveTVArtwork with UIImage in place of NSImage.
@MainActor
final class LiveTVArtwork {
    static let shared = LiveTVArtwork()

    private let cache = NSCache<NSString, UIImage>()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private var misses: [String: Date] = [:]
    private var signingIn: Task<String?, Never>?
    private let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    /// An Apple TV has far less memory than a Mac: artwork is kept at the size
    /// it is drawn, and the cache is bounded by bytes as well as by count.
    private static let maxPixelWidth: CGFloat = 720

    private init() {
        cache.countLimit = 300
        cache.totalCostLimit = 96 * 1024 * 1024
    }

    private static func fitted(_ image: UIImage) -> UIImage {
        let width = image.size.width * image.scale
        guard width > maxPixelWidth, image.size.width > 0 else { return image }
        let ratio = maxPixelWidth / width
        let target = CGSize(width: image.size.width * image.scale * ratio, height: image.size.height * image.scale * ratio)
        return image.preparingThumbnail(of: target) ?? image
    }

    private static func cost(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 1 }
        return cg.bytesPerRow * cg.height
    }

    func cached(_ path: String) -> UIImage? { cache.object(forKey: path as NSString) }

    /// `/api/thumbnail/{id}` for the airing program; refreshes every five minutes.
    static func thumbnailPath(channelId: String, title: String?) -> String {
        let bucket = Int(Date().timeIntervalSince1970 / 300)
        let t = (title ?? "").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        return "/api/thumbnail/\(channelId)?title=\(t)&v=\(bucket)"
    }

    func load(_ path: String) async -> UIImage? {
        if let image = cached(path) { return image }
        if let miss = misses[path], Date().timeIntervalSince(miss) < 120 { return nil }
        if let task = inFlight[path] { return await task.value }
        guard let server = LiveTVStore.shared.guideServer, server.isComplete, let origin = server.origin,
              let url = URL(string: path, relativeTo: origin) else { return nil }
        let task = Task<UIImage?, Never> { [weak self] in
            guard let self else { return nil }
            for attempt in 0..<2 {
                guard let cookie = await self.cookie(forceNew: attempt > 0) else { return nil }
                var request = URLRequest(url: url)
                request.setValue("__Host-tuned-session=\(cookie)", forHTTPHeaderField: "Cookie")
                guard let (data, response) = try? await self.session.data(for: request),
                      let http = response as? HTTPURLResponse else { return nil }
                if http.statusCode == 401 { continue }
                // xtream-web's "no artwork" answer is a light SVG card; the dark tile looks better.
                let type = http.value(forHTTPHeaderField: "Content-Type") ?? ""
                guard http.statusCode == 200, type.hasPrefix("image/"), !type.contains("svg"),
                      let image = UIImage(data: data) else { return nil }
                return Self.fitted(image)
            }
            return nil
        }
        inFlight[path] = task
        let image = await task.value
        inFlight[path] = nil
        if let image { cache.setObject(image, forKey: path as NSString, cost: Self.cost(image)) } else { misses[path] = Date() }
        return image
    }

    /// One sign-in at a time for all artwork requests.
    private func cookie(forceNew: Bool) async -> String? {
        if !forceNew, let cookie = LiveTVSecrets.guideSessionCookie { return cookie }
        if let signingIn { return await signingIn.value }
        guard let server = LiveTVStore.shared.guideServer else { return nil }
        let task = Task<String?, Never> { try? await XtreamWebGuideClient(server: server).signIn() }
        signingIn = task
        let value = await task.value
        signingIn = nil
        return value
    }
}

/// An image from the xtream-web server, with a placeholder until it loads.
struct LiveTVRemoteImage<Placeholder: View>: View {
    let path: String?
    var contentMode: ContentMode = .fill
    @ViewBuilder let placeholder: () -> Placeholder
    @State private var image: UIImage?

    var body: some View {
        ZStack {
            if let image {
                Image(uiImage: image).resizable().aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                placeholder()
            }
        }
        .task(id: path) {
            guard let path else { image = nil; return }
            if let cached = LiveTVArtwork.shared.cached(path) { image = cached; return }
            image = nil
            let loaded = await LiveTVArtwork.shared.load(path)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { image = loaded }
        }
    }
}

// MARK: - Shared pieces (LiveTVRootView.swift on the Mac)

/// Small red dot for "live".
struct LiveDot: View {
    var size: CGFloat = 14
    var body: some View { Circle().fill(Color.flixorBrand).frame(width: size, height: size) }
}

struct LiveBadge: View {
    var body: some View {
        Text("LIVE")
            .font(.stage(15, .black))
            .tracking(1)
            .foregroundStyle(.white)
            .padding(.horizontal, 9).padding(.vertical, 3)
            .background(Color.flixorBrand, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// Channel logo on a neutral tile: xtream-web's logo when the guide server is
/// set up, else the provider icon, else the channel's initials.
/// `onLight`: the row behind is white (a focused list row), so the tile turns
/// dark and white logos stay readable.
struct LiveTVLogo: View {
    let channel: LiveChannel
    var width: CGFloat = 84
    var height: CGFloat = 54
    var plain = false
    var onLight = false
    @ObservedObject private var store = LiveTVStore.shared
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        ZStack {
            if !plain {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(onLight ? Color(hex: 0x1C1C1E) : Color.white.opacity(DS.Opacity.subtle))
            }
            if store.guideServer?.isComplete == true, let path = channel.logoPath {
                LiveTVRemoteImage(path: path, contentMode: .fit) { providerIcon }
                    .padding(height * 0.1)
            } else {
                providerIcon.padding(height * 0.1)
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder
    private var providerIcon: some View {
        if let url = channel.logoURL.flatMap(URL.init(string:)), !(channel.logoURL ?? "").isEmpty {
            CachedAsyncImage(url: url, contentMode: .fit, showsErrorView: false) { initials }
        } else {
            initials
        }
    }

    private var initials: some View {
        Text(Self.initials(channel.displayName))
            .font(.system(size: height * 0.34, weight: .bold))
            .foregroundStyle(onLight ? Color.white.opacity(0.7) : theme.textSecondary)
    }

    static func initials(_ name: String) -> String {
        let words = name.split(separator: " ").filter { $0.first?.isLetter == true || $0.first?.isNumber == true }
        return String(words.prefix(3).compactMap(\.first)).uppercased()
    }
}

enum LiveTVFormat {
    static let time: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "h:mm a"
        f.locale = Locale(identifier: "en_US")
        return f
    }()

    static func range(_ p: LiveProgram) -> String { "\(time.string(from: p.start)) – \(time.string(from: p.end))" }

    static func remaining(_ p: LiveProgram, now: Date) -> String {
        let minutes = max(0, Int(p.end.timeIntervalSince(now) / 60))
        return minutes >= 60 ? "\(minutes / 60) h \(minutes % 60) min left" : "\(minutes) min left"
    }

    static func progress(_ p: LiveProgram, now: Date) -> Double {
        let total = p.end.timeIntervalSince(p.start)
        guard total > 0 else { return 0 }
        return min(1, max(0, now.timeIntervalSince(p.start) / total))
    }

    /// Short context line when there is no program: station, language or genre.
    static func context(_ c: LiveChannel) -> String {
        if let location = c.location { return "\(location.city), \(location.state)" }
        if c.market == .india { return [c.language, LiveTVStore.genreLabel(c.genre, market: .india)].compactMap { $0 }.joined(separator: " · ") }
        return c.premium ? "Premium" : c.genre
    }

    /// The sidebar's icon for a genre (LiveTVSidebar.icon on the Mac).
    static func icon(for genre: String) -> String {
        switch genre {
        case "All": return "square.grid.2x2"
        case "News": return "newspaper"
        case "Sports": return "sportscourt"
        case "Movies": return "film"
        case "Shows": return "tv"
        case "Family": return "figure.and.child.holdinghands"
        case "Local": return "mappin.and.ellipse"
        case "Premium": return "crown"
        case "Music": return "music.note"
        case "Factual": return "globe.americas"
        case "Devotional": return "sparkles"
        default: return "circle"
        }
    }
}

struct LiveTVProgressBar: View {
    let value: Double
    var height: CGFloat = 5
    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.2))
                Capsule().fill(Color.flixorBrand).frame(width: max(height, geo.size.width * value))
            }
        }
        .frame(height: height)
    }
}

/// Capsule button with icon and title. Focus turns it white, as in the mockup.
struct LiveTVPill: View {
    var icon: String?
    let title: String
    var prominent = false
    let focused: Bool

    var body: some View {
        HStack(spacing: 10) {
            if let icon { Image(systemName: icon).font(.stage(20, .bold)) }
            Text(title).font(.stage(24, .semibold)).lineLimit(1)
        }
        .foregroundStyle(focused || prominent ? Color(hex: 0x0A0A0A) : .white)
        .padding(.horizontal, 24)
        .frame(height: 56)
        .background(Capsule().fill(focused || prominent ? Color.white : Color.white.opacity(0.10)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(focused && prominent ? 0.35 : 0), lineWidth: 5).padding(-5))
        .scaleEffect(focused ? StageMotion.focusScaleControl : 1)
        .animation(StageMotion.focusSpring, value: focused)
    }
}

struct LiveTVRoundIcon: View {
    let icon: String
    var size: CGFloat = 56
    let focused: Bool
    var dimmed = false

    var body: some View {
        Image(systemName: icon)
            .font(.stage(size * 0.44, .semibold))
            .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
            .frame(width: size, height: size)
            .background(Circle().fill(focused ? Color.white : Color.white.opacity(0.08)))
            .opacity(dimmed ? 0.35 : 1)
            .scaleEffect(focused ? 1.12 : 1)
            .animation(StageMotion.focusSpring, value: focused)
    }
}
#endif
