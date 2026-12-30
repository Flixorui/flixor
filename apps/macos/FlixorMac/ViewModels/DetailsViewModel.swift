//
//  DetailsViewModel.swift
//  FlixorMac
//
//  ViewModel for Details page (web-parity subset)
//

import Foundation
import SwiftUI
import FlixorKit

@MainActor
class DetailsViewModel: ObservableObject {
    // API Client
    let api = APIClient.shared

    // Core
    @Published var isLoading = false
    @Published var error: String?

    // Metadata
    @Published var title: String = ""
    @Published var overview: String = ""
    @Published var year: String?
    @Published var editionTitle: String?
    @Published var runtime: Int?
    @Published var rating: String?
    @Published var genres: [String] = []
    @Published var badges: [String] = []
    @Published var moodTags: [String] = []

    // Media and visual
    @Published var logoURL: URL?
    @Published var backdropURL: URL?
    /// Apple TV's textless wide backdrop (MyBluray), when it has one.
    var appleBackdropURL: URL?
    @Published var posterURL: URL?

    // Cast
    struct Person: Identifiable { let id: String; let name: String; let role: String?; let profile: URL? }
    struct CrewPerson: Identifiable { let id: String; let name: String; let job: String?; let profile: URL? }
    @Published var cast: [Person] = []
    @Published var crew: [CrewPerson] = []
    @Published var directors: [String] = []
    @Published var writers: [String] = []
    @Published var showAllCast: Bool = false
    var castShort: [Person] { Array(cast.prefix(4)) }
    var castMoreCount: Int { max(0, cast.count - 4) }

    // Rows
    @Published var related: [MediaItem] = [] { didSet { moreLikeThisCache = nil } }
    @Published var similar: [MediaItem] = [] { didSet { moreLikeThisCache = nil } }
    private var moreLikeThisCache: [MediaItem]?
    /// Related first, then Similar titles not already in it (deduped once, not per render).
    var moreLikeThis: [MediaItem] {
        if let moreLikeThisCache { return moreLikeThisCache }
        var seen = Set<String>()
        let items = (related + similar).filter { seen.insert($0.id).inserted }
        moreLikeThisCache = items
        return items
    }
    @Published var relatedBrowseContext: BrowseContext?
    @Published var similarBrowseContext: BrowseContext?
    // Episodes & Seasons
    @Published var seasons: [Season] = []
    @Published var selectedSeasonKey: String? = nil
    @Published var episodes: [Episode] = []
    @Published var episodesLoading: Bool = false
    @Published var onDeck: Episode?
    // Extras (trailers)
    @Published var extras: [Extra] = []
    // Versions / tracks
    @Published var versions: [VersionDetail] = []
    @Published var activeVersionId: String?
    /// Every file of the title on the account's Plex servers, best first (PlexCopies): one entry
    /// when one server has it as one file.
    @Published var copies: [PlexCopy] = []
    /// The copy picked on this visit ("Play From").
    @Published var chosenCopyId: String?
    var copiesTask: Task<Void, Never>?
    var isLoadingPlexSeasons = false
    @Published var audioTracks: [Track] = []
    @Published var subtitleTracks: [Track] = []
    @Published var externalRatings: ExternalRatings?
    @Published var plexRatingKey: String?
    @Published var plexGuid: String?

    // Context
    @Published var tmdbId: String?
    @Published var imdbId: String?
    @Published var mediaKind: String? // "movie" or "tv"
    @Published var playableId: String? // plex:<ratingKey> only

    // MDBList ratings
    @Published var mdblistRatings: MDBListRatings?
    /// MyBluray's title record: ratings, Common Sense guidance and certificates.
    @Published var myblurayTitle: MBTitle?
    /// IMDb's parents guide from MyBluray (spoilers included and marked).
    @Published var parentsGuide: MBParentsGuide?
    /// Stores to stream, rent or buy the title (MyBluray), for Where to Watch.
    @Published var whereToWatch: WhereToWatch?

    /// Ratings from MyBluray's title record (IMDb, Rotten Tomatoes, Letterboxd, TMDB).
    var myblurayRatings: [MBRating] { myblurayTitle?.ratings ?? [] }

    // TMDB Trailers (videos)
    @Published var trailers: [Trailer] = []

    // Extended TMDB Info (for Details tab - matching mobile app)
    @Published var tagline: String?
    @Published var status: String?
    @Published var releaseDate: String?
    @Published var firstAirDate: String?
    @Published var lastAirDate: String?
    /// Next announced episode (TMDB `next_episode_to_air`), shows only.
    @Published var nextAiring: NextAiring?
    @Published var budget: Int?
    @Published var revenue: Int?
    @Published var originalLanguage: String?
    @Published var numberOfSeasons: Int?
    @Published var numberOfEpisodes: Int?
    @Published var creators: [String] = []

    // Production Companies / Networks
    struct ProductionCompany: Identifiable {
        let id: Int
        let name: String
        let logoURL: URL?
    }
    @Published var productionCompanies: [ProductionCompany] = []
    @Published var networks: [ProductionCompany] = []

    // Plex Collections
    @Published var collections: [String] = []

    // Studio
    @Published var studio: String?

    // Overseerr request status
    @Published var overseerrStatus: OverseerrMediaStatus?


    // Season-specific state
    @Published var isSeason: Bool = false           // Flag for season-only mode
    @Published var parentShowKey: String?           // Link to parent show
    @Published var episodeCount: Int?               // Total episodes
    @Published var watchedCount: Int?               // Watched episodes
    @Published var currentSeasonNumber: Int?        // Current season number for TMDB fallback

    // Episode-specific state
    @Published var isEpisode: Bool = false          // Flag for episode-only mode
    @Published var episodeNumber: Int?              // Episode number in season
    @Published var seasonNumber: Int?               // Season number
    @Published var showTitle: String?               // Parent show title
    @Published var showRatingKey: String?           // Parent show's Plex rating key
    @Published var episodeTitle: String?            // Original episode title (without show context)
    @Published var airDate: String?                 // Original air date
    @Published var tmdbRating: Double?              // TMDB vote average
    @Published var plexImdbRating: Double?          // Direct IMDb rating from Plex (fallback)
    @Published var plexAudienceRating: Int?         // Direct RT Audience rating from Plex (fallback)
    @Published var guestStars: [Person] = []        // Guest stars from TMDB
    @Published var episodeDirector: String?         // Episode director
    @Published var episodeWriter: String?           // Episode writer

    var lastFetchedRatingsKey: String?
    var lastLoadedItemId: String?

    // MARK: Load progress
    // The page reacts to these instead of waiting for the whole load to end.

    /// Bumped when a load starts and again once the title's kind and TMDB id
    /// are known (hero trailer, initial tab).
    @Published private(set) var identityGeneration = 0
    private(set) var identityReady = false
    /// Bumped when a load starts and again once the ids that make up
    /// `titleWatchTarget` have settled (watch state, rating, comments).
    @Published private(set) var titleIdsGeneration = 0
    private(set) var titleIdsReady = false
    /// `titleWatchTarget` as it was when the ids settled, so the comments don't
    /// reload while later steps fill in more fields.
    @Published private(set) var commentsTarget: WatchStateTarget?

    /// Item whose full load finished; returning to it only refreshes watch state.
    var loadedContentItemId: String?
    var isRefreshingContent = false
    /// The Plex match supplied the cast, so TMDB credits must not replace it.
    var castFromPlexMatch = false
    /// TMDB episode stills by "tmdbId:season".
    var tmdbStillsCache: [String: [Int: String]] = [:]

    struct PlexSeasonInfo { let thumb: String?; let leafCount: Int?; let viewedLeafCount: Int? }
    struct TMDBSeasonInfo { let number: Int; let posterPath: String?; let episodeCount: Int? }
    /// Season summaries from the load, so the season picker needn't refetch them.
    var plexSeasonInfo: [String: PlexSeasonInfo]?
    var tmdbSeasonInfo: [TMDBSeasonInfo]?

    /// Bumped by every full load; async work started for one load checks it
    /// before writing, so it can't land on a title opened in place since.
    private(set) var loadToken = 0
    /// Something the page relies on failed (Plex lookup error, seasons, part
    /// of the TMDB details); the next appearance does a full load again.
    var loadHadPartialFailure = false
    /// Holds the title-ids signal until a pending IMDb id lookup finishes.
    private var titleIdsHeld = false
    private var titleIdsRequested = false

    func beginLoadProgress() {
        loadToken += 1
        loadHadPartialFailure = false
        titleIdsHeld = false
        titleIdsRequested = false
        identityReady = false
        titleIdsReady = false
        commentsTarget = nil
        identityGeneration += 1
        titleIdsGeneration += 1
    }

    func markIdentityReady() {
        guard !identityReady else { return }
        identityReady = true
        identityGeneration += 1
    }

    func holdTitleIds() {
        titleIdsHeld = true
    }

    func releaseTitleIds() {
        guard titleIdsHeld else { return }
        titleIdsHeld = false
        if titleIdsRequested { markTitleIdsReady() }
    }

    func markTitleIdsReady() {
        guard !titleIdsReady else { return }
        if titleIdsHeld {
            titleIdsRequested = true
            return
        }
        titleIdsReady = true
        commentsTarget = titleWatchTarget
        titleIdsGeneration += 1
    }

    /// Assigns only real changes, so the same artwork isn't reloaded.
    /// Apple TV's backdrop, once found, wins over TMDB and Plex artwork.
    func setBackdrop(_ url: URL?) {
        let chosen = appleBackdropURL ?? url
        if backdropURL != chosen { backdropURL = chosen }
    }

    /// Uses Apple TV's textless backdrop from now on for this title.
    func setAppleBackdrop(_ url: URL?) {
        appleBackdropURL = url
        if let url, backdropURL != url { backdropURL = url }
    }

    func hasLoadedContent(for item: MediaItem) -> Bool {
        !isLoading && !loadHadPartialFailure && loadedContentItemId == item.id && lastLoadedItemId == item.id
    }

    struct ExternalRatings {
        struct IMDb { let score: Double?; let votes: Int? }
        struct RottenTomatoes { let critic: Int?; let audience: Int? }
        let imdb: IMDb?
        let rottenTomatoes: RottenTomatoes?
    }

    struct PlexTag: Codable { let tag: String? }
    struct PlexRole: Codable { let tag: String?; let thumb: String? }
    struct PlexGuid: Codable { let id: String? }
    struct PlexMedia: Codable {
        let id: String?  // Can be Int or String from different Plex APIs
        let width: Int?
        let height: Int?
        let duration: Int?
        let bitrate: Int?
        let videoCodec: String?
        let videoProfile: String?
        let audioChannels: Int?
        let audioCodec: String?
        let audioProfile: String?
        let container: String?
        let editionTitle: String?  // Edition title (e.g., "Director's Cut")
        let Part: [PlexPart]?
    }
    struct PlexPart: Codable {
        let id: String?  // Can be Int or String from different Plex APIs
        let size: Int?
        let key: String?
        let file: String?  // File path for edition parsing
        let Stream: [PlexStream]?
    }
    struct PlexStream: Codable {
        let id: String?  // Can be Int or String from different Plex APIs
        let streamType: Int?
        let displayTitle: String?
        let language: String?
        let languageTag: String?
    }
    struct PlexRating: Codable {
        let image: String?
        let value: Double?
        let type: String?
    }

    struct PlexMeta: Codable {
        let ratingKey: String?
        let type: String?
        let title: String?
        let summary: String?
        let year: Int?
        let contentRating: String?
        let duration: Int?
        let thumb: String?
        let art: String?
        let Guid: [PlexGuid]?
        let Genre: [PlexTag]?
        let Role: [PlexRole]?
        let Media: [PlexMedia]?
        let Collection: [PlexTag]?       // Plex collections
        let studio: String?              // Studio name

        // Ratings from Plex metadata
        let Rating: [PlexRating]?
        let rating: Double?           // IMDb fallback
        let audienceRating: Double?   // RT Audience fallback

        // Season-specific fields
        let parentRatingKey: String?     // Parent show/season
        let parentTitle: String?          // Show/season name
        let index: Int?                   // Season/episode number
        let leafCount: Int?               // Episode count
        let viewedLeafCount: Int?         // Watched count
        let key: String?                  // Children endpoint

        // Episode-specific fields
        let parentIndex: Int?             // Season number (for episodes)
        let grandparentRatingKey: String? // Show's rating key (for episodes)
        let grandparentTitle: String?     // Show title (for episodes)
        let grandparentThumb: String?     // Show poster (for episodes)
        let grandparentArt: String?       // Show backdrop (for episodes)
        let originallyAvailableAt: String? // Air date
    }

    // MARK: - Seasons / Episodes
    struct Season: Identifiable { let id: String; let title: String; let source: String; let number: Int? } // source: plex/tmdb
    struct Episode: Identifiable {
        let id: String; let title: String; let overview: String?; let image: URL?; let durationMin: Int?; let progressPct: Int?; let viewOffset: Int?; let seasonNumber: Int?; let episodeNumber: Int?
        /// Air day, when known (TMDB seasons).
        var airDate: Date? = nil
        /// Announced but not out yet.
        var isUnaired: Bool { airDate.map { $0 > Calendar.current.startOfDay(for: Date()) } ?? false }
    }

    /// The next announced episode of a show, for the strip in the hero.
    struct NextAiring: Equatable {
        let season: Int
        let number: Int
        let title: String?
        let date: Date
        let hasTime: Bool
        let isFinale: Bool
    }
    struct Extra: Identifiable { let id: String; let title: String; let image: URL?; let durationMin: Int? }
    struct Track: Identifiable { let id: String; let name: String; let language: String? }
    struct VersionDetail: Identifiable {
        struct TechnicalInfo {
            let resolution: String?
            let videoCodec: String?
            let videoProfile: String?
            let videoDisplayTitle: String?  // From video stream displayTitle
            let audioCodec: String?
            let audioChannels: Int?
            let bitrate: Int?
            let fileSizeMB: Double?
            let durationMin: Int?
            let subtitleCount: Int?
            let container: String?

            static let unknown = TechnicalInfo(
                resolution: nil, videoCodec: nil, videoProfile: nil, videoDisplayTitle: nil, audioCodec: nil,
                audioChannels: nil, bitrate: nil, fileSizeMB: nil, durationMin: nil, subtitleCount: nil, container: nil
            )

            /// Detects HDR format from video profile and displayTitle
            var hdrFormat: String? {
                let profile = (videoProfile ?? "").lowercased()
                let displayTitle = (videoDisplayTitle ?? "").lowercased()

                // Check both profile and displayTitle for Dolby Vision
                if profile.contains("dolby vision") || profile.contains("dovi") ||
                   displayTitle.contains("dolby vision") || displayTitle.contains("dovi") || displayTitle.contains(" dv") {
                    return "Dolby Vision"
                }

                // Check for HDR variants
                if profile.contains("hdr10+") || displayTitle.contains("hdr10+") {
                    return "HDR10+"
                }
                if profile.contains("hdr10") || profile.contains("hdr 10") ||
                   displayTitle.contains("hdr10") || displayTitle.contains("hdr 10") {
                    return "HDR10"
                }
                if profile.contains("hlg") || displayTitle.contains("hlg") {
                    return "HLG"
                }
                // Generic HDR detection
                if profile.contains("hdr") || displayTitle.contains("hdr") ||
                   profile.contains("main 10") || profile.contains("main10") ||
                   profile.contains("pq") || profile.contains("smpte2084") {
                    return "HDR"
                }
                return nil
            }
        }
        let id: String
        let label: String
        let technical: TechnicalInfo
        let audioTracks: [Track]
        let subtitleTracks: [Track]
        /// The file and its server, when found through "Play From".
        var copy: PlexCopy?
    }

    var activeVersionDetail: VersionDetail? {
        if let active = versions.first(where: { $0.id == activeVersionId }) { return active }
        return versions.first
    }
}
