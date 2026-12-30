//
//  PlayerBackend.swift
//  FlixorMac
//
//  Which engine plays films, episodes and Live TV, and makes the seek previews and X-Ray's
//  pictures. AetherEngine is the default; MPV can be chosen in Settings > Player. Before
//  macOS 26 the player also offers MPV for a title AetherEngine can't play, never by itself.
//

import Foundation

enum PlayerBackend: String, CaseIterable, Identifiable {
    case aether = "AetherEngine"
    case mpv = "MPV"

    var id: String { rawValue }

    /// Older macOS versions lack parts of the system player AetherEngine builds on.
    static var offersMPVFallback: Bool {
        #if FLIXOR_PLAYER_TEST
        if UserDefaults.standard.bool(forKey: "testOldMacOS") { return true }
        #endif
        if #available(macOS 26, *) { return false }
        return true
    }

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
        get { string(forKey: Keys.playerBackend).flatMap(PlayerBackend.init) ?? .aether }
        set { set(newValue.rawValue, forKey: Keys.playerBackend) }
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
