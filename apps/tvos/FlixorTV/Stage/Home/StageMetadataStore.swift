//
//  StageMetadataStore.swift
//  FlixorTV
//
//  What the stage shows for a title: logo, textless backdrop, synopsis, genres.
//  Same rules as the Mac hero (`HeroCarouselMetadataStore`):
//  - an episode or season presents its series;
//  - the title is matched to TMDB (Plex GUID, or the id of a TMDB list entry);
//  - logo: English first, else the first one;
//  - backdrop: the best-rated textless one, since the logo goes on top;
//  - genres and synopsis from TMDB when the item has none.
//  Results are cached per TMDB title, so every episode of a show shares one lookup.
//

import FlixorKit
import SwiftUI

struct StageDetails: Equatable {
    var logoURL: URL?
    var backdropURL: URL?
    var summary: String?
    var year: Int?
    var rating: Double?
    var runtimeMinutes: Int?
    var seasons: Int?
    var genres: [String] = []
}

@MainActor
final class StageMetadataStore: ObservableObject {
    @Published private(set) var details: [String: StageDetails] = [:]
    private var requested: Set<String> = []
    private var byTitle: [String: StageDetails] = [:]
    private var inFlight: [String: Task<StageDetails, Never>] = [:]

    func details(for item: MediaItem) -> StageDetails? { details[item.id] }

    /// Resolves a title once. Safe to call for every card that gets focus or is about to.
    func load(for item: MediaItem, using viewModel: TVHomeViewModel) {
        guard !requested.contains(item.id) else { return }
        requested.insert(item.id)
        Task { [weak self] in
            guard let self,
                  let reference = try? await viewModel.resolveTMDBIdentityForPreview(for: item) else { return }
            let key = "\(reference.mediaType):\(reference.id)"
            if let cached = self.byTitle[key] {
                self.details[item.id] = cached
                return
            }
            let task = self.inFlight[key] ?? Task { await Self.fetch(mediaType: reference.mediaType, id: reference.id) }
            self.inFlight[key] = task
            let result = await task.value
            self.inFlight[key] = nil
            self.byTitle[key] = result
            self.details[item.id] = result
        }
    }

    private static func fetch(mediaType: String, id: Int) async -> StageDetails {
        var result = StageDetails()
        let tmdb = FlixorCore.shared.tmdb

        async let imagesRequest = try? tmdb.getImages(mediaType: mediaType, id: id)
        if mediaType == "tv" {
            if let show = try? await tmdb.getTVDetails(id: id) {
                result.summary = show.overview
                result.year = show.firstAirDate.flatMap { Int($0.prefix(4)) }
                result.rating = show.voteAverage
                result.seasons = show.numberOfSeasons
                result.genres = show.genres.prefix(3).map(\.name)
            }
        } else if let movie = try? await tmdb.getMovieDetails(id: id) {
            result.summary = movie.overview
            result.year = movie.releaseDate.flatMap { Int($0.prefix(4)) }
            result.rating = movie.voteAverage
            result.runtimeMinutes = movie.runtime
            result.genres = movie.genres.prefix(3).map(\.name)
        }

        if let images = await imagesRequest {
            func best(_ list: [FlixorKit.TMDBImage]) -> FlixorKit.TMDBImage? {
                list.max { ($0.voteAverage ?? 0) < ($1.voteAverage ?? 0) }
            }
            let textless = images.backdrops.filter { ($0.iso6391 ?? "").isEmpty }
            if let path = (best(textless) ?? best(images.backdrops))?.filePath {
                result.backdropURL = URL(string: "https://image.tmdb.org/t/p/w1280\(path)")
            }
            let logos = images.logos.filter { !($0.filePath ?? "").hasSuffix(".svg") }
            if let path = (logos.first { $0.iso6391 == "en" } ?? logos.first)?.filePath {
                result.logoURL = URL(string: "https://image.tmdb.org/t/p/w500\(path)")
            }
        }
        return result
    }
}
