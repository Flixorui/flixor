//
//  StagePreferences.swift
//  FlixorTV
//
//  Options that belong to the new interface (the stage, the new Details and
//  Library screens). Options the app already had stay in TVProfileSettings.
//

import Combine
import SwiftUI

@MainActor
final class StagePreferences: ObservableObject {
    static let shared = StagePreferences()

    private enum Keys {
        static let focusScale = "stage.focusScaleEnabled"
        static let ambient = "stage.ambientBackgroundEnabled"
        static let trailers = "stage.trailersEnabled"
        static let trailersMuted = "stage.trailersMuted"
        static let trailerDelay = "stage.trailerDelay"
        static let continueWatchingStyle = "stage.continueWatchingStyle"
        static let continueWatchingProgress = "stage.continueWatchingShowsProgress"
        static let detailsBadges = "stage.detailsShowsTechBadges"
        static let detailsTrailers = "stage.detailsShowsTrailers"
        static let detailsAbout = "stage.detailsShowsAbout"
        // The Mac's profile-scoped keys (UserDefaults+Extensions.swift).
        static let continueWatchingLayout = "continueWatchingLayout"
        static let heroLayout = "heroLayout"
        // The Mac's keys for the same options.
        static let detailsTrailer = "detailsHeroInlineTrailerEnabled"
        static let detailsTrailerMuted = "detailsHeroTrailerStartsMuted"
    }

    private let defaults = UserDefaults.standard
    private var isLoading = false
    private var profileObserver: AnyCancellable?

    @Published var focusScaleEnabled: Bool { didSet { defaults.set(focusScaleEnabled, forKey: Keys.focusScale) } }
    @Published var ambientBackgroundEnabled: Bool { didSet { defaults.set(ambientBackgroundEnabled, forKey: Keys.ambient) } }
    @Published var stageTrailersEnabled: Bool { didSet { defaults.set(stageTrailersEnabled, forKey: Keys.trailers) } }
    @Published var stageTrailersMuted: Bool { didSet { defaults.set(stageTrailersMuted, forKey: Keys.trailersMuted) } }
    @Published var stageTrailerDelay: Double { didSet { defaults.set(stageTrailerDelay, forKey: Keys.trailerDelay) } }
    /// Continue Watching card style (the Mac's `continueWatchingLayout`).
    @Published var continueWatchingStyle: ContinueWatchingCardStyle {
        didSet { if !isLoading { defaults.set(continueWatchingStyle.rawValue, forKey: defaults.profileKey(Keys.continueWatchingLayout)) } }
    }
    /// The hero's layout: "carousel" (full width, the default) or "billboard"
    /// (an inset card), the Mac's `heroLayout`.
    @Published var heroLayout: String {
        didSet { if !isLoading { defaults.set(heroLayout, forKey: defaults.profileKey(Keys.heroLayout)) } }
    }
    @Published var continueWatchingShowsProgress: Bool { didSet { defaults.set(continueWatchingShowsProgress, forKey: Keys.continueWatchingProgress) } }
    @Published var detailsShowsTechBadges: Bool { didSet { defaults.set(detailsShowsTechBadges, forKey: Keys.detailsBadges) } }
    @Published var detailsShowsTrailers: Bool { didSet { defaults.set(detailsShowsTrailers, forKey: Keys.detailsTrailers) } }
    @Published var detailsShowsAbout: Bool { didSet { defaults.set(detailsShowsAbout, forKey: Keys.detailsAbout) } }
    /// Details: play the trailer behind the title after a few seconds.
    @Published var detailsTrailerEnabled: Bool { didSet { defaults.set(detailsTrailerEnabled, forKey: Keys.detailsTrailer) } }
    @Published var detailsTrailerStartsMuted: Bool { didSet { defaults.set(detailsTrailerStartsMuted, forKey: Keys.detailsTrailerMuted) } }

    private init() {
        func bool(_ key: String, _ fallback: Bool) -> Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? fallback }
        focusScaleEnabled = bool(Keys.focusScale, true)
        ambientBackgroundEnabled = bool(Keys.ambient, true)
        stageTrailersEnabled = bool(Keys.trailers, true)
        stageTrailersMuted = bool(Keys.trailersMuted, true)
        stageTrailerDelay = defaults.object(forKey: Keys.trailerDelay) as? Double ?? StageMotion.trailerDwell
        continueWatchingStyle = Self.storedContinueWatchingStyle()
        heroLayout = Self.storedHeroLayout()
        continueWatchingShowsProgress = bool(Keys.continueWatchingProgress, true)
        detailsShowsTechBadges = bool(Keys.detailsBadges, true)
        detailsShowsTrailers = bool(Keys.detailsTrailers, true)
        detailsShowsAbout = bool(Keys.detailsAbout, true)
        detailsTrailerEnabled = bool(Keys.detailsTrailer, true)
        detailsTrailerStartsMuted = bool(Keys.detailsTrailerMuted, true)
        // A profile switch re-reads the profile-scoped values.
        profileObserver = ProfileSettings.shared.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor [weak self] in self?.reloadProfileValues() } }
    }

    private static func storedContinueWatchingStyle() -> ContinueWatchingCardStyle {
        let defaults = UserDefaults.standard
        if let value = defaults.string(forKey: defaults.profileKey(Keys.continueWatchingLayout)) {
            return ContinueWatchingCardStyle(storageValue: value)
        }
        // Earlier builds kept it under a key of their own.
        return ContinueWatchingCardStyle(storageValue: defaults.string(forKey: Keys.continueWatchingStyle) ?? "landscape")
    }

    private static func storedHeroLayout() -> String {
        let defaults = UserDefaults.standard
        return defaults.string(forKey: defaults.profileKey(Keys.heroLayout)) == "billboard" ? "billboard" : "carousel"
    }

    private func reloadProfileValues() {
        isLoading = true
        defer { isLoading = false }
        let style = Self.storedContinueWatchingStyle()
        if style != continueWatchingStyle { continueWatchingStyle = style }
        let layout = Self.storedHeroLayout()
        if layout != heroLayout { heroLayout = layout }
    }

    func resetAppearance() {
        focusScaleEnabled = true
        ambientBackgroundEnabled = true
    }

    func resetAll() {
        resetAppearance()
        stageTrailersEnabled = true
        stageTrailersMuted = true
        stageTrailerDelay = StageMotion.trailerDwell
        continueWatchingStyle = .landscape
        continueWatchingShowsProgress = true
        detailsShowsTechBadges = true
        detailsShowsTrailers = true
        detailsShowsAbout = true
        heroLayout = "carousel"
        // The Mac's card and Library settings this app also uses.
        CardStyleStore.shared.resetToDefaults()
        LibraryScreenSettings.shared.resetToDefaults()
        detailsTrailerEnabled = true
        detailsTrailerStartsMuted = true
    }
}
