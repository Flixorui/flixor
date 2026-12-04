//
//  StageStremioSettings.swift
//  FlixorTV
//
//  Settings > Stremio, with the Mac's groups: the addons (install by link,
//  configure, reorder, uninstall), Playback with what Play does on addon
//  content, and the source rules with their preview. Addon links are long, so
//  installing one is also a field in Phone Setup, and configuring one hands
//  its configure page to a phone (StageStremioConfigure.swift).
//
//  Elsewhere, with the features they belong to: Catalog Rows on Home (Home). Search Addon Catalogs and Addon Posters wait
//  for addon results in Search and catalog rows.
//

import Combine
import SwiftUI

@MainActor
final class StageStremioSettingsModel: ObservableObject {
    static let shared = StageStremioSettingsModel()

    @Published private(set) var addons: [StremioAddonSummary] = []
    @Published private(set) var isInstalling = false
    @Published private(set) var installMessage: String?
    @Published private(set) var hasLoaded = false

    private init() {}

    func refresh() async {
        await StremioService.shared.ensureInitialized(installDefaults: ProfileSettings.shared.stremioPlaybackEnabled)
        addons = await StremioService.shared.getAddonSummary()
        hasLoaded = true
    }

    /// Installs an addon from its manifest link and says what happened.
    @discardableResult
    func install(_ link: String) async -> String {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "stremio://", with: "https://")
        guard !trimmed.isEmpty else { return "Enter an addon link first." }
        isInstalling = true
        installMessage = "Installing…"
        defer { isInstalling = false }
        do {
            let manifest = try await StremioService.shared.installAddon(from: trimmed)
            // Installing the first stream addon is the point at which Stremio is in use.
            if !ProfileSettings.shared.stremioPlaybackEnabled { ProfileSettings.shared.stremioPlaybackEnabled = true }
            await refresh()
            installMessage = "Installed \(manifest.name)."
            return "Installed \(manifest.name)"
        } catch {
            let reason = StageSourcesController.withoutAddresses(error.localizedDescription)
            installMessage = "Couldn't install: \(reason)"
            return "Couldn't install the addon: \(reason)"
        }
    }

    /// Installs the link a configured addon gave and lets it take the old
    /// installation's place in the addon order. A different addon is simply added.
    @discardableResult
    func replace(_ old: StremioAddonSummary, with link: String) async -> String {
        let trimmed = link.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "stremio://", with: "https://")
        guard !trimmed.isEmpty else { return "Enter an addon link first." }
        let service = StremioService.shared
        isInstalling = true
        installMessage = "Installing…"
        defer { isInstalling = false }
        // The installation this screen opened on, or (after a failed link put it back
        // under a new installation id) the same addon now.
        let installed = await service.getInstalledAddons()
        let position = installed.firstIndex { $0.installationId == old.installationId }
            ?? installed.firstIndex { $0.id == old.addonId }
        let oldInstallation = position.map { installed[$0].installationId } ?? old.installationId
        do {
            let manifest: StremioAddonManifest
            if old.streamCapable {
                // Stream addons may be installed twice: install first, then drop the old one.
                manifest = try await service.installAddon(from: trimmed)
                if manifest.id == old.addonId, manifest.installationId != oldInstallation {
                    await service.removeAddon(installationId: oldInstallation)
                }
            } else {
                // Other addons install once, so the old one goes first; it comes back if the new link fails.
                await service.removeAddon(installationId: oldInstallation)
                do {
                    manifest = try await service.installAddon(from: trimmed)
                } catch {
                    if let previous = old.manifestURL, (try? await service.installAddon(from: previous)) != nil {
                        await moveLast(to: position)
                    }
                    throw error
                }
            }
            if manifest.id == old.addonId { await moveLast(to: position) }
            if !ProfileSettings.shared.stremioPlaybackEnabled { ProfileSettings.shared.stremioPlaybackEnabled = true }
            await refresh()
            let message = manifest.id == old.addonId ? "Updated \(manifest.name) with its new configuration." : "Installed \(manifest.name)."
            installMessage = message
            return message
        } catch {
            await refresh()
            let reason = StageSourcesController.withoutAddresses(error.localizedDescription)
            installMessage = "Couldn't install: \(reason)"
            return "Couldn't install the addon: \(reason)"
        }
    }

    /// Moves the most recently installed addon to `position` in the addon order.
    private func moveLast(to position: Int?) async {
        guard let position else { return }
        let count = await StremioService.shared.getInstalledAddons().count
        guard count > 1, position < count - 1 else { return }
        await StremioService.shared.moveAddons(fromOffsets: IndexSet(integer: count - 1), toOffset: position)
    }

    func uninstall(_ addon: StremioAddonSummary) {
        Task {
            await StremioService.shared.removeAddon(installationId: addon.installationId)
            await refresh()
            installMessage = "Uninstalled \(addon.name)."
        }
    }

    /// Addon order decides the order of sources and of "Follow addon order".
    func move(_ addon: StremioAddonSummary, by step: Int) {
        guard let index = addons.firstIndex(of: addon), addons.indices.contains(index + step) else { return }
        Task {
            // `moveAddons` takes the addon out, then puts it back at this index.
            await StremioService.shared.moveAddons(fromOffsets: IndexSet(integer: index), toOffset: step > 0 ? index + 1 : index - 1)
            await refresh()
        }
    }
}

extension StageSettingsController {
    var stremioPane: [StageSettingSection] {
        let model = StageStremioSettingsModel.shared
        let profile = ProfileSettings.shared
        let defaults = UserDefaults.standard

        func toggle(_ id: String, _ title: String, _ subtitle: String, _ keyPath: ReferenceWritableKeyPath<ProfileSettings, Bool>) -> StageSetting {
            StageSetting(id: id, title: title, subtitle: subtitle, kind: .toggle(profile[keyPath: keyPath]) { profile[keyPath: keyPath] = $0 })
        }
        /// A switch stored in UserDefaults that Home or Search read: they follow the change straight away.
        func defaultsToggle(_ id: String, _ title: String, _ subtitle: String, get: @escaping () -> Bool, set: @escaping (Bool) -> Void) -> StageSetting {
            StageSetting(id: id, title: title, subtitle: subtitle, kind: .toggle(get()) { [weak self] value in
                set(value)
                // Home reloads its catalog rows when this model changes.
                StageStremioSettingsModel.shared.objectWillChange.send()
                self?.refresh()
            })
        }
        func choice<Value: Equatable>(_ id: String, _ title: String, _ subtitle: String?, options: [(Value, String)], current: Value, set: @escaping (Value) -> Void) -> StageSetting {
            StageSetting(id: id, title: title, subtitle: subtitle,
                         kind: .choice(options: options.map(\.1), selected: options.firstIndex { $0.0 == current }) { set(options[$0].0) })
        }

        // Addons
        let streamCount = model.addons.filter(\.streamCapable).count
        let subtitleCount = model.addons.filter(\.subtitleCapable).count
        var addonItems: [StageSetting] = [
            StageSetting(
                id: "stremio.status",
                title: model.addons.isEmpty ? "No addons" : "\(model.addons.count) addon\(model.addons.count == 1 ? "" : "s") installed",
                subtitle: model.addons.isEmpty ? "Install stream and subtitle addons to play from Stremio" : nil,
                kind: .info(model.addons.isEmpty ? "" : "\(streamCount) for streams, \(subtitleCount) for subtitles")
            ),
            StageSetting(
                id: "stremio.install", title: model.isInstalling ? "Installing…" : "Install an Addon",
                subtitle: "Paste a Stremio addon manifest link",
                kind: .text(value: "", placeholder: "https://example.com/manifest.json", secure: false) { link in
                    Task { await model.install(link) }
                },
                enabled: !model.isInstalling
            ),
            StageSetting(id: "stremio.phone", title: "Install from Your Phone", subtitle: "Paste the link on your phone instead of typing it",
                         kind: .action { [weak self] in self?.openPhoneSetup?() }),
        ]
        for (index, addon) in model.addons.enumerated() {
            var parts: [String] = []
            if addon.streamCapable { parts.append("Streams") }
            if addon.subtitleCapable { parts.append("Subtitles") }
            if addon.catalogCapable { parts.append("Catalogs") }
            // The manifest link can carry an account key: its host only.
            if let host = addon.manifestURL.flatMap(URL.init(string:))?.host { parts.append(host) }
            addonItems.append(StageSetting(
                id: "stremio.addon.\(addon.installationId)",
                title: addon.name,
                subtitle: addon.configurationRequired
                    ? "This addon requires configuration before it can return results."
                    : parts.joined(separator: " · "),
                kind: .action { [weak self] in
                    var options: [(String, () -> Void)] = []
                    if addon.configureURL != nil {
                        options.append(("Configure", { [weak self] in self?.navigator?.openAddonConfiguration(addon) }))
                    }
                    if index > 0 { options.append(("Move Up", { model.move(addon, by: -1) })) }
                    if index < model.addons.count - 1 { options.append(("Move Down", { model.move(addon, by: 1) })) }
                    options.append(("Uninstall", { model.uninstall(addon) }))
                    self?.navigator?.pick(title: addon.name, options: options.map(\.0), selected: nil) { options[$0].1() }
                }
            ))
        }

        // The Mac's "Addons" group, after Source Rules: what addons add beyond streams.
        let featureItems: [StageSetting] = [
            toggle("stremio.subtitleAddons", "Subtitle Addons", "Fetch subtitles from Stremio subtitle addons", \.stremioSubtitleAddonsEnabled),
            defaultsToggle("stremio.catalogRows", "Catalog Rows on Home", "A Home row for each catalog your addons provide",
                           get: { defaults.stageShowStremioCatalogRows }, set: { defaults.stageShowStremioCatalogRows = $0 }),
            defaultsToggle("stremio.catalogSearch", "Search Addon Catalogs", "Include addon catalog matches in search",
                           get: { defaults.stremioCatalogSearchEnabled }, set: { defaults.stremioCatalogSearchEnabled = $0 }),
            defaultsToggle("stremio.addonPosters", "Addon Posters",
                           "Use the posters addons supply (some show ratings on the artwork) instead of TMDB posters",
                           get: { defaults.stageStremioUseAddonPosters }, set: { defaults.stageSetStremioUseAddonPosters($0) }),
        ]

        // Playback, with what Play does (StreamPlayActionRows on the Mac)
        let action = defaults.stremioPlayAction
        let actionSubtitle: String = {
            switch action {
            case .showSources: return "Always open the list of sources"
            case .playBest: return "Start the best playable source. Use Sources on the title to see the list."
            case .matchRules: return "Start the best source that fits your rules, or show the list if none does"
            case .addonOrder: return "Try your first addon, then fall back to the next one in your addon order"
            }
        }()
        var playbackItems: [StageSetting] = [
            toggle("stremio.enabled", "Stremio Playback", "Show Stremio source buttons on details pages", \.stremioPlaybackEnabled),
            choice("stremio.playAction", "When I Press Play on Addon Content", actionSubtitle,
                   options: StremioPlayAction.allCases.map { ($0, $0.displayName) }, current: action) { [weak self] in
                defaults.stremioPlayAction = $0
                self?.refresh()
            },
        ]
        if action.isAutomatic {
            let limits = [3, 5, 8, 10, 15, 30]
            let current = defaults.stremioAutoPickTimeLimit
            playbackItems.append(choice(
                "stremio.wait", "Wait for Addons", "Longest to wait before deciding with the sources that have arrived",
                options: (limits.contains(current) ? limits : (limits + [current]).sorted()).map { ($0, "\($0) seconds") }, current: current
            ) { [weak self] in
                defaults.stremioAutoPickTimeLimit = $0
                self?.refresh()
            })
        }
        playbackItems += [
            toggle("stremio.tmdb", "On TMDB Details", "Allow Stremio playback for TMDB titles when their IDs can be matched", \.stremioShowOnTmdbDetails),
            toggle("stremio.resume", "Resume From Last Source", "Offer the last Stremio source again while it's still cached", \.stremioPreferCachedSourceResume),
            choice("stremio.unsupported", "Unsupported Sources", "Stream types Flixor can't play",
                   options: StremioUnsupportedSourceVisibility.allCases.map { ($0, $0.description) },
                   current: profile.stremioUnsupportedSourceVisibility) { profile.stremioUnsupportedSourceVisibility = $0 },
        ]

        let footnote = isStremioOnlyMode
            ? "Running without Plex: addons provide streams, TMDB and Trakt the titles. Watch history and My List stay on this Apple TV (and sync with Trakt if connected)."
            : "Addon streams are offered next to your Plex library. The first addon in the list is asked first."
        let installNote = " OpenSubtitles is installed automatically the first time Stremio is enabled."
        var sections: [StageSettingSection] = [
            StageSettingSection(title: "Installed Addons", note: model.installMessage ?? (footnote + (model.addons.isEmpty && !isStremioOnlyMode ? installNote : "")), items: addonItems),
            StageSettingSection(title: "Playback", note: nil, items: playbackItems),
        ]

        if action == .matchRules {
            sections += sourceRulesSections(addons: model.addons)
        }
        sections.append(StageSettingSection(title: "Addons", note: nil, items: featureItems))
        return sections
    }

    /// The "Match my rules" editor, with the Mac's live preview.
    private func sourceRulesSections(addons: [StremioAddonSummary]) -> [StageSettingSection] {
        let defaults = UserDefaults.standard
        var rules = defaults.stremioStreamRules
        let matcher = try? StreamRuleMatcher(rules: rules, matchingBudget: 0.05)
        let note: String
        if matcher == nil {
            note = "This pattern isn't valid, or repeats inside a repeat like (a+)+ and could hang, so Play will show the list of sources."
        } else if rules.includeIsRegex {
            note = "Sources must match the Include pattern (not case-sensitive). Leave it empty to allow any. Sources containing any Exclude word are skipped."
        } else {
            note = "Sources must contain one of the Include words, separated by | or commas. Leave it empty to allow any. Sources containing any Exclude word are skipped."
        }
        let resolutions = [2160, 1080, 720, 480]
        let streamAddons = addons.filter(\.streamCapable)
        // A preferred addon that has been removed reads as no preference.
        let preferred = streamAddons.contains { $0.installationId == rules.preferredAddonId } ? rules.preferredAddonId : nil
        func save(_ change: (inout StreamSelectionRules) -> Void) {
            change(&rules)
            defaults.stremioStreamRules = rules
            refresh()
        }
        func choice<Value: Equatable>(_ id: String, _ title: String, options: [(Value, String)], current: Value, set: @escaping (Value) -> Void) -> StageSetting {
            StageSetting(id: id, title: title, subtitle: nil,
                         kind: .choice(options: options.map(\.1), selected: options.firstIndex { $0.0 == current }) { set(options[$0].0) })
        }

        let items: [StageSetting] = [
            StageSetting(id: "stremio.rules.include", title: "Include",
                         kind: .text(value: rules.include, placeholder: "2160p|4K", secure: false) { text in save { $0.include = text } }),
            choice("stremio.rules.includeKind", "Include Is", options: [(false, "Words"), (true, "Regular Expression")], current: rules.includeIsRegex) { value in
                save { $0.includeIsRegex = value }
            },
            StageSetting(id: "stremio.rules.exclude", title: "Exclude", subtitle: "Sources containing any of these whole words are skipped.",
                         kind: .text(value: rules.exclude, placeholder: "CAM|TS|HDTS", secure: false) { text in save { $0.exclude = text } }),
            choice("stremio.rules.addon", "Preferred Addon",
                   options: [(String?.none, "Any addon")] + streamAddons.map { (String?.some($0.installationId), $0.name) },
                   current: preferred) { value in save { $0.preferredAddonId = value } },
            choice("stremio.rules.resolution", "Highest Resolution",
                   options: [(Int?.none, "No limit")] + resolutions.map { (Int?.some($0), $0 == 2160 ? "4K" : "\($0)p") },
                   current: rules.maxResolution) { value in save { $0.maxResolution = value } },
        ]
        // Preview: example release names and what the rules make of them.
        var preview: [StageSetting] = []
        if let matcher {
            for (index, example) in Self.ruleExamples.enumerated() {
                let verdict = matcher.verdict(text: example, resolution: StremioSourceRanking.resolutionBucket(text: example))
                preview.append(StageSetting(id: "stremio.rules.preview.\(index)", title: example, kind: .info(verdict.previewLabel)))
            }
        } else {
            preview.append(StageSetting(id: "stremio.rules.preview.none", title: "Fix the pattern above to see which sources it matches.", kind: .info("")))
        }
        return [
            StageSettingSection(title: "Source Rules", note: note, items: items),
            StageSettingSection(title: "Preview", note: nil, items: preview),
        ]
    }

    /// The Mac's example release names for the rules preview.
    private static let ruleExamples = [
        "Movie 2024 2160p WEB-DL DV HDR x265",
        "Movie 2024 1080p BluRay x264 DTS",
        "Movie 2024 720p WEBRip x265",
        "Movie 2024 HDCAM 720p x264",
        "Movie.2024.HDTS.1080p.x264",
        "Movie 2024 TS 480p",
    ]
}

private extension StreamRuleVerdict {
    var previewLabel: String {
        switch self {
        case .match: return "Matches"
        case .timedOut: return "Too slow to check"
        case .missingInclude: return "No include match"
        case .excluded(let word): return "Excluded: \(word)"
        case .aboveResolutionLimit: return "Above limit"
        }
    }
}
