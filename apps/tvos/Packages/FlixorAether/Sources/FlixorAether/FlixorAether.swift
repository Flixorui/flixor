// FlixorAether: re-exports AetherEngine so the app reaches it through this
// dynamic framework only (see Package.swift for why).

@_exported import AetherEngine

/// The app has its own `SubtitleCue` (the Mac's SubtitleCueParser), which hides the engine's.
public typealias AetherSubtitleCue = SubtitleCue

public enum FlixorAether {
    /// The AetherEngine release this build links (Settings > About, licences).
    public static let engineVersion = "7.78.0"
    public static let sourceURL = "https://github.com/superuser404notfound/AetherEngine/tree/7.78.0"
}
