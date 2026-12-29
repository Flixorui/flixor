//
//  PlexServerService.swift
//  FlixorKit
//
//  Handles Plex Media Server API calls
//  Reference: packages/core/src/services/PlexServerService.ts
//

import Foundation
import CryptoKit

// MARK: - PlexServerService

public class PlexServerService {
    private let baseUrl: String
    private let token: String
    private let clientId: String
    private let cache: CacheManager
    /// Short hash of the token, for in-flight request keys (never the token itself).
    private let tokenFingerprint: String

    public init(baseUrl: String, token: String, clientId: String, cache: CacheManager) {
        self.baseUrl = baseUrl.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        self.token = token
        self.tokenFingerprint = SHA256.hash(data: Data(token.utf8))
            .prefix(8)
            .map { String(format: "%02x", $0) }
            .joined()
        self.clientId = clientId
        self.cache = cache
    }

    /// The address this service talks to, without a trailing slash.
    public var address: String { baseUrl }
    /// The server's access token, for playback and image requests made outside this service.
    public var accessToken: String { token }

    // MARK: - Headers

    private func getHeaders() -> [String: String] {
        return [
            "Accept": "application/json",
            "X-Plex-Token": token,
            "X-Plex-Client-Identifier": clientId,
            "X-Plex-Product": "Flixor",
            "X-Plex-Version": "1.0.0",
            "X-Plex-Platform": "macOS",
            "X-Plex-Device": "macOS",
            "X-Plex-Device-Name": "Flixor"
        ]
    }

    // MARK: - Generic Request

    private func get<T: Codable>(
        path: String,
        params: [String: String]? = nil,
        ttl: TimeInterval = CacheTTL.dynamic
    ) async throws -> T {
        // Sorted so the URL (and cache key) is the same on every launch
        let sortedParams = (params ?? [:]).sorted { $0.key < $1.key }
        func query(_ items: [(key: String, value: String)]) -> String {
            items.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }.joined(separator: "&")
        }

        var urlString = "\(baseUrl)\(path)"
        if !sortedParams.isEmpty {
            urlString += "?\(query(sortedParams))"
        }

        // The token stays out of the cache key
        let keyParams = sortedParams.filter { $0.key != "X-Plex-Token" }
        let cacheKey = keyParams.isEmpty
            ? "plex:\(baseUrl)\(path)"
            : "plex:\(baseUrl)\(path)?\(query(keyParams))"

        // Check cache first
        if ttl > 0 {
            if let cached: T = await cache.get(cacheKey) {
                return cached
            }
        }

        guard let url = URL(string: urlString) else {
            throw PlexServerError.invalidURL
        }

        // Concurrent identical requests share one fetch. Cache-bypassing requests
        // only share with each other, so they always get a fresh response. The token
        // fingerprint keeps one profile from joining another profile's request.
        let flightKey = "\(ttl > 0 ? "cached" : "fresh")|\(tokenFingerprint)|\(String(reflecting: T.self))|\(cacheKey)"
        let headers = getHeaders()
        let cache = self.cache
        return try await cache.deduplicated(flightKey) { (epoch: Int) async throws -> T in
            var request = URLRequest(url: url)
            request.httpMethod = "GET"

            for (key, value) in headers {
                request.setValue(value, forHTTPHeaderField: key)
            }

            let (data, response) = try await URLSession.shared.data(for: request)

            guard let httpResponse = response as? HTTPURLResponse else {
                throw PlexServerError.invalidResponse
            }

            guard httpResponse.statusCode == 200 else {
                throw PlexServerError.httpError(statusCode: httpResponse.statusCode)
            }

            let result = try JSONDecoder().decode(T.self, from: data)

            // Cache the response
            if ttl > 0 {
                await cache.set(cacheKey, value: result, ttl: ttl, ifUnchangedSince: epoch)
            }

            return result
        }
    }

    // MARK: - Libraries

    /// Get all libraries
    public func getLibraries() async throws -> [PlexLibrary] {
        let response: PlexMediaContainerResponse<PlexLibrary> = try await get(
            path: "/library/sections",
            ttl: CacheTTL.trending
        )
        return response.MediaContainer.Directory ?? []
    }

    /// Get items in a library with pagination
    public func getLibraryItems(
        key: String,
        type: Int? = nil,
        sort: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil,
        genre: String? = nil
    ) async throws -> [PlexMediaItem] {
        var params: [String: String] = [:]

        if let type = type { params["type"] = String(type) }
        if let sort = sort { params["sort"] = sort }
        if let genre = genre { params["genre"] = genre }
        if let limit = limit { params["X-Plex-Container-Size"] = String(limit) }
        if let offset = offset { params["X-Plex-Container-Start"] = String(offset) }

        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: "/library/sections/\(key)/all",
            params: params,
            ttl: CacheTTL.short
        )
        return response.MediaContainer.Metadata ?? []
    }

    /// Get items in a library with full pagination info
    public func getLibraryItemsWithPagination(
        key: String,
        type: Int? = nil,
        sort: String? = nil,
        limit: Int? = nil,
        offset: Int? = nil,
        genre: String? = nil
    ) async throws -> PlexLibraryItemsResult {
        var params: [String: String] = [:]

        if let type = type { params["type"] = String(type) }
        if let sort = sort { params["sort"] = sort }
        if let genre = genre { params["genre"] = genre }
        if let limit = limit { params["X-Plex-Container-Size"] = String(limit) }
        if let offset = offset { params["X-Plex-Container-Start"] = String(offset) }
        // Include extended media info for edition display
        params["includeGuids"] = "1"
        params["includeEditions"] = "1"

        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: "/library/sections/\(key)/all",
            params: params,
            ttl: CacheTTL.short
        )
        return PlexLibraryItemsResult(
            items: response.MediaContainer.Metadata ?? [],
            size: response.MediaContainer.size ?? 0,
            totalSize: response.MediaContainer.totalSize ?? response.MediaContainer.size ?? 0,
            offset: response.MediaContainer.offset ?? 0
        )
    }

    // MARK: - Metadata

    /// Get metadata for a specific item
    /// - Parameters:
    ///   - ratingKey: The rating key of the item
    ///   - bypassCache: If true, skip cache and fetch fresh data (useful for retry scenarios)
    public func getMetadata(ratingKey: String, bypassCache: Bool = false) async throws -> PlexMediaItem {
        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: "/library/metadata/\(ratingKey)",
            ttl: bypassCache ? CacheTTL.none : CacheTTL.trending
        )
        guard let item = response.MediaContainer.Metadata?.first else {
            throw PlexServerError.notFound
        }
        return item
    }

    /// Get children (seasons for show, episodes for season)
    public func getChildren(ratingKey: String) async throws -> [PlexMediaItem] {
        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: "/library/metadata/\(ratingKey)/children",
            ttl: CacheTTL.dynamic
        )
        // Plex returns episodes in Metadata and seasons in Directory
        // Filter out items without ratingKey (e.g., "All Episodes" pseudo-season)
        let items = (response.MediaContainer.Metadata ?? []) + (response.MediaContainer.Directory ?? [])
        return items.filter { $0.ratingKey != nil }
    }

    /// Get related items
    public func getRelated(ratingKey: String) async throws -> [PlexMediaItem] {
        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: "/library/metadata/\(ratingKey)/related",
            ttl: CacheTTL.trending
        )
        return response.MediaContainer.Metadata ?? []
    }

    // MARK: - Hubs (Continue Watching, On Deck, etc.)

    /// Get continue watching items (deduplicated by GUID)
    /// Returns items grouped by TMDB/IMDB GUID, keeping only the most recently watched version
    /// Sorted by lastViewedAt in descending order (most recently watched first)
    /// - Parameter bypassCache: If true, skip cache and fetch fresh data (useful for polling)
    public func getContinueWatching(bypassCache: Bool = false) async throws -> ContinueWatchingResult {
        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: "/hubs/continueWatching/items",
            params: ["includeGuids": "1"],
            ttl: bypassCache ? CacheTTL.none : CacheTTL.short
        )
        let items = response.MediaContainer.Metadata ?? []
        var result = deduplicateContinueWatching(items)

        // Sort by lastViewedAt descending (most recently watched first)
        result.items.sort { (a, b) -> Bool in
            let aTime = a.lastViewedAt ?? 0
            let bTime = b.lastViewedAt ?? 0
            return aTime > bTime
        }

        return result
    }

    /// Deduplicate continue watching items by GUID
    /// Groups items by their TMDB/IMDB GUID and keeps the most recently watched version
    private func deduplicateContinueWatching(_ items: [PlexMediaItem]) -> ContinueWatchingResult {
        var guidMap: [String: PlexMediaItem] = [:]
        var guidCount: [String: Int] = [:]

        for item in items {
            let guid = extractPrimaryGuid(item.guids)

            // If no GUID, use ratingKey as fallback (can't dedupe without GUID)
            guard let guid = guid else {
                if let rk = item.ratingKey {
                    guidMap[rk] = item
                }
                continue
            }

            // Count items per GUID to track duplicates
            guidCount[guid] = (guidCount[guid] ?? 0) + 1

            // Keep the most recently watched version (compare viewOffset or viewCount)
            if let existing = guidMap[guid] {
                let existingViewOffset = existing.viewOffset ?? 0
                let itemViewOffset = item.viewOffset ?? 0
                if itemViewOffset > existingViewOffset {
                    guidMap[guid] = item
                }
            } else {
                guidMap[guid] = item
            }
        }

        // Identify which final items had duplicates (multiple versions across libraries)
        var itemsWithMultipleVersions = Set<String>()
        for (guid, item) in guidMap {
            if (guidCount[guid] ?? 0) > 1, let rk = item.ratingKey {
                itemsWithMultipleVersions.insert(rk)
            }
        }

        return ContinueWatchingResult(
            items: Array(guidMap.values),
            itemsWithMultipleVersions: itemsWithMultipleVersions
        )
    }

    /// Extract primary GUID (TMDB or IMDB) from Guid array
    private func extractPrimaryGuid(_ guids: [String]) -> String? {
        // Prefer TMDB, then IMDB
        if let tmdb = guids.first(where: { $0.hasPrefix("tmdb://") }) {
            return tmdb
        }
        if let imdb = guids.first(where: { $0.hasPrefix("imdb://") }) {
            return imdb
        }
        return guids.first
    }

    /// Get on deck items
    public func getOnDeck() async throws -> [PlexMediaItem] {
        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: "/library/onDeck",
            ttl: CacheTTL.short
        )
        return response.MediaContainer.Metadata ?? []
    }

    /// Get recently added items
    /// - Parameters:
    ///   - libraryKey: Optional library key to filter by
    ///   - bypassCache: If true, skip cache and fetch fresh data (useful for polling)
    public func getRecentlyAdded(libraryKey: String? = nil, bypassCache: Bool = false) async throws -> [PlexMediaItem] {
        let path = libraryKey != nil
            ? "/library/sections/\(libraryKey!)/recentlyAdded"
            : "/library/recentlyAdded"

        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: path,
            ttl: bypassCache ? CacheTTL.none : CacheTTL.dynamic
        )
        return response.MediaContainer.Metadata ?? []
    }

    // MARK: - Search

    /// Search the library
    public func search(query: String, type: Int? = nil) async throws -> [PlexMediaItem] {
        var results: [PlexMediaItem] = []

        // Get all libraries and search each one
        let libraries = try await getLibraries()

        // Filter libraries by type if specified
        let targetLibraries = libraries.filter { lib in
            guard let type = type else { return true }
            if type == 1 { return lib.type == "movie" }
            if type == 2 { return lib.type == "show" }
            return true
        }

        // Search each library section
        for lib in targetLibraries {
            do {
                var params: [String: String] = ["query": query]
                if let type = type { params["type"] = String(type) }
                // Include extended media info for edition display
                params["includeGuids"] = "1"
                params["includeEditions"] = "1"

                let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
                    path: "/library/sections/\(lib.key)/search",
                    params: params,
                    ttl: CacheTTL.short
                )
                results.append(contentsOf: response.MediaContainer.Metadata ?? [])
            } catch {
                // Try alternative: get all items and filter by title
                do {
                    var fallbackParams: [String: String] = ["title": query]
                    fallbackParams["includeGuids"] = "1"
                    fallbackParams["includeEditions"] = "1"
                    let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
                        path: "/library/sections/\(lib.key)/all",
                        params: fallbackParams,
                        ttl: CacheTTL.short
                    )
                    results.append(contentsOf: response.MediaContainer.Metadata ?? [])
                } catch {}
            }
        }

        return results
    }

    /// Find items by GUID (for TMDB/IMDB matching)
    public func findByGuid(guid: String, type: Int? = nil) async throws -> [PlexMediaItem] {
        var results: [PlexMediaItem] = []

        let libraries = try await getLibraries()

        let targetLibraries = libraries.filter { lib in
            guard let type = type else { return true }
            if type == 1 { return lib.type == "movie" }
            if type == 2 { return lib.type == "show" }
            return true
        }

        for lib in targetLibraries {
            do {
                let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
                    path: "/library/sections/\(lib.key)/all",
                    params: ["guid": guid],
                    ttl: CacheTTL.short
                )
                results.append(contentsOf: response.MediaContainer.Metadata ?? [])
            } catch {}
        }

        return results
    }

    // MARK: - Markers (Skip Intro/Credits)

    /// Get markers for an item (intro/credits skip points)
    /// Note: No caching - markers can be updated by Plex at any time
    public func getMarkers(ratingKey: String) async throws -> [PlexMarker] {
        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: "/library/metadata/\(ratingKey)",
            params: ["includeMarkers": "1"],
            ttl: CacheTTL.none
        )
        return response.MediaContainer.Metadata?.first?.Marker ?? []
    }

    // MARK: - Playback

    /// Get direct stream URL for playback
    public func getStreamUrl(ratingKey: String) -> String {
        return "\(baseUrl)/library/metadata/\(ratingKey)?X-Plex-Token=\(token)"
    }

    /// Get transcode URL for HLS playback
    public func getTranscodeUrl(
        ratingKey: String,
        options: TranscodeOptions? = nil
    ) -> TranscodeResult {
        let opts = options ?? TranscodeOptions()
        let sessionId = opts.sessionId ?? UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(15).lowercased()

        var params: [String: String] = [
            "hasMDE": "1",
            "path": "/library/metadata/\(ratingKey)",
            "mediaIndex": "0",
            "partIndex": "0",
            "protocol": opts.protocol,
            "fastSeek": "1",
            "directPlay": "0",
            "directStream": opts.directStream ? "1" : "0",
            "directStreamAudio": "0",
            "videoQuality": "100",
            "videoResolution": opts.videoResolution,
            "maxVideoBitrate": String(opts.maxVideoBitrate),
            "subtitleSize": "100",
            "audioBoost": "100",
            "location": "lan",
            "addDebugOverlay": "0",
            "autoAdjustQuality": "0",
            "mediaBufferSize": "102400",
            "session": String(sessionId),
            "copyts": "1",
            "X-Plex-Token": token,
            "X-Plex-Client-Identifier": String(sessionId),
            "X-Plex-Product": "Flixor",
            "X-Plex-Platform": "macOS",
            "X-Plex-Device": "macOS"
        ]

        let queryString = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }.joined(separator: "&")

        let startUrl = "\(baseUrl)/video/:/transcode/universal/start.m3u8?\(queryString)"
        let sessionUrl = "\(baseUrl)/video/:/transcode/universal/session/\(sessionId)/base/index.m3u8?X-Plex-Token=\(token)"

        return TranscodeResult(
            url: sessionUrl,
            startUrl: startUrl,
            sessionUrl: sessionUrl,
            sessionId: String(sessionId)
        )
    }

    /// Update playback timeline (progress tracking)
    public func updateTimeline(
        ratingKey: String,
        state: String,
        timeMs: Int,
        durationMs: Int
    ) async throws {
        let params: [String: String] = [
            "ratingKey": ratingKey,
            "key": "/library/metadata/\(ratingKey)",
            "state": state,
            "time": String(timeMs),
            "duration": String(durationMs),
            "X-Plex-Token": token,
            "X-Plex-Client-Identifier": clientId,
            "X-Plex-Product": "Flixor",
            "X-Plex-Device": "macOS"
        ]

        let queryString = params.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? $0.value)" }.joined(separator: "&")
        let urlString = "\(baseUrl)/:/timeline?\(queryString)"

        guard let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        for (key, value) in getHeaders() {
            request.setValue(value, forHTTPHeaderField: key)
        }

        _ = try? await URLSession.shared.data(for: request)
    }

    /// Stop transcode session
    public func stopTranscode(sessionId: String) async {
        let urlString = "\(baseUrl)/video/:/transcode/universal/stop?session=\(sessionId)&X-Plex-Token=\(token)"
        guard let url = URL(string: urlString) else { return }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"

        _ = try? await URLSession.shared.data(for: request)
    }

    // MARK: - Images

    /// Get image URL with token
    public func getImageUrl(path: String?, width: Int? = nil) -> String? {
        guard let path = path, !path.isEmpty else { return nil }

        // Handle absolute URLs (TMDB images)
        if path.hasPrefix("http") {
            return path
        }

        var urlString = "\(baseUrl)\(path)?X-Plex-Token=\(token)"
        if let width = width {
            urlString += "&width=\(width)"
        }

        return urlString
    }

    /// Get a server-resized image URL via Plex's photo transcoder.
    /// Absolute http(s) URLs are returned unchanged.
    public func getTranscodedImageUrl(path: String?, width: Int, height: Int) -> String? {
        guard let path = path, !path.isEmpty else { return nil }

        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return path
        }

        // Unreserved characters only, so "/", "?", "&" and "=" in the path stay
        // inside the single `url` parameter.
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encodedPath = path.addingPercentEncoding(withAllowedCharacters: allowed) ?? path

        return "\(baseUrl)/photo/:/transcode?width=\(width)&height=\(height)&minSize=1&upscale=1&url=\(encodedPath)&X-Plex-Token=\(token)"
    }

    // MARK: - UltraBlur Colors

    /// Get UltraBlur colors from an image URL
    /// Returns gradient colors extracted from the image
    public func getUltraBlurColors(imageUrl: String) async throws -> PlexUltraBlurColors? {
        let cacheKey = "ultrablur:\(imageUrl)"

        // Check cache first
        if let cached: PlexUltraBlurColors = await cache.get(cacheKey) {
            return cached
        }

        let encodedUrl = imageUrl.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? imageUrl
        let urlString = "\(baseUrl)/services/ultrablur/colors?url=\(encodedUrl)&X-Plex-Token=\(token)"

        guard let url = URL(string: urlString) else {
            return nil
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(clientId, forHTTPHeaderField: "X-Plex-Client-Identifier")

        let (data, response) = try await URLSession.shared.data(for: request)

        guard let httpResponse = response as? HTTPURLResponse, httpResponse.statusCode == 200 else {
            return nil
        }

        let result = try JSONDecoder().decode(PlexUltraBlurResponse.self, from: data)
        let colors = result.MediaContainer.UltraBlurColors?.first

        // Cache the result (24 hours - colors don't change for a given image)
        if let colors = colors {
            await cache.set(cacheKey, value: colors, ttl: CacheTTL.`static`)
        }

        return colors
    }

    /// Get UltraBlur gradient image URL
    public func getUltraBlurImageUrl(colors: PlexUltraBlurColors, noise: Int = 1) -> String {
        return "\(baseUrl)/services/ultrablur/image?topLeft=\(colors.topLeft)&topRight=\(colors.topRight)&bottomRight=\(colors.bottomRight)&bottomLeft=\(colors.bottomLeft)&noise=\(noise)&X-Plex-Token=\(token)"
    }

    // MARK: - Library Filters

    /// Get genres for a library section
    public func getLibraryGenres(key: String) async throws -> [PlexFilterOption] {
        let response: PlexFilterResponse = try await get(
            path: "/library/sections/\(key)/genre",
            ttl: CacheTTL.`static`
        )
        return response.MediaContainer.Directory ?? []
    }

    /// Get years for a library section
    public func getLibraryYears(key: String) async throws -> [PlexFilterOption] {
        let response: PlexFilterResponse = try await get(
            path: "/library/sections/\(key)/year",
            ttl: CacheTTL.`static`
        )
        return response.MediaContainer.Directory ?? []
    }

    // MARK: - Collections

    /// Get collections for a library section
    public func getCollections(libraryKey: String) async throws -> [PlexCollection] {
        let response: PlexCollectionResponse = try await get(
            path: "/library/sections/\(libraryKey)/collections",
            ttl: CacheTTL.dynamic
        )
        // Plex can return collections in either Metadata or Directory depending on server version
        return (response.MediaContainer.Metadata ?? []) + (response.MediaContainer.Directory ?? [])
    }

    /// Get all collections across all libraries
    public func getAllCollections(type: String? = nil) async throws -> [PlexCollection] {
        let libraries = try await getLibraries()

        // Filter by type if specified
        let targetLibraries = libraries.filter { lib in
            guard let type = type else { return true }
            return lib.type == type
        }

        var allCollections: [PlexCollection] = []
        for lib in targetLibraries {
            do {
                let collections = try await getCollections(libraryKey: lib.key)
                allCollections.append(contentsOf: collections)
            } catch {
                // Continue with other libraries
            }
        }

        return allCollections
    }

    /// Get items in a collection
    public func getCollectionItems(ratingKey: String, size: Int? = nil) async throws -> [PlexMediaItem] {
        var params: [String: String] = [:]
        if let size = size {
            params["X-Plex-Container-Size"] = String(size)
        }

        let response: PlexMediaContainerResponse<PlexMediaItem> = try await get(
            path: "/library/collections/\(ratingKey)/children",
            params: params.isEmpty ? nil : params,
            ttl: CacheTTL.dynamic
        )
        return response.MediaContainer.Metadata ?? []
    }

    // MARK: - Playback Progress

    /// Report playback progress to Plex server
    public func reportProgress(ratingKey: String, time: Int, duration: Int, state: String) async throws {
        var params: [String: String] = [
            "ratingKey": ratingKey,
            "key": "/library/metadata/\(ratingKey)",
            "time": String(time),
            "duration": String(duration),
            "state": state
        ]

        // Map state to Plex timeline state
        let plexState: String
        switch state {
        case "playing": plexState = "playing"
        case "paused": plexState = "paused"
        case "stopped": plexState = "stopped"
        default: plexState = state
        }
        params["state"] = plexState

        // Use timeline endpoint for progress updates
        var urlString = "\(baseUrl)/:/timeline"
        let queryString = params.map { "\($0.key)=\($0.value)" }.joined(separator: "&")
        urlString += "?\(queryString)"

        guard let url = URL(string: urlString) else {
            throw PlexServerError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"  // Plex timeline uses GET with query params
        for (key, value) in getHeaders() {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw PlexServerError.httpError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500)
        }
    }

    /// Mark item as watched (scrobble)
    public func markWatched(ratingKey: String) async throws {
        let urlString = "\(baseUrl)/:/scrobble?identifier=com.plexapp.plugins.library&key=\(ratingKey)"
        guard let url = URL(string: urlString) else {
            throw PlexServerError.invalidResponse
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        for (key, value) in getHeaders() {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse,
              (200...299).contains(httpResponse.statusCode) else {
            throw PlexServerError.httpError(statusCode: (response as? HTTPURLResponse)?.statusCode ?? 500)
        }
    }

    // MARK: - Watch State Actions

    /// Mark item as unwatched (unscrobble). Works for movies, episodes, and for
    /// seasons/shows (applies to every episode below them). Also clears the resume point.
    public func markUnwatched(ratingKey: String) async throws {
        try await performAction(
            method: "GET",
            path: "/:/unscrobble",
            query: ["identifier": "com.plexapp.plugins.library", "key": ratingKey]
        )
    }

    /// Sets where an item was left, without a playback session (for a position that was reached on
    /// another server). The server marks the item watched by itself near the end.
    public func setResumePoint(ratingKey: String, timeMs: Int) async throws {
        try await performAction(
            method: "GET",
            path: "/:/progress",
            query: ["identifier": "com.plexapp.plugins.library", "key": ratingKey, "time": String(max(0, timeMs)), "state": "stopped"]
        )
    }

    /// Hide an item from the server's Continue Watching hub without changing its
    /// watched state (Plex Web's "Remove from Continue Watching").
    public func removeFromContinueWatching(ratingKey: String) async throws {
        try await performAction(
            method: "PUT",
            path: "/actions/removeFromContinueWatching",
            query: ["ratingKey": ratingKey]
        )
    }

    /// Reset the saved resume position to the start (used for "Start over").
    /// Does not change watched state.
    public func resetProgress(ratingKey: String) async throws {
        try await performAction(
            method: "GET",
            path: "/:/progress",
            query: [
                "identifier": "com.plexapp.plugins.library",
                "key": ratingKey,
                "time": "0",
                "state": "stopped",
            ]
        )
    }

    /// Drop cached metadata, children and hubs so the next read after a watch-state
    /// change reflects the server (viewCount, viewOffset, Continue Watching).
    /// Pattern invalidation only reaches the in-memory cache, so the entries for the
    /// given rating keys (and the Continue Watching / On Deck hubs) are also removed
    /// by exact key, which clears them on disk too.
    public func invalidateWatchStateCache(ratingKeys: [String] = []) async {
        var exactKeys = [
            "plex:\(baseUrl)/hubs/continueWatching/items?includeGuids=1",
            "plex:\(baseUrl)/library/onDeck",
        ]
        for ratingKey in Set(ratingKeys) where !ratingKey.isEmpty {
            exactKeys.append("plex:\(baseUrl)/library/metadata/\(ratingKey)")
            exactKeys.append("plex:\(baseUrl)/library/metadata/\(ratingKey)/children")
        }
        for key in exactKeys {
            await cache.remove(key)
        }
        for pattern in ["library/metadata/*", "hubs/*", "library/onDeck*"] {
            await cache.invalidatePattern("plex:\(baseUrl)/\(pattern)")
        }
    }

    private func performAction(method: String, path: String, query: [String: String]) async throws {
        var components = URLComponents(string: "\(baseUrl)\(path)")
        components?.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        guard let url = components?.url else {
            throw PlexServerError.invalidURL
        }

        var request = URLRequest(url: url)
        request.httpMethod = method
        for (key, value) in getHeaders() {
            request.setValue(value, forHTTPHeaderField: key)
        }

        let (_, response) = try await URLSession.shared.data(for: request)
        guard let httpResponse = response as? HTTPURLResponse else {
            throw PlexServerError.invalidResponse
        }
        guard (200...299).contains(httpResponse.statusCode) else {
            throw PlexServerError.httpError(statusCode: httpResponse.statusCode)
        }
    }

    // MARK: - Cache Management

    /// Invalidate cache for this server
    public func invalidateCache() async {
        await cache.invalidatePattern("plex:\(baseUrl):*")
    }
}

// MARK: - Continue Watching Result

public struct ContinueWatchingResult {
    public var items: [PlexMediaItem]  // mutable for sorting by lastViewedAt
    public let itemsWithMultipleVersions: Set<String>  // ratingKeys that had duplicates across libraries
}

/// Get version string from media info (resolution/HDR/audio)
/// Used for Continue Watching to show which version user was watching
/// e.g., "4K · Dolby Vision · Atmos"
public func getVersionString(_ media: [PlexMedia]?) -> String? {
    guard let media = media, let m = media.first else { return nil }

    var parts: [String] = []

    // Resolution
    if let width = m.width {
        if width >= 3800 { parts.append("4K") }
        else if width >= 1900 { parts.append("1080p") }
        else if width >= 1200 { parts.append("720p") }
    }

    // HDR (from videoProfile)
    if let videoProfile = m.videoProfile?.lowercased() {
        if videoProfile.contains("dolby vision") || videoProfile.contains("dovi") {
            parts.append("Dolby Vision")
        } else if videoProfile.contains("hdr10+") {
            parts.append("HDR10+")
        } else if videoProfile.contains("hdr") {
            parts.append("HDR")
        }
    }

    // Audio
    if let audioChannels = m.audioChannels {
        if audioChannels >= 8 {
            parts.append("Atmos")
        } else if audioChannels >= 6 {
            parts.append("5.1")
        }
    }

    return parts.isEmpty ? nil : parts.joined(separator: " · ")
}

// MARK: - Supporting Models

public struct PlexMediaContainerResponse<T: Codable>: Codable {
    public let MediaContainer: PlexMediaContainer<T>
}

public struct PlexMediaContainer<T: Codable>: Codable {
    public let size: Int?
    public let totalSize: Int?
    public let offset: Int?
    public let Metadata: [T]?
    public let Directory: [T]?
}

public struct PlexLibrary: Codable, Identifiable {
    public var key: String
    public var title: String
    public let type: String
    public let uuid: String?
    public let agent: String?
    public let scanner: String?

    public var id: String { key }
}

public struct PlexFilterResponse: Codable {
    public let MediaContainer: PlexFilterContainer
}

public struct PlexCollectionResponse: Codable {
    public let MediaContainer: PlexCollectionContainer
}

public struct PlexCollectionContainer: Codable {
    public let size: Int?
    public let Metadata: [PlexCollection]?
    public let Directory: [PlexCollection]?
}

public struct PlexCollection: Codable, Identifiable {
    public var ratingKey: String
    public let key: String?
    public let title: String?
    public var thumb: String?
    public let childCount: Int?
    public let minYear: Int?
    public let maxYear: Int?

    public var id: String { ratingKey }

    enum CodingKeys: String, CodingKey {
        case ratingKey, key, title, thumb, childCount, minYear, maxYear
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        // Handle ratingKey as either String or Int
        if let stringKey = try? container.decode(String.self, forKey: .ratingKey) {
            ratingKey = stringKey
        } else if let intKey = try? container.decode(Int.self, forKey: .ratingKey) {
            ratingKey = String(intKey)
        } else {
            throw DecodingError.dataCorruptedError(forKey: .ratingKey, in: container, debugDescription: "ratingKey is neither String nor Int")
        }

        key = try container.decodeIfPresent(String.self, forKey: .key)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        thumb = try container.decodeIfPresent(String.self, forKey: .thumb)
        childCount = try container.decodeIfPresent(Int.self, forKey: .childCount)

        // Handle minYear as either Int or String
        if let intYear = try? container.decodeIfPresent(Int.self, forKey: .minYear) {
            minYear = intYear
        } else if let stringYear = try? container.decodeIfPresent(String.self, forKey: .minYear) {
            minYear = Int(stringYear)
        } else {
            minYear = nil
        }

        // Handle maxYear as either Int or String
        if let intYear = try? container.decodeIfPresent(Int.self, forKey: .maxYear) {
            maxYear = intYear
        } else if let stringYear = try? container.decodeIfPresent(String.self, forKey: .maxYear) {
            maxYear = Int(stringYear)
        } else {
            maxYear = nil
        }
    }
}

public struct PlexFilterContainer: Codable {
    public let size: Int?
    public let Directory: [PlexFilterOption]?
}

public struct PlexFilterOption: Codable, Identifiable {
    public let key: String
    public let title: String
    public let fastKey: String?

    public var id: String { key }
}

public struct PlexLibraryItemsResult {
    public let items: [PlexMediaItem]
    public let size: Int
    public let totalSize: Int
    public let offset: Int
}

public struct PlexMediaItem: Codable, Identifiable {
    public var ratingKey: String?
    public let key: String?
    public let type: String?
    public let title: String?
    public let summary: String?
    public let year: Int?
    public var thumb: String?
    public var art: String?
    public let duration: Int?
    public var viewOffset: Int?
    public var viewCount: Int?
    public let contentRating: String?
    public let originallyAvailableAt: String?
    public var lastViewedAt: Int?  // Unix timestamp of when item was last watched

    // Ratings from Plex (IMDb, Rotten Tomatoes)
    public let Rating: [PlexRatingEntry]?
    public let rating: Double?           // IMDb rating (fallback)
    public let audienceRating: Double?   // RT Audience rating (fallback)

    // TV specific
    public let grandparentTitle: String?
    public var grandparentThumb: String?
    public var grandparentArt: String?
    public var grandparentRatingKey: String?
    public let parentTitle: String?
    public var parentRatingKey: String?
    public let parentIndex: Int?
    public let index: Int?
    public let leafCount: Int?
    public let viewedLeafCount: Int?

    // Media/Parts (for playback)
    public let Media: [PlexMedia]?
    public let Guid: [PlexGuid]?
    public let Genre: [PlexTag]?
    public let Role: [PlexRole]?
    public let Marker: [PlexMarker]?
    public let Collection: [PlexTag]?
    public let studio: String?
    /// Top-level GUID. For legacy agents this carries the external id
    /// (`com.plexapp.agents.imdb://tt…`, `com.plexapp.agents.themoviedb://…`,
    /// `com.plexapp.agents.thetvdb://…`); for the new agents it is `plex://…`.
    public let guid: String?
    /// An episode's show and season guids (`plex://show/…`), for matching the same episode on another server.
    public let grandparentGuid: String?
    public let parentGuid: String?
    /// A film's edition ("Extended", "Director's Cut"), when the library names one.
    public let editionTitle: String?
    /// Unix time the item was added to its library.
    public let addedAt: Int?

    public var id: String { ratingKey ?? key ?? UUID().uuidString }

    public var guids: [String] {
        (Guid ?? []).compactMap { $0.id }
    }

    /// `guids` plus the top-level legacy-agent `guid`, for external-id matching.
    /// (`guids` itself is unchanged so Continue Watching de-duplication keeps its keys.)
    public var externalGuids: [String] {
        var all = guids
        if let guid, !guid.isEmpty, !guid.hasPrefix("plex://"), !all.contains(guid) {
            all.append(guid)
        }
        return all
    }

    public var genres: [PlexTag] {
        Genre ?? []
    }

    public var roles: [PlexRole] {
        Role ?? []
    }

    public var media: [PlexMedia] {
        Media ?? []
    }

    public var ratings: [PlexRatingEntry] {
        Rating ?? []
    }

    public var collections: [PlexTag] {
        Collection ?? []
    }
}

public struct PlexRatingEntry: Codable {
    public let image: String?
    public let value: Double?
    public let type: String?
}

public struct PlexMedia: Codable {
    public let id: String?  // Can be Int or String from different Plex APIs
    public let duration: Int?
    public let bitrate: Int?
    public let width: Int?
    public let height: Int?
    public let aspectRatio: Double?
    public let videoCodec: String?
    public let videoProfile: String?
    public let audioCodec: String?
    public let audioProfile: String?
    public let audioChannels: Int?
    public let container: String?
    public let editionTitle: String?  // e.g., "Theatrical Cut", "Director's Cut"
    public let Part: [PlexPart]?

    // Custom decoder to handle both Int and String for id
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        if let stringId = try? container.decode(String.self, forKey: .id) {
            id = stringId
        } else if let intId = try? container.decode(Int.self, forKey: .id) {
            id = String(intId)
        } else {
            id = nil
        }

        duration = try container.decodeIfPresent(Int.self, forKey: .duration)
        bitrate = try container.decodeIfPresent(Int.self, forKey: .bitrate)
        width = try container.decodeIfPresent(Int.self, forKey: .width)
        height = try container.decodeIfPresent(Int.self, forKey: .height)
        aspectRatio = try container.decodeIfPresent(Double.self, forKey: .aspectRatio)
        videoCodec = try container.decodeIfPresent(String.self, forKey: .videoCodec)
        videoProfile = try container.decodeIfPresent(String.self, forKey: .videoProfile)
        audioCodec = try container.decodeIfPresent(String.self, forKey: .audioCodec)
        audioProfile = try container.decodeIfPresent(String.self, forKey: .audioProfile)
        audioChannels = try container.decodeIfPresent(Int.self, forKey: .audioChannels)
        self.container = try container.decodeIfPresent(String.self, forKey: .container)
        editionTitle = try container.decodeIfPresent(String.self, forKey: .editionTitle)
        Part = try container.decodeIfPresent([PlexPart].self, forKey: .Part)
    }

    enum CodingKeys: String, CodingKey {
        case id, duration, bitrate, width, height, aspectRatio
        case videoCodec, videoProfile, audioCodec, audioProfile, audioChannels
        case container, editionTitle, Part
    }

    public var parts: [PlexPart] {
        Part ?? []
    }
}

public struct PlexPart: Codable {
    public let id: String?  // Can be Int or String from different Plex APIs
    public let key: String?
    public let duration: Int?
    public let file: String?
    public let size: Int?
    public let container: String?
    public let Stream: [PlexStream]?

    // Custom decoder to handle both Int and String for id
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        // Try String first, then Int
        if let stringId = try? container.decode(String.self, forKey: .id) {
            id = stringId
        } else if let intId = try? container.decode(Int.self, forKey: .id) {
            id = String(intId)
        } else {
            id = nil
        }

        key = try container.decodeIfPresent(String.self, forKey: .key)
        duration = try container.decodeIfPresent(Int.self, forKey: .duration)
        file = try container.decodeIfPresent(String.self, forKey: .file)
        size = try container.decodeIfPresent(Int.self, forKey: .size)
        self.container = try container.decodeIfPresent(String.self, forKey: .container)
        Stream = try container.decodeIfPresent([PlexStream].self, forKey: .Stream)
    }

    enum CodingKeys: String, CodingKey {
        case id, key, duration, file, size, container, Stream
    }
}

public struct PlexStream: Codable {
    public let id: String?  // Can be Int or String from different Plex APIs
    public let streamType: Int?
    public let index: Int?
    public let selected: Bool?
    public let isDefault: Bool?
    public let forced: Bool?
    public let title: String?
    public let displayTitle: String?
    public let language: String?
    public let languageTag: String?
    public let codec: String?

    // Custom decoder to handle both Int and String for id
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)

        if let stringId = try? container.decode(String.self, forKey: .id) {
            id = stringId
        } else if let intId = try? container.decode(Int.self, forKey: .id) {
            id = String(intId)
        } else {
            id = nil
        }

        streamType = try container.decodeIfPresent(Int.self, forKey: .streamType)
        index = try container.decodeIfPresent(Int.self, forKey: .index)
        selected = try container.decodeIfPresent(Bool.self, forKey: .selected)
        isDefault = try container.decodeIfPresent(Bool.self, forKey: .isDefault)
        forced = try container.decodeIfPresent(Bool.self, forKey: .forced)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        displayTitle = try container.decodeIfPresent(String.self, forKey: .displayTitle)
        language = try container.decodeIfPresent(String.self, forKey: .language)
        languageTag = try container.decodeIfPresent(String.self, forKey: .languageTag)
        codec = try container.decodeIfPresent(String.self, forKey: .codec)
    }

    enum CodingKeys: String, CodingKey {
        case id, streamType, index, selected, forced, title, displayTitle, language, languageTag, codec
        case isDefault = "default"
    }
}

public struct PlexGuid: Codable {
    public let id: String?
}

public struct PlexTag: Codable {
    public let tag: String
}

public struct PlexRole: Codable {
    public let tag: String
    public let thumb: String?
}

public struct PlexMarker: Codable {
    public let id: Int?           // Plex API returns Int, not String
    public let type: String?
    public let startTimeOffset: Int?
    public let endTimeOffset: Int?
}

public struct TranscodeOptions {
    public let maxVideoBitrate: Int
    public let videoResolution: String
    public let `protocol`: String
    public let sessionId: String?
    public let directStream: Bool

    public init(
        maxVideoBitrate: Int = 20000,
        videoResolution: String = "1920x1080",
        protocol: String = "hls",
        sessionId: String? = nil,
        directStream: Bool = false
    ) {
        self.maxVideoBitrate = maxVideoBitrate
        self.videoResolution = videoResolution
        self.protocol = `protocol`
        self.sessionId = sessionId
        self.directStream = directStream
    }
}

public struct TranscodeResult {
    public let url: String
    public let startUrl: String
    public let sessionUrl: String
    public let sessionId: String
}

// MARK: - UltraBlur Models

public struct PlexUltraBlurColors: Codable {
    public let topLeft: String
    public let topRight: String
    public let bottomRight: String
    public let bottomLeft: String
}

public struct PlexUltraBlurResponse: Codable {
    public let MediaContainer: PlexUltraBlurMediaContainer
}

public struct PlexUltraBlurMediaContainer: Codable {
    public let UltraBlurColors: [PlexUltraBlurColors]?
}

// MARK: - Errors

public enum PlexServerError: Error, LocalizedError {
    case invalidURL
    case invalidResponse
    case httpError(statusCode: Int)
    case notFound

    public var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Invalid URL"
        case .invalidResponse:
            return "Invalid response from server"
        case .httpError(let statusCode):
            return "HTTP error: \(statusCode)"
        case .notFound:
            return "Item not found"
        }
    }
}
