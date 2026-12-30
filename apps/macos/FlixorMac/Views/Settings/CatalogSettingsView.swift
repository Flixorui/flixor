//
//  CatalogSettingsView.swift
//  FlixorMac
//
//  Catalog settings - macOS System Settings style
//

import SwiftUI
import FlixorKit

struct CatalogSettingsView: View {
    @ObservedObject private var profileSettings = ProfileSettings.shared

    @State private var libraries: [PlexLibrary] = []
    @State private var isLoading = false
    @State private var errorMessage: String?

    private var filter: PlexLibraryFilter {
        PlexLibraryFilter(enabledKeys: profileSettings.enabledLibraryKeys)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s24) {
            if isLoading {
                loadingSection
            } else if let error = errorMessage {
                errorSection(error)
            } else if libraries.isEmpty {
                emptySection
            } else {
                librariesSection
            }
        }
        .task { await loadLibraries() }
        .onReceive(FlixorCore.shared.plexPool.$generation.dropFirst().debounce(for: .milliseconds(400), scheduler: RunLoop.main)) { _ in
            Task { await loadLibraries() }
        }
    }

    private var loadingSection: some View {
        SettingsGroupCard {
            HStack(spacing: DS.Space.s12) {
                ProgressView()
                    .scaleEffect(0.7)
                Text("Loading libraries...")
                    .font(.flixor(.callout))
                    .foregroundStyle(.secondary)
                Spacer()
            }
            .padding(DS.Space.s16)
        }
    }

    private func errorSection(_ error: String) -> some View {
        VStack(spacing: DS.Space.s16) {
            SettingsGroupCard {
                VStack(spacing: DS.Space.s12) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.flixorIcon(DS.Icon.xxl))
                        .foregroundStyle(.orange)

                    Text("Failed to load libraries")
                        .font(.flixor(.bodyLarge, weight: .semibold))

                    Text(error)
                        .font(.flixor(.footnote))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)

                    Button("Retry") {
                        Task { await loadLibraries() }
                    }
                    .buttonStyle(.settingsSecondary)
                }
                .frame(maxWidth: .infinity)
                .padding(DS.Space.s24)
            }
        }
    }

    private var emptySection: some View {
        SettingsGroupCard {
            VStack(spacing: DS.Space.s12) {
                Image(systemName: "folder.badge.questionmark")
                    .font(.flixorIcon(DS.Icon.xxl))
                    .foregroundStyle(.secondary)

                Text("No libraries found")
                    .font(.flixor(.bodyLarge, weight: .semibold))

                Text("Connect to a Plex server to see your libraries.")
                    .font(.flixor(.footnote))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(DS.Space.s24)
        }
    }

    private var librariesSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.s16) {
            SettingsSectionHeader(title: "Plex Libraries")
            SettingsGroupCard {
                ForEach(Array(libraries.enumerated()), id: \.element.key) { index, library in
                    libraryRow(library, showDivider: index < libraries.count - 1)
                }
            }
            SettingsFootnote("Hidden libraries leave the Library tabs and Home.")
        }
    }

    private func libraryRow(_ library: PlexLibrary, showDivider: Bool) -> some View {
        let isEnabled = filter.shows(library.key)

        return SettingsRow(
            icon: libraryIcon(for: library.type),
            iconColor: libraryColor(for: library.type),
            title: .verbatim(library.title ?? String(localized: "Unknown Library")),
            showDivider: showDivider
        ) {
            Toggle("", isOn: Binding(
                get: { isEnabled },
                set: { enabled in toggleLibrary(library.key, enabled: enabled) }
            ))
            .labelsHidden()
        }
    }

    private func libraryIcon(for type: String) -> String {
        switch type.lowercased() {
        case "movie": return "film.fill"
        case "show": return "tv.fill"
        case "artist": return "music.note"
        case "photo": return "photo.fill"
        default: return "folder.fill"
        }
    }

    private func libraryColor(for type: String) -> Color {
        switch type.lowercased() {
        case "movie": return .orange
        case "show": return .blue
        case "artist": return .pink
        case "photo": return .green
        default: return .gray
        }
    }

    private func toggleLibrary(_ key: String, enabled: Bool) {
        profileSettings.enabledLibraryKeys = filter.storing(key, on: enabled, all: libraries.map(\.key))
    }

    @MainActor
    private func loadLibraries() async {
        isLoading = libraries.isEmpty
        errorMessage = nil

        do {
            let libs: [PlexLibrary] = try await APIClient.shared.get("/api/plex/libraries")
            libraries = libs
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
    }
}
