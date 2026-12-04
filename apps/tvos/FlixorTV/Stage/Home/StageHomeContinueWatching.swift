//
//  StageHomeContinueWatching.swift
//  FlixorTV
//
//  Where Continue Watching gets its items (Settings > Home > Continue Watching
//  > Source), as on the Mac (HomeViewModel.publishContinueWatching): the Plex
//  list, or this device's history in Stremio-only mode, with Trakt's paused
//  items and next episodes folded in by the Mac's TraktContinueWatchingService
//  and ContinueWatchingMerger. Automatic shows the library list while Trakt
//  loads; Trakt Only shows Trakt alone; Plex Only never asks Trakt.
//

import Combine
import FlixorKit
import SwiftUI

/// Trakt's Continue Watching entries for Home, reloaded when the Source changes.
@MainActor
final class StageTraktContinueWatching: ObservableObject {
    static let shared = StageTraktContinueWatching()

    /// Nil until the first load finishes (or when Trakt is not used).
    @Published private(set) var entries: [TraktContinueWatchingEntry]?
    private var loadTask: Task<Void, Never>?

    static var usesTrakt: Bool {
        UserDefaults.standard.continueWatchingSource != .library && FlixorCore.shared.isTraktAuthenticated
    }

    func reload(force: Bool = false) {
        loadTask?.cancel()
        guard Self.usesTrakt else {
            entries = nil
            return
        }
        loadTask = Task { [weak self] in
            if force { await TraktContinueWatchingService.shared.invalidate() }
            let loaded = try? await TraktContinueWatchingService.shared.entries()
            guard let self, !Task.isCancelled else { return }
            // A failed request falls back to the library list, as on the Mac.
            self.entries = loaded ?? []
        }
    }
}

extension StageHomeController {
    /// The Continue Watching items for the Source setting.
    func continueWatchingItems(primary: [MediaItem], activity: [String: Date]) -> [MediaItem] {
        guard StageTraktContinueWatching.usesTrakt else { return primary }
        let source = UserDefaults.standard.continueWatchingSource
        guard let entries = StageTraktContinueWatching.shared.entries else {
            // Still loading: Automatic shows the library list first.
            return source == .automatic ? primary : []
        }
        return ContinueWatchingMerger.merge(
            primary: source == .trakt ? [] : primary,
            activity: activity,
            trakt: entries,
            dismissals: UserDefaults.standard.continueWatchingTraktDismissals
        )
    }

    func reloadTraktContinueWatching(force: Bool = false) {
        StageTraktContinueWatching.shared.reload(force: force)
    }

    /// Follows the Trakt entries and the Source setting.
    func observeContinueWatchingSource() {
        StageTraktContinueWatching.shared.objectWillChange
            .debounce(for: .milliseconds(80), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &homeCancellables)
        NotificationCenter.default.publisher(for: .continueWatchingSourceDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                self?.reloadTraktContinueWatching(force: true)
                self?.rebuild()
            }
            .store(in: &homeCancellables)
        UpcomingEpisodesStore.shared.objectWillChange
            .debounce(for: .milliseconds(120), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &homeCancellables)
    }

    /// A Trakt card resumes through Details: its resume point is handed to
    /// local playback first (HomeViewModel.showItemDetails on the Mac).
    func openContinueWatchingDetails(_ item: MediaItem) {
        guard item.id.hasPrefix("tmdb:"), (item.viewOffset ?? 0) > 0 else {
            navigator?.openDetails(item)
            return
        }
        Task { @MainActor [weak self] in
            await TraktContinueWatchingService.shared.seedResumePoint(for: item)
            self?.navigator?.openDetails(item)
        }
    }
}
