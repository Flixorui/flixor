//
//  StageSettingsPanes.swift
//  FlixorTV
//
//  What each Settings pane holds. Panes and their order follow the Mac's
//  Settings sidebar; each control reads and writes the same setting the rest
//  of the app already uses.
//

import FlixorKit
import SwiftUI

extension StageSettingsController {
    /// The Mac's sidebar; each pane arrived with its feature.
    /// Live TV is in the personal build only, as on the Mac.
    static let allPanes: [Pane] = {
        var panes = basePanes
        let stremio = Pane(id: "stremio", group: "Sources", title: "Stremio", icon: "puzzlepiece.extension.fill", subtitle: "Addons, sources and what Play does")
        panes.insert(stremio, at: (panes.firstIndex { $0.id == "plex" } ?? -1) + 1)
        #if FLIXOR_LIVE_TV
        // The Mac's order: Plex, Stremio, Live TV.
        let liveTV = Pane(id: "livetv", group: "Sources", title: "Live TV", icon: "tv", subtitle: "Xtream account, guide server and lineup")
        panes.insert(liveTV, at: (panes.firstIndex { $0.id == "stremio" } ?? -1) + 1)
        #endif
        // The Mac's place: last of Integrations (before the Apple TV's Phone Setup).
        let ai = Pane(id: "ai", group: "Integrations", title: "AI", icon: "sparkles", subtitle: "Your own OpenAI or Anthropic key")
        panes.insert(ai, at: panes.firstIndex { $0.id == "phone" } ?? panes.count)
        // The Mac's places: MyBluray after MDBList, Top 10 Lists after Trakt (worker details).
        let mybluray = Pane(id: "mybluray", group: "Integrations", title: "MyBluray", icon: "opticaldisc", subtitle: "Apple TV trailers, parents guides, ratings and Blu-ray releases")
        panes.insert(mybluray, at: (panes.firstIndex { $0.id == "mdblist" } ?? panes.count - 1) + 1)
        let top10 = Pane(id: "top10", group: "Integrations", title: "Top 10 Lists", icon: "list.number", subtitle: "Top 10 and new arrivals from FlixPatrol and Streaming Availability")
        panes.insert(top10, at: (panes.firstIndex { $0.id == "trakt" } ?? panes.count - 1) + 1)
        return panes
    }()

    private static let basePanes: [Pane] = [
        Pane(id: "plex", group: "Sources", title: "Plex", icon: "server.rack", subtitle: "Account and servers"),

        Pane(id: "player", group: "Playback & Content", title: "Player", icon: "play.fill", subtitle: "Playback, quality and seeking"),
        Pane(id: "content", group: "Playback & Content", title: "Content", icon: "square.stack.fill", subtitle: "Which libraries show, and whether Flixor suggests things you don't own"),

        Pane(id: "home", group: "Screens", title: "Home", icon: "house.fill", subtitle: "Hero, rows, Continue Watching and cards"),
        Pane(id: "library", group: "Screens", title: "Library", icon: "square.grid.3x2.fill", subtitle: "Grid, genre chips, tabs and what the Library remembers"),
        Pane(id: "details", group: "Screens", title: "Details", icon: "rectangle.fill.on.rectangle.fill", subtitle: "Episodes, sections and ratings"),
        Pane(id: "navigation", group: "Screens", title: "Navigation", icon: "menubar.rectangle", subtitle: "Bar style and tabs"),

        Pane(id: "tmdb", group: "Integrations", title: "TMDB", icon: "film", subtitle: "Artwork, metadata and language from The Movie Database"),
        Pane(id: "mdblist", group: "Integrations", title: "MDBList", icon: "star", subtitle: "Ratings from IMDb, Rotten Tomatoes, Letterboxd and more"),
        Pane(id: "overseerr", group: "Integrations", title: "Overseerr", icon: "arrow.down.circle", subtitle: "Request movies and shows you don't have yet"),
        Pane(id: "trakt", group: "Integrations", title: "Trakt", icon: "chart.bar", subtitle: "Watch history, ratings and scrobbling"),

        Pane(id: "phone", group: "Integrations", title: "Phone Setup", icon: "qrcode", subtitle: "Enter keys and addresses from your phone"),

        Pane(id: "appearance", group: "General", title: "Appearance", icon: "paintpalette.fill", subtitle: "Accent colour and background"),
        Pane(id: "advanced", group: "General", title: "Advanced", icon: "gearshape.fill", subtitle: "Caches and diagnostics"),
        Pane(id: "about", group: "General", title: "About", icon: "info", subtitle: "App information"),
    ]

    func sections(for paneID: String) -> [StageSettingSection] {
        if let stremioOnly = stremioOnlySections(for: paneID) { return stremioOnly }
        switch paneID {
        case "plex": return stremioOnlyPlexPane ?? (plexPane + plexModeSections)
        case "player": return playerSettingsPane
        case "content": return contentPane
        case "home": return homePane
        case "library": return libraryPane
        case "details": return detailsScreenPane
        case "mybluray": return myblurayPane
        case "top10": return top10Pane
        case "navigation": return navigationPane
        case "tmdb": return tmdbPane
        case "mdblist": return mdblistPane
        case "overseerr": return overseerrPane
        case "trakt": return traktPane
        case "phone": return phonePane
        case "appearance": return appearancePane
        case "advanced": return advancedPane
        case "about": return aboutPane
        case "stremio": return stremioPane
        case "ai": return aiPane
        #if FLIXOR_LIVE_TV
        case "livetv": return liveTVPane
        #endif
        default: return []
        }
    }

    // MARK: Builders

    private func toggle(_ id: String, _ title: String, _ subtitle: String? = nil, _ keyPath: ReferenceWritableKeyPath<TVProfileSettings, Bool>, enabled: Bool = true) -> StageSetting {
        let settings = settings
        return StageSetting(id: id, title: title, subtitle: subtitle, kind: .toggle(settings[keyPath: keyPath]) { settings[keyPath: keyPath] = $0 }, enabled: enabled)
    }

    private func stageToggle(_ id: String, _ title: String, _ subtitle: String? = nil, _ keyPath: ReferenceWritableKeyPath<StagePreferences, Bool>, enabled: Bool = true) -> StageSetting {
        let preferences = StagePreferences.shared
        return StageSetting(id: id, title: title, subtitle: subtitle, kind: .toggle(preferences[keyPath: keyPath]) { preferences[keyPath: keyPath] = $0 }, enabled: enabled)
    }

    private func defaultsToggle(_ id: String, _ title: String, _ subtitle: String? = nil, get: @escaping () -> Bool, set: @escaping (Bool) -> Void) -> StageSetting {
        StageSetting(id: id, title: title, subtitle: subtitle, kind: .toggle(get(), set))
    }

    private func choice<Value: Equatable>(
        _ id: String, _ title: String, _ subtitle: String? = nil,
        options: [(Value, String)], current: Value, enabled: Bool = true, swatch: Color? = nil,
        set: @escaping (Value) -> Void
    ) -> StageSetting {
        StageSetting(
            id: id, title: title, subtitle: subtitle,
            kind: .choice(options: options.map(\.1), selected: options.firstIndex { $0.0 == current }) { set(options[$0].0) },
            enabled: enabled, swatch: swatch
        )
    }

    private func action(_ id: String, _ title: String, _ subtitle: String? = nil, enabled: Bool = true, destructive: Bool = false, _ run: @escaping () -> Void) -> StageSetting {
        StageSetting(id: id, title: title, subtitle: subtitle, kind: .action(run), enabled: enabled, destructive: destructive)
    }

    private func info(_ id: String, _ title: String, _ value: String, subtitle: String? = nil) -> StageSetting {
        StageSetting(id: id, title: title, subtitle: subtitle, kind: .info(value))
    }

    private func text(_ id: String, _ title: String, _ subtitle: String? = nil, value: String, placeholder: String, secure: Bool = false, enabled: Bool = true, commit: @escaping (String) -> Void) -> StageSetting {
        StageSetting(id: id, title: title, subtitle: subtitle, kind: .text(value: value, placeholder: placeholder, secure: secure, commit: commit), enabled: enabled)
    }

    // MARK: Account

    private var plexPane: [StageSettingSection] {
        guard session.isAuthenticated else {
            return [StageSettingSection(title: "Account", note: plexMessage ?? "Sign in to Plex to choose a server.", items: [
                action("plex.signin", "Sign In with a Code", "Shows a code to enter at plex.tv/link") { [weak self] in self?.startLinking?() },
            ])]
        }
        let pool = FlixorCore.shared.plexPool
        let connected = pool.servers.filter(\.isActive).count
        var account: [StageSetting] = [
            info("plex.server", "Connected to", pool.servers.count == 1 ? (pool.servers.first.map { $0.isActive ? $0.name : "No server" } ?? "No server")
                : (connected == 0 ? "No server" : "\(connected) of \(pool.servers.count) servers")),
        ]
        if let profile = session.activeProfile {
            account.insert(info("plex.profile", "Watching as", profile.title), at: 0)
        }
        if session.hasMultipleProfiles {
            account.append(action("plex.profiles", "Switch Profile", "Who's watching?") { [weak self] in self?.openProfiles?() })
        }
        var sections = [StageSettingSection(title: "Account", note: plexMessage, items: account)]

        // Every server of the account, each with a switch: Home, Library and Search show what is on
        // all the servers that are on.
        if !pool.servers.isEmpty {
            let several = pool.servers.count > 1
            sections.append(StageSettingSection(
                title: "Servers",
                note: several ? "Flixor shows what is on every server that is switched on. A slow server fills in after the others." : nil,
                items: pool.servers.map { server in
                    StageSetting(id: "plex.server.\(server.id)", title: server.name, subtitle: server.statusLine,
                                 kind: .toggle(server.isEnabled) { on in pool.setEnabled(on, serverId: server.id) })
                }
            ))
            if several {
                let preference = PlexCopyPreference.current
                sections.append(StageSettingSection(title: "The Same Title on Several Servers", items: [
                    choice("plex.copy", "Preferred Copy",
                           preference == .bestQuality ? "The best picture plays; a relayed server comes last" : "The first server in your order that has the title plays",
                           options: [(PlexCopyPreference.bestQuality, "Best Quality"), (.serverOrder, "Server Order")], current: preference) { [weak self] picked in
                        PlexCopyPreference.current = picked
                        self?.refresh()
                    },
                    action("plex.order", "Server Order", preference == .bestQuality ? "Decides between copies of the same quality" : "Decides which copy plays") { [weak self] in
                        self?.openServerOrder()
                    },
                    defaultsToggle("plex.sync", "Sync Watch State Across Servers", "Watched, unwatched and where you stopped are copied to every server that has the title",
                                   get: { PlexServerPool.syncsWatchState }, set: { PlexServerPool.syncsWatchState = $0 }),
                ]))
            }
        }
        sections.append(StageSettingSection(title: "Session", items: [
            action("plex.refresh", "Refresh Servers", "Looks for your servers again and reconnects the ones that are offline") {
                pool.refresh()
            },
            action("plex.signout", "Sign Out of Plex", destructive: true) { [weak self] in self?.signOut() },
        ]))
        return sections
    }

    var librariesPane: [StageSettingSection] {
        guard !libraries.isEmpty else {
            return [StageSettingSection(title: "Plex Libraries", note: "No libraries found. Connect to a Plex server to see your libraries.", items: [
                action("libraries.reload", "Reload") { [weak self] in
                    Task { await self?.loadLibraries() }
                },
            ])]
        }
        let settings = settings
        // An empty list means every library is on; so does a server the list was never edited for.
        let filter = PlexLibraryFilter(enabledKeys: settings.enabledLibraryKeys)
        let allKeys = libraries.map(\.key)
        func isOn(_ key: String) -> Bool { filter.shows(key) }
        return [StageSettingSection(
            title: "Plex Libraries",
            note: "Hidden libraries leave the Library tabs and Home.",
            items: libraries.map { library in
                StageSetting(
                    id: "libraries.\(library.key)",
                    title: library.title ?? "Library \(library.key)",
                    subtitle: library.type == "show" ? "TV Shows" : (library.type == "movie" ? "Movies" : library.type.capitalized),
                    kind: .toggle(isOn(library.key)) { on in
                        settings.enabledLibraryKeys = filter.storing(library.key, on: on, all: allKeys)
                    }
                )
            }
        )]
    }

    // MARK: Appearance

    private var appearancePane: [StageSettingSection] {
        let appearance = appearance
        return [
            StageSettingSection(title: "Accent Color", note: "Used for selection, progress bars, toggles and highlights. The Flixor logo always stays red.", items: [
                choice("appearance.accent", "Accent Color", options: AccentPalette.allCases.map { ($0, $0.displayName) }, current: appearance.palette, swatch: appearance.palette.color) {
                    appearance.palette = $0
                },
            ]),
            StageSettingSection(title: "Background", items: [
                StageSetting(id: "appearance.pureBlack", title: "Pure Black Background", subtitle: "True black instead of near-black. Looks best on OLED and mini-LED displays.", kind: .toggle(appearance.pureBlack) { appearance.pureBlack = $0 }),
            ]),
            StageSettingSection(title: "Sound", items: [
                defaultsToggle("appearance.sounds", "Navigation Sounds", "A quiet tick when focus moves, and tones for Select and Back",
                               get: { StageFeedback.shared.soundsEnabled }, set: { StageFeedback.shared.soundsEnabled = $0 }),
            ]),
            StageSettingSection(title: "Motion", note: "Reduce Motion in the Apple TV's Accessibility settings also calms focus and stage movement.", items: [
                stageToggle("appearance.focusScale", "Grow Focused Cards", "Posters and tiles lift slightly when focused", \.focusScaleEnabled),
                stageToggle("appearance.ambient", "Ambient Background", "A soft wash of the focused title's colours behind Home", \.ambientBackgroundEnabled),
            ]),
            StageSettingSection(items: [
                action("appearance.reset", "Reset to Default", destructive: true) {
                    appearance.resetToDefaults()
                    StagePreferences.shared.resetAppearance()
                },
            ]),
        ]
    }

    // MARK: Integrations

    private static let tmdbLanguages: [(String, String)] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("it", "Italian"), ("pt", "Portuguese"),
        ("nl", "Dutch"), ("sv", "Swedish"), ("da", "Danish"), ("no", "Norwegian"), ("pl", "Polish"), ("tr", "Turkish"),
        ("ru", "Russian"), ("hi", "Hindi"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"), ("ar", "Arabic"),
    ]

    private var tmdbPane: [StageSettingSection] {
        let defaults = UserDefaults.standard
        let settings = settings
        return [
            StageSettingSection(title: "Metadata", items: [
                toggle("tmdb.enrich", "Enrich Metadata", "Fetch cast, logos, and extras from TMDB", \.tmdbEnrichMetadata),
                toggle("tmdb.localized", "Localized Metadata", "Prefer localized titles and summaries", \.tmdbLocalizedMetadata),
                choice("tmdb.language", "Metadata Language", options: Self.tmdbLanguages, current: settings.tmdbLanguage) { settings.tmdbLanguage = $0 },
            ]),
            StageSettingSection(title: "API Key", note: "Leave empty to use Flixor's key.", items: [
                text("tmdb.key", "API Key", value: defaults.tmdbApiKey, placeholder: "Optional: your own TMDB API key", secure: true) { defaults.tmdbApiKey = $0 },
            ]),
        ]
    }

    private var traktPane: [StageSettingSection] {
        var account: [StageSetting]
        var note = traktMessage
        if FlixorCore.shared.isTraktAuthenticated {
            account = [
                info("trakt.user", "Connected as", traktUser ?? "Trakt account"),
                action("trakt.signout", "Disconnect", destructive: true) { [weak self] in self?.signOutOfTrakt() },
            ]
        } else if let code = traktCode {
            account = [
                info("trakt.code", "Code", code.user_code, subtitle: "Enter it at \(code.verification_url)"),
                action("trakt.cancel", "Cancel") { [weak self] in self?.cancelTraktSignIn() },
            ]
        } else {
            account = [action("trakt.signin", "Sign in with Trakt", "Shows a code to enter at trakt.tv/activate") { [weak self] in self?.startTraktSignIn() }]
            note = note ?? "Sign in to sync your watch history."
        }
        return [
            StageSettingSection(title: "Account", note: note, items: account),
            StageSettingSection(title: "Sync", items: [
                toggle("trakt.watched", "Auto-sync watched", "Mark items watched on Trakt when you finish them", \.traktAutoSyncWatched),
                toggle("trakt.ratings", "Sync ratings", nil, \.traktSyncRatings),
                toggle("trakt.watchlist", "Sync watchlist", nil, \.traktSyncWatchlist),
                toggle("trakt.scrobble", "Scrobbling", "Report what you're watching in real time", \.traktScrobbleEnabled),
            ]),
        ]
    }

    private var mdblistPane: [StageSettingSection] {
        let settings = settings
        let ready = settings.mdblistEnabled && !settings.mdblistApiKey.isEmpty
        return [
            StageSettingSection(title: "MDBList", note: mdblistMessage ?? "Adds ratings from IMDb, Rotten Tomatoes, Metacritic, Letterboxd and Trakt to a title's page. Get a free key at mdblist.com.", items: [
                toggle("mdblist.enabled", "Show MDBList Ratings", settings.mdblistApiKey.isEmpty ? "Add a key first" : "Extra ratings show on details pages", \.mdblistEnabled),
                text("mdblist.key", "API Key", "Free at mdblist.com", value: settings.mdblistApiKey, placeholder: "Paste your MDBList API key", secure: true) { settings.mdblistApiKey = $0 },
                phoneEntry,
                info("mdblist.state", "Status", ready ? "Ready" : (settings.mdblistEnabled ? "Needs an API key" : "Off")),
            ]),
        ]
    }

    private var overseerrPane: [StageSettingSection] {
        let settings = settings
        let on = settings.overseerrEnabled
        var connection: [StageSetting] = [
            toggle("overseerr.enabled", "Requests", "Request buttons and status on details pages", \.overseerrEnabled),
            text("overseerr.url", "Server", value: settings.overseerrUrl, placeholder: "https://overseerr.example.com") { settings.overseerrUrl = $0 },
            choice("overseerr.auth", "Sign In With", options: [(TVOverseerrAuthMethod.plex, "Plex Account"), (.apiKey, "API Key")], current: settings.overseerrAuthMethod) {
                settings.overseerrAuthMethod = $0
            },
        ]
        if settings.overseerrAuthMethod == .apiKey {
            connection.append(text("overseerr.key", "API Key", value: settings.overseerrApiKey, placeholder: "Paste your Overseerr API key", secure: true) { settings.overseerrApiKey = $0 })
        } else if !settings.overseerrPlexUsername.isEmpty {
            connection.append(info("overseerr.user", "Signed in as", settings.overseerrPlexUsername))
        }
        var actions: [StageSetting] = [
            action("overseerr.test", overseerrTesting ? "Testing…" : (settings.overseerrAuthMethod == .plex ? (settings.overseerrSessionCookie.isEmpty ? "Sign in with Plex" : "Test Connection") : "Test & Save"), enabled: !overseerrTesting) { [weak self] in
                self?.testOverseerr()
            },
        ]
        if !settings.overseerrSessionCookie.isEmpty || !settings.overseerrApiKey.isEmpty {
            actions.append(action("overseerr.signout", "Sign Out", destructive: true) { [weak self] in
                UserDefaults.standard.clearOverseerrAuth()
                settings.overseerrApiKey = ""
                settings.overseerrSessionCookie = ""
                settings.overseerrPlexUsername = ""
                self?.overseerrMessage = "Sign-in forgotten"
            })
        }
        return [
            StageSettingSection(title: "Connection", items: connection + [phoneEntry]),
            StageSettingSection(note: overseerrMessage, items: actions),
        ]
    }

    private var phonePane: [StageSettingSection] {
        [
            StageSettingSection(
                title: "Set Up from Your Phone",
                note: "Shows a code to scan. Your phone opens a page served by this Apple TV where you can paste the Overseerr address and the Overseerr, MDBList and TMDB keys. The page only works while the code is on screen.",
                items: [action("phone.show", "Show the Code", "Your phone must be on the same network") { [weak self] in self?.openPhoneSetup?() }]
            ),
        ]
    }

    private var phoneEntry: StageSetting {
        action("phone.enter", "Enter from Your Phone", "Scan a code and paste it there instead") { [weak self] in self?.openPhoneSetup?() }
    }

    // MARK: System

    private var advancedPane: [StageSettingSection] {
        let defaults = UserDefaults.standard
        return [
            StageSettingSection(title: "Storage", note: cacheMessage, items: [
                action("advanced.clearImages", "Clear Image Cache", "Posters and backdrops are downloaded again as needed") { [weak self] in self?.clearImageCache() },
                action("advanced.clearArtwork", "Refresh Artwork Choices", "Forgets which title artwork was picked for each card") { [weak self] in
                    StageArtworkLookup.reset()
                    self?.cacheMessage = "Artwork choices cleared"
                    self?.refresh()
                },
            ]),
            StageSettingSection(title: "Diagnostics", items: [
                defaultsToggle("advanced.debug", "Playback Statistics", "Codec, bitrate and dropped frames over the video", get: { defaults.showDebugInfo }, set: { defaults.showDebugInfo = $0 }),
            ]),
            StageSettingSection(title: "Reset", note: "Puts every Home, Details, Library and appearance option on this page back to how it came. Accounts stay signed in.", items: [
                action("advanced.reset", "Reset Interface Settings", destructive: true) { [weak self] in
                    StagePreferences.shared.resetAll()
                    AppearanceStore.shared.resetToDefaults()
                    self?.cacheMessage = "Interface settings reset"
                    self?.refresh()
                },
            ]),
        ]
    }

    private var aboutPane: [StageSettingSection] {
        let bundle = Bundle.main
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–"
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "–"
        return [
            StageSettingSection(title: "Flixor for Apple TV", items: [
                info("about.version", "Version", version),
                info("about.build", "Build", build),
                info("about.system", "tvOS", UIDevice.current.systemVersion),
                info("about.player", "Player", UserDefaults.standard.playerBackend.displayName),
            ]),
            openSourceLicencesSection,
        ]
    }
}
