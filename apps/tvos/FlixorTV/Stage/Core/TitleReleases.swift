//
//  TitleReleases.swift
//  FlixorTV
//
//  Settings > Content > Hide Unreleased Titles. A MediaItem has no release
//  date, so the lists that ask TMDB for titles note each one here, and the
//  screens leave out what isn't out yet when they put their rows together.
//

import Foundation

enum TitleReleases {
    private static let lock = NSLock()
    /// By "tmdb:movie:123"; an empty date is a title TMDB has no date for.
    nonisolated(unsafe) private static var dates: [String: String] = [:]

    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    /// `media` is "movie" or "tv", `date` TMDB's "2026-12-19".
    static func note(_ media: String, _ id: Int, _ date: String?) {
        lock.withLock { dates["tmdb:\(media):\(id)"] = date ?? "" }
    }

    /// Not out yet, or without a date. A title nothing is known about counts as released
    /// unless its year is still to come.
    static func isUnreleased(id: String, year: Int?, today: Date = Date()) -> Bool {
        // Your own files are out, whatever TMDB says.
        guard id.hasPrefix("tmdb:") || id.hasPrefix("stremio:") || id.hasPrefix("tt") else { return false }
        return lock.withLock {
            if let date = dates[id] { return date.isEmpty || date > dayFormatter.string(from: today) }
            return year.map { $0 > Calendar(identifier: .gregorian).component(.year, from: today) } ?? false
        }
    }
}
