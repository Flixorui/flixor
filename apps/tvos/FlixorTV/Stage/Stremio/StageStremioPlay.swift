//
//  StageStremioPlay.swift
//  FlixorTV
//
//  From a title to a playing addon source, as the Mac does it: resolve the id
//  the addons are asked with, then either open "Choose a Source" or, when Play
//  is set to pick by itself, show "Finding a source…" and start what it picks.
//

import Combine
import FlixorKit
import SwiftUI

/// What Details knows about the title Play was pressed on.
struct StageStremioRequest {
    let title: String
    let isMovie: Bool
    let imdbId: String?
    let tmdbId: Int?
    let seasonNumber: Int?
    let episodeNumber: Int?
    let episodeTitle: String?
    let backdropURL: String?
    let posterURL: String?
}

@MainActor
final class StageStremioLauncher {
    weak var navigator: StageNavigator?

    private var task: Task<Void, Never>?
    private var finding: StageFindingSourceController?
    /// "Choose Source…" was pressed before the title had resolved.
    private var wantsSourcesPage = false
    private var showSourcesNow: (() -> Void)?

    /// - Parameter forcePicker: the sources page regardless of the Play setting.
    func open(_ request: StageStremioRequest, forcePicker: Bool) {
        cancel()
        let action = forcePicker ? StremioPlayAction.showSources : UserDefaults.standard.stremioPlayAction
        if action.isAutomatic { beginFinding(title: request.title) }

        task = Task { [weak self] in
            await StremioService.shared.ensureInitialized(installDefaults: ProfileSettings.shared.stremioPlaybackEnabled)
            let result = await StremioContentResolver.resolve(
                isMovie: request.isMovie, imdbId: request.imdbId, tmdbId: request.tmdbId,
                seasonNumber: request.seasonNumber, episodeNumber: request.episodeNumber
            )
            guard let self, !Task.isCancelled else { return }
            guard let identity = result.identity else {
                self.cancel()
                switch result.error {
                case .noStreamAddons:
                    self.navigator?.showToast("No Stremio addon that provides streams is installed. Add one in Settings > Stremio.")
                case .unsupportedID:
                    self.navigator?.showToast("No installed Stremio addon supports this title.")
                default:
                    self.navigator?.showToast("No Stremio id could be found for this title.")
                }
                return
            }

            let destination = StremioSourcesDestination(
                identity: identity,
                title: request.title,
                backdropURL: request.backdropURL,
                posterURL: request.posterURL,
                mediaType: request.isMovie ? .movie : .episode,
                imdbId: identity.imdbId,
                tmdbId: identity.tmdbId,
                seasonNumber: identity.seasonNumber,
                episodeNumber: identity.episodeNumber,
                episodeTitle: request.episodeTitle
            )
            guard action.isAutomatic, self.finding != nil else {
                if !action.isAutomatic { self.navigator?.openSources(destination) }
                return
            }
            guard !self.wantsSourcesPage else {
                self.cancel()
                self.navigator?.openSources(destination)
                return
            }
            self.showSourcesNow = { [weak self] in self?.navigator?.openSources(destination) }

            let outcome = await StremioSourcesViewModel(destination: destination).findAutomaticSource(action: action)
            guard !Task.isCancelled, self.finding != nil else { return }
            self.endFinding()
            switch outcome {
            case .play(let player):
                if case .stream(let item) = player { self.navigator?.playStream(item) }
            case .showSources(let notice):
                var fallback = destination
                fallback.autoSelectNotice = notice
                self.navigator?.openSources(fallback)
            }
        }
    }

    /// Stops looking and returns to the page as it was.
    func cancel() {
        task?.cancel()
        task = nil
        endFinding()
    }

    private func beginFinding(title: String) {
        let controller = StageFindingSourceController(title: title)
        controller.onChoose = { [weak self] in self?.chooseSourceInstead() }
        controller.onCancel = { [weak self] in self?.cancel() }
        finding = controller
        guard let navigator else { return }
        navigator.present(navigator.pushed(controller, view: AnyView(StageFindingSourceView(controller: controller))))
    }

    private func endFinding() {
        showSourcesNow = nil
        wantsSourcesPage = false
        guard finding != nil else { return }
        finding = nil
        navigator?.dismissOverlay()
    }

    /// Stops looking and opens the sources page (as soon as the title has resolved).
    private func chooseSourceInstead() {
        guard let showSourcesNow else {
            wantsSourcesPage = true
            return
        }
        task?.cancel()
        task = nil
        endFinding()
        showSourcesNow()
    }
}

// MARK: - "Finding a source…"

@MainActor
final class StageFindingSourceController: ObservableObject, StageScreen {
    let title: String
    var onChoose: (() -> Void)?
    var onCancel: (() -> Void)?
    @Published private(set) var index = 0
    @Published private(set) var nudge: EdgeNudge?
    private var nudgeToken = 0

    init(title: String) { self.title = title }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        let next = index + direction.step
        guard direction.isHorizontal, (0...1).contains(next) else {
            nudgeToken += 1
            nudge = EdgeNudge(direction: direction, token: nudgeToken)
            return .edge
        }
        withAnimation(StageMotion.focusSpring) { index = next }
        return .handled
    }

    func select() {
        if index == 0 { onChoose?() } else { onCancel?() }
    }

    func back() -> Bool {
        onCancel?()
        return true
    }
}

struct StageFindingSourceView: View {
    @ObservedObject var controller: StageFindingSourceController
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
            VStack(spacing: 26) {
                ProgressView().scaleEffect(1.6).tint(.white)
                VStack(spacing: 8) {
                    Text("Finding a source…").font(.stage(34, .semibold)).foregroundStyle(theme.textPrimary)
                    Text(controller.title).font(.stage(24, .medium)).foregroundStyle(theme.textSecondary).lineLimit(1)
                }
                HStack(spacing: 24) {
                    StagePillButton(title: "Choose Source…", systemImage: "list.bullet", focused: controller.index == 0)
                        .edgeNudge(controller.nudge, active: controller.index == 0)
                    StagePillButton(title: "Cancel", systemImage: "xmark", focused: controller.index == 1)
                        .edgeNudge(controller.nudge, active: controller.index == 1)
                }
                .padding(.top, 8)
            }
            .padding(56)
            .frame(minWidth: 760)
            .background(theme.surfaceElevated, in: RoundedRectangle(cornerRadius: 32, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.6), radius: 50, x: 0, y: 30)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
    }
}

// MARK: - Opening and playing

extension StageNavigator {
    func openSources(_ destination: StremioSourcesDestination) {
        let controller = StageSourcesController(destination: destination)
        controller.navigator = self
        push(pushed(controller, view: AnyView(StageSourcesView(controller: controller))))
    }

    /// Plays an addon source in the app's player. The player takes a direct
    /// address as the item's id; where to resume, and saving how far it got,
    /// go through `StageStreamSession`.
    func playStream(_ stream: StreamPlaybackItem) {
        StageStreamSession.shared.begin(stream)
        openPlayer(MediaItem(
            id: stream.uri,
            title: stream.title,
            type: stream.mediaType == .movie ? "movie" : "episode",
            thumb: stream.posterURL,
            art: stream.backdropURL,
            year: nil,
            rating: nil,
            duration: nil,
            viewOffset: stream.resumePositionMs,
            summary: nil,
            grandparentTitle: stream.showTitle,
            grandparentThumb: stream.posterURL,
            grandparentArt: stream.backdropURL,
            parentIndex: stream.seasonNumber,
            index: stream.episodeNumber
        ))
    }
}

/// The addon source the player has open, so it can start where the title was
/// left and record how far it got (the Mac's StremioResumeStore).
@MainActor
final class StageStreamSession {
    static let shared = StageStreamSession()

    private var current: StreamPlaybackItem?

    /// The addon source being played (its headers, subtitles and other sources).
    var currentStream: StreamPlaybackItem? { current }

    func begin(_ stream: StreamPlaybackItem) { current = stream }

    /// Seconds to start at, when the player's item is this session's source.
    func startPosition(forItemID id: String) -> Double? {
        guard let current, current.uri == id, let ms = current.resumePositionMs, ms > 5_000 else { return nil }
        return Double(ms) / 1000
    }

    /// Called as the player closes or finishes. Near the end counts as watched.
    func finish(itemID id: String, currentTime: Double, duration: Double) {
        guard let stream = current, stream.uri == id else { return }
        current = nil
        guard currentTime > 0, duration > 0 else { return }
        let key = stream.contentKey
        // The watch history Continue Watching uses without Plex (StageStremioMode.swift).
        StageStreamHistory.record(stream, positionMs: Int(currentTime * 1000), durationMs: Int(duration * 1000))
        Task {
            if currentTime / duration > 0.92 {
                await StremioResumeStore.shared.remove(contentKey: key)
            } else {
                await StremioResumeStore.shared.save(ResumeState(
                    contentKey: key, positionMs: Int(currentTime * 1000), durationMs: Int(duration * 1000), updatedAt: Date()
                ))
            }
        }
    }
}
