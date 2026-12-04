//
//  StageStremioShims.swift
//  FlixorTV
//
//  What the Mac's Stremio files (compiled in from Stage/Shared/Stremio) expect
//  from the rest of the Mac app, on tvOS: the Stremio settings and their
//  storage, the playback route types, and the resolver that turns a title into
//  an addon request. Keys and defaults are the Mac's, so behaviour matches.
//

import Combine
import FlixorKit
import Foundation

// MARK: - Bundled defaults

/// The Mac's `BundledDefaults` (App/FlixorMacApp.swift), for the one value the
/// Stremio files read. The Apple TV app bundles no add-ons.
enum BundledDefaults {
    static let stremioAddons: [String] = {
        let raw = Bundle.main.object(forInfoDictionaryKey: "FlixorBundledStremioAddons") as? String ?? ""
        return raw.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "\n" }).map(String.init).filter { !$0.isEmpty }
    }()

    /// MyBluray and FlixPatrol values of a friends-and-family build (the Mac's
    /// Info.plist keys); empty in every other build. Added by worker details.
    static let myblurayApiKey = integrationValue("FlixorBundledMyBlurayKey")

    static let flixPatrol: FlixPatrolSource? = {
        let url = FlixPatrolSource.normalizedURL(integrationValue("FlixorBundledFlixPatrolURL"))
        let key = integrationValue("FlixorBundledFlixPatrolKey")
        guard !url.isEmpty, !key.isEmpty else { return nil }
        return FlixPatrolSource(url: url, key: key)
    }()

    private static func integrationValue(_ key: String) -> String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.hasPrefix("$(") ? "" : raw
    }
}

// MARK: - Stored settings (the Mac's keys, profile-scoped)

extension UserDefaults {
    private enum StremioKeys {
        static let playbackEnabled = "stremioPlaybackEnabled"
        static let autoPlayBestSource = "stremioAutoPlayBestSource"
        static let showOnTmdbDetails = "stremioShowOnTmdbDetails"
        static let preferCachedSourceResume = "stremioPreferCachedSourceResume"
        static let subtitleAddonsEnabled = "stremioSubtitleAddonsEnabled"
        static let unsupportedSourceVisibility = "stremioUnsupportedSourceVisibility"
        static let stremioAddons = "stremioAddons"
        static let stremioAddonOrder = "stremioAddonOrder"
        static let stremioStreamCache = "stremioStreamCache"
        static let stremioResumeStates = "stremioResumeStates"
        static let stremioRemovedDefaultAddons = "stremioRemovedDefaultAddons"
    }

    private func decoded<T: Decodable>(_ type: T.Type, _ key: String) -> T? {
        guard let data = data(forKey: profileKey(key)) else { return nil }
        return try? JSONDecoder().decode(T.self, from: data)
    }

    private func store<T: Encodable>(_ value: T, _ key: String) {
        guard let data = try? JSONEncoder().encode(value) else { return }
        set(data, forKey: profileKey(key))
    }

    var stremioPlaybackEnabled: Bool {
        get { object(forKey: profileKey(StremioKeys.playbackEnabled)) as? Bool ?? !BundledDefaults.stremioAddons.isEmpty }
        set { set(newValue, forKey: profileKey(StremioKeys.playbackEnabled)) }
    }

    var stremioAutoPlayBestSource: Bool {
        get { bool(forKey: profileKey(StremioKeys.autoPlayBestSource)) }
        set { set(newValue, forKey: profileKey(StremioKeys.autoPlayBestSource)) }
    }

    var stremioShowOnTmdbDetails: Bool {
        get { object(forKey: profileKey(StremioKeys.showOnTmdbDetails)) as? Bool ?? true }
        set { set(newValue, forKey: profileKey(StremioKeys.showOnTmdbDetails)) }
    }

    var stremioPreferCachedSourceResume: Bool {
        get { object(forKey: profileKey(StremioKeys.preferCachedSourceResume)) as? Bool ?? true }
        set { set(newValue, forKey: profileKey(StremioKeys.preferCachedSourceResume)) }
    }

    var stremioSubtitleAddonsEnabled: Bool {
        get { object(forKey: profileKey(StremioKeys.subtitleAddonsEnabled)) as? Bool ?? true }
        set { set(newValue, forKey: profileKey(StremioKeys.subtitleAddonsEnabled)) }
    }

    var stremioUnsupportedSourceVisibility: StremioUnsupportedSourceVisibility {
        get {
            string(forKey: profileKey(StremioKeys.unsupportedSourceVisibility))
                .flatMap(StremioUnsupportedSourceVisibility.init(rawValue:)) ?? .showDisabled
        }
        set { set(newValue.rawValue, forKey: profileKey(StremioKeys.unsupportedSourceVisibility)) }
    }

    /// The Mac's "Search Addon Catalogs": merge addon catalog results into Search. Defaults on.
    var stremioCatalogSearchEnabled: Bool {
        get { object(forKey: profileKey("stremioCatalogSearchEnabled")) as? Bool ?? true }
        set { set(newValue, forKey: profileKey("stremioCatalogSearchEnabled")) }
    }

    /// Writes the Mac's "Addon Posters" key that Home reads (`stageStremioUseAddonPosters`).
    func stageSetStremioUseAddonPosters(_ value: Bool) {
        set(value, forKey: profileKey("stremioUseAddonPosters"))
    }

    func getStremioAddons() -> [StremioAddonManifest] { decoded([StremioAddonManifest].self, StremioKeys.stremioAddons) ?? [] }
    func setStremioAddons(_ addons: [StremioAddonManifest]) { store(addons, StremioKeys.stremioAddons) }

    func getStremioAddonOrder() -> [String] { decoded([String].self, StremioKeys.stremioAddonOrder) ?? [] }
    func setStremioAddonOrder(_ order: [String]) { store(order, StremioKeys.stremioAddonOrder) }

    func getStremioStreamCache() -> [String: CachedPlaybackSource] {
        decoded([String: CachedPlaybackSource].self, StremioKeys.stremioStreamCache) ?? [:]
    }
    func setStremioStreamCache(_ cache: [String: CachedPlaybackSource]) { store(cache, StremioKeys.stremioStreamCache) }

    func getStremioResumeStates() -> [String: ResumeState] {
        decoded([String: ResumeState].self, StremioKeys.stremioResumeStates) ?? [:]
    }
    func setStremioResumeStates(_ states: [String: ResumeState]) { store(states, StremioKeys.stremioResumeStates) }

    func getRemovedStremioDefaultAddons() -> [String] { decoded([String].self, StremioKeys.stremioRemovedDefaultAddons) ?? [] }
    func setRemovedStremioDefaultAddons(_ addonIds: [String]) { store(addonIds, StremioKeys.stremioRemovedDefaultAddons) }
}

/// The part of the Mac's `ProfileSettings` the Stremio files read. Everything
/// else about a profile stays in `TVProfileSettings`.
@MainActor
final class ProfileSettings: ObservableObject {
    static let shared = ProfileSettings()

    private let defaults = UserDefaults.standard

    @Published var stremioPlaybackEnabled: Bool { didSet { defaults.stremioPlaybackEnabled = stremioPlaybackEnabled } }
    @Published var stremioAutoPlayBestSource: Bool { didSet { defaults.stremioAutoPlayBestSource = stremioAutoPlayBestSource } }
    @Published var stremioShowOnTmdbDetails: Bool { didSet { defaults.stremioShowOnTmdbDetails = stremioShowOnTmdbDetails } }
    @Published var stremioPreferCachedSourceResume: Bool { didSet { defaults.stremioPreferCachedSourceResume = stremioPreferCachedSourceResume } }
    /// Settings > Stremio > Subtitle Addons: the player offers subtitle addons' results.
    @Published var stremioSubtitleAddonsEnabled: Bool { didSet { defaults.stremioSubtitleAddonsEnabled = stremioSubtitleAddonsEnabled } }
    @Published var stremioUnsupportedSourceVisibility: StremioUnsupportedSourceVisibility {
        didSet { defaults.stremioUnsupportedSourceVisibility = stremioUnsupportedSourceVisibility }
    }

    /// The same switches the rest of the Apple TV app uses for cached sources.
    var useCachedStreams: Bool { TVProfileSettings.shared.useCachedStreams }
    var streamCacheTTL: Int { TVProfileSettings.shared.streamCacheTTL }

    /// The three original rating switches RatingPreferencesStore mirrors (worker details).
    var showIMDbRating: Bool {
        get { TVProfileSettings.shared.showIMDbRating }
        set { TVProfileSettings.shared.showIMDbRating = newValue }
    }
    var showRottenTomatoesCritic: Bool {
        get { TVProfileSettings.shared.showRottenTomatoesCritic }
        set { TVProfileSettings.shared.showRottenTomatoesCritic = newValue }
    }
    var showRottenTomatoesAudience: Bool {
        get { TVProfileSettings.shared.showRottenTomatoesAudience }
        set { TVProfileSettings.shared.showRottenTomatoesAudience = newValue }
    }

    private init() {
        stremioPlaybackEnabled = defaults.stremioPlaybackEnabled
        stremioAutoPlayBestSource = defaults.stremioAutoPlayBestSource
        stremioShowOnTmdbDetails = defaults.stremioShowOnTmdbDetails
        stremioPreferCachedSourceResume = defaults.stremioPreferCachedSourceResume
        stremioSubtitleAddonsEnabled = defaults.stremioSubtitleAddonsEnabled
        stremioUnsupportedSourceVisibility = defaults.stremioUnsupportedSourceVisibility
    }

    /// A profile switch: read that profile's values.
    func reload() {
        stremioPlaybackEnabled = defaults.stremioPlaybackEnabled
        stremioAutoPlayBestSource = defaults.stremioAutoPlayBestSource
        stremioShowOnTmdbDetails = defaults.stremioShowOnTmdbDetails
        stremioPreferCachedSourceResume = defaults.stremioPreferCachedSourceResume
        stremioSubtitleAddonsEnabled = defaults.stremioSubtitleAddonsEnabled
        stremioUnsupportedSourceVisibility = defaults.stremioUnsupportedSourceVisibility
    }
}

// MARK: - Routes (Models/PlayerDestination.swift on the Mac)

enum PlayerDestination: Hashable {
    case plex(MediaItem)
    case stream(StreamPlaybackItem)
}

struct StremioSourcesDestination: Hashable {
    let identity: StremioContentIdentity
    let title: String
    let backdropURL: String?
    let posterURL: String?
    let mediaType: StreamMediaType
    let imdbId: String?
    let tmdbId: Int?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let episodeTitle: String?
    /// Why automatic source selection fell back to this page, shown at the top of it.
    var autoSelectNotice: String? = nil
}

// MARK: - Resolver (Services/Stremio/StremioContentResolver.swift on the Mac)

enum StremioResolverError: String {
    case noStreamAddons = "no_stream_addons"
    case unsupportedID = "unsupported_id"
    case unresolved = "unresolved"
}

struct StremioResolverResult {
    let identity: StremioContentIdentity?
    let error: StremioResolverError?
}

/// Turns a title into the id an addon is asked with. The Mac's rules, fed with
/// plain values instead of its Details view model.
enum StremioContentResolver {
    static func buildContentKey(identity: StremioContentIdentity) -> String {
        if identity.requestType == StremioRequestType.movie.rawValue {
            return "movie:\(identity.baseId)"
        }
        return "series:\(identity.baseId):\(identity.seasonNumber ?? 1):\(identity.episodeNumber ?? 1)"
    }

    /// - Parameters:
    ///   - isMovie: a movie, as opposed to an episode of a show.
    ///   - imdbId: when already known; otherwise looked up from TMDB.
    static func resolve(isMovie: Bool, imdbId: String?, tmdbId: Int?, seasonNumber: Int?, episodeNumber: Int?) async -> StremioResolverResult {
        guard await StremioService.shared.hasStreamProviders() else {
            return StremioResolverResult(identity: nil, error: .noStreamAddons)
        }
        let requestType: StremioRequestType = isMovie ? .movie : .series

        var imdb = imdbId.flatMap { $0.isEmpty ? nil : $0 }
        if imdb == nil, let tmdbId {
            imdb = try? await FlixorCore.shared.tmdb.getExternalIds(mediaType: isMovie ? "movie" : "tv", id: tmdbId).imdbId
        }

        var candidates: [(id: String, source: String)] = []
        if let imdb, !imdb.isEmpty { candidates.append((imdb, imdbId == nil ? "tmdb-external-ids" : "plex-guid")) }
        if let tmdbId { candidates.append(("tmdb:\(tmdbId)", "tmdb")) }
        guard !candidates.isEmpty else { return StremioResolverResult(identity: nil, error: .unresolved) }

        for candidate in candidates where await StremioService.shared.canResolveId(requestType: requestType, contentId: candidate.id) {
            let requestId: String
            if requestType == .series, let seasonNumber, let episodeNumber {
                requestId = "\(candidate.id):\(seasonNumber):\(episodeNumber)"
            } else {
                requestId = candidate.id
            }
            return StremioResolverResult(
                identity: StremioContentIdentity(
                    requestType: requestType.rawValue, baseId: candidate.id, requestId: requestId,
                    imdbId: imdb, tmdbId: tmdbId, seasonNumber: seasonNumber, episodeNumber: episodeNumber, source: candidate.source
                ),
                error: nil
            )
        }
        return StremioResolverResult(identity: nil, error: .unsupportedID)
    }
}

// MARK: - Deadline helper (ViewModels/PlayerViewModel+StreamNextEpisode.swift on the Mac)

/// The task's result, or nil after `limit` seconds. Returns without waiting for the
/// task to end: a request that ignores cancellation can't hold the caller past its deadline.
func awaitResult<T>(of task: Task<T, Never>, within limit: TimeInterval) async -> T? {
    let gate = StremioResultGate<T>()
    return await withCheckedContinuation { continuation in
        gate.continuation = continuation
        Task { gate.finish(await task.value) }
        Task {
            try? await Task.sleep(nanoseconds: UInt64(max(0, limit) * 1_000_000_000))
            gate.finish(nil)
        }
    }
}

/// Resumes its continuation once, with whichever result arrives first.
private final class StremioResultGate<T>: @unchecked Sendable {
    private let lock = NSLock()
    var continuation: CheckedContinuation<T?, Never>?

    func finish(_ value: T?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
