//
//  StageWelcome.swift
//  FlixorTV
//
//  The first screen without a Plex session, which doubles as the mode
//  chooser (PlexAuthView on the Mac): sign in with Plex, or continue without
//  it as a standalone Stremio app. Continuing first offers the Mac's "Add a
//  Stream Provider" step, with a code for sending an addon link from a phone.
//
//  It is its own root (no shell exists before sign-in), with the same single
//  focusable surface as the shell. Focus places: `welcome.plex`,
//  `welcome.stremio`, `welcome.addon` (the "Add a Stream Provider" step).
//

import Combine
import SwiftUI

@MainActor
final class StageWelcomeController: ObservableObject {
    enum Step { case choose, addon }
    enum Choice: Int, CaseIterable { case plex, stremio }

    @Published private(set) var step: Step = .choose
    @Published private(set) var choice: Choice = .plex
    @Published private(set) var nudge: EdgeNudge?
    @Published private(set) var streamAddonCount = 0
    let receiver: StageAddonLinkReceiver
    /// Starts the Plex link-code screen (set by the view).
    var startLinking: (() -> Void)?

    private var nudgeToken = 0
    private var observation: AnyCancellable?

    init() {
        receiver = StageAddonLinkReceiver(
            label: "Stremio addon link",
            hint: "A manifest link, from the addon's Install or Share button. Send one at a time to add several."
        ) { link in
            let message = await StageStremioSettingsModel.shared.install(link)
            return (message, !message.hasPrefix("Couldn't"))
        }
        observation = receiver.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.objectWillChange.send()
                Task { await self?.countAddons() }
            }
        }
    }

    var focusPlace: String {
        let place: String
        switch step {
        case .choose: place = choice == .plex ? "welcome.plex" : "welcome.stremio"
        case .addon: place = "welcome.addon addons=\(streamAddonCount)"
        }
        #if DEBUG
        // `-stageSpeak`: the VoiceOver wording (StageStremioSpeech.swift), as the shell shows it.
        if ProcessInfo.processInfo.arguments.contains("-stageSpeak") { return place + " say=\(spokenFocus ?? "-")" }
        #endif
        return place
    }

    /// There is no shell yet, so this screen speaks for itself when VoiceOver is on.
    private func announce() {
        StageFeedback.shared.announce(spokenFocus)
    }

    func move(_ direction: RemoteDirection) {
        guard step == .choose, !direction.isHorizontal else { return edge(direction) }
        guard let next = Choice(rawValue: choice.rawValue + direction.step) else { return edge(direction) }
        withAnimation(StageMotion.focusSpring) { choice = next }
        announce()
    }

    func select() {
        switch step {
        case .choose:
            if choice == .plex {
                startLinking?()
            } else {
                withAnimation(StageMotion.settle) { step = .addon }
                announce()
                receiver.start()
                Task { await countAddons() }
            }
        case .addon:
            finish()
        }
    }

    /// Back from the addon step returns to the choice; on the choice it leaves the app.
    var canGoBack: Bool { step == .addon }

    func back() {
        guard step == .addon else { return }
        receiver.stop()
        withAnimation(StageMotion.settle) { step = .choose }
        announce()
    }

    /// The Mac's `appMode.select(.stremio)`: the app opens without Plex.
    private func finish() {
        receiver.stop()
        AppModeStore.shared.select(.stremio)
        SessionManager.shared.updateFromFlixorCore()
    }

    private func countAddons() async {
        await StremioService.shared.ensureInitialized(installDefaults: false)
        streamAddonCount = await StremioService.shared.getAddonSummary().filter(\.streamCapable).count
    }

    private func edge(_ direction: RemoteDirection) {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
    }
}

struct StageWelcomeView: View {
    @StateObject private var controller = StageWelcomeController()
    @EnvironmentObject private var appState: AppState

    var body: some View {
        StageWelcomeContent(controller: controller, receiver: controller.receiver)
            .flixorAppearance()
            .onAppear { controller.startLinking = { [weak appState] in appState?.startLinking() } }
    }
}

private struct StageWelcomeContent: View {
    @ObservedObject var controller: StageWelcomeController
    @ObservedObject var receiver: StageAddonLinkReceiver
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        Button(action: { controller.select() }) {
            ZStack {
                theme.background
                RadialGradient(colors: [theme.accent.opacity(0.22), .clear], center: UnitPoint(x: 0.5, y: -0.2), startRadius: 0, endRadius: 1300)
                switch controller.step {
                case .choose: choose.transition(.opacity)
                case .addon: addon.transition(.opacity)
                }
            }
            .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        }
        .buttonStyle(StageWelcomeSurfaceStyle())
        .accessibilityIdentifier("stage.surface")
        .accessibilityValue(controller.focusPlace)
        .onMoveCommand { direction in
            if let direction = RemoteDirection(direction) { controller.move(direction) }
        }
        .onExitCommand(perform: controller.canGoBack ? { controller.back() } : nil)
        .ignoresSafeArea()
    }

    // MARK: Choose

    private var choose: some View {
        VStack(spacing: 0) {
            Text("FLIXOR")
                .font(.stage(96, .black))
                .tracking(-3)
                .foregroundStyle(theme.brand)
                .shadow(color: .black.opacity(0.5), radius: 30, x: 0, y: 4)
            Text("How do you want to watch?")
                .font(.stage(32, .semibold))
                .foregroundStyle(theme.textSecondary)
                .padding(.top, 18)
                .padding(.bottom, 60)

            VStack(spacing: 26) {
                option(.plex, icon: "server.rack", title: "Sign in with Plex",
                       detail: "Stream your Plex library, with Stremio available as an extra source. Shows a code to enter at plex.tv/link.")
                option(.stremio, icon: "puzzlepiece.extension.fill", title: "Continue without Plex",
                       detail: "Use Flixor as a standalone Stremio app: titles from TMDB and Trakt, streams from your addons. You can connect Plex later in Settings.")
            }
        }
    }

    private func option(_ choice: StageWelcomeController.Choice, icon: String, title: String, detail: String) -> some View {
        let focused = controller.step == .choose && controller.choice == choice
        return HStack(spacing: 30) {
            Image(systemName: icon)
                .font(.stage(38, .semibold))
                .frame(width: 70)
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.stage(34, .bold))
                Text(detail)
                    .font(.stage(22, .medium))
                    .lineSpacing(4)
                    .opacity(0.8)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textPrimary)
        .padding(.horizontal, 40)
        .padding(.vertical, 30)
        .frame(width: 1000, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .fill(focused ? Color.white : Color.white.opacity(0.07))
        )
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0 : 0.1), lineWidth: 1.5))
        .scaleEffect(focused ? 1.04 : 1)
        .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 24, x: 0, y: 16)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    // MARK: Add a stream provider

    private var addon: some View {
        HStack(alignment: .center, spacing: 100) {
            StageCodeCard(
                number: 1, title: "Send an addon link",
                image: receiver.qrCode, problem: receiver.problem,
                caption: receiver.address.map { "Same network as this Apple TV · \($0)" } ?? "Starting…", theme: theme
            )
            VStack(alignment: .leading, spacing: 0) {
                Text("Required")
                    .font(.stage(22, .semibold))
                    .tracking(1)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.accentBright)
                Text("Add a Stream Provider")
                    .font(.stage(60, .heavy))
                    .tracking(-1.5)
                    .foregroundStyle(theme.textPrimary)
                    .padding(.top, 10)
                Text("Flixor plays direct HTTP streams, so a debrid-backed addon (for example Torrentio configured with Real-Debrid) is what you want. Addons that only return magnet links or torrent info hashes can't be played.")
                    .font(.stage(25, .medium))
                    .lineSpacing(5)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 18)
                Text("Scan the code with your phone and paste the addon's link. You can also add addons later in Settings > Stremio.")
                    .font(.stage(22, .medium))
                    .lineSpacing(4)
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 18)

                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(receiver.received.prefix(3).enumerated()), id: \.offset) { _, entry in
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            Image(systemName: entry.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                                .foregroundStyle(entry.ok ? Color(hex: 0x34C759) : theme.warning)
                            Text(entry.text).foregroundStyle(theme.textPrimary).lineLimit(2)
                        }
                        .font(.stage(22, .semibold))
                    }
                }
                .padding(.top, 24)

                HStack(spacing: 14) {
                    Text(controller.streamAddonCount > 0 ? "Continue" : "Continue without an addon")
                        .font(.stage(28, .bold))
                    Image(systemName: "arrow.right").font(.stage(24, .bold))
                }
                .foregroundStyle(Color(hex: 0x0A0A0A))
                .padding(.horizontal, 40)
                .frame(height: 76)
                .background(Capsule().fill(Color.white))
                .scaleEffect(1.04)
                .shadow(color: .black.opacity(0.4), radius: 20, x: 0, y: 12)
                .padding(.top, 34)
                .edgeNudge(controller.nudge, active: true)
            }
            .frame(width: 900, alignment: .leading)
        }
    }
}

/// The root surface draws nothing of its own: no system focus halo, no press state.
private struct StageWelcomeSurfaceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}
