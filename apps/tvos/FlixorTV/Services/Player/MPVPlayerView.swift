import Foundation
import SwiftUI

struct MPVPlayerView: UIViewControllerRepresentable {
    let coordinator: Coordinator

    func makeUIViewController(context: Context) -> MPVPlayerViewController {
        let mpv = MPVPlayerViewController(options: coordinator.options)
        mpv.playDelegate = coordinator
        mpv.playUrl = coordinator.playUrl
        mpv.playHeaders = coordinator.playHeaders
        mpv.setPlaybackRate(coordinator.playbackRate)

        context.coordinator.player = mpv
        return mpv
    }

    func updateUIViewController(_ uiViewController: MPVPlayerViewController, context _: Context) {
        uiViewController.updateMetalLayerLayout()
    }

    func makeCoordinator() -> Coordinator {
        coordinator
    }

    @MainActor
    final class Coordinator: MPVPlayerDelegate, PlayerCoordinating {
        weak var player: MPVPlayerViewController?

        var playUrl: URL?
        var playHeaders: [String: String] = [:]
        var options = PlayerOptions()
        var playbackRate: Float = 1.0
        var onPropertyChange: ((MPVPlayerViewController, PlayerProperty, Any?) -> Void)?
        var onPlaybackEnded: (() -> Void)?
        var onMediaLoaded: (() -> Void)?
        var onPlaybackFailed: ((String) -> Void)?

        func setPendingURL(_ url: URL, headers: [String: String] = [:]) {
            playUrl = url
            playHeaders = headers
        }

        func play(_ url: URL) {
            play(url, headers: [:])
        }

        func play(_ url: URL, headers: [String: String]) {
            playUrl = url
            playHeaders = headers
            player?.loadFile(url, headers: headers)
        }

        /// mpv's view exists (the file can be loaded and properties set).
        var isAttached: Bool { player != nil }

        func setString(_ name: String, _ value: String) {
            player?.setString(name, value)
        }

        func getString(_ name: String) -> String? {
            player?.getString(name)
        }

        func command(_ name: String, _ args: [String]) {
            player?.command(name, args: args)
        }

        func chapterList() -> [PlayerChapter] {
            player?.chapterList() ?? []
        }

        func togglePlayback() {
            player?.togglePause()
        }

        func pause() {
            player?.pause()
        }

        func resume() {
            player?.play()
        }

        func seek(to time: Double) {
            player?.seek(to: time)
        }

        func seek(by delta: Double) {
            player?.seek(by: delta)
        }

        func setPlaybackRate(_ rate: Float) {
            playbackRate = rate
            player?.setPlaybackRate(rate)
        }

        func setVolume(_ volume: Double) {
            player?.setVolume(volume)
        }

        func selectAudioTrack(id: Int?) {
            player?.setAudioTrack(id: id)
        }

        func selectSubtitleTrack(id: Int?) {
            player?.setSubtitleTrack(id: id)
        }

        func trackList() -> [PlayerTrack] {
            player?.trackList() ?? []
        }

        func destruct() {
            player?.destruct()
            player = nil
        }

        func propertyChange(mpv _: OpaquePointer, property: PlayerProperty, data: Any?) {
            guard let player else { return }

            if property == .videoParamsSigPeak {
                // The Mac's "HDR / Dolby Vision" setting (mpvHdrEnabled).
                let supportsHdr = (data as? Double ?? 1.0) > 1.0 && UserDefaults.standard.hdrEnabled
                player.hdrEnabled = supportsHdr
            }
            onPropertyChange?(player, property, data)
        }

        func playbackEnded() {
            onPlaybackEnded?()
        }

        func playbackFailed(_ message: String) {
            onPlaybackFailed?(message)
        }

        func fileLoaded() {
            player?.setPlaybackRate(playbackRate)
            onMediaLoaded?()
        }
    }
}
