//
//  StageLiveTVSettings.swift
//  FlixorTV
//
//  Personal build only (FLIXOR_LIVE_TV). Settings > Live TV, with the Mac's
//  groups: the Live TV switches, the Xtream account, the xtream-web guide
//  server and the curated lineup. As on the Mac the account fields are a draft
//  until Save. Phone Setup fills the same draft.
//

#if FLIXOR_LIVE_TV
import Combine
import SwiftUI

@MainActor
final class StageLiveTVSettingsModel: ObservableObject {
    static let shared = StageLiveTVSettingsModel()

    private let store = LiveTVStore.shared

    @Published var name = ""
    @Published var serverURL = ""
    @Published var username = ""
    @Published var password = ""
    @Published var guideURL = ""
    @Published var guidePassword = ""
    @Published private(set) var accountMessage: String?
    @Published private(set) var guideMessage: String?
    @Published private(set) var testingAccount = false
    @Published private(set) var testingGuide = false
    /// What the lineup file holds, read once per visit (it is a large file).
    @Published private(set) var lineupSummary: (exported: String, counts: String)?

    private init() { loadFields() }

    // MARK: Drafts

    var draftAccount: LiveTVAccount? {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        let account = LiveTVAccount(
            name: trimmedName.isEmpty ? "Live TV" : trimmedName,
            serverURL: serverURL.trimmingCharacters(in: .whitespacesAndNewlines),
            username: username.trimmingCharacters(in: .whitespacesAndNewlines),
            password: password
        )
        return account.isComplete ? account : nil
    }

    var draftGuide: LiveTVGuideServer? {
        let guide = LiveTVGuideServer(url: guideURL.trimmingCharacters(in: .whitespacesAndNewlines), password: guidePassword)
        return guide.isComplete ? guide : nil
    }

    var hasUnsavedChanges: Bool {
        let account = store.account
        let guide = store.guideServer
        return serverURL != (account?.serverURL ?? "") || username != (account?.username ?? "")
            || password != (account?.password ?? "") || name != (account?.name ?? "")
            || guideURL != (guide?.url ?? "") || guidePassword != (guide?.password ?? "")
    }

    func loadFields() {
        name = store.account?.name ?? ""
        serverURL = store.account?.serverURL ?? ""
        username = store.account?.username ?? ""
        password = store.account?.password ?? ""
        guideURL = store.guideServer?.url ?? ""
        guidePassword = store.guideServer?.password ?? ""
    }

    /// Opening the pane shows what is saved, unless a draft is in progress.
    func paneAppeared() {
        if !hasUnsavedChanges { loadFields() }
        readLineup()
    }

    func readLineup() {
        guard let data = try? Data(contentsOf: LiveTVStore.rulesURL),
              let rules = try? JSONDecoder().decode(CuratedLineupRules.self, from: data) else {
            lineupSummary = nil
            return
        }
        lineupSummary = (
            String(rules.generatedAt.prefix(10)),
            "\(rules.referenceLineup.count) US, \(rules.indianFeeds.count) Indian, \(rules.verifiedSources.count) verified sources"
        )
    }

    // MARK: Actions

    func save() {
        guard let account = draftAccount else {
            accountMessage = "Enter the server, username and password first."
            return
        }
        store.saveAccount(account)
        let guide = draftGuide
        if guide != store.guideServer { store.saveGuideServer(guide) }
        loadFields()
        accountMessage = "Saved."
        store.loadCatalog(force: false)
    }

    func removeAccount() {
        store.saveAccount(nil)
        loadFields()
        accountMessage = "Account removed."
    }

    func removeGuide() {
        store.saveGuideServer(nil)
        loadFields()
        guideMessage = "Guide server removed. The provider guide is used."
    }

    func testAccount() {
        guard let account = draftAccount, !testingAccount else {
            if draftAccount == nil { accountMessage = "Enter the server, username and password first." }
            return
        }
        testingAccount = true
        accountMessage = "Testing…"
        Task {
            defer { testingAccount = false }
            do {
                let status = try await XtreamClient(account: account).authenticate()
                var parts = ["Connected", status.status]
                if let expiry = status.expiresAt { parts.append("expires \(expiry.formatted(date: .abbreviated, time: .omitted))") }
                if let max = status.maxConnections { parts.append("\(status.activeConnections ?? 0) of \(max) connections in use") }
                accountMessage = parts.joined(separator: " · ")
            } catch {
                accountMessage = LiveTVRedactor.redact(error.localizedDescription, account: account)
            }
        }
    }

    func testGuide() {
        guard let guide = draftGuide, !testingGuide else {
            if draftGuide == nil { guideMessage = "Enter the address and password first." }
            return
        }
        testingGuide = true
        guideMessage = "Signing in…"
        Task {
            defer { testingGuide = false }
            do {
                // A test sign-in stores the new session, as on the Mac.
                if guide != store.guideServer { store.saveGuideServer(guide) }
                let client = XtreamWebGuideClient(server: guide)
                try await client.signIn()
                let sample = store.lineup.first.map { [$0.id] } ?? []
                if !sample.isEmpty, let entry = try await client.guide(ids: sample)[sample[0]] {
                    guideMessage = "Signed in · \(entry.source ?? "guide reachable")"
                } else {
                    guideMessage = "Signed in."
                }
            } catch {
                guideMessage = error.localizedDescription
            }
        }
    }

    // MARK: Phone Setup

    static let phoneKeys = (server: "liveServer", username: "liveUsername", password: "livePassword", guideURL: "liveGuideUrl", guidePassword: "liveGuidePassword")

    /// Takes what the phone sent, saves what is complete, and says what happened.
    func applyFromPhone(_ value: (String) -> String?) -> [String] {
        var touchedAccount = false
        var touchedGuide = false
        if !hasUnsavedChanges { loadFields() }
        if let text = value(Self.phoneKeys.server) { serverURL = text; touchedAccount = true }
        if let text = value(Self.phoneKeys.username) { username = text; touchedAccount = true }
        if let text = value(Self.phoneKeys.password) { password = text; touchedAccount = true }
        if let text = value(Self.phoneKeys.guideURL) { guideURL = text; touchedGuide = true }
        if let text = value(Self.phoneKeys.guidePassword) { guidePassword = text; touchedGuide = true }
        var saved: [String] = []
        if touchedAccount {
            if let account = draftAccount {
                store.saveAccount(account)
                accountMessage = "Saved from your phone."
                store.loadCatalog(force: false)
                saved.append("Live TV account")
            } else {
                saved.append("Live TV account details (server, username and password are all needed)")
            }
        }
        if touchedGuide {
            if let guide = draftGuide {
                if guide != store.guideServer { store.saveGuideServer(guide) }
                guideMessage = "Saved from your phone."
                saved.append("Live TV guide server")
            } else {
                saved.append("Live TV guide server details (address and password are both needed)")
            }
        }
        return saved
    }
}

extension StageSettingsController {
    var liveTVPane: [StageSettingSection] {
        let model = StageLiveTVSettingsModel.shared
        let store = LiveTVStore.shared

        func text(_ id: String, _ title: String, _ keyPath: ReferenceWritableKeyPath<StageLiveTVSettingsModel, String>, placeholder: String, secure: Bool = false) -> StageSetting {
            StageSetting(id: id, title: title, kind: .text(value: model[keyPath: keyPath], placeholder: placeholder, secure: secure) { model[keyPath: keyPath] = $0 })
        }
        func action(_ id: String, _ title: String, _ subtitle: String? = nil, enabled: Bool = true, destructive: Bool = false, _ run: @escaping () -> Void) -> StageSetting {
            StageSetting(id: id, title: title, subtitle: subtitle, kind: .action(run), enabled: enabled, destructive: destructive)
        }
        func info(_ id: String, _ title: String, _ value: String) -> StageSetting {
            StageSetting(id: id, title: title, kind: .info(value))
        }

        var account: [StageSetting] = [
            text("livetv.name", "Name", \.name, placeholder: "My IPTV"),
            text("livetv.server", "Server", \.serverURL, placeholder: "http://provider.example:8080"),
            text("livetv.username", "Username", \.username, placeholder: "Not set"),
            text("livetv.password", "Password", \.password, placeholder: "Not set", secure: true),
            action("livetv.test", model.testingAccount ? "Testing…" : "Test Connection", enabled: !model.testingAccount && model.draftAccount != nil) { model.testAccount() },
        ]
        if store.account != nil {
            account.append(action("livetv.remove", "Remove Account", destructive: true) { model.removeAccount() })
        }

        var guide: [StageSetting] = [
            text("livetv.guide.url", "Address", \.guideURL, placeholder: "https://tv.example.app"),
            text("livetv.guide.password", "Password", \.guidePassword, placeholder: "Not set", secure: true),
            action("livetv.guide.test", model.testingGuide ? "Signing in…" : "Test Sign-In", enabled: !model.testingGuide && model.draftGuide != nil) { model.testGuide() },
        ]
        if store.guideServer != nil {
            guide.append(action("livetv.guide.remove", "Remove Guide Server", destructive: true) { model.removeGuide() })
        }

        var lineup: [StageSetting] = []
        if let summary = model.lineupSummary {
            lineup.append(info("livetv.lineup.file", "Exported from xtream-web", summary.exported))
            lineup.append(info("livetv.lineup.counts", "Channels in the file", summary.counts))
            if !store.lineup.isEmpty {
                let us = store.lineup.filter { $0.market == .us }.count
                let india = store.lineup.filter { $0.market == .india }.count
                lineup.append(info("livetv.lineup.matched", "Matched on your provider", "\(us) US and \(india) Indian channels"))
            }
        } else {
            lineup.append(info("livetv.lineup.file", "Lineup file", "Not found"))
        }
        if store.isConfigured {
            lineup.append(action("livetv.lineup.reload", "Reload Channels", "Fetches the channel list from the provider again") {
                store.loadCatalog(force: true)
                model.readLineup()
            })
        }

        return [
            StageSettingSection(title: nil, note: nil, items: [
                StageSetting(id: "livetv.enabled", title: "Show Live TV in Flixor", subtitle: "Adds Live TV to the top bar",
                             kind: .toggle(store.featureEnabled) { store.featureEnabled = $0 }),
                StageSetting(id: "livetv.launch", title: "Open Flixor in Live TV",
                             kind: .toggle(store.openOnLaunch) { store.openOnLaunch = $0 }, enabled: store.featureEnabled),
            ]),
            StageSettingSection(
                title: "Xtream Account",
                note: model.accountMessage ?? "Kept in this Apple TV's Keychain. Flixor talks to the provider directly.",
                items: account
            ),
            StageSettingSection(
                title: "Guide Server (xtream-web)",
                note: model.guideMessage ?? "YouTube TV, India and premium schedules from your xtream-web server, with the provider guide as fallback.",
                items: guide
            ),
            StageSettingSection(
                title: "Curated Lineup",
                note: model.lineupSummary == nil ? "This build has no lineup file. Run the xtream-web lineup export on your Mac, then build the personal edition again." : nil,
                items: lineup
            ),
            StageSettingSection(title: "Save", note: model.hasUnsavedChanges ? "You have changes that are not saved yet." : nil, items: [
                action("livetv.save", "Save", model.hasUnsavedChanges ? "Saves the account and the guide server" : "Nothing to save",
                       enabled: model.draftAccount != nil && model.hasUnsavedChanges) { model.save() },
                action("livetv.phone", "Set Up from Your Phone", "Paste the address and password instead of typing them") { [weak self] in self?.openPhoneSetup?() },
            ]),
        ]
    }
}
#endif
