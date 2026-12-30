//
//  AetherEngineSettings.swift
//  FlixorMac
//
//  AetherEngine's own settings (Settings > Player), how Plex titles are requested, and the
//  Dolby Vision choice remembered for single files. Same keys, defaults and wording as the
//  Apple TV app (StagePlayerSettings.swift).
//

import FlixorAether
import Foundation

/// What happens to the enhancement layer of Dolby Vision Profile 7 (UHD Blu-ray).
enum DolbyVisionP7Mode: String, CaseIterable, Identifiable {
    /// The layer's brightness is folded into Profile 8.1.
    case curveFold
    #if FLIXOR_LIVE_TV
    /// Both layers are decoded and composed. Personal edition only.
    case dualLayer
    #endif
    /// Converted to Profile 8.1 without the layer.
    case baseLayer

    var id: String { rawValue }

    static var standard: DolbyVisionP7Mode {
        #if FLIXOR_LIVE_TV
        return .dualLayer
        #else
        return .curveFold
        #endif
    }

    var name: String {
        switch self {
        case .curveFold: return String(localized: "Curve Fold")
        #if FLIXOR_LIVE_TV
        case .dualLayer: return "Dual-Layer Composition"
        #endif
        case .baseLayer: return String(localized: "Base Layer Only")
        }
    }

    var detail: String {
        switch self {
        case .curveFold:
            return String(localized: "The enhancement layer’s brightness is folded into Profile 8.1 for Apple’s Dolby Vision decoder. Only fine detail and grain are lost. Applies from the next title")
        #if FLIXOR_LIVE_TV
        case .dualLayer:
            return "Both layers are decoded and composed for full detail, up to 4K at 30 fps. Used for titles whose second layer holds picture detail. Applies from the next title"
        #endif
        case .baseLayer:
            return String(localized: "Converted to Profile 8.1 without the enhancement layer, which starts fastest. Applies from the next title")
        }
    }
}

extension UserDefaults {
    private enum AetherKeys {
        static let losslessAudio = "aether.losslessAudio"
        static let objectAudio = "aether.objectAudio"
        static let objectAudioLayout = "aether.objectAudioLayout"
        static let dolbyVisionP7 = "aether.dolbyVisionP7"
        static let preferDirectPlay = "preferDirectPlay"
        static let allowDirectStream = "allowDirectStream"
        static let plexQuality = "plexDefaultQuality"
        static let statsAtStart = "showDebugInfo"
    }

    /// Surround tracks as multichannel PCM instead of Dolby Digital Plus 5.1.
    var aetherLosslessAudio: Bool {
        get { bool(forKey: AetherKeys.losslessAudio) }
        set { set(newValue, forKey: AetherKeys.losslessAudio) }
    }

    /// TrueHD Atmos and DTS:X keep their height channels (Beta).
    var aetherObjectAudio: Bool {
        get { bool(forKey: AetherKeys.objectAudio) }
        set { set(newValue, forKey: AetherKeys.objectAudio) }
    }

    var aetherObjectAudioLayout: SpatialSpeakerLayout {
        get { string(forKey: AetherKeys.objectAudioLayout).flatMap(SpatialSpeakerLayout.init(rawValue:)) ?? .l714 }
        set { set(newValue.rawValue, forKey: AetherKeys.objectAudioLayout) }
    }

    var aetherDolbyVisionP7: DolbyVisionP7Mode {
        get { string(forKey: AetherKeys.dolbyVisionP7).flatMap(DolbyVisionP7Mode.init) ?? .standard }
        set { set(newValue.rawValue, forKey: AetherKeys.dolbyVisionP7) }
    }

    /// Plex titles play from the original file when the server allows it.
    var preferDirectPlay: Bool {
        get { object(forKey: AetherKeys.preferDirectPlay) as? Bool ?? true }
        set { set(newValue, forKey: AetherKeys.preferDirectPlay) }
    }

    /// Plex may repackage a file without converting its picture.
    var allowDirectStream: Bool {
        get { object(forKey: AetherKeys.allowDirectStream) as? Bool ?? true }
        set { set(newValue, forKey: AetherKeys.allowDirectStream) }
    }

    /// The quality Plex titles start with.
    var plexDefaultQuality: PlaybackQuality {
        get { string(forKey: AetherKeys.plexQuality).flatMap(PlaybackQuality.init) ?? .original }
        set { set(newValue.rawValue, forKey: AetherKeys.plexQuality) }
    }

    /// The playback statistics show when a title starts.
    var showsPlaybackStatsAtStart: Bool {
        get { bool(forKey: AetherKeys.statsAtStart) }
        set { set(newValue, forKey: AetherKeys.statsAtStart) }
    }

    func resetAetherSettings() {
        [AetherKeys.losslessAudio, AetherKeys.objectAudio, AetherKeys.objectAudioLayout, AetherKeys.dolbyVisionP7,
         AetherKeys.preferDirectPlay, AetherKeys.allowDirectStream, AetherKeys.plexQuality, AetherKeys.statsAtStart].forEach { removeObject(forKey: $0) }
        playerBackend = .aether
    }
}

/// The settings as the engine's load options.
enum AetherOptions {
    /// Height channels need parts of macOS 26.
    static var canRenderHeights: Bool {
        guard AetherEngine.OptionalComponent.trueHDObjectAudio.isBuiltIn || AetherEngine.OptionalComponent.dtsxObjectAudio.isBuiltIn else { return false }
        if #available(macOS 26, *) { return true }
        return false
    }

    /// Buffer Size as parts of about four seconds each, which is how the engine counts.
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
        return seconds < 60 ? String(localized: "About \(seconds) seconds") : String(localized: "About \(seconds / 60) min")
    }

    static func apply(_ defaults: UserDefaults = .standard, to options: inout LoadOptions) {
        options.audioBridgeMode = defaults.aetherLosslessAudio ? .lossless : .surroundCompat
        options.objectAudioRendering = defaults.aetherObjectAudio && canRenderHeights ? .render(defaults.aetherObjectAudioLayout) : .off
        options.forwardBufferSegments = forwardSegments(megabytes: defaults.bufferSize)
        apply(DolbyVisionChoice(defaults.aetherDolbyVisionP7), to: &options)
    }

    static func apply(_ choice: DolbyVisionChoice, to options: inout LoadOptions) {
        guard choice != .automatic else { return }
        options.dolbyVisionHandling = choice == .off ? .baseLayerOnly : .automatic
        options.foldsDolbyVisionFEL = choice != .plain
        options.preferDualLayerDolbyVision = false
        #if FLIXOR_LIVE_TV
        options.preferDualLayerDolbyVision = choice == .dualLayer
        #endif
    }
}

// MARK: - Dolby Vision for one file

/// How the playing file's Dolby Vision is shown; `automatic` follows Settings.
enum DolbyVisionChoice: String {
    case automatic
    #if FLIXOR_LIVE_TV
    case dualLayer
    #endif
    case curveFold
    /// Profile 7 as 8.1, without the enhancement layer.
    case plain = "plain81"
    /// The HDR10, HDR10+ or HLG picture underneath.
    case off = "baseLayer"

    init(_ mode: DolbyVisionP7Mode) {
        switch mode {
        case .curveFold: self = .curveFold
        #if FLIXOR_LIVE_TV
        case .dualLayer: self = .dualLayer
        #endif
        case .baseLayer: self = .plain
        }
    }
}

struct DolbyVisionOption {
    let choice: DolbyVisionChoice
    let title: String
    let detail: String
}

/// The viewer's choice per file, newest last. The file's profile is kept with it, so the choice
/// can be offered (and undone) even when the file then plays without Dolby Vision.
struct DolbyVisionOverride: Codable, Equatable {
    let file: String
    let choice: String
    let profile: Int
    let compatibility: Int?

    private static let key = "player.dolbyVisionByFile"

    private static var all: [DolbyVisionOverride] {
        UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([DolbyVisionOverride].self, from: $0) } ?? []
    }

    static func find(_ file: String) -> DolbyVisionOverride? { all.last { $0.file == file } }

    /// `automatic` forgets the file.
    static func set(_ choice: DolbyVisionChoice, for file: String, profile: Int, compatibility: Int?) {
        var kept = all.filter { $0.file != file }
        if choice != .automatic { kept.append(DolbyVisionOverride(file: file, choice: choice.rawValue, profile: profile, compatibility: compatibility)) }
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(kept.suffix(300))), forKey: key)
    }
}
