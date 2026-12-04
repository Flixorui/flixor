//
//  StageDescribedSearch.swift
//  FlixorTV
//
//  Search by description in Search, from the Mac's SearchView and Discover:
//  text that reads like a description ("90s heist movies under 2 hours") gets
//  an offer under the keys; choosing it asks the AI for TMDB Discover filters
//  (DescribedSearch, shared with the Mac) and shows what Discover finds, with
//  "Understood as" and a chip for each filter, which removes it. The AI never
//  names titles, so everything shown is real.
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageDescribedSearchModel: ObservableObject {
    /// One removable filter.
    struct Chip: Identifiable, Equatable {
        let id: String
        let label: String
    }

    @Published private(set) var isWorking = false
    @Published private(set) var error: String?
    @Published private(set) var filters: DiscoverFilters?
    @Published private(set) var results: [TVSearchViewModel.SearchResult] = []
    @Published private(set) var isLoadingResults = false
    @Published private(set) var resultsError: String?

    private var task: Task<Void, Never>?

    /// The offer shows for text that reads like a description, as on the Mac
    /// (Discover is TMDB-only, so it follows "include TMDB in search" too).
    func offers(for query: String) -> Bool {
        AISettings.shared.isDescribeSearchActive
            && UserDefaults.standard.includeTmdbInSearch
            && filters == nil
            && DescribedSearch.looksLikeDescription(query)
    }

    var isActive: Bool { filters != nil }

    /// Turns the description into filters; on success the caller clears the query.
    func run(_ text: String, onSuccess: @escaping () -> Void) {
        guard !isWorking, !text.isEmpty else { return }
        isWorking = true
        error = nil
        task?.cancel()
        task = Task { @MainActor [weak self] in
            defer { self?.isWorking = false }
            do {
                let filters = try await DescribedSearch.filters(for: text)
                guard let self, !Task.isCancelled else { return }
                self.filters = filters
                onSuccess()
                await self.load()
            } catch {
                guard let self, !(error is CancellationError) else { return }
                self.error = error.localizedDescription
            }
        }
    }

    func clear() {
        task?.cancel()
        filters = nil
        results = []
        error = nil
        resultsError = nil
    }

    func dismissError() { error = nil }

    var prompt: String { filters?.described?.prompt ?? "" }

    /// The filters as chips: the Discover ones the description set, then the described extras.
    var chips: [Chip] {
        guard let filters else { return [] }
        var chips: [Chip] = [Chip(id: "type", label: filters.mediaType.label)]
        if let genre = filters.genreName { chips.append(Chip(id: "genre", label: genre)) }
        if filters.yearFrom != nil || filters.yearTo != nil { chips.append(Chip(id: "years", label: filters.yearLabel)) }
        if filters.minimumRating != nil { chips.append(Chip(id: "rating", label: "Rated \(filters.ratingLabel)")) }
        if filters.sort != .popular { chips.append(Chip(id: "sort", label: filters.sort.label)) }
        if let described = filters.described {
            chips += described.extraGenres.map { Chip(id: "extra.\($0.id)", label: $0.name) }
            chips += described.keywords.map { Chip(id: "keyword.\($0.id)", label: $0.name.capitalized) }
            chips += described.excludedGenres.map { Chip(id: "not.\($0.id)", label: "Not \($0.name)") }
            if let runtime = described.runtimeLabel { chips.append(Chip(id: "runtime", label: runtime)) }
            if let language = described.languageLabel { chips.append(Chip(id: "language", label: language)) }
            if let cert = described.maxCertification, filters.mediaType == .movie { chips.append(Chip(id: "cert", label: "Rated \(cert) or lower")) }
        }
        return chips
    }

    /// Removes a chip's filter (the type chip switches between movies and TV), then searches again.
    func remove(_ chip: Chip) {
        guard var filters else { return }
        let parts = chip.id.split(separator: ".")
        let number = parts.count > 1 ? Int(parts[1]) : nil
        switch parts.first.map(String.init) ?? "" {
        case "type":
            filters.mediaType = filters.mediaType == .movie ? .tv : .movie
            filters.genreId = nil
            filters.genreName = nil
            filters.described?.extraGenres = []
            filters.described?.excludedGenres = []
        case "genre": filters.genreId = nil; filters.genreName = nil
        case "years": filters.yearFrom = nil; filters.yearTo = nil
        case "rating": filters.minimumRating = nil
        case "sort": filters.sort = .popular
        case "extra": filters.described?.extraGenres.removeAll { $0.id == number }
        case "keyword": filters.described?.keywords.removeAll { $0.id == number }
        case "not": filters.described?.excludedGenres.removeAll { $0.id == number }
        case "runtime": filters.described?.minRuntime = nil; filters.described?.maxRuntime = nil
        case "language": filters.described?.originalLanguage = nil
        case "cert": filters.described?.maxCertification = nil
        default: break
        }
        self.filters = filters
        Task { await load() }
    }

    private func load() async {
        guard let filters else { return }
        isLoadingResults = true
        resultsError = nil
        defer { isLoadingResults = false }
        let tmdb = FlixorCore.shared.tmdb
        var media: [TMDBMedia] = []
        do {
            for page in 1...2 {
                let response = try await tmdb.discover(filters.query(page: page))
                media += response.results
                if response.results.count < 20 { break }
            }
        } catch {
            resultsError = "Couldn't reach TMDB: \(error.localizedDescription)"
        }
        guard filters == self.filters else { return }
        let isTV = filters.mediaType == .tv
        var seen = Set<Int>()
        results = media.filter { seen.insert($0.id).inserted }.map { m in
            TVSearchViewModel.SearchResult(
                id: "tmdb:\(isTV ? "tv" : "movie"):\(m.id)",
                title: m.title ?? m.name ?? "",
                type: isTV ? .tv : .movie,
                imageURL: TMDBImageURL.url(m.posterPath, size: .w500),
                logoURL: nil,
                year: (m.releaseDate ?? m.firstAirDate).map { String($0.prefix(4)) }.flatMap { $0.isEmpty ? nil : $0 },
                overview: m.overview,
                available: false,
                genreIds: m.genreIds ?? [],
                editionTitle: nil,
                rawThumbPath: nil,
                rawArtPath: TMDBImageURL.url(m.backdropPath, size: .w780)?.absoluteString
            )
        }
    }
}

// MARK: - Views

/// "✦ Find titles that match this description" under the keys.
struct StageDescribeOffer: View {
    let isWorking: Bool
    let error: String?
    let focused: Bool
    let width: CGFloat
    let nudge: EdgeNudge?
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        HStack(spacing: 18) {
            if isWorking {
                ProgressView().tint(focused ? .black : .white)
            } else {
                Image(systemName: error == nil ? "sparkles" : "exclamationmark.triangle.fill")
                    .font(.stage(26, .semibold))
                    .foregroundStyle(focused ? Color(hex: 0x5B21B6) : (error == nil ? stageAskTint : theme.warning))
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(isWorking ? "Working out what you're after…" : "Find titles that match this description")
                    .font(.stage(25, .semibold))
                Text(error ?? "Turns it into Discover filters you can change")
                    .font(.stage(20, .medium))
                    .opacity(0.7)
                    .lineLimit(1)
            }
            Spacer(minLength: 12)
            Image(systemName: "arrow.right").font(.stage(22, .semibold)).opacity(0.7)
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textPrimary)
        .padding(.horizontal, 28)
        .frame(width: width, height: 84)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(focused ? Color.white : stageAskTint.opacity(0.10)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(stageAskTint.opacity(focused ? 0 : 0.35), lineWidth: 1.5))
        .scaleEffect(focused ? 1.012 : 1)
        .edgeNudge(nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }
}

/// "✦ Understood as “…”", Clear, and the filters as chips.
struct StageDescribedHeader: View {
    let prompt: String
    let chips: [StageDescribedSearchModel.Chip]
    let focusedRow: String?
    let focusedColumn: Int
    let width: CGFloat
    let nudge: EdgeNudge?
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                Image(systemName: "sparkles").font(.stage(22, .semibold)).foregroundStyle(stageAskTint)
                Text("Understood as").font(.stage(22, .semibold)).foregroundStyle(theme.textSecondary)
                Text("“\(prompt)”").font(.stage(22, .medium)).foregroundStyle(theme.textPrimary).lineLimit(1)
                Spacer(minLength: 12)
                StageAskChip(title: "Clear", focused: focusedRow == StageSearchController.RowID.describedClear, nudge: nudge)
            }
            HStack(spacing: 12) {
                ForEach(Array(chips.enumerated()), id: \.element.id) { index, chip in
                    let focused = focusedRow == StageSearchController.RowID.describedChips && focusedColumn == index
                    HStack(spacing: 10) {
                        Text(chip.label).font(.stage(21, .semibold))
                        Image(systemName: chip.id == "type" ? "arrow.left.arrow.right" : "xmark").font(.stage(15, .bold)).opacity(0.7)
                    }
                    .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
                    .padding(.horizontal, 20)
                    .frame(height: 50)
                    .background(Capsule().fill(focused ? Color.white : stageAskTint.opacity(0.16)))
                    .overlay(Capsule().strokeBorder(stageAskTint.opacity(focused ? 0 : 0.4), lineWidth: 1.5))
                    .scaleEffect(focused ? 1.05 : 1)
                    .edgeNudge(nudge, active: focused)
                    .animation(StageMotion.focusSpring, value: focused)
                }
            }
            .frame(width: width, alignment: .leading)
        }
        .frame(width: width, alignment: .leading)
    }
}
