//
//  SessionManager.swift
//  FlixorMac
//
//  Session management and authentication state
//  Now uses FlixorCore for standalone operation
//

import Foundation
import FlixorKit

@MainActor
class SessionManager: ObservableObject {
    static let shared = SessionManager()

    @Published var isAuthenticated = false
    @Published var currentUser: User?
    @Published var activeProfile: ActiveProfile?
    @Published var hasMultipleProfiles = false

    private init() {
        // Observe FlixorCore authentication state
        observeFlixorCore()
    }

    private func observeFlixorCore() {
        // FlixorCore is @MainActor so we can observe it safely
        Task { @MainActor in
            // Initial sync
            syncWithFlixorCore()
        }
    }

    private func syncWithFlixorCore() {
        let core = FlixorCore.shared
        // In Stremio-only mode there is no Plex session to be authenticated against;
        // the app is usable regardless (as on the Mac).
        isAuthenticated = AppModeStore.shared.isStremioOnly
            || (core.isPlexAuthenticated && core.isPlexServerConnected)
        activeProfile = core.currentProfile

        // Create a User from FlixorCore's server info or profile
        if let profile = core.currentProfile {
            currentUser = User(
                id: String(profile.userId),
                username: profile.title,
                email: nil,
                thumb: profile.thumb
            )
        } else if let server = core.server {
            currentUser = User(
                id: server.id,
                username: server.name,
                email: nil,
                thumb: nil
            )
        } else if AppModeStore.shared.isStremioOnly {
            currentUser = User(id: "stremio", username: "Stremio", email: nil, thumb: nil)
        }
    }

    // MARK: - Session Restore

    func restoreSession() async {
        // FlixorCore handles session restoration in initialize()
        // Restore profile context from storage
        restoreProfileContext()
        // Existing installs have no stored mode; a live Plex session means Plex mode.
        StageAppMode.adoptPlexModeIfSignedIn()
        // Then sync our state
        syncWithFlixorCore()
        // Check for multiple profiles
        await checkForMultipleProfiles()
    }

    // MARK: - Profile Management

    private let activeProfileIdKey = "flixor_active_profile_id"

    private func restoreProfileContext() {
        // Check if we have a stored active profile
        if let storedProfileId = UserDefaults.standard.string(forKey: activeProfileIdKey) {
            ProfileStorage.shared.setCurrentProfile(storedProfileId)
        }
    }

    private func checkForMultipleProfiles() async {
        // Plex Home profiles don't exist without Plex.
        guard !AppModeStore.shared.isStremioOnly, FlixorCore.shared.isPlexAuthenticated else {
            hasMultipleProfiles = false
            return
        }
        do {
            let users = try await FlixorCore.shared.getHomeUsers()
            hasMultipleProfiles = users.count > 1
        } catch {
            hasMultipleProfiles = false
        }
    }

    /// Refresh profile state after switching
    func refreshProfile() {
        syncWithFlixorCore()
    }

    // MARK: - Login (now handled by FlixorCore's Plex PIN flow)

    func login(token: String) async throws {
        // This method is for legacy compatibility
        // New auth flow uses FlixorCore directly
        syncWithFlixorCore()
    }

    // MARK: - Logout

    func logout() async {
        await FlixorCore.shared.signOutPlex()
        currentUser = nil
        isAuthenticated = false
        activeProfile = nil
        hasMultipleProfiles = false

        // Clear profile context
        ProfileStorage.shared.setCurrentProfile(nil)

        // Reset all settings and show onboarding on next login
        UserDefaults.standard.resetAllSettings()

        // Back to the mode chooser (Stremio settings are kept, as on the Mac).
        AppModeStore.shared.clear()
    }

    /// Disconnects Plex but keeps the app usable as a standalone Stremio client.
    /// All settings, addons and local history are preserved.
    func disconnectPlex() async {
        await FlixorCore.shared.signOutPlex()
        currentUser = nil
        activeProfile = nil
        hasMultipleProfiles = false
        ProfileStorage.shared.setCurrentProfile(nil)
        AppModeStore.shared.select(.stremio)
        syncWithFlixorCore()
    }

    // MARK: - Sync with FlixorCore

    func updateFromFlixorCore() {
        syncWithFlixorCore()
    }
}

private extension UserDefaults {
    func resetAllSettings() {
        let keys = dictionaryRepresentation().keys
        for key in keys where key.hasPrefix("flixor_") || key.hasPrefix("player") {
            removeObject(forKey: key)
        }
    }
}
