//
//  StageAIDetails.swift
//  FlixorTV
//
//  The AI pieces of Details, from the Mac's DetailsHeroSection: "Why you'd
//  like it" (one line under the synopsis, AIWhyService) and, on a show you are
//  partway through, Catch Up (an action next to Play, AIRecapService) that
//  opens a spoiler-safe "previously on" recap. Details calls `load` once its
//  title is known; nothing here runs while AI or the feature is off.
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageAIDetailsModel: ObservableObject {
    @Published private(set) var whyLine: String?
    @Published private(set) var recapProgress: RecapProgress?
    /// Details redraws its actions when Catch Up appears.
    var onChange: (() -> Void)?

    private var task: Task<Void, Never>?
    private var loadedKey: String?

    /// Loads both for a movie or show page (not seasons or episodes), as on the Mac.
    func load(tmdbId: String?, mediaKind: String?, imdbId: String?, title: String, isSeason: Bool, isEpisode: Bool) {
        let settings = AISettings.shared
        let key = [tmdbId ?? "-", mediaKind ?? "-", settings.isWhyActive ? "w" : "", settings.isRecapActive ? "r" : "", settings.engine.rawValue].joined(separator: "|")
        guard key != loadedKey else { return }
        loadedKey = key
        task?.cancel()
        whyLine = nil
        recapProgress = nil
        guard let id = tmdbId.flatMap(Int.init), !isEpisode, !isSeason, let kind = mediaKind, kind == "movie" || kind == "tv" else {
            onChange?()
            return
        }
        task = Task { @MainActor [weak self] in
            if settings.isRecapActive, kind == "tv" {
                let progress = await AIRecapService.progress(tmdbId: id, imdbId: imdbId)
                guard let self, !Task.isCancelled else { return }
                self.recapProgress = progress
                self.onChange?()
            }
            if settings.isWhyActive {
                let line = await AIWhyService.line(tmdbId: id, isMovie: kind == "movie", title: title)
                guard let self, !Task.isCancelled else { return }
                self.whyLine = line
            }
        }
    }

    /// Catch Up shows while recaps are on and the show is partway watched.
    var showsCatchUp: Bool { AISettings.shared.isRecapActive && recapProgress != nil }

    var catchUpTitle: String { recapProgress.map { "Catch Up · \($0.code)" } ?? "Catch Up" }

    func openRecap(on navigator: StageNavigator?, tmdbId: String?, title: String) {
        guard let navigator, let progress = recapProgress, let id = tmdbId.flatMap(Int.init) else { return }
        let controller = StageRecapController(title: title, tmdbId: id, progress: progress)
        controller.navigator = navigator
        navigator.present(navigator.pushed(controller, view: AnyView(StageRecapView(controller: controller))))
    }
}

/// "✦ Same director as Prisoners, which you rated 9/10" under the synopsis.
struct StageAIWhyLine: View {
    @ObservedObject var model: StageAIDetailsModel
    @ObservedObject private var settings = AISettings.shared

    var body: some View {
        if let text = model.whyLine, settings.isWhyActive {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "sparkles").font(.stage(20, .semibold)).foregroundStyle(stageAskTint)
                Text(text)
                    .font(.stage(24, .medium))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 18)
            .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(stageAskTint.opacity(0.12)))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(stageAskTint.opacity(0.3), lineWidth: 1.5))
            .frame(maxWidth: 880, alignment: .leading)
            .accessibilityLabel(Text(text))
        }
    }
}

// MARK: - Recap

/// The recap sheet: written only from TMDB summaries of episodes already watched.
@MainActor
final class StageRecapController: ObservableObject, StageScreen, StageDescribing {
    let title: String
    let tmdbId: Int
    let progress: RecapProgress
    @Published private(set) var recap: AIRecap?
    @Published private(set) var error: String?

    init(title: String, tmdbId: Int, progress: RecapProgress) {
        self.title = title
        self.tmdbId = tmdbId
        self.progress = progress
        Task { @MainActor [weak self] in
            guard let self else { return }
            do {
                self.recap = try await AIRecapService.recap(tmdbId: tmdbId, title: title, upTo: progress)
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    var focusPlace: String { recap != nil ? "recap.ready" : (error != nil ? "recap.error" : "recap.loading") }

    weak var navigator: StageNavigator?

    func move(_ direction: RemoteDirection) -> MoveOutcome { .edge }
    func select() { navigator?.dismissOverlay() }
}

struct StageRecapView: View {
    @ObservedObject var controller: StageRecapController
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
            VStack(alignment: .leading, spacing: 26) {
                HStack(spacing: 10) {
                    Image(systemName: "sparkles").foregroundStyle(stageAskTint)
                    Text("RECAP").font(.stage(20, .bold)).tracking(1.2).foregroundStyle(stageAskTint)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("\(controller.title), up to \(controller.progress.code)")
                        .font(.stage(40, .bold)).foregroundStyle(theme.textPrimary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("From TMDB episode summaries · nothing after \(controller.progress.code)")
                        .font(.stage(22, .medium)).foregroundStyle(theme.textSecondary)
                }
                Group {
                    if let recap = controller.recap {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(recap.bullets, id: \.self) { bullet in
                                HStack(alignment: .firstTextBaseline, spacing: 14) {
                                    Text("•").foregroundStyle(theme.textSecondary)
                                    (Text(bullet.label + ": ").bold() + Text(bullet.text))
                                        .font(.stage(25))
                                        .lineSpacing(5)
                                        .foregroundStyle(theme.textPrimary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    } else if let error = controller.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.stage(24, .medium)).foregroundStyle(theme.warning)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        HStack(spacing: 16) {
                            ProgressView().tint(.white)
                            Text("Writing your recap…").font(.stage(24, .medium)).foregroundStyle(theme.textSecondary)
                        }
                        .frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
                HStack(spacing: 12) {
                    Image(systemName: "shield.lefthalf.filled")
                    Text("Spoiler-safe: only uses episodes you've watched.")
                }
                .font(.stage(21, .medium))
                .foregroundStyle(theme.textSecondary)
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.05)))
                Text("Press Back or Select to close").font(.stage(19, .medium)).foregroundStyle(theme.textTertiary)
            }
            .padding(56)
            .frame(width: 1100, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(Color(hex: 0x161618).opacity(0.84))))
            .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous).strokeBorder(stageAskTint.opacity(0.35), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.6), radius: 40, x: 0, y: 30)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
    }
}

extension StageDetailsController {
    /// Loads the AI line and Catch Up once the title is known (called by Details).
    func loadAI() {
        ai.onChange = { [weak self] in
            self?.rebuild()
            self?.objectWillChange.send()
        }
        ai.load(tmdbId: viewModel.tmdbId, mediaKind: viewModel.mediaKind, imdbId: viewModel.imdbId, title: title,
                isSeason: viewModel.isSeason, isEpisode: viewModel.isEpisode)
    }
}

// MARK: - Action row

/// Catch Up and Ask Flixor on the Details action row. With six or more actions
/// the two show their icon only and their label while focused, so the row
/// keeps every label whole on screen.
struct StageAIActionPill: View {
    let action: StageDetailsController.Action
    let catchUpTitle: String
    let focused: Bool
    let compact: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var title: String { action == .ask ? "Ask Flixor" : (compact ? "Catch Up" : catchUpTitle) }
    private var showsTitle: Bool { !compact || focused }

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "sparkles").font(.stage(26, .semibold))
                .foregroundStyle(focused ? Color(hex: 0x5B21B6) : stageAskTint)
            if showsTitle { Text(title).font(StageType.button).fixedSize() }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
        .padding(.horizontal, showsTitle ? 40 : 26)
        .frame(height: 78)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : Color.white.opacity(0.2)))
        .scaleEffect(focused && !reduceMotion ? StageMotion.focusScaleControl : 1)
        .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 24, x: 0, y: 18)
        .animation(StageMotion.focusSpring, value: focused)
        .accessibilityLabel(Text(title))
    }
}
