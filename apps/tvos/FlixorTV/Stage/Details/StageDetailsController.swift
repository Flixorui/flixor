//
//  StageDetailsController.swift
//  FlixorTV
//
//  Details on the new design: the hero with its actions, then the sections
//  the user turned on, in the order they chose (the Mac's DetailsSectionsStore),
//  as rows with the fixed focus position: on one page, or one tab at a time
//  (Settings > Details > Page Style). Data comes from the existing Details view
//  model and StageDetailsExtras (MyBluray, Trakt comments, collection).
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageDetailsController: ObservableObject, StageScreen, StageDescribing {
    enum Action: Equatable {
        case play, myList, watched, trailer
        /// Ask for a title that isn't in the library (Overseerr).
        case request
        /// "Choose a Source": the list of addon sources (Stremio).
        case sources
        /// "Play From": every file of the title on the account's Plex servers, when there is more than one.
        case copies
        /// "Previously on" recap of a show partway watched (Stage/AI/StageAIDetails.swift).
        case catchUp
        /// Ask Flixor about this title (Stage/AI/StageAIDetails.swift).
        case ask
    }

    /// Row ids, top to bottom. Seasons and episodes belong to one section.
    /// Why you'd like it and Catch Up (Stage/AI/StageAIDetails.swift).
    let ai = StageAIDetailsModel()

    enum RowID {
        static let actions = "actions"
        static let seasons = "seasons"
        static let episodes = "episodes"
        static let cast = "cast"
        static let related = "related"
        static let similar = "similar"
        static let trailers = "trailers"
        static let about = "about"
        static let tabs = "tabs"
        static let collection = "collection"
        static let whereToWatch = "whereToWatch"
        static let physical = "physical"
        static let guidance = "guidance"
        static let comments = "comments"
    }

    struct Section: Identifiable, Equatable {
        let id: String
        /// The section in the user's order; nil for the tab bar.
        var key: DetailsSectionKey?
        let title: String
        /// Rows of this section, in order.
        let rows: [String]
        let height: CGFloat
    }

    let item: MediaItem
    let viewModel = TVDetailsViewModel()
    let board = FocusBoard()
    let metadata: StageMetadataStore
    /// The trailer that plays behind the title (the Mac's hero trailer).
    let trailer = StageTrailerPlayer()
    /// MyBluray, Trakt comments, the collection and episode ratings.
    let extras = StageDetailsExtras()
    weak var navigator: StageNavigator?
    private weak var homeViewModel: TVHomeViewModel?

    @Published private(set) var sections: [Section] = []
    @Published private(set) var isInMyList = false
    @Published private(set) var isBusy = false

    private let settings = TVProfileSettings.shared
    private let stremioSettings = ProfileSettings.shared
    private let stremio = StageStremioLauncher()
    /// Watched state without Plex (Stremio-only mode, Stage/Stremio/StageLocalWatched.swift).
    let localWatched = StageLocalWatchState()
    private let preferences = StagePreferences.shared
    let sectionsStore = DetailsSectionsStore.shared
    /// Tabbed page style: the section key whose tab is showing.
    @Published private(set) var selectedTab: DetailsSectionKey?
    private var pickedTab: DetailsSectionKey?
    private var cancellables: Set<AnyCancellable> = []
    private var hasLoaded = false
    private var trailerTask: Task<Void, Never>?
    private var isOnScreen = false
    private let watchlist = TVWatchlistController.shared

    init(item: MediaItem, homeViewModel: TVHomeViewModel?, metadata: StageMetadataStore) {
        self.item = item
        self.homeViewModel = homeViewModel
        self.metadata = metadata
        viewModel.objectWillChange
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        board.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        metadata.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        trailer.$phase.removeDuplicates().sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        watchlist.$ids.receive(on: RunLoop.main).sink { [weak self] _ in self?.refreshMyList() }.store(in: &cancellables)
        observeSectionSources()
        rebuild()
    }

    // MARK: Content

    var isShow: Bool { viewModel.mediaKind == "tv" || item.type == "show" || item.type == "season" || item.type == "episode" }
    var isInLibrary: Bool { viewModel.badges.contains { $0.lowercased() == "plex" } || viewModel.plexRatingKey != nil }
    var canPlay: Bool { viewModel.playableId != nil || viewModel.plexRatingKey != nil }
    var title: String { viewModel.title.isEmpty ? (item.grandparentTitle ?? item.title) : viewModel.title }
    var overview: String { viewModel.overview.isEmpty ? (item.summary ?? "") : viewModel.overview }

    /// Addon sources are offered for this title (DetailsView.canShowStremioAction on the Mac).
    var canShowStremioAction: Bool {
        guard stremioSettings.stremioPlaybackEnabled else { return false }
        if item.id.hasPrefix("tmdb:") && !stremioSettings.stremioShowOnTmdbDetails { return false }
        return true
    }

    /// Play goes to the library copy when there is one, else to addon sources.
    private var playsFromAddons: Bool { !canPlay && canShowStremioAction }

    var actions: [Action] {
        var list: [Action] = [.play]
        // With a library copy, Sources is the way to addons. Without one, Play
        // already is: the button is only needed when Play picks by itself.
        if canShowStremioAction, canPlay || UserDefaults.standard.stremioPlayAction.isAutomatic { list.append(.sources) }
        if viewModel.offersCopies, canPlay { list.append(.copies) }
        list.append(.myList)
        if viewModel.plexRatingKey != nil || (StageLocalWatchState.applies && tmdbNumber != nil && !viewModel.isSeason && !viewModel.isEpisode) { list.append(.watched) }
        if !allTrailers.isEmpty, settings.showTrailerButton { list.append(.trailer) }
        if showsRequest { list.append(.request) }
        if ai.showsCatchUp { list.append(.catchUp) }
        if StageAskController.showsButton { list.append(.ask) }
        return list
    }

    /// Overseerr is set up and this title isn't in the library.
    private var showsRequest: Bool {
        settings.overseerrEnabled && !isInLibrary && Int(viewModel.tmdbId ?? "") != nil
    }

    var canRequest: Bool { viewModel.overseerrStatus.canRequest && !viewModel.isSubmittingOverseerrRequest }

    var requestTitle: String {
        if viewModel.isSubmittingOverseerrRequest { return "Requesting…" }
        if viewModel.overseerrStatus.canRequest { return "Request" }
        switch viewModel.overseerrStatus.status {
        case .pending: return "Requested"
        case .approved, .processing: return "On Its Way"
        case .available: return "Available"
        default: return "Requested"
        }
    }

    /// Play does something: there is a library copy, or addons to ask.
    var playIsAvailable: Bool { canPlay || playsFromAddons }

    var playTitle: String {
        if playsFromAddons { return "Play" }
        guard canPlay else { return "Not in Your Library" }
        if viewModel.onDeck != nil {
            return (viewModel.onDeck?.viewOffset ?? 0) > 0 ? "Resume Episode" : "Play Next Episode"
        }
        return (viewModel.resumeViewOffset ?? 0) > 0 ? "Resume" : "Play"
    }

    /// Technical badges for the copy in the library (4K, HDR, Atmos ...).
    var techBadges: [String] {
        // Quality badges describe the copy in the library; status notes are not badges.
        guard preferences.detailsShowsTechBadges, isInLibrary else { return [] }
        return viewModel.badges.filter { !["plex", "no local source"].contains($0.lowercased()) }
    }

    /// Episodes not yet watched are blurred when spoilers are hidden.
    var hidesSpoilers: Bool { sectionsStore.hideEpisodeSpoilers }

    /// Artwork by the Mac's rules (English logo first, textless backdrop), then
    /// whatever the Details data or the item itself carries.
    var logoURL: URL? { metadata.details(for: item)?.logoURL ?? viewModel.logoURL ?? StageArt.logo(item) }
    var backdropURL: URL? { metadata.details(for: item)?.backdropURL ?? viewModel.backdropURL ?? StageArt.backdrop(item) }

    /// The ratings Settings > Details > Ratings shows, each from its chosen source
    /// (the Mac's RatingPreferencesStore and RatingsMerger).
    var ratings: [MergedRating] {
        var inputs = RatingInputs()
        if UserDefaults.standard.myblurayOptionActive(.ratings) { inputs.mybluray = extras.title?.ratings ?? [] }
        inputs.plexImdb = viewModel.plexImdbRating ?? viewModel.externalRatings?.imdb?.score
        inputs.plexCritics = viewModel.externalRatings?.rottenTomatoes?.critic
        inputs.plexAudience = viewModel.externalRatings?.rottenTomatoes?.audience
        if let m = viewModel.mdblistRatings {
            inputs.mdblist = MDBListRatings(imdb: m.imdb, tmdb: m.tmdb, trakt: m.trakt, letterboxd: m.letterboxd,
                                            tomatoes: m.tomatoes, audience: m.audience, metacritic: m.metacritic)
        }
        inputs.tmdb = viewModel.tmdbRating
        return RatingPreferencesStore.shared.merged(inputs)
    }

    var score: String? {
        if settings.showIMDbRating, let imdb = viewModel.externalRatings?.imdb?.score ?? viewModel.plexImdbRating, imdb > 0 { return String(format: "%.1f", imdb) }
        if let tmdb = viewModel.tmdbRating, tmdb > 0 { return String(format: "%.1f", tmdb) }
        if let rating = item.rating, rating > 0 { return String(format: "%.1f", rating) }
        return nil
    }

    var lengthLabel: String? {
        if isShow, !viewModel.isEpisode {
            if let seasons = viewModel.numberOfSeasons, seasons > 0 { return seasons == 1 ? "1 Season" : "\(seasons) Seasons" }
            if viewModel.seasons.count > 0 { return viewModel.seasons.count == 1 ? "1 Season" : "\(viewModel.seasons.count) Seasons" }
            return nil
        }
        guard let minutes = viewModel.runtime, minutes > 0 else { return nil }
        return minutes >= 60 ? "\(minutes / 60)h \(minutes % 60)m" : "\(minutes)m"
    }

    struct Fact { let label: String; let value: String }

    var facts: [Fact] {
        var list: [Fact] = []
        func add(_ label: String, _ value: String?) {
            if let value, !value.isEmpty { list.append(Fact(label: label, value: value)) }
        }
        add(viewModel.creators.count == 1 ? "Creator" : "Creators", viewModel.creators.prefix(3).joined(separator: ", "))
        add(viewModel.directors.count == 1 ? "Director" : "Directors", viewModel.directors.prefix(3).joined(separator: ", "))
        add("Writers", viewModel.writers.prefix(3).joined(separator: ", "))
        add("Genres", viewModel.genres.prefix(4).joined(separator: ", "))
        add("Studio", viewModel.studio)
        add("Status", viewModel.status)
        add("Released", viewModel.releaseDate ?? viewModel.firstAirDate)
        return Array(list.prefix(6))
    }

    /// Rows are built again from the view model, the extras and the settings.
    func rebuild() {
        let available = availableSectionKeys
        var rows = [BoardRow(id: RowID.actions, count: actions.count)]
        var built: [Section] = []

        var shownKeys = available
        if isTabbed, !available.isEmpty {
            // The tab picked on the remote, else the first one (the Mac's effectiveTab).
            let tab = pickedTab.flatMap { available.contains($0) ? $0 : nil } ?? available[0]
            if tab != selectedTab { selectedTab = tab }
            built.append(Section(id: "tabs", key: nil, title: "", rows: [RowID.tabs], height: 108))
            rows.append(BoardRow(id: RowID.tabs, count: available.count))
            shownKeys = [tab]
        }
        for key in shownKeys {
            for section in sections(for: key) {
                built.append(section)
                for row in section.rows { rows.append(BoardRow(id: row, count: count(of: row))) }
            }
        }
        if built != sections { sections = built }
        board.setRows(rows)
        if isTabbed, let tab = selectedTab, let index = available.firstIndex(of: tab) {
            board.setColumn(index, for: RowID.tabs)
        }
        refreshMyList()
        extras.loadEpisodeRatings(tmdbShowId: isShow ? tmdbNumber : nil, season: isShow && !viewModel.episodes.isEmpty ? selectedSeasonNumber : nil)
        if isShow, seasonPosters { extras.loadSeasonArt(tmdbShowId: tmdbNumber) }
    }

    /// The tabs of the tabbed page style: every section that shows for this title.
    var availableSectionKeys: [DetailsSectionKey] {
        sectionsStore.orderedEnabledKeys.filter { !sections(for: $0).isEmpty }
    }

    var isTabbed: Bool { UserDefaults.standard.detailsScreenLayout == "tabbed" }

    /// What a section key shows for this title: nothing when it does not apply
    /// or has no content (the Mac's DetailsSectionsContainer.isAvailable).
    func sections(for key: DetailsSectionKey) -> [Section] {
        switch key {
        case .episodes:
            guard isShow, !viewModel.isEpisode, !viewModel.episodes.isEmpty || viewModel.seasons.count > 1 else { return [] }
            return [Section(id: "episodes", key: key, title: key.title, rows: [RowID.seasons, RowID.episodes], height: episodesHeight)]
        case .collection:
            guard let parts = extras.collection?.parts, parts.count > 1 else { return [] }
            return [Section(id: "collection", key: key, title: extras.collection?.name ?? key.title, rows: [RowID.collection], height: 60 + 10 + StageMetrics.posterSize.height + 90 + posterCaptionRoom)]
        case .cast:
            guard settings.showCastCrew, !people.isEmpty else { return [] }
            return [Section(id: "cast", key: key, title: key.title, rows: [RowID.cast], height: 60 + 10 + StagePersonCard.diameter + 76 + 60)]
        case .suggested:
            guard settings.showRelatedContent, !viewModel.isSeason, !viewModel.isEpisode else { return [] }
            let height: CGFloat = suggestedIsLandscape
                ? 60 + 10 + StageMetrics.landscapeSize.height + 100 + 60
                : 60 + 10 + StageMetrics.posterSize.height + 70 + posterCaptionRoom
            var list: [Section] = []
            if !viewModel.related.isEmpty { list.append(Section(id: "related", key: key, title: "Related", rows: [RowID.related], height: height)) }
            if !viewModel.similar.isEmpty { list.append(Section(id: "similar", key: key, title: key.title, rows: [RowID.similar], height: height)) }
            return list
        case .trailers:
            guard !allTrailers.isEmpty, preferences.detailsShowsTrailers else { return [] }
            return [Section(id: "trailers", key: key, title: key.title, rows: [RowID.trailers], height: 60 + 10 + StageMetrics.landscapeSize.height + 80 + 60)]
        case .whereToWatch:
            guard !viewModel.isSeason, !viewModel.isEpisode, let content = extras.whereToWatch, !content.isEmpty else { return [] }
            return [Section(id: "whereToWatch", key: key, title: key.title, rows: [RowID.whereToWatch], height: 60 + 36 + StageWhereToWatchCard.height(content) + 70)]
        case .physical:
            guard extras.physicalPhase == .loaded else { return [] }
            return [Section(id: "physical", key: key, title: key.title, rows: [RowID.physical], height: 60 + 36 + StageEditionCoverCard.size.height + 100 + 60)]
        case .guidance:
            guard extras.guidance.cardCount > 0 else { return [] }
            return [Section(id: "guidance", key: key, title: key.title, rows: [RowID.guidance], height: 60 + 10 + StageGuidanceCard.size.height + 70)]
        case .comments:
            guard extras.commentsPhase != .idle else { return [] }
            return [Section(id: "comments", key: key, title: key.title, rows: [RowID.comments], height: 60 + 10 + StageCommentCard.size.height + 70)]
        case .about:
            guard !overview.isEmpty, preferences.detailsShowsAbout else { return [] }
            return [Section(id: "about", key: key, title: key.title, rows: [RowID.about], height: 60 + 10 + 300 + 60)]
        }
    }

    /// Room for the title under posters (Settings > Home > Cards > Titles Under Posters).
    var posterCaptionRoom: CGFloat { StageCardMetrics.showsPosterTitles ? StagePosterCaption.height - 40 : 0 }

    /// Settings > Details > Episode Layout and Season Picker.
    var episodesVertical: Bool { UserDefaults.standard.episodeLayout == "vertical" }
    var seasonPosters: Bool { sectionsStore.seasonPickerStyle == .posters }
    static let verticalEpisodeRows = 3

    private var episodesHeight: CGFloat {
        let picker: CGFloat = seasonPosters ? StageSeasonPosterCard.size.height + 70 + 24 : 54 + 24
        let list: CGFloat = episodesVertical
            ? CGFloat(Self.verticalEpisodeRows) * StageEpisodeRow.height
            : StageMetrics.landscapeSize.height + 180
        return 60 + picker + list + 56
    }

    /// How many focus stops a row has.
    private func count(of row: String) -> Int {
        switch row {
        case RowID.seasons: return viewModel.seasons.count
        case RowID.episodes: return viewModel.episodes.count
        case RowID.collection: return extras.collection?.parts.count ?? 0
        case RowID.cast: return people.count
        case RowID.related: return viewModel.related.count
        case RowID.similar: return viewModel.similar.count
        case RowID.trailers: return allTrailers.count
        case RowID.physical: return extras.editions.count
        case RowID.guidance: return extras.guidance.cardCount
        // Loading, empty and failed show one card (failed retries on Select).
        case RowID.comments: return max(1, extras.comments.count)
        default: return 1
        }
    }

    /// Cast first, then crew not already listed (the Mac's DetailsCastSection.people).
    var people: [TVDetailsViewModel.Person] {
        var seen = Set(viewModel.cast.map(\.name))
        let cast = viewModel.isEpisode ? viewModel.cast + viewModel.guestStars.filter { seen.insert($0.name).inserted } : viewModel.cast
        let crew = viewModel.crew.compactMap { member -> TVDetailsViewModel.Person? in
            guard seen.insert(member.name).inserted else { return nil }
            return TVDetailsViewModel.Person(id: member.id, name: member.name, role: member.job, profile: member.profile)
        }
        return cast + crew
    }

    /// Apple TV trailers (MyBluray) first, then TMDB's.
    var allTrailers: [TVTrailer] { extras.appleTrailers + viewModel.trailers }

    /// Settings > Details > Suggested Rows > Card Shape.
    var suggestedIsLandscape: Bool { UserDefaults.standard.suggestedLayout != "poster" }

    /// Follows the section settings, the MyBluray settings and the extras.
    private func observeSectionSources() {
        extras.objectWillChange
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        // The extras start as soon as the title's ids are known, without waiting
        // for the rest of the Details load (which can take long: Plex, ratings).
        Publishers.CombineLatest(viewModel.$tmdbId, viewModel.$imdbId)
            .debounce(for: .milliseconds(400), scheduler: RunLoop.main)
            .sink { [weak self] tmdb, imdb in
                guard let self, self.hasLoaded, tmdb != nil || imdb != nil else { return }
                self.extras.load(self.extrasIdentity)
                self.rebuild()
                if self.trailerTask == nil, self.trailer.phase == .idle { self.scheduleHeroTrailer() }
            }
            .store(in: &cancellables)
        // An Apple TV trailer that arrives after the page loaded becomes the hero trailer.
        extras.$appleTrailers
            .map { $0.first?.previewPlaybackURL }
            .removeDuplicates()
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] url in
                guard let self, url != nil, self.trailer.phase != .playing,
                      UserDefaults.standard.myblurayOptionActive(.highQualityTrailers) else { return }
                self.scheduleHeroTrailer()
            }
            .store(in: &cancellables)
        sectionsStore.objectWillChange
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)
        // Ratings choices and card style (size, corners, titles, badges) redraw the page.
        Publishers.Merge(RatingPreferencesStore.shared.objectWillChange.map { _ in () },
                         CardStyleStore.shared.objectWillChange.map { _ in () })
            .debounce(for: .milliseconds(60), scheduler: RunLoop.main)
            .sink { [weak self] in
                self?.rebuild()
                self?.objectWillChange.send()
            }
            .store(in: &cancellables)
        MyBluraySettingsStore.shared.objectWillChange
            .debounce(for: .milliseconds(300), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.extras.reload() }
            .store(in: &cancellables)
        NotificationCenter.default.publisher(for: UserDefaults.didChangeNotification)
            .debounce(for: .milliseconds(200), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.rebuild() }
            .store(in: &cancellables)
    }

    /// What the extras load from, once the view model has the title's ids.
    private var extrasIdentity: StageDetailsExtras.Identity {
        StageDetailsExtras.Identity(
            imdbId: viewModel.imdbId,
            tmdbId: tmdbNumber,
            isMovie: !isShow,
            isSeason: viewModel.isSeason,
            isEpisode: viewModel.isEpisode,
            season: viewModel.seasonNumber ?? item.parentIndex,
            episode: viewModel.episodeNumber ?? item.index
        )
    }

    private var watchlistIDs: [String] {
        var ids = [item.id]
        if let playable = viewModel.playableId { ids.append(playable) }
        if let key = viewModel.plexRatingKey { ids.append(PlexRef.id(ratingKey: key)) }
        if let guid = viewModel.plexGuid { ids.append(guid) }
        if let tmdb = viewModel.tmdbId {
            ids.append("tmdb:\(isShow ? "tv" : "movie"):\(tmdb)")
        }
        return ids
    }

    private func refreshMyList() {
        let listed = watchlistIDs.contains { watchlist.contains($0) }
        if listed != isInMyList { isInMyList = listed }
    }

    /// The section holding the focused row, or nil while focus is on the hero.
    var focusedSection: Section? {
        guard let row = board.currentRow else { return nil }
        return sections.first { $0.rows.contains(row.id) }
    }

    var isScrolled: Bool { focusedSection != nil }

    func sectionTop(_ section: Section) -> CGFloat {
        var top: CGFloat = 0
        for other in sections {
            if other.id == section.id { break }
            top += other.height
        }
        return top
    }

    func isFocused(_ rowID: String, _ index: Int) -> Bool { board.isFocused(rowID, index) }

    var focusPlace: String {
        guard let row = board.currentRow else { return "details" }
        let style = isTabbed ? " style=tabbed tab=\(selectedTab?.rawValue ?? "-")" : " style=onepage"
        return "details.\(row.id).\(board.currentColumn)" + style + " sections=" + sections.map(\.id).joined(separator: ",")
    }

    // MARK: StageScreen

    func activate() {
        isOnScreen = true
        // Back that closed a full-screen cover (a trailer from the trailers row)
        // can reach this screen too: it must not move focus off the card.
        if wasCovered { ignoreBackUntil = Date().addingTimeInterval(0.8) }
        wasCovered = false
        guard !hasLoaded else { return scheduleHeroTrailer() }
        hasLoaded = true
        if let homeViewModel { metadata.load(for: item, using: homeViewModel) }
        Task {
            await viewModel.load(for: item)
            if StageLocalWatchState.applies {
                localWatched.onChange = { [weak self] in self?.objectWillChange.send() }
                await localWatched.load(isShow: isShow, tmdbId: tmdbNumber, imdbId: viewModel.imdbId)
            }
            extras.load(extrasIdentity)
            rebuild()
            loadAI()
            scheduleHeroTrailer()
        }
    }

    func deactivate() {
        isOnScreen = false
        wasCovered = navigator?.hasCover == true
        stopHeroTrailer()
    }

    private var wasCovered = false
    private var ignoreBackUntil = Date.distantPast

    /// The last move went into another section, so VoiceOver says its name first.
    private(set) var enteredSection = false

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        let sectionBefore = focusedSection?.id
        defer { enteredSection = focusedSection?.id != sectionBefore && focusedSection != nil }
        let wasScrolled = isScrolled
        // Vertical episode layout: Up and Down walk the list, then leave it.
        if episodesVertical, board.currentRow?.id == RowID.episodes {
            if direction.isHorizontal {
                board.edge(direction)
                return .handled
            }
            let next = board.currentColumn + direction.step
            if viewModel.episodes.indices.contains(next) {
                withAnimation(StageMotion.rowTravel) { board.setColumn(next, for: RowID.episodes) }
                return .handled
            }
        }
        let outcome = board.move(direction)
        if outcome == .exitUp { board.edge(.up) }
        // Tabbed page style: the tab under focus shows its section.
        if direction.isHorizontal, board.currentRow?.id == RowID.tabs {
            let keys = availableSectionKeys
            if keys.indices.contains(board.currentColumn), keys[board.currentColumn] != selectedTab {
                pickedTab = keys[board.currentColumn]
                withAnimation(StageMotion.swap) { selectedTab = keys[board.currentColumn] }
                rebuild()
            }
        }
        if isScrolled != wasScrolled { isScrolled ? stopHeroTrailer() : scheduleHeroTrailer() }
        return .handled
    }

    // MARK: Hero trailer

    var trailerShowing: Bool { trailer.phase == .playing && !isScrolled }

    /// After a few seconds on the hero, the trailer plays behind the title.
    private func scheduleHeroTrailer() {
        trailerTask?.cancel()
        guard isOnScreen, !isScrolled, preferences.detailsTrailerEnabled else { return }
        // MyBluray's "High-Quality Trailers": the Apple TV trailer plays behind the title.
        let apple = UserDefaults.standard.myblurayOptionActive(.highQualityTrailers) ? extras.appleTrailers.first?.previewPlaybackURL : nil
        let key = viewModel.trailers.first(where: { $0.site.lowercased() == "youtube" })?.key
        guard apple != nil || key != nil else { return }
        trailerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled, self.isOnScreen, !self.isScrolled else { return }
            if let apple {
                print("[Trailer] details: Apple TV trailer")
                self.trailer.play(url: apple, muted: self.preferences.detailsTrailerStartsMuted, autoplay: true)
            } else if let key {
                print("[Trailer] details: YouTube trailer")
                self.trailer.play(youtubeKey: key, muted: self.preferences.detailsTrailerStartsMuted, loops: false, autoplay: true)
            }
        }
    }

    private func stopHeroTrailer() {
        trailerTask?.cancel()
        trailerTask = nil
        trailer.stop()
    }

    func select() {
        guard let row = board.currentRow else { return }
        let column = board.currentColumn
        switch row.id {
        case RowID.actions:
            guard actions.indices.contains(column) else { return }
            perform(actions[column])
        case RowID.seasons:
            guard viewModel.seasons.indices.contains(column) else { return }
            let key = viewModel.seasons[column].id
            Task { await viewModel.selectSeason(key) }
        case RowID.episodes:
            guard viewModel.episodes.indices.contains(column) else { return }
            let episode = viewModel.episodes[column]
            // Episodes without a library copy can only play from addons.
            if !isLibraryEpisode(episode), canShowStremioAction {
                openSources(episode: episode, number: column + 1, forcePicker: false)
            } else {
                play(episode: episode, number: column + 1)
            }
        case RowID.cast:
            guard people.indices.contains(column) else { return }
            let person = people[column]
            navigator?.openPerson(id: person.id, name: person.name, image: person.profile)
        case RowID.related:
            if viewModel.related.indices.contains(column) { navigator?.openDetails(viewModel.related[column]) }
        case RowID.similar:
            if viewModel.similar.indices.contains(column) { navigator?.openDetails(viewModel.similar[column]) }
        case RowID.trailers:
            if allTrailers.indices.contains(column) { navigator?.playTrailer(allTrailers[column]) }
        case RowID.collection:
            if let parts = extras.collection?.parts, parts.indices.contains(column) { openCollectionPart(parts[column]) }
        case RowID.physical:
            if extras.editions.indices.contains(column) { openEdition(extras.editions[column]) }
        case RowID.guidance:
            openGuidanceCard(column)
        case RowID.comments:
            openComment(column)
        default:
            break
        }
    }

    func back() -> Bool {
        if Date() < ignoreBackUntil {
            ignoreBackUntil = .distantPast
            return true
        }
        guard board.rowIndex > 0 else {
            stopHeroTrailer()
            return false
        }
        withAnimation(StageMotion.rowTravel) { board.focus(row: RowID.actions) }
        scheduleHeroTrailer()
        return true
    }

    /// Play/Pause on an episode opens its addon sources, when those are on:
    /// the Mac's per-episode Stremio button. Anywhere else it plays.
    func playPause() {
        // Stremio-only: an episode offers its sources and its watched state.
        if StageLocalWatchState.applies, board.currentRow?.id == RowID.episodes, viewModel.episodes.indices.contains(board.currentColumn),
           let season = selectedSeasonNumber {
            let index = board.currentColumn
            let watched = localWatched.isEpisodeWatched(season: season, episode: index + 1)
            navigator?.pick(title: viewModel.episodes[index].title, options: ["Choose Source…", watched ? "Mark as Unwatched" : "Mark as Watched"], selected: nil) { [weak self] choice in
                guard let self else { return }
                if choice == 0 {
                    self.openSources(episode: self.viewModel.episodes[index], number: index + 1, forcePicker: true)
                } else {
                    Task { self.navigator?.showToast(await self.localWatched.toggleEpisode(season: season, episode: index + 1)) }
                }
            }
            return
        }
        if board.currentRow?.id == RowID.episodes, canShowStremioAction, viewModel.episodes.indices.contains(board.currentColumn) {
            openSources(episode: viewModel.episodes[board.currentColumn], number: board.currentColumn + 1, forcePicker: true)
            return
        }
        play()
    }

    // MARK: Actions

    private func perform(_ action: Action) {
        switch action {
        case .play: play()
        case .sources: openHeroSources(forcePicker: true)
        case .copies: openCopies()
        case .catchUp: ai.openRecap(on: navigator, tmdbId: viewModel.tmdbId, title: title)
        case .ask: if let navigator { StageAskController.shared.open(on: navigator) }
        case .myList: toggleMyList()
        case .watched: toggleWatched()
        case .trailer:
            if let trailer = allTrailers.first { navigator?.playTrailer(trailer) }
        case .request:
            guard canRequest else {
                navigator?.showToast("Already requested")
                return
            }
            Task {
                await viewModel.requestInOverseerr()
                navigator?.showToast(viewModel.overseerrRequestMessage ?? "Request sent")
            }
        }
    }

    private func play() {
        guard canPlay else {
            if canShowStremioAction {
                openHeroSources(forcePicker: false)
            } else {
                navigator?.showToast("This title isn't in your Plex library")
            }
            return
        }
        let onDeck = viewModel.onDeck
        let playbackID: String
        var copyDuration: Int?
        if let onDeck {
            playbackID = onDeck.id
        } else if viewModel.offersCopies, let copy = viewModel.preferredCopy {
            // On several servers: the viewer's pick, else the best copy.
            playbackID = copy.playId
            copyDuration = copy.item.duration
            viewModel.willPlay(copy)
        } else if let playable = viewModel.playableId, PlexRef.isPlex(playable) {
            playbackID = playable
        } else if let key = viewModel.plexRatingKey {
            playbackID = PlexRef.id(ratingKey: key)
        } else {
            return
        }
        let type: String = {
            if onDeck != nil || item.type == "episode" || viewModel.isEpisode { return "episode" }
            if item.type == "season" || viewModel.isSeason { return "season" }
            return viewModel.mediaKind == "tv" ? "show" : "movie"
        }()
        navigator?.play(playable(
            id: playbackID,
            title: onDeck?.title ?? title,
            type: type,
            duration: onDeck?.durationMin.map { $0 * 60_000 } ?? copyDuration ?? viewModel.runtime.map { $0 * 60_000 } ?? item.duration,
            viewOffset: onDeck?.viewOffset ?? viewModel.resumeViewOffset ?? item.viewOffset,
            summary: onDeck?.overview ?? overview,
            index: viewModel.episodeNumber ?? item.index
        ))
    }

    // MARK: Copies on several Plex servers

    /// One entry per copy (server; picture, size and how it is reached under it); the one Play starts is ticked.
    /// Picking a copy plays it, and Play keeps to it for the rest of the visit.
    private func openCopies() {
        let copies = viewModel.copies
        guard copies.count > 1 else { return }
        let preferred = viewModel.preferredCopy?.id
        navigator?.pick(title: "Play From", options: copies.map(\.serverName), details: copies.map(\.detailLine), selected: copies.firstIndex { $0.id == preferred }) { [weak self] index in
            guard let self, copies.indices.contains(index) else { return }
            self.viewModel.chooseCopy(copies[index].id)
            self.play()
        }
    }

    // MARK: Addon sources (Stremio)

    private func isLibraryEpisode(_ episode: TVDetailsViewModel.Episode) -> Bool {
        PlexRef.isPlex(episode.id) || PlexRef.isKey(episode.id)
    }

    var tmdbNumber: Int? {
        if let id = Int(viewModel.tmdbId ?? "") { return id }
        // "tmdb:movie:123"
        let parts = item.id.split(separator: ":")
        return parts.count == 3 && parts[0] == "tmdb" ? Int(parts[2]) : nil
    }

    /// Number of the season whose episodes are showing.
    /// TMDB season number of a season in the picker ("tmdb:season:<show>:<n>", or "Season 2").
    func seasonNumber(at index: Int) -> Int? {
        guard viewModel.seasons.indices.contains(index) else { return nil }
        let season = viewModel.seasons[index]
        if season.source == "tmdb", let number = season.id.split(separator: ":").last.flatMap({ Int($0) }) { return number }
        if season.title.lowercased().contains("special") { return 0 }
        return Int(season.title.filter(\.isNumber)) ?? index + 1
    }

    var selectedSeasonNumber: Int? {
        guard let index = viewModel.seasons.firstIndex(where: { $0.id == viewModel.selectedSeasonKey }) ?? (viewModel.seasons.isEmpty ? nil : 0) else {
            return viewModel.seasonNumber ?? item.parentIndex
        }
        let season = viewModel.seasons[index]
        // "tmdb:season:<show>:<number>", or a library season titled "Season 2".
        if season.source == "tmdb", let number = season.id.split(separator: ":").last.flatMap({ Int($0) }) { return number }
        if season.title.lowercased().contains("special") { return 0 }
        let digits = season.title.filter(\.isNumber)
        return Int(digits) ?? index + 1
    }

    private func stremioRequest(season: Int?, episode: Int?, episodeTitle: String?) -> StageStremioRequest {
        // For an episode page the title on screen is the episode's; sources are for the show.
        let showTitle = viewModel.showTitle ?? item.grandparentTitle
        return StageStremioRequest(
            title: isShow ? (showTitle.flatMap { $0.isEmpty ? nil : $0 } ?? title) : title,
            isMovie: !isShow,
            imdbId: viewModel.imdbId,
            tmdbId: tmdbNumber,
            seasonNumber: season,
            episodeNumber: episode,
            episodeTitle: episodeTitle,
            backdropURL: (viewModel.backdropURL ?? backdropURL)?.absoluteString,
            posterURL: (StageArt.poster(item) ?? viewModel.posterURL)?.absoluteString
        )
    }

    /// The hero's Play or Sources button (DetailsView.openHeroStremio on the Mac).
    private func openHeroSources(forcePicker: Bool) {
        stremio.navigator = navigator
        stopHeroTrailer()
        guard isShow else {
            stremio.open(stremioRequest(season: nil, episode: nil, episodeTitle: nil), forcePicker: forcePicker)
            return
        }
        if viewModel.isEpisode || item.type == "episode",
           let season = viewModel.seasonNumber ?? item.parentIndex, let number = viewModel.episodeNumber ?? item.index {
            stremio.open(stremioRequest(season: season, episode: number, episodeTitle: viewModel.episodeTitle ?? item.title), forcePicker: forcePicker)
            return
        }
        if let first = viewModel.episodes.first, let season = selectedSeasonNumber {
            stremio.open(stremioRequest(season: season, episode: 1, episodeTitle: first.title), forcePicker: forcePicker)
            return
        }
        navigator?.showToast("Choose an episode to use Stremio playback")
    }

    private func openSources(episode: TVDetailsViewModel.Episode, number: Int, forcePicker: Bool) {
        guard let season = selectedSeasonNumber else {
            navigator?.showToast("Choose an episode to use Stremio playback")
            return
        }
        stremio.navigator = navigator
        stopHeroTrailer()
        stremio.open(stremioRequest(season: season, episode: number, episodeTitle: episode.title), forcePicker: forcePicker)
    }

    private func play(episode: TVDetailsViewModel.Episode, number: Int) {
        guard PlexRef.isPlex(episode.id) || PlexRef.isKey(episode.id) else {
            navigator?.showToast("This episode isn't in your Plex library")
            return
        }
        navigator?.play(playable(
            id: PlexRef.prefixed(episode.id),
            title: episode.title,
            type: "episode",
            duration: episode.durationMin.map { $0 * 60_000 },
            viewOffset: episode.viewOffset,
            summary: episode.overview,
            index: number
        ))
    }

    private func playable(id: String, title: String, type: String, duration: Int?, viewOffset: Int?, summary: String?, index: Int?) -> MediaItem {
        MediaItem(
            id: id,
            title: title,
            type: type,
            thumb: item.thumb,
            art: item.art,
            logo: item.logo,
            year: viewModel.year.flatMap { Int($0) } ?? item.year,
            rating: item.rating,
            duration: duration,
            viewOffset: viewOffset,
            summary: summary,
            grandparentTitle: viewModel.showTitle ?? item.grandparentTitle ?? (isShow ? self.title : nil),
            grandparentThumb: item.grandparentThumb,
            grandparentArt: item.grandparentArt,
            parentIndex: viewModel.seasonNumber ?? item.parentIndex,
            index: index,
            parentRatingKey: item.parentRatingKey,
            parentTitle: item.parentTitle,
            leafCount: item.leafCount,
            viewedLeafCount: item.viewedLeafCount
        )
    }

    private func toggleWatched() {
        guard !isBusy else { return }
        isBusy = true
        if StageLocalWatchState.applies, viewModel.plexRatingKey == nil {
            Task {
                let message = await localWatched.toggleTitle()
                isBusy = false
                navigator?.showToast(message)
            }
            return
        }
        Task {
            let done = await viewModel.markWatched()
            isBusy = false
            navigator?.showToast(done ? (viewModel.isWatchedState ? "Marked as watched" : "Marked as unwatched") : "Couldn't update the watched state")
        }
    }

    /// Adds to or removes from My List: Trakt when its watchlist sync is on and
    /// connected, otherwise the Plex watchlist (the rule the old screen used).
    private func toggleMyList() {
        guard !isBusy else { return }
        isBusy = true
        let removing = isInMyList
        Task {
            let done = removing ? await removeFromMyList() : await addToMyList()
            isBusy = false
            refreshMyList()
            if !done { navigator?.showToast("Couldn't update My List") }
        }
    }

    private var traktMediaType: String { isShow ? "show" : "movie" }

    private var usesTraktWatchlist: Bool {
        UserDefaults.standard.traktSyncWatchlist && FlixorCore.shared.isTraktAuthenticated && Int(viewModel.tmdbId ?? "") != nil
    }

    private func addToMyList() async -> Bool {
        // Stremio-only: My List is kept on this Apple TV, and on Trakt when it syncs (StageStremioMode.swift).
        let addedLocally = isStremioOnlyMode
            ? await StageLocalMyList.add(title: viewModel.title, isShow: isShow, tmdbId: viewModel.tmdbId, imdbId: viewModel.imdbId, year: viewModel.year, posterURL: viewModel.posterURL)
            : false
        if usesTraktWatchlist, let tmdb = Int(viewModel.tmdbId ?? "") {
            struct Payload: Codable { let tmdbId: Int; let mediaType: String }
            if let _: SimpleOkResponse = try? await APIClient.shared.post("/api/trakt/watchlist", body: Payload(tmdbId: tmdb, mediaType: traktMediaType)) {
                watchlist.registerAdd(id: "tmdb:\(isShow ? "tv" : "movie"):\(tmdb)")
                return true
            }
        }
        if addedLocally { return true }
        guard let plexID = viewModel.plexGuid ?? viewModel.plexRatingKey else { return false }
        let encoded = plexID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? plexID
        guard let _: SimpleOkResponse = try? await APIClient.shared.put("/api/plextv/watchlist/\(encoded)") else { return false }
        watchlist.registerAdd(id: viewModel.playableId ?? (PlexRef.prefixed(plexID)))
        return true
    }

    private func removeFromMyList() async -> Bool {
        var removed = isStremioOnlyMode ? await StageLocalMyList.remove(ids: watchlistIDs) : false
        if let plexID = viewModel.plexGuid ?? viewModel.plexRatingKey {
            let encoded = plexID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? plexID
            if let _: SimpleOkResponse = try? await APIClient.shared.delete("/api/plextv/watchlist/\(encoded)") { removed = true }
        }
        if usesTraktWatchlist, let tmdb = Int(viewModel.tmdbId ?? "") {
            struct Payload: Codable {
                struct IDs: Codable { let tmdb: Int? }
                struct Entry: Codable { let ids: IDs }
                let movies: [Entry]?
                let shows: [Entry]?
            }
            let entry = Payload.Entry(ids: .init(tmdb: tmdb))
            let payload = isShow ? Payload(movies: nil, shows: [entry]) : Payload(movies: [entry], shows: nil)
            if let _: SimpleOkResponse = try? await APIClient.shared.post("/api/trakt/watchlist/remove", body: payload) { removed = true }
        }
        if removed { watchlistIDs.forEach { watchlist.registerRemove(id: $0) } }
        return removed
    }
}
