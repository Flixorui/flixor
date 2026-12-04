//
//  PlayerBackend.swift
//  FlixorTV
//
//  Player backend selection (AVKit, MPV or AetherEngine)
//

import Foundation

/// Available player backends
enum PlayerBackend: String, CaseIterable, Codable, Hashable, Identifiable {
    case avkit = "AVKit (Native)"
    case mpv = "MPV (FFmpeg)"
    case aether = "AetherEngine"

    var id: String { rawValue }

    /// The engine used until one is chosen in Settings > Player. AetherEngine
    /// hands sound and HDR to the system (surround, Atmos, Dolby Vision); a
    /// title it cannot start is played on MPV instead (StagePlayerSession).
    static let defaultBackend: PlayerBackend = .aether

    /// A stored or launch-argument value: the raw value, or the short names
    /// "mpv", "avkit" and "aether". Anything else is nil (callers use `defaultBackend`).
    init?(stored value: String?) {
        guard let value = value?.trimmingCharacters(in: .whitespaces), !value.isEmpty else { return nil }
        if let backend = PlayerBackend(rawValue: value) { self = backend; return }
        switch value.lowercased() {
        case "mpv": self = .mpv
        case "avkit": self = .avkit
        case "aether", "aetherengine": self = .aether
        default: return nil
        }
    }

    var displayName: String { rawValue }

    /// The engine's name in Settings, marking the default ("AetherEngine (Default)").
    var settingsName: String { self == .defaultBackend ? "\(rawValue) (Default)" : rawValue }

    /// For logs and the UI tests' focus readout.
    var shortName: String {
        switch self {
        case .avkit: return "avkit"
        case .mpv: return "mpv"
        case .aether: return "aether"
        }
    }

    var description: String {
        switch self {
        case .avkit:
            return "Native Apple player with full HDR support (10-bit+)"
        case .mpv:
            return "MPVKit-backed player with gpu-next and advanced codec support"
        case .aether:
            return "The default. FFmpeg reads the file and Apple's player shows it, so the TV switches to HDR or Dolby Vision and Dolby Atmos passes through. Subtitles are drawn by Flixor. A title it cannot start plays on MPV instead."
        }
    }

    var detailedDescription: String {
        switch self {
        case .avkit:
            return """
            • Full HDR10/Dolby Vision support
            • 10-bit+ color depth via Metal
            • Native PiP, AirPlay, Spatial Audio
            • DirectStream: MKV → HLS remux (no transcode)
            • Lower CPU/memory usage
            """
        case .mpv:
            return """
            • Direct MKV playback (no remux)
            • gpu-next + MoltenVK rendering path
            • Advanced codec/subtitle track support
            • Better format resilience for Plex libraries
            """
        case .aether:
            return """
            • Direct MKV playback (FFmpeg demux, VideoToolbox decode)
            • The TV switches to HDR10 / Dolby Vision; Dolby Atmos passthrough
            • Text and image subtitles, addon subtitles
            • A title it cannot start plays on MPV instead
            """
        }
    }

    var supportsNativeHDR: Bool {
        switch self {
        case .avkit: return true
        case .mpv: return true
        case .aether: return true
        }
    }

    var supportsMKVDirectPlay: Bool {
        switch self {
        case .avkit: return false  // Needs DirectStream (remux to HLS/MP4)
        case .mpv: return true     // Native MKV support
        case .aether: return true  // FFmpeg demux
        }
    }

    var supportsNativeControls: Bool {
        switch self {
        case .avkit: return true   // Native tvOS controls
        case .mpv: return false    // Custom controls only
        case .aether: return false // Custom controls only
        }
    }

    var supports10BitColor: Bool {
        switch self {
        case .avkit: return true
        case .mpv: return true
        case .aether: return true
        }
    }
}
