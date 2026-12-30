//
//  FlixorMacApp.swift
//  FlixorMac
//
//  Created by Claude Code
//  Copyright © 2025 Flixor. All rights reserved.
//

import SwiftUI
import FlixorKit

@main
struct FlixorMacApp: App {
    @StateObject private var sessionManager = SessionManager.shared
    @StateObject private var apiClient = APIClient.shared

    init() {
        // Initialize AppLogger early to capture all logs
        _ = AppLogger.shared
        BundledDefaults.registerSensitiveValues()
        UserDefaults.standard.movePlayerSettingsToAether()

        // Configure FlixorCore
        let clientId = getOrCreateClientId()

        FlixorCore.shared.configure(
            clientId: clientId,
            tmdbApiKey: APIKeys.tmdbApiKey,
            traktClientId: APIKeys.traktClientId,
            traktClientSecret: APIKeys.traktClientSecret,
            productName: "Flixor",
            productVersion: Bundle.main.appVersion,
            platform: "macOS",
            deviceName: Host.current().localizedName ?? "Flixor Mac"
        )

        #if FLIXOR_PLAYER_TEST
        PlayerTestHarness.startIfRequested()
        #endif
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(sessionManager)
                .environmentObject(apiClient)
                .environmentObject(FlixorCore.shared)
                .frame(minWidth: 1024, minHeight: 768)
                .flixorAppearance() // Accent tint + \.flixorTheme for the profile
                .trackWindowMetrics() // \.windowMetrics for responsive layout
                .preferredColorScheme(.dark) // Force dark mode
                .task {
                    // Initialize FlixorCore (restore sessions)
                    _ = await FlixorCore.shared.initialize()
                }
        }
        .windowStyle(.hiddenTitleBar)
        .windowToolbarStyle(.unified(showsTitle: false))
        .commands {
            AppCommands()
        }

        #if os(macOS)
        Settings {
            SettingsView()
                .environmentObject(sessionManager)
                .environmentObject(apiClient)
                .environmentObject(FlixorCore.shared)
                .flixorAppearance()
                .preferredColorScheme(.dark) // Force dark mode
        }
        #endif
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

// MARK: - API Keys Configuration
/// Build-time keys injected from Config/Secrets.xcconfig via Info.plist.
/// They are not stored in source. Users can still override TMDB in Settings.
enum APIKeys {
    static let tmdbApiKey = infoValue("FlixorTMDBApiKey")
    static let traktClientId = infoValue("FlixorTraktClientId")
    static let traktClientSecret = infoValue("FlixorTraktClientSecret")

    private static func infoValue(_ key: String) -> String {
        let value = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty || value.hasPrefix("$(") {
            print("⚠️ [APIKeys] \(key) is not set. Create apps/macos/FlixorMac/Config/Secrets.xcconfig from Secrets.example.xcconfig.")
            return ""
        }
        return value
    }
}

// MARK: - Bundled defaults (friends-and-family edition)
/// Settings baked into the friends-and-family edition from Config/Friends.xcconfig
/// (gitignored, never committed). Empty in the public and personal editions.
/// Each is applied once, as if the person had entered it, so they can change or
/// remove it afterwards.
enum BundledDefaults {
    static let myblurayApiKey = value("FlixorBundledMyBlurayKey")

    static let flixPatrol: FlixPatrolSource? = {
        let url = FlixPatrolSource.normalizedURL(value("FlixorBundledFlixPatrolURL"))
        let key = value("FlixorBundledFlixPatrolKey")
        guard !url.isEmpty, !key.isEmpty else { return nil }
        return FlixPatrolSource(url: url, key: key)
    }()

    /// Manifest URLs, separated by spaces.
    static let stremioAddons: [String] = value("FlixorBundledStremioAddons")
        .split(whereSeparator: \.isWhitespace).map(String.init)

    /// Keeps every bundled value out of the app's logs. Call once at launch.
    static func registerSensitiveValues() {
        let all = [myblurayApiKey, flixPatrol?.key ?? ""] + stremioAddons
        all.filter { !$0.isEmpty }.forEach { AppLogger.shared.registerSensitiveValue($0) }
    }

    private static func value(_ key: String) -> String {
        let raw = (Bundle.main.object(forInfoDictionaryKey: key) as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return raw.hasPrefix("$(") ? "" : raw
    }
}

extension Bundle {
    var appVersion: String {
        infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0"
    }
}

// MARK: - Playback Command State

/// Tracks whether a player is on screen so the Playback menu can enable its items.
@MainActor
final class PlaybackCommandState: ObservableObject {
    static let shared = PlaybackCommandState()
    @Published var isPlayerActive = false
    private init() {}
}

// MARK: - App Commands
struct AppCommands: Commands {
    @ObservedObject private var playback = PlaybackCommandState.shared
    @ObservedObject private var navigation = BackNavigationController.shared
    #if FLIXOR_LIVE_TV
    @ObservedObject private var liveTV = LiveTVStore.shared
    #endif

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            // Remove "New" menu items
        }

        // Esc and the mouse back/forward buttons do the same through the
        // BackNavigationController event monitor (with text-field and
        // sheet guards). Esc is deliberately not a menu key equivalent.
        CommandMenu("Go") {
            Button("Back") {
                BackNavigationController.shared.goBack()
            }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(!navigation.canGoBack)

            Button("Forward") {
                BackNavigationController.shared.goForward()
            }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(!navigation.canGoForward)

            #if FLIXOR_LIVE_TV
            if liveTV.featureEnabled {
                Divider()
                // ⌘L toggles; ⌘⇧L always leaves. Inside Live TV its key monitor
                // handles both first, so these also work while it is showing.
                Button(liveTV.isActive ? "Exit Live TV" : "Live TV") {
                    liveTV.toggle()
                }
                .keyboardShortcut("l", modifiers: .command)
                .disabled(!liveTV.isActive && playback.isPlayerActive)

                Button("Exit Live TV") {
                    liveTV.exit()
                }
                .keyboardShortcut("l", modifiers: [.command, .shift])
                .disabled(!liveTV.isActive)
            }
            #endif
        }

        // Space and the arrow keys are handled by the player's own key monitor
        // while it is on screen. They are deliberately NOT bound here: a menu
        // key equivalent without a modifier fires app-wide and would swallow
        // spaces/arrows typed into text fields such as Search.
        CommandMenu("Playback") {
            Button("Play/Pause") {
                NotificationCenter.default.post(name: .togglePlayPause, object: nil)
            }
            .disabled(!playback.isPlayerActive)

            Button("Skip Forward") {
                NotificationCenter.default.post(name: .skipForward, object: nil)
            }
            .disabled(!playback.isPlayerActive)

            Button("Skip Backward") {
                NotificationCenter.default.post(name: .skipBackward, object: nil)
            }
            .disabled(!playback.isPlayerActive)

            Divider()

            Button("Toggle Picture in Picture") {
                NotificationCenter.default.post(name: .togglePictureInPicture, object: nil)
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(!playback.isPlayerActive)
        }
    }
}

// MARK: - Notification Names
extension Notification.Name {
    static let togglePlayPause = Notification.Name("togglePlayPause")
    static let skipForward = Notification.Name("skipForward")
    static let skipBackward = Notification.Name("skipBackward")
    static let togglePictureInPicture = Notification.Name("togglePictureInPicture")
}
