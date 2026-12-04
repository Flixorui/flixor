//
//  StagePhysical.swift
//  FlixorTV
//
//  MyBluray's disc pages on the Apple TV: the physical collection (the Mac's
//  Library > Physical, as a pushed screen: lists, format and sort over a cover
//  grid) and the edition page (the Mac's EditionPage: cover, specs, review
//  scores, digital copy, price, screenshots and artwork, a link to the film and
//  the Plex copy, and the quick add to a Blu-ray.com list).
//
//  Focus places: physical.chips.N, physical.line.L.C, physical.message,
//  edition.actions.N, edition.shots.N, edition.art.N.
//

import Combine
import FlixorKit
import SwiftUI

// MARK: - Entry points

extension StageNavigator {
    /// The physical collection (worker home's Library calls this).
    func openPhysicalCollection() {
        let controller = StagePhysicalCollectionController()
        controller.navigator = self
        push(pushed(controller, view: AnyView(StagePhysicalCollectionView(controller: controller))))
    }

    /// One disc edition's page.
    func openEdition(_ summary: MBEditionSummary, offersLibraryLink: Bool = true) {
        let controller = StageEditionController(summary: summary, offersLibraryLink: offersLibraryLink)
        controller.navigator = self
        push(pushed(controller, view: AnyView(StageEditionView(controller: controller))))
    }
}

// MARK: - Store (the Mac's PhysicalCollectionStore)

@MainActor
final class StagePhysicalCollectionStore: ObservableObject {
    static let shared = StagePhysicalCollectionStore()

    enum Phase: Equatable { case idle, loading, loaded, notConnected, failed(String) }

    enum Sort: String, CaseIterable {
        case added, title, release
        var title: String {
            switch self {
            case .added: return "Newest added"
            case .title: return "Title"
            case .release: return "Newest release"
            }
        }
    }

    enum FormatFilter: String, CaseIterable {
        case all, uhd, bluray
        var title: String {
            switch self {
            case .all: return "All formats"
            case .uhd: return "4K"
            case .bluray: return "Blu-ray"
            }
        }
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var entries: [MBCollectionEntry] = []
    @Published private(set) var lists: [MBCollectionList] = []
    @Published var listFilter: String? = "bluray:1"   // Owned
    @Published var sort: Sort = .added
    @Published var format: FormatFilter = .all

    var isConnected: Bool { phase == .loaded }

    func load(force: Bool = false) async {
        if phase == .loading { return }
        if !force, phase == .loaded || phase == .notConnected { return }
        let settings = MyBluraySettingsStore.shared
        guard settings.isOn(.librarySection) || settings.isOn(.quickAdd) else {
            phase = .idle
            return
        }
        if entries.isEmpty { phase = .loading }
        do {
            async let lists = MyBlurayService.shared.collectionLists()
            async let entries = MyBlurayService.shared.collection()
            let (loadedLists, loadedEntries) = try await (lists, entries)
            self.lists = loadedLists.sorted { ($0.displayOrder ?? 0) < ($1.displayOrder ?? 0) }
            self.entries = loadedEntries
            phase = .loaded
        } catch MyBlurayError.collectionNotConnected {
            phase = .notConnected
        } catch {
            if entries.isEmpty { phase = .failed(MyBluraySettingsStore.message(for: error)) }
        }
    }

    func list(for productId: String) -> MBCollectionEntry.ListRef? {
        entries.first { $0.id == productId }?.list
    }

    func add(_ edition: MBEditionSummary, to list: MBCollectionList) async -> String {
        let done = "Added to \(list.name ?? "your collection")."
        do {
            try await MyBlurayService.shared.addToCollection(MBCollectionChange(productId: edition.id, listId: list.id))
            await load(force: true)
            return done
        } catch {
            // A write can land and still answer with an error: check before saying it failed.
            await load(force: true)
            return self.list(for: edition.id)?.id == list.id ? done : MyBluraySettingsStore.message(for: error)
        }
    }

    func remove(_ edition: MBEditionSummary) async -> String {
        let done = "Removed from your collection."
        do {
            try await MyBlurayService.shared.removeFromCollection(productId: edition.id)
            entries.removeAll { $0.id == edition.id }
            return done
        } catch {
            await load(force: true)
            return list(for: edition.id) == nil && phase == .loaded ? done : MyBluraySettingsStore.message(for: error)
        }
    }

    /// Lists holding at least one disc, in Blu-ray.com's order, with counts.
    var listsInUse: [(list: MBCollectionList, count: Int)] {
        var counts: [String: Int] = [:]
        for entry in entries { if let id = entry.list?.id { counts[id, default: 0] += 1 } }
        return lists.compactMap { list in counts[list.id].map { (list, $0) } }
    }

    var shown: [MBCollectionEntry] {
        var items = entries
        if let listFilter { items = items.filter { $0.list?.id == listFilter } }
        switch format {
        case .all: break
        case .uhd: items = items.filter { $0.summary.isUHD }
        case .bluray: items = items.filter { !$0.summary.isUHD }
        }
        switch sort {
        case .added: items.sort { ($0.addedAt ?? "") > ($1.addedAt ?? "") }
        case .title: items.sort { ($0.title ?? "").localizedStandardCompare($1.title ?? "") == .orderedAscending }
        case .release: items.sort { ($0.releaseDate ?? "") > ($1.releaseDate ?? "") }
        }
        return items
    }

    /// Settings > MyBluray changed key or account: start again.
    func reset() {
        phase = .idle
        entries = []
        lists = []
    }
}

extension MBCollectionEntry {
    /// The entry as an edition summary, for the cover card and edition page.
    var summary: MBEditionSummary {
        MBEditionSummary(id: id, title: title, year: year, country: country, websiteUrl: nil,
                         coverImage: coverImage, releaseDate: releaseDate, format: format, bundle: nil)
    }
}

// MARK: - Collection screen

@MainActor
final class StagePhysicalCollectionController: ObservableObject, StageScreen, StageDescribing {
    static let columns = 6

    weak var navigator: StageNavigator?
    let store = StagePhysicalCollectionStore.shared
    let board = FocusBoard()
    private var cancellables: Set<AnyCancellable> = []

    struct Chip { let title: String; let selected: Bool; let action: () -> Void }

    init() {
        store.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.rebuild() }
            self?.objectWillChange.send()
        }.store(in: &cancellables)
        board.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        rebuild()
    }

    var chips: [Chip] {
        var list: [Chip] = [Chip(title: "All", selected: store.listFilter == nil) { [weak self] in self?.store.listFilter = nil }]
        for entry in store.listsInUse {
            let id = entry.list.id
            list.append(Chip(title: "\(entry.list.name ?? "List") \(entry.count)", selected: store.listFilter == id) { [weak self] in self?.store.listFilter = id })
        }
        list.append(Chip(title: store.format.title, selected: false) { [weak self] in self?.pickFormat() })
        list.append(Chip(title: store.sort.title, selected: false) { [weak self] in self?.pickSort() })
        return list
    }

    var lines: [[MBCollectionEntry]] {
        let shown = store.shown
        return stride(from: 0, to: shown.count, by: Self.columns).map { Array(shown[$0..<min(shown.count, $0 + Self.columns)]) }
    }

    func rebuild() {
        guard store.phase == .loaded else {
            board.setRows([BoardRow(id: "message", count: 1)])
            return
        }
        var rows = [BoardRow(id: "chips", count: chips.count)]
        rows += lines.enumerated().map { BoardRow(id: "line.\($0.offset)", count: $0.element.count, isGrid: true) }
        board.setRows(rows)
    }

    var focusPlace: String {
        guard let row = board.currentRow else { return "physical" }
        return row.id == "message" ? "physical.message phase=\(store.phase)" : "physical.\(row.id).\(board.currentColumn)"
    }

    func activate() {
        Task { await store.load() }
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        _ = board.move(direction)
        return .handled
    }

    func select() {
        guard let row = board.currentRow else { return }
        let column = board.currentColumn
        switch row.id {
        case "message":
            switch store.phase {
            case .idle:
                navigator?.showToast("Turn on MyBluray and Library in Settings > MyBluray")
            default:
                Task { await store.load(force: true) }
            }
        case "chips":
            let chips = self.chips
            guard chips.indices.contains(column) else { return }
            chips[column].action()
            rebuild()
        default:
            let line = Int(row.id.split(separator: ".").last ?? "") ?? 0
            let lines = self.lines
            guard lines.indices.contains(line), lines[line].indices.contains(column) else { return }
            navigator?.openEdition(lines[line][column].summary)
        }
    }

    private func pickFormat() {
        let all = StagePhysicalCollectionStore.FormatFilter.allCases
        navigator?.pick(title: "Format", options: all.map(\.title), selected: all.firstIndex(of: store.format)) { [weak self] in
            self?.store.format = all[$0]
            self?.rebuild()
        }
    }

    private func pickSort() {
        let all = StagePhysicalCollectionStore.Sort.allCases
        navigator?.pick(title: "Sort", options: all.map(\.title), selected: all.firstIndex(of: store.sort)) { [weak self] in
            self?.store.sort = all[$0]
            self?.rebuild()
        }
    }
}

struct StagePhysicalCollectionView: View {
    @ObservedObject var controller: StagePhysicalCollectionController
    @ObservedObject private var store: StagePhysicalCollectionStore
    @ObservedObject private var board: FocusBoard
    @Environment(\.flixorTheme) private var theme

    init(controller: StagePhysicalCollectionController) {
        self.controller = controller
        _store = ObservedObject(wrappedValue: controller.store)
        _board = ObservedObject(wrappedValue: controller.board)
    }

    private let card = StageEditionCoverCard.size
    private let lineHeight: CGFloat = StageEditionCoverCard.size.height + 120

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            VStack(alignment: .leading, spacing: 0) {
                Text("Physical Collection")
                    .font(.stage(52, .heavy)).tracking(-1)
                    .foregroundStyle(theme.textPrimary)
                Text("Your Blu-ray.com collection through MyBluray")
                    .font(.stage(23, .medium)).foregroundStyle(theme.textTertiary)
                    .padding(.top, 6)
                content.padding(.top, 34)
            }
            .padding(.leading, StageMetrics.gutter)
            .padding(.top, 70)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
    }

    @ViewBuilder private var content: some View {
        switch store.phase {
        case .idle:
            message("opticaldisc", "Physical collection is off", "Add a MyBluray key and turn on Library in Settings > MyBluray.")
        case .loading:
            HStack(spacing: 18) { ProgressView(); Text("Loading your collection…") }
                .font(.stage(26, .medium)).foregroundStyle(theme.textSecondary)
        case .notConnected:
            message("link", "Blu-ray.com isn't connected", "Attach your Blu-ray.com login to this key in the MyBluray portal, then select to check again.")
        case .failed(let text):
            message("exclamationmark.triangle", "Couldn't load your collection", "\(text) Select to try again.")
        case .loaded:
            loaded
        }
    }

    private func message(_ icon: String, _ title: String, _ detail: String) -> some View {
        let focused = board.isFocused("message", 0)
        return VStack(alignment: .leading, spacing: 14) {
            Image(systemName: icon).font(.stage(46)).foregroundStyle(theme.textTertiary)
            Text(title).font(.stage(32, .bold)).foregroundStyle(theme.textPrimary)
            Text(detail).font(.stage(23)).foregroundStyle(theme.textSecondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(40)
        .frame(width: 900, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.white.opacity(focused ? 0.1 : 0.05)))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0.95 : 0.1), lineWidth: focused ? 4 : 1.5))
        .edgeNudge(board.nudge, active: focused)
    }

    private var loaded: some View {
        let chips = controller.chips
        let lines = controller.lines
        let focusedLine = board.currentRow.flatMap { row in row.id.hasPrefix("line.") ? Int(row.id.dropFirst(5)) : nil } ?? 0
        return VStack(alignment: .leading, spacing: 30) {
            HStack(spacing: 14) {
                ForEach(Array(chips.enumerated()), id: \.offset) { index, chip in
                    let focused = board.isFocused("chips", index)
                    StageChip(title: chip.title, selected: chip.selected, focused: focused)
                        .edgeNudge(board.nudge, active: focused)
                }
            }
            if lines.isEmpty {
                Text("Nothing here").font(.stage(26, .medium)).foregroundStyle(theme.textTertiary)
            } else {
                ZStack(alignment: .topLeading) {
                    // Only the lines on and next to the screen are built: a whole
                    // collection of covers at once runs an Apple TV out of memory.
                    ForEach(Array(lines.enumerated()).filter { abs($0.offset - focusedLine) <= 3 }, id: \.offset) { lineIndex, line in
                        HStack(alignment: .top, spacing: StageMetrics.cardGap) {
                            ForEach(Array(line.enumerated()), id: \.element.id) { column, entry in
                                let focused = board.isFocused("line.\(lineIndex)", column)
                                StageEditionCoverCard(edition: entry.summary, focused: focused)
                                    .edgeNudge(board.nudge, active: focused)
                            }
                        }
                        .offset(y: CGFloat(lineIndex) * lineHeight)
                    }
                }
                .padding(.top, 28)
                .padding(.leading, 28)
                .offset(y: -CGFloat(focusedLine) * lineHeight)
                .animation(StageMotion.rowTravel, value: focusedLine)
                // 28 points of room above and to the left for the focused cover's growth and nudge.
                .frame(width: StageMetrics.screen.width - StageMetrics.gutter + 28, height: 772, alignment: .topLeading)
                .clipped()
                .padding(.leading, -28)
                .padding(.top, -12)
            }
        }
    }
}

// MARK: - Edition page

@MainActor
final class StageEditionController: ObservableObject, StageScreen, StageDescribing {
    enum Action: Equatable { case details, plex, collection }

    weak var navigator: StageNavigator?
    let summary: MBEditionSummary
    let offersLibraryLink: Bool
    let board = FocusBoard()
    let settings = MyBluraySettingsStore.shared
    let collection = StagePhysicalCollectionStore.shared

    @Published private(set) var edition: MBEdition?
    @Published private(set) var failed = false
    @Published private(set) var plexMatch: MediaItem?
    @Published private(set) var titleItem: MediaItem?
    @Published private(set) var isSaving = false
    private var hasLoaded = false
    private var cancellables: Set<AnyCancellable> = []

    init(summary: MBEditionSummary, offersLibraryLink: Bool) {
        self.summary = summary
        self.offersLibraryLink = offersLibraryLink
        board.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        collection.objectWillChange.receive(on: RunLoop.main).sink { [weak self] _ in
            DispatchQueue.main.async { self?.rebuild() }
        }.store(in: &cancellables)
        rebuild()
    }

    var actions: [Action] {
        var list: [Action] = []
        if titleItem != nil { list.append(.details) }
        if plexMatch != nil { list.append(.plex) }
        if settings.isOn(.quickAdd), collection.isConnected { list.append(.collection) }
        return list
    }

    var screenshots: [MBEdition.Screenshot] { settings.isOn(.editionScreenshots) ? (edition?.screenshots ?? []) : [] }
    var artwork: [MBEdition.Artwork] { settings.isOn(.editionArtwork) ? (edition?.artwork ?? []) : [] }

    var listName: String? { collection.list(for: summary.id)?.name }

    func rebuild() {
        board.setRows([
            BoardRow(id: "actions", count: actions.count),
            BoardRow(id: "shots", count: screenshots.count),
            BoardRow(id: "art", count: artwork.count),
        ])
        objectWillChange.send()
    }

    var focusPlace: String {
        guard let row = board.currentRow else { return failed ? "edition.failed" : "edition.loading" }
        return "edition.\(row.id).\(board.currentColumn)"
    }

    func activate() {
        guard !hasLoaded else { return }
        hasLoaded = true
        Task {
            async let details: MBEdition? = try? await MyBlurayService.shared.edition(id: summary.id)
            if settings.isOn(.quickAdd) || settings.isOn(.librarySection) { await collection.load() }
            edition = await details
            failed = edition == nil
            rebuild()
            if offersLibraryLink {
                let loaded = edition
                let year = summary.year ?? loaded?.year
                async let plex = PlexDiscMatcher.match(title: summary.title, year: year)
                async let title = PlexDiscMatcher.titleItem(for: summary, edition: loaded)
                plexMatch = await plex
                titleItem = await title
                rebuild()
            }
        }
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        _ = board.move(direction)
        return .handled
    }

    func select() {
        guard let row = board.currentRow else { return }
        let column = board.currentColumn
        switch row.id {
        case "actions":
            guard actions.indices.contains(column) else { return }
            switch actions[column] {
            case .details: if let titleItem { navigator?.openDetails(titleItem) }
            case .plex: if let plexMatch { navigator?.openDetails(plexMatch) }
            case .collection: changeCollection()
            }
        case "shots":
            if screenshots.indices.contains(column), let url = URL(string: screenshots[column].url) { showImage(url) }
        case "art":
            if artwork.indices.contains(column), let url = URL(string: artwork[column].url) { showImage(url) }
        default: break
        }
    }

    private func showImage(_ url: URL) {
        guard let navigator else { return }
        let sheet = StageImageSheetController(url: url) { [weak navigator] in navigator?.dismissOverlay() }
        navigator.present(navigator.pushed(sheet, view: AnyView(StageImageSheetView(controller: sheet))))
    }

    /// Add to a Blu-ray.com list, or take it out (the Mac's CollectionMenuItems).
    private func changeCollection() {
        guard !isSaving else { return }
        let lists = collection.lists
        let current = collection.list(for: summary.id)
        var options = lists.map { list in list.id == current?.id ? "\(list.name ?? "List") ✓" : (list.name ?? "List") }
        if current != nil { options.append("Remove from Collection") }
        navigator?.pick(title: "Collection", options: options, selected: lists.firstIndex { $0.id == current?.id }) { [weak self] index in
            guard let self else { return }
            self.isSaving = true
            Task {
                let message: String
                if index < lists.count {
                    guard lists[index].id != current?.id else { self.isSaving = false; return }
                    message = await self.collection.add(self.summary, to: lists[index])
                } else {
                    message = await self.collection.remove(self.summary)
                }
                self.isSaving = false
                self.navigator?.showToast(message)
                self.rebuild()
            }
        }
    }
}

struct StageEditionView: View {
    @ObservedObject var controller: StageEditionController
    @ObservedObject private var board: FocusBoard
    @Environment(\.flixorTheme) private var theme

    init(controller: StageEditionController) {
        self.controller = controller
        _board = ObservedObject(wrappedValue: controller.board)
    }

    private var summary: MBEditionSummary { controller.summary }
    private var edition: MBEdition? { controller.edition }
    private var settings: MyBluraySettingsStore { controller.settings }

    /// The page moves up as focus goes down to the screenshots and artwork.
    private var pageOffset: CGFloat {
        switch board.currentRow?.id {
        case "shots": return -400
        case "art": return controller.screenshots.isEmpty ? -400 : -680
        default: return 0
        }
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            CachedAsyncImage(url: edition?.screenshots.first.flatMap { URL(string: $0.url) } ?? summary.fullCoverURL, contentMode: .fill, showsErrorView: false) { Color.clear }
                .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
                .blur(radius: 30)
                .opacity(0.35)
                .clipped()
            LinearGradient(colors: [theme.background.opacity(0.4), theme.background], startPoint: .top, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 44) {
                HStack(alignment: .top, spacing: 60) {
                    CachedAsyncImage(url: summary.fullCoverURL ?? summary.coverURL, contentMode: .fit, showsErrorView: false) {
                        ZStack { theme.surfaceElevated; Image(systemName: "opticaldisc").font(.stage(80)).foregroundStyle(theme.textTertiary) }
                    }
                    .frame(width: 400, height: 500)
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .shadow(color: .black.opacity(0.5), radius: 30, y: 16)

                    info
                }
                actionsRow
                if !controller.screenshots.isEmpty {
                    imageRow("Screenshots", row: "shots", urls: controller.screenshots.map { $0.thumbnailUrl ?? $0.url }, size: CGSize(width: 380, height: 214))
                }
                if !controller.artwork.isEmpty {
                    imageRow("Artwork", row: "art", urls: controller.artwork.map(\.url), size: CGSize(width: 200, height: 250))
                }
            }
            .padding(.leading, StageMetrics.gutter)
            .padding(.top, 80)
            .offset(y: pageOffset)
            .animation(StageMotion.rowTravel, value: pageOffset)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
    }

    private var info: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                StageTechBadge(text: summary.formatName)
                if let listName = controller.listName {
                    Label("In \(listName)", systemImage: "checkmark.circle.fill")
                        .font(.stage(20, .semibold)).foregroundStyle(Color(hex: 0x34C759))
                }
            }
            Text(summary.baseTitle.isEmpty ? (summary.title ?? "Edition") : summary.baseTitle)
                .font(.stage(54, .heavy)).tracking(-1).foregroundStyle(theme.textPrimary).lineLimit(2).minimumScaleFactor(0.7)
            Text(summary.editionName).font(.stage(28, .semibold)).foregroundStyle(theme.textSecondary).lineLimit(2)
            Text(metaLine).font(.stage(22, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
            if controller.failed {
                Text("MyBluray couldn't load this edition's details.").font(.stage(22)).foregroundStyle(theme.textTertiary)
            } else if edition == nil {
                HStack(spacing: 12) { ProgressView(); Text("Loading details…") }.font(.stage(22)).foregroundStyle(theme.textTertiary)
            }
            HStack(alignment: .top, spacing: 50) {
                if settings.isOn(.editionSpecs), let edition { facts(specs(edition)) }
                VStack(alignment: .leading, spacing: 20) {
                    if settings.isOn(.editionScores), let scores = scoreLines, !scores.isEmpty { facts(scores, title: "Blu-ray.com review") }
                    if settings.isOn(.editionDigitalCopy), let copy = edition?.digitalCopy, copy.included == true {
                        facts([("Digital copy", ([copy.resolution].compactMap { $0 } + copy.platforms.compactMap { $0.label ?? $0.value }).joined(separator: " · "))])
                    }
                    if settings.isOn(.editionPrice), let offer = edition?.metadata?.amazon, let price = offer.price ?? offer.newPrice {
                        facts([("Amazon", [price, offer.availability].compactMap { $0 }.joined(separator: " · "))])
                    }
                }
            }
            .padding(.top, 10)
        }
        .frame(width: 1300, alignment: .leading)
    }

    private var metaLine: String {
        var parts: [String] = []
        if let country = summary.country?.name ?? summary.country?.code { parts.append(country) }
        if let date = summary.releaseDateText { parts.append(date) }
        if let studio = edition?.metadata?.studio { parts.append(studio) }
        if let runtime = edition?.metadata?.runtime, runtime > 0 { parts.append("\(runtime) min") }
        if let exclusive = edition?.exclusive, !exclusive.isEmpty { parts.append("\(exclusive) exclusive") }
        return parts.joined(separator: " · ")
    }

    private func specs(_ edition: MBEdition) -> [(String, String)] {
        var list: [(String, String)] = []
        func add(_ label: String, _ value: String?) { if let value, !value.isEmpty { list.append((label, value)) } }
        add("Video", [edition.video?.codec, edition.video?.resolution].compactMap { $0 }.joined(separator: " · "))
        add("HDR", edition.video?.hdr)
        add("Aspect ratio", edition.video?.aspectRatio)
        add("Audio", edition.audio?.prefix(2).joined(separator: ", "))
        add("Subtitles", edition.subtitles)
        add("Discs", edition.discs?.joined(separator: ", "))
        add("Packaging", edition.packaging?.joined(separator: ", "))
        add("Region", edition.region?.joined(separator: ", "))
        return list
    }

    private var scoreLines: [(String, String)]? {
        guard let critic = edition?.reviewScores?.critic, let scores = critic.scores else { return nil }
        let scale = critic.scale ?? 5
        let order = ["movie", "video4k", "video", "audio", "extras", "overall"]
        let names = ["movie": "Movie", "video4k": "4K video", "video2k": "Video", "video": "Video", "audio": "Audio", "extras": "Extras", "overall": "Overall"]
        return order.compactMap { key in scores[key].map { (names[key] ?? key, String(format: "%.1f / %g", $0, scale)) } }
    }

    private func facts(_ rows: [(String, String)], title: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title.uppercased()).font(.stage(16, .bold)).tracking(1).foregroundStyle(theme.textTertiary) }
            ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(row.0).font(.stage(19, .semibold)).foregroundStyle(theme.textTertiary).frame(width: 150, alignment: .leading)
                    Text(row.1).font(.stage(20, .medium)).foregroundStyle(theme.textPrimary).lineLimit(2).frame(width: 420, alignment: .leading)
                }
            }
        }
    }

    private var actionsRow: some View {
        HStack(spacing: 20) {
            ForEach(Array(controller.actions.enumerated()), id: \.offset) { index, action in
                let focused = board.isFocused("actions", index)
                Group {
                    switch action {
                    case .details: StagePillButton(title: "View Details", systemImage: "info.circle", focused: focused, prominent: true)
                    case .plex: StagePillButton(title: "In Your Plex Library", systemImage: "checkmark.seal", focused: focused)
                    case .collection:
                        StagePillButton(title: controller.isSaving ? "Saving…" : (controller.listName.map { "In \($0)" } ?? "Add to Collection"),
                                        systemImage: controller.listName == nil ? "plus" : "checkmark", focused: focused)
                    }
                }
                .edgeNudge(board.nudge, active: focused)
            }
        }
        .frame(height: 80)
    }

    private func imageRow(_ title: String, row: String, urls: [String], size: CGSize) -> some View {
        let column = board.column(row)
        return VStack(alignment: .leading, spacing: 20) {
            Text(title).font(StageType.rowHeader).foregroundStyle(board.currentRow?.id == row ? theme.textPrimary : Color.white.opacity(0.62))
            HStack(spacing: StageMetrics.cardGap) {
                ForEach(Array(urls.enumerated()), id: \.offset) { index, url in
                    let focused = board.isFocused(row, index)
                    CachedAsyncImage(url: URL(string: url), contentMode: .fill, showsErrorView: false) { theme.surfaceElevated }
                        .frame(width: size.width, height: size.height)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .stageCardFocus(focused, scale: StageMotion.focusScaleLandscape, radius: 14)
                        .edgeNudge(board.nudge, active: focused)
                        .opacity(index < column ? 0.3 : 1)
                }
            }
            .offset(x: -CGFloat(column) * (size.width + StageMetrics.cardGap))
            .animation(StageMotion.rowSlide, value: column)
        }
    }
}

// MARK: - Image sheet

@MainActor
final class StageImageSheetController: ObservableObject, StageScreen {
    let url: URL
    private let onClose: () -> Void

    init(url: URL, onClose: @escaping () -> Void) {
        self.url = url
        self.onClose = onClose
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome { .handled }
    func select() { onClose() }
    func back() -> Bool {
        onClose()
        return true
    }
}

struct StageImageSheetView: View {
    @ObservedObject var controller: StageImageSheetController

    var body: some View {
        ZStack {
            Color.black.opacity(0.92)
            CachedAsyncImage(url: controller.url, contentMode: .fit, showsErrorView: false) { ProgressView() }
                .frame(width: StageMetrics.screen.width - 160, height: StageMetrics.screen.height - 120)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
    }
}
