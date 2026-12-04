//
//  StageUpcoming.swift
//  FlixorTV
//
//  The Upcoming page, after the Mac's UpcomingEpisodesView: new episodes of
//  your shows you haven't watched and what airs in the next 30 days, grouped
//  by day (Out now, Today, Tomorrow, This week, Later), with the Mac's filters
//  and its new-episode rules. Data is the Mac's UpcomingEpisodesStore (Trakt
//  calendar when signed in, else TMDB for shows in the local history).
//  Home's Upcoming row opens it with `StageNavigator.openUpcoming()`.
//
//  Focus places: upcoming.chips.N, upcoming.episode.N, upcoming.message.
//

import Combine
import FlixorKit
import SwiftUI

extension StageNavigator {
    func openUpcoming() {
        let controller = StageUpcomingController()
        controller.navigator = self
        push(pushed(controller, view: AnyView(StageUpcomingView(controller: controller))))
    }
}

@MainActor
final class StageUpcomingController: ObservableObject, StageScreen, StageDescribing {
    enum Filter: String, CaseIterable {
        case all, outNow, thisWeek, premieres
        var title: String {
            switch self {
            case .all: return "All"
            case .outNow: return "Out now"
            case .thisWeek: return "This week"
            case .premieres: return "Premieres"
            }
        }
    }

    struct Group: Identifiable {
        let id: String
        let title: String
        let detail: String?
        let episodes: [UpcomingEpisode]
    }

    weak var navigator: StageNavigator?
    let store = UpcomingEpisodesStore.shared
    let board = FocusBoard()
    @Published private(set) var filter: Filter = .all
    private var cancellables: Set<AnyCancellable> = []

    init() {
        store.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.rebuild() }
        }.store(in: &cancellables)
        board.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        rebuild()
    }

    /// Filters, then the new-episode rules (the Mac's menu next to them).
    var chipTitles: [String] { Filter.allCases.map(\.title) + ["New Episodes…"] }

    var groups: [Group] { Self.dayGroups(filtered(store.episodes)) }
    var flat: [UpcomingEpisode] { groups.flatMap(\.episodes) }

    var isLoaded: Bool { if case .loaded = store.state { return true } else { return false } }

    func rebuild() {
        var rows = [BoardRow(id: "chips", count: chipTitles.count)]
        if isLoaded, !flat.isEmpty {
            rows += flat.indices.map { BoardRow(id: "episode.\($0)", count: 1) }
        } else if case .failed = store.state {
            rows.append(BoardRow(id: "message", count: 1))
        }
        board.setRows(rows)
        objectWillChange.send()
    }

    var focusedEpisode: Int? {
        guard let id = board.currentRow?.id, id.hasPrefix("episode.") else { return nil }
        return Int(id.dropFirst(8))
    }

    var focusPlace: String {
        guard let row = board.currentRow else { return "upcoming" }
        if row.id.hasPrefix("episode.") || row.id == "message" { return "upcoming.\(row.id) state=\(stateName)" }
        return "upcoming.\(row.id).\(board.currentColumn) state=\(stateName)"
    }

    private var stateName: String {
        switch store.state {
        case .idle: return "idle"
        case .loading: return "loading"
        case .loaded(let list): return "loaded:\(list.count)"
        case .failed: return "failed"
        }
    }

    func activate() { store.refreshIfStale() }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        _ = board.move(direction)
        return .handled
    }

    func select() {
        guard let row = board.currentRow else { return }
        if row.id == "message" {
            store.invalidate()
            store.refreshIfStale()
            return
        }
        if row.id == "chips" {
            let column = board.currentColumn
            if column < Filter.allCases.count {
                filter = Filter.allCases[column]
                rebuild()
            } else {
                openRules()
            }
            return
        }
        if let index = focusedEpisode, flat.indices.contains(index) {
            navigator?.openDetails(flat[index].showItem)
        }
    }

    func back() -> Bool {
        guard board.currentRow?.id != "chips" else { return false }
        withAnimation(StageMotion.rowTravel) { board.focus(row: "chips") }
        return true
    }

    /// The Mac's new-episode menu: show them, only for started shows, how far behind.
    private func openRules() {
        let rules = store.newRules
        let behind = UpcomingNewEpisodeRules.behindChoices
        let options = [
            "Show New Episodes: \(rules.showNew ? "On" : "Off")",
            "Only Shows You've Started: \(rules.onlyStartedShows ? "On" : "Off")",
        ] + behind.map { "How Far Behind: \(UpcomingNewEpisodeRules.behindLabel($0))" }
        let selected = behind.firstIndex(of: rules.maxEpisodesBehind).map { $0 + 2 }
        navigator?.pick(title: "New Episodes", options: options, selected: selected) { [weak self] index in
            guard let self else { return }
            switch index {
            case 0: self.store.newRules.showNew.toggle()
            case 1: self.store.newRules.onlyStartedShows.toggle()
            default: self.store.newRules.maxEpisodesBehind = behind[index - 2]
            }
            self.rebuild()
        }
    }

    // MARK: Filtering and grouping (the Mac's)

    private func filtered(_ list: [UpcomingEpisode]) -> [UpcomingEpisode] {
        let now = Date()
        switch filter {
        case .all: return list
        case .outNow: return list.filter(\.isNewUnwatched)
        case .thisWeek:
            let end = Calendar.current.date(byAdding: .day, value: 7, to: Calendar.current.startOfDay(for: now)) ?? now
            return list.filter { !$0.isNewUnwatched && $0.airDate < end }
        case .premieres: return list.filter { !$0.isNewUnwatched && $0.isPremiere }
        }
    }

    static func dayGroups(_ list: [UpcomingEpisode]) -> [Group] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: Date())
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today) ?? today
        let weekEnd = calendar.date(byAdding: .day, value: 7, to: today) ?? today
        var groups: [Group] = []
        let fresh = list.filter(\.isNewUnwatched)
        if !fresh.isEmpty { groups.append(Group(id: "new", title: "Out now", detail: "not watched yet", episodes: fresh)) }
        let coming = list.filter { !$0.isNewUnwatched }
        let todays = coming.filter { calendar.isDate($0.airDate, inSameDayAs: today) }
        if !todays.isEmpty { groups.append(Group(id: "today", title: "Today", detail: UpcomingLabels.day(today), episodes: todays)) }
        let tomorrows = coming.filter { calendar.isDate($0.airDate, inSameDayAs: tomorrow) }
        if !tomorrows.isEmpty { groups.append(Group(id: "tomorrow", title: "Tomorrow", detail: UpcomingLabels.day(tomorrow), episodes: tomorrows)) }
        let dayAfter = calendar.date(byAdding: .day, value: 1, to: tomorrow) ?? tomorrow
        let week = coming.filter { $0.airDate >= dayAfter && $0.airDate < weekEnd }
        if !week.isEmpty { groups.append(Group(id: "week", title: "This week", detail: nil, episodes: week)) }
        let later = coming.filter { $0.airDate >= weekEnd }
        if !later.isEmpty { groups.append(Group(id: "later", title: "Later", detail: nil, episodes: later)) }
        return groups
    }

    var summary: String {
        let list = store.episodes
        let fresh = list.filter(\.isNewUnwatched).count
        let coming = list.count - fresh
        var parts: [String] = []
        if fresh > 0 { parts.append("\(fresh) new") }
        if coming > 0 { parts.append(coming == 1 ? "1 coming up" : "\(coming) coming up") }
        return parts.joined(separator: " · ")
    }
}

struct StageUpcomingView: View {
    @ObservedObject var controller: StageUpcomingController
    @ObservedObject private var board: FocusBoard
    @ObservedObject private var store: UpcomingEpisodesStore
    @Environment(\.flixorTheme) private var theme

    init(controller: StageUpcomingController) {
        self.controller = controller
        _board = ObservedObject(wrappedValue: controller.board)
        _store = ObservedObject(wrappedValue: controller.store)
    }

    private let rowHeight: CGFloat = 170
    private let headerHeight: CGFloat = 64

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            StageCrossfadeImage(url: backdrop)
                .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
                .opacity(0.25)
                .clipped()
            LinearGradient(colors: [theme.background.opacity(0.3), theme.background], startPoint: .top, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text("Upcoming").font(.stage(52, .heavy)).tracking(-1).foregroundStyle(theme.textPrimary)
                    if controller.isLoaded {
                        Text(controller.summary).font(.stage(24, .medium)).foregroundStyle(theme.textTertiary)
                    }
                }
                HStack(spacing: 14) {
                    ForEach(Array(controller.chipTitles.enumerated()), id: \.offset) { index, title in
                        let focused = board.isFocused("chips", index)
                        let selected = index < StageUpcomingController.Filter.allCases.count && StageUpcomingController.Filter.allCases[index] == controller.filter
                        StageChip(title: title, selected: selected, focused: focused)
                            .edgeNudge(board.nudge, active: focused)
                    }
                }
                .padding(.top, 24)
                hiddenNote
                content.padding(.top, 26)
            }
            .padding(.leading, StageMetrics.gutter)
            .padding(.top, 70)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
    }

    private var backdrop: URL? {
        let list = controller.flat
        let index = controller.focusedEpisode ?? 0
        return (list.indices.contains(index) ? list[index] : list.first)?.backdropURL.flatMap(URL.init(string:))
    }

    @ViewBuilder private var hiddenNote: some View {
        let hidden = store.hiddenNewCount
        if hidden > 0, controller.filter == .all || controller.filter == .outNow {
            Text(hidden == 1 ? "1 new episode hidden by your settings (New Episodes…)" : "\(hidden) new episodes hidden by your settings (New Episodes…)")
                .font(.stage(20, .medium)).foregroundStyle(theme.textTertiary).padding(.top, 14)
        }
    }

    @ViewBuilder private var content: some View {
        switch store.state {
        case .idle, .loading:
            HStack(spacing: 16) { ProgressView(); Text("Loading your shows…") }
                .font(.stage(24, .medium)).foregroundStyle(theme.textSecondary)
        case .failed:
            message("Couldn't load your upcoming episodes. Select to try again.", focused: board.isFocused("message", 0))
        case .loaded:
            if controller.flat.isEmpty {
                message(store.episodes.isEmpty ? "No new or upcoming episodes for your shows in the next 30 days." : "Nothing here for this filter.", focused: false)
            } else {
                list
            }
        }
    }

    private func message(_ text: String, focused: Bool) -> some View {
        HStack(spacing: 18) {
            Image(systemName: "calendar").font(.stage(30))
            Text(text).font(.stage(24, .medium)).fixedSize(horizontal: false, vertical: true)
        }
        .foregroundStyle(theme.textSecondary)
        .padding(32)
        .frame(width: 1000, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.white.opacity(focused ? 0.1 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0.95 : 0.1), lineWidth: focused ? 4 : 1.5))
    }

    /// Group headers and episode rows; the list slides so the focused row stays in view.
    private var list: some View {
        var items: [(id: String, y: CGFloat, view: AnyView)] = []
        var y: CGFloat = 0
        var index = 0
        var focusedY: CGFloat = 0
        for group in controller.groups {
            items.append(("h-\(group.id)", y, AnyView(groupHeader(group))))
            y += headerHeight
            for episode in group.episodes {
                let focused = board.isFocused("episode.\(index)", 0)
                if focused { focusedY = y }
                items.append(("e-\(episode.id)", y, AnyView(row(episode, focused: focused))))
                y += rowHeight
                index += 1
            }
        }
        let shift = max(0, focusedY - 300)
        return ZStack(alignment: .topLeading) {
            ForEach(items, id: \.id) { item in
                item.view.offset(y: item.y)
            }
        }
        .padding(.leading, 28)
        .padding(.top, 10)
        .offset(y: -shift)
        .animation(StageMotion.rowTravel, value: shift)
        // 28 points of room on the left for the focused card's growth and nudge.
        .frame(width: StageMetrics.screen.width - StageMetrics.gutter + 28, height: 760, alignment: .topLeading)
        .clipped()
        .padding(.leading, -28)
    }

    private func groupHeader(_ group: StageUpcomingController.Group) -> some View {
        HStack(spacing: 10) {
            Text(group.title.uppercased()).font(.stage(20, .bold)).tracking(1).foregroundStyle(theme.textSecondary)
            if let detail = group.detail { Text("· \(detail)").font(.stage(20, .medium)).foregroundStyle(theme.textTertiary) }
        }
        .frame(height: headerHeight, alignment: .bottomLeading)
        .padding(.bottom, 12)
    }

    private func row(_ episode: UpcomingEpisode, focused: Bool) -> some View {
        HStack(spacing: 28) {
            CachedAsyncImage(url: episode.backdropURL.flatMap(URL.init(string:)), contentMode: .fill, showsErrorView: false) {
                StageArtPlaceholder(title: episode.showTitle)
            }
            .frame(width: 252, height: 142)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .stageCardFocus(focused, scale: StageMotion.focusScaleLandscape, radius: 14)

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text(episode.showTitle).font(.stage(28, .bold)).foregroundStyle(theme.textPrimary).lineLimit(1)
                    Text(UpcomingLabels.chip(for: episode))
                        .font(.stage(17, .heavy)).tracking(0.5)
                        .foregroundStyle(episode.isNewUnwatched ? Color.white : theme.textSecondary)
                        .padding(.horizontal, 10).frame(height: 28)
                        .background(Capsule().fill(episode.isNewUnwatched ? theme.accent : Color.white.opacity(0.12)))
                        .fixedSize()
                }
                Text(UpcomingLabels.episodeLine(episode)).font(.stage(22, .medium)).foregroundStyle(theme.textSecondary).lineLimit(1)
                if let progress = UpcomingLabels.progress(episode) {
                    Text(progress).font(.stage(19, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
                }
            }
            .frame(width: 1200, alignment: .leading)
        }
        .edgeNudge(board.nudge, active: focused)
    }
}
