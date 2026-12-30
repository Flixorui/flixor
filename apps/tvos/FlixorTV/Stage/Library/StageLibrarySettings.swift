//
//  StageLibrarySettings.swift
//  FlixorTV
//
//  Settings > Library, Content and Navigation, following the Mac's pages
//  (LibraryScreenSettingsView, ContentSettingsView, SidebarSettingsView).
//  Left out, with no Apple TV counterpart: the Library preview and the
//  Navigation Style choice between top bar and sidebar (the Apple TV has the
//  top bar).
//

import Combine
import FlixorKit
import SwiftUI

extension StageSettingsController {
    // MARK: Library

    var libraryPane: [StageSettingSection] {
        let library = LibraryScreenSettings.shared
        let tabs = libraryTabs
        var openOn: [(String, String)] = [(LibraryScreenSettings.lastUsedTab, "Last Used")]
        openOn += tabs.map { (LibraryScreenSettings.sectionTab($0.key), $0.title ?? "Library") }
        if library.showCollectionsTab { openOn.append((LibraryScreenSettings.collectionsTab, "Collections")) }
        if !openOn.contains(where: { $0.0 == library.defaultTab }) { openOn.append((library.defaultTab, "Unavailable library")) }

        return [
            StageSettingSection(title: "Grid", items: [
                stageSettingChoice("library.posterSize", "Poster Size", "\"Same as Home\" follows Home > Cards > Card Poster Size",
                                   options: LibraryPosterSize.allCases.map { ($0, $0.displayName) }, current: library.posterSize) { library.posterSize = $0 },
                stageSettingChoice("library.spacing", "Spacing", options: LibraryGridDensity.allCases.map { ($0, $0.displayName) }, current: library.density) { library.density = $0 },
                stageSettingChoice("library.titles", "Under Posters", "Shown for the poster that has focus",
                                   options: LibraryTitleDisplay.allCases.map { ($0, $0.displayName) }, current: library.titleDisplay) { library.titleDisplay = $0 },
            ]),
            StageSettingSection(title: "Header", items: [
                stageSettingToggle("library.genreChips", "Genre Chips", "One-press genres under the library names. When off, Genre is a menu next to Year.",
                                   isOn: library.showGenreChips) { library.showGenreChips = $0 },
            ]),
            StageSettingSection(title: "Tabs", note: "Which libraries appear at all is set in Content.", items: [
                stageSettingAction("library.order", "Library Order…", tabs.isEmpty ? "Connect a Plex server to arrange the libraries" : tabs.map { $0.title ?? "Library" }.joined(separator: ", "),
                                   enabled: tabs.count > 1) { [weak self] in self?.openLibraryOrder() },
                stageSettingToggle("library.collectionsTab", "Collections Tab", "Shown after your libraries", isOn: library.showCollectionsTab) { library.showCollectionsTab = $0 },
                stageSettingChoice("library.defaultTab", "Open Library On", options: openOn, current: library.defaultTab) { library.defaultTab = $0 },
            ]),
            StageSettingSection(title: "Remember", items: [
                stageSettingToggle("library.rememberViewMode", "Grid or List View", "Reopen in the view you used last", isOn: library.rememberViewMode) { library.rememberViewMode = $0 },
                stageSettingToggle("library.rememberSort", "Sort for Each Library", "e.g. Movies by newest added, TV Shows by title", isOn: library.rememberSort) { library.rememberSort = $0 },
                stageSettingToggle("library.rememberFilters", "Filters for Each Library", "Keep the selected genre and year when you come back", isOn: library.rememberFilters) { library.rememberFilters = $0 },
            ]),
            StageSettingSection(items: [
                stageSettingAction("library.reset", "Reset Library Screen to Defaults", destructive: true) { library.resetToDefaults() },
            ]),
        ]
    }

    /// Movie and TV libraries in the saved tab order.
    private var libraryTabs: [PlexLibrary] {
        let tabs = libraries.filter { $0.type == "movie" || $0.type == "show" }
        return LibraryScreenSettings.shared.ordered(tabs) { $0.key }
    }

    /// The Mac's drag-to-reorder tab list, with the remote.
    func openLibraryOrder() {
        guard let navigator else { return }
        let library = LibraryScreenSettings.shared
        let changes = library.objectWillChange.map { _ in () }
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .eraseToAnyPublisher()
        let editor = StageListEditorController(title: "Library Order", note: "Select a library to move it. The Library shows them in this order.", placePrefix: "libraryorder", changes: changes) { [weak self] in
            (self?.libraryTabs ?? []).map {
                StageListEntry(id: $0.key, title: $0.title ?? "Library", subtitle: $0.type == "show" ? "TV Shows library" : "Movies library", icon: $0.type == "show" ? "tv" : "film")
            }
        }
        editor.move = { [weak self] id, delta in
            guard let self else { return }
            var ids = self.libraryTabs.map(\.key)
            guard let from = ids.firstIndex(of: id), ids.indices.contains(from + delta) else { return }
            ids.swapAt(from, from + delta)
            library.tabOrder = ids
        }
        editor.onClose = { [weak self] in self?.refresh() }
        navigator.push(navigator.pushed(editor, view: AnyView(StageListEditorView(controller: editor))))
    }

    // MARK: Content

    var contentPane: [StageSettingSection] {
        let settings = settings
        let off = settings.discoveryDisabled
        // Library visibility needs a Plex server.
        let libraries = AppModeStore.shared.isStremioOnly ? [] : librariesPane
        return libraries + [
            StageSettingSection(title: "Discovery", items: [
                stageSettingToggle("content.libraryOnly", "Library Only", "Hide Trending, Trakt picks, Popular on Plex, New & Popular and TMDB results", isOn: off) { settings.setDiscoveryDisabled($0) },
                stageSettingToggle("content.tmdbSearch", "TMDB Results in Search", off ? "Off while Library Only is on" : "Movies and shows you don't own, plus suggestions before you type",
                                   isOn: settings.includeTmdbInSearch, enabled: !off) { settings.includeTmdbInSearch = $0 },
            ]),
            StageSettingSection(title: "Search", items: [
                stageSettingToggle("content.searchDiscover", "Suggestions Before You Type", "Trending titles and genres on the empty Search page", isOn: settings.showSearchDiscoverContent) { settings.showSearchDiscoverContent = $0 },
                stageSettingToggle("content.voice", "Dictation", "Offer the remote\u{2019}s microphone for searches and questions. The Apple TV keyboard keeps its own microphone.", isOn: settings.voiceInputEnabled) { settings.voiceInputEnabled = $0 },
            ]),
            StageSettingSection(title: "Releases", items: [
                stageSettingToggle("content.unreleased", "Hide Unreleased Titles", "On Home, New & Popular and Search, with the Coming Soon rows. Your library and My List keep everything.", isOn: settings.hideUnreleasedContent) { settings.hideUnreleasedContent = $0 },
            ]),
        ]
    }

    // MARK: Navigation

    var navigationPane: [StageSettingSection] {
        let settings = settings
        let off = settings.discoveryDisabled
        let bar = StageBarStyle.shared
        var sections = [
            StageSettingSection(title: "Top Bar", note: "Until you choose, the Apple TV shows Always Expanded.", items: [
                stageSettingChoice("navigation.barStyle", "Bar Style", "How the bar shows its labels",
                                   options: NavigationBarStyle.allCases.map { ($0, $0 == .adaptive ? "Adaptive (labels while the bar has focus)" : $0.displayName) },
                                   current: bar.barStyle) { bar.barStyle = $0 },
                stageSettingToggle("navigation.glow", "Glass Glow", "Adds soft light around the selected tab", isOn: bar.glowEnabled) { bar.glowEnabled = $0 },
            ]),
            StageSettingSection(title: "Tabs", note: "The New & Popular tab shows trending content, top 10 lists, and upcoming releases.", items: [
                stageSettingToggle("navigation.newPopular", "New & Popular Tab", off ? "Disabled by Library Only Mode" : "Show New & Popular tab in navigation",
                                   isOn: settings.showNewPopularTab, enabled: !off) { settings.showNewPopularTab = $0 },
            ]),
        ]
        if AppModeStore.shared.isStremioOnly {
            sections.append(StageSettingSection(note: "Library is hidden because it needs a Plex server. Connect Plex in Settings → Plex to show it.", items: []))
        }
        return sections
    }
}

// MARK: - Top bar style

/// The Mac's "Bar Style" and "Glass Glow" (NavigationStyleStore), for the
/// Apple TV's top bar. Same profile-scoped keys. The Apple TV keeps showing
/// labels unless "Always Compact" or "Adaptive" is chosen: its approved
/// design has labels, where the Mac's unset default is compact.
@MainActor
final class StageBarStyle: ObservableObject {
    static let shared = StageBarStyle()

    private enum Keys {
        static let barStyle = "navigationBarStyle"
        static let barGlow = "navigationBarGlow"
    }

    private let defaults = UserDefaults.standard
    private var profileObserver: AnyCancellable?
    private var isLoading = false

    @Published var barStyle: NavigationBarStyle {
        didSet { if !isLoading, barStyle != oldValue { defaults.set(barStyle.rawValue, forKey: defaults.profileKey(Keys.barStyle)) } }
    }

    @Published var glowEnabled: Bool {
        didSet { if !isLoading, glowEnabled != oldValue { defaults.set(glowEnabled, forKey: defaults.profileKey(Keys.barGlow)) } }
    }

    private init() {
        barStyle = Self.storedStyle()
        glowEnabled = Self.storedGlow()
        profileObserver = ProfileSettings.shared.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor [weak self] in self?.reload() } }
    }

    private static func storedStyle() -> NavigationBarStyle {
        let defaults = UserDefaults.standard
        return defaults.string(forKey: defaults.profileKey(Keys.barStyle)).flatMap(NavigationBarStyle.init(rawValue:)) ?? .expanded
    }

    private static func storedGlow() -> Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: defaults.profileKey(Keys.barGlow)) as? Bool ?? true
    }

    func reload() {
        isLoading = true
        defer { isLoading = false }
        let style = Self.storedStyle()
        if style != barStyle { barStyle = style }
        let glow = Self.storedGlow()
        if glow != glowEnabled { glowEnabled = glow }
    }

    /// Whether the tabs show their names, given whether the bar has focus.
    func showsLabels(barFocused: Bool) -> Bool {
        switch barStyle {
        case .expanded: return true
        case .compact: return false
        case .adaptive: return barFocused
        }
    }
}
