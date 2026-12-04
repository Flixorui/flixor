//
//  StagePlayerPiP.swift
//  FlixorTV
//
//  Picture in Picture for the Stage player. The player's PiP button starts it
//  and leaves the player, so the viewer is back where they came from with the
//  video in the corner. While the window shows, `StagePiPCoordinator` (held by
//  `StageNavigator`) owns the player controller and its session; tvOS's own PiP
//  controls bring it back full screen (the same session: position, tracks,
//  subtitles, markers, next episode) or close it (progress reported once,
//  through `StagePlayerSession.close`). Opening another title closes the
//  window and its session first.
//
//  Where it works: the host builds an AVPictureInPictureController around an
//  AVPlayerLayer, so only engines that present through AVPlayer offer it.
//  - AetherEngine on its native routes (loopback, remote HLS): the engine's
//    `nativePlayerLayer`; text subtitles reach the window as the engine's
//    native renditions (`prepareNativeSubtitles` + `setNativeSubtitleRendering`),
//    picture subtitles as its OCR-fed renditions. Our own overlay never shows
//    there (it stays in the app).
//  - AetherEngine's software path: none (tvOS shows no sample-buffer PiP,
//    AetherEngine docs, features.md "Picture in Picture").
//  - Apple's plain player (AVKit engine): its AVPlayerLayer, kept alive across
//    the player screen leaving (`StagePiPLayerHost`). AVPlayer draws the
//    file's own text subtitles in the window; addon subtitles are drawn by our
//    overlay and do not reach it.
//  - mpv: none (it draws into its own Metal layer).
//
//  Console lines `[Player] pip: …` name the route, why PiP is unavailable,
//  and every start, restore, close and replace, for checking on a real TV.
//  Focus readout (stage.surface): ` pip=active|inactive|unavailable`.
//

import AVFoundation
import AVKit
import Combine
import FlixorAether
import SwiftUI
import UIKit

// MARK: - The engine's layer

extension StagePlaybackEngine {
    /// The AVPlayerLayer a PiP window can be built around, nil where there is none.
    var pipLayer: AVPlayerLayer? {
        guard capabilities.pictureInPicture else { return nil }
        if let aether = self as? StageAetherEngine { return aether.aetherCore?.nativePlayerLayer }
        if let avkit = self as? StageAVKitEngine { return avkit.pipHost.playerLayer }
        return nil
    }

    /// The route, for the console: aether-native(loopback), aether-software, avkit, mpv.
    var pipRoute: String {
        switch backend {
        case .mpv: return "mpv"
        case .avkit: return "avkit"
        case .aether:
            guard let core = (self as? StageAetherEngine)?.aetherCore else { return "aether-unavailable" }
            switch core.videoRoute {
            case .loopback: return "aether-native(loopback)"
            case .remoteBypass: return "aether-native(remote-hls)"
            case .software: return "aether-software"
            case .audio: return "aether-audio"
            default: return "aether-\(core.videoRoute)"
            }
        }
    }

    /// Why this engine offers no PiP now, nil when it does.
    var pipUnavailableReason: String? {
        switch backend {
        case .mpv: return "mpv draws into its own layer (no AVPlayerLayer)"
        case .avkit: break
        case .aether:
            guard capabilities.pictureInPicture else {
                return pipRoute == "aether-software"
                    ? "the engine's software path (tvOS shows no sample-buffer PiP)"
                    : "no native player layer on \(pipRoute)"
            }
        }
        guard AVPictureInPictureController.isPictureInPictureSupported() || StagePiPCoordinator.debugForce else {
            return "the system offers no Picture in Picture on this device"
        }
        return nil
    }
}

extension StagePlayerSession {
    /// The PiP button shows: the engine presents through AVPlayer and the title is playing.
    var pipAvailable: Bool {
        let available = phase == .playing && engine.pipUnavailableReason == nil && engine.pipLayer != nil
        StagePiPCoordinator.logAvailability(available, engine: engine)
        return available
    }
}

// MARK: - AVKit engine layer that outlives the player screen

/// The AVKit engine's picture: one AVPlayerLayer for the whole session, moved
/// into each player view that shows it, so a PiP window built on it survives
/// the player screen leaving and coming back.
final class StagePiPLayerHost: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isUserInteractionEnabled = false
        autoresizingMask = [.flexibleWidth, .flexibleHeight]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
}

/// Puts the session's `StagePiPLayerHost` into the view tree; taking the view
/// away leaves the layer and its player alone.
struct StagePiPLayerSurface: UIViewRepresentable {
    let host: StagePiPLayerHost
    let player: AVPlayer
    var gravity: AVLayerVideoGravity

    func makeUIView(context: Context) -> UIView {
        let container = UIView()
        container.backgroundColor = .clear
        container.isUserInteractionEnabled = false
        return container
    }

    func updateUIView(_ container: UIView, context: Context) {
        if host.superview !== container {
            host.removeFromSuperview()
            host.frame = container.bounds
            container.addSubview(host)
        }
        if host.playerLayer.player !== player { host.playerLayer.player = player }
        host.playerLayer.videoGravity = gravity
    }

    static func dismantleUIView(_ container: UIView, coordinator: ()) {
        container.subviews.forEach { $0.removeFromSuperview() }
    }
}

// MARK: - Coordinator

@MainActor
final class StagePiPCoordinator: NSObject, AVPictureInPictureControllerDelegate {
    private weak var navigator: StageNavigator?
    /// The player whose session plays in the window (owned here while it does).
    private(set) var player: StagePlayerController?
    private var pip: AVPictureInPictureController?
    private var possibleObservation: NSKeyValueObservation?
    private var startTimeout: Task<Void, Never>?
    private var watchTimer: Timer?
    private var backgroundObserver: NSObjectProtocol?
    /// Sessions whose end (`onClose`) already reaches us.
    private var hookedSessions: Set<ObjectIdentifier> = []

    /// What the window is doing.
    private enum State { case idle, starting, active, stopping }
    private var state: State = .idle
    /// DEBUG `-stagePiPSimulate`: no system window, the delegate's steps run directly.
    private var simulated = false
    /// Why the window is stopping: full screen again, a new title, or the session ended.
    private enum StopReason { case none, restore, replaced, ended, failed }
    private var stopReason: StopReason = .none

    /// The coordinator the trailers ask (one navigator per app).
    private static weak var current: StagePiPCoordinator?

    init(navigator: StageNavigator) {
        self.navigator = navigator
        super.init()
        Self.current = self
        // With the audio background mode (needed for PiP) mpv and AVPlayer would keep
        // sounding after Home is pressed: pause a full-screen player as before.
        backgroundObserver = NotificationCenter.default.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appEnteredBackground() }
        }
    }

    var isActive: Bool { state == .starting || state == .active }

    /// ` pip=active|inactive|unavailable` for the focus readout.
    var readout: String {
        if state == .active || state == .starting { return "pip=active" }
        if let top = navigator?.stack.last?.screen as? StagePlayerController {
            return top.session.pipAvailable ? "pip=inactive" : "pip=unavailable"
        }
        return "pip=inactive"
    }

    // MARK: Starting

    /// The player's PiP button.
    func start(from controller: StagePlayerController) {
        guard state == .idle else {
            print("[Player] pip: start ignored, window already \(state)")
            return
        }
        let engine = controller.session.engine
        if let reason = engine.pipUnavailableReason {
            print("[Player] pip: unavailable route=\(engine.pipRoute) (\(reason))")
            navigator?.showToast("Picture in Picture isn't available for this video")
            return
        }
        #if DEBUG
        if Self.debugSimulate {
            player = controller
            stopReason = .none
            hookSessionEnd(controller.session)
            simulated = true
            state = .starting
            print("[Player] pip: start requested route=\(engine.pipRoute) (simulated window, -stagePiPSimulate)")
            windowWillStart()
            windowDidStart()
            return
        }
        #endif
        guard let layer = engine.pipLayer else {
            print("[Player] pip: unavailable route=\(engine.pipRoute) (no player layer)")
            navigator?.showToast("Picture in Picture isn't available for this video")
            return
        }
        guard let pip = AVPictureInPictureController(playerLayer: layer) else {
            print("[Player] pip: unavailable route=\(engine.pipRoute) (the system would not make a PiP controller)")
            navigator?.showToast("Picture in Picture isn't available on this Apple TV")
            return
        }
        player = controller
        state = .starting
        stopReason = .none
        pip.delegate = self
        self.pip = pip
        hookSessionEnd(controller.session)
        print("[Player] pip: start requested route=\(engine.pipRoute) t=\(Int(controller.session.currentTime)) layerInWindow=\(layer.superlayer != nil) possible=\(pip.isPictureInPicturePossible)")
        if pip.isPictureInPicturePossible {
            pip.startPictureInPicture()
            return
        }
        // AVKit reports "possible" a moment after the controller is made.
        possibleObservation = pip.observe(\.isPictureInPicturePossible, options: [.new]) { [weak self] pip, _ in
            guard pip.isPictureInPicturePossible else { return }
            Task { @MainActor in
                guard let self, self.pip === pip, self.state == .starting, !pip.isPictureInPictureActive else { return }
                self.possibleObservation = nil
                pip.startPictureInPicture()
            }
        }
        startTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard let self, !Task.isCancelled, self.state == .starting, self.pip === pip, !pip.isPictureInPictureActive else { return }
            print("[Player] pip: not possible after 3 s (route=\(engine.pipRoute)); giving up")
            self.navigator?.showToast("Picture in Picture isn't available right now")
            self.reset()
        }
    }

    // MARK: AVPictureInPictureControllerDelegate

    nonisolated func pictureInPictureControllerWillStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { windowWillStart() }
    }

    private func windowWillStart() {
        startTimeout?.cancel()
        possibleObservation = nil
        setEngineWindowState(true)
    }

    nonisolated func pictureInPictureControllerDidStartPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { windowDidStart() }
    }

    private func windowDidStart() {
        guard let player else { return }
        state = .active
        navigator?.objectWillChange.send()
        print("[Player] pip: started route=\(player.session.engine.pipRoute) t=\(Int(player.session.currentTime)) \(subtitleSummary(player.session))")
        // Leave the player without closing its session: the viewer lands where they came from.
        if let navigator, navigator.stack.last?.screen === player { navigator.pop() }
        startWatching()
    }

    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, failedToStartPictureInPictureWithError error: Error) {
        MainActor.assumeIsolated {
            print("[Player] pip: failed to start (\((error as NSError).domain) \((error as NSError).code))")
            navigator?.showToast("Picture in Picture couldn't start")
            setEngineWindowState(false)
            reset()
        }
    }

    /// "Full screen" in tvOS's PiP controls: the player comes back with its session.
    nonisolated func pictureInPictureController(_ controller: AVPictureInPictureController, restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void) {
        MainActor.assumeIsolated { restoreUserInterface(completionHandler) }
    }

    private func restoreUserInterface(_ completionHandler: @escaping (Bool) -> Void) {
        guard let player, let navigator, !player.session.isClosed else {
            completionHandler(false)
            return
        }
        if stopReason == .none { stopReason = .restore }
        showPlayer(player, on: navigator)
        print("[Player] pip: restore to full screen t=\(Int(player.session.currentTime))")
        // Give the player view a moment to mount and take the layer back.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { completionHandler(true) }
    }

    nonisolated func pictureInPictureControllerWillStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated {
            if state == .active { state = .stopping }
        }
    }

    nonisolated func pictureInPictureControllerDidStopPictureInPicture(_ controller: AVPictureInPictureController) {
        MainActor.assumeIsolated { windowStopped() }
    }

    private func windowStopped() {
        guard let player else { return reset() }
        setEngineWindowState(false)
        let session = player.session
        switch stopReason {
        case .restore:
            print("[Player] pip: stopped, back in the player t=\(Int(session.currentTime))")
        case .replaced:
            print("[Player] pip: stopped for another title")
        case .ended:
            print("[Player] pip: stopped, the session ended")
        case .failed:
            // The error card needs the player on screen.
            if let navigator { showPlayer(player, on: navigator) }
            print("[Player] pip: stopped, playback failed; the player shows the error")
        case .none:
            // The window's close button (or the system took it away).
            print("[Player] pip: closed from the window route=\(session.engine.pipRoute) t=\(Int(session.currentTime)) dur=\(Int(session.effectiveDuration)); closing the session (progress reported once)")
            closeSession(session)
        }
        reset()
    }

    // MARK: Replacing and ending

    /// The navigator pushes a screen: another player while the window shows closes it first,
    /// so its progress is saved and the shared engine is free for the new title.
    func willPush(_ screen: any StageScreen) {
        guard isActive, let incoming = screen as? StagePlayerController, let player, incoming !== player else { return }
        print("[Player] pip: another title opens; closing the window and its session t=\(Int(player.session.currentTime))")
        stopReason = .replaced
        // Before the new load: no in-place handover of the window to the next item.
        setEngineWindowState(false)
        closeSession(player.session)
        stopWindow()
    }

    private func hookSessionEnd(_ session: StagePlayerSession) {
        let id = ObjectIdentifier(session)
        guard !hookedSessions.contains(id) else { return }
        hookedSessions.insert(id)
        let previous = session.onClose
        session.onClose = { [weak self, weak session] in
            previous?()
            guard let self, let session, self.player?.session === session, self.isActive else { return }
            self.sessionEnded()
        }
    }

    /// The title ended in the window with no next episode to play (or the session closed elsewhere).
    private func sessionEnded() {
        guard isActive, stopReason == .none else { return }
        print("[Player] pip: the session ended in the window")
        stopReason = .ended
        stopWindow()
    }

    private func startWatching() {
        watchTimer?.invalidate()
        watchTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.watch() }
        }
    }

    /// Once a second while the window shows: a session that closed or failed elsewhere ends it.
    private func watch() {
        #if DEBUG
        if simulated, state == .active, stopReason == .none { simulatedWindowCommand() }
        #endif
        guard state == .active, stopReason == .none, let session = player?.session else { return }
        if session.isClosed {
            sessionEnded()
        } else if case .failed = session.phase {
            print("[Player] pip: playback failed in the window")
            stopReason = .failed
            stopWindow()
        }
    }

    private func stopWindow() {
        if simulated { return windowStopped() }
        guard let pip, pip.isPictureInPictureActive else { return windowStopped() }
        state = .stopping
        pip.stopPictureInPicture()
    }

    private func closeSession(_ session: StagePlayerSession) {
        guard !session.isClosed else { return }
        session.close()
    }

    private func reset() {
        watchTimer?.invalidate()
        watchTimer = nil
        startTimeout?.cancel()
        startTimeout = nil
        possibleObservation = nil
        pip?.delegate = nil
        pip = nil
        simulated = false
        player = nil
        state = .idle
        stopReason = .none
        // The focus readout (pip=…) follows.
        navigator?.objectWillChange.send()
    }

    private func showPlayer(_ player: StagePlayerController, on navigator: StageNavigator) {
        guard !navigator.stack.contains(where: { $0.screen === player }) else { return }
        navigator.dismissOverlay()
        navigator.push(navigator.pushed(player, view: AnyView(StagePlayerView(controller: player))))
    }

    // MARK: Engine

    /// Keeps AetherEngine's pipeline alive for the window and hands subtitles to AVKit.
    private func setEngineWindowState(_ active: Bool) {
        guard let core = (player?.session.engine as? StageAetherEngine)?.aetherCore else { return }
        guard core.pictureInPictureActive != active else { return }
        core.pictureInPictureActive = active
        core.setNativeSubtitleRendering(active)
    }

    private func subtitleSummary(_ session: StagePlayerSession) -> String {
        if let core = (session.engine as? StageAetherEngine)?.aetherCore {
            return "subs=native renditions:\(core.nativeSubtitleTracks.count) active=\(core.activeSubtitleTrackIndex.map(String.init) ?? "off") default=\(core.nativeSubtitleDefaultOrdinal)"
        }
        if session.selectedExternalId != nil { return "subs=addon (overlay only, not in the window)" }
        return "subs=avplayer"
    }

    // MARK: Trailers and the background

    /// Trailers ask before playing. While the window shows, a trailer the screen
    /// starts by itself (the Home stage, the Details hero) stays off, with or
    /// without sound: the viewer shrank the video to keep watching it. A trailer
    /// the viewer opens pauses the video in the window.
    static func trailerMayPlay(autoplay: Bool) -> Bool {
        guard let coordinator = current, coordinator.isActive, let session = coordinator.player?.session else { return true }
        if autoplay {
            print("[Player] pip: hero trailer kept off while the window shows")
            return false
        }
        if !session.isPaused, session.phase == .playing {
            print("[Player] pip: the viewer opened a trailer; pausing the window")
            session.togglePause()
        }
        return true
    }

    private func appEnteredBackground() {
        guard !isActive, let top = navigator?.stack.last?.screen as? StagePlayerController else { return }
        let session = top.session
        guard session.engine.backend != .aether, session.phase == .playing, !session.isPaused else { return }
        print("[Player] pip: app in the background without a window; pausing \(session.engine.backend.shortName)")
        session.togglePause()
    }

    // MARK: Console

    /// DEBUG `-stagePiPForce`: offers the button even where the system says PiP is
    /// unsupported (the tvOS simulator), to exercise the flow as far as AVKit lets it.
    static var debugForce: Bool {
        #if DEBUG
        return ProcessInfo.processInfo.arguments.contains("-stagePiPForce") || debugSimulate
        #else
        return false
        #endif
    }

    #if DEBUG
    /// DEBUG `-stagePiPSimulate` (the tvOS simulator has no PiP): the PiP button runs the
    /// coordinator's start steps without a system window, and the window's own controls
    /// are stood in for by one word in `<app tmp>/stage-pip-command.txt`: `restore` (full
    /// screen) or `close` (the window's close button). Implies `-stagePiPForce`.
    static var debugSimulate: Bool { ProcessInfo.processInfo.arguments.contains("-stagePiPSimulate") }

    private func simulatedWindowCommand() {
        let file = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("stage-pip-command.txt")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return }
        try? FileManager.default.removeItem(at: file)
        switch text.trimmingCharacters(in: .whitespacesAndNewlines) {
        case "restore":
            print("[Player] pip: simulated window: full screen")
            restoreUserInterface { _ in }
            windowStopped()
        case "close":
            print("[Player] pip: simulated window: close")
            windowStopped()
        default:
            break
        }
    }
    #endif

    private static var lastAvailability = ""

    /// One line whenever the button's availability changes (route and reason).
    static func logAvailability(_ available: Bool, engine: any StagePlaybackEngine) {
        let line = available
            ? "available route=\(engine.pipRoute)"
            : "unavailable route=\(engine.pipRoute)\(engine.pipUnavailableReason.map { " (\($0))" } ?? " (not playing yet)")"
        guard line != lastAvailability else { return }
        lastAvailability = line
        print("[Player] pip: \(line)")
    }

    /// Settings > Player has no PiP switch: the native subtitle renditions are
    /// declared at load for every AetherEngine title, marked default by the
    /// preferred subtitle language (AVKit draws a programmatic pick only when default).
    static var nativeSubtitleLanguages: [String] {
        let preferred = UserDefaults.standard.preferredSubtitleLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        return preferred.isEmpty ? [] : [preferred]
    }
}
