//
//  PlayerBackend.swift
//  FlixorMac
//
//  Which engine plays films, episodes and Live TV, and makes the seek previews and X-Ray's
//  pictures. AetherEngine is the default; MPV stays behind a hidden setting until it is removed:
//    defaults write com.flixor.mac playerBackend MPV
//

import Foundation

enum PlayerBackend: String {
    case mpv = "MPV"
    case aether = "AetherEngine"

    @MainActor
    func makeEngine() -> PlaybackEngine {
        self == .aether ? AetherPlaybackEngine() : MPVPlayerController()
    }
}

extension UserDefaults {
    private enum Keys {
        static let playerBackend = "playerBackend"
        static let raiseQuietAudio = "raiseQuietAudio"
        static let movedToAether = "playerSettingsMovedToAether"
    }

    var playerBackend: PlayerBackend {
        string(forKey: Keys.playerBackend).flatMap(PlayerBackend.init) ?? .aether
    }

    /// AetherEngine only: brings quiet soundtracks up to a normal level. Off by default,
    /// because Dolby Atmos then plays as plain multichannel sound.
    var raiseQuietAudio: Bool {
        get { bool(forKey: Keys.raiseQuietAudio) }
        set { set(newValue, forKey: Keys.raiseQuietAudio) }
    }

    /// Once, when a version from before AetherEngine was the default is updated.
    /// Hardware decoding, HDR, buffer size, languages and subtitle looks are the same settings on
    /// both engines and need nothing. Custom MPV properties stay on disk, unused.
    func movePlayerSettingsToAether() {
        guard !bool(forKey: Keys.movedToAether) else { return }
        set(true, forKey: Keys.movedToAether)

        // Older versions stored "MPV" (or "AVPlayer") when it was the only choice.
        removeObject(forKey: Keys.playerBackend)

        // The one custom property with a switch of its own. The entries are kept per profile.
        struct Entry: Decodable { let key, value: String; let isEnabled: Bool }
        let entries = dictionaryRepresentation()
            .filter { $0.key.hasSuffix("mpvConfigEntries") }
            .compactMap { $0.value as? Data }
            .flatMap { (try? JSONDecoder().decode([Entry].self, from: $0)) ?? [] }
        if entries.contains(where: { $0.isEnabled && $0.key == "hwdec" && $0.value == "no" }) {
            hardwareDecoding = false
        }
    }
}
