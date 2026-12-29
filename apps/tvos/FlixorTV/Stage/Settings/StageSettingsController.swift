//
//  StageSettingsController.swift
//  FlixorTV
//
//  Settings on the new design: the Mac's sidebar of panes on the left, the
//  pane's controls on the right. The panes themselves are declared in
//  StageSettingsPanes.swift; this file holds focus, the remote, and the flows
//  that need state (servers, libraries, Trakt sign-in, connection tests).
//

import Combine
import FlixorKit
import SwiftUI

/// One control in a pane.
struct StageSetting: Identifiable {
    enum Kind {
        case toggle(Bool, (Bool) -> Void)
        /// Opens the option sheet.
        case choice(options: [String], selected: Int?, pick: (Int) -> Void)
        case action(() -> Void)
        /// Opens the keyboard.
        case text(value: String, placeholder: String, secure: Bool, commit: (String) -> Void)
        /// Read-only.
        case info(String)
    }

    let id: String
    let title: String
    var subtitle: String?
    let kind: Kind
    var enabled = true
    /// A colour dot before the value (accent palette).
    var swatch: Color?
    /// Destructive actions (sign out, reset) read in red.
    var destructive = false
}

struct StageSettingSection {
    var title: String?
    var note: String?
    var items: [StageSetting]
}

@MainActor
final class StageSettingsController: ObservableObject, StageScreen, StageDescribing {
    struct Pane: Identifiable, Equatable {
        let id: String
        let group: String
        let title: String
        let icon: String
        var subtitle: String = ""
    }

    /// What the right-hand column draws, top to bottom.
    enum Line: Identifiable {
        case header(String)
        case note(String)
        case item(StageSetting, index: Int)

        var id: String {
            switch self {
            case .header(let title): return "h:\(title)"
            case .note(let text): return "n:\(text)"
            case .item(let item, _): return "i:\(item.id)"
            }
        }
    }

    weak var navigator: StageNavigator?
    let settings = TVProfileSettings.shared
    let appearance = AppearanceStore.shared
    let api = APIClient.shared
    let session = SessionManager.shared
    /// Starts Plex sign-in (set by the shell).
    var startLinking: (() -> Void)?
    /// Opens the Phone Setup screen (set by the shell).
    var openPhoneSetup: (() -> Void)?
    /// Opens "Who's Watching?" (set by the shell).
    var openProfiles: (() -> Void)?

    let panes: [Pane] = StageSettingsController.allPanes
    @Published private(set) var paneIndex = 0
    @Published private(set) var inPane = false
    @Published private(set) var itemIndex = 0
    @Published private(set) var lines: [Line] = []
    @Published private(set) var nudge: EdgeNudge?

    // State behind the panes that load or run something.
    @Published var libraries: [PlexLibrary] = []
    @Published var plexMessage: String?
    @Published var traktCode: TraktDeviceCodeResponse?
    @Published var traktMessage: String?
    @Published var traktUser: String?
    @Published var overseerrMessage: String?
    @Published var overseerrTesting = false
    @Published var mdblistMessage: String?
    @Published var cacheMessage: String?

    var traktPolling: Task<Void, Never>?
    private var items: [StageSetting] = []
    private var itemMemory: [String: Int] = [:]
    private var nudgeToken = 0
    private var cancellables: Set<AnyCancellable> = []
    private var hasLoaded = false

    init() {
        // Any change to a setting redraws the pane with its new values.
        Publishers.Merge3(
            settings.objectWillChange.map { _ in () },
            appearance.objectWillChange.map { _ in () },
            session.objectWillChange.map { _ in () }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in self?.refresh() }
        .store(in: &cancellables)
        // The Plex pane follows its servers (connecting, slow, offline) and reloads the libraries with them.
        FlixorCore.shared.plexPool.$servers
            .dropFirst()
            .debounce(for: .milliseconds(100), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                if self.pane.id == "plex" { self.refresh() }
                if self.pane.id == "libraries" { Task { await self.loadLibraries() } }
            }
            .store(in: &cancellables)
        // The Stremio pane follows its addon list and switches.
        Publishers.Merge(
            StageStremioSettingsModel.shared.objectWillChange.map { _ in () },
            ProfileSettings.shared.objectWillChange.map { _ in () }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in
            guard let self, self.pane.id == "stremio" else { return }
            self.refresh()
        }
        .store(in: &cancellables)
        // The AI pane follows its settings, models and Test.
        Publishers.Merge(
            AISettings.shared.objectWillChange.map { _ in () },
            StageAISettingsModel.shared.objectWillChange.map { _ in () }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in
            guard let self, self.pane.id == "ai" else { return }
            self.refresh()
        }
        .store(in: &cancellables)
        #if FLIXOR_LIVE_TV
        // The Live TV pane follows the account draft and the channel list.
        Publishers.Merge(
            LiveTVStore.shared.objectWillChange.map { _ in () },
            StageLiveTVSettingsModel.shared.objectWillChange.map { _ in () }
        )
        .receive(on: RunLoop.main)
        .sink { [weak self] in
            guard let self, self.pane.id == "livetv" else { return }
            self.refresh()
        }
        .store(in: &cancellables)
        #endif
        refresh()
    }

    /// Opens Settings on a given pane (Live TV's gear button).
    func show(pane id: String) {
        guard let index = panes.firstIndex(where: { $0.id == id }) else { return }
        itemMemory[pane.id] = itemIndex
        paneIndex = index
        itemIndex = itemMemory[id] ?? 0
        inPane = false
        refresh()
        paneAppeared()
        if !lines.isEmpty { inPane = true }
    }

    var pane: Pane { panes[paneIndex] }
    var focusedItemID: String? { inPane && items.indices.contains(itemIndex) ? items[itemIndex].id : nil }

    var focusPlace: String {
        inPane ? "settings.\(pane.id).\(itemIndex)" : "settings.sidebar.\(pane.id)"
    }

    /// Rebuilds the pane from the current values.
    func refresh() {
        var built: [Line] = []
        var flat: [StageSetting] = []
        for section in sections(for: pane.id) {
            if let title = section.title { built.append(.header(title)) }
            for item in section.items {
                built.append(.item(item, index: flat.count))
                flat.append(item)
            }
            if let note = section.note { built.append(.note(note)) }
        }
        lines = built
        items = flat
        itemIndex = min(itemIndex, max(0, flat.count - 1))
        if flat.isEmpty, inPane { inPane = false }
    }

    // MARK: StageScreen

    func activate() {
        guard !hasLoaded else { return }
        hasLoaded = true
        Task {
            await loadLibraries()
            await loadTraktUser()
        }
    }

    func deactivate() {}

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        if inPane {
            switch direction {
            case .left:
                withAnimation(StageMotion.focusSpring) { inPane = false }
            case .right:
                return edge(direction)
            case .up, .down:
                let next = itemIndex + direction.step
                guard items.indices.contains(next) else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { itemIndex = next }
            }
            return .handled
        }
        switch direction {
        case .left:
            return edge(direction)
        case .right:
            enterPane()
        case .up, .down:
            let next = paneIndex + direction.step
            guard panes.indices.contains(next) else { return edge(direction) }
            itemMemory[pane.id] = itemIndex
            withAnimation(StageMotion.focusSpring) {
                paneIndex = next
                itemIndex = itemMemory[panes[next].id] ?? 0
            }
            refresh()
            paneAppeared()
        }
        return .handled
    }

    func select() {
        guard inPane else { return enterPane() }
        guard items.indices.contains(itemIndex) else { return }
        let item = items[itemIndex]
        guard item.enabled else {
            edge(.right)
            return
        }
        switch item.kind {
        case .toggle(let isOn, let set):
            set(!isOn)
        case .choice(let options, let selected, let pick):
            navigator?.pick(title: item.title, options: options, selected: selected) { [weak self] index in
                pick(index)
                self?.refresh()
            }
        case .action(let run):
            run()
        case .text(let value, let placeholder, let secure, let commit):
            navigator?.textEntry = StageTextEntryRequest(title: item.title, text: value, placeholder: placeholder, secure: secure) { [weak self] text in
                commit(text)
                self?.refresh()
            }
        case .info:
            break
        }
        refresh()
    }

    func back() -> Bool {
        guard inPane else { return false }
        withAnimation(StageMotion.focusSpring) { inPane = false }
        return true
    }

    private func enterPane() {
        guard !items.isEmpty else {
            edge(.right)
            return
        }
        withAnimation(StageMotion.focusSpring) { inPane = true }
    }

    @discardableResult
    private func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .edge
    }

    /// A pane came into view: load what it shows.
    private func paneAppeared() {
        switch pane.id {
        case "plex": refresh()
        case "libraries": Task { await loadLibraries() }
        case "trakt": Task { await loadTraktUser() }
        case "stremio": Task { await StageStremioSettingsModel.shared.refresh() }
        case "ai": StageAISettingsModel.shared.paneAppeared()
        #if FLIXOR_LIVE_TV
        case "livetv": StageLiveTVSettingsModel.shared.paneAppeared()
        #endif
        default: break
        }
    }

    // MARK: Flows

    /// "Server Order": which server's copy wins (Preferred Copy: Server Order), or wins a tie in quality.
    func openServerOrder() {
        guard let navigator else { return }
        let pool = FlixorCore.shared.plexPool
        let editor = StageListEditorController(
            title: "Server Order",
            note: "Pick a server up and move it. When the same title is on several servers, the one higher in this list is preferred.",
            placePrefix: "servers",
            changes: pool.$servers.map { _ in () }.debounce(for: .milliseconds(30), scheduler: RunLoop.main).eraseToAnyPublisher()
        ) {
            pool.servers.map { StageListEntry(id: $0.id, title: $0.name, subtitle: $0.statusLine, icon: "server.rack") }
        }
        editor.move = { id, delta in
            var ids = pool.servers.map(\.id)
            guard let from = ids.firstIndex(of: id), ids.indices.contains(from + delta) else { return }
            ids.swapAt(from, from + delta)
            pool.setOrder(ids)
        }
        editor.resetTitle = "Reset Order"
        editor.canReset = { pool.hasCustomOrder }
        editor.reset = { pool.resetOrder() }
        editor.onClose = { [weak self] in self?.refresh() }
        navigator.push(navigator.pushed(editor, view: AnyView(StageListEditorView(controller: editor))))
    }

    func signOut() {
        Task {
            await session.logout()
            plexMessage = "Signed out"
            refresh()
        }
    }

    func loadLibraries() async {
        libraries = (try? await api.getPlexLibraries()) ?? []
        refresh()
    }

    func loadTraktUser() async {
        guard FlixorCore.shared.isTraktAuthenticated else {
            traktUser = nil
            refresh()
            return
        }
        if let profile = try? await api.traktUserProfile() {
            traktUser = profile.name ?? profile.username ?? profile.ids?.slug
        }
        refresh()
    }

    func startTraktSignIn() {
        traktMessage = "Asking Trakt for a code…"
        refresh()
        Task {
            do {
                let code = try await api.traktDeviceCode()
                traktCode = code
                traktMessage = "Go to \(code.verification_url) on your phone and enter the code. This page finishes on its own."
                refresh()
                pollTrakt(code: code.device_code, interval: code.interval ?? 5)
            } catch {
                traktMessage = "Couldn't start Trakt sign-in: \(error.localizedDescription)"
                refresh()
            }
        }
    }

    private func pollTrakt(code: String, interval: Int) {
        traktPolling?.cancel()
        traktPolling = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: UInt64(max(2, interval)) * 1_000_000_000)
                guard let self, !Task.isCancelled else { return }
                do {
                    if try await self.api.traktDeviceToken(code: code).ok {
                        self.traktCode = nil
                        self.traktMessage = "Trakt connected"
                        await self.loadTraktUser()
                        return
                    }
                } catch {
                    self.traktCode = nil
                    self.traktMessage = "Trakt sign-in failed: \(error.localizedDescription)"
                    self.refresh()
                    return
                }
            }
        }
    }

    func cancelTraktSignIn() {
        traktPolling?.cancel()
        traktCode = nil
        traktMessage = nil
        refresh()
    }

    func signOutOfTrakt() {
        Task {
            _ = try? await api.traktSignOut()
            traktUser = nil
            traktMessage = "Signed out of Trakt"
            refresh()
        }
    }

    func testOverseerr() {
        guard !overseerrTesting else { return }
        let url = settings.overseerrUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else {
            overseerrMessage = "Enter the server URL first."
            return refresh()
        }
        overseerrTesting = true
        overseerrMessage = "Testing…"
        refresh()
        Task {
            defer {
                overseerrTesting = false
                refresh()
            }
            if settings.overseerrAuthMethod == .apiKey {
                let key = settings.overseerrApiKey.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !key.isEmpty else {
                    overseerrMessage = "Enter an API key first."
                    return
                }
                let result = await TVOverseerrService.shared.validateConnection(url: url, apiKey: key)
                overseerrMessage = result.valid ? "Connected as \(result.username ?? "user")." : (result.error ?? "Connection failed.")
                return
            }
            if settings.overseerrSessionCookie.isEmpty {
                let auth = await TVOverseerrService.shared.authenticateWithPlex(url: url)
                if auth.valid {
                    if let username = auth.username { settings.overseerrPlexUsername = username }
                    settings.overseerrSessionCookie = UserDefaults.standard.overseerrSessionCookie
                    overseerrMessage = "Connected as \(auth.username ?? "Plex user")."
                } else {
                    overseerrMessage = auth.error ?? "Sign-in failed."
                }
            } else {
                let result = await TVOverseerrService.shared.validatePlexSession(url: url)
                if result.valid {
                    if let username = result.username { settings.overseerrPlexUsername = username }
                    overseerrMessage = "Connected as \(result.username ?? "Plex user")."
                } else {
                    overseerrMessage = result.error ?? "The saved session no longer works. Sign out and connect again."
                }
            }
        }
    }

    func clearImageCache() {
        ImageCache.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        cacheMessage = "Image cache cleared"
        refresh()
    }
}

/// A request for the system keyboard.
struct StageTextEntryRequest: Identifiable {
    let id = UUID()
    let title: String
    let text: String
    let placeholder: String
    let secure: Bool
    let commit: (String) -> Void
}
