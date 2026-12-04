//
//  TopShelfSnapshot.swift
//  Flixor Top Shelf (shared with the app through a symlink in Stage/TopShelf)
//
//  What the Apple TV Home Screen shows above Flixor. The app writes this small
//  JSON file into the App Group container whenever Home rebuilds; the Top
//  Shelf extension only reads it. It holds titles, ids, progress, deep links
//  and image URLs that need no secret: TMDB addresses, or file URLs of
//  artwork the app copied into the same container. Never tokens.
//

import Foundation

struct TopShelfSnapshot: Codable, Equatable {
    /// Settings > Home > Top Shelf.
    enum Style: String, Codable, CaseIterable {
        case off, sections, carousel
    }

    struct Item: Codable, Equatable {
        var id: String
        var title: String
        /// 16:9 artwork (sections) or a backdrop (carousel), 1x and 2x.
        var image1x: String?
        var image2x: String?
        /// 0...1, nil when the title has not been started.
        var progress: Double?
        var summary: String?
        /// Seconds.
        var duration: Double?
        var year: Int?
        /// Carousel only: a short line above the title ("Continue Watching").
        var context: String?
        var playURL: String
        var displayURL: String
    }

    struct Section: Codable, Equatable {
        var title: String
        var items: [Item]
    }

    var version = 1
    var style: Style
    var sections: [Section]
    /// Home's featured titles, for the carousel.
    var featured: [Item]

    static let empty = TopShelfSnapshot(style: .sections, sections: [], featured: [])

    // MARK: Storage

    static let appGroup = "group.xyz.flixor.tv"

    /// `<group container>/Library/Caches/TopShelf`. Caches, not Application
    /// Support: a real Apple TV does not let apps write there.
    static var directory: URL? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: appGroup)?
            .appendingPathComponent("Library/Caches/TopShelf", isDirectory: true)
    }

    static var fileURL: URL? { directory?.appendingPathComponent("snapshot.json") }

    static func read() -> TopShelfSnapshot? {
        guard let url = fileURL, let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(TopShelfSnapshot.self, from: data)
    }

    /// Writes atomically. Returns the byte count, or nil when the container is missing.
    @discardableResult
    func write() -> Int? {
        guard let directory = Self.directory, let url = Self.fileURL else { return nil }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(self)
            try data.write(to: url, options: .atomic)
            return data.count
        } catch {
            return nil
        }
    }

    // MARK: Deep links

    static let scheme = "flixor"

    /// `flixor://play?id=…&type=…` or `flixor://details?id=…&type=…`.
    static func link(_ action: String, id: String, type: String) -> String {
        var components = URLComponents()
        components.scheme = scheme
        components.host = action
        components.queryItems = [URLQueryItem(name: "id", value: id), URLQueryItem(name: "type", value: type)]
        return components.url?.absoluteString ?? "\(scheme)://\(action)"
    }
}
