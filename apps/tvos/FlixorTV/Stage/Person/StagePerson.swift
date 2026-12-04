//
//  StagePerson.swift
//  FlixorTV
//
//  A person's page, after the Mac's: who they are, then their filmography with
//  the Mac's controls (Acting or Crew, All / Movies / TV, sort).
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StagePersonController: ObservableObject, StageScreen, StageDescribing {
    enum Department: String, CaseIterable { case acting, crew }
    enum MediaFilter: String, CaseIterable {
        case all, movies, tv
        var label: String { self == .all ? "All" : (self == .movies ? "Movies" : "TV") }
    }
    enum SortOrder: String, CaseIterable {
        case popular, newest, oldest
        var label: String { rawValue.capitalized }
    }

    struct Credit: Identifiable, Equatable {
        let id: String
        let item: MediaItem
        let subtitle: String?
        let date: String
        let votes: Int
    }

    /// Posters across, from Settings > Home > Card Poster Size (bigger posters, fewer across).
    static var columns: Int {
        switch StageCardMetrics.posterSize {
        case .small: return 8
        case .medium: return 7
        case .large: return 6
        case .xlarge: return 5
        }
    }

    /// The grid's poster, filling the row at that many across.
    static var cellSize: CGSize {
        let gap: CGFloat = 28
        let width = ((StageMetrics.screen.width - StageMetrics.gutter * 2 - gap * CGFloat(columns - 1)) / CGFloat(columns)).rounded(.down)
        return CGSize(width: width, height: (width * 1.5).rounded())
    }

    static let knownForRow = "knownFor"

    let name: String
    let board = FocusBoard()
    weak var navigator: StageNavigator?

    @Published private(set) var details: TMDBPersonDetails?
    @Published private(set) var credits: [Credit] = []
    @Published private(set) var isLoading = true
    @Published private(set) var failure: String?
    @Published private(set) var department: Department = .acting
    @Published private(set) var filter: MediaFilter = .all
    @Published private(set) var sort: SortOrder = .popular
    /// The Mac's "Known for": their best-known titles, a row above the filmography.
    @Published private(set) var knownFor: [Credit] = []

    private let personID: String
    private let fallbackImage: URL?
    private var cast: [TMDBMedia] = []
    private var crew: [TMDBMedia] = []
    private var hasLoaded = false
    private var cancellables: Set<AnyCancellable> = []

    init(id: String, name: String, image: URL?) {
        personID = id
        self.name = name
        fallbackImage = image
        board.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        rebuild()
    }

    // MARK: Content

    var displayName: String { details?.name ?? name }

    var portrait: StagePortrait {
        var facts: [String] = []
        if let known = details?.knownForDepartment, !known.isEmpty { facts.append("Known for \(known)") }
        // The Mac's born and died lines, with the age (PersonIdentityViews).
        if let born = details?.birthday.flatMap(Self.longDate) {
            if let died = details?.deathday.flatMap(Self.longDate) {
                let aged = Self.years(details?.birthday, details?.deathday).map { " (aged \($0))" } ?? ""
                facts.append("Born \(born)")
                facts.append("Died \(died)\(aged)")
            } else {
                let age = Self.years(details?.birthday, nil).map { " (age \($0))" } ?? ""
                facts.append("Born \(born)\(age)")
            }
        }
        if let place = details?.placeOfBirth, !place.isEmpty { facts.append(place) }
        let image = details?.profilePath.flatMap { URL(string: "https://image.tmdb.org/t/p/w500\($0)") } ?? fallbackImage
        return StagePortrait(imageURL: image, facts: facts, biography: details?.biography?.replacingOccurrences(of: "\n", with: " "))
    }

    var subtitle: String? {
        guard !isLoading else { return nil }
        let total = cast.count + crew.count
        return total == 1 ? "1 credit" : "\(total) credits"
    }

    var chips: [StageChipModel] {
        var chips: [StageChipModel] = []
        func add(_ title: String, selected: Bool = false, startsGroup: Bool = false) {
            chips.append(StageChipModel(id: chips.count, title: title, selected: selected, startsGroup: startsGroup))
        }
        add("Acting  \(cast.count)", selected: department == .acting)
        add("Crew  \(crew.count)", selected: department == .crew)
        // Counts per filter, as the Mac's filter menu shows them.
        let source = department == .acting ? cast : crew
        let titles = Set(source.map { "\($0.mediaType == "tv" ? "tv" : "movie"):\($0.id)" })
        let tvCount = titles.filter { $0.hasPrefix("tv:") }.count
        for (index, option) in MediaFilter.allCases.enumerated() {
            let count = option == .all ? titles.count : (option == .tv ? tvCount : titles.count - tvCount)
            add(isLoading ? option.label : "\(option.label)  \(count)", selected: filter == option, startsGroup: index == 0)
        }
        add("Sort: \(sort.label)", startsGroup: true)
        // The whole biography (the Mac's "Read more").
        if let biography = details?.biography, !biography.isEmpty { add("Biography", startsGroup: true) }
        return chips
    }

    var emptyTitle: String {
        if let failure { return failure }
        let acting = department == .acting
        switch filter {
        case .all: return acting ? "No acting credits" : "No crew credits"
        case .movies: return acting ? "No movie acting credits" : "No movie crew credits"
        case .tv: return acting ? "No TV acting credits" : "No TV crew credits"
        }
    }

    private func rebuild() {
        let source = department == .acting ? cast : crew
        var seen = Set<String>()
        var built: [Credit] = []
        for media in source {
            let isShow = media.mediaType == "tv"
            if filter == .movies, isShow { continue }
            if filter == .tv, !isShow { continue }
            let id = "tmdb:\(isShow ? "tv" : "movie"):\(media.id)"
            // One card per title, whatever number of jobs they had on it.
            guard seen.insert(id).inserted else { continue }
            let date = media.releaseDate ?? media.firstAirDate ?? ""
            let year = date.split(separator: "-").first.map(String.init)
            let subtitle = [year, department == .crew ? media.job : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            built.append(Credit(
                id: id,
                item: MediaItem(
                    id: id,
                    title: media.title ?? media.name ?? "Untitled",
                    type: isShow ? "show" : "movie",
                    thumb: media.posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                    art: media.backdropPath.map { "https://image.tmdb.org/t/p/w1280\($0)" },
                    year: year.flatMap(Int.init),
                    rating: media.voteAverage,
                    duration: nil,
                    viewOffset: nil,
                    summary: media.overview,
                    grandparentTitle: nil,
                    grandparentThumb: nil,
                    grandparentArt: nil,
                    parentIndex: nil,
                    index: nil
                ),
                subtitle: subtitle.isEmpty ? nil : subtitle,
                date: date,
                votes: media.voteCount ?? 0
            ))
        }
        switch sort {
        case .popular: built.sort { $0.votes > $1.votes }
        case .newest: built.sort { $0.date > $1.date }
        case .oldest: built.sort { ($0.date.isEmpty ? "9999" : $0.date) < ($1.date.isEmpty ? "9999" : $1.date) }
        }
        credits = built
        knownFor = Self.knownForCredits(details: details, cast: cast, crew: crew)
        let rows = StageChipGrid.rows(chips: chips.count, items: built.count, columns: Self.columns)
        board.setRows((knownFor.isEmpty ? [] : [BoardRow(id: Self.knownForRow, count: knownFor.count)]) + rows)
        // The page opens on the chips, as before; Up goes to Known for.
        if !didPlaceFocus, !knownFor.isEmpty {
            didPlaceFocus = true
            board.focus(row: StageChipGrid.chipsRow)
        }
    }

    private var focusedLine: Int? { StageChipGrid.focusedLine(board) }
    private var didPlaceFocus = false
    var isOnKnownFor: Bool { board.currentRow?.id == Self.knownForRow }

    private static let nonFictionGenres: Set<Int> = [10763, 10764, 10767]

    /// The Mac's rule: their main department's credits with a poster, no news,
    /// reality or talk shows, ranked by votes (lasting recognition), at most 12.
    private static func knownForCredits(details: TMDBPersonDetails?, cast: [TMDBMedia], crew: [TMDBMedia]) -> [Credit] {
        let prefersCrew = (details?.knownForDepartment ?? "Acting") != "Acting"
        let source = prefersCrew ? (crew.isEmpty ? cast : crew) : (cast.isEmpty ? crew : cast)
        var seen = Set<String>()
        let candidates = source.filter { media in
            guard media.posterPath != nil else { return false }
            if let genres = media.genreIds, !nonFictionGenres.isDisjoint(with: genres) { return false }
            return seen.insert("\(media.mediaType ?? "movie"):\(media.id)").inserted
        }
        return candidates.sorted { ($0.voteCount ?? 0) > ($1.voteCount ?? 0) }.prefix(12).map { media in
            let isShow = media.mediaType == "tv"
            let id = "tmdb:\(isShow ? "tv" : "movie"):\(media.id)"
            let date = media.releaseDate ?? media.firstAirDate ?? ""
            let year = date.split(separator: "-").first.map(String.init)
            return Credit(
                id: id,
                item: MediaItem(id: id, title: media.title ?? media.name ?? "Untitled", type: isShow ? "show" : "movie",
                                thumb: media.posterPath.map { "https://image.tmdb.org/t/p/w500\($0)" },
                                art: media.backdropPath.map { "https://image.tmdb.org/t/p/w1280\($0)" },
                                year: year.flatMap(Int.init), rating: media.voteAverage, duration: nil, viewOffset: nil,
                                summary: media.overview, grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil,
                                parentIndex: nil, index: nil),
                subtitle: year, date: date, votes: media.voteCount ?? 0
            )
        }
    }

    var focusPlace: String {
        if isOnKnownFor { return "person.knownFor.\(board.currentColumn)" }
        if let line = focusedLine { return "person.line.\(line).\(board.currentColumn)" }
        return "person.chips.\(board.currentColumn)"
    }

    // MARK: Loading

    func activate() {
        guard !hasLoaded else { return }
        hasLoaded = true
        Task { await load() }
    }

    private func load() async {
        let tmdb = FlixorCore.shared.tmdb
        do {
            let id = try await resolveID()
            async let details = tmdb.getPersonDetails(id: id)
            async let credits = tmdb.getPersonCredits(id: id)
            let (person, filmography) = try await (details, credits)
            self.details = person
            cast = filmography.cast
            crew = filmography.crew
            if cast.isEmpty, !crew.isEmpty { department = .crew }
        } catch {
            failure = "Couldn't load \(name)"
        }
        isLoading = false
        rebuild()
    }

    /// Cast from Plex carries a name only: find the person on TMDB.
    private func resolveID() async throws -> Int {
        if let id = Int(personID) { return id }
        let results = try await FlixorCore.shared.tmdb.searchMulti(query: name)
        guard let match = results.results.first(where: { $0.mediaType == "person" }) else {
            throw URLError(.resourceUnavailable)
        }
        return match.id
    }

    private static func longDate(_ day: String) -> String? {
        let parser = DateFormatter()
        parser.dateFormat = "yyyy-MM-dd"
        parser.locale = Locale(identifier: "en_US_POSIX")
        return parser.date(from: day)?.formatted(date: .abbreviated, time: .omitted)
    }

    // MARK: StageScreen

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        let outcome = board.move(direction)
        if outcome == .exitUp { board.edge(.up) }
        return .handled
    }

    func select() {
        if isOnKnownFor {
            if knownFor.indices.contains(board.currentColumn) { navigator?.openDetails(knownFor[board.currentColumn].item) }
            return
        }
        if let line = focusedLine {
            let index = line * Self.columns + board.currentColumn
            if credits.indices.contains(index) { navigator?.openDetails(credits[index].item) }
            return
        }
        let column = board.currentColumn
        switch column {
        case 0: department = .acting
        case 1: department = .crew
        case 2...4: filter = MediaFilter.allCases[column - 2]
        case 6:
            openBiography()
            return
        default:
            let options = SortOrder.allCases
            navigator?.pick(title: "Sort", options: options.map(\.label), selected: options.firstIndex(of: sort)) { [weak self] index in
                self?.sort = options[index]
                self?.rebuild()
            }
            return
        }
        rebuild()
    }

    private func openBiography() {
        guard let navigator, let biography = details?.biography, !biography.isEmpty else { return }
        let paragraphs = biography.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        let sheet = StageReaderSheetController(title: displayName, subtitle: "Biography", paragraphs: paragraphs.map { .init(text: $0) }) { [weak navigator] in
            navigator?.dismissOverlay()
        }
        navigator.present(navigator.pushed(sheet, view: AnyView(StageReaderSheetView(controller: sheet))))
    }

    /// Whole years from one TMDB day to another (or to today).
    private static func years(_ from: String?, _ to: String?) -> Int? {
        let parser = DateFormatter()
        parser.locale = Locale(identifier: "en_US_POSIX")
        parser.dateFormat = "yyyy-MM-dd"
        guard let start = from.flatMap(parser.date(from:)) else { return nil }
        let end = to.flatMap(parser.date(from:)) ?? Date()
        return Calendar.current.dateComponents([.year], from: start, to: end).year
    }

    func back() -> Bool {
        guard focusedLine != nil || isOnKnownFor else { return false }
        withAnimation(StageMotion.rowTravel) { board.focus(row: StageChipGrid.chipsRow) }
        return true
    }
}

struct StagePersonView: View {
    @ObservedObject var controller: StagePersonController

    @ObservedObject private var cardStyle = CardStyleStore.shared
    @ObservedObject private var board: FocusBoard

    init(controller: StagePersonController) {
        self.controller = controller
        _board = ObservedObject(wrappedValue: controller.board)
    }

    private var posterSize: CGSize { StagePersonController.cellSize }
    /// Known for posters: two thirds of the grid's.
    private var knownForSize: CGSize { CGSize(width: (posterSize.width * 0.7).rounded(), height: (posterSize.width * 0.7 * 1.5).rounded()) }
    private var knownForHeight: CGFloat { 40 + 16 + knownForSize.height + 74 }

    var body: some View {
        StageChipGridView(
            title: controller.displayName,
            subtitle: controller.subtitle,
            chips: controller.chips,
            board: controller.board,
            hasFocus: true,
            columns: StagePersonController.columns,
            itemCount: controller.credits.count,
            cellSize: posterSize,
            isLoading: controller.isLoading,
            emptyTitle: controller.emptyTitle,
            portrait: controller.portrait,
            aboveChips: controller.knownFor.isEmpty ? nil : AnyView(knownForRow),
            aboveChipsHeight: knownForHeight
        ) { index, focused in
            let credit = controller.credits[index]
            StageGridCell(title: credit.item.title, subtitle: credit.subtitle, focused: focused, size: posterSize,
                          radius: StageMetrics.posterRadius, showsTitle: cardStyle.titleMode != .never) {
                CachedAsyncImage(url: StageArt.poster(credit.item), contentMode: .fill, showsErrorView: false) {
                    StageArtPlaceholder(title: credit.item.title)
                }
                .overlay(alignment: .topTrailing) {
                    if cardStyle.showRatingBadges, let rating = credit.item.rating, rating > 0 { StageRatingBadge(rating: rating) }
                }
            }
        }
    }

    /// "Known for": a row with the fixed focus position, above the chips.
    private var knownForRow: some View {
        let items = controller.knownFor
        let column = board.column(StagePersonController.knownForRow)
        let pitch = knownForSize.width + 24
        let onRow = controller.isOnKnownFor
        return VStack(alignment: .leading, spacing: 16) {
            Text("Known for").font(StageType.rowHeader).foregroundStyle(onRow ? Color.white : Color.white.opacity(0.62)).frame(height: 40)
            ZStack(alignment: .topLeading) {
                ForEach(Array(items.enumerated()), id: \.element.id) { index, credit in
                    let focused = onRow && column == index
                    StageGridCell(title: credit.item.title, subtitle: credit.subtitle, focused: focused, size: knownForSize,
                                  radius: StageMetrics.posterRadius, showsTitle: cardStyle.titleMode != .never) {
                        CachedAsyncImage(url: StageArt.poster(credit.item), contentMode: .fill, showsErrorView: false) {
                            StageArtPlaceholder(title: credit.item.title)
                        }
                    }
                    .edgeNudge(board.nudge, active: focused)
                    .opacity(onRow && index < column ? 0.28 : 1)
                    .offset(x: CGFloat(index) * pitch)
                }
            }
            .offset(x: onRow ? -CGFloat(column) * pitch : 0)
            .animation(StageMotion.rowSlide, value: column)
        }
    }
}
