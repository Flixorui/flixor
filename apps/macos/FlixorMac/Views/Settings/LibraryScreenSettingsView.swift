//
//  LibraryScreenSettingsView.swift
//  FlixorMac
//
//  Settings > Library Screen: a live preview, then grid appearance, the
//  libraries of each server (order, on or off), and what the Library opens
//  with and remembers. Values live in LibraryScreenSettings (per profile).
//

import FlixorKit
import SwiftUI
import UniformTypeIdentifiers

struct LibraryScreenSettingsView: View {
    @ObservedObject private var settings = LibraryScreenSettings.shared
    @ObservedObject private var profileSettings = ProfileSettings.shared
    @ObservedObject private var pool = FlixorCore.shared.plexPool
    @State private var showPreview = true
    @State private var libraries: [LibraryTab] = []
    @State private var hasLoaded = false
    @State private var posters: [LibraryPreviewPoster] = []
    @State private var draggingId: String?

    struct LibraryTab: Identifiable, Equatable {
        let id: String
        let title: String
        let type: String
        let server: PlexLibraryServer
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.sectionGap) {
            CollapsiblePreviewSection(title: "Preview", isExpanded: $showPreview) {
                LibraryScreenPreview(
                    tabs: previewLibraries.map(\.title),
                    server: servers.count > 1 ? previewLibraries.first?.server.name : nil,
                    posters: posters,
                    showCollections: settings.showCollectionsTab,
                    showGenreChips: settings.showGenreChips,
                    posterSize: settings.posterSize.resolved(homeSize: profileSettings.posterSize),
                    density: settings.density,
                    titles: settings.titleDisplay
                )
            }

            layoutSection
            librariesSection
            openingSection

            HStack {
                Spacer()
                Button("Reset Library Screen to Defaults") {
                    withAnimation(DS.Motion.standard) { settings.resetToDefaults() }
                }
                .buttonStyle(.settingsSecondary)
            }
        }
        .task(id: pool.generation) { await loadLibraries() }
        .task(id: previewLibraries.first?.id) { await loadPosters() }
    }

    // MARK: Layout

    private var layoutSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.controlGap) {
            SettingsSectionHeader(title: "Layout")
            SettingsGroupCard {
                SettingsRow(icon: "arrow.up.left.and.arrow.down.right", iconColor: .green, title: "Poster Size") {
                    menu($settings.posterSize) {
                        ForEach(LibraryPosterSize.allCases) { Text($0.displayName).tag($0) }
                    }
                }
                SettingsRow(icon: "square.grid.3x3", iconColor: .blue, title: "Spacing") {
                    menu($settings.density) {
                        ForEach(LibraryGridDensity.allCases) { Text($0.displayName).tag($0) }
                    }
                }
                SettingsRow(icon: "textformat", iconColor: .purple, title: "Under Posters") {
                    menu($settings.titleDisplay) {
                        ForEach(LibraryTitleDisplay.allCases) { Text($0.displayName).tag($0) }
                    }
                }
                SettingsRow(icon: "tag", iconColor: .orange, title: "Genre Chips",
                            subtitle: "A row of genres above the posters. When off, Genre is a menu next to Year.",
                            showDivider: false) {
                    Toggle("", isOn: $settings.showGenreChips).labelsHidden()
                }
            }
        }
    }

    /// Menus are as wide as their choice and end where the switches do.
    private func menu<Value: Hashable, Content: View>(_ selection: Binding<Value>, @ViewBuilder content: () -> Content) -> some View {
        Picker("", selection: selection, content: content).labelsHidden().fixedSize()
    }

    // MARK: Libraries

    private var filter: PlexLibraryFilter { PlexLibraryFilter(enabledKeys: profileSettings.enabledLibraryKeys) }
    private var servers: [PlexLibraryServer] { PlexLibraryServer.all(of: libraries.map(\.server)) }

    private func ordered(on server: PlexLibraryServer) -> [LibraryTab] {
        settings.ordered(libraries) { $0.id }.filter { $0.server == server }
    }

    /// What the Library opens with: the first server that shows a library.
    private var previewLibraries: [LibraryTab] {
        servers.lazy.map { server in ordered(on: server).filter { filter.shows($0.id) } }.first { !$0.isEmpty } ?? []
    }

    private var librariesSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.controlGap) {
            SettingsSectionHeader(title: "Libraries")
            if libraries.isEmpty {
                SettingsGroupCard {
                    if hasLoaded {
                        SettingsRow(icon: "server.rack", iconColor: .gray, title: "No Plex libraries",
                                    subtitle: "Connect a Plex server to arrange the Library tabs.", showDivider: false)
                    } else {
                        SettingsRow(title: "Loading libraries…", showDivider: false) { ProgressView().controlSize(.small) }
                    }
                }
            }
            VStack(spacing: DS.Space.s12) {
                ForEach(servers) { server in
                    serverCard(server)
                }
            }
            SettingsFootnote(servers.count > 1
                ? "Each server has its own tabs; switch servers at the top of the Library. Libraries that are off also leave Home."
                : "The tabs of the Library, in this order. Libraries that are off also leave Home.")
        }
    }

    private func serverCard(_ server: PlexLibraryServer) -> some View {
        let rows = ordered(on: server)
        return SettingsGroupCard {
            if servers.count > 1 {
                HStack(spacing: DS.Space.s8) {
                    Image(systemName: "server.rack").font(.flixorIcon(DS.Icon.xs, weight: .semibold))
                    Text(verbatim: server.name).font(.system(size: 12, weight: .semibold))
                    Spacer()
                    Text("\(rows.filter { filter.shows($0.id) }.count) of \(rows.count) shown").font(.system(size: 11.5))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, DS.Space.s12)
                .padding(.vertical, DS.Space.s8)
                .background(Color.white.opacity(0.04))
            }
            ForEach(Array(rows.enumerated()), id: \.element.id) { index, library in
                libraryRow(library, index: index, of: rows)
                    .onDrag {
                        draggingId = library.id
                        return NSItemProvider(object: library.id as NSString)
                    }
                    .onDrop(of: [UTType.text], delegate: LibraryTabDropDelegate(
                        target: library.id, dragging: $draggingId, settings: settings, currentIds: rows.map(\.id)))
            }
        }
    }

    private func libraryRow(_ library: LibraryTab, index: Int, of rows: [LibraryTab]) -> some View {
        let isShown = filter.shows(library.id)
        return SettingsRow(icon: library.type == "show" ? "tv" : "film", iconColor: library.type == "show" ? .purple : .blue,
                           title: .verbatim(library.title), showDivider: index < rows.count - 1) {
            HStack(spacing: DS.Space.s12) {
                if rows.count > 1 {
                    HStack(spacing: DS.Space.s2) {
                        moveButton(library, by: -1, in: rows, systemImage: "chevron.up", label: "Move \(library.title) up", isEnabled: index > 0)
                        moveButton(library, by: 1, in: rows, systemImage: "chevron.down", label: "Move \(library.title) down", isEnabled: index < rows.count - 1)
                    }
                }
                Toggle("", isOn: Binding(get: { isShown }, set: { show(library, $0) }))
                    .labelsHidden()
                    .accessibilityLabel("Show \(library.title)")
            }
        }
        .contentShape(Rectangle())
    }

    private func show(_ library: LibraryTab, _ isOn: Bool) {
        profileSettings.enabledLibraryKeys = filter.storing(library.id, on: isOn, all: allKeys)
    }

    private func moveButton(_ library: LibraryTab, by offset: Int, in rows: [LibraryTab], systemImage: String, label: LocalizedStringKey, isEnabled: Bool) -> some View {
        Button {
            var ids = rows.map(\.id)
            guard let from = ids.firstIndex(of: library.id), ids.indices.contains(from + offset) else { return }
            ids.swapAt(from, from + offset)
            withAnimation(DS.Motion.standard) { settings.setTabOrder(ids) }
        } label: {
            Image(systemName: systemImage).font(.flixorIcon(DS.Icon.xs, weight: .semibold)).frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .tint(.secondary)
        .foregroundStyle(.secondary)
        .opacity(isEnabled ? 1 : 0.3)
        .disabled(!isEnabled)
        .accessibilityLabel(label)
    }

    // MARK: Opening

    private var openingSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.controlGap) {
            SettingsSectionHeader(title: "Opening the Library")
            SettingsGroupCard {
                SettingsRow(icon: "flag", iconColor: .green, title: "Open On") {
                    menu($settings.defaultTab) {
                        Text("Last used").tag(LibraryScreenSettings.lastUsedTab)
                        ForEach(servers) { server in
                            Section(servers.count > 1 ? server.name : "") {
                                ForEach(ordered(on: server).filter { filter.shows($0.id) }) { library in
                                    Text(verbatim: library.title).tag(LibraryScreenSettings.sectionTab(library.id))
                                }
                            }
                        }
                        if settings.showCollectionsTab {
                            Divider()
                            Text("Collections").tag(LibraryScreenSettings.collectionsTab)
                        }
                    }
                }
                SettingsRow(icon: "square.stack.3d.up", iconColor: .gray, title: "Collections Tab") {
                    Toggle("", isOn: $settings.showCollectionsTab).labelsHidden()
                }
                SettingsRow(icon: "square.grid.2x2", iconColor: .teal, title: "Remember Grid or List") {
                    Toggle("", isOn: $settings.rememberViewMode).labelsHidden()
                }
                SettingsRow(icon: "arrow.up.arrow.down", iconColor: .indigo, title: "Remember Each Library’s Sort Order") {
                    Toggle("", isOn: $settings.rememberSort).labelsHidden()
                }
                SettingsRow(icon: "line.3.horizontal.decrease.circle", iconColor: .pink, title: "Remember Each Library’s Filters",
                            subtitle: "Keeps the genre and year you picked", showDivider: false) {
                    Toggle("", isOn: $settings.rememberFilters).labelsHidden()
                }
            }
        }
    }

    // MARK: Loading

    /// Every library's key, music and photos included: the on/off list covers them too.
    @State private var allKeys: [String] = []

    private func loadLibraries() async {
        struct LibraryResponse: Codable { let key: String; let title: String; let type: String }
        let libs: [LibraryResponse]? = try? await APIClient.shared.get("/api/plex/libraries")
        hasLoaded = true
        guard let libs else { return }
        allKeys = libs.map(\.key)
        libraries = libs.filter { $0.type == "movie" || $0.type == "show" }.map {
            let server = PlexLibraryServer(libraryKey: $0.key)
            return LibraryTab(id: $0.key, title: server.stripped($0.title), type: $0.type, server: server)
        }
    }

    /// The newest titles of the previewed library.
    private func loadPosters() async {
        guard let library = previewLibraries.first else { return }
        let response = try? await APIClient.shared.getPlexLibraryAll(sectionKey: library.id, type: library.type == "show" ? 2 : 1, sort: "addedAt:desc", limit: 10)
        guard let items = response?.Metadata, !Task.isCancelled else { return }
        posters = items.map {
            LibraryPreviewPoster(id: $0.ratingKey, title: $0.title ?? "", year: $0.year.map(String.init) ?? "",
                                 url: ImageService.shared.plexImageURL(path: $0.thumb, width: 240, height: 360))
        }
    }
}

/// A real title in the preview.
struct LibraryPreviewPoster: Identifiable, Equatable {
    let id: String
    let title: String
    let year: String
    let url: URL?
}

private struct LibraryTabDropDelegate: DropDelegate {
    let target: String
    @Binding var dragging: String?
    let settings: LibraryScreenSettings
    let currentIds: [String]

    func dropEntered(info: DropInfo) {
        // Libraries stay with their server.
        guard let dragging, dragging != target, currentIds.contains(dragging) else { return }
        Task { @MainActor in
            withAnimation(DS.Motion.standard) { settings.moveTab(dragging, to: target, currentIds: currentIds) }
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

    func performDrop(info: DropInfo) -> Bool {
        dragging = nil
        return true
    }
}

// MARK: - Live preview

/// The top of the Library, small: its header and one row of posters, following the settings.
private struct LibraryScreenPreview: View {
    let tabs: [String]
    let server: String?
    let posters: [LibraryPreviewPoster]
    let showCollections: Bool
    let showGenreChips: Bool
    let posterSize: CardPosterSize
    let density: LibraryGridDensity
    let titles: LibraryTitleDisplay
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 6) {
                tabRow.frame(maxWidth: .infinity, alignment: .leading)
                if let server { pill(server, systemImage: "server.rack") }
                if !showGenreChips { pill(String(localized: "Genre")) }
                pill(String(localized: "Year"))
            }
            if showGenreChips {
                HStack(spacing: 5) {
                    ForEach(Array(["All", "Action", "Comedy", "Drama", "Romance", "Thriller", "Family"].enumerated()), id: \.offset) { index, genre in
                        Text(LocalizedStringKey(genre)).font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(index == 0 ? Color.black : theme.textSecondary)
                            .padding(.horizontal, 7).frame(height: 17)
                            .background(Capsule().fill(index == 0 ? Color.white : Color.white.opacity(0.08)))
                    }
                }
            }
            Rectangle().fill(theme.separator).frame(height: 0.5)
            HStack(alignment: .top, spacing: density.spacing * 0.5) {
                ForEach(0..<posterCount, id: \.self) { index in
                    poster(posters.indices.contains(index) ? posters[index] : nil)
                }
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: DS.Radius.group).fill(Color(hex: 0x0E0E10)))
        .animation(DS.Motion.standard, value: posterSize)
        .animation(DS.Motion.standard, value: density)
        .animation(DS.Motion.standard, value: titles)
        .animation(DS.Motion.standard, value: showGenreChips)
        .accessibilityHidden(true)
    }

    /// One line, always: names that don't fit are cut at the edge, as the real row scrolls.
    private var tabRow: some View {
        Color.clear.frame(height: 20).overlay(alignment: .leading) {
            HStack(spacing: 12) {
                ForEach(Array(displayTabs.enumerated()), id: \.offset) { index, tab in
                    Text(verbatim: tab).font(.system(size: 15, weight: .heavy))
                        .foregroundStyle(index == 0 ? Color.white : Color.white.opacity(0.35))
                }
            }
            .lineLimit(1)
            .fixedSize()
        }
        .clipped()
    }

    private func poster(_ item: LibraryPreviewPoster?) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Color.white.opacity(0.08)
                .aspectRatio(2 / 3, contentMode: .fit)
                .overlay {
                    if let url = item?.url {
                        CachedAsyncImage(url: url, contentMode: .fill, maxPixelSize: 360) { Color.clear }
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
            if titles != .none {
                Text(verbatim: item?.title ?? " ").font(.system(size: 9, weight: .medium)).lineLimit(1)
                if titles == .titleAndYear {
                    Text(verbatim: item?.year ?? " ").font(.system(size: 8)).foregroundStyle(theme.textTertiary)
                }
            }
        }
        .frame(maxWidth: .infinity)
    }

    private var displayTabs: [String] {
        (tabs.isEmpty ? [String(localized: "Movies"), String(localized: "TV Shows")] : tabs)
            + (showCollections ? [String(localized: "Collections")] : [])
    }

    private var posterCount: Int {
        switch posterSize {
        case .small: return 10
        case .medium: return 8
        case .large: return 7
        case .xlarge: return 6
        }
    }

    private func pill(_ text: String, systemImage: String? = nil) -> some View {
        HStack(spacing: 4) {
            if let systemImage { Image(systemName: systemImage).font(.system(size: 8, weight: .semibold)).foregroundStyle(theme.textSecondary) }
            Text(verbatim: text).font(.system(size: 9, weight: .semibold)).lineLimit(1)
            Image(systemName: "chevron.down").font(.system(size: 6, weight: .bold)).foregroundStyle(theme.textTertiary)
        }
        .padding(.horizontal, 8).frame(height: 18)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .fixedSize()
    }
}
