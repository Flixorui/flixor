import SwiftUI
import FlixorKit

@main
struct FlixorTVApp: App {
    @StateObject private var apiClient = APIClient.shared
    @StateObject private var session = SessionManager.shared
    @StateObject private var appState = AppState()
    @StateObject private var profileSettings = TVProfileSettings.shared
    @StateObject private var watchlistController = TVWatchlistController.shared
    @StateObject private var focusCoordinator = TVFocusCoordinator.shared

    init() {
        let clientId = getOrCreateClientId()
        let defaults = UserDefaults.standard
        let tmdbApiKey = defaults.tmdbApiKey.isEmpty ? APIKeys.tmdbApiKey : defaults.tmdbApiKey
        let traktClientId = defaults.traktClientId.isEmpty ? APIKeys.traktClientId : defaults.traktClientId
        let traktClientSecret = defaults.traktClientSecret.isEmpty ? APIKeys.traktClientSecret : defaults.traktClientSecret
        let effectiveTMDBLanguage = defaults.tmdbLocalizedMetadata ? Self.normalizedTMDBLanguage(defaults.tmdbLanguage) : "en-US"

        TVFontRegistry.registerBundledFontsIfNeeded()

        FlixorCore.shared.configure(
            clientId: clientId,
            tmdbApiKey: tmdbApiKey,
            traktClientId: traktClientId,
            traktClientSecret: traktClientSecret,
            productName: "Flixor",
            productVersion: Bundle.main.appVersion,
            platform: "tvOS",
            deviceName: "Flixor TV",
            language: effectiveTMDBLanguage
        )
    }

    var body: some Scene {
        WindowGroup {
            let palette = profileSettings.themePalette
            let typography = profileSettings.typography
            let cardVisualTokens = profileSettings.cardVisualTokens

            MainTVView()
                .environmentObject(apiClient)
                .environmentObject(session)
                .environmentObject(appState)
                .environmentObject(profileSettings)
                .environmentObject(watchlistController)
                .environmentObject(focusCoordinator)
                .tvTheme(
                    palette: palette,
                    typography: typography,
                    cardVisualTokens: cardVisualTokens
                )
                .task {
                    // Initialize FlixorCore first (restore tokens/services)
                    // DEBUG `-stageNoPlex`: start as a fresh install would (StageStremioMode.swift).
                    if !StageAppMode.skipsStoredPlexSession { _ = await FlixorCore.shared.initialize() }
                    #if DEBUG
                    // `-stagePlexStandins <ports>`: the stand-in Plex servers of plex-standin.py (tests).
                    StagePlexStandIns.applyIfAsked()
                    StagePlexNotes.startIfAsked()
                    #endif
                    // Restore session on app launch
                    await session.restoreSession()
                    StageTopShelf.shared.start()
                }
                // Top Shelf Play and Display (flixor://play, flixor://details).
                .onOpenURL { url in StageTopShelfLinks.shared.open(url) }
                .onChange(of: profileSettings.tmdbLanguage) { _ in
                    Task { await applyTMDBLanguagePolicy() }
                }
                .onChange(of: profileSettings.tmdbLocalizedMetadata) { _ in
                    Task { await applyTMDBLanguagePolicy() }
                }
        }
    }

    @MainActor
    private func applyTMDBLanguagePolicy() async {
        let effective = profileSettings.tmdbLocalizedMetadata
            ? Self.normalizedTMDBLanguage(profileSettings.tmdbLanguage)
            : "en-US"
        await FlixorCore.shared.updateTMDBLanguage(effective)
    }

    private static func normalizedTMDBLanguage(_ value: String) -> String {
        let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return "en-US" }
        if normalized.contains("-") {
            return normalized
        }
        return "\(normalized)-US"
    }

    private func getOrCreateClientId() -> String {
        let key = "flixor_client_id"
        if let existing = UserDefaults.standard.string(forKey: key) {
            return existing
        }

        let newId = UUID().uuidString
        UserDefaults.standard.set(newId, forKey: key)
        return newId
    }
}

private enum APIKeys {
    static let tmdbApiKey = "db55323b8d3e4154498498a75642b381"
    static let traktClientId = "4ab0ead6d5510bf39180a5e1dd7b452f5ad700b7794564befdd6bca56e0f7ce4"
    static let traktClientSecret = "64d24f12e4628dcf0dda74a61f2235c086daaf8146384016b6a86c196e419c26"
}

private extension Bundle {
    var appVersion: String {
        infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }
}
