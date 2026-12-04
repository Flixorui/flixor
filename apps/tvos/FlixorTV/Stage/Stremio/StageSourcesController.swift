//
//  StageSourcesController.swift
//  FlixorTV
//
//  "Choose a Source": the Mac's Stremio sources page for the remote. The data
//  comes from the Mac's own view model (addons, title matching, ranking, the
//  cached source); this file turns it into one list of lines to move through:
//  filter chips, the cached source, the recommended source, then sources by
//  release type with their best few shown.
//

import Combine
import SwiftUI

@MainActor
final class StageSourcesController: ObservableObject, StageScreen, StageDescribing {
    enum Sort: CaseIterable, Equatable {
        case best, size, addonOrder

        var label: String {
            switch self {
            case .best: return "Best match"
            case .size: return "Size"
            case .addonOrder: return "Addon order"
            }
        }
    }

    /// One row: a stream, or the same file on several servers.
    struct Entry: Identifiable {
        let streams: [StremioPlayableStream]
        let facts: StremioStreamFacts
        let addonOrderIndex: Int
        let rank: Int
        var id: String { streams[0].id + "|" + (streams[0].addonInstallationId ?? "") }
        var primary: StremioPlayableStream { streams[0] }

        /// A grouped row stands for every server, so "· Server 1" is dropped.
        var providerName: String {
            streams.count > 1
                ? facts.provider.replacingOccurrences(of: " · Server [0-9]+$", with: "", options: .regularExpression)
                : facts.provider
        }
    }

    enum Chip: Equatable {
        case allQualities, quality(String), allAddons, addon(String), sort
    }

    struct ChipModel: Identifiable {
        let chip: Chip
        let title: String
        let selected: Bool
        /// A divider is drawn before this chip.
        let startsGroup: Bool
        var id: String { title + (startsGroup ? "|" : "") }
    }

    /// What the page shows, top to bottom. Only some lines take focus.
    enum Line: Identifiable {
        case notice(String)
        case chips
        case loading
        case empty(title: String, message: String)
        case hiddenNote(count: Int, showing: Bool)
        case cached(CachedPlaybackSource)
        case recommended(Entry, usesRules: Bool)
        case categoryHeader(StremioReleaseCategory, count: Int, breakdown: String, collapsed: Bool)
        case heading(String, subtitle: String?)
        case entry(Entry, dimmed: Bool)
        case showAll(StremioReleaseCategory, total: Int)
        case text(String, warning: Bool)
        /// The addon an "Alternate Platforms" group came from.
        case groupTitle(String)
        case unsupported(StremioPlayableStream, addonName: String)

        var id: String {
            switch self {
            case .notice: return "notice"
            case .chips: return "chips"
            case .loading: return "loading"
            case .empty: return "empty"
            case .hiddenNote: return "hiddenNote"
            case .cached: return "cached"
            case .recommended(let entry, _): return "recommended:\(entry.id)"
            case .categoryHeader(let category, _, _, _): return "header:\(category.rawValue)"
            case .heading(let title, _): return "heading:\(title)"
            case .entry(let entry, let dimmed): return "entry:\(dimmed ? "hidden:" : "")\(entry.id)"
            case .showAll(let category, _): return "showAll:\(category.rawValue)"
            case .text(let text, _): return "text:\(text)"
            case .groupTitle(let name): return "group:\(name)"
            case .unsupported(let stream, _): return "unsupported:\(stream.id)|\(stream.addonInstallationId ?? "")"
            }
        }

        var isFocusable: Bool {
            switch self {
            case .chips, .hiddenNote, .cached, .recommended, .categoryHeader, .entry, .showAll, .unsupported: return true
            case .notice, .loading, .empty, .heading, .text, .groupTitle: return false
            }
        }

        var height: CGFloat {
            switch self {
            case .notice: return 96
            case .chips: return 86
            case .loading: return 260
            case .empty: return 190
            case .hiddenNote: return 86
            case .cached: return 160
            case .recommended: return 160
            case .categoryHeader(let category, _, _, _): return category == .preRelease ? 116 : 84
            case .heading: return 104
            case .entry: return 100
            case .showAll: return 72
            case .text: return 52
            case .groupTitle: return 56
            case .unsupported: return 164
            }
        }
    }

    /// Rows per category before "Show all".
    private static let rowsPerCategory = 3

    weak var navigator: StageNavigator?
    let viewModel: StremioSourcesViewModel
    var destination: StremioSourcesDestination { viewModel.destination }

    @Published private(set) var lines: [Line] = []
    @Published private(set) var chips: [ChipModel] = []
    @Published private(set) var focusID: String?
    @Published private(set) var chipIndex = 0
    @Published private(set) var qualityFilter: String?
    @Published private(set) var sort: Sort = .best
    /// A source was chosen and is being prepared (subtitle addons get a few seconds).
    @Published private(set) var isStarting = false
    @Published private(set) var nudge: EdgeNudge?

    /// Categories shown as a header only. Pre-release starts that way.
    private var collapsedCategories: Set<StremioReleaseCategory> = [.preRelease]
    private var expandedCategories: Set<StremioReleaseCategory> = []
    private var showHiddenTitles = false
    private var userMoved = false
    private var nudgeToken = 0
    private var hasStarted = false
    private var cancellables: Set<AnyCancellable> = []

    init(destination: StremioSourcesDestination) {
        viewModel = StremioSourcesViewModel(destination: destination)
        viewModel.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)
        viewModel.$alertMessage
            .compactMap { $0 }
            .receive(on: RunLoop.main)
            .sink { [weak self] message in
                self?.navigator?.showToast(message)
                self?.viewModel.alertMessage = nil
            }
            .store(in: &cancellables)
        rebuild()
    }

    var focusPlace: String {
        guard let focusID, let line = lines.first(where: { $0.id == focusID }) else { return "sources" }
        switch line {
        case .chips: return "sources.chips.\(chipIndex)"
        case .cached: return "sources.cached"
        case .recommended: return "sources.recommended"
        case .hiddenNote: return "sources.hidden"
        case .categoryHeader(let category, _, _, _): return "sources.header.\(category.rawValue)"
        case .showAll(let category, _): return "sources.showAll.\(category.rawValue)"
        case .entry:
            let entries = lines.filter { if case .entry = $0 { return true } else { return false } }
            return "sources.row.\(entries.firstIndex { $0.id == focusID } ?? 0)"
        case .unsupported:
            let platforms = lines.filter { if case .unsupported = $0 { return true } else { return false } }
            return "sources.platform.\(platforms.firstIndex { $0.id == focusID } ?? 0)"
        default: return "sources"
        }
    }

    /// "S8 E4 · Weathering Heights" for an episode; nothing for a movie.
    var episodeLine: String? {
        let d = destination
        guard d.mediaType == .episode, let season = d.seasonNumber, let episode = d.episodeNumber else { return nil }
        return "S\(season) E\(episode)" + (d.episodeTitle.map { " · \($0)" } ?? "")
    }

    func isFocused(_ line: Line) -> Bool { focusID == line.id }

    /// Top of each line, for scrolling the focused one into place.
    func offsets() -> [String: CGFloat] {
        var top: CGFloat = 0
        var result: [String: CGFloat] = [:]
        for line in lines {
            result[line.id] = top
            top += line.height
        }
        return result
    }

    var contentHeight: CGFloat { lines.reduce(0) { $0 + $1.height } }

    // MARK: StageScreen

    func activate() {
        guard !hasStarted else { return }
        hasStarted = true
        Task { await viewModel.loadIfNeeded() }
    }

    func deactivate() {}

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        guard !isStarting else { return .handled }
        let focusable = lines.filter(\.isFocusable)
        guard !focusable.isEmpty else { return edge(direction) }
        let index = focusable.firstIndex { $0.id == focusID } ?? 0
        switch direction {
        case .left, .right:
            guard case .chips = focusable[index] else { return edge(direction) }
            let next = chipIndex + direction.step
            guard chips.indices.contains(next) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { chipIndex = next }
        case .up, .down:
            let next = index + direction.step
            guard focusable.indices.contains(next) else { return edge(direction) }
            userMoved = true
            withAnimation(StageMotion.rowTravel) { focusID = focusable[next].id }
        }
        return .handled
    }

    func select() {
        guard !isStarting, let focusID, let line = lines.first(where: { $0.id == focusID }) else { return }
        userMoved = true
        switch line {
        case .chips:
            guard chips.indices.contains(chipIndex) else { return }
            apply(chips[chipIndex].chip)
        case .hiddenNote:
            showHiddenTitles.toggle()
            rebuild()
        case .cached:
            Task {
                if case .stream(let item) = await viewModel.resumeCachedPlayback() { navigator?.playStream(item) }
            }
        case .recommended(let entry, _):
            play(entry.primary)
        case .entry(let entry, _):
            // The same file on several servers: choose one (the Mac's "N servers" menu).
            guard entry.streams.count > 1 else { return play(entry.primary) }
            chooseServer(entry)
        case .unsupported(let stream, let addonName):
            navigator?.showSourceDetail(stream, addonName: addonName)
        case .categoryHeader(let category, _, _, _):
            if collapsedCategories.contains(category) { collapsedCategories.remove(category) } else { collapsedCategories.insert(category) }
            rebuild()
        case .showAll(let category, _):
            expandedCategories.insert(category)
            rebuild()
        default:
            break
        }
    }

    /// Play/Pause starts a source straight away: the first server of a file on
    /// several (what a click on the row does on the Mac).
    func playPause() {
        guard !isStarting, let focusID, let line = lines.first(where: { $0.id == focusID }) else { return }
        switch line {
        case .recommended(let entry, _), .entry(let entry, _):
            play(entry.primary)
        case .unsupported:
            select()
        default:
            break
        }
    }

    /// "Server 1", "Server 2"… for a file several servers have.
    private func chooseServer(_ entry: Entry) {
        let title = "\(entry.providerName) · \(entry.streams.count) servers"
        navigator?.pick(title: title, options: entry.streams.indices.map { "Server \($0 + 1)" }, selected: nil) { [weak self] index in
            guard let self, entry.streams.indices.contains(index) else { return }
            self.play(entry.streams[index])
        }
    }

    private func apply(_ chip: Chip) {
        switch chip {
        case .allQualities:
            qualityFilter = nil
        case .quality(let quality):
            qualityFilter = qualityFilter == quality ? nil : quality
        case .allAddons:
            viewModel.selectedProviderFilter = "all"
        case .addon(let installationId):
            viewModel.selectedProviderFilter = viewModel.selectedProviderFilter == installationId ? "all" : installationId
        case .sort:
            let options = Sort.allCases
            navigator?.pick(title: "Sort", options: options.map(\.label), selected: options.firstIndex(of: sort)) { [weak self] index in
                self?.sort = options[index]
                self?.rebuild()
            }
            return
        }
        rebuild()
    }

    private func play(_ stream: StremioPlayableStream) {
        guard !isStarting else { return }
        isStarting = true
        Task {
            // Same subtitle-addon wait as automatic Play.
            let deadline = Date().addingTimeInterval(TimeInterval(UserDefaults.standard.stremioAutoPickTimeLimit))
            let chosen = await viewModel.select(stream: stream, subtitleDeadline: deadline)
            isStarting = false
            if case .stream(let item) = chosen { navigator?.playStream(item) }
        }
    }

    // MARK: Entries (StremioSourcesView on the Mac)

    private func allEntries() -> [Entry] {
        let addonResults = viewModel.playableGroups
        let ranked = StremioSourceRanking.rankedPlayable(in: viewModel.groupedResults)
        let rankIndex = Dictionary(ranked.enumerated().map { ($1.id + ($1.addonInstallationId ?? ""), $0) }, uniquingKeysWith: { a, _ in a })
        var entries: [Entry] = []
        for (groupIndex, group) in addonResults.enumerated() {
            var byFile: [String: Int] = [:]
            for stream in group.streams {
                let facts = StremioStreamFacts(stream, addonName: group.addonName)
                let rank = rankIndex[stream.id + (stream.addonInstallationId ?? "")] ?? Int.max
                if let key = facts.fileKey, let existing = byFile[key] {
                    let old = entries[existing]
                    entries[existing] = Entry(streams: old.streams + [stream], facts: old.facts,
                                              addonOrderIndex: old.addonOrderIndex, rank: min(old.rank, rank))
                } else {
                    if let key = facts.fileKey { byFile[key] = entries.count }
                    entries.append(Entry(streams: [stream], facts: facts, addonOrderIndex: groupIndex, rank: rank))
                }
            }
        }
        return entries
    }

    /// The source automatic Play would choose: your rules when you use them, else the best ranked.
    private func recommended(in entries: [Entry], rules: StreamSelectionRules?) -> Entry? {
        let picked = (try? StreamAutoSelector(rules: rules))?.pick(in: viewModel.groupedResults)
            ?? StremioSourceRanking.rankedPlayable(in: viewModel.groupedResults).first
        guard let picked else { return nil }
        return entries.first { entry in entry.streams.contains { $0.id == picked.id && $0.addonInstallationId == picked.addonInstallationId } }
    }

    private func qualityTitle(_ key: String) -> String { key == "Lower" ? "720p & lower" : key }

    private func rebuild() {
        let all = allEntries()
        var visible = all
        if let qualityFilter { visible = visible.filter { $0.facts.resolutionGroup == qualityFilter } }
        switch sort {
        case .best: visible.sort { $0.rank < $1.rank }
        case .size: visible.sort { ($0.facts.sizeBytes ?? 0) > ($1.facts.sizeBytes ?? 0) }
        case .addonOrder: break
        }

        var built: [Line] = []
        if let notice = destination.autoSelectNotice { built.append(.notice(notice)) }

        // Sources show as each addon answers; the spinner stays only until the first playable one.
        let waitingForFirst = viewModel.isLoading && !viewModel.hasPlayableResults
        var isEmptyState = false
        if case .none = viewModel.emptyState {} else { isEmptyState = true }

        var chipModels: [ChipModel] = []
        if !waitingForFirst, !isEmptyState {
            chipModels.append(ChipModel(chip: .allQualities, title: "All \(all.count)", selected: qualityFilter == nil, startsGroup: false))
            for key in ["4K", "1080p", "Lower"] {
                let count = all.filter { $0.facts.resolutionGroup == key }.count
                if count > 0 {
                    chipModels.append(ChipModel(chip: .quality(key), title: "\(qualityTitle(key)) \(count)", selected: qualityFilter == key, startsGroup: false))
                }
            }
            if viewModel.groupedResults.count > 1 {
                chipModels.append(ChipModel(chip: .allAddons, title: "All addons", selected: viewModel.selectedProviderFilter == "all", startsGroup: true))
                for result in viewModel.groupedResults where !result.streams.isEmpty {
                    chipModels.append(ChipModel(
                        chip: .addon(result.installationId),
                        title: "\(result.addonName) \(result.streams.filter(\.playable).count)",
                        selected: viewModel.selectedProviderFilter == result.installationId, startsGroup: false
                    ))
                }
            }
            chipModels.append(ChipModel(chip: .sort, title: "Sort: \(sort.label)", selected: sort != .best, startsGroup: true))
            built.append(.chips)
        }
        chips = chipModels
        chipIndex = min(chipIndex, max(0, chipModels.count - 1))

        if let cached = viewModel.cachedSource { built.append(.cached(cached)) }

        if waitingForFirst {
            built.append(.loading)
        } else if isEmptyState {
            built.append(.empty(title: viewModel.emptyState.title, message: emptyMessage))
        } else {
            let defaults = UserDefaults.standard
            let usesRules = defaults.stremioPlayAction == .matchRules
            if let entry = recommended(in: all, rules: usesRules ? defaults.stremioStreamRules : nil) {
                built.append(.recommended(entry, usesRules: usesRules))
            }

            let hiddenCount = viewModel.hiddenStreams.count
            if hiddenCount > 0 {
                built.append(.hiddenNote(count: hiddenCount, showing: showHiddenTitles))
                if showHiddenTitles {
                    built.append(.heading("Different title or year", subtitle: nil))
                    for stream in viewModel.hiddenStreams {
                        let entry = Entry(streams: [stream], facts: StremioStreamFacts(stream, addonName: stream.addonName ?? "Stremio"),
                                          addonOrderIndex: Int.max, rank: Int.max)
                        built.append(.entry(entry, dimmed: true))
                    }
                }
            }
            if visible.isEmpty {
                built.append(.text(all.isEmpty ? "No source is for this title." : "No sources at this quality.", warning: false))
            }

            let byCategory = Dictionary(grouping: visible, by: \.facts.category)
            let allByCategory = Dictionary(grouping: all, by: \.facts.category)
            for category in StremioReleaseCategory.displayOrder {
                guard let rows = byCategory[category], !rows.isEmpty else { continue }
                let whole = allByCategory[category] ?? rows
                // Counts per resolution across the whole category, whatever the quality filter.
                let breakdown = ["4K", "1080p", "Lower"].compactMap { key -> String? in
                    let count = whole.filter { $0.facts.resolutionGroup == key }.count
                    return count > 0 ? "\(qualityTitle(key)) \(count)" : nil
                }.joined(separator: " · ")
                let collapsed = collapsedCategories.contains(category)
                built.append(.categoryHeader(category, count: rows.count, breakdown: breakdown, collapsed: collapsed))
                guard !collapsed else { continue }
                let expanded = expandedCategories.contains(category)
                let shown = expanded ? rows : Array(rows.prefix(Self.rowsPerCategory))
                for entry in shown { built.append(.entry(entry, dimmed: false)) }
                if shown.count < rows.count { built.append(.showAll(category, total: rows.count)) }
            }

            if viewModel.isLoading { built.append(.text("Loading more sources…", warning: false)) }

            // Addons that failed, as one quiet line each.
            for result in viewModel.groupedResults where result.streams.isEmpty && result.error != nil {
                built.append(.text("\(result.addonName): \(Self.withoutAddresses(result.error ?? ""))", warning: true))
            }

            let unsupported = viewModel.unsupportedGroups
            if !unsupported.isEmpty {
                built.append(.heading("Alternate Platforms", subtitle: "Returned by addons but not currently playable in-app"))
                for group in unsupported {
                    built.append(.groupTitle(group.addonName))
                    for stream in group.streams { built.append(.unsupported(stream, addonName: group.addonName)) }
                }
            }
        }

        lines = built

        // Focus starts on the recommended source and follows the list as it fills in.
        let focusable = built.filter(\.isFocusable)
        let recommendedID = built.first { if case .recommended = $0 { return true } else { return false } }?.id
        if !userMoved, let recommendedID {
            focusID = recommendedID
        } else if focusID == nil || !focusable.contains(where: { $0.id == focusID }) {
            // "recommended:<id>" changes as better sources arrive: stay on that card.
            if let focusID, focusID.hasPrefix("recommended:"), let recommendedID {
                self.focusID = recommendedID
            } else {
                focusID = (recommendedID ?? focusable.first?.id)
            }
        }
    }

    /// An addon's address often carries an account key, and a TV is a shared
    /// screen: errors show the host only.
    private static let address = try! NSRegularExpression(pattern: #"(https?://[^/\s"',\]\)]+)[^\s"',\]\)]*"#, options: [.caseInsensitive])

    static func withoutAddresses(_ text: String) -> String {
        address.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1")
            .replacingOccurrences(of: #":? \{\}$"#, with: "", options: .regularExpression)
    }

    private var emptyMessage: String {
        // The Mac's wording names macOS; everything else is the same.
        if case .unsupportedOnly = viewModel.emptyState {
            return "The installed addons only returned source types that cannot be played in-app on Apple TV yet."
        }
        return viewModel.emptyState.message
    }

    @discardableResult
    private func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .edge
    }
}
