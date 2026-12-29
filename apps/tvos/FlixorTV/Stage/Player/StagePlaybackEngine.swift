//
//  StagePlaybackEngine.swift
//  FlixorTV
//
//  The one small protocol the Stage player drives, with an adapter for each
//  engine the Apple TV keeps: mpv (MPVPlayerController) and AVKit
//  (AVKitPlayerController). Features an engine cannot do are reported through
//  `capabilities`, so the overlay hides them for that engine.
//

import AVFoundation
import FlixorKit
import Combine
import SwiftUI

/// An audio or subtitle track as the overlay shows it.
struct StageTrack: Identifiable, Equatable {
    let id: String
    let title: String
    var detail: String?
    var language: String?
    var isSelected: Bool
    var isExternal = false
    var isForced = false
    var isDefault = false
}

struct StageEngineCapabilities {
    var subtitleDelay = false
    var audioDelay = false
    /// Font, size, colours and position of text subtitles.
    var subtitleStyling = false
    var chapters = false
    /// Plex quality switching (transcode levels).
    var quality = false
    /// Loads an addon subtitle file as a real track; otherwise the overlay draws it.
    var externalSubtitleTracks = false
    var aspect = false
    /// Reports each subtitle line as it shows (`.subtitleText`, with "sub-start"/"sub-end"
    /// from `debugValue`), so Sync by Line can list embedded tracks' lines.
    var liveSubtitleText = false
    /// Presents through an AVPlayerLayer a PiP window can use (StagePlayerPiP.swift).
    var pictureInPicture = false
}

enum StageEngineEvent {
    case loaded
    case ended
    case failed(String)
    case time(Double)
    case duration(Double)
    case paused(Bool)
    case buffering(Bool)
    /// Seconds buffered ahead of the play position.
    case buffered(Double)
    case tracksChanged
    case chaptersChanged
    /// The subtitle line now on screen (mpv; "" when none).
    case subtitleText(String)
    /// Something the viewer should know (the toast), e.g. which Plex mode playback ended in.
    case notice(String)
    /// The engine learnt more about the file (Options > Dolby Vision's labels).
    case optionsChanged
}

/// Options > Dolby Vision: how the playing file's Dolby Vision is played. The choice is the
/// viewer's for that one file (remembered by StageDolbyVisionOverrides); `automatic` follows Settings.
enum StageDolbyVisionChoice: String, CaseIterable {
    case automatic
    /// Profile 7: both layers decoded and composed.
    case dualLayer
    /// Profile 7 converted to 8.1 with the enhancement layer's brightness folded in.
    case curveFold
    /// Profile 7 converted to 8.1, enhancement layer dropped.
    case plain81
    /// Dolby Vision off: the HDR10 / HDR10+ / HLG base layer alone.
    case baseLayer
}

/// One row of the Dolby Vision panel, worded for the playing file.
struct StageDolbyVisionOption: Equatable {
    let choice: StageDolbyVisionChoice
    let title: String
    let detail: String?
}

/// The viewer's Dolby Vision choice per file, newest last. Entries are
/// "<file>\t<choice>\t<profile>\t<compatibility>": the profile is kept so the row can be
/// offered (and the choice undone) even when the file then plays without Dolby Vision.
enum StageDolbyVisionOverrides {
    private static let key = "stage.player.dolbyVisionByFile"
    private static let limit = 300

    struct Entry {
        let choice: StageDolbyVisionChoice
        let profile: Int?
        let compatibility: Int?
    }

    static func entry(for file: String) -> Entry? {
        guard let line = lines.last(where: { $0.hasPrefix(file + "\t") }) else { return nil }
        let parts = line.components(separatedBy: "\t")
        guard parts.count >= 2, let choice = StageDolbyVisionChoice(rawValue: parts[1]) else { return nil }
        return Entry(choice: choice, profile: parts.count > 2 ? Int(parts[2]) : nil, compatibility: parts.count > 3 ? Int(parts[3]) : nil)
    }

    /// `automatic` forgets the file.
    static func set(_ choice: StageDolbyVisionChoice, for file: String, profile: Int?, compatibility: Int?) {
        var kept = lines.filter { !$0.hasPrefix(file + "\t") }
        if choice != .automatic {
            kept.append([file, choice.rawValue, profile.map(String.init) ?? "", compatibility.map(String.init) ?? ""].joined(separator: "\t"))
        }
        UserDefaults.standard.set(Array(kept.suffix(limit)), forKey: key)
    }

    private static var lines: [String] { UserDefaults.standard.stringArray(forKey: key) ?? [] }
}

@MainActor
protocol StagePlaybackEngine: AnyObject {
    var backend: PlayerBackend { get }
    var capabilities: StageEngineCapabilities { get }
    var onEvent: ((StageEngineEvent) -> Void)? { get set }
    /// The engine reports Plex progress to the server itself (AVKit does).
    var reportsPlexProgress: Bool { get }

    func makeView(aspect: PlayerAspectMode) -> AnyView
    /// `url` is a `plex:<ratingKey>` id or a direct address.
    func load(_ url: String, headers: [String: String])
    func play()
    func pause()
    func seek(to seconds: Double)
    func setRate(_ rate: Float)

    var audioTracks: [StageTrack] { get }
    var subtitleTracks: [StageTrack] { get }
    func selectAudio(_ id: String)
    /// nil turns subtitles off.
    func selectSubtitle(_ id: String?)
    /// Adds a downloaded subtitle file and selects it; false when the engine cannot.
    func addExternalSubtitle(file: URL, title: String, language: String) -> Bool
    func removeExternalSubtitles()

    func setSubtitleDelay(_ seconds: Double)
    func setAudioDelay(_ seconds: Double)
    func applySubtitleAppearance(_ appearance: SubtitleAppearance, filterSDH: Bool)
    func applyAspect(_ mode: PlayerAspectMode, zoomStep: Int)
    /// Moves text subtitles above the controls while they show.
    func liftSubtitles(_ lifted: Bool, position: Int)
    var chapters: [PlayerChapter] { get }

    var availableQualities: [PlaybackQuality] { get }
    var selectedQuality: PlaybackQuality { get }
    func changeQuality(_ quality: PlaybackQuality)

    /// The Playback Stats overlay's values (the Mac's PerformanceStats).
    func performanceStats() -> PerformanceStats
    /// A property for diagnostics and the tests ("aid", "sid", "sub-delay"), nil when unknown.
    func debugValue(_ name: String) -> String?
    /// Sets an engine option by name (mpv properties); engines without it ignore the call.
    func setEngineOption(_ name: String, _ value: String)
    /// What the selected quality turned into ("Transcoded by Plex"); nil uses the panel's default wording.
    var playbackModeLabel: String? { get }
    /// What is actually being played and delivered (Options > Now Playing, StagePlayerInfo.swift).
    func playbackFacts() -> StagePlaybackFacts
    /// Options > Dolby Vision for the playing file; empty when the file or the engine leaves no choice.
    var dolbyVisionOptions: [StageDolbyVisionOption] { get }
    var dolbyVisionChoice: StageDolbyVisionChoice { get }
    /// Remembers the choice for this file and reloads the title where it is.
    func setDolbyVisionChoice(_ choice: StageDolbyVisionChoice)
    /// Looks at the file for what the rows' wording needs (HDR10+, FEL or MEL), once;
    /// `.optionsChanged` follows when something was learnt.
    func prepareDolbyVisionOptions()
    func shutdown()
}

extension StagePlaybackEngine {
    func setEngineOption(_ name: String, _ value: String) {}
    /// What the selected quality turned into ("Transcoded by Plex"); nil uses the panel's default wording.
    var playbackModeLabel: String? { nil }
    func playbackFacts() -> StagePlaybackFacts { StagePlaybackFacts() }
    var dolbyVisionOptions: [StageDolbyVisionOption] { [] }
    var dolbyVisionChoice: StageDolbyVisionChoice { .automatic }
    func setDolbyVisionChoice(_ choice: StageDolbyVisionChoice) {}
    func prepareDolbyVisionOptions() {}
}

@MainActor
enum StagePlaybackEngines {
    /// Resident memory of the app (the Mac's getAppMemoryUsage).
    nonisolated static func appMemoryBytes() -> Int? {
        var info = mach_task_basic_info()
        var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size) / 4
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: 1) {
                task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
            }
        }
        return result == KERN_SUCCESS ? Int(info.resident_size) : nil
    }

    static func make(_ backend: PlayerBackend) -> any StagePlaybackEngine {
        switch backend {
        case .mpv: return StageMPVEngine()
        case .avkit: return StageAVKitEngine()
        case .aether: return StageAetherEngine()
        }
    }
}

// MARK: - Audio session

// StageAudioLayoutFallback.c (the project has no bridging header in use, so the
// three C functions are named here).
@_silgen_name("flixor_install_audio_layout_fallback") private func flixor_install_audio_layout_fallback()
@_silgen_name("flixor_audio_layout_fallback_count") private func flixor_audio_layout_fallback_count() -> Int32
@_silgen_name("flixor_audio_layout_fallback_installed") private func flixor_audio_layout_fallback_installed() -> Int32

/// The app's audio session for watching video. mpv opens its audio output
/// inside whatever session the app has; without this it inherits the one left
/// by the muted trailer behind Home and Details, and on a real Apple TV the
/// output can fail to open (mpv then drops the audio track and plays silent).
enum StageAudioSession {
    static func prepareForPlayback() {
        // mpv gives up on audio when the output unit will not name its speaker
        // layout; see StageAudioLayoutFallback.c.
        flixor_install_audio_layout_fallback()
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        try? session.setActive(true)
        // A route with more channels than any speaker layout (an HDMI output
        // that reports 32) is one mpv cannot open as multichannel: start in stereo.
        if rawOutputChannels > 8 { fallBackToStereo() }
    }

    /// Stereo output for mpv. Its audio output asks the system for a speaker
    /// layout whenever the session reports more than two output channels; on
    /// some routes that request is refused (error -10879), mpv gives up on
    /// audio and plays silent. The system keeps such a route at its full
    /// channel count whatever the app prefers, so mpv is told the session has
    /// two channels: it then opens a plain stereo stream, which every route
    /// takes, and the Apple TV or the receiver upmixes as it is set to.
    static func fallBackToStereo() {
        let session = AVAudioSession.sharedInstance()
        try? session.setPreferredOutputNumberOfChannels(2)
        StageAudioChannelLimit.set(2)
    }

    /// For engines that hand audio to the system (AetherEngine): the mpv-only
    /// stereo limit is lifted, so AVPlayer and the engine see the route's real
    /// channel count. The session is not activated here: AetherEngine activates
    /// it after the TV's mode switch (AetherEngine guide, "Who owns the audio session").
    static func prepareForSystemAudio() {
        let wasLimited = StageAudioChannelLimit.current != nil
        StageAudioChannelLimit.set(nil)
        let session = AVAudioSession.sharedInstance()
        if wasLimited, session.preferredOutputNumberOfChannels == 2, session.maximumOutputNumberOfChannels > 2 {
            try? session.setPreferredOutputNumberOfChannels(session.maximumOutputNumberOfChannels)
        }
    }

    /// The route's real channel count, whatever limit mpv is being shown.
    static var rawOutputChannels: Int {
        AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.channels?.count ?? 0 }.max() ?? 0
    }

    /// One line for the log: where sound is going and how many channels it takes.
    static var summary: String {
        let session = AVAudioSession.sharedInstance()
        let ports = session.currentRoute.outputs.map { "\($0.portType.rawValue):\($0.channels?.count ?? 0)ch" }.joined(separator: ",")
        return "route=[\(ports)] maxChannels=\(session.maximumOutputNumberOfChannels) reportedChannels=\(session.outputNumberOfChannels) limit=\(StageAudioChannelLimit.current.map(String.init) ?? "none") layoutFallback=\(flixor_audio_layout_fallback_installed() == 1 ? "on" : "missing"):\(flixor_audio_layout_fallback_count())"
    }
}

/// Caps what `AVAudioSession.outputNumberOfChannels` answers, for mpv's audio
/// output (see `StageAudioSession.fallBackToStereo`). The getter is replaced
/// once; with no limit set it answers exactly what the system does.
enum StageAudioChannelLimit {
    private static let lock = NSLock()
    private static var limit: Int?
    private static var installed = false

    static var current: Int? {
        lock.lock(); defer { lock.unlock() }
        return limit
    }

    static func set(_ value: Int?) {
        lock.lock()
        limit = value
        let install = !installed
        installed = true
        lock.unlock()
        guard install else { return }
        let selector = #selector(getter: AVAudioSession.outputNumberOfChannels)
        guard let method = class_getInstanceMethod(AVAudioSession.self, selector) else { return }
        typealias Getter = @convention(c) (AnyObject, Selector) -> Int
        let original = unsafeBitCast(method_getImplementation(method), to: Getter.self)
        let replacement: @convention(block) (AnyObject) -> Int = { session in
            let real = original(session, selector)
            return StageAudioChannelLimit.current.map { min(real, $0) } ?? real
        }
        method_setImplementation(method, imp_implementationWithBlock(replacement))
    }
}

// MARK: - mpv

@MainActor
final class StageMPVEngine: StagePlaybackEngine {
    let controller: MPVPlayerController
    var onEvent: ((StageEngineEvent) -> Void)?
    let backend = PlayerBackend.mpv
    let reportsPlexProgress = false
    let capabilities = StageEngineCapabilities(
        subtitleDelay: true, audioDelay: true, subtitleStyling: true, chapters: true,
        quality: true, externalSubtitleTracks: true, aspect: true, liveSubtitleText: true
    )

    init() {
        StageAudioSession.prepareForPlayback()
        controller = MPVPlayerController()
        let defaults = UserDefaults.standard
        controller.coordinator.options = PlayerOptions(
            subtitleScale: 100,
            hardwareDecoding: defaults.hardwareDecoding,
            cacheMegabytes: defaults.bufferSize
        )
        controller.appliesTrackPreferences = false
        controller.autoSkipsMarkers = false
        controller.onPropertyChange = { [weak self] name, value in
            guard let self else { return }
            switch name {
            case PlayerProperty.timePos.rawValue: if let v = value as? Double { self.onEvent?(.time(v)) }
            case PlayerProperty.duration.rawValue: if let v = value as? Double { self.onEvent?(.duration(v)) }
            case PlayerProperty.pause.rawValue: if let v = value as? Bool { self.onEvent?(.paused(v)) }
            case PlayerProperty.pausedForCache.rawValue: if let v = value as? Bool { self.onEvent?(.buffering(v)) }
            case PlayerProperty.demuxerCacheDuration.rawValue: if let v = value as? Double { self.onEvent?(.buffered(v)) }
            case PlayerProperty.trackList.rawValue: self.onEvent?(.tracksChanged)
            case PlayerProperty.chapterList.rawValue: self.onEvent?(.chaptersChanged)
            case PlayerProperty.subText.rawValue: self.onEvent?(.subtitleText(value as? String ?? ""))
            default: break
            }
        }
        controller.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case "file-loaded": self.onEvent?(.loaded)
            case "file-ended": self.onEvent?(.ended)
            default: break
            }
        }
        controller.onPlaybackFailed = { [weak self] message in self?.onEvent?(.failed(message)) }
    }

    func makeView(aspect: PlayerAspectMode) -> AnyView {
        AnyView(MPVPlayerView(coordinator: controller.coordinator))
    }

    /// The title is a Plex item (mpv asks Plex for the stream itself).
    private(set) var isPlexLoad = false

    func load(_ url: String, headers: [String: String]) {
        isPlexLoad = PlexRef.isPlex(url)
        controller.loadFile(url, headers: headers)
    }
    func play() { controller.play() }
    func pause() { controller.pause() }
    func seek(to seconds: Double) { controller.seek(to: seconds) }
    func setRate(_ rate: Float) { controller.setPlaybackRate(rate) }
    var playbackModeLabel: String? { mpvPlexModeLabel }

    /// mpv's own description of each track of a type (ids are per type), for language and flags.
    private func rawTracks(_ type: PlayerTrack.TrackType) -> [Int: PlayerTrack] {
        Dictionary(controller.trackList().filter { $0.type == type }.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    }

    var audioTracks: [StageTrack] {
        let raw = rawTracks(.audio)
        return controller.audioOptions().map { option in
            let track = option.mpvTrackID.flatMap { raw[$0] }
            return StageTrack(
                id: option.id, title: Self.title(option.title, track: track),
                detail: Self.detail(option.subtitle, track: track),
                language: track?.language, isSelected: option.isSelected,
                isExternal: track?.isExternal ?? false, isForced: track?.isForced ?? false, isDefault: track?.isDefault ?? false
            )
        }
    }

    var subtitleTracks: [StageTrack] {
        let raw = rawTracks(.subtitle)
        return controller.subtitleOptions().map { option in
            let track = option.mpvTrackID.flatMap { raw[$0] }
            return StageTrack(
                id: option.id, title: Self.title(option.title, track: track),
                detail: Self.detail(option.subtitle, track: track),
                language: track?.language, isSelected: option.isSelected,
                isExternal: track?.isExternal ?? false,
                isForced: track?.isForced ?? (option.title.lowercased().contains("forced")),
                isDefault: track?.isDefault ?? false
            )
        }
    }

    /// "English" rather than "ENG" when mpv has no track title.
    private static func title(_ fallback: String, track: PlayerTrack?) -> String {
        guard let track else { return fallback }
        if let title = track.title, !title.isEmpty { return title }
        if let lang = track.language, !lang.isEmpty { return LanguageMatcher.displayName(for: lang) }
        return fallback
    }

    private static func detail(_ fallback: String?, track: PlayerTrack?) -> String? {
        // A Plex stream this session doesn't carry yet: pick it and the stream is rebuilt.
        guard let track else { return fallback?.replacingOccurrences(of: " • Reload required", with: "") }
        var parts: [String] = []
        if let title = track.title, !title.isEmpty, let lang = track.language, !lang.isEmpty {
            parts.append(LanguageMatcher.displayName(for: lang))
        }
        if let codec = track.codec, !codec.isEmpty { parts.append(codec.uppercased()) }
        if let channels = track.channels { parts.append(channels) }
        if track.isForced { parts.append("Forced") }
        return parts.isEmpty ? fallback : parts.joined(separator: " · ")
    }

    /// A track mpv has is switched directly; only a Plex stream it lacks goes through the
    /// controller (stream rebuild). Remembering choices is the session's job, so the
    /// controller's old tvos.* preference store is not written.
    func selectAudio(_ id: String) {
        guard let option = controller.audioOptions().first(where: { $0.id == id }) else { return }
        if let track = option.mpvTrackID { controller.selectAudioTrack(id: track); return }
        Task { await controller.selectAudioOption(option) }
    }

    func selectSubtitle(_ id: String?) {
        // Off also clears a Plex subtitle stream the session was rebuilt for.
        guard let id else { Task { await controller.selectSubtitleOption(nil) }; return }
        guard let option = controller.subtitleOptions().first(where: { $0.id == id }) else { return }
        if let track = option.mpvTrackID { controller.selectSubtitleTrack(id: track); return }
        Task { await controller.selectSubtitleOption(option) }
    }

    func addExternalSubtitle(file: URL, title: String, language: String) -> Bool {
        controller.command("sub-add", [file.path, "select", title, language])
        return true
    }

    func removeExternalSubtitles() {
        for track in controller.trackList() where track.type == .subtitle && track.isExternal {
            controller.command("sub-remove", [String(track.id)])
        }
    }

    func setSubtitleDelay(_ seconds: Double) { controller.setString("sub-delay", String(format: "%.3f", seconds)) }
    func setAudioDelay(_ seconds: Double) { controller.setString("audio-delay", String(format: "%.3f", seconds)) }

    /// The Mac's MPVPlayerController.applySubtitleAppearance.
    func applySubtitleAppearance(_ appearance: SubtitleAppearance, filterSDH: Bool) {
        let mpv = controller
        mpv.setString("sub-font-size", "\(appearance.fontSize)")
        let font = appearance.fontName.trimmingCharacters(in: .whitespacesAndNewlines)
        mpv.setString("sub-font", font.isEmpty ? "sans-serif" : font)
        mpv.setString("sub-bold", appearance.bold ? "yes" : "no")
        mpv.setString("sub-color", SubtitleAppearance.mpvColor(appearance.textColor))
        mpv.setString("sub-outline-size", String(format: "%.2f", appearance.borderSize))
        mpv.setString("sub-outline-color", SubtitleAppearance.mpvColor(appearance.borderColor))
        let opacity = min(1, max(0, appearance.backgroundOpacity))
        mpv.setString("sub-back-color", SubtitleAppearance.mpvColor(appearance.backgroundColor, alpha: opacity))
        mpv.setString("sub-border-style", opacity > 0 ? "background-box" : "outline-and-shadow")
        mpv.setString("sub-pos", "\(min(150, max(0, appearance.position)))")
        if filterSDH { mpv.setString("sub-filter-sdh", "yes") }
    }

    /// The Mac's PlayerViewModel+Aspect mapping to panscan / video-zoom / keepaspect.
    func applyAspect(_ mode: PlayerAspectMode, zoomStep: Int) {
        let zoom = PlayerAspectMode.zoomFactors[min(max(0, zoomStep), PlayerAspectMode.zoomFactors.count - 1)]
        controller.setString("panscan", mode == .fill ? "1.0" : "0.0")
        controller.setString("video-zoom", String(format: "%.4f", mode == .zoom ? log2(zoom) : 0))
        controller.setString("keepaspect", mode == .stretch ? "no" : "yes")
        controller.setString("video-aspect-override", "-1")
    }

    func liftSubtitles(_ lifted: Bool, position: Int) {
        controller.setString("sub-pos", "\(lifted ? min(position, 72) : min(150, max(0, position)))")
    }

    var chapters: [PlayerChapter] { controller.chapterList() }

    var availableQualities: [PlaybackQuality] { controller.availableQualities() }
    var selectedQuality: PlaybackQuality { controller.selectedQuality }
    func changeQuality(_ quality: PlaybackQuality) { Task { await controller.changeQuality(to: quality) } }

    func debugValue(_ name: String) -> String? { controller.getString(name) }
    func setEngineOption(_ name: String, _ value: String) { controller.setString(name, value) }

    /// The Mac's collectPerformanceStats, read from mpv's properties.
    func performanceStats() -> PerformanceStats {
        func string(_ name: String) -> String? { controller.getString(name).flatMap { $0.isEmpty ? nil : $0 } }
        func double(_ name: String) -> Double? { string(name).flatMap(Double.init) }
        func int(_ name: String) -> Int? { double(name).map { Int($0) } }
        var stats = PerformanceStats()
        stats.videoCodec = string("video-codec")
        stats.videoFormat = string("video-format")
        stats.videoWidth = int("video-params/w")
        stats.videoHeight = int("video-params/h")
        stats.videoFps = double("container-fps")
        stats.hwdecCurrent = string("hwdec-current")
        stats.pixelFormat = string("video-params/pixelformat")
        stats.hwPixelFormat = string("video-params/hw-pixelformat")
        stats.colorMatrix = string("video-params/colormatrix")
        stats.videoParamsPrimaries = string("video-params/primaries")
        stats.videoParamsGamma = string("video-params/gamma")
        stats.sigPeak = double("video-params/sig-peak")
        stats.maxLuma = double("video-params/max-luma")
        stats.minLuma = double("video-params/min-luma")
        stats.maxCll = double("video-params/max-cll")
        stats.maxFall = double("video-params/max-fall")
        stats.audioCodec = string("audio-codec-name")
        stats.audioChannels = int("audio-params/channel-count")
        stats.audioSampleRate = int("audio-params/samplerate")
        stats.videoBitrate = double("video-bitrate")
        stats.audioBitrate = double("audio-bitrate")
        stats.decoderFrameDropCount = int("decoder-frame-drop-count")
        stats.frameDropCount = int("frame-drop-count")
        stats.avsync = double("avsync")
        stats.estimatedVfFps = double("estimated-vf-fps")
        stats.displayFps = double("display-fps")
        stats.cacheUsed = int("cache-used")
        stats.cacheSpeed = double("cache-speed")
        stats.demuxerCacheDuration = double("demuxer-cache-duration")
        stats.appMemoryBytes = StagePlaybackEngines.appMemoryBytes()
        return stats
    }

    func shutdown() { controller.shutdown() }
}

// MARK: - AVKit

@MainActor
final class StageAVKitEngine: StagePlaybackEngine {
    let controller = AVKitPlayerController()
    var onEvent: ((StageEngineEvent) -> Void)?
    let backend = PlayerBackend.avkit
    /// AVKitPlayerController sends progress and the Plex timeline itself.
    let reportsPlexProgress = true
    let capabilities = StageEngineCapabilities(aspect: true, pictureInPicture: true)
    /// The picture's layer, kept for the whole session so a PiP window survives the player screen (StagePlayerPiP.swift).
    let pipHost = StagePiPLayerHost()

    @Published private var gravity: AVLayerVideoGravity = .resizeAspect
    private var cancellables: Set<AnyCancellable> = []
    private var audioGroup: AVMediaSelectionGroup?
    private var legibleGroup: AVMediaSelectionGroup?
    private var groupsItem: AVPlayerItem?
    private var lastDuration: Double = 0
    private var lastBufferedAhead: Double = 0

    init() {
        StageAudioSession.prepareForPlayback()
        controller.$currentTime.removeDuplicates().sink { [weak self] in self?.onEvent?(.time($0)) }.store(in: &cancellables)
        controller.$duration.removeDuplicates().sink { [weak self] in self?.onEvent?(.duration($0)) }.store(in: &cancellables)
        controller.$isPaused.removeDuplicates().sink { [weak self] in self?.onEvent?(.paused($0)) }.store(in: &cancellables)
        controller.$state.sink { [weak self] state in
            self?.onEvent?(.buffering(state == .buffering))
        }.store(in: &cancellables)
        controller.onEvent = { [weak self] event in
            guard let self else { return }
            switch event {
            case "file-loaded":
                self.loadGroups()
                self.onEvent?(.loaded)
            case "file-error":
                let message = self.controller.lastLoadError ?? (self.controller.player.currentItem?.error?.localizedDescription) ?? "The source could not be played."
                self.onEvent?(.failed(message))
            default: break
            }
        }
        NotificationCenter.default.publisher(for: .AVPlayerItemDidPlayToEndTime)
            .receive(on: RunLoop.main)
            .sink { [weak self] note in
                guard let self, (note.object as? AVPlayerItem) === self.controller.player.currentItem else { return }
                self.onEvent?(.ended)
            }
            .store(in: &cancellables)
        Timer.publish(every: 1, on: .main, in: .common).autoconnect()
            .sink { [weak self] _ in self?.reportBuffered() }
            .store(in: &cancellables)
    }

    func makeView(aspect: PlayerAspectMode) -> AnyView {
        AnyView(StageAVKitSurface(engine: self))
    }

    fileprivate var videoGravity: AVLayerVideoGravity { gravity }
    fileprivate var gravityPublisher: Published<AVLayerVideoGravity>.Publisher { $gravity }

    func load(_ url: String, headers: [String: String]) {
        lastDuration = 0
        audioGroup = nil
        legibleGroup = nil
        groupsItem = nil
        controller.loadFile(url, headers: headers)
    }

    func play() { controller.play() }
    func pause() { controller.pause() }
    func seek(to seconds: Double) { controller.seek(to: seconds) }
    func setRate(_ rate: Float) {
        controller.player.defaultRate = rate
        if !controller.isPaused { controller.player.rate = rate }
    }

    private func loadGroups() {
        guard let item = controller.player.currentItem else { return }
        let asset = item.asset
        Task { [weak self] in
            let audio = try? await asset.loadMediaSelectionGroup(for: .audible)
            let legible = try? await asset.loadMediaSelectionGroup(for: .legible)
            guard let self, self.controller.player.currentItem === item else { return }
            self.audioGroup = audio
            self.legibleGroup = legible
            self.groupsItem = item
            self.onEvent?(.tracksChanged)
        }
    }

    private func tracks(_ group: AVMediaSelectionGroup?, prefix: String, kind: String) -> [StageTrack] {
        guard let group, let item = controller.player.currentItem, item === groupsItem else { return [] }
        let selected = item.currentMediaSelection.selectedMediaOption(in: group)
        return group.options.enumerated().map { index, option in
            let language = option.extendedLanguageTag ?? option.locale?.identifier
            let name = option.displayName.isEmpty
                ? (language.map { LanguageMatcher.displayName(for: $0) } ?? "\(kind) \(index + 1)")
                : option.displayName
            let forced = option.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
            return StageTrack(
                id: "\(prefix)\(index)", title: name,
                detail: forced ? "Forced" : (option.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility) ? "SDH" : nil),
                language: language, isSelected: option == selected, isForced: forced
            )
        }
    }

    var audioTracks: [StageTrack] { tracks(audioGroup, prefix: "av-a-", kind: "Audio") }
    var subtitleTracks: [StageTrack] { tracks(legibleGroup, prefix: "av-s-", kind: "Subtitles") }

    func selectAudio(_ id: String) {
        guard let group = audioGroup, let item = controller.player.currentItem,
              let index = Int(id.dropFirst(5)), group.options.indices.contains(index) else { return }
        item.select(group.options[index], in: group)
        onEvent?(.tracksChanged)
    }

    func selectSubtitle(_ id: String?) {
        guard let group = legibleGroup, let item = controller.player.currentItem else { return }
        if let id, let index = Int(id.dropFirst(5)), group.options.indices.contains(index) {
            item.select(group.options[index], in: group)
        } else {
            item.select(nil, in: group)
        }
        onEvent?(.tracksChanged)
    }

    /// AVPlayer cannot add a side-loaded subtitle file: the overlay draws its cues.
    func addExternalSubtitle(file: URL, title: String, language: String) -> Bool {
        selectSubtitle(nil)
        return false
    }
    func removeExternalSubtitles() {}
    func setSubtitleDelay(_ seconds: Double) {}
    func setAudioDelay(_ seconds: Double) {}
    func applySubtitleAppearance(_ appearance: SubtitleAppearance, filterSDH: Bool) {}

    func applyAspect(_ mode: PlayerAspectMode, zoomStep: Int) {
        switch mode {
        case .fit: gravity = .resizeAspect
        case .fill, .zoom: gravity = .resizeAspectFill
        case .stretch: gravity = .resize
        }
    }

    func liftSubtitles(_ lifted: Bool, position: Int) {}

    let chapters: [PlayerChapter] = []
    let availableQualities: [PlaybackQuality] = []
    let selectedQuality: PlaybackQuality = .original
    func changeQuality(_ quality: PlaybackQuality) {}
    /// Plex's decision for the stream AVPlayer plays ("Direct Stream by Plex").
    var playbackModeLabel: String? { controller.plexModeLabel }

    /// What AVPlayer tells about the item: size, bitrates, dropped frames, buffer.
    func performanceStats() -> PerformanceStats {
        var stats = PerformanceStats()
        stats.appMemoryBytes = StagePlaybackEngines.appMemoryBytes()
        guard let item = controller.player.currentItem else { return stats }
        let size = item.presentationSize
        if size.width > 0 { stats.videoWidth = Int(size.width); stats.videoHeight = Int(size.height) }
        if let event = item.accessLog()?.events.last {
            if event.indicatedBitrate > 0 { stats.videoBitrate = event.indicatedBitrate }
            stats.frameDropCount = event.numberOfDroppedVideoFrames
            if event.observedBitrate > 0 { stats.cacheSpeed = event.observedBitrate / 8 }
        }
        stats.demuxerCacheDuration = lastBufferedAhead
        stats.decoderFrameDropCount = 0
        stats.hwdecCurrent = "AVFoundation"
        return stats
    }

    func debugValue(_ name: String) -> String? {
        guard let item = controller.player.currentItem else { return nil }
        switch name {
        case "aid":
            guard let group = audioGroup, let option = item.currentMediaSelection.selectedMediaOption(in: group) else { return nil }
            return group.options.firstIndex(of: option).map { "av-a-\($0) \(option.extendedLanguageTag ?? "")" }
        case "sid":
            guard let group = legibleGroup else { return nil }
            guard let option = item.currentMediaSelection.selectedMediaOption(in: group) else { return "no" }
            return group.options.firstIndex(of: option).map { "av-s-\($0) \(option.extendedLanguageTag ?? "")" }
        default:
            return nil
        }
    }

    private func reportBuffered() {
        guard let item = controller.player.currentItem else { return }
        // The item's duration, in case its KVO update came before anyone listened.
        let total = item.duration
        if total.isNumeric, total.seconds.isFinite, total.seconds > 0, abs(total.seconds - lastDuration) > 0.5 {
            lastDuration = total.seconds
            onEvent?(.duration(total.seconds))
        }
        let now = item.currentTime().seconds
        var ahead: Double = 0
        for value in item.loadedTimeRanges {
            let range = value.timeRangeValue
            let start = range.start.seconds
            let end = start + range.duration.seconds
            if start <= now + 0.5, end >= now { ahead = end - now; break }
        }
        lastBufferedAhead = max(0, ahead)
        onEvent?(.buffered(max(0, ahead)))
    }

    func shutdown() {
        cancellables.removeAll()
        controller.shutdown()
    }
}

/// The AVPlayer picture with no system controls (the overlay is ours).
private struct StageAVKitSurface: View {
    let engine: StageAVKitEngine
    @State private var gravity: AVLayerVideoGravity = .resizeAspect

    var body: some View {
        StagePiPLayerSurface(host: engine.pipHost, player: engine.controller.player, gravity: gravity)
            .onReceive(engine.gravityPublisher) { gravity = $0 }
    }
}
