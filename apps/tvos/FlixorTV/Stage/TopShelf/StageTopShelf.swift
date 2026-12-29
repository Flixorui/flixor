//
//  StageTopShelf.swift
//  FlixorTV
//
//  Feeds the Top Shelf extension (apps/tvos/TopShelf). Whenever Home rebuilds
//  this writes a snapshot of what the Apple TV Home Screen should show above
//  Flixor into the App Group container: Continue Watching (Home's items and
//  order, with progress), On Deck, Recently Added and My List, or Home's
//  featured titles for the carousel (Settings > Home > Top Shelf). Artwork
//  follows Home's rule (the TMDB backdrop that carries the title); art only
//  a Plex server has is copied into the container, so no token is written.
//

import Combine
import CryptoKit
import FlixorKit
import Foundation
import TVServices

@MainActor
final class StageTopShelf {
    static let shared = StageTopShelf()

    private static let styleKey = "stage.topShelf.style"
    private static let maxItems = 12
    private static let maxSections = 5

    /// Settings > Home > Top Shelf.
    static var style: TopShelfSnapshot.Style {
        get { UserDefaults.standard.string(forKey: styleKey).flatMap(TopShelfSnapshot.Style.init(rawValue:)) ?? .sections }
        set {
            UserDefaults.standard.set(newValue.rawValue, forKey: styleKey)
            if let home = shared.lastHome { shared.publish(home: home, immediately: true) }
        }
    }

    /// Titles behind the deep links, by id, so a link can open them on a cold launch.
    private(set) var items: [String: MediaItem] = [:]
    private weak var lastHome: StageHomeController?
    private var publishTask: Task<Void, Never>?
    private var lastWritten: TopShelfSnapshot?
    private var cancellables: Set<AnyCancellable> = []
    private var wasSignedIn = false

    private init() {
        items = Self.loadItems()
        lastWritten = TopShelfSnapshot.read()
    }

    /// Called once at launch: clears the Top Shelf when the user signs out.
    func start() {
        guard cancellables.isEmpty else { return }
        SessionManager.shared.$isAuthenticated
            .removeDuplicates()
            .receive(on: RunLoop.main)
            .sink { [weak self] signedIn in
                guard let self else { return }
                if self.wasSignedIn, !signedIn { self.clear(reason: "signed out") }
                self.wasSignedIn = signedIn
            }
            .store(in: &cancellables)
        print("[TopShelf] container \(TopShelfSnapshot.directory == nil ? "missing (App Group not in the entitlements)" : "ready")")
    }

    // MARK: Publishing

    /// Home rebuilt. Waits for the rows to settle, then writes the snapshot.
    func publish(home: StageHomeController, immediately: Bool = false) {
        lastHome = home
        publishTask?.cancel()
        let rows = home.rows
        let featured = home.heroItems
        let stremioOnly = home.isStremioOnly
        publishTask = Task { [weak self] in
            if !immediately { try? await Task.sleep(nanoseconds: 1_500_000_000) }
            guard !Task.isCancelled, let self else { return }
            // Nothing loaded yet (launch, mode switch): keep the last snapshot.
            if rows.isEmpty, featured.isEmpty, Self.style != .off { return }
            let snapshot = await self.build(rows: rows, featured: featured, stremioOnly: stremioOnly)
            guard !Task.isCancelled else { return }
            self.write(snapshot)
        }
    }

    private func build(rows: [StageHomeController.Row], featured: [MediaItem], stremioOnly: Bool) async -> TopShelfSnapshot {
        let style = Self.style
        guard style != .off else { return TopShelfSnapshot(style: .off, sections: [], featured: []) }
        var known: [String: MediaItem] = [:]
        var sections: [TopShelfSnapshot.Section] = []
        // A title shows once: On Deck usually repeats Continue Watching.
        var shown = Set<String>()
        for row in Self.shelfRows(rows) {
            var entries: [TopShelfSnapshot.Item] = []
            for item in row.items where shown.insert(Self.dedupeKey(item.id)).inserted {
                guard !Task.isCancelled, entries.count < Self.maxItems else { break }
                entries.append(await entry(item, kind: .landscape))
                known[item.id] = item
            }
            if !entries.isEmpty { sections.append(TopShelfSnapshot.Section(title: Self.sectionTitle(row), items: entries)) }
        }
        var heroes: [TopShelfSnapshot.Item] = []
        if style == .carousel {
            let cw = rows.first { $0.id == homeContinueWatchingRowId }.map { Set($0.items.map(\.id)) } ?? []
            for item in featured.prefix(8) {
                guard !Task.isCancelled else { break }
                var hero = await entry(item, kind: .backdrop)
                hero.context = cw.contains(item.id) ? "Continue Watching" : (stremioOnly ? nil : "Featured")
                heroes.append(hero)
                known[item.id] = item
            }
        }
        items = known
        Self.saveItems(known)
        return TopShelfSnapshot(style: style, sections: sections, featured: heroes)
    }

    static func dedupeKey(_ id: String) -> String { PlexRef.isPlex(id) ? String(id.dropFirst(PlexRef.scheme.count)) : id }

    /// Recently Added rows are named after their library on Home ("Movies").
    static func sectionTitle(_ row: StageHomeController.Row) -> String {
        guard row.id.hasPrefix("recently-added-"), !row.title.localizedCaseInsensitiveContains("recent") else { return row.title }
        return "Recently Added \(row.title)"
    }

    /// Continue Watching, On Deck, Recently Added (up to two libraries), My List.
    static func shelfRows(_ rows: [StageHomeController.Row]) -> [StageHomeController.Row] {
        let nonEmpty = rows.filter { !$0.items.isEmpty }
        var picked: [StageHomeController.Row] = []
        if let row = nonEmpty.first(where: { $0.id == homeContinueWatchingRowId }) { picked.append(row) }
        if let row = nonEmpty.first(where: { $0.id == "on-deck" }) { picked.append(row) }
        picked += nonEmpty.filter { $0.id.hasPrefix("recently-added-") }.prefix(2)
        if let row = nonEmpty.first(where: { $0.id == homeWatchlistRowId }) { picked.append(row) }
        return Array(picked.prefix(maxSections))
    }

    private func write(_ snapshot: TopShelfSnapshot) {
        guard snapshot != lastWritten else { return }
        guard let bytes = snapshot.write() else {
            print("[TopShelf] snapshot not written: no App Group container")
            return
        }
        lastWritten = snapshot
        removeUnusedImages(keeping: snapshot)
        let count = snapshot.sections.reduce(0) { $0 + $1.items.count }
        print("[TopShelf] snapshot written: style=\(snapshot.style.rawValue) sections=\(snapshot.sections.map(\.title).joined(separator: "|")) items=\(count) featured=\(snapshot.featured.count) bytes=\(bytes)")
        TVTopShelfContentProvider.topShelfContentDidChange()
    }

    private func clear(reason: String) {
        publishTask?.cancel()
        items = [:]
        Self.saveItems([:])
        write(TopShelfSnapshot(style: Self.style == .off ? .off : .sections, sections: [], featured: []))
        print("[TopShelf] cleared (\(reason))")
    }

    // MARK: Items

    private enum ArtKind { case landscape, backdrop }

    private func entry(_ item: MediaItem, kind: ArtKind) async -> TopShelfSnapshot.Item {
        let images = await artwork(item, kind: kind)
        var progress: Double?
        if let offset = item.viewOffset, let duration = item.duration, offset > 0, duration > 0 {
            progress = min(max(Double(offset) / Double(duration), 0), 1)
        }
        return TopShelfSnapshot.Item(
            id: item.id,
            title: Self.title(item),
            image1x: images.0,
            image2x: images.1,
            progress: progress,
            summary: item.summary,
            duration: item.duration.map { Double($0) / 1000 },
            year: item.year,
            context: nil,
            playURL: TopShelfSnapshot.link("play", id: item.id, type: item.type),
            displayURL: TopShelfSnapshot.link("details", id: item.id, type: item.type)
        )
    }

    /// "Modern Family · S7 E19" for an episode, the show for a season.
    static func title(_ item: MediaItem) -> String {
        switch item.type {
        case "episode":
            let show = item.grandparentTitle ?? item.title
            if let season = item.parentIndex, let episode = item.index { return "\(show) · S\(season) E\(episode)" }
            return show
        case "season":
            return item.parentTitle ?? item.title
        default:
            return item.title
        }
    }

    /// 1x and 2x addresses: TMDB when Home's rule finds a TMDB backdrop,
    /// otherwise a copy in the App Group container.
    private func artwork(_ item: MediaItem, kind: ArtKind) async -> (String?, String?) {
        #if DEBUG
        // `-topShelfFileArt`: always hand out copied files, to check that path.
        let forceFiles = ProcessInfo.processInfo.arguments.contains("-topShelfFileArt")
        #else
        let forceFiles = false
        #endif
        let source: URL?
        switch kind {
        case .landscape:
            if !forceFiles, let tmdb = await StageArtworkLookup.resolve(for: item), Self.isTMDB(tmdb) {
                return (tmdb.absoluteString, tmdb.absoluteString.replacingOccurrences(of: "/w780/", with: "/w1280/"))
            }
            source = StageArtworkLookup.cachedURL(for: item) ?? StageArt.landscape(item)
        case .backdrop:
            source = StageArt.backdrop(item)
        }
        guard let source = source ?? (kind == .backdrop ? StageArt.landscape(item) : nil) else { return (nil, nil) }
        if !forceFiles, Self.isTMDB(source) {
            let one = source.absoluteString.replacingOccurrences(of: "/original/", with: "/w1280/")
            return (one, kind == .backdrop ? one.replacingOccurrences(of: "/w1280/", with: "/original/") : one)
        }
        if let file = await copyIntoContainer(source) { return (file.absoluteString, file.absoluteString) }
        // No usable backdrop: the card artwork (Home's rule) rather than a blank page.
        if kind == .backdrop, let tmdb = await StageArtworkLookup.resolve(for: item), Self.isTMDB(tmdb) {
            return (tmdb.absoluteString.replacingOccurrences(of: "/w780/", with: "/w1280/"), tmdb.absoluteString.replacingOccurrences(of: "/w780/", with: "/original/"))
        }
        return (nil, nil)
    }

    private static func isTMDB(_ url: URL) -> Bool { url.host == "image.tmdb.org" }

    private static var imagesDirectory: URL? { TopShelfSnapshot.directory?.appendingPathComponent("images", isDirectory: true) }

    /// Downloads artwork the system could not fetch itself (Plex addresses
    /// carry the token) and returns a file URL in the container.
    private func copyIntoContainer(_ source: URL) async -> URL? {
        guard let directory = Self.imagesDirectory else { return nil }
        let digest = SHA256.hash(data: Data(source.absoluteString.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent("\(digest).jpg")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        do {
            var request = URLRequest(url: source)
            request.timeoutInterval = 15
            let (data, response) = try await URLSession.shared.data(for: request)
            guard (response as? HTTPURLResponse)?.statusCode ?? 200 < 300, data.count > 1000, data.count < 4_000_000 else { return nil }
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return file
        } catch {
            print("[TopShelf] artwork copy failed (\(source.host ?? "host"))")
            return nil
        }
    }

    private func removeUnusedImages(keeping snapshot: TopShelfSnapshot) {
        guard let directory = Self.imagesDirectory,
              let files = try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else { return }
        let all = snapshot.sections.flatMap(\.items) + snapshot.featured
        let used = Set(all.flatMap { [$0.image1x, $0.image2x] }.compactMap { $0 }.compactMap { URL(string: $0)?.lastPathComponent })
        for file in files where !used.contains(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    // MARK: The titles behind the links (app-private, in the app's Caches)

    private static var itemsFile: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?.appendingPathComponent("topshelf-items.json")
    }

    private static func loadItems() -> [String: MediaItem] {
        guard let url = itemsFile, let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: MediaItem].self, from: data)) ?? [:]
    }

    private static func saveItems(_ items: [String: MediaItem]) {
        guard let url = itemsFile, let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: url, options: .atomic)
    }
}

extension StageHomeController {
    /// Home rebuilt: refresh the Top Shelf (Home only, not New & Popular).
    func publishTopShelf() {
        guard rowsOverride == nil else { return }
        StageTopShelf.shared.publish(home: self)
    }
}
