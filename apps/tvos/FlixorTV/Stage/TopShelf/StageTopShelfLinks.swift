//
//  StageTopShelfLinks.swift
//  FlixorTV
//
//  Opens the Top Shelf's deep links: `flixor://play?id=…&type=…` starts the
//  title the way Home's Continue Watching does (a Plex title plays from its
//  resume point, refreshed from the server; anything else, and everything in
//  Stremio-only mode, opens Details and its sources), `flixor://details?…`
//  opens Details. A link that arrives before the new UI is on screen (cold
//  launch) waits for it. A title that cannot be found shows a toast.
//

import Combine
import FlixorKit
import Foundation

@MainActor
final class StageTopShelfLinks {
    static let shared = StageTopShelfLinks()

    private weak var shell: StageShell?
    private var pending: URL?
    private var stackObservation: AnyCancellable?
    private var attachedAt = Date.distantPast
    #if DEBUG
    /// What `-topShelfDryRun` would have played (also written to the app's defaults for the UI tests).
    static var lastDryRun: String? {
        didSet { UserDefaults.standard.set(lastDryRun, forKey: "stage.debug.topShelfDryRun") }
    }
    #endif

    /// From `.onOpenURL` at the app root.
    func open(_ url: URL) {
        guard url.scheme == TopShelfSnapshot.scheme else { return }
        let action = url.host ?? "-"
        let type = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "type" }?.value ?? "-"
        print("[TopShelf] link received: \(action) \(type)\(shell == nil ? " (waiting for Home)" : "")")
        pending = url
        route()
    }

    /// The new UI is on screen (StageShellView.onAppear).
    func attach(_ shell: StageShell) {
        self.shell = shell
        attachedAt = Date()
        observePlayer(shell)
        #if DEBUG
        // UI tests: `-topShelfOpen <link>` opens a link once Home is up.
        if let link = UserDefaults.standard.string(forKey: "topShelfOpen"), let url = URL(string: link), pending == nil {
            pending = url
        }
        #endif
        route()
    }

    private func route() {
        guard let url = pending, let shell else { return }
        pending = nil
        Task { await handle(url, shell: shell) }
    }

    private func handle(_ url: URL, shell: StageShell) async {
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard let id = query.first(where: { $0.name == "id" })?.value, !id.isEmpty,
              let action = url.host, action == "play" || action == "details" else {
            print("[TopShelf] link ignored: not a Flixor title link")
            return
        }
        let type = query.first { $0.name == "type" }?.value ?? "movie"
        // On a cold launch, let Home appear first so a toast or Details is not lost under it.
        let settle = 2 - Date().timeIntervalSince(attachedAt)
        if settle > 0 { try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000)) }
        guard let item = await resolve(id: id, type: type, freshProgress: action == "play") else {
            print("[TopShelf] link: title not found (\(type))")
            shell.navigator.showToast("This title isn't available any more")
            return
        }
        resetNavigation(shell.navigator)
        let home = shell.home
        if action == "play", home.playsDirectly(item) {
            print("[TopShelf] link: play \(type) from \(Int((item.viewOffset ?? 0) / 1000)) s")
            #if DEBUG
            // `-topShelfDryRun YES` (or the defaults key): resolve and report the title, but never start playback.
            if UserDefaults.standard.bool(forKey: "topShelfDryRun") {
                Self.lastDryRun = "play \(item.id) offset=\((item.viewOffset ?? 0) / 1000)"
                shell.navigator.showToast("Top Shelf would play \(StageTopShelf.title(item)) from \((item.viewOffset ?? 0) / 1000) s")
                return
            }
            #endif
            shell.navigator.play(item)
        } else if action == "play" {
            print("[TopShelf] link: play opens Details (\(home.isStremioOnly ? "Stremio-only" : "no Plex file"))")
            home.openContinueWatchingDetails(item)
        } else {
            print("[TopShelf] link: details \(type)")
            shell.navigator.openDetails(item)
        }
    }

    /// The title behind a link: the one the Top Shelf was built from, with a
    /// Plex title's progress refreshed from the server.
    private func resolve(id: String, type: String, freshProgress: Bool) async -> MediaItem? {
        let stored = StageTopShelf.shared.items[id]
        if let key = Self.plexRatingKey(id), !AppModeStore.shared.isStremioOnly {
            if stored == nil || freshProgress, let fresh = await plexMetadata(key) {
                return Self.mediaItem(fresh, id: id, logo: stored?.logo)
            }
            return stored
        }
        if let stored { return stored }
        // A TMDB title Details can load from its id alone.
        if id.hasPrefix("tmdb:") {
            return MediaItem(id: id, title: "", type: type, thumb: nil, art: nil, year: nil, rating: nil, duration: nil,
                             viewOffset: nil, summary: nil, grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil,
                             parentIndex: nil, index: nil)
        }
        return nil
    }

    static func plexRatingKey(_ id: String) -> String? {
        let key = PlexRef.scopedKey(id)
        return PlexRef.isKey(key) ? key : nil
    }

    /// Waits up to 15 s for the title's server to connect on a cold launch (`key` may be a scoped key).
    private func plexMetadata(_ key: String) async -> FlixorKit.PlexMediaItem? {
        for _ in 0..<30 {
            if let target = try? APIClient.shared.plexTarget(key) {
                return (try? await target.service.getMetadata(ratingKey: target.key, bypassCache: true)).map(target.scoped)
            }
            try? await Task.sleep(nanoseconds: 500_000_000)
        }
        return nil
    }

    private static func mediaItem(_ meta: FlixorKit.PlexMediaItem, id: String, logo: String?) -> MediaItem {
        MediaItem(
            id: id, title: meta.title ?? "", type: meta.type ?? "movie", thumb: meta.thumb, art: meta.art, logo: logo,
            year: meta.year, rating: meta.rating, duration: meta.duration, viewOffset: meta.viewOffset, summary: meta.summary,
            grandparentTitle: meta.grandparentTitle, grandparentThumb: meta.grandparentThumb, grandparentArt: meta.grandparentArt,
            parentIndex: meta.parentIndex, index: meta.index, parentRatingKey: meta.parentRatingKey, parentTitle: meta.parentTitle,
            leafCount: meta.leafCount, viewedLeafCount: meta.viewedLeafCount
        )
    }

    /// Back to the tabs: a running player is closed (its progress is sent) first.
    private func resetNavigation(_ navigator: StageNavigator) {
        navigator.dismissOverlay()
        navigator.legacyDetails = nil
        navigator.trailer = nil
        navigator.textEntry = nil
        while let top = navigator.stack.last {
            (top.screen as? StagePlayerController)?.session.close()
            navigator.pop()
        }
    }

    /// After playback, Home's Continue Watching (and so the Top Shelf) is
    /// refreshed once the player has sent its final progress.
    private func observePlayer(_ shell: StageShell) {
        var hadPlayer = false
        stackObservation = shell.navigator.$stack
            .receive(on: RunLoop.main)
            .sink { [weak shell] stack in
                let hasPlayer = stack.contains { $0.screen is StagePlayerController }
                defer { hadPlayer = hasPlayer }
                guard hadPlayer, !hasPlayer, let home = shell?.home else { return }
                Task { @MainActor [weak home] in
                    try? await Task.sleep(nanoseconds: 3_000_000_000)
                    guard let home else { return }
                    if home.isStremioOnly {
                        home.stremioHome.load()
                    } else {
                        await home.viewModel.refreshDynamicHomeSections()
                    }
                }
            }
    }
}
