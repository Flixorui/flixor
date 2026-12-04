//
//  StageHomeSettings.swift
//  FlixorTV
//
//  Settings > Home, following the Mac's Home page (HomeScreenAppearanceView):
//  Hero (layout, auto-rotate, source), the row list (reorder, rename, hide),
//  Row Sources, Continue Watching, Catalog Rows and Cards. Parts of the Mac
//  page with no Apple TV counterpart are left out: the previews (the screen
//  behind Settings is the preview), the Upcoming row (not on the Apple TV
//  yet), "Show Library Titles" (it changes nothing on the Mac either) and the
//  hover preview (the stage previews the focused card).
//

import Combine
import FlixorKit
import SwiftUI

extension StageSettingsController {
    // MARK: Builders shared by the panes in this folder

    func stageSettingToggle(_ id: String, _ title: String, _ subtitle: String? = nil, isOn: Bool, enabled: Bool = true, set: @escaping (Bool) -> Void) -> StageSetting {
        StageSetting(id: id, title: title, subtitle: subtitle, kind: .toggle(isOn, set), enabled: enabled)
    }

    func stageSettingChoice<Value: Equatable>(
        _ id: String, _ title: String, _ subtitle: String? = nil,
        options: [(Value, String)], current: Value, enabled: Bool = true,
        set: @escaping (Value) -> Void
    ) -> StageSetting {
        StageSetting(
            id: id, title: title, subtitle: subtitle,
            kind: .choice(options: options.map(\.1), selected: options.firstIndex { $0.0 == current }) { set(options[$0].0) },
            enabled: enabled
        )
    }

    func stageSettingAction(_ id: String, _ title: String, _ subtitle: String? = nil, enabled: Bool = true, destructive: Bool = false, _ run: @escaping () -> Void) -> StageSetting {
        StageSetting(id: id, title: title, subtitle: subtitle, kind: .action(run), enabled: enabled, destructive: destructive)
    }

    // MARK: Home

    var homePane: [StageSettingSection] {
        let settings = settings
        let preferences = StagePreferences.shared
        let rows = HomeRowsStore.shared
        let cards = CardStyleStore.shared
        let stremioOnly = AppModeStore.shared.isStremioOnly
        let libraryOnly = settings.discoveryDisabled
        let offNote = "Off while Library Only is on"
        let heroOn = settings.showHeroSection
        let trailers = preferences.stageTrailersEnabled

        var hero: [StageSetting] = [
            stageSettingToggle("home.hero", "Show Hero", isOn: heroOn) { settings.showHeroSection = $0 },
        ]
        if heroOn {
            hero += [
                stageSettingChoice("home.heroLayout", "Layout", "Billboard: an inset card. Carousel: edge to edge.",
                                   options: [("billboard", "Billboard"), ("carousel", "Carousel")], current: preferences.heroLayout) { preferences.heroLayout = $0 },
                stageSettingToggle("home.heroRotate", "Auto-Rotate", isOn: settings.heroAutoRotate) { settings.heroAutoRotate = $0 },
                heroSourceSetting(rows),
            ]
        }

        var sources: [StageSetting] = [
            stageSettingToggle("home.rows.watchlist", "Watchlist", isOn: settings.showWatchlist) { settings.showWatchlist = $0 },
            stageSettingToggle("home.rows.trending", "Trending", libraryOnly ? offNote : "From TMDB", isOn: settings.showTrendingRows, enabled: !libraryOnly) { settings.showTrendingRows = $0 },
            stageSettingToggle("home.rows.trakt", "Trakt", libraryOnly ? offNote : "Trending, popular and recommended on Trakt", isOn: settings.showTraktRows, enabled: !libraryOnly) { settings.showTraktRows = $0 },
            stageSettingToggle("home.rows.plexPopular", stremioOnly ? "Popular" : "Popular on Plex", libraryOnly ? offNote : nil, isOn: settings.showPlexPopular, enabled: !libraryOnly) { settings.showPlexPopular = $0 },
        ]
        // Collections and On Deck come from a Plex server.
        if !stremioOnly {
            sources.append(stageSettingToggle("home.rows.collections", "Collections", "Plex collections as rows", isOn: settings.showCollectionRows) { settings.showCollectionRows = $0 })
            if settings.showCollectionRows {
                sources.append(stageSettingAction("home.rows.chooseCollections", "Choose Collections…") { [weak self] in self?.openCollectionRows() })
            }
            sources.append(stageSettingToggle("home.rows.ondeck", "On Deck", "Next episodes of shows you're watching", isOn: settings.showOnDeckRow) { settings.showOnDeckRow = $0 })
        }

        var sections: [StageSettingSection] = [
            StageSettingSection(title: "Hero", note: heroOn ? "The stage behind Home always follows the card that has focus." : nil, items: hero),
            StageSettingSection(title: "Stage Preview", note: "The stage is the artwork behind Home. It follows whichever card has focus.", items: [
                stageSettingToggle("home.trailers", "Play Trailers on the Stage", "After resting on a title", isOn: trailers) { preferences.stageTrailersEnabled = $0 },
                stageSettingChoice("home.trailerDelay", "Delay", "How long focus rests before the trailer starts",
                                   options: [(1.0, "1 second"), (2.0, "2 seconds"), (3.0, "3 seconds"), (5.0, "5 seconds")],
                                   current: preferences.stageTrailerDelay, enabled: trailers) { preferences.stageTrailerDelay = $0 },
                stageSettingChoice("home.trailerSound", "Trailer", options: [(true, "Muted"), (false, "With Sound")],
                                   current: preferences.stageTrailersMuted, enabled: trailers) { preferences.stageTrailersMuted = $0 },
            ]),
            StageSettingSection(title: "Rows", note: "Rows you turn off stay in the list so you can bring them back.", items: [
                stageSettingAction("home.rows.edit", "Edit Rows…", rowListSummary(rows)) { [weak self] in self?.openRowEditor() },
                stageSettingAction("home.rows.resetOrder", "Reset Order", rows.hasCustomOrder ? "Back to the default order" : "Rows are in the default order", enabled: rows.hasCustomOrder) {
                    rows.resetOrder()
                },
            ]),
            StageSettingSection(title: "Row Sources", note: "Turns a whole set of rows on or off. Hide single rows in the list above.", items: sources),
        ]
        // The Recently Added row is backed by the Plex library.
        if !stremioOnly {
            sections.append(StageSettingSection(title: "Recently Added", items: [
                stageSettingToggle("home.rows.groupEpisodes", "Group Episodes by Series", "Show series posters instead of single episodes", isOn: settings.groupRecentlyAddedEpisodes) {
                    settings.groupRecentlyAddedEpisodes = $0
                },
            ]))
        }

        let style = preferences.continueWatchingStyle
        sections.append(StageSettingSection(
            title: "Continue Watching",
            note: settings.showContinueWatching ? nil : "Continue Watching is turned off in the row list above.",
            items: continueWatchingSourceSettings() + [
                stageSettingChoice("home.cw.style", "Card Style", "Landscape: title artwork. Wide: the episode itself.",
                                   options: ContinueWatchingCardStyle.allCases.map { ($0, $0.title) }, current: style) { preferences.continueWatchingStyle = $0 },
                stageSettingToggle("home.cw.progress", "Progress and Time Left", "The bar along the bottom of Landscape cards",
                                   isOn: preferences.continueWatchingShowsProgress, enabled: style == .landscape) { preferences.continueWatchingShowsProgress = $0 },
                stageSettingChoice("home.cw.sort", "Sort Order", "Order of items in the row",
                                   options: ContinueWatchingSort.allCases.map { ($0, $0.title) }, current: rows.continueWatchingSort) { rows.continueWatchingSort = $0 },
                stageSettingToggle("home.cw.blur", "Blur Next-Up Thumbnails", "Hide stills of episodes you haven't started (Wide cards)",
                                   isOn: rows.continueWatchingBlurNextUp) { rows.continueWatchingBlurNextUp = $0 },
            ]
        ))
        sections.append(upcomingRulesSection())
        sections.append(topShelfSection())  // Stage/TopShelf/StageTopShelfSettings.swift
        sections.append(StageSettingSection(
            title: "Playback Source Cache",
            note: "Playback source caching stores recent URLs and provider metadata locally for faster resume across Plex and alternate providers such as Stremio. Disable it if you experience expired or unstable links.",
            items: [
                stageSettingToggle("home.cw.cache", "Cache Playback Sources", "Reuse recent provider URLs for faster resume", isOn: settings.useCachedStreams) { settings.useCachedStreams = $0 },
                stageSettingChoice("home.cw.ttl", "Cache Duration",
                                   options: [(900, "15 min"), (1800, "30 min"), (3600, "1 hour"), (21600, "6 hours"), (43200, "12 hours"), (86400, "24 hours")],
                                   current: settings.streamCacheTTL, enabled: settings.useCachedStreams) { settings.streamCacheTTL = $0 },
            ]
        ))
        sections.append(StageSettingSection(title: "Catalog Rows", items: [
            stageSettingChoice("home.rowShape", "Card Shape", "Plex, Stremio and discovery rows",
                               options: [(TVRailCardShape.landscape, "Landscape"), (.poster, "Poster")], current: settings.defaultRailCardShape) { settings.defaultRailCardShape = $0 },
        ]))
        sections.append(StageSettingSection(title: "Cards", note: "Size and corners apply to the rows on Home and Details. The Library and My List follow the size when Library > Poster Size is Same as Home.", items: [
            stageSettingChoice("home.cards.size", "Card Poster Size", options: CardPosterSize.allCases.map { ($0, $0.displayName) }, current: cards.posterSize) { cards.posterSize = $0 },
            stageSettingChoice("home.cards.corners", "Corner Style", options: CardCornerStyle.allCases.map { ($0, $0.displayName) }, current: cards.cornerStyle) { cards.cornerStyle = $0 },
            stageSettingChoice("home.cards.titles", "Titles Under Posters", "On Focus shows the title under the poster that has focus",
                               options: CardTitleMode.allCases.map { ($0, $0 == .hover ? "On Focus" : $0.displayName) }, current: cards.titleMode) { cards.titleMode = $0 },
            stageSettingToggle("home.cards.ratings", "Rating Badges", isOn: cards.showRatingBadges) { cards.showRatingBadges = $0 },
        ]))
        return sections
    }

    /// The Mac's Hero Source picker: Default, Continue Watching, My List, then
    /// every known row except those two (HeroSourceSettingsRow).
    private func heroSourceSetting(_ store: HomeRowsStore) -> StageSetting {
        let rowOptions = store.orderedCatalog.filter {
            $0.id != homeContinueWatchingRowId && $0.id != homeWatchlistRowId && $0.kind != .userCollection
        }
        var options: [(HomeHeroSource, String)] = [(.automatic, "Default"), (.continueWatching, "Continue Watching"), (.myList, "My List")]
        options += rowOptions.map { (.row($0.id), store.title(for: $0.id, default: $0.defaultTitle)) }
        if case .row(let id) = store.heroSource, !options.contains(where: { $0.0 == store.heroSource }) {
            options.append((.row(id), "Unavailable row"))
        }
        return stageSettingChoice("home.heroSource", "Hero Source", "Falls back to the default when the source is empty",
                                  options: options, current: store.heroSource) { store.heroSource = $0 }
    }

    /// The Mac's Source picker, shown while Continue Watching is on.
    private func continueWatchingSourceSettings() -> [StageSetting] {
        guard settings.showContinueWatching else { return [] }
        return [
            stageSettingChoice("home.cw.source", "Source",
                               FlixorCore.shared.isTraktAuthenticated
                                   ? "Automatic combines your library with Trakt progress and next episodes"
                                   : "Connect Trakt to include your Trakt progress",
                               options: ContinueWatchingSource.allCases.map { ($0, $0.title) },
                               current: UserDefaults.standard.continueWatchingSource) { source in
                UserDefaults.standard.continueWatchingSource = source
                NotificationCenter.default.post(name: .continueWatchingSourceDidChange, object: nil)
            },
        ]
    }

    /// "Upcoming: New Episodes" (the Mac's UpcomingNewEpisodeSettings).
    private func upcomingRulesSection() -> StageSettingSection {
        let store = UpcomingEpisodesStore.shared
        let rules = store.newRules
        var items = [
            stageSettingToggle("home.upcoming.showNew", "Show New Episodes", "Episodes from the last 7 days you haven't watched, in the Upcoming row and page",
                               isOn: rules.showNew) { store.newRules.showNew = $0 },
        ]
        if rules.showNew {
            items += [
                stageSettingToggle("home.upcoming.started", "Only Shows You've Started", "Leave out shows you follow but haven't watched yet",
                                   isOn: rules.onlyStartedShows) { store.newRules.onlyStartedShows = $0 },
                stageSettingChoice("home.upcoming.behind", "How Far Behind", "Most unwatched episodes a show may have (needs Trakt)",
                                   options: UpcomingNewEpisodeRules.behindChoices.map { ($0, UpcomingNewEpisodeRules.behindLabel($0)) },
                                   current: rules.maxEpisodesBehind) { store.newRules.maxEpisodesBehind = $0 },
            ]
        }
        return StageSettingSection(title: "Upcoming: New Episodes", items: items)
    }

    private func rowListSummary(_ store: HomeRowsStore) -> String {
        let all = store.orderedCatalog
        guard !all.isEmpty else { return "Your rows appear here once the home screen has loaded." }
        let hidden = all.filter { $0.id == homeContinueWatchingRowId ? !settings.showContinueWatching : store.isHidden($0.id) }.count
        return hidden == 0 ? "\(all.count) rows, all shown" : "\(all.count) rows, \(hidden) hidden"
    }

    // MARK: Row editor

    /// The Mac's row list (HomeRowsEditor): reorder, rename and hide rows.
    func openRowEditor() {
        guard let navigator else { return }
        let store = HomeRowsStore.shared
        let settings = settings
        let changes = Publishers.Merge(store.objectWillChange.map { _ in () }, settings.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .eraseToAnyPublisher()
        let editor = StageListEditorController(title: "Rows", note: "Select a row to move it. Rows you turn off stay here so you can bring them back.", placePrefix: "homerows", changes: changes) {
            store.orderedCatalog.map { row in
                var subtitle = [row.detail ?? row.kind.label]
                if store.customTitle(for: row.id) != nil { subtitle.append("Originally \"\(row.defaultTitle)\"") }
                let visible = row.id == homeContinueWatchingRowId ? settings.showContinueWatching : !store.isHidden(row.id)
                return StageListEntry(id: row.id, title: store.title(for: row.id, default: row.defaultTitle), subtitle: subtitle.joined(separator: " · "),
                                      icon: row.kind.iconName, isOn: visible, canRename: true)
            }
        }
        editor.emptyText = "Your rows appear here once the home screen has loaded."
        editor.move = { id, delta in store.move(id, by: delta) }
        // Continue Watching already has its own switch; both controls share it.
        editor.toggle = { id, on in
            if id == homeContinueWatchingRowId { settings.showContinueWatching = on } else { store.setHidden(id, !on) }
        }
        editor.rename = { [weak navigator] entry in
            guard let row = store.catalog.first(where: { $0.id == entry.id }) else { return }
            navigator?.textEntry = StageTextEntryRequest(title: "Rename Row", text: store.title(for: row.id, default: row.defaultTitle), placeholder: row.defaultTitle, secure: false) { text in
                // An empty name goes back to the default one.
                store.rename(row.id, to: text, defaultTitle: row.defaultTitle)
            }
        }
        editor.resetTitle = "Reset Order"
        editor.canReset = { store.hasCustomOrder }
        editor.reset = { store.resetOrder() }
        editor.onClose = { [weak self] in self?.refresh() }
        navigator.push(navigator.pushed(editor, view: AnyView(StageListEditorView(controller: editor))))
    }

    // MARK: Collection rows

    /// The Mac's "Choose Collections…" (CollectionRowsSettingsView): which
    /// Plex collections may become Home rows.
    func openCollectionRows() {
        guard let navigator else { return }
        let settings = settings
        let model = StageCollectionChoices()
        let changes = Publishers.Merge(model.objectWillChange.map { _ in () }, settings.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(30), scheduler: RunLoop.main)
            .eraseToAnyPublisher()
        let editor = StageListEditorController(
            title: "Collection Rows",
            note: "Turn collections on or off for the home screen. Only the top 5 visible collections are displayed.",
            placePrefix: "collections",
            changes: changes
        ) {
            let hidden = Set(settings.hiddenCollectionKeys)
            return model.collections.map {
                StageListEntry(id: $0.ratingKey, title: $0.title ?? "Untitled Collection", subtitle: $0.childCount.map { "\($0) items" } ?? "Collection",
                               icon: "sparkles", isOn: !hidden.contains($0.ratingKey))
            }
        }
        editor.toggle = { key, on in
            var hidden = settings.hiddenCollectionKeys
            if on { hidden.removeAll { $0 == key } } else if !hidden.contains(key) { hidden.append(key) }
            settings.hiddenCollectionKeys = hidden
        }
        model.onMessage = { [weak editor] message in editor?.emptyText = message }
        editor.emptyText = "Loading collections…"
        editor.onClose = { [weak self] in self?.refresh() }
        navigator.push(navigator.pushed(editor, view: AnyView(StageListEditorView(controller: editor))))
        Task { await model.load() }
    }
}

/// Plex collections for "Choose Collections…", largest first.
@MainActor
final class StageCollectionChoices: ObservableObject {
    @Published private(set) var collections: [PlexCollection] = []
    var onMessage: ((String) -> Void)?

    func load() async {
        guard let server = FlixorCore.shared.plexServer else {
            onMessage?("Plex server not connected")
            objectWillChange.send()
            return
        }
        do {
            let all = try await server.getAllCollections()
            collections = all.filter { ($0.childCount ?? 0) > 0 }.sorted { ($0.childCount ?? 0) > ($1.childCount ?? 0) }
            if collections.isEmpty { onMessage?("No Plex collections found") }
        } catch {
            onMessage?("Failed to load collections: \(error.localizedDescription)")
        }
        objectWillChange.send()
    }
}
