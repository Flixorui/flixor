//
//  UserDefaults+InterfaceReset.swift
//  FlixorMac
//
//  Settings > Advanced > Reset Interface Settings: how the app looks and is
//  arranged goes back to the defaults for the current profile. Accounts, addons,
//  playback, content choices, collections, history and downloads are not touched.
//

import Foundation

extension UserDefaults {
    /// Keys as stored (profile-scoped), by the settings page they are on.
    static let interfaceKeys = [
        // Home
        "heroLayout", "showHeroSection", "heroAutoRotate", "showContinueWatching", "continueWatchingLayout", "rowLayout",
        "showTrendingRows", "showTraktRows", "showPlexPopular", "showWatchlist", "showCollectionRows", "hiddenCollectionKeys",
        "showOnDeckRow", "continueWatchingShowsProgress", "ambientBackground",
        "posterSize", "showPosterTitles", "showLibraryTitles", "posterCornerRadius", "groupRecentlyAddedEpisodes",
        "homeRowOrder", "homeRowTitles", "homeRowHidden", "homeHeroSource", "continueWatchingSort", "continueWatchingBlurNextUp",
        "upcomingShowNew", "upcomingNewOnlyStarted", "upcomingNewMaxBehind",
        // Cards
        "cardCornerStyle", "cardTitleMode", "cardShowRatingBadges", "cardHoverPreviewEnabled", "cardHoverPreviewDelay", "cardHoverTrailerMode",
        // Details
        "detailsScreenLayout", "episodeLayout", "suggestedLayout", "showTrailerButton", "showQualityBadges", "showRelatedContent", "showCastCrew",
        "detailsHeroInlineTrailerEnabled", "detailsHeroTrailerStartsMuted",
        "showIMDbRating", "showRottenTomatoesCritic", "showRottenTomatoesAudience",
        // Navigation
        "navigationStyle", "navigationSidebarPinned", "navigationBarStyle", "navigationBarGlow", "showNewPopularTab",
    ]

    @MainActor func resetInterfaceSettings() {
        for key in Self.interfaceKeys { removeObject(forKey: profileKey(key)) }
        for kind in RatingKind.allCases {
            removeObject(forKey: profileKey("ratingShown.\(kind.rawValue)"))
            removeObject(forKey: profileKey("ratingSource.\(kind.rawValue)"))
        }
        // Library Only is a content choice and stays, with the discovery rows it turned off.
        if discoveryDisabled {
            showTrendingRows = false
            showTraktRows = false
            showPlexPopular = false
        }
        // Republishes every setting; the Home, card, rating and navigation stores follow it.
        ProfileSettings.shared.reloadFromStorage()
        DetailsSectionsStore.shared.resetToDefaults()
        LibraryScreenSettings.shared.resetToDefaults()
        AppearanceStore.shared.resetToDefaults()
    }
}
