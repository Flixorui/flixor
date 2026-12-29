//
//  StageShell.swift
//  FlixorTV
//
//  The root of the new UI: the floating top bar, the tab under it, screens
//  pushed on top (Details and beyond), and the routing of every remote press
//  to whichever of them has focus.
//

import Combine
import FlixorKit
import SwiftUI

/// Opens screens from anywhere in the new UI.
@MainActor
final class StageNavigator: ObservableObject {

    /// A screen pushed over the tabs, with the view that draws it.
    struct Pushed: Identifiable {
        let id = UUID()
        let screen: any StageScreen
        let view: AnyView
        /// Keeps the navigator republishing while the screen changes.
        var observation: AnyCancellable?
    }

    /// Wraps a screen so its changes reach whoever observes the navigator (the
    /// shell reads the focus description from it).
    func pushed<Screen: StageScreen & ObservableObject>(_ screen: Screen, view: AnyView) -> Pushed {
        let observation = screen.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.objectWillChange.send() }
        }
        return Pushed(screen: screen, view: view, observation: AnyCancellable(observation))
    }

    @Published private(set) var stack: [Pushed] = []
    /// A sheet over everything (option pickers).
    @Published private(set) var overlay: Pushed?
    @Published var legacyDetails: MediaItem?
    @Published var trailer: TVTrailer?
    /// A setting asking for the keyboard.
    @Published var textEntry: StageTextEntryRequest?
    @Published private(set) var toast: String?

    private var toastTask: Task<Void, Never>?
    /// Picture in Picture: owns the player session while the video plays in the corner (Stage/Player/StagePlayerPiP.swift).
    private(set) lazy var pip = StagePiPCoordinator(navigator: self)

    /// Something is covering the tabs, so they should stop trailers and timers.
    var isCovered: Bool {
        !stack.isEmpty || legacyDetails != nil || trailer != nil || textEntry != nil
    }

    /// A full-screen cover (trailer, keyboard) is over everything,
    /// pushed screens included.
    var hasCover: Bool {
        legacyDetails != nil || trailer != nil || textEntry != nil
    }

    /// Builds the new Details screen for an item (set by the shell).
    var makeDetails: ((MediaItem) -> Pushed)?

    func openDetails(_ item: MediaItem) {
        if let makeDetails {
            push(makeDetails(item))
        } else {
            legacyDetails = item
        }
    }

    /// Opens a person's page (cast and crew on Details).
    func openPerson(id: String, name: String, image: URL?) {
        let controller = StagePersonController(id: id, name: name, image: image)
        controller.navigator = self
        push(pushed(controller, view: AnyView(StagePersonView(controller: controller))))
    }

    /// Plays in the Stage player (Stage/Player/StagePlayerController.swift).
    func play(_ item: MediaItem) { openPlayer(item) }
    func playTrailer(_ trailer: TVTrailer) { self.trailer = trailer }

    func push(_ pushed: Pushed) {
        pip.willPush(pushed.screen)
        stack.last?.screen.deactivate()
        withAnimation(StageMotion.settle) { stack.append(pushed) }
        pushed.screen.activate()
    }

    func pop() {
        guard let top = stack.last else { return }
        top.screen.deactivate()
        withAnimation(StageMotion.settle) { _ = stack.removeLast() }
        stack.last?.screen.activate()
    }

    func present(_ pushed: Pushed) {
        withAnimation(StageMotion.settle) { overlay = pushed }
    }

    func dismissOverlay() {
        withAnimation(StageMotion.settle) { overlay = nil }
    }

    /// Shows a list of options and reports the one chosen.
    /// `details`: a second, smaller line under each option (same count as `options`), when given.
    func pick(title: String, options: [String], details: [String] = [], selected: Int?, onPick: @escaping (Int) -> Void) {
        let sheet = StageOptionSheetController(title: title, options: options, details: details, selected: selected) { [weak self] index in
            self?.dismissOverlay()
            if let index { onPick(index) }
        }
        present(pushed(sheet, view: AnyView(StageOptionSheetView(controller: sheet))))
    }

    func showToast(_ message: String) {
        toastTask?.cancel()
        withAnimation(StageMotion.settle) { toast = message }
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_800_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.25)) { self?.toast = nil }
        }
    }
}

@MainActor
final class StageShell: ObservableObject {
    /// Entries in the top bar, left to right.
    enum BarItem: Int, CaseIterable, Identifiable {
        case search, home, library, myList, newPopular, liveTV, ask, settings, profile

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .search: return "Search"
            case .home: return "Home"
            case .library: return "Library"
            case .myList: return "My List"
            case .newPopular: return "New & Popular"
            case .liveTV: return "Live TV"
            case .ask: return "Ask Flixor"
            case .settings: return "Settings"
            case .profile: return "Profiles"
            }
        }

        var systemImage: String {
            switch self {
            case .search: return "magnifyingglass"
            case .home: return "house"
            case .library: return "rectangle.stack"
            case .myList: return "bookmark"
            case .newPopular: return "flame"
            case .liveTV: return "tv"
            case .ask: return "sparkles"
            case .settings: return "gearshape"
            case .profile: return "person.crop.circle"
            }
        }

        /// Tabs sit in the glass capsule; the rest are round buttons at the right.
        var isTab: Bool { self != .settings && self != .profile && self != .ask }
        /// Search shows its icon only, as on the Mac.
        var showsTitle: Bool { self != .search }
    }

    @Published private(set) var items: [BarItem] = BarItem.allCases
    @Published private(set) var selected: BarItem = .home
    @Published private(set) var barFocused = false
    @Published private(set) var barIndex = 1
    @Published private(set) var nudge: EdgeNudge?

    let navigator = StageNavigator()
    let home: StageHomeController
    let library: StageLibraryController
    let myList: StageMyListController
    let search: StageSearchController
    let newPopular: StageHomeController
    private let newPopularModel = StageNewPopularModel()
    let settings = StageSettingsController()

    private var nudgeToken = 0
    private var dwellTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var barOptions = (showsNewPopular: true, showsProfiles: false)

    #if FLIXOR_LIVE_TV
    /// Live TV keeps its filters and focus between visits.
    private(set) lazy var liveTV: StageLiveTVController = {
        let controller = StageLiveTVController()
        controller.navigator = navigator
        controller.openSettings = { [weak self] in self?.openSettings(pane: "livetv") }
        controller.openPhoneSetup = { [weak self] in self?.openPhoneSetup() }
        return controller
    }()
    #endif

    init(homeViewModel: TVHomeViewModel, libraryViewModel: TVLibraryViewModel, myListViewModel: TVMyListViewModel, searchViewModel: TVSearchViewModel) {
        StageDebugHosts.install()
        #if DEBUG
        StageDebugImport.run()
        #endif
        #if FLIXOR_LIVE_TV
        StageLiveTVBootstrap.installBundledLineup()
        #endif
        search = StageSearchController(viewModel: searchViewModel)
        newPopular = StageHomeController.newPopular(homeViewModel: homeViewModel, model: newPopularModel)
        home = StageHomeController(viewModel: homeViewModel)
        library = StageLibraryController(viewModel: libraryViewModel)
        myList = StageMyListController(viewModel: myListViewModel)
        home.navigator = navigator
        library.navigator = navigator
        myList.navigator = navigator
        search.navigator = navigator
        newPopular.navigator = navigator
        settings.navigator = navigator
        settings.openProfiles = { [weak self] in self?.openProfiles() }
        settings.openPhoneSetup = { [weak self] in self?.openPhoneSetup() }
        StageArtworkLookup.identity = { [weak homeViewModel] item in
            try? await homeViewModel?.resolveTMDBIdentityForPreview(for: item)
        }
        navigator.makeDetails = { [weak self, weak homeViewModel] item in
            let controller = StageDetailsController(item: item, homeViewModel: homeViewModel, metadata: self?.home.metadata ?? StageMetadataStore())
            controller.navigator = self?.navigator
            let view = AnyView(StageDetailsView(controller: controller))
            return self?.navigator.pushed(controller, view: view) ?? .init(screen: controller, view: view)
        }
        // Republish so views observing the shell follow the screens under it.
        home.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        library.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        library.board.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        myList.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        search.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        newPopular.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        navigator.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        home.trailer.$phase.removeDuplicates().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        newPopular.trailer.$phase.removeDuplicates().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        #if FLIXOR_LIVE_TV
        // Settings > Live TV > "Show Live TV in Flixor" adds or removes the tab.
        LiveTVStore.shared.$featureEnabled.removeDuplicates().dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.configureBar(showsNewPopular: self.barOptions.showsNewPopular, showsProfiles: self.barOptions.showsProfiles)
            }
            .store(in: &cancellables)
        #endif
        // Ask Flixor's button follows Settings > AI (Stage/AI/StageAskFlixor.swift).
        installAskFlixor()
        AISettings.shared.objectWillChange.debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.configureBar(showsNewPopular: self.barOptions.showsNewPopular, showsProfiles: self.barOptions.showsProfiles)
            }
            .store(in: &cancellables)
    }

    /// Live TV is in the personal build only, and can be switched off in Settings.
    private var showsLiveTV: Bool {
        #if FLIXOR_LIVE_TV
        return LiveTVStore.shared.featureEnabled
        #else
        return false
        #endif
    }

    func tab(_ item: BarItem) -> (any StageTab)? {
        switch item {
        case .home: return home
        case .library: return library
        case .myList: return myList
        case .search: return search
        case .newPopular: return newPopular
        default: return nil
        }
    }

    var currentTab: any StageTab { tab(selected) ?? home }

    var focusedBarItem: BarItem? { barFocused ? items[barIndex] : nil }

    /// The bar slides away once focus is deep in a tab, or a screen is pushed on top.
    var barHidden: Bool { !navigator.stack.isEmpty || (!barFocused && currentTab.hidesBar) }

    /// The Menu button is ours while there is somewhere to go back to; at the
    /// very top it is left to the system, which closes the app.
    var canGoBack: Bool { navigator.overlay != nil || !navigator.stack.isEmpty || !barFocused || selected != .home }

    /// Where focus is, as text. The UI tests read it from the root surface to
    /// assert focus paths, since the new UI keeps focus itself rather than in
    /// the system focus engine.
    var focusDescription: String {
        let place: String
        if let overlay = navigator.overlay {
            // Sheets that know their focus say so (Details' reorder and reader sheets).
            place = (overlay.screen as? StageDescribing)?.focusPlace ?? "sheet"
        } else if let top = navigator.stack.last {
            place = (top.screen as? StageDescribing)?.focusPlace ?? "pushed"
        } else if barFocused {
            place = "bar.\(items[barIndex])"
        } else {
            place = currentTab.focusPlace
        }
        let description = "\(place) rows=\(home.rows.count) trailer=\(trailerPhase) tab=\(selected) \(navigator.pip.readout)"
        #if DEBUG
        // `-stageSpeak`: the VoiceOver wording, for checking it without VoiceOver.
        if ProcessInfo.processInfo.arguments.contains("-stageSpeak") { return description + " say=\(spokenFocus ?? "-")" }
        #endif
        return description
    }

    /// The background trailer of whatever is in front: Details, or the tab's stage.
    private var trailerPhase: StageTrailerPlayer.Phase {
        if let details = navigator.stack.last?.screen as? StageDetailsController { return details.trailer.phase }
        if !navigator.stack.isEmpty { return .idle }
        return (currentTab as? StageHomeController)?.trailer.phase ?? .idle
    }

    /// New & Popular can be turned off; the profile button shows when the Plex
    /// Home has more than one profile.
    func configureBar(showsNewPopular: Bool, showsProfiles: Bool) {
        barOptions = (showsNewPopular, showsProfiles)
        let liveTVShown = showsLiveTV
        let wanted = BarItem.allCases.filter { item in
            if item == .liveTV { return liveTVShown }
            if item == .newPopular { return showsNewPopular }
            if item == .profile { return showsProfiles }
            if item == .ask { return StageAskController.showsButton }
            if !StageAppMode.showsBarItem(item) { return false }
            return true
        }
        guard wanted != items else { return }
        let focused = items[barIndex]
        items = wanted
        barIndex = wanted.firstIndex(of: focused) ?? wanted.firstIndex(of: selected) ?? wanted.firstIndex(of: .home) ?? 0
    }

    // MARK: Remote

    /// The screen that gets the remote when it is not the bar's.
    private var activeScreen: (any StageScreen)? {
        if let overlay = navigator.overlay { return overlay.screen }
        if let top = navigator.stack.last { return top.screen }
        return barFocused ? nil : currentTab
    }

    func move(_ direction: RemoteDirection) {
        let before = focusPlaceOnly
        defer { focusMoved(from: before) }
        guard let screen = activeScreen else { return moveInBar(direction) }
        if screen.move(direction) == .exitUp, navigator.overlay == nil, navigator.stack.isEmpty {
            focusBar()
        }
    }

    /// Where focus is, without the counters the tests add.
    private var focusPlaceOnly: String {
        String(focusDescription.prefix { $0 != " " })
    }

    /// In words, for VoiceOver: the bar's entry, or what the screen in front says.
    private var spokenFocus: String? {
        if navigator.overlay == nil, navigator.stack.isEmpty, barFocused {
            let item = items[barIndex]
            return item == selected ? "\(item.title), selected" : item.title
        }
        return (activeScreen as? StageSpeaking)?.spokenFocus
    }

    /// The tick and the announcement the system focus engine would have made.
    private func focusMoved(from before: String) {
        guard focusPlaceOnly != before else { return }
        StageFeedback.shared.play(.move)
        StageFeedback.shared.announce(spokenFocus)
    }

    /// A screen opened, closed or changed under the same focus place: say where focus is now.
    private func announceFocusSoon() {
        StageFeedback.shared.forgetLastAnnouncement()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45) { [weak self] in
            StageFeedback.shared.announce(self?.spokenFocus)
        }
    }

    func select() {
        StageFeedback.shared.play(.select)
        defer { announceFocusSoon() }
        if let screen = activeScreen { return screen.select() }
        let item = items[barIndex]
        if tab(item) != nil {
            select(tab: item)
            leaveBar()
        } else if item == .settings {
            navigator.push(navigator.pushed(settings, view: AnyView(StageSettingsView(controller: settings))))
        } else if item == .profile {
            openProfiles()
        } else if item == .ask {
            StageAskController.shared.open(on: navigator)
        } else if item == .liveTV {
            openLiveTV()
        }
    }

    /// Live TV is its own mode over the tabs, as on the Mac: Select on its tab
    /// opens it, and its Flixor button (or Back) returns here.
    func openLiveTV() {
        #if FLIXOR_LIVE_TV
        guard LiveTVStore.shared.featureEnabled, !navigator.stack.contains(where: { $0.screen === liveTV }) else { return }
        liveTV.open()
        navigator.push(navigator.pushed(liveTV, view: AnyView(StageLiveTVView(controller: liveTV))))
        #endif
    }

    /// Settings > Live TV > "Open Flixor in Live TV".
    func openLiveTVOnLaunchIfWanted() {
        #if FLIXOR_LIVE_TV
        if LiveTVStore.shared.featureEnabled, LiveTVStore.shared.openOnLaunch { openLiveTV() }
        #endif
    }

    /// Settings, opened on one pane.
    func openSettings(pane: String) {
        settings.show(pane: pane)
        guard !navigator.stack.contains(where: { $0.screen === settings }) else { return }
        navigator.push(navigator.pushed(settings, view: AnyView(StageSettingsView(controller: settings))))
    }

    func back() {
        StageFeedback.shared.play(.back)
        defer { announceFocusSoon() }
        if navigator.overlay != nil {
            if navigator.overlay?.screen.back() != true { navigator.dismissOverlay() }
            return
        }
        if let top = navigator.stack.last {
            if !top.screen.back() { navigator.pop() }
            return
        }
        if barFocused {
            // From any other tab, Back on the bar returns to Home before the
            // next press leaves the app.
            if selected != .home {
                select(tab: .home)
                withAnimation(StageMotion.focusSpring) { barIndex = items.firstIndex(of: .home) ?? 0 }
            }
            return
        }
        if currentTab.back() { return }
        focusBar()
    }

    func playPause() {
        activeScreen?.playPause()
    }

    private func moveInBar(_ direction: RemoteDirection) {
        switch direction {
        case .left, .right:
            let next = barIndex + direction.step
            guard items.indices.contains(next) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { barIndex = next }
            scheduleDwell()
        case .down:
            // Leaving the bar on a tab that is not showing yet shows it first.
            let item = items[barIndex]
            if tab(item) != nil, item != selected { select(tab: item) }
            leaveBar()
        case .up:
            edge(direction)
        }
    }

    /// Resting on a tab switches to it, as the system tab bar does.
    private func scheduleDwell() {
        dwellTask?.cancel()
        let item = items[barIndex]
        guard tab(item) != nil, item != selected else { return }
        dwellTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(StageMotion.tabDwell * 1_000_000_000))
            guard let self, !Task.isCancelled, self.barFocused, self.items[self.barIndex] == item else { return }
            self.select(tab: item)
        }
    }

    private func select(tab item: BarItem) {
        guard item != selected, let next = tab(item) else { return }
        currentTab.deactivate()
        withAnimation(.easeInOut(duration: 0.3)) { selected = item }
        next.activate()
        next.setHasFocus(!barFocused)
    }

    private func focusBar() {
        dwellTask?.cancel()
        withAnimation(StageMotion.settle) {
            barFocused = true
            barIndex = items.firstIndex(of: selected) ?? 0
        }
        currentTab.setHasFocus(false)
    }

    private func leaveBar() {
        dwellTask?.cancel()
        withAnimation(StageMotion.settle) { barFocused = false }
        currentTab.setHasFocus(true)
    }

    /// Something went over the tabs or came off: trailers stop while covered.
    func coverChanged(isCovered: Bool) {
        if isCovered {
            currentTab.deactivate()
        } else {
            currentTab.activate()
            currentTab.setHasFocus(!barFocused)
        }
    }

    /// The QR code to the form this Apple TV serves for entering keys.
    func openPhoneSetup() {
        let controller = StagePhoneSetupController()
        controller.navigator = navigator
        controller.onSaved = { [weak self] in self?.settings.refresh() }
        navigator.push(navigator.pushed(controller, view: AnyView(StagePhoneSetupView(controller: controller))))
    }

    /// "Who's Watching?". Switching reloads everything that belongs to a profile.
    func openProfiles() {
        let controller = StageProfilesController()
        controller.navigator = navigator
        controller.onSwitched = { [weak self] in
            guard let self else { return }
            // Every per-profile store (rows, cards, Library, appearance, AI,
            // MyBluray, Stremio) re-reads on this publisher, as on the Mac.
            ProfileSettings.shared.reload()
            await self.home.viewModel.load()
            await self.library.viewModel.retry()
            await self.myList.viewModel.reload()
            self.settings.refresh()
        }
        navigator.push(navigator.pushed(controller, view: AnyView(StageProfilesView(controller: controller))))
    }

    /// A full-screen cover went up or came down: the pushed screen under it
    /// stops and resumes its own trailer.
    func coverChanged(hasCover: Bool) {
        guard let top = navigator.stack.last else { return }
        if hasCover { top.screen.deactivate() } else { top.screen.activate() }
    }

    private func edge(_ direction: RemoteDirection) {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
    }
}

/// A pushed screen that can say where its focus is, for the UI tests.
@MainActor
protocol StageDescribing {
    var focusPlace: String { get }
}

// MARK: - Option sheet

/// A list of choices over the current screen (sort, genre, settings pickers).
@MainActor
final class StageOptionSheetController: ObservableObject, StageScreen {
    let title: String
    let options: [String]
    /// A second line per option; empty when the options have none.
    let details: [String]
    let selected: Int?
    @Published private(set) var index: Int
    @Published private(set) var nudge: EdgeNudge?
    private let onDone: (Int?) -> Void
    private var nudgeToken = 0

    init(title: String, options: [String], details: [String] = [], selected: Int?, onDone: @escaping (Int?) -> Void) {
        self.title = title
        self.options = options
        self.details = details.count == options.count ? details : []
        self.selected = selected
        self.index = selected ?? 0
        self.onDone = onDone
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        guard !direction.isHorizontal else { return .handled }
        let next = index + direction.step
        guard options.indices.contains(next) else {
            nudgeToken += 1
            nudge = EdgeNudge(direction: direction, token: nudgeToken)
            return .edge
        }
        withAnimation(StageMotion.focusSpring) { index = next }
        return .handled
    }

    func select() { onDone(index) }

    func back() -> Bool {
        onDone(nil)
        return true
    }
}

struct StageOptionSheetView: View {
    @ObservedObject var controller: StageOptionSheetController
    @Environment(\.flixorTheme) private var theme

    private var rowHeight: CGFloat { controller.details.isEmpty ? 78 : 104 }
    private var visibleRows: Int { controller.details.isEmpty ? 9 : 7 }

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.5)

            VStack(alignment: .leading, spacing: 0) {
                Text(controller.title)
                    .font(.stage(22, .semibold))
                    .tracking(1)
                    .textCase(.uppercase)
                    .foregroundStyle(theme.textTertiary)
                    .padding(.bottom, 22)

                // The list scrolls so the focused option stays in view.
                let first = max(0, min(controller.index - visibleRows / 2, controller.options.count - visibleRows))
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(controller.options.enumerated()), id: \.offset) { index, option in
                        row(option, index: index)
                    }
                }
                .offset(y: -CGFloat(max(0, first)) * (rowHeight + 6))
                .animation(StageMotion.rowTravel, value: first)
                .frame(height: CGFloat(visibleRows) * (rowHeight + 6), alignment: .top)
                // Room for the focused row's growth and nudge; rows scrolled
                // past an edge fade out in that room.
                .stageClip(x: 28, y: 14, fade: [first > 0 ? .top : [], first + visibleRows < controller.options.count ? .bottom : []])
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

    private func row(_ option: String, index: Int) -> some View {
        let focused = controller.index == index
        let chosen = controller.selected == index
        return HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text(option).font(.stage(26, focused || chosen ? .semibold : .medium)).lineLimit(1)
                if controller.details.indices.contains(index), !controller.details[index].isEmpty {
                    Text(controller.details[index]).font(.stage(21, .medium)).lineLimit(1)
                        .opacity(focused ? 0.62 : 0.72)
                }
            }
            Spacer()
            if chosen {
                Image(systemName: "checkmark").font(.stage(24, .bold)).foregroundStyle(focused ? theme.accent : theme.accentBright)
            }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (chosen ? theme.textPrimary : theme.textSecondary))
        .padding(.horizontal, 24)
        .frame(width: 588, height: rowHeight)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(focused ? Color.white : Color.clear))
        .scaleEffect(focused ? 1.03 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }
}
