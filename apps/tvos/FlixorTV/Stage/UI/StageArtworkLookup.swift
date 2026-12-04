//
//  StageArtworkLookup.swift
//  FlixorTV
//
//  Landscape artwork for cards, by the Mac app's rule (`ArtworkLookup` in
//  CachedAsyncImage.swift): the best-voted English TMDB backdrop first, since
//  it carries the title, then one in any language, then a textless one.
//  An episode uses its show's artwork. Answers are remembered across launches,
//  with whether the one chosen is textless, so a card can add the title logo.
//

import FlixorKit
import SwiftUI

@MainActor
enum StageArtworkLookup {
    /// Finds the TMDB title for an item (set by the shell; an episode resolves to its series).
    static var identity: ((MediaItem) async -> (mediaType: String, id: Int)?)?

    private static let defaultsKey = "stage.artwork.backdrops.v1"
    private static var cache: [String: String] = UserDefaults.standard.dictionary(forKey: defaultsKey) as? [String: String] ?? [:]
    /// Keys whose remembered backdrop carries no title (no language on TMDB).
    private static let textlessKey = "stage.artwork.textless.v1"
    private static var textless: Set<String> = Set(UserDefaults.standard.stringArray(forKey: textlessKey) ?? [])
    private static var inFlight: [String: Task<URL?, Never>] = [:]
    private static var saveTask: Task<Void, Never>?

    private static func key(for item: MediaItem) -> String {
        if item.id.hasPrefix("tmdb:") { return item.id }
        let server = FlixorCore.shared.currentServer?.id ?? "-"
        // Episodes of one show share an answer.
        if item.type == "episode", let show = item.grandparentTitle { return "\(server):show:\(show)" }
        return "\(server):\(item.id)"
    }

    /// Already-resolved artwork, without a lookup. Safe while building a view.
    static func cachedURL(for item: MediaItem) -> URL? {
        cache[key(for: item)].flatMap { $0.isEmpty ? nil : URL(string: $0) }
    }

    /// The remembered backdrop has no title on it, so the card should show the logo or title.
    static func isTextless(_ item: MediaItem) -> Bool {
        textless.contains(key(for: item))
    }

    static func resolve(for item: MediaItem) async -> URL? {
        let key = key(for: item)
        if let known = cache[key] { return known.isEmpty ? nil : URL(string: known) }
        if let task = inFlight[key] { return await task.value }
        let task = Task<URL?, Never> {
            guard let reference = await identity?(item) else { return nil }
            guard let images = try? await FlixorCore.shared.tmdb.getImages(mediaType: reference.mediaType, id: reference.id) else { return nil }
            func top(_ list: [FlixorKit.TMDBImage]) -> FlixorKit.TMDBImage? {
                list.max { ($0.voteAverage ?? 0) < ($1.voteAverage ?? 0) }
            }
            let backdrops = images.backdrops
            let titled = top(backdrops.filter { $0.iso6391 == "en" })?.filePath
                ?? top(backdrops.filter { !($0.iso6391 ?? "").isEmpty })?.filePath
            if titled == nil, top(backdrops) != nil { textless.insert(key) }
            return (titled ?? top(backdrops)?.filePath).flatMap { URL(string: "https://image.tmdb.org/t/p/w780\($0)") }
        }
        inFlight[key] = task
        let url = await task.value
        inFlight[key] = nil
        // A failed lookup (offline, server not connected yet) is not remembered.
        if let url {
            cache[key] = url.absoluteString
            scheduleSave()
        } else {
            textless.remove(key)
        }
        return url
    }

    /// Forgets every remembered choice (Settings > Advanced).
    static func reset() {
        saveTask?.cancel()
        cache = [:]
        textless = []
        UserDefaults.standard.removeObject(forKey: defaultsKey)
        UserDefaults.standard.removeObject(forKey: textlessKey)
    }

    private static func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            UserDefaults.standard.set(cache, forKey: defaultsKey)
            UserDefaults.standard.set(Array(textless), forKey: textlessKey)
        }
    }
}
