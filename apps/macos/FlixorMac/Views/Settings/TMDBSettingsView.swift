//
//  TMDBSettingsView.swift
//  FlixorMac
//
//  TMDB integration settings - macOS System Settings style
//

import FlixorKit
import SwiftUI

struct TMDBSettingsView: View {
    @ObservedObject private var profileSettings = ProfileSettings.shared
    @State private var apiKey = UserDefaults.standard.tmdbApiKey
    @State private var keyRefused = false

    private let tmdbColor = Color(hex: "01B4E4")

    // Language names as TMDB lists them; the same choices as on Apple TV.
    private static let languages: [(code: String, name: LocalizedStringKey)] = [
        ("en", "English"), ("es", "Spanish"), ("fr", "French"), ("de", "German"), ("it", "Italian"), ("pt", "Portuguese"),
        ("nl", "Dutch"), ("sv", "Swedish"), ("da", "Danish"), ("no", "Norwegian"), ("pl", "Polish"), ("tr", "Turkish"),
        ("ru", "Russian"), ("hi", "Hindi"), ("ja", "Japanese"), ("ko", "Korean"), ("zh", "Chinese"), ("ar", "Arabic"),
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s16) {
            SettingsSectionHeader(title: "API Key")
            SettingsGroupCard {
                VStack(alignment: .leading, spacing: DS.Space.s6) {
                    SecureField("Optional: your own TMDB API key", text: $apiKey)
                        .textFieldStyle(.settings)
                    Text(keyRefused ? "TMDB doesn't accept this key. Check it, or leave it empty to use Flixor's key." : "Leave empty to use Flixor's key.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(keyRefused ? AnyShapeStyle(SettingsChrome.destructive) : AnyShapeStyle(.secondary))
                }
                .padding(.horizontal, DS.Space.s12)
                .padding(.vertical, DS.Space.s10)
            }
            // Used once typing stops, or when the page closes.
            .task(id: apiKey) {
                try? await Task.sleep(nanoseconds: 800_000_000)
                if !Task.isCancelled { await useKey() }
            }
            .onDisappear { Task { await useKey() } }

            // Language
            SettingsSectionHeader(title: "Language")
            SettingsGroupCard {
                SettingsRow(icon: "character.bubble.fill", iconColor: .purple, title: "Localized Metadata", subtitle: "Prefer localized titles and summaries") {
                    Toggle("", isOn: $profileSettings.tmdbLocalizedMetadata).labelsHidden()
                }
                SettingsRow(icon: "globe", iconColor: .blue, title: "Metadata Language", showDivider: false) {
                    Picker("", selection: $profileSettings.tmdbLanguage) {
                        ForEach(Self.languages, id: \.code) { Text($0.name).tag($0.code) }
                    }
                    .labelsHidden()
                    .frame(width: 140)
                    .disabled(!profileSettings.tmdbLocalizedMetadata)
                }
            }

            // Metadata Options
            SettingsSectionHeader(title: "Metadata")
            SettingsGroupCard {
                SettingsRow(icon: "sparkles", iconColor: tmdbColor, title: "Enrich Metadata", subtitle: "Fetch cast, logos, and extras from TMDB", showDivider: false) {
                    Toggle("", isOn: $profileSettings.tmdbEnrichMetadata).labelsHidden()
                }
            }
        }
    }

    private func useKey() async {
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        if UserDefaults.standard.tmdbApiKey != key { UserDefaults.standard.tmdbApiKey = key }
        await TMDBConfiguration.apply()
        keyRefused = key.isEmpty ? false : await FlixorCore.shared.tmdb.refusesKey()
    }
}
