//
//  StagePlayerShims.swift
//  FlixorTV
//
//  What the Mac's player services (compiled in from Stage/Shared/Player) expect
//  from the rest of the Mac app: the player's value types and the Mac's player
//  settings with their keys and defaults (profile-scoped like on the Mac).
//
//  Settings the Apple TV already stored before the revamp (seek steps, speed,
//  auto-play, auto-skip intro/credits, remember tracks) keep their existing
//  tvOS keys in AppState.swift, so nobody loses a choice they made.
//

import Foundation

// MARK: - Value types (ViewModels/PlayerViewModel+Types.swift on the Mac)

struct PlayerMarker: Codable, Identifiable, Equatable {
    let id: String
    /// "intro", "credits", "recap", "preview", "postcredits"
    let type: String
    /// Milliseconds.
    let startTimeOffset: Int
    /// Milliseconds.
    let endTimeOffset: Int
}

struct EpisodeMetadata: Codable, Identifiable, Equatable {
    let ratingKey: String
    let title: String
    let index: Int?
    let parentIndex: Int?
    let thumb: String?
    let summary: String?
    let viewOffset: Int?
    let duration: Int?
    let viewCount: Int?

    var id: String { ratingKey }

    static func == (lhs: EpisodeMetadata, rhs: EpisodeMetadata) -> Bool {
        lhs.ratingKey == rhs.ratingKey
    }
}

/// The Mac's aspect modes (ViewModels/PlayerViewModel+Engine.swift).
enum PlayerAspectMode: String, CaseIterable, Identifiable, Codable {
    case fit
    case fill
    case zoom
    case stretch

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fit: return String(localized: "Fit")
        case .fill: return String(localized: "Fill")
        case .zoom: return String(localized: "Zoom")
        case .stretch: return String(localized: "Stretch")
        }
    }

    var systemImage: String {
        switch self {
        case .fit: return "rectangle.arrowtriangle.2.inward"
        case .fill: return "rectangle.arrowtriangle.2.outward"
        case .zoom: return "plus.magnifyingglass"
        case .stretch: return "arrow.left.and.right.square"
        }
    }

    static let zoomFactors: [Double] = [1.1, 1.2, 1.33, 1.5, 1.75, 2.0]
}

/// Subtitle styling (Services/API/MPVPlayerController.swift on the Mac).
struct SubtitleAppearance: Equatable {
    var fontSize: Int
    var fontName: String
    var bold: Bool
    var textColor: String
    var borderSize: Double
    var borderColor: String
    var backgroundColor: String
    var backgroundOpacity: Double
    var position: Int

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

    /// mpv colour string: "#RRGGBB", or "#AARRGGBB" when `alpha` is given.
    static func mpvColor(_ hex: String, alpha: Double? = nil) -> String {
        var digits = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("#") { digits.removeFirst() }
        digits = digits.uppercased()
        guard digits.allSatisfy(\.isHexDigit), digits.count == 6 || digits.count == 8 else {
            return alpha.map { String(format: "#%02XFFFFFF", Int(($0 * 255).rounded())) } ?? "#FFFFFF"
        }
        let rgb = String(digits.suffix(6))
        guard let alpha else { return "#\(digits)" }
        return String(format: "#%02X", Int((min(1, max(0, alpha)) * 255).rounded())) + rgb
    }
}

// MARK: - The Mac's player settings (Extensions/UserDefaults+Extensions.swift)

extension UserDefaults {
    private enum MacPlayerKeys {
        static let bufferSize = "mpvBufferSize"
        static let hardwareDecoding = "mpvHardwareDecoding"
        static let hdrEnabled = "mpvHdrEnabled"
        static let autoSkipDelay = "autoSkipDelay"
        static let creditsCountdownFallback = "creditsCountdownFallback"
        static let preferredSubtitleLanguage = "preferredSubtitleLanguage"
        static let preferredAudioLanguage = "preferredAudioLanguage"
        static let subtitleSourcePreference = "subtitleSourcePreference"
        static let enableSubtitleAutoSelect = "enableSubtitleAutoSelect"
        static let subtitleFontSize = "subtitleFontSize"
        static let subtitleTextColor = "subtitleTextColor"
        static let subtitleBorderSize = "subtitleBorderSize"
        static let subtitleBorderColor = "subtitleBorderColor"
        static let subtitleBackgroundColor = "subtitleBackgroundColor"
        static let subtitleBackgroundOpacity = "subtitleBackgroundOpacity"
    }

    /// Buffer size in MB (64, 128, 256, 512, 1024). Device-wide, as on the Mac.
    var bufferSize: Int {
        get { object(forKey: MacPlayerKeys.bufferSize) as? Int ?? 128 }
        set { set(newValue, forKey: MacPlayerKeys.bufferSize) }
    }

    /// VideoToolbox decoding. Device-wide.
    var hardwareDecoding: Bool {
        get { object(forKey: MacPlayerKeys.hardwareDecoding) as? Bool ?? true }
        set { set(newValue, forKey: MacPlayerKeys.hardwareDecoding) }
    }

    /// HDR / Dolby Vision output. Device-wide.
    var hdrEnabled: Bool {
        get { object(forKey: MacPlayerKeys.hdrEnabled) as? Bool ?? true }
        set { set(newValue, forKey: MacPlayerKeys.hdrEnabled) }
    }

    var autoSkipDelay: Int {
        get { object(forKey: profileKey(MacPlayerKeys.autoSkipDelay)) as? Int ?? 5 }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.autoSkipDelay)) }
    }

    var creditsCountdownFallback: Int {
        get { object(forKey: profileKey(MacPlayerKeys.creditsCountdownFallback)) as? Int ?? 30 }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.creditsCountdownFallback)) }
    }

    var preferredSubtitleLanguage: String {
        get { string(forKey: profileKey(MacPlayerKeys.preferredSubtitleLanguage)) ?? "en" }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.preferredSubtitleLanguage)) }
    }

    var preferredAudioLanguage: String {
        get { string(forKey: profileKey(MacPlayerKeys.preferredAudioLanguage)) ?? "" }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.preferredAudioLanguage)) }
    }

    var subtitleSourcePreference: SubtitleSourcePreference {
        get {
            string(forKey: profileKey(MacPlayerKeys.subtitleSourcePreference)).flatMap(SubtitleSourcePreference.init(rawValue:)) ?? .internal
        }
        set { set(newValue.rawValue, forKey: profileKey(MacPlayerKeys.subtitleSourcePreference)) }
    }

    var enableSubtitleAutoSelect: Bool {
        get { object(forKey: profileKey(MacPlayerKeys.enableSubtitleAutoSelect)) as? Bool ?? true }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.enableSubtitleAutoSelect)) }
    }

    var subtitleFontSize: Int {
        get { object(forKey: profileKey(MacPlayerKeys.subtitleFontSize)) as? Int ?? 55 }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.subtitleFontSize)) }
    }

    var subtitleTextColor: String {
        get { string(forKey: profileKey(MacPlayerKeys.subtitleTextColor)) ?? "#FFFFFF" }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.subtitleTextColor)) }
    }

    var subtitleBorderSize: Double {
        get { object(forKey: profileKey(MacPlayerKeys.subtitleBorderSize)) as? Double ?? 3.0 }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.subtitleBorderSize)) }
    }

    var subtitleBorderColor: String {
        get { string(forKey: profileKey(MacPlayerKeys.subtitleBorderColor)) ?? "#000000" }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.subtitleBorderColor)) }
    }

    var subtitleBackgroundColor: String {
        get { string(forKey: profileKey(MacPlayerKeys.subtitleBackgroundColor)) ?? "#000000" }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.subtitleBackgroundColor)) }
    }

    var subtitleBackgroundOpacity: Double {
        get { object(forKey: profileKey(MacPlayerKeys.subtitleBackgroundOpacity)) as? Double ?? 0.0 }
        set { set(newValue, forKey: profileKey(MacPlayerKeys.subtitleBackgroundOpacity)) }
    }

    /// "Subtitles on" as last chosen in the player (the Mac's playerSubtitlesEnabled).
    var playerSubtitlesEnabled: Bool? {
        get { object(forKey: "playerSubtitlesEnabled") as? Bool }
        set { set(newValue, forKey: "playerSubtitlesEnabled") }
    }

    /// The Mac's "Reset to Defaults" for the player pane: the Mac keys here and
    /// in UserDefaults+PlaybackEngine / +SkipSegments, and the tvOS keys the
    /// pane shows.
    func resetStagePlayerSettings() {
        bufferSize = 128
        hardwareDecoding = true
        hdrEnabled = true
        autoSkipDelay = 5
        creditsCountdownFallback = 30
        preferredSubtitleLanguage = "en"
        preferredAudioLanguage = ""
        subtitleSourcePreference = .internal
        enableSubtitleAutoSelect = true
        subtitleFontSize = 55
        subtitleTextColor = "#FFFFFF"
        subtitleBorderSize = 3.0
        subtitleBorderColor = "#000000"
        subtitleBackgroundColor = "#000000"
        subtitleBackgroundOpacity = 0.0
        resetPlaybackEngineSettings()
        skipRecapAutomatically = true
        communitySkipSegmentsEnabled = true
        animeSkipClientId = ""
    }
}
