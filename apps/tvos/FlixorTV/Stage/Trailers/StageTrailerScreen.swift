//
//  StageTrailerScreen.swift
//  FlixorTV
//
//  Full-screen trailer playback with sound. Select or Play/Pause pauses, Left
//  and Right skip ten seconds, Menu closes.
//

import SwiftUI

struct StageTrailerScreen: View {
    let trailer: TVTrailer
    let onClose: () -> Void

    @StateObject private var player = StageTrailerPlayer()
    @State private var chromeVisible = true
    @State private var hideTask: Task<Void, Never>?
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        Button(action: toggle) {
            ZStack {
                Color.black

                // The still shows until the first frame arrives.
                CachedAsyncImage(url: trailer.thumbnailURL, contentMode: .fit, showsErrorView: false) { Color.black }
                    .opacity(player.phase == .playing ? 0 : 0.5)
                    .animation(.easeInOut(duration: 0.4), value: player.phase)

                if let avPlayer = player.player {
                    StageTrailerSurface(player: avPlayer, gravity: .resizeAspect) { player.markDisplaying() }
                        .opacity(player.phase == .playing ? 1 : 0)
                        .animation(.easeInOut(duration: 0.4), value: player.phase)
                }

                if player.phase == .loading {
                    ProgressView().scaleEffect(1.8)
                }

                if player.phase == .failed {
                    VStack(spacing: 18) {
                        Image(systemName: "play.slash").font(.stage(64, .light)).foregroundStyle(theme.textTertiary)
                        Text("This trailer can't be played right now").font(.stage(34, .bold))
                        Text("Press Menu to go back.").font(.stage(24)).foregroundStyle(theme.textSecondary)
                    }
                }

                chrome
            }
            .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        }
        .buttonStyle(StageTrailerSurfaceStyle())
        .onMoveCommand { direction in
            switch direction {
            case .left: player.seek(by: -10)
            case .right: player.seek(by: 10)
            default: break
            }
            showChrome()
        }
        .onPlayPauseCommand(perform: toggle)
        .onExitCommand(perform: close)
        .ignoresSafeArea()
        .onAppear {
            player.tracksTime = true
            player.detectsLetterbox = false
            // Apple TV trailers (MyBluray) carry a direct address; the rest are YouTube.
            if trailer.site.lowercased() != "youtube", let url = trailer.previewPlaybackURL {
                player.play(url: url, muted: false)
            } else {
                player.play(youtubeKey: trailer.key, muted: false)
            }
            showChrome()
        }
        .onDisappear { player.stop() }
        .onChange(of: player.phase) { old, new in
            // The trailer ran to its end: go back to where it was opened from.
            if old == .playing, new == .idle { onClose() }
        }
    }

    private var chrome: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                Text(trailer.name).font(.stage(42, .heavy)).tracking(-1).lineLimit(1)
                Text(trailer.type).font(.stage(26, .medium)).foregroundStyle(theme.textSecondary)
            }
            .padding(.top, 64)

            Spacer()

            HStack(spacing: 20) {
                Image(systemName: player.isPaused ? "play.fill" : "pause.fill")
                    .font(.stage(30, .semibold))
                    .frame(width: 40)
                Text(Self.clock(player.currentTime)).font(.stage(24, .semibold)).monospacedDigit()
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.22))
                        Capsule().fill(theme.accent)
                            .frame(width: player.duration > 0 ? max(10, geo.size.width * player.currentTime / player.duration) : 10)
                    }
                }
                .frame(height: 10)
                Text("-" + Self.clock(max(0, player.duration - player.currentTime)))
                    .font(.stage(24, .semibold)).monospacedDigit().foregroundStyle(theme.textSecondary)
            }
            .padding(.bottom, 64)
        }
        .padding(.horizontal, StageMetrics.gutter)
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .background(
            LinearGradient(stops: [
                .init(color: .black.opacity(0.72), location: 0),
                .init(color: .clear, location: 0.26),
                .init(color: .clear, location: 0.6),
                .init(color: .black.opacity(0.85), location: 1),
            ], startPoint: .top, endPoint: .bottom)
        )
        .opacity(chromeVisible || player.isPaused ? 1 : 0)
        .animation(.easeInOut(duration: 0.3), value: chromeVisible)
        .animation(.easeInOut(duration: 0.3), value: player.isPaused)
    }

    private func toggle() {
        player.togglePause()
        showChrome()
    }

    private func close() {
        player.stop()
        onClose()
    }

    private func showChrome() {
        chromeVisible = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            guard !Task.isCancelled else { return }
            chromeVisible = false
        }
    }

    private static func clock(_ seconds: Double) -> String {
        let total = Int(max(0, seconds.isFinite ? seconds : 0))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

private struct StageTrailerSurfaceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
