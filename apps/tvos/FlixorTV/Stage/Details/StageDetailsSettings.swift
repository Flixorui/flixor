//
//  StageDetailsSettings.swift
//  FlixorTV
//
//  Settings > Details, after the Mac's DetailsScreenSettingsView: page style,
//  the page sections (shown or hidden here, reordered in a sheet), the hero
//  trailer, episode display, suggested rows and ratings. The section order
//  and the episode switches are the Mac's DetailsSectionsStore.
//
//  The reorder sheet works like Live TV's custom channel order: Select picks a
//  section up, Up and Down move it, Select puts it down; Play/Pause shows or
//  hides the focused section. Places: detailsorder.N, detailsorder.N.grabbed,
//  detailsorder.reset.
//

import Combine
import SwiftUI

extension StageSettingsController {
    var detailsScreenPane: [StageSettingSection] {
        let settings = settings
        let store = DetailsSectionsStore.shared
        let preferences = StagePreferences.shared
        let defaults = UserDefaults.standard
        let tabbed = defaults.detailsScreenLayout == "tabbed"

        var sectionItems: [StageSetting] = [
            StageSetting(id: "details.hero", title: "Hero", subtitle: "Artwork, title, actions and overview. Always first.", kind: .info("First")),
        ]
        for preference in store.sections {
            let key = preference.key
            sectionItems.append(StageSetting(
                id: "details.section.\(key.rawValue)", title: key.title, subtitle: key.subtitle,
                kind: .toggle(Self.isShown(key)) { Self.setShown(key, $0) }
            ))
        }
        sectionItems.append(StageSetting(id: "details.reorder", title: "Reorder Sections", subtitle: "Pick a section up and move it with the remote",
                                         kind: .action { [weak self] in self?.openDetailsSectionOrder() }))
        sectionItems.append(StageSetting(id: "details.sectionsReset", title: "Reset to Defaults", subtitle: nil, kind: .action {
            store.resetToDefaults()
            settings.showCastCrew = true
            settings.showRelatedContent = true
        }))

        return [
            StageSettingSection(title: "Screen Layout", items: [
                StageSetting(id: "details.pageStyle", title: "Page Style", subtitle: "Tabs follow the section order below",
                             kind: .choice(options: ["One Page", "Tabbed"], selected: tabbed ? 1 : 0) { defaults.detailsScreenLayout = $0 == 1 ? "tabbed" : "unified" }),
            ]),
            StageSettingSection(title: "Page Sections", note: "Sections show in this order. In the tabbed layout each visible section becomes a tab.", items: sectionItems),
            StageSettingSection(title: "Hero", items: [
                StageSetting(id: "details.trailer", title: "Trailer Button", subtitle: "Offer the trailer beside Play",
                             kind: .toggle(settings.showTrailerButton) { settings.showTrailerButton = $0 }),
                StageSetting(id: "details.badges", title: "Quality Badges", subtitle: "4K, HDR, Dolby Vision and Atmos for titles in your library",
                             kind: .toggle(preferences.detailsShowsTechBadges) { preferences.detailsShowsTechBadges = $0 }),
            ]),
            StageSettingSection(title: "Hero Trailer", items: [
                StageSetting(id: "details.heroTrailer", title: "Play Trailer in Background", subtitle: "After a few seconds on a details page, play the trailer behind the title",
                             kind: .toggle(preferences.detailsTrailerEnabled) { preferences.detailsTrailerEnabled = $0 }),
                StageSetting(id: "details.heroTrailerMuted", title: "Start Muted", subtitle: nil,
                             kind: .toggle(preferences.detailsTrailerStartsMuted) { preferences.detailsTrailerStartsMuted = $0 },
                             enabled: preferences.detailsTrailerEnabled),
            ]),
            StageSettingSection(title: "Episode Display", items: [
                StageSetting(id: "details.episodeLayout", title: "Episode Layout", subtitle: "How episodes appear on TV show pages",
                             kind: .choice(options: ["Horizontal", "Vertical"], selected: defaults.episodeLayout == "vertical" ? 1 : 0) {
                                 defaults.episodeLayout = $0 == 1 ? "vertical" : "horizontal"
                             }),
                StageSetting(id: "details.seasonPicker", title: "Season Picker", subtitle: "Text chips, or season posters with episode counts",
                             kind: .choice(options: ["Chips", "Posters"], selected: store.seasonPickerStyle == .posters ? 1 : 0) {
                                 store.seasonPickerStyle = $0 == 1 ? .posters : .chips
                             }),
                StageSetting(id: "details.blur", title: "Hide Spoilers for Unwatched Episodes", subtitle: "Blur thumbnails and hide descriptions until an episode has focus",
                             kind: .toggle(store.hideEpisodeSpoilers) { store.hideEpisodeSpoilers = $0 }),
                StageSetting(id: "details.episodeRatings", title: "Episode Ratings", subtitle: "Show the TMDB rating on each episode",
                             kind: .toggle(store.showEpisodeRatings) { store.showEpisodeRatings = $0 }),
            ]),
            StageSettingSection(title: "Suggested Rows", items: [
                StageSetting(id: "details.suggestedShape", title: "Card Shape", subtitle: "Related and similar titles",
                             kind: .choice(options: ["Landscape", "Poster"], selected: defaults.suggestedLayout == "poster" ? 1 : 0) {
                                 defaults.suggestedLayout = $0 == 1 ? "poster" : "landscape"
                             }),
            ]),
            StageSettingSection(title: "Ratings", note: "Automatic uses MyBluray first, then Plex, then MDBList, then TMDB. A source with nothing for a title falls back to Automatic. MyBluray and MDBList need their keys in Settings.",
                                items: RatingKind.allCases.map(ratingRow)),
            StageSettingSection(title: "Metadata", note: "These settings apply to movie and TV show detail pages.", items: [
                StageSetting(id: "details.external", title: "Prefer TMDB Metadata", subtitle: "Use TMDB titles and summaries over Plex's. Always on for a TMDB language other than English.",
                             kind: .toggle(settings.preferExternalMetadata) { settings.preferExternalMetadata = $0 }),
            ]),
        ]
    }

    /// One row per rating: Off, or where it comes from (the Mac's toggle and
    /// source menu as one choice); ratings with a single source are a switch.
    private func ratingRow(_ kind: RatingKind) -> StageSetting {
        let ratings = RatingPreferencesStore.shared
        var subtitle = kind.subtitle
        if kind.sources == [.mdblist] {
            let ready = settings.mdblistEnabled && !settings.mdblistApiKey.isEmpty
            subtitle += ready ? " · from MDBList" : " · needs an MDBList key"
        }
        guard kind.sources.count > 1 else {
            return StageSetting(id: "details.rating.\(kind.rawValue)", title: kind.title, subtitle: subtitle,
                                kind: .toggle(ratings.isShown(kind)) { ratings.shownBinding(kind).wrappedValue = $0 })
        }
        let sources: [RatingSource] = [.automatic] + kind.sources
        let options = ["Off"] + sources.map(\.title)
        let selected = ratings.isShown(kind) ? (sources.firstIndex(of: ratings.source(kind)) ?? 0) + 1 : 0
        return StageSetting(id: "details.rating.\(kind.rawValue)", title: kind.title, subtitle: subtitle,
                            kind: .choice(options: options, selected: selected) { index in
            ratings.shownBinding(kind).wrappedValue = index > 0
            if index > 0 { ratings.sourceBinding(kind).wrappedValue = sources[index - 1] }
        })
    }

    /// Cast and Suggested also drive the older profile switches other screens
    /// read, so both stay in step (the Mac's DetailsSectionOrderList).
    static func isShown(_ key: DetailsSectionKey) -> Bool {
        let enabled = DetailsSectionsStore.shared.isEnabled(key)
        switch key {
        case .cast: return enabled && TVProfileSettings.shared.showCastCrew
        case .suggested: return enabled && TVProfileSettings.shared.showRelatedContent
        case .trailers: return enabled && StagePreferences.shared.detailsShowsTrailers
        case .about: return enabled && StagePreferences.shared.detailsShowsAbout
        default: return enabled
        }
    }

    static func setShown(_ key: DetailsSectionKey, _ value: Bool) {
        DetailsSectionsStore.shared.setEnabled(key, value)
        switch key {
        case .cast: TVProfileSettings.shared.showCastCrew = value
        case .suggested: TVProfileSettings.shared.showRelatedContent = value
        case .trailers: StagePreferences.shared.detailsShowsTrailers = value
        case .about: StagePreferences.shared.detailsShowsAbout = value
        default: break
        }
    }

    func openDetailsSectionOrder() {
        guard let navigator else { return }
        let sheet = StageDetailsOrderController { [weak self, weak navigator] in
            navigator?.dismissOverlay()
            self?.refresh()
        }
        navigator.present(navigator.pushed(sheet, view: AnyView(StageDetailsOrderView(controller: sheet))))
    }
}

// MARK: - Reorder sheet

@MainActor
final class StageDetailsOrderController: ObservableObject, StageScreen, StageDescribing {
    let store = DetailsSectionsStore.shared
    @Published private(set) var index = 0
    @Published private(set) var grabbed = false
    @Published private(set) var nudge: EdgeNudge?
    private var nudgeToken = 0
    private let onClose: () -> Void
    private var cancellables: Set<AnyCancellable> = []

    init(onClose: @escaping () -> Void) {
        self.onClose = onClose
        store.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
    }

    /// The sections, then the reset row.
    var count: Int { store.sections.count + 1 }
    var isOnReset: Bool { index == store.sections.count }

    var focusPlace: String {
        isOnReset ? "detailsorder.reset" : "detailsorder.\(index)\(grabbed ? ".grabbed" : "")"
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        guard !direction.isHorizontal else { return .handled }
        let next = index + direction.step
        let limit = grabbed ? store.sections.count : count
        guard next >= 0, next < limit else { return edge(direction) }
        if grabbed {
            let key = store.sections[index].key
            withAnimation(StageMotion.focusSpring) {
                store.move(key, by: direction.step)
                index = next
            }
        } else {
            withAnimation(StageMotion.focusSpring) { index = next }
        }
        return .handled
    }

    func select() {
        if isOnReset {
            withAnimation(StageMotion.settle) {
                store.resetToDefaults()
                TVProfileSettings.shared.showCastCrew = true
                TVProfileSettings.shared.showRelatedContent = true
            }
            return
        }
        withAnimation(StageMotion.focusSpring) { grabbed.toggle() }
    }

    /// Play/Pause shows or hides the focused section.
    func playPause() {
        guard !isOnReset, store.sections.indices.contains(index) else { return }
        let key = store.sections[index].key
        StageSettingsController.setShown(key, !StageSettingsController.isShown(key))
        objectWillChange.send()
    }

    func back() -> Bool {
        if grabbed {
            withAnimation(StageMotion.focusSpring) { grabbed = false }
            return true
        }
        onClose()
        return true
    }

    @discardableResult
    private func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .edge
    }
}

struct StageDetailsOrderView: View {
    @ObservedObject var controller: StageDetailsOrderController
    @ObservedObject private var store: DetailsSectionsStore
    @Environment(\.flixorTheme) private var theme

    init(controller: StageDetailsOrderController) {
        self.controller = controller
        _store = ObservedObject(wrappedValue: controller.store)
    }

    private let rowHeight: CGFloat = 84
    private let visible = 9

    var body: some View {
        let sections = store.sections
        let total = sections.count + 1
        let first = max(0, min(controller.index - visible / 2, total - visible))
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.5)
            VStack(alignment: .leading, spacing: 0) {
                Text("Page Sections").font(.stage(36, .bold)).foregroundStyle(theme.textPrimary)
                Text(controller.grabbed ? "Move it with Up and Down, then press Select to put it down."
                     : "Select a section to move it. Play/Pause shows or hides it. The hero always stays first.")
                    .font(.stage(21, .medium)).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8).padding(.bottom, 26)
                ZStack(alignment: .top) {
                    ForEach(Array(first..<min(total, first + visible + 1)), id: \.self) { row in
                        Group {
                            if row < sections.count {
                                sectionRow(sections[row].key, row: row)
                            } else {
                                resetRow(row: row)
                            }
                        }
                        .offset(y: CGFloat(row - first) * rowHeight)
                    }
                }
                .frame(width: 588, height: CGFloat(visible) * rowHeight, alignment: .top)
                // Room for the focused row's growth and nudge; rows past an edge fade.
                .stageClip(x: 20, y: 14, fade: [first > 0 ? .top : [], first + visible < total ? .bottom : []])
                .animation(StageMotion.rowTravel, value: first)
            }
            .padding(.horizontal, 56)
            .padding(.top, 80)
            .frame(width: 700, height: StageMetrics.screen.height, alignment: .top)
            .background(.ultraThinMaterial)
            .background(theme.surface.opacity(0.7))
            .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1) }
            .transition(.move(edge: .trailing))
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
    }

    private func sectionRow(_ key: DetailsSectionKey, row: Int) -> some View {
        let focused = controller.index == row
        let shown = StageSettingsController.isShown(key)
        return HStack(spacing: 16) {
            Text("\(row + 1)").font(.stage(20, .medium)).monospacedDigit()
                .foregroundStyle(focused ? Color.black.opacity(0.5) : theme.textTertiary)
                .frame(width: 34, alignment: .trailing)
            Image(systemName: key.icon).font(.stage(22, .semibold))
                .foregroundStyle(focused ? Color.black.opacity(0.7) : theme.textSecondary)
                .frame(width: 34)
            Text(key.title).font(.stage(25, focused ? .semibold : .medium)).lineLimit(1)
                .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (shown ? theme.textPrimary : theme.textTertiary))
            Spacer()
            if !shown {
                Text("Hidden").font(.stage(18, .semibold)).foregroundStyle(focused ? Color.black.opacity(0.5) : theme.textTertiary)
            }
            if focused {
                Image(systemName: controller.grabbed ? "chevron.up.chevron.down" : "line.3.horizontal")
                    .font(.stage(24, .semibold))
                    .foregroundStyle(controller.grabbed ? theme.accent : Color.black.opacity(0.45))
            }
        }
        .padding(.horizontal, 18)
        .frame(width: 560, height: rowHeight - 8)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(focused ? Color.white : Color.clear))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.accent.opacity(focused && controller.grabbed ? 1 : 0), lineWidth: 5))
        .scaleEffect(focused ? 1.03 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .frame(width: 588)
        .opacity(shown || focused ? 1 : 0.7)
    }

    private func resetRow(row: Int) -> some View {
        let focused = controller.index == row
        return HStack {
            Image(systemName: "arrow.counterclockwise").font(.stage(22, .semibold))
            Text("Reset to Defaults").font(.stage(25, focused ? .semibold : .medium))
            Spacer()
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textSecondary)
        .padding(.horizontal, 18)
        .frame(width: 560, height: rowHeight - 8)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(focused ? Color.white : Color.clear))
        .scaleEffect(focused ? 1.03 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .frame(width: 588)
    }
}
