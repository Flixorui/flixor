//
//  TVLibraryViewModel.swift
//  FlixorTV
//
//  View model powering the Library / Browse experience for tvOS.
//

import Foundation
import SwiftUI
import FlixorKit

@MainActor
final class TVLibraryViewModel: ObservableObject {
    // MARK: - Types

    enum SortOption: String, CaseIterable, Identifiable {
        case dateAddedDesc
        case dateAddedAsc
        case titleAsc
        case titleDesc
        case yearDesc
        case yearAsc
        case ratingDesc
        case ratingAsc

        var id: String { rawValue }

        var label: String {
            switch self {
            case .dateAddedDesc: return "Date Added • Newest"
            case .dateAddedAsc: return "Date Added • Oldest"
            case .titleAsc: return "Title • A-Z"
            case .titleDesc: return "Title • Z-A"
            case .yearDesc: return "Release Year • Newest"
            case .yearAsc: return "Release Year • Oldest"
            case .ratingDesc: return "Rating • High to Low"
            case .ratingAsc: return "Rating • Low to High"
            }
        }

        var apiParameter: String {
            switch self {
            case .dateAddedDesc: return "addedAt:desc"
            case .dateAddedAsc: return "addedAt"
            case .titleAsc: return "titleSort"
            case .titleDesc: return "titleSort:desc"
            case .yearDesc: return "year:desc"
            case .yearAsc: return "year"
            case .ratingDesc: return "rating:desc"
            case .ratingAsc: return "rating"
            }
        }
    }

    enum ContentTab: Int, CaseIterable, Identifiable {
        case library
        case collections

        var id: Int { rawValue }

        var title: String {
            switch self {
            case .library: return "Library"
            case .collections: return "Collections"
            }
        }
    }

    enum ViewMode: String, CaseIterable, Identifiable {
        case grid
        case list

        var id: String { rawValue }
    }

    struct LibrarySectionSummary: Identifiable, Equatable {
        enum Kind: String {
            case movie
            case show
            case other
        }

        let id: String
        let title: String
        let kind: Kind
    }

    struct LibraryEntry: Identifiable {
        let id: String
        let media: MediaItem
        let rating: Double?
        let year: Int?
    }

    struct CollectionEntry: Identifiable {
        let id: String
        let title: String
        let artwork: URL?
        let count: Int
    }

    struct FilterOption: Identifiable, Equatable {
        let id: String
        let label: String
        let value: String
    }

    // MARK: - Published State

    @Published private(set) var sections: [LibrarySectionSummary] = []
    @Published var activeSection: LibrarySectionSummary? {
        didSet {
            guard activeSection?.id != oldValue?.id else { return }
            Task { await reloadCurrentSection(clearFilters: true) }
        }
    }

    @Published var sort: SortOption = .dateAddedDesc {
        didSet { applyFilters() }
    }

    @Published var viewMode: ViewMode = .grid

    @Published var contentTab: ContentTab = .library {
        didSet {
            guard contentTab == .collections else { return }
            Task { await loadCollectionsIfNeeded() }
        }
    }

    @Published var searchQuery: String = "" {
        didSet { applyFilters() }
    }

    @Published private(set) var items: [LibraryEntry] = []
    @Published private(set) var visibleItems: [LibraryEntry] = []
    @Published private(set) var collections: [CollectionEntry] = []

    @Published private(set) var genres: [FilterOption] = []
    @Published private(set) var years: [FilterOption] = []
    @Published private(set) var selectedGenre: FilterOption?
    @Published private(set) var selectedYear: FilterOption?

    @Published var isLoading: Bool = false
    @Published var isLoadingMore: Bool = false
    @Published var isLoadingCollections: Bool = false
    @Published var hasMore: Bool = false
    @Published var errorMessage: String?
    @Published private(set) var currentUltraBlurColors: UltraBlurColors?
    @Published private(set) var activeCollectionTitle: String?

    // MARK: - Private

    private let api = APIClient.shared
    private let pageSize = 50
    private var offsets: [String: Int] = [:]
    private var totals: [String: Int] = [:]
    private var sectionsLoaded = false
    private var collectionsCache: [String: [CollectionEntry]] = [:]
    private var ultraBlurCache: [String: UltraBlurColors] = [:]
    private var ultraBlurTask: Task<Void, Never>?

    // MARK: - Public API

    func loadIfNeeded(preferredKind: LibrarySectionSummary.Kind? = nil) async {
        guard !sectionsLoaded else { return }
        do {
            try await fetchSections()
            sectionsLoaded = true

            // Auto-select section based on preferred kind (from tab navigation)
            if let kind = preferredKind {
                if let section = sections.first(where: { $0.kind == kind }) {
                    activeSection = section
                } else if let first = sections.first {
                    activeSection = first
                }
            } else if activeSection == nil, let first = sections.first {
                activeSection = first
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func selectSection(_ section: LibrarySectionSummary) {
        activeSection = section
    }

    /// Total titles in the active section for the current filters, once the
    /// server has reported it (the Mac's `activeTotal`).
    var activeTotal: Int? {
        activeSection.flatMap { totals[$0.id] }
    }

    func updateGenre(_ option: FilterOption?) {
        guard selectedGenre?.id != option?.id else {
            return
        }
        selectedGenre = option
        Task { await reloadCurrentSection() }
    }

    func updateYear(_ option: FilterOption?) {
        guard selectedYear?.id != option?.id else {
            return
        }
        selectedYear = option
        Task { await reloadCurrentSection() }
    }

    func clearFilters() {
        updateGenre(nil)
        updateYear(nil)
    }

    func loadMoreIfNeeded(currentItem item: LibraryEntry) {
        guard contentTab == .library,
              hasMore,
              !isLoading,
              !isLoadingMore,
              let index = visibleItems.firstIndex(where: { $0.id == item.id }) else {
            return
        }

        let thresholdIndex = visibleItems.index(visibleItems.endIndex, offsetBy: -5, limitedBy: visibleItems.startIndex) ?? visibleItems.startIndex
        if index >= thresholdIndex {
            Task { await fetchItems(reset: false) }
        }
    }

    func retry() async {
        errorMessage = nil
        sectionsLoaded = false
        selectedGenre = nil
        selectedYear = nil
        activeCollectionTitle = nil
        await loadIfNeeded()
    }

    func openCollection(_ collection: CollectionEntry) async {
        guard FlixorCore.shared.plexServer != nil else {
            errorMessage = "No active Plex server connected."
            return
        }

        isLoading = true
        defer { isLoading = false }

        do {
            // The collection's key says which server it is on.
            let items = try await APIClient.shared.plexCollectionItems(keys: [collection.id], size: 200)
            let mapped = items.map { mapPlexMedia($0) }
            self.items = mapped
            self.visibleItems = mapped
            self.hasMore = false
            self.activeCollectionTitle = collection.title
            self.contentTab = .library
        } catch {
            errorMessage = "Unable to open collection: \(error.localizedDescription)"
        }
    }

    // MARK: - Data Loading

    private func fetchSections() async throws {
        struct LibraryResponse: Codable {
            let key: String
            let title: String
            let type: String
        }

        let libs: [LibraryResponse] = try await api.get("/api/plex/libraries")
        let mapped = libs.map { lib -> LibrarySectionSummary in
            let kind: LibrarySectionSummary.Kind
            switch lib.type {
            case "movie": kind = .movie
            case "show": kind = .show
            default: kind = .other
            }
            return LibrarySectionSummary(id: lib.key, title: lib.title, kind: kind)
        }
        sections = mapped.filter { $0.kind != .other }
        if sections.isEmpty {
            errorMessage = "No Plex libraries available. Connect a Plex server in Settings."
        }
    }

    private func reloadCurrentSection(clearFilters: Bool = false) async {
        guard let section = activeSection else { return }
        isLoading = true
        activeCollectionTitle = nil
        items = []
        visibleItems = []
        offsets[section.id] = 0
        totals[section.id] = nil
        clearCollectionCacheIfNeeded(for: section)

        if clearFilters {
            await fetchFacets(for: section)
        }

        await fetchItems(reset: true)
        if contentTab == .collections {
            await loadCollectionsIfNeeded()
        }
    }

    private func fetchFacets(for section: LibrarySectionSummary) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.fetchGenres(for: section) }
            group.addTask { await self.fetchYears(for: section) }
        }
    }

    private func fetchGenres(for section: LibrarySectionSummary) async {
        struct DirectoryEntry: Codable {
            let key: String?
            let title: String?
        }
        struct DirectoryContainer: Codable {
            let Directory: [DirectoryEntry]?
        }
        struct DirectoryResponse: Codable {
            let MediaContainer: DirectoryContainer?
            let Directory: [DirectoryEntry]?
        }

        do {
            let response: DirectoryResponse = try await api.get("/api/plex/library/\(section.id)/genre")
            let dirs = response.MediaContainer?.Directory ?? response.Directory ?? []
            genres = dirs.compactMap {
                guard let key = $0.key, let title = $0.title else { return nil }
                return FilterOption(id: key, label: title, value: key)
            }.sorted { $0.label < $1.label }
            selectedGenre = nil
        } catch {
            genres = []
        }
    }

    private func fetchYears(for section: LibrarySectionSummary) async {
        struct DirectoryEntry: Codable {
            let key: String?
            let title: String?
        }
        struct DirectoryContainer: Codable {
            let Directory: [DirectoryEntry]?
        }
        struct DirectoryResponse: Codable {
            let MediaContainer: DirectoryContainer?
            let Directory: [DirectoryEntry]?
        }

        do {
            let response: DirectoryResponse = try await api.get("/api/plex/library/\(section.id)/year")
            let dirs = response.MediaContainer?.Directory ?? response.Directory ?? []
            years = dirs.compactMap {
                guard let key = $0.key, let title = $0.title else { return nil }
                return FilterOption(id: key, label: title, value: key)
            }
            .sorted { ($0.value) > ($1.value) }
            selectedYear = nil
        } catch {
            years = []
        }
    }

    func fetchItems(reset: Bool) async {
        guard let section = activeSection else { return }

        if reset {
            isLoading = true
        } else {
            guard hasMore, !isLoadingMore else { return }
            isLoadingMore = true
        }

        struct Response: Codable {
            let size: Int?
            let totalSize: Int?
            let offset: Int?
            let Metadata: [MediaItemFull]?
        }

        let offset = reset ? 0 : (offsets[section.id] ?? 0)

        var queryItems: [URLQueryItem] = [
            URLQueryItem(name: "offset", value: "\(offset)"),
            URLQueryItem(name: "limit", value: "\(pageSize)"),
            URLQueryItem(name: "sort", value: sort.apiParameter)
        ]

        if let genre = selectedGenre?.value {
            queryItems.append(URLQueryItem(name: "genre", value: genre))
        }
        if let year = selectedYear?.value {
            queryItems.append(URLQueryItem(name: "year", value: year))
        }

        do {
            let response: Response = try await api.get("/api/plex/library/\(section.id)/all", queryItems: queryItems)
            let metadata = response.Metadata ?? []
            let mapped = metadata.map { mapMedia($0) }

            if reset {
                items = mapped
                offsets[section.id] = mapped.count
            } else {
                items.append(contentsOf: mapped)
                offsets[section.id] = (offsets[section.id] ?? 0) + mapped.count
            }

            let total = response.totalSize ?? response.size ?? ((offsets[section.id] ?? 0) + max(0, mapped.count))
            totals[section.id] = total
            hasMore = (offsets[section.id] ?? 0) < total
            applyFilters()
        } catch {
            errorMessage = error.localizedDescription
        }

        isLoading = false
        isLoadingMore = false
    }

    private func mapMedia(_ metadata: MediaItemFull) -> LibraryEntry {
        var media = metadata.toMediaItem()

        // Ensure unique id includes library ratingKey prefix
        if !PlexRef.isPlex(media.id) {
            media = MediaItem(
                id: PlexRef.id(ratingKey: media.id),
                title: media.title,
                type: media.type,
                thumb: media.thumb,
                art: media.art,
                year: media.year,
                rating: media.rating,
                duration: media.duration,
                viewOffset: media.viewOffset,
                summary: media.summary,
                grandparentTitle: media.grandparentTitle,
                grandparentThumb: media.grandparentThumb,
                grandparentArt: media.grandparentArt,
                parentIndex: media.parentIndex,
                index: media.index,
                parentRatingKey: media.parentRatingKey,
                parentTitle: media.parentTitle,
                leafCount: media.leafCount,
                viewedLeafCount: media.viewedLeafCount
            )
        }

        return LibraryEntry(
            id: media.id,
            media: media,
            rating: metadata.rating,
            year: metadata.year
        )
    }

    private func mapPlexMedia(_ metadata: FlixorKit.PlexMediaItem) -> LibraryEntry {
        let baseId = metadata.ratingKey ?? metadata.key ?? UUID().uuidString
        let prefixedId = PlexRef.prefixed(baseId)
        let media = MediaItem(
            id: prefixedId,
            title: metadata.title ?? "Unknown",
            type: metadata.type ?? "movie",
            thumb: metadata.thumb,
            art: metadata.art,
            year: metadata.year,
            rating: metadata.rating,
            duration: metadata.duration,
            viewOffset: metadata.viewOffset,
            summary: metadata.summary,
            grandparentTitle: metadata.grandparentTitle,
            grandparentThumb: metadata.grandparentThumb,
            grandparentArt: metadata.grandparentArt,
            parentIndex: metadata.parentIndex,
            index: metadata.index,
            parentRatingKey: metadata.parentRatingKey,
            parentTitle: metadata.parentTitle,
            leafCount: metadata.leafCount,
            viewedLeafCount: metadata.viewedLeafCount
        )
        return LibraryEntry(id: media.id, media: media, rating: nil, year: media.year)
    }

    private func applyFilters() {
        var output = items

        if !searchQuery.trimmingCharacters(in: .whitespaces).isEmpty {
            let term = searchQuery.lowercased()
            output = output.filter { entry in
                entry.media.title.lowercased().contains(term)
                || entry.media.summary?.lowercased().contains(term) == true
            }
        }

        output.sort { lhs, rhs in
            switch sort {
            case .dateAddedDesc, .dateAddedAsc:
                // API handles date sorting, keep current order
                return false
            case .titleAsc:
                return lhs.media.title.localizedCaseInsensitiveCompare(rhs.media.title) == .orderedAscending
            case .titleDesc:
                return lhs.media.title.localizedCaseInsensitiveCompare(rhs.media.title) == .orderedDescending
            case .yearDesc:
                return (lhs.year ?? 0) > (rhs.year ?? 0)
            case .yearAsc:
                return (lhs.year ?? 0) < (rhs.year ?? 0)
            case .ratingDesc:
                return (lhs.rating ?? -Double.infinity) > (rhs.rating ?? -Double.infinity)
            case .ratingAsc:
                return (lhs.rating ?? Double.infinity) < (rhs.rating ?? Double.infinity)
            }
        }

        visibleItems = output
    }

    // MARK: - Collections

    private func loadCollectionsIfNeeded() async {
        guard let section = activeSection else { return }
        if let cached = collectionsCache[section.id] {
            collections = cached
            return
        }
        await fetchCollections(for: section)
    }

    private func fetchCollections(for section: LibrarySectionSummary) async {
        struct Response: Codable {
            struct Container: Codable { let Metadata: [Metadata]? }
            struct Metadata: Codable {
                let ratingKey: String?
                let title: String?
                let thumb: String?
                let composite: String?
                let childCount: Int?
            }
            let MediaContainer: Container?
            let Metadata: [Metadata]?
        }

        isLoadingCollections = true
        defer { isLoadingCollections = false }

        do {
            let response: Response = try await api.get("/api/plex/library/\(section.id)/collections")
            let metadata = response.MediaContainer?.Metadata ?? response.Metadata ?? []
            let mapped: [CollectionEntry] = metadata.compactMap { entry in
                guard let id = entry.ratingKey, let title = entry.title else { return nil }
                let artPath = entry.composite ?? entry.thumb
                let url = ImageService.shared.plexImageURL(path: artPath, width: 600, height: 360)
                return CollectionEntry(
                    id: id,
                    title: title,
                    artwork: url,
                    count: entry.childCount ?? 0
                )
            }
            collectionsCache[section.id] = mapped
            collections = mapped
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func clearCollectionCacheIfNeeded(for section: LibrarySectionSummary) {
        guard contentTab == .collections else { return }
        collections = collectionsCache[section.id] ?? []
    }

    // MARK: - UltraBlur Colors

    func fetchUltraBlurColors(for item: MediaItem) async {
        if let cached = ultraBlurCache[item.id] {
            currentUltraBlurColors = cached
            return
        }

        let resolvedURL = ImageService.shared.artURL(for: item, width: 1920, height: 1080)?.absoluteString
            ?? ImageService.shared.thumbURL(for: item, width: 1920, height: 1080)?.absoluteString

        guard let resolvedURL else { return }
        ultraBlurTask?.cancel()
        ultraBlurTask = Task { @MainActor [weak self] in
            guard let self else { return }
            guard !Task.isCancelled else { return }
            if let colors = try? await api.getUltraBlurColors(imageUrl: resolvedURL) {
                guard !Task.isCancelled else { return }
                ultraBlurCache[item.id] = colors
                currentUltraBlurColors = colors
            }
        }
    }
}
