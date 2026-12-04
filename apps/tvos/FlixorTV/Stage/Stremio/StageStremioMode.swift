//
//  StageStremioMode.swift
//  FlixorTV
//
//  Stremio-only mode on the Apple TV: the Mac's app mode (Models/AppMode.swift,
//  shared at Stage/Shared/AppMode.swift). With no Plex account, discovery comes
//  from TMDB and Trakt, streams from Stremio addons, and Continue Watching and
//  My List are kept on this Apple TV (the Mac's LocalLibraryStore). An unset
//  mode means Plex: existing installs never chose one.
//
//  This file holds what the other screens call into: which top bar tabs exist,
//  My List kept locally, the watch history the player feeds, and the Plex
//  pane's mode rows. The chooser is StageWelcome.swift.
//
//  DEBUG launch arguments:
//    -stageNoPlex       start as if never signed in to Plex: the stored session
//                       is not restored (nothing is signed out), for the chooser.
//    -appMode stremio   (UserDefaults argument) run in Stremio-only mode for
//                       this launch without storing it.
//

import FlixorKit
import SwiftUI

enum StageAppMode {
    /// `-stageNoPlex` (DEBUG): skip restoring the stored Plex session.
    static var skipsStoredPlexSession: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-stageNoPlex")
        #else
        return false
        #endif
    }

    /// Library browses Plex libraries, so it leaves the top bar without Plex
    /// (the Mac shows its collections there; the Apple TV has none).
    @MainActor
    static func showsBarItem(_ item: StageShell.BarItem) -> Bool {
        item != .library || !AppModeStore.shared.isStremioOnly
    }

    /// The Mac's launch rule: an install with no stored mode and a live Plex
    /// session is in Plex mode.
    @MainActor
    static func adoptPlexModeIfSignedIn() {
        if AppModeStore.shared.mode == nil, FlixorCore.shared.isPlexAuthenticated {
            AppModeStore.shared.select(.plex)
        }
    }

    /// Plex sign-in finished: from Stremio-only that connects Plex (PlexServersView on the Mac).
    @MainActor
    static func plexSignInCompleted() {
        if FlixorCore.shared.isPlexAuthenticated { AppModeStore.shared.select(.plex) }
    }
}

// MARK: - My List kept on this Apple TV

/// My List in Stremio-only mode (WatchlistButton and MyListViewModel on the Mac).
enum StageLocalMyList {
    /// The id My List and Details agree on: `tmdb:movie:603`, `tmdb:tv:1399`.
    static func canonicalID(tmdbId: String?, imdbId: String?, isShow: Bool) -> String? {
        if let tmdbId, !tmdbId.isEmpty { return "tmdb:\(isShow ? "tv" : "movie"):\(tmdbId)" }
        if let imdbId, !imdbId.isEmpty { return "imdb:\(imdbId)" }
        return nil
    }

    @MainActor
    static func add(title: String, isShow: Bool, tmdbId: String?, imdbId: String?, year: String?, posterURL: URL?) async -> Bool {
        guard let id = canonicalID(tmdbId: tmdbId, imdbId: imdbId, isShow: isShow) else { return false }
        await LocalLibraryStore.shared.addToWatchlist(LocalWatchlistEntry(
            id: id, title: title.isEmpty ? "Untitled" : title, type: isShow ? "show" : "movie",
            posterURL: posterURL?.absoluteString, backdropURL: nil, year: year.flatMap { Int($0.prefix(4)) },
            imdbId: imdbId, tmdbId: tmdbId.flatMap(Int.init), addedAt: Date()
        ))
        TVWatchlistController.shared.registerAdd(id: id)
        return true
    }

    /// Removes every id the title goes by. True when one was on the list.
    @MainActor
    static func remove(ids: [String]) async -> Bool {
        let store = LocalLibraryStore.shared
        var removed = false
        for id in ids {
            guard await store.isInWatchlist(id: id) else { continue }
            await store.removeFromWatchlist(id: id)
            TVWatchlistController.shared.registerRemove(id: id)
            removed = true
        }
        return removed
    }

    /// My List's entries, newest first (MyListViewModel.fetchLocalWatchlist on the Mac).
    @MainActor
    static func items() async -> [TVMyListViewModel.WatchlistItem] {
        await LocalLibraryStore.shared.watchlist().map { entry in
            TVMyListViewModel.WatchlistItem(
                id: entry.id,
                title: entry.title,
                year: entry.year.map(String.init),
                imageURL: entry.posterURL.flatMap(URL.init(string:)),
                plexThumb: entry.posterURL,
                overview: nil,
                mediaType: entry.type == "movie" ? .movie : .show,
                source: .local,
                dateAdded: entry.addedAt,
                runtimeMinutes: nil,
                genres: [],
                plexRatingKey: nil,
                plexGuid: nil,
                tmdbId: entry.tmdbId.map(String.init),
                imdbId: entry.imdbId
            )
        }
    }
}

// MARK: - Watch history (Continue Watching without Plex)

enum StageStreamHistory {
    /// Addon playback ended or paused: the Mac records it in the local watch
    /// history whatever the mode (PlayerViewModel+Progress), which is what
    /// Continue Watching shows in Stremio-only mode.
    static func record(_ stream: StreamPlaybackItem, positionMs: Int, durationMs: Int) {
        Task { await LocalLibraryStore.shared.recordProgress(for: stream, positionMs: positionMs, durationMs: durationMs, force: true) }
    }
}

// MARK: - Settings > Plex

extension StageSettingsController {
    /// Settings > Plex in Stremio-only mode: Plex is optional (PlexServersView on the Mac).
    var stremioOnlyPlexPane: [StageSettingSection]? {
        guard AppModeStore.shared.isStremioOnly, !FlixorCore.shared.isPlexAuthenticated else { return nil }
        return [StageSettingSection(
            title: "Account",
            note: "Optional. Connect a Plex account to add your own library alongside Stremio.",
            items: [
                StageSetting(id: "plex.status", title: "Not Connected", subtitle: "Flixor is running as a Stremio app", kind: .info("")),
                StageSetting(id: "plex.connect", title: "Connect Plex", subtitle: "Shows a code to enter at plex.tv/link",
                             kind: .action { [weak self] in self?.startLinking?() }),
            ]
        )]
    }

    /// Panes about Plex-only screens in Stremio-only mode: Library is not in
    /// the top bar, so its pane says why instead of showing settings for it.
    func stremioOnlySections(for paneID: String) -> [StageSettingSection]? {
        guard AppModeStore.shared.isStremioOnly, paneID == "library" else { return nil }
        return [StageSettingSection(
            title: "Library",
            note: "Library is hidden because it needs a Plex server. Connect Plex in Settings → Plex to show it.",
            items: [StageSetting(id: "library.hidden", title: "Connect Plex", subtitle: "Shows a code to enter at plex.tv/link",
                                 kind: .action { [weak self] in self?.startLinking?() })]
        )]
    }

    /// Signed in to Plex: switching to Stremio-only keeps every setting; signing out resets them.
    var plexModeSections: [StageSettingSection] {
        guard !AppModeStore.shared.isStremioOnly, FlixorCore.shared.isPlexAuthenticated else { return [] }
        return [StageSettingSection(title: "Mode", note: nil, items: [
            StageSetting(
                id: "plex.stremioOnly", title: "Use Stremio Only",
                subtitle: "Disconnect Plex and run Flixor as a Stremio app. Your settings are kept.",
                kind: .action { [weak self] in self?.confirmStremioOnly() }
            ),
        ])]
    }

    private func confirmStremioOnly() {
        // Cancel comes first, so a stray Select changes nothing.
        navigator?.pick(title: "Use Stremio Only", options: ["Cancel", "Disconnect Plex and Switch"], selected: nil) { [weak self] index in
            guard index == 1 else { return }
            self?.plexMessage = "Switching to Stremio only…"
            self?.refresh()
            Task {
                await SessionManager.shared.disconnectPlex()
                self?.servers = []
                self?.plexMessage = nil
                self?.refresh()
            }
        }
    }
}
