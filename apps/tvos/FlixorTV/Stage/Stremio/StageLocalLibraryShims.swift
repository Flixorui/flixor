//
//  StageLocalLibraryShims.swift
//  FlixorTV
//
//  What the Mac's LocalLibraryStore (watch history and My List kept on this
//  device, compiled in from Stage/Shared/Stremio) reads from the Mac's
//  UserDefaults+Extensions.swift: the blob helpers and the local library keys.
//  Keys are the Mac's and profile-scoped, so behaviour matches.
//

import Foundation

/// Decoded copies of JSON blobs, by their full profile-scoped key (the Mac's
/// DecodedBlobCache), so each read skips the decode.
private final class StageDecodedBlobCache: @unchecked Sendable {
    static let shared = StageDecodedBlobCache()
    let lock = NSLock()
    var values: [String: Any] = [:]
}

extension UserDefaults {
    /// Decodes the JSON blob at `key` (a full, already profile-scoped key), from memory when possible.
    func decodedBlob<T: Decodable>(_ type: T.Type, forKey key: String) -> T? {
        guard self === UserDefaults.standard else {
            guard let data = data(forKey: key) else { return nil }
            return try? JSONDecoder().decode(T.self, from: data)
        }
        let cache = StageDecodedBlobCache.shared
        cache.lock.lock(); defer { cache.lock.unlock() }
        if let cached = cache.values[key] as? T { return cached }
        guard let data = data(forKey: key), let decoded = try? JSONDecoder().decode(T.self, from: data) else { return nil }
        cache.values[key] = decoded
        return decoded
    }

    /// Encodes `value` to `key` and keeps the decoded copy for later reads.
    func storeBlob<T: Encodable>(_ value: T, forKey key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        guard self === UserDefaults.standard else {
            set(data, forKey: key)
            return
        }
        let cache = StageDecodedBlobCache.shared
        cache.lock.lock(); defer { cache.lock.unlock() }
        set(data, forKey: key)
        cache.values[key] = value
    }

    private enum LocalLibraryKeys {
        static let watchHistory = "localWatchHistory"
        static let watchlist = "localWatchlist"
    }

    func getLocalWatchHistory() -> [String: WatchHistoryEntry] {
        decodedBlob([String: WatchHistoryEntry].self, forKey: profileKey(LocalLibraryKeys.watchHistory)) ?? [:]
    }

    func setLocalWatchHistory(_ entries: [String: WatchHistoryEntry]) {
        storeBlob(entries, forKey: profileKey(LocalLibraryKeys.watchHistory))
    }

    func getLocalWatchlist() -> [String: LocalWatchlistEntry] {
        guard let data = data(forKey: profileKey(LocalLibraryKeys.watchlist)) else { return [:] }
        return (try? JSONDecoder().decode([String: LocalWatchlistEntry].self, from: data)) ?? [:]
    }

    func setLocalWatchlist(_ entries: [String: LocalWatchlistEntry]) {
        guard let data = try? JSONEncoder().encode(entries) else { return }
        set(data, forKey: profileKey(LocalLibraryKeys.watchlist))
    }
}
