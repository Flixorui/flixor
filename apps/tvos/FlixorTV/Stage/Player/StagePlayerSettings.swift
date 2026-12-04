//
//  StagePlayerSettings.swift
//  FlixorTV
//
//  Settings > Player, with the Mac's groups, wording, defaults and keys
//  (Views/Settings/PlayerSettingsView.swift): engine, buffering, seek steps,
//  playback and track languages, auto-skip, community skip data and subtitle
//  styling. Colours are the Mac player's preset swatches instead of a colour
//  wheel.
//
//  Left out because they cannot exist on an Apple TV: Max Volume (the remote
//  sets the TV's volume; apps have no volume boost), the keyboard-shortcut
//  wording of the seek rows (they are remote presses here) and MPV
//  Configuration (typing mpv properties and presets with a remote is not
//  practical; the Phone Setup form takes keys, not config files).
//

import FlixorAether
import SwiftUI

extension StageSettingsController {
    var playerSettingsPane: [StageSettingSection] {
        let defaults = UserDefaults.standard
        let profile = settings

        func toggle(_ id: String, _ title: String, _ subtitle: String?, get: Bool, enabled: Bool = true, set: @escaping (Bool) -> Void) -> StageSetting {
            StageSetting(id: id, title: title, subtitle: subtitle, kind: .toggle(get) { [weak self] in set($0); self?.refresh(); PlaybackEngineSettingsModel.notifyPlayer() }, enabled: enabled)
        }
        func choice<Value: Equatable>(_ id: String, _ title: String, _ subtitle: String?, options: [(Value, String)], current: Value, swatch: Color? = nil, set: @escaping (Value) -> Void) -> StageSetting {
            var list = options
            if !list.contains(where: { $0.0 == current }) { list.append((current, "\(current)")) }
            return StageSetting(
                id: id, title: title, subtitle: subtitle,
                kind: .choice(options: list.map(\.1), selected: list.firstIndex { $0.0 == current }) { [weak self] index in
                    set(list[index].0); self?.refresh(); PlaybackEngineSettingsModel.notifyPlayer()
                },
                swatch: swatch
            )
        }
        func colors(_ options: [(String, String)], current: String) -> [(String, String)] {
            options.contains { $0.1.caseInsensitiveCompare(current) == .orderedSame } ? options.map { ($0.1, $0.0) } : [(current, current)] + options.map { ($0.1, $0.0) }
        }
        func matching(_ hex: String, _ options: [(String, String)]) -> String {
            options.first { $0.1.caseInsensitiveCompare(hex) == .orderedSame }?.1 ?? hex
        }

        let speeds: [Double] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
        let textColors = StagePlayerController.textColors
        let boxColors = StagePlayerController.boxColors

        return [
            StageSettingSection(title: "Playback Engine", note: defaults.playerBackend.description, items: [
                choice("player.backend", "Playback Engine", "Plex, Stremio and direct sources play through this engine",
                       options: PlayerBackend.allCases.map { ($0, $0.settingsName) }, current: defaults.playerBackend) { defaults.playerBackend = $0 },
                toggle("player.directPlay", "Prefer Direct Play", "Play the original file when the Apple TV can", get: defaults.preferDirectPlay) { defaults.preferDirectPlay = $0 },
                toggle("player.directStream", "Allow Direct Stream", "Repackage without re-encoding when direct play isn't possible", get: defaults.allowDirectStream) { defaults.allowDirectStream = $0 },
                choice("player.quality", "Default Quality", "Plex quality for new sessions",
                       options: Array(PlaybackQuality.allCases.enumerated()).map { ($0.offset, $0.element.rawValue) }, current: profile.defaultQuality) { profile.defaultQuality = $0 },
            ]),
        ] + aetherSections + [
            StageSettingSection(title: "MPV Engine", note: "These two apply only when MPV plays.", items: [
                toggle("player.hwdec", "Hardware Decoding", "Use VideoToolbox for GPU-accelerated decoding", get: defaults.hardwareDecoding) { defaults.hardwareDecoding = $0 },
                toggle("player.hdr", "HDR / Dolby Vision", "Enable high dynamic range playback", get: defaults.hdrEnabled) { defaults.hdrEnabled = $0 },
            ]),
            StageSettingSection(title: "Buffering", note: "MPV keeps this much video in memory. AetherEngine reads ahead by time instead, on the Apple TV's temporary storage within its own space limit; it does not apply to Plex streams that Apple's player fetches itself.", items: [
                choice("player.buffer", "Buffer Size", "Amount of video data to pre-load",
                       options: [64, 128, 256, 512, 1024].map { ($0, "\($0) MB · AetherEngine \(StageAetherOptions.readAheadLabel(megabytes: $0))") }, current: defaults.bufferSize) { defaults.bufferSize = $0 },
            ]),
            StageSettingSection(title: "Seek Durations", items: [
                choice("player.seekSmall", "Small Seek", "One press left or right on the remote",
                       options: [5, 10, 15, 20, 30].map { ($0, "\($0) seconds") }, current: profile.seekTimeSmall) { profile.seekTimeSmall = $0 },
                choice("player.seekLarge", "Large Seek", "Holding left or right, or pressing it quickly",
                       options: [30, 60, 90, 120].map { ($0, "\($0) seconds") }, current: profile.seekTimeLarge) { profile.seekTimeLarge = $0 },
            ]),
            StageSettingSection(title: "Playback", items: [
                choice("player.speed", "Default Speed", "Playback speed for new sessions",
                       options: speeds.map { ($0, "\(String(format: "%g", $0))x") }, current: profile.defaultPlaybackSpeed) { profile.defaultPlaybackSpeed = $0 },
                toggle("player.autoplay", "Auto-Play Next", "Automatically play next episode", get: profile.autoPlayNext) { profile.autoPlayNext = $0 },
                toggle("player.tracks", "Remember Track Selection", "Remember audio/subtitle language choices", get: profile.rememberTrackSelections) { profile.rememberTrackSelections = $0 },
                choice("player.subLanguage", "Preferred Subtitle Language", "Used for auto-select, after languages remembered for a title",
                       options: PlaybackLanguageOption.subtitleOptions(including: defaults.preferredSubtitleLanguage).map { ($0.code, $0.name) },
                       current: defaults.preferredSubtitleLanguage) { defaults.preferredSubtitleLanguage = $0 },
                choice("player.audioLanguage", "Preferred Audio Language", "Used for auto-select, after languages remembered for a title",
                       options: PlaybackLanguageOption.audioOptions(including: defaults.preferredAudioLanguage).map { ($0.code, $0.name) },
                       current: defaults.preferredAudioLanguage) { defaults.preferredAudioLanguage = $0 },
                choice("player.subSource", "Subtitle Source Preference", "How internal and external subtitles are prioritized",
                       options: SubtitleSourcePreference.allCases.map { ($0, $0.description) }, current: defaults.subtitleSourcePreference) { defaults.subtitleSourcePreference = $0 },
                toggle("player.subAuto", "Auto-Select Subtitles", "Automatically choose matching subtitles after playback starts", get: defaults.enableSubtitleAutoSelect) { defaults.enableSubtitleAutoSelect = $0 },
                toggle("player.sdh", "Remove Hearing-Impaired Text", "Strip captions such as [MUSIC] and speaker names from text subtitles", get: defaults.subtitleFilterSDH) { defaults.subtitleFilterSDH = $0 },
                choice("player.aspect", "Video Aspect", "How video fills the player",
                       options: PlayerAspectMode.allCases.map { ($0, $0.displayName) }, current: defaults.playerAspectMode) { defaults.playerAspectMode = $0 },
            ]),
            StageSettingSection(title: "Auto-Skip", items: [
                toggle("player.skipIntro", "Skip Intro Automatically", "Auto-skip detected intro segments", get: profile.skipIntroAutomatically) { profile.skipIntroAutomatically = $0 },
                toggle("player.skipCredits", "Skip Credits Automatically", "Auto-skip detected credits segments", get: profile.skipCreditsAutomatically) { profile.skipCreditsAutomatically = $0 },
                toggle("player.skipRecap", "Skip Recaps Automatically", "Auto-skip detected \u{201C}previously on\u{201D} recaps", get: defaults.skipRecapAutomatically) { defaults.skipRecapAutomatically = $0 },
                choice("player.skipDelay", "Skip Delay", "Seconds before auto-skipping",
                       options: [1, 2, 3, 5, 8, 10, 15, 20, 30].map { ($0, "\($0)s") }, current: defaults.autoSkipDelay) { defaults.autoSkipDelay = $0 },
                choice("player.creditsFallback", "Credits Fallback", "Show 'Next' button X seconds before end",
                       options: stride(from: 10, through: 120, by: 5).map { ($0, "\($0)s") }, current: defaults.creditsCountdownFallback) { defaults.creditsCountdownFallback = $0 },
            ]),
            StageSettingSection(title: "Skip Data", items: [
                toggle("player.community", "Community Skip Data", "Queries IntroDB and AniSkip for the current title's intro and credits timings",
                       get: defaults.communitySkipSegmentsEnabled) { defaults.communitySkipSegmentsEnabled = $0 },
                StageSetting(
                    id: "player.animeSkip", title: "Anime-Skip Client ID",
                    subtitle: "Optional. Your own ID from anime-skip.com adds its timings for anime",
                    kind: .text(value: defaults.animeSkipClientId, placeholder: "Optional", secure: false) { [weak self] in
                        defaults.animeSkipClientId = $0
                        self?.refresh()
                    },
                    enabled: defaults.communitySkipSegmentsEnabled
                ),
            ]),
            StageSettingSection(title: "Subtitle Styling", note: "Applies to plain text subtitles in AetherEngine and MPV. MPV keeps the look of styled ASS subtitles; image subtitles (PGS, VobSub) keep their own look in both.", items: [
                choice("player.subFont", "Font", "Applies to plain text subtitles",
                       options: [("", "Default")] + StagePlayerController.fonts.map { ($0, $0) }, current: defaults.subtitleFontName) { defaults.subtitleFontName = $0 },
                choice("player.subSize", "Font Size", "Subtitle text size",
                       options: stride(from: 15, through: 80, by: 5).map { ($0, "\($0)") }, current: defaults.subtitleFontSize) { defaults.subtitleFontSize = $0 },
                toggle("player.subBold", "Bold", nil, get: defaults.subtitleBold) { defaults.subtitleBold = $0 },
                choice("player.subPosition", "Vertical Position", "100 is the bottom of the picture; lower values move it up",
                       options: stride(from: 0, through: 100, by: 5).map { ($0, "\($0)") }, current: defaults.subtitlePosition) { defaults.subtitlePosition = $0 },
                choice("player.subColor", "Text Color", nil, options: colors(textColors, current: defaults.subtitleTextColor),
                       current: matching(defaults.subtitleTextColor, textColors), swatch: Color(hex: defaults.subtitleTextColor)) { defaults.subtitleTextColor = $0 },
                choice("player.subBorder", "Border Size", nil,
                       options: stride(from: 0.0, through: 5.0, by: 0.5).map { ($0, String(format: "%.1f", $0)) }, current: defaults.subtitleBorderSize) { defaults.subtitleBorderSize = $0 },
                choice("player.subBorderColor", "Border Color", nil, options: colors(boxColors, current: defaults.subtitleBorderColor),
                       current: matching(defaults.subtitleBorderColor, boxColors), swatch: Color(hex: defaults.subtitleBorderColor)) { defaults.subtitleBorderColor = $0 },
                choice("player.subBackOpacity", "Background Opacity", nil,
                       options: (0...10).map { (Double($0) / 10, "\($0 * 10)%") }, current: (defaults.subtitleBackgroundOpacity * 10).rounded() / 10) { defaults.subtitleBackgroundOpacity = $0 },
                choice("player.subBackColor", "Background Color", nil, options: colors(boxColors, current: defaults.subtitleBackgroundColor),
                       current: matching(defaults.subtitleBackgroundColor, boxColors), swatch: Color(hex: defaults.subtitleBackgroundColor)) { defaults.subtitleBackgroundColor = $0 },
            ]),
            StageSettingSection(title: "Diagnostics", items: [
                toggle("player.debug", "Playback Statistics", "Codec, bitrate and dropped frames over the video when playback starts (Options > Playback Stats in the player)",
                       get: defaults.showDebugInfo) { defaults.showDebugInfo = $0 },
            ]),
            StageSettingSection(title: nil, items: [
                StageSetting(id: "player.reset", title: "Reset to Defaults", subtitle: nil, kind: .action { [weak self] in
                    self?.navigator?.pick(title: "Reset player settings?", options: ["Reset to Defaults", "Cancel"], selected: nil) { index in
                        guard index == 0 else { return }
                        let profile = TVProfileSettings.shared
                        defaults.resetStagePlayerSettings()
                        defaults.resetAetherSettings()
                        profile.seekTimeSmall = 10
                        profile.seekTimeLarge = 30
                        profile.defaultPlaybackSpeed = 1.0
                        profile.autoPlayNext = true
                        profile.skipIntroAutomatically = true
                        profile.skipCreditsAutomatically = true
                        profile.rememberTrackSelections = true
                        PlaybackEngineSettingsModel.notifyPlayer()
                        self?.refresh()
                    }
                }, destructive: true),
            ]),
        ]
    }
}

// MARK: - AetherEngine options

/// Settings > Player > Dolby Vision Profile 7 (UHD Blu-ray): what AetherEngine does with a
/// Profile 7 source's enhancement layer (docs/dolby-vision-fel.md).
enum StageDolbyVisionP7Mode: String, CaseIterable {
    /// `foldsDolbyVisionFEL` (the docs' recommendation): native route, luma curve lifted per scene.
    case curveFold
    /// `preferDualLayerDolbyVision`: both layers decoded and composed on the GPU (software host).
    case dualLayer
    /// `foldsDolbyVisionFEL = false`: plain 8.1 conversion, the enhancement layer dropped.
    case baseLayer

    var label: String {
        switch self {
        case .curveFold: return "Curve Fold (recommended)"
        case .dualLayer: return "Dual-Layer Composition"
        case .baseLayer: return "Base Layer Only"
        }
    }

    /// The name without the hint, for the player's info.
    var shortName: String {
        switch self {
        case .curveFold: return "Curve Fold"
        case .dualLayer: return "Dual-Layer Composition"
        case .baseLayer: return "Base Layer Only"
        }
    }

    /// The section note for the selected mode (three lines at most).
    var detail: String {
        switch self {
        case .curveFold:
            return "Curve Fold: the enhancement layer's brightness is folded into Profile 8.1 for Apple's Dolby Vision decoder. Keeps Picture in Picture, AirPlay and scrub previews; only fine detail and grain are lost. Applies from the next title."
        case .dualLayer:
            return "Dual-Layer Composition: both layers are decoded and composed on the GPU for full detail. No Picture in Picture or AirPlay video, base-layer scrub previews, Atmos (DD+) without heights unless Height Channels is on, 4K up to 30 fps only. Used for FEL titles, from the next title."
        case .baseLayer:
            return "Base Layer Only: plain conversion to Profile 8.1 without the enhancement layer, which starts fastest. FEL titles lose their refinement; MEL titles look the same. Applies from the next title."
        }
    }

    /// The modes this build can do (each needs its package trait).
    static var available: [StageDolbyVisionP7Mode] {
        allCases.filter {
            switch $0 {
            case .curveFold: return AetherEngine.OptionalComponent.dolbyVisionFelCurves.isBuiltIn
            case .dualLayer: return AetherEngine.OptionalComponent.dualLayerDolbyVision.isBuiltIn
            case .baseLayer: return true
            }
        }
    }
}

extension UserDefaults {
    private enum AetherKeys {
        static let losslessAudio = "aether.losslessAudio"
        static let objectAudio = "aether.objectAudio"
        static let objectAudioLayout = "aether.objectAudioLayout"
        static let dolbyVisionP7 = "aether.dolbyVisionP7"
    }

    /// `audioBridgeMode = .lossless`; off (`.surroundCompat`, the engine's default) by default.
    var aetherLosslessAudio: Bool {
        get { bool(forKey: AetherKeys.losslessAudio) }
        set { set(newValue, forKey: AetherKeys.losslessAudio) }
    }

    /// `objectAudioRendering`; off by default (Beta).
    var aetherObjectAudio: Bool {
        get { bool(forKey: AetherKeys.objectAudio) }
        set { set(newValue, forKey: AetherKeys.objectAudio) }
    }

    var aetherObjectAudioLayout: SpatialSpeakerLayout {
        get { string(forKey: AetherKeys.objectAudioLayout).flatMap(SpatialSpeakerLayout.init(rawValue:)) ?? .l714 }
        set { set(newValue.rawValue, forKey: AetherKeys.objectAudioLayout) }
    }

    var aetherDolbyVisionP7: StageDolbyVisionP7Mode {
        get {
            let stored = string(forKey: AetherKeys.dolbyVisionP7).flatMap(StageDolbyVisionP7Mode.init(rawValue:)) ?? .curveFold
            let available = StageDolbyVisionP7Mode.available
            return available.contains(stored) ? stored : (available.first ?? .baseLayer)
        }
        set { set(newValue.rawValue, forKey: AetherKeys.dolbyVisionP7) }
    }

    func resetAetherSettings() {
        [AetherKeys.losslessAudio, AetherKeys.objectAudio, AetherKeys.objectAudioLayout, AetherKeys.dolbyVisionP7].forEach { removeObject(forKey: $0) }
    }
}

/// The LoadOptions the settings above turn into, and how the app describes them.
enum StageAetherOptions {
    /// Height rendering exists in this build (traits) and on this tvOS (26 or later).
    static var objectAudioBuiltIn: Bool {
        AetherEngine.OptionalComponent.trueHDObjectAudio.isBuiltIn || AetherEngine.OptionalComponent.dtsxObjectAudio.isBuiltIn
    }

    static var objectAudioSupportedOS: Bool {
        if #available(tvOS 26.0, *) { return true }
        return false
    }

    /// Buffer Size (MB, the Mac's mpv setting) as AetherEngine segments of about 4 s
    /// (`forwardBufferSegments`; the engine's own default is 10, about 40 s).
    static func forwardSegments(megabytes: Int) -> Int {
        switch megabytes {
        case ..<96: return 10
        case ..<192: return 15
        case ..<384: return 30
        case ..<768: return 75
        default: return 150
        }
    }

    static func readAheadLabel(megabytes: Int) -> String {
        let seconds = forwardSegments(megabytes: megabytes) * 4
        return seconds < 60 ? "~\(seconds) s ahead" : "~\(seconds / 60) min ahead"
    }

    static func apply(to options: inout LoadOptions, defaults: UserDefaults = .standard) {
        options.audioBridgeMode = defaults.aetherLosslessAudio ? .lossless : .surroundCompat
        options.objectAudioRendering = defaults.aetherObjectAudio && objectAudioBuiltIn && objectAudioSupportedOS
            ? .render(defaults.aetherObjectAudioLayout) : .off
        options.forwardBufferSegments = forwardSegments(megabytes: defaults.bufferSize)
        switch defaults.aetherDolbyVisionP7 {
        case .curveFold:
            options.foldsDolbyVisionFEL = true
            options.preferDualLayerDolbyVision = false
        case .dualLayer:
            options.foldsDolbyVisionFEL = true
            options.preferDualLayerDolbyVision = true
        case .baseLayer:
            options.foldsDolbyVisionFEL = false
            options.preferDualLayerDolbyVision = false
        }
    }

    /// For the console: "bridge=lossless objects=7.1.4 buffer=15 dvp7=curveFold".
    static func summary(_ options: LoadOptions) -> String {
        let objects: String
        switch options.objectAudioRendering {
        case .off: objects = "off"
        case .render(let layout), .apac(let layout), .lpcm(let layout): objects = layout.rawValue
        }
        let dv = options.preferDualLayerDolbyVision ? "dualLayer" : (options.foldsDolbyVisionFEL ? "curveFold" : "baseLayer")
        return "bridge=\(options.audioBridgeMode.rawValue) objects=\(objects) buffer=\(options.forwardBufferSegments.map(String.init) ?? "default") dvp7=\(dv)"
    }
}

extension StageSettingsController {
    /// Settings > Player > AetherEngine: the engine's audio and Dolby Vision options.
    var aetherSections: [StageSettingSection] {
        let defaults = UserDefaults.standard
        var items: [StageSetting] = [
            StageSetting(
                id: "player.aether.lossless", title: "Lossless Audio",
                subtitle: "TrueHD, DTS-HD MA, DTS and PCM tracks as multichannel PCM",
                kind: .toggle(defaults.aetherLosslessAudio) { [weak self] in defaults.aetherLosslessAudio = $0; self?.refresh(); PlaybackEngineSettingsModel.notifyPlayer() }
            ),
        ]
        if StageAetherOptions.objectAudioBuiltIn {
            let supported = StageAetherOptions.objectAudioSupportedOS
            items.append(StageSetting(
                id: "player.aether.objectAudio", title: "Atmos & DTS:X Height Channels (Beta)",
                subtitle: supported
                    ? "TrueHD Atmos and DTS:X keep their heights (48 kHz tracks)"
                    : "Needs tvOS 26 or later",
                kind: .toggle(defaults.aetherObjectAudio && supported) { [weak self] in defaults.aetherObjectAudio = $0; self?.refresh(); PlaybackEngineSettingsModel.notifyPlayer() },
                enabled: supported
            ))
            let layouts = SpatialSpeakerLayout.allCases
            let current = defaults.aetherObjectAudioLayout
            items.append(StageSetting(
                id: "player.aether.objectLayout", title: "Height Speaker Layout",
                subtitle: "The speakers your receiver drives",
                kind: .choice(options: layouts.map(\.rawValue), selected: layouts.firstIndex(of: current)) { [weak self] index in
                    defaults.aetherObjectAudioLayout = layouts[index]; self?.refresh(); PlaybackEngineSettingsModel.notifyPlayer()
                },
                enabled: supported && defaults.aetherObjectAudio
            ))
        }
        var audioNote = "Lossless Audio on: sent bit for bit up to 7.1; needs an AV receiver over HDMI or an eARC soundbar. Off: re-encoded to Dolby Digital Plus 5.1 (lossy), which any receiver or soundbar plays, also over ARC."
        if StageAetherOptions.objectAudioBuiltIn {
            audioNote += " Height Channels sends a PCM mix with heights that the Apple TV delivers to Atmos receivers as Dolby MAT."
        }
        let modes = StageDolbyVisionP7Mode.available
        let mode = defaults.aetherDolbyVisionP7
        let dolbyVision = StageSetting(
            id: "player.aether.dvp7", title: "Dolby Vision Profile 7 (UHD Blu-ray)",
            subtitle: "What happens to the enhancement layer",
            kind: .choice(options: modes.map(\.label), selected: modes.firstIndex(of: mode)) { [weak self] index in
                defaults.aetherDolbyVisionP7 = modes[index]; self?.refresh(); PlaybackEngineSettingsModel.notifyPlayer()
            }
        )
        return [
            StageSettingSection(title: "AetherEngine Audio", note: audioNote, items: items),
            StageSettingSection(title: "AetherEngine Dolby Vision", note: mode.detail, items: [dolbyVision]),
        ]
    }
}
