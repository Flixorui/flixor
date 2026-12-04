//
//  StageAddonSearch.swift
//  FlixorTV
//
//  "Search Addon Catalogs" (Settings > Stremio, the Mac's
//  `stremioCatalogSearchEnabled`): Search also asks every installed Stremio
//  catalog that supports search, and shows the hits as "From Your Addons"
//  after the Plex row, as the Mac's SearchViewModel does. Hits are mapped to
//  TMDB where possible (StageCatalogMapper), so Details opens normally.
//

import Combine
import FlixorKit
import Foundation

@MainActor
final class StageAddonSearch: ObservableObject {
    @Published private(set) var results: [TVSearchViewModel.SearchResult] = []
    @Published private(set) var isSearching = false

    private var task: Task<Void, Never>?
    private var cancellable: AnyCancellable?
    private var lastQuery = ""
    /// Installing or removing an addon searches again.
    private lazy var addonsChanged: AnyCancellable = StageStremioSettingsModel.shared.objectWillChange
        .debounce(for: .milliseconds(800), scheduler: RunLoop.main)
        .sink { [weak self] _ in guard let self else { return }; self.search(self.lastQuery) }

    func follow(_ query: Published<String>.Publisher) {
        cancellable = query
            .debounce(for: .milliseconds(450), scheduler: RunLoop.main)
            .sink { [weak self] text in self?.search(text) }
    }

    private func search(_ text: String) {
        _ = addonsChanged
        lastQuery = text
        task?.cancel()
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UserDefaults.standard.stremioCatalogSearchEnabled, !query.isEmpty else {
            results = []
            isSearching = false
            return
        }
        isSearching = true
        task = Task { @MainActor [weak self] in
            let previews = await StremioService.shared.searchCatalogs(query: query)
            let items = previews.isEmpty ? [] : await StageCatalogMapper.shared.mediaItems(from: previews)
            guard let self, !Task.isCancelled else { return }
            self.results = items.map { item in
                TVSearchViewModel.SearchResult(
                    id: item.id, title: item.title, type: item.type == "movie" ? .movie : .tv,
                    imageURL: item.thumb.flatMap { URL(string: $0) }, logoURL: nil,
                    year: item.year.map(String.init), overview: item.summary, available: false,
                    genreIds: [], editionTitle: nil, rawThumbPath: nil, rawArtPath: item.art
                )
            }
            self.isSearching = false
        }
    }
}
