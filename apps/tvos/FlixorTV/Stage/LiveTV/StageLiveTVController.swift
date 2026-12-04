//
//  StageLiveTVController.swift
//  FlixorTV
//
//  Personal build only (FLIXOR_LIVE_TV). Live TV as on the Mac: its own mode
//  with a top bar (back to Flixor, Channels or Guide, search, settings), a
//  sidebar (market, Favorites, Recent, genres), the channel grid or the guide,
//  and the live player on top. This file holds focus and the remote; the
//  channels, filters, favorites and guide all live in the Mac's LiveTVStore.
//

#if FLIXOR_LIVE_TV
import Combine
import SwiftUI

@MainActor
final class StageLiveTVController: ObservableObject, StageScreen, StageDescribing {
    enum Zone: Equatable { case top, side, main }

    enum TopItem: Int, CaseIterable {
        case flixor, channels, guide, search, settings
    }

    enum SideItem: Equatable {
        case market, favorites, recent, languages, genre(String)
    }

    /// What the area right of the sidebar shows (LiveTVRootView.content on the Mac).
    enum Content: Equatable {
        case loading
        case message(Message)
        case channels
        case guide
    }

    struct Message: Equatable {
        enum Kind: Equatable { case setup, rulesMissing, failed }
        let kind: Kind
        let icon: String
        let title: String
        let text: String
        let primary: String
        let secondary: String
    }

    enum Sheet: Equatable {
        case details(LiveChannel)
        case order(index: Int, grabbed: Bool)
    }

    static let columns = 4
    static let guideWindowMinutes: Double = 180
    /// Rows of the guide that fit under its header.
    static let guideVisibleRows = 7

    weak var navigator: StageNavigator?
    /// Opens Settings on the Live TV pane (set by the shell).
    var openSettings: (() -> Void)?
    /// Opens the Phone Setup screen (set by the shell).
    var openPhoneSetup: (() -> Void)?

    let store = LiveTVStore.shared
    let player = StageLiveTVPlayerModel()
    let playerControls: StageLiveTVPlayerControls

    @Published private(set) var zone: Zone = .main
    @Published private(set) var topItem: TopItem = .channels
    @Published private(set) var sideIndex = 0
    @Published private(set) var languageIndex = 0
    /// 0 is the header (sort, or the guide's time controls); content starts at 1.
    @Published private(set) var mainRow = 1
    @Published private(set) var headerIndex = 0
    @Published private(set) var column = 0
    @Published private(set) var messageIndex = 0
    @Published private(set) var guideOffsetHours = 0
    /// The moment the guide's focus sits on, so moving between rows stays in time.
    @Published private(set) var guideAnchor = Date()
    @Published private(set) var channels: [LiveChannel] = []
    @Published private(set) var sheet: Sheet?
    @Published private(set) var nudge: EdgeNudge?

    private var nudgeToken = 0
    private var sideDwell: Task<Void, Never>?
    /// What the list showed when focus entered the sidebar. The market switch
    /// is not a filter, so reaching it puts this back.
    private var sideOrigin: (section: LiveTVSection, genre: String)?
    private var guideIds = Set<String>()
    private var cancellables: Set<AnyCancellable> = []

    init() {
        playerControls = StageLiveTVPlayerControls(player: player)
        playerControls.onTune = { [weak self] channel in self?.tune(channel) }
        playerControls.onClose = { [weak self] in self?.closePlayer() }
        playerControls.onNeedsGuide = { [weak self] ids in self?.store.requestGuide(for: ids) }
        // The store publishes before it changes: read it on the next turn.
        store.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sync() }
            .store(in: &cancellables)
        playerControls.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        player.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        sync()
    }

    // MARK: Derived state

    var content: Content {
        if store.lineup.isEmpty {
            switch store.loadState {
            case .failed(let text):
                if !store.isConfigured {
                    return .message(Message(
                        kind: .setup, icon: "antenna.radiowaves.left.and.right", title: "Set up Live TV",
                        text: "Add your Xtream account to watch your US and Indian lineup here. Typing it is easiest from your phone.",
                        primary: "Set Up from Phone", secondary: "Settings"))
                }
                if store.rulesMissing {
                    return .message(Message(
                        kind: .rulesMissing, icon: "list.bullet.rectangle", title: "Curated lineup not found",
                        text: "This build has no lineup file. Run the xtream-web lineup export on your Mac, then build the personal edition again.",
                        primary: "Try again", secondary: "Settings"))
                }
                return .message(Message(
                    kind: .failed, icon: "antenna.radiowaves.left.and.right.slash", title: "Channels didn't load",
                    text: text, primary: "Try again", secondary: "Settings"))
            case .loaded:
                return .message(Message(
                    kind: .failed, icon: "antenna.radiowaves.left.and.right.slash", title: "No channels matched",
                    text: "Your provider's channel list has none of the channels in the curated lineup.",
                    primary: "Try again", secondary: "Settings"))
            case .idle, .loading:
                return .loading
            }
        }
        return store.screen == .guide ? .guide : .channels
    }

    var sideItems: [SideItem] {
        var items: [SideItem] = [.market, .favorites, .recent]
        if store.market == .india { items.append(.languages) }
        items += genres.map(SideItem.genre)
        return items
    }

    var genres: [String] { store.market == .us ? LiveTVStore.usGenres : LiveTVStore.indiaGenres }

    var isPlaying: Bool { store.playing != nil }

    /// Start of the guide's three-hour window: the current half hour, stepped by the hour.
    var guideOrigin: Date {
        let half = floor(store.now.timeIntervalSince1970 / 1800) * 1800
        return Date(timeIntervalSince1970: half + Double(guideOffsetHours) * 3600)
    }

    func guidePrograms(for channel: LiveChannel) -> [LiveProgram] {
        let start = guideOrigin
        let end = start.addingTimeInterval(Self.guideWindowMinutes * 60)
        return (store.guideEntry(for: channel)?.programs ?? []).filter { $0.end > start && $0.start < end }
    }

    /// The program cell under focus in a guide row: the one airing at the anchor.
    func guideColumn(in programs: [LiveProgram]) -> Int {
        guard !programs.isEmpty else { return 0 }
        if let index = programs.firstIndex(where: { $0.start <= guideAnchor && $0.end > guideAnchor }) { return index }
        // Nothing covers the anchor (a gap in the schedule): the nearest cell.
        return programs.enumerated().min { lhs, rhs in
            abs(lhs.element.start.timeIntervalSince(guideAnchor)) < abs(rhs.element.start.timeIntervalSince(guideAnchor))
        }?.offset ?? 0
    }

    var gridLines: Int { (channels.count + Self.columns - 1) / Self.columns }
    var focusedLine: Int { max(0, mainRow - 1) }

    func itemsInLine(_ line: Int) -> Int {
        max(0, min(Self.columns, channels.count - line * Self.columns))
    }

    /// The channel under focus in the grid or the guide.
    var focusedChannel: LiveChannel? {
        guard zone == .main, mainRow >= 1 else { return nil }
        switch content {
        case .channels:
            let index = focusedLine * Self.columns + column
            return channels.indices.contains(index) ? channels[index] : nil
        case .guide:
            return channels.indices.contains(mainRow - 1) ? channels[mainRow - 1] : nil
        default:
            return nil
        }
    }

    /// The guide's focused program, when its row has a schedule.
    var focusedProgram: (channel: LiveChannel, program: LiveProgram)? {
        guard content == .guide, let channel = focusedChannel else { return nil }
        let programs = guidePrograms(for: channel)
        guard !programs.isEmpty else { return nil }
        return (channel, programs[guideColumn(in: programs)])
    }

    /// First guide row drawn at the top. The focused row rests second from the
    /// top, so the details card at the bottom right never sits on it.
    var guideFirstRow: Int { max(0, (mainRow - 1) - 1) }

    var title: String {
        switch store.section {
        case .favorites: return "Favorites"
        case .recent: return "Recent"
        case .channels:
            if store.genre == "All" { return store.market == .us ? "All channels" : "Indian channels" }
            return LiveTVStore.genreLabel(store.genre, market: store.market)
        }
    }

    var subtitle: String {
        let count = channels.count
        var parts = ["\(count) channel\(count == 1 ? "" : "s")"]
        if store.section != .channels || store.genre != "All" { parts.insert(store.market.title, at: 0) }
        if store.market == .india, store.language != "All" { parts.append(store.language) }
        if !store.query.isEmpty { parts.append("matching “\(store.query)”") }
        return parts.joined(separator: " · ")
    }

    var emptyText: String {
        if !store.query.isEmpty { return "No channels match “\(store.query)”." }
        switch store.section {
        case .favorites: return "No favorites yet. Press Play/Pause on a channel and choose Add to Favorites."
        case .recent: return "Channels you watch show up here."
        case .channels: return "No channels in this category."
        }
    }

    var focusPlace: String {
        let place: String
        if isPlaying {
            place = "livetv.player.\(playerControls.focusPlace)"
        } else if let sheet {
            switch sheet {
            case .details: place = "livetv.details"
            case .order(let index, let grabbed): place = "livetv.order.\(index)\(grabbed ? ".grabbed" : "")"
            }
        } else {
            switch zone {
            case .top: place = "livetv.top.\(topItem)"
            case .side: place = "livetv.side.\(sideIndex)"
            case .main:
                switch content {
                case .loading: place = "livetv.loading"
                case .message: place = "livetv.message.\(messageIndex)"
                case .channels: place = mainRow == 0 ? "livetv.header.\(headerIndex)" : "livetv.grid.\(focusedLine).\(column)"
                case .guide:
                    if mainRow == 0 {
                        place = "livetv.header.\(headerIndex)"
                    } else {
                        let programs = focusedChannel.map(guidePrograms(for:)) ?? []
                        place = "livetv.guide.\(mainRow - 1).\(guideColumn(in: programs))"
                    }
                }
            }
        }
        return "\(place) live=\(channels.count)"
    }

    // MARK: Opening and closing

    /// Enters Live TV (the shell pushes the screen right after).
    func open() {
        store.enter()
        // An unconfigured account surfaces as a message rather than a spinner.
        if store.lineup.isEmpty, store.loadState == .idle { store.loadCatalog() }
        zone = .main
        topItem = .channels
        resetMainFocus()
        sync()
    }

    func close() {
        closePlayer()
        sheet = nil
        releaseGuideWindow()
        store.exit()
        navigator?.pop()
    }

    func activate() {
        // Live TV was switched off in Settings while it was open underneath.
        guard store.featureEnabled else {
            DispatchQueue.main.async { [weak self] in self?.close() }
            return
        }
        if !store.isActive { store.enter() }
        // Back from Settings or the keyboard: pick up an account that was just saved.
        if store.isActive, store.lineup.isEmpty, store.isConfigured, store.loadState != .loading {
            store.loadCatalog()
        }
        sync()
    }

    func deactivate() {}

    // MARK: Store sync

    /// Follows the store: the filtered list, and focus that still points at something.
    private func sync() {
        // Assigning republishes, so the views follow the guide and the clock too.
        channels = store.filteredChannels
        clampFocus()
        updateGuideWindow()
    }

    private func clampFocus() {
        let sides = sideItems
        if sideIndex >= sides.count { sideIndex = sides.count - 1 }
        switch content {
        case .loading, .message:
            messageIndex = min(messageIndex, 1)
        case .channels:
            let lines = gridLines
            if lines == 0 {
                mainRow = 0
            } else {
                if mainRow > lines { mainRow = lines }
                if mainRow >= 1 { column = min(column, max(0, itemsInLine(mainRow - 1) - 1)) }
            }
            headerIndex = 0
        case .guide:
            if channels.isEmpty { mainRow = 0 } else if mainRow > channels.count { mainRow = channels.count }
            headerIndex = min(headerIndex, 2)
        }
        if case .order(let index, let grabbed) = sheet {
            let count = store.lineup.count
            if count == 0 { sheet = nil } else if index >= count { sheet = .order(index: count - 1, grabbed: grabbed) }
        }
    }

    /// Asks the store for the guide of what is on screen, and lets go of the rest.
    private func updateGuideWindow() {
        var wanted = Set<String>()
        if store.isActive, !isPlaying {
            switch content {
            case .channels:
                let first = max(0, focusedLine - 1) * Self.columns
                let last = min(channels.count, (focusedLine + 3) * Self.columns)
                if first < last { wanted = Set(channels[first..<last].map(\.id)) }
            case .guide:
                let first = guideFirstRow
                let last = min(channels.count, first + Self.guideVisibleRows + 2)
                if first < last { wanted = Set(channels[first..<last].map(\.id)) }
            default:
                break
            }
        }
        guard wanted != guideIds else { return }
        for id in guideIds.subtracting(wanted) { store.noteGuideHidden(id) }
        for id in wanted.subtracting(guideIds) { store.noteGuideVisible(id) }
        guideIds = wanted
    }

    private func releaseGuideWindow() {
        for id in guideIds { store.noteGuideHidden(id) }
        guideIds = []
    }

    // MARK: Remote

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        if isPlaying { return playerControls.move(direction) }
        if let sheet { return moveInSheet(sheet, direction) }
        let outcome: MoveOutcome
        switch zone {
        case .top: outcome = moveInTop(direction)
        case .side: outcome = moveInSide(direction)
        case .main: outcome = moveInMain(direction)
        }
        updateGuideWindow()
        // Never hand focus to the app's top bar: Live TV is its own mode.
        return outcome == .exitUp ? .handled : outcome
    }

    private func moveInTop(_ direction: RemoteDirection) -> MoveOutcome {
        switch direction {
        case .left, .right:
            guard let next = TopItem(rawValue: topItem.rawValue + direction.step) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { topItem = next }
        case .down:
            withAnimation(StageMotion.focusSpring) {
                if topItem == .flixor {
                    sideOrigin = (store.section, store.genre)
                    zone = .side
                    sideIndex = 0
                } else {
                    zone = .main
                }
            }
        case .up:
            return edge(direction)
        }
        return .handled
    }

    private func moveInSide(_ direction: RemoteDirection) -> MoveOutcome {
        let items = sideItems
        let item = items[min(sideIndex, items.count - 1)]
        switch direction {
        case .up, .down:
            let next = sideIndex + direction.step
            if next < 0 {
                sideDwell?.cancel()
                withAnimation(StageMotion.focusSpring) { zone = .top; topItem = .flixor }
                return .handled
            }
            guard items.indices.contains(next) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { sideIndex = next }
            if items[next] == .market {
                restoreSideOrigin()
            } else {
                scheduleApply(items[next], at: next)
            }
        case .left:
            if item == .languages, languageIndex > 0 {
                withAnimation(StageMotion.focusSpring) { languageIndex -= 1 }
                store.language = LiveTVStore.indiaLanguages[languageIndex]
                resetMainFocus()
                return .handled
            }
            return edge(direction)
        case .right:
            if item == .languages, languageIndex < LiveTVStore.indiaLanguages.count - 1 {
                withAnimation(StageMotion.focusSpring) { languageIndex += 1 }
                store.language = LiveTVStore.indiaLanguages[languageIndex]
                resetMainFocus()
                return .handled
            }
            applyNow(item)
            withAnimation(StageMotion.focusSpring) { zone = .main }
        }
        return .handled
    }

    /// Resting on a sidebar row shows it, as the top bar's tabs do. Passing
    /// over a row on the way to another one changes nothing.
    private func scheduleApply(_ item: SideItem, at index: Int) {
        sideDwell?.cancel()
        sideDwell = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(StageMotion.tabDwell * 1_000_000_000))
            guard let self, !Task.isCancelled, self.zone == .side, self.sideIndex == index else { return }
            self.apply(item)
            self.updateGuideWindow()
        }
    }

    private func restoreSideOrigin() {
        sideDwell?.cancel()
        guard let origin = sideOrigin, origin.section != store.section || origin.genre != store.genre else { return }
        store.section = origin.section
        store.genre = origin.genre
        resetMainFocus()
    }

    /// Select or Right on a row shows it at once.
    private func applyNow(_ item: SideItem) {
        sideDwell?.cancel()
        if !isShowing(item) { apply(item) }
    }

    private func isShowing(_ item: SideItem) -> Bool {
        switch item {
        case .market, .languages: return true
        case .favorites: return store.section == .favorites
        case .recent: return store.section == .recent
        case .genre(let genre): return store.section == .channels && store.genre == genre
        }
    }

    private func apply(_ item: SideItem) {
        guard !isShowing(item) || item == .languages else { return }
        switch item {
        case .market:
            break
        case .favorites:
            store.section = .favorites
        case .recent:
            store.section = .recent
        case .languages:
            languageIndex = LiveTVStore.indiaLanguages.firstIndex(of: store.language) ?? 0
        case .genre(let genre):
            store.section = .channels
            store.genre = genre
        }
        resetMainFocus()
    }

    private func resetMainFocus() {
        mainRow = 1
        column = 0
        guideAnchor = defaultGuideAnchor
    }

    private var defaultGuideAnchor: Date {
        let origin = guideOrigin
        let end = origin.addingTimeInterval(Self.guideWindowMinutes * 60)
        return store.now >= origin && store.now < end ? store.now : origin
    }

    private func moveInMain(_ direction: RemoteDirection) -> MoveOutcome {
        switch content {
        case .loading:
            return leaveMain(direction)
        case .message:
            switch direction {
            case .left:
                if messageIndex == 0 { return leaveMain(direction) }
                withAnimation(StageMotion.focusSpring) { messageIndex = 0 }
            case .right:
                guard messageIndex == 0 else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { messageIndex = 1 }
            case .up:
                return leaveMain(direction)
            case .down:
                return edge(direction)
            }
            return .handled
        case .channels:
            return moveInGrid(direction)
        case .guide:
            return moveInGuide(direction)
        }
    }

    /// The sidebar row for what the main area shows.
    private var showingSideIndex: Int {
        let items = sideItems
        switch store.section {
        case .favorites: return items.firstIndex(of: .favorites) ?? 0
        case .recent: return items.firstIndex(of: .recent) ?? 0
        case .channels: return items.firstIndex(of: .genre(store.genre)) ?? 0
        }
    }

    /// Left goes to the sidebar, up to the top bar.
    private func leaveMain(_ direction: RemoteDirection) -> MoveOutcome {
        switch direction {
        case .left:
            sideOrigin = (store.section, store.genre)
            withAnimation(StageMotion.focusSpring) {
                zone = .side
                sideIndex = showingSideIndex
            }
        case .up:
            withAnimation(StageMotion.focusSpring) {
                zone = .top
                topItem = store.screen == .guide ? .guide : .channels
            }
        default:
            return edge(direction)
        }
        return .handled
    }

    private func moveInGrid(_ direction: RemoteDirection) -> MoveOutcome {
        if mainRow == 0 {
            switch direction {
            case .down:
                guard gridLines > 0 else { return edge(direction) }
                withAnimation(StageMotion.rowTravel) { mainRow = 1 }
                column = min(column, itemsInLine(0) - 1)
                return .handled
            case .right:
                return edge(direction)
            default:
                return leaveMain(direction)
            }
        }
        switch direction {
        case .left:
            guard column > 0 else { return leaveMain(direction) }
            withAnimation(StageMotion.focusSpring) { column -= 1 }
        case .right:
            guard column + 1 < itemsInLine(focusedLine) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { column += 1 }
        case .up:
            withAnimation(StageMotion.rowTravel) { mainRow -= 1 }
        case .down:
            guard mainRow < gridLines else { return edge(direction) }
            withAnimation(StageMotion.rowTravel) {
                mainRow += 1
                column = min(column, itemsInLine(mainRow - 1) - 1)
            }
        }
        return .handled
    }

    private func moveInGuide(_ direction: RemoteDirection) -> MoveOutcome {
        if mainRow == 0 {
            switch direction {
            case .left:
                guard headerIndex > 0 else { return leaveMain(direction) }
                withAnimation(StageMotion.focusSpring) { headerIndex -= 1 }
            case .right:
                guard headerIndex < 2 else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { headerIndex += 1 }
            case .down:
                guard !channels.isEmpty else { return edge(direction) }
                withAnimation(StageMotion.rowTravel) { mainRow = 1 }
            case .up:
                return leaveMain(direction)
            }
            return .handled
        }
        switch direction {
        case .up:
            withAnimation(StageMotion.rowTravel) { mainRow -= 1 }
            if mainRow == 0 { headerIndex = 1 }
        case .down:
            guard mainRow < channels.count else { return edge(direction) }
            withAnimation(StageMotion.rowTravel) { mainRow += 1 }
        case .left, .right:
            guard let channel = focusedChannel else { return edge(direction) }
            let programs = guidePrograms(for: channel)
            let next = guideColumn(in: programs) + direction.step
            if next < 0 || programs.isEmpty {
                return direction == .left ? leaveMain(direction) : edge(direction)
            }
            guard next < programs.count else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { guideAnchor = max(guideOrigin, programs[next].start) }
        }
        return .handled
    }

    func select() {
        if isPlaying { return playerControls.select() }
        if let sheet { return selectInSheet(sheet) }
        switch zone {
        case .top: selectInTop()
        case .side: selectInSide()
        case .main: selectInMain()
        }
        updateGuideWindow()
    }

    private func selectInTop() {
        switch topItem {
        case .flixor:
            close()
        case .channels:
            show(.channels)
        case .guide:
            show(.guide)
        case .search:
            navigator?.textEntry = StageTextEntryRequest(title: "Search channels", text: store.query, placeholder: "Channel name", secure: false) { [weak self] text in
                self?.store.query = text
                self?.resetMainFocus()
                self?.zone = .main
            }
        case .settings:
            openSettings?()
        }
    }

    private func show(_ screen: LiveTVScreen) {
        guard store.screen != screen else {
            withAnimation(StageMotion.focusSpring) { zone = .main }
            return
        }
        withAnimation(StageMotion.settle) { store.screen = screen }
        resetMainFocus()
        headerIndex = screen == .guide ? 1 : 0
    }

    private func selectInSide() {
        let items = sideItems
        switch items[min(sideIndex, items.count - 1)] {
        case .market:
            store.market = store.market == .us ? .india : .us
            languageIndex = 0
            resetMainFocus()
        case let item:
            applyNow(item)
            withAnimation(StageMotion.focusSpring) { zone = .main }
        }
    }

    private func selectInMain() {
        switch content {
        case .loading:
            break
        case .message(let message):
            if messageIndex == 1 {
                openSettings?()
                return
            }
            switch message.kind {
            case .setup: openPhoneSetup?()
            case .rulesMissing, .failed: store.loadCatalog(force: true)
            }
        case .channels:
            if mainRow == 0 { return pickSort() }
            if let channel = focusedChannel { play(channel) }
        case .guide:
            if mainRow == 0 { return stepGuide() }
            guard let channel = focusedChannel else { return }
            if let focused = focusedProgram, !focused.program.isAiring(at: store.now) {
                navigator?.showToast(focused.program.start > store.now
                    ? "Starts at \(LiveTVFormat.time.string(from: focused.program.start))"
                    : "Ended at \(LiveTVFormat.time.string(from: focused.program.end))")
                return
            }
            play(channel)
        }
    }

    private func stepGuide() {
        switch headerIndex {
        case 0:
            guard guideOffsetHours > -2 else {
                edge(.left)
                return
            }
            guideOffsetHours -= 1
        case 2:
            guard guideOffsetHours < 12 else {
                edge(.right)
                return
            }
            guideOffsetHours += 1
        default:
            guideOffsetHours = 0
        }
        guideAnchor = defaultGuideAnchor
    }

    private func pickSort() {
        let sorts = LiveTVSort.allCases
        navigator?.pick(title: "Sort", options: sorts.map(\.rawValue) + ["Edit custom order…"], selected: sorts.firstIndex(of: store.sort)) { [weak self] index in
            guard let self else { return }
            if sorts.indices.contains(index) {
                self.store.sort = sorts[index]
                self.resetMainFocus()
                self.mainRow = 0
            } else if !self.store.lineup.isEmpty {
                withAnimation(StageMotion.settle) { self.sheet = .order(index: 0, grabbed: false) }
            }
        }
    }

    /// Play/Pause on a channel opens what the Mac has in its context menu.
    func playPause() {
        if isPlaying { return playerControls.playPause() }
        guard sheet == nil, let channel = focusedChannel else { return }
        let favorite = store.isFavorite(channel)
        let inGuide = store.screen == .guide
        let options = ["Watch", favorite ? "Remove from Favorites" : "Add to Favorites", inGuide ? "Show in Channels" : "Show in Guide", "Channel details"]
        navigator?.pick(title: channel.displayName, options: options, selected: nil) { [weak self] index in
            guard let self else { return }
            switch index {
            case 0: self.play(channel)
            case 1:
                self.store.toggleFavorite(channel)
                self.navigator?.showToast(favorite ? "Removed from Favorites" : "Added to Favorites")
            case 2: self.reveal(channel, in: inGuide ? .channels : .guide)
            default: withAnimation(StageMotion.settle) { self.sheet = .details(channel) }
            }
        }
    }

    /// Switches between the grid and the guide, keeping focus on the same channel.
    private func reveal(_ channel: LiveChannel, in screen: LiveTVScreen) {
        withAnimation(StageMotion.settle) { store.screen = screen }
        guideAnchor = defaultGuideAnchor
        let index = store.filteredChannels.firstIndex(of: channel) ?? 0
        if screen == .guide {
            mainRow = index + 1
        } else {
            mainRow = index / Self.columns + 1
            column = index % Self.columns
        }
        zone = .main
    }

    func back() -> Bool {
        if isPlaying {
            playerControls.back()
            return true
        }
        if let sheet {
            if case .order(let index, true) = sheet {
                self.sheet = .order(index: index, grabbed: false)
            } else {
                withAnimation(StageMotion.settle) { self.sheet = nil }
            }
            return true
        }
        if zone != .main {
            sideDwell?.cancel()
            withAnimation(StageMotion.focusSpring) { zone = .main }
        } else if !store.query.isEmpty {
            store.query = ""
            resetMainFocus()
        } else if store.screen == .guide {
            withAnimation(StageMotion.settle) { store.screen = .channels }
            resetMainFocus()
        } else {
            close()
        }
        updateGuideWindow()
        return true
    }

    // MARK: Sheets

    private func moveInSheet(_ sheet: Sheet, _ direction: RemoteDirection) -> MoveOutcome {
        guard case .order(let index, let grabbed) = sheet, !direction.isHorizontal else { return .handled }
        let ordered = store.customOrderedLineup
        let next = index + direction.step
        guard ordered.indices.contains(next), ordered.indices.contains(index) else { return edge(direction) }
        if grabbed { store.moveChannel(ordered[index].id, by: direction.step) }
        withAnimation(StageMotion.focusSpring) { self.sheet = .order(index: next, grabbed: grabbed) }
        return .handled
    }

    private func selectInSheet(_ sheet: Sheet) {
        switch sheet {
        case .details:
            withAnimation(StageMotion.settle) { self.sheet = nil }
        case .order(let index, let grabbed):
            self.sheet = .order(index: index, grabbed: !grabbed)
        }
    }

    // MARK: Playback

    func play(_ channel: LiveChannel) {
        releaseGuideWindow()
        playerControls.begin(list: channels, channel: channel, returnsTo: store.screen)
        tune(channel)
    }

    private func tune(_ channel: LiveChannel) {
        withAnimation(.easeInOut(duration: 0.25)) { store.playing = channel }
        player.play(channel)
        store.recordWatch(channel)
        store.requestGuide(for: [channel.id])
    }

    private func closePlayer() {
        guard store.playing != nil || player.channel != nil else { return }
        playerControls.end()
        player.stop()
        withAnimation(.easeInOut(duration: 0.25)) { store.playing = nil }
        sync()
    }

    @discardableResult
    private func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .edge
    }
}
#endif
