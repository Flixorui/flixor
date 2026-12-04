//
//  PlayerView.swift
//  FlixorTV
//
//  The player for screens outside the Stage shell (the legacy sidebar UI):
//  the Stage player (Stage/Player) behind its own remote surface. The Stage
//  shell pushes StagePlayerController directly (StageNavigator.openPlayer).
//  Also here: Trakt scrobbling and Plex progress reporting, used by both.
//

import Combine
import SwiftUI
import FlixorKit

struct PlayerView: View {
    let item: MediaItem
    @Environment(\.dismiss) private var dismiss
    @StateObject private var host = PlayerViewHost()

    var body: some View {
        Group {
            if let controller = host.controller {
                Button(action: { controller.select() }) {
                    StagePlayerView(controller: controller)
                }
                .buttonStyle(PlayerSurfaceStyle())
                .accessibilityIdentifier("stage.surface")
                .accessibilityValue(controller.focusPlace)
                .onMoveCommand { direction in
                    if let direction = RemoteDirection(direction) { _ = controller.move(direction) }
                }
                .onPlayPauseCommand { controller.playPause() }
                .onExitCommand {
                    if !controller.back() { dismiss() }
                }
            } else {
                Color.black
            }
        }
        .ignoresSafeArea()
        .flixorAppearance()
        .onAppear {
            guard host.controller == nil else { return }
            let controller = StagePlayerController(item: item)
            controller.onLeave = { dismiss() }
            host.controller = controller
            controller.activate()
        }
    }
}

@MainActor
private final class PlayerViewHost: ObservableObject {
    @Published var controller: StagePlayerController? {
        didSet {
            observation = controller?.objectWillChange.sink { [weak self] _ in
                DispatchQueue.main.async { self?.objectWillChange.send() }
            }
        }
    }
    private var observation: AnyCancellable?
}

private struct PlayerSurfaceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

private enum TVResolvedScrobbleMedia {
    case movie(TraktScrobbleMovie)
    case episode(show: TraktScrobbleShow, episode: TraktScrobbleEpisode)
}

private struct TVResolvedPlaybackIdentity {
    let ids: TraktScrobbleIds
    let mediaType: String
    let season: Int?
    let episode: Int?
}

@MainActor
private final class TVTraktIdentityResolver {
    static let shared = TVTraktIdentityResolver()
    private let api = APIClient.shared

    private init() {}

    func resolve(for item: MediaItem) async -> TVResolvedPlaybackIdentity? {
        if let tmdb = parseTMDBId(from: item.id) {
            let ids = TraktScrobbleIds(imdb: nil, tmdb: tmdb, tvdb: nil)
            let mediaType = item.type.lowercased() == "movie" ? "movie" : "show"
            return TVResolvedPlaybackIdentity(
                ids: ids,
                mediaType: mediaType,
                season: item.parentIndex,
                episode: item.index
            )
        }

        guard let ratingKey = parsePlexRatingKey(from: item.id) else { return nil }
        do {
            let full: MediaItemFull = try await api.get("/api/plex/metadata/\(ratingKey)")

            var tmdbId: Int?
            var imdbId: String?
            var tvdbId: Int?

            for guid in full.Guid ?? [] {
                if guid.id.hasPrefix("tmdb://") {
                    tmdbId = Int(guid.id.replacingOccurrences(of: "tmdb://", with: ""))
                } else if guid.id.hasPrefix("imdb://") {
                    imdbId = guid.id.replacingOccurrences(of: "imdb://", with: "")
                } else if guid.id.hasPrefix("tvdb://") {
                    tvdbId = Int(guid.id.replacingOccurrences(of: "tvdb://", with: ""))
                }
            }

            if tmdbId == nil || imdbId == nil || tvdbId == nil {
                if let mainGuid = full.guid {
                    if tmdbId == nil, mainGuid.hasPrefix("com.plexapp.agents.themoviedb://") {
                        let value = mainGuid
                            .replacingOccurrences(of: "com.plexapp.agents.themoviedb://", with: "")
                            .components(separatedBy: "?").first
                        tmdbId = value.flatMap(Int.init)
                    }
                    if imdbId == nil, mainGuid.hasPrefix("com.plexapp.agents.imdb://") {
                        imdbId = mainGuid
                            .replacingOccurrences(of: "com.plexapp.agents.imdb://", with: "")
                            .components(separatedBy: "?").first
                    }
                    if tvdbId == nil, mainGuid.hasPrefix("com.plexapp.agents.thetvdb://") {
                        let value = mainGuid
                            .replacingOccurrences(of: "com.plexapp.agents.thetvdb://", with: "")
                            .components(separatedBy: "/").first
                        tvdbId = value.flatMap(Int.init)
                    }
                }
            }

            guard tmdbId != nil || imdbId != nil || tvdbId != nil else { return nil }
            let ids = TraktScrobbleIds(imdb: imdbId, tmdb: tmdbId, tvdb: tvdbId)
            let mediaType = full.type.lowercased() == "movie" ? "movie" : "show"
            return TVResolvedPlaybackIdentity(
                ids: ids,
                mediaType: mediaType,
                season: full.parentIndex ?? item.parentIndex,
                episode: full.index ?? item.index
            )
        } catch {
            return nil
        }
    }

    private func parsePlexRatingKey(from id: String) -> String? {
        if id.hasPrefix("plex:") {
            let value = String(id.dropFirst("plex:".count))
            return value.isEmpty ? nil : value
        }
        return id.allSatisfy(\.isNumber) ? id : nil
    }

    private func parseTMDBId(from id: String) -> Int? {
        guard id.hasPrefix("tmdb:") else { return nil }
        return Int(id.split(separator: ":").last ?? "")
    }
}

@MainActor
final class TVTraktScrobbler: ObservableObject {
    static let shared = TVTraktScrobbler()

    @Published private(set) var isScrobbling = false
    @Published private(set) var currentTitle: String?

    private var currentMedia: TVResolvedScrobbleMedia?
    private let identityResolver = TVTraktIdentityResolver.shared

    private init() {}

    func startScrobble(for item: MediaItem, initialProgress: Double = 0) async {
        guard FlixorCore.shared.isTraktAuthenticated else { return }
        guard UserDefaults.standard.traktScrobbleEnabled else { return }

        if currentMedia != nil {
            await stopScrobble(progress: initialProgress)
        }

        guard let resolved = await identityResolver.resolve(for: item) else { return }
        let media = buildScrobbleMedia(item: item, resolved: resolved)

        do {
            switch media {
            case .movie(let movie):
                _ = try await FlixorCore.shared.trakt.scrobbleStart(movie: movie, progress: initialProgress)
                currentTitle = movie.title ?? item.title
            case .episode(let show, let episode):
                _ = try await FlixorCore.shared.trakt.scrobbleStart(show: show, episode: episode, progress: initialProgress)
                currentTitle = "\(show.title ?? item.title) S\(episode.season)E\(episode.number)"
            }
            currentMedia = media
            isScrobbling = true
        } catch {
            #if DEBUG
            print("⚠️ [TVTraktScrobbler] start failed: \(error)")
            #endif
        }
    }

    func pauseScrobble(progress: Double) async {
        guard isScrobbling, let media = currentMedia else { return }
        do {
            switch media {
            case .movie(let movie):
                _ = try await FlixorCore.shared.trakt.scrobblePause(movie: movie, progress: progress)
            case .episode(let show, let episode):
                _ = try await FlixorCore.shared.trakt.scrobblePause(show: show, episode: episode, progress: progress)
            }
        } catch {
            #if DEBUG
            print("⚠️ [TVTraktScrobbler] pause failed: \(error)")
            #endif
        }
    }

    func resumeScrobble(progress: Double) async {
        guard let media = currentMedia else { return }
        do {
            switch media {
            case .movie(let movie):
                _ = try await FlixorCore.shared.trakt.scrobbleStart(movie: movie, progress: progress)
            case .episode(let show, let episode):
                _ = try await FlixorCore.shared.trakt.scrobbleStart(show: show, episode: episode, progress: progress)
            }
            isScrobbling = true
        } catch {
            #if DEBUG
            print("⚠️ [TVTraktScrobbler] resume failed: \(error)")
            #endif
        }
    }

    func stopScrobble(progress: Double? = nil) async {
        guard let media = currentMedia else { return }
        let finalProgress = progress ?? 0
        do {
            switch media {
            case .movie(let movie):
                _ = try await FlixorCore.shared.trakt.scrobbleStop(movie: movie, progress: finalProgress)
            case .episode(let show, let episode):
                _ = try await FlixorCore.shared.trakt.scrobbleStop(show: show, episode: episode, progress: finalProgress)
            }
        } catch {
            #if DEBUG
            print("⚠️ [TVTraktScrobbler] stop failed: \(error)")
            #endif
        }
        currentMedia = nil
        currentTitle = nil
        isScrobbling = false
    }

    private func buildScrobbleMedia(item: MediaItem, resolved: TVResolvedPlaybackIdentity) -> TVResolvedScrobbleMedia {
        if resolved.mediaType == "movie" {
            return .movie(
                TraktScrobbleMovie(
                    title: item.title,
                    year: item.year,
                    ids: resolved.ids
                )
            )
        }

        let show = TraktScrobbleShow(
            title: item.grandparentTitle ?? item.title,
            year: item.year,
            ids: resolved.ids
        )
        let episode = TraktScrobbleEpisode(
            season: resolved.season ?? item.parentIndex ?? 1,
            number: resolved.episode ?? item.index ?? 1,
            title: item.title
        )
        return .episode(show: show, episode: episode)
    }
}

@MainActor
final class TVTraktSyncCoordinator {
    static let shared = TVTraktSyncCoordinator()
    private let identityResolver = TVTraktIdentityResolver.shared

    private init() {}

    func markWatchedIfNeeded(item: MediaItem) async {
        guard UserDefaults.standard.traktAutoSyncWatched else { return }
        guard FlixorCore.shared.isTraktAuthenticated else { return }

        guard let resolved = await identityResolver.resolve(for: item) else { return }
        do {
            if resolved.mediaType == "movie" {
                try await FlixorCore.shared.trakt.markMovieWatched(
                    tmdbId: resolved.ids.tmdb,
                    imdbId: resolved.ids.imdb
                )
            } else {
                try await FlixorCore.shared.trakt.markEpisodeWatched(
                    showTmdbId: resolved.ids.tmdb,
                    showImdbId: resolved.ids.imdb,
                    season: resolved.season ?? item.parentIndex ?? 1,
                    episode: resolved.episode ?? item.index ?? 1
                )
            }
        } catch {
            #if DEBUG
            print("⚠️ [TVTraktSync] mark watched failed: \(error)")
            #endif
        }
    }

    @discardableResult
    func addToWatchlistIfEnabled(tmdbId: Int, mediaType: String) async -> Bool {
        guard UserDefaults.standard.traktSyncWatchlist else { return false }
        guard FlixorCore.shared.isTraktAuthenticated else { return false }
        do {
            try await FlixorCore.shared.trakt.addToWatchlist(tmdbId: tmdbId, type: mediaType)
            return true
        } catch {
            #if DEBUG
            print("⚠️ [TVTraktSync] add watchlist failed: \(error)")
            #endif
            return false
        }
    }

    @discardableResult
    func removeFromWatchlistIfEnabled(tmdbId: Int, mediaType: String) async -> Bool {
        guard UserDefaults.standard.traktSyncWatchlist else { return false }
        guard FlixorCore.shared.isTraktAuthenticated else { return false }
        do {
            if mediaType == "show" || mediaType == "tv" {
                try await FlixorCore.shared.trakt.removeShowFromWatchlist(tmdbId: tmdbId)
            } else {
                try await FlixorCore.shared.trakt.removeMovieFromWatchlist(tmdbId: tmdbId)
            }
            return true
        } catch {
            #if DEBUG
            print("⚠️ [TVTraktSync] remove watchlist failed: \(error)")
            #endif
            return false
        }
    }

    @discardableResult
    func rateIfEnabled(mediaType: String, tmdbId: Int?, imdbId: String?, rating: Int) async -> Bool {
        guard UserDefaults.standard.traktSyncRatings else { return false }
        guard FlixorCore.shared.isTraktAuthenticated else { return false }
        do {
            if mediaType == "tv" || mediaType == "show" {
                try await FlixorCore.shared.trakt.rateShow(tmdbId: tmdbId, imdbId: imdbId, rating: rating)
            } else {
                try await FlixorCore.shared.trakt.rateMovie(tmdbId: tmdbId, imdbId: imdbId, rating: rating)
            }
            return true
        } catch {
            #if DEBUG
            print("⚠️ [TVTraktSync] rating sync failed: \(error)")
            #endif
            return false
        }
    }
}

actor TVPlaybackProgressReporter {
    private var lastSentAt: Date?
    private var lastPayloadHash: String?
    private let minimumInterval: TimeInterval = 10

    func reportIfNeeded(
        ratingKey: String?,
        currentTime: Double,
        duration: Double,
        state: String
    ) async {
        guard let ratingKey, !ratingKey.isEmpty else { return }
        guard duration > 0 else { return }

        let now = Date()
        let hash = "\(ratingKey)|\(Int(currentTime))|\(Int(duration))|\(state)"
        let elapsed = now.timeIntervalSince(lastSentAt ?? .distantPast)
        if elapsed < minimumInterval, hash == lastPayloadHash {
            return
        }
        if elapsed < minimumInterval, state == "playing" {
            return
        }

        await send(
            ratingKey: ratingKey,
            currentTime: currentTime,
            duration: duration,
            state: state
        )
    }

    func flush(
        ratingKey: String?,
        currentTime: Double,
        duration: Double,
        state: String
    ) async {
        guard let ratingKey, !ratingKey.isEmpty else { return }
        await send(
            ratingKey: ratingKey,
            currentTime: currentTime,
            duration: duration,
            state: state
        )
    }

    private func send(
        ratingKey: String,
        currentTime: Double,
        duration: Double,
        state: String
    ) async {
        let payload = TVPlexProgressPayload(
            ratingKey: ratingKey,
            time: Int(max(currentTime, 0) * 1000),
            duration: Int(max(duration, 0) * 1000),
            state: state
        )
        do {
            let _: EmptyResponse = try await APIClient.shared.post("/api/plex/progress", body: payload)
            lastSentAt = Date()
            lastPayloadHash = "\(ratingKey)|\(payload.time)|\(payload.duration)|\(state)"
        } catch {
            #if DEBUG
            print("⚠️ [TVProgress] report failed: \(error)")
            #endif
        }
    }
}

private struct TVPlexProgressPayload: Codable {
    let ratingKey: String
    let time: Int
    let duration: Int
    let state: String
}
