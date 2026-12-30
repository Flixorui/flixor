//
//  PlaybackEngine.swift
//  FlixorMac
//
//  What the player asks of a video engine. `MPVPlayerController` implements it with
//  mpv, `AetherPlaybackEngine` with AetherEngine. Everything here is called on the main
//  thread, and both callbacks arrive on it.
//

import AppKit
import Foundation

/// A value the engine reports while a file is open.
enum PlaybackEngineChange {
    /// Playback position, about four times a second. nil when unknown.
    case position(Double?)
    case duration(Double?)
    case paused(Bool)
    /// Playback waits for the network.
    case buffering(Bool)
    /// Tracks were added or removed, or the selection changed.
    case tracks
    /// 0...100, above 100 when boosted.
    case volume(Double)
    case muted(Bool)
}

enum PlaybackEngineEvent: String {
    case fileStarted
    /// Tracks, chapters and duration are known.
    case fileLoaded
    /// The first picture after a load, and after every seek.
    case playbackRestart
    /// The file played to its end.
    case fileEnded
    /// Loading or playing failed.
    case fileError
    /// Another file replaced this one, or the player closed.
    case fileStopped
}

/// How a file was opened, so a second reader (thumbnails, X-Ray) can open it the same way.
/// `headerFields` and `reconnectOptions` are in mpv's format: those readers still use mpv.
struct MediaLoadOptions {
    let url: String
    /// `http-header-fields` value ("" for none).
    let headerFields: String
    let verifyTLS: Bool
    /// `stream-lavf-o` reconnect options.
    let reconnectOptions: String
}

/// One subtitle setting changed in the player. Colours are "#RRGGBB".
enum SubtitleStyleChange {
    case fontSize(Int)
    case font(String)
    case bold(Bool)
    case textColor(String)
    case borderSize(Double)
    case borderColor(String)
    case background(color: String, opacity: Double)
    case position(Int)
}

protocol PlaybackEngine: AnyObject {
    var onChange: ((PlaybackEngineChange) -> Void)? { get set }
    var onEvent: ((PlaybackEngineEvent) -> Void)? { get set }
    /// Called when a subtitle cue appears. Set only while cues are needed.
    var onSubtitleCueShown: ((ShownSubtitleCue) -> Void)? { get set }

    /// The view that shows the video. The engine is ready once it is in a window.
    func makeVideoView() -> PlayerVideoHostView
    var isInitialized: Bool { get }
    var isShutDown: Bool { get }
    func shutdown(completion: (() -> Void)?)

    /// - Parameter verifyTLS: Verify HTTPS certificates. Pass `false` for Plex
    ///   (custom/self-signed certs). Hosts on the local network are never verified.
    /// - Parameter startAt: Where to start, for engines with `startsAtPosition`.
    /// - Parameter logLabel: Printed instead of the URL when the URL carries credentials.
    func loadFile(_ url: String, headers: [String: String]?, verifyTLS: Bool, startAt: Double?, logLabel: String?)
    /// Opens a live channel. The address carries the account's login: only `logLabel` is logged.
    func loadLive(_ url: String, logLabel: String)
    /// Jumps to the newest moment of the channel. False when it has to be opened again for that.
    func seekToLive() -> Bool
    /// The engine opens a file at `startAt`. Without it, the player seeks once the file is open.
    var startsAtPosition: Bool { get }
    func stop()
    func play()
    func pause()
    func togglePlayPause()
    func seek(to seconds: Double)
    func seekRelative(seconds: Double)
    var isPaused: Bool { get }
    /// Exact position; `.position` changes are throttled.
    var currentTimePosition: Double? { get }
    var currentDuration: Double? { get }
    /// Path or URL of the loaded file, nil until it has loaded.
    var currentPath: String? { get }
    var currentLoadOptions: MediaLoadOptions? { get }
    /// False while the file is starting or waiting for the network.
    var allowsBackgroundNetworkLoads: Bool { get }

    /// 0...100, above 100 to boost.
    func setVolume(_ volume: Double)
    func setMute(_ muted: Bool)
    func setSpeed(_ speed: Double)
    var currentSpeed: Double? { get }

    func getAudioTracks() -> [PlayerTrack]
    func getSubtitleTracks() -> [PlayerTrack]
    func getCurrentAudioTrack() -> Int?
    func getCurrentSubtitleTrack() -> Int?
    func setAudioTrack(_ trackId: Int)
    func setSubtitleTrack(_ trackId: Int)
    func disableSubtitles()
    func addExternalSubtitleFile(path: String, title: String?, language: String?, select: Bool)
    func clearExternalSubtitleTracks()

    /// The saved look, applied when a file loads.
    func applySubtitleAppearance(_ appearance: SubtitleAppearance)
    /// One change made in the player.
    func changeSubtitleStyle(_ change: SubtitleStyleChange)
    func setSubtitleFilterSDH(_ enabled: Bool)
    /// Positive delays audio.
    func setAudioDelay(_ seconds: Double)
    /// Positive delays subtitles.
    func setSubtitleDelay(_ seconds: Double)
    /// - Parameter zoomFactor: Used by `.zoom` only.
    func applyAspect(_ mode: PlayerAspectMode, zoomFactor: Double)

    func getChapters() -> [PlayerChapter]
    func getCurrentChapter() -> Int?
    func seekToChapter(_ index: Int)
    func previousChapter()
    func nextChapter()

    func fetchPerformanceStats(_ completion: @escaping (PerformanceStats) -> Void)
}

extension PlaybackEngine {
    func shutdown() { shutdown(completion: nil) }

    func loadFile(_ url: String, headers: [String: String]? = nil, verifyTLS: Bool = true, startAt: Double? = nil) {
        loadFile(url, headers: headers, verifyTLS: verifyTLS, startAt: startAt, logLabel: nil)
    }

    func loadLive(_ url: String, logLabel: String) {
        loadFile(url, headers: nil, verifyTLS: true, startAt: nil, logLabel: logLabel)
    }

    func seekToLive() -> Bool { false }

    /// Waits up to five seconds for the video view to be in a window.
    @MainActor
    func waitUntilInitialized() async -> Bool {
        for _ in 0..<50 where !isInitialized {
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return isInitialized
    }
}

/// The view an engine draws into. The Picture in Picture window moves it between windows.
class PlayerVideoHostView: NSView {
    weak var engine: PlaybackEngine?
    /// Set while the view moves between windows.
    var isPiPTransitioning = false

    /// Fits the video layer to the view after it moved to a window with this scale.
    func adoptWindow(scale: CGFloat) {}
    /// The view is going away: stop drawing and release the engine.
    func stopRendering() {}
}

/// An audio, subtitle or video track.
struct PlayerTrack {
    var id: Int = 0
    var type: String = ""
    var srcId: Int = 0
    var title: String?
    var lang: String?
    var selected: Bool = false
    var external: Bool = false
    /// Container "default" flag.
    var isDefault: Bool = false
    /// Container "forced" flag (signs/foreign-dialogue-only subtitles).
    var forced: Bool = false
    /// Hearing-impaired (SDH) flag, when the container sets it.
    var hearingImpaired: Bool = false
    /// Path or URL of an external track (sub-add / sidecar files), nil for embedded tracks.
    var externalFilename: String?

    /// Display name for the track
    var displayName: String {
        if let title = title, !title.isEmpty {
            return title
        }
        if let lang = lang, !lang.isEmpty {
            return lang.uppercased()
        }
        return String(localized: "Track \(id)")
    }
}

/// A chapter of the open file.
struct PlayerChapter: Identifiable {
    var id: Int { index }
    var index: Int
    var title: String?
    var time: Double = 0

    /// Display name for the chapter
    var displayName: String {
        if let title = title, !title.isEmpty {
            return title
        }
        return String(localized: "Chapter \(index + 1)")
    }

    /// Formatted time string
    var formattedTime: String {
        let totalSeconds = Int(time)
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let secs = totalSeconds % 60

        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, secs)
        } else {
            return String(format: "%d:%02d", minutes, secs)
        }
    }
}

/// A subtitle cue that just appeared.
/// `start`/`end` are as the engine reports them; `playbackTime` and `subDelay` are
/// sampled at the same moment so callers can tell which timeline they are in.
struct ShownSubtitleCue {
    let text: String
    let start: Double
    let end: Double?
    let playbackTime: Double
    let subDelay: Double
}

/// Subtitle styling. Colours are "#RRGGBB" hex strings.
struct SubtitleAppearance: Equatable {
    var fontSize: Int
    var fontName: String
    var bold: Bool
    var textColor: String
    var borderSize: Double
    var borderColor: String
    var backgroundColor: String
    /// 0...1; 0 = no background box.
    var backgroundOpacity: Double
    /// mpv `sub-pos` (0 = top, 100 = bottom).
    var position: Int

    /// Current profile's saved appearance.
    static func fromDefaults(_ defaults: UserDefaults = .standard) -> SubtitleAppearance {
        SubtitleAppearance(
            fontSize: defaults.subtitleFontSize,
            fontName: defaults.subtitleFontName,
            bold: defaults.subtitleBold,
            textColor: defaults.subtitleTextColor,
            borderSize: defaults.subtitleBorderSize,
            borderColor: defaults.subtitleBorderColor,
            backgroundColor: defaults.subtitleBackgroundColor,
            backgroundOpacity: defaults.subtitleBackgroundOpacity,
            position: defaults.subtitlePosition
        )
    }
}
