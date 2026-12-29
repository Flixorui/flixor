//
//  StageDetailsSpoken.swift
//  FlixorTV
//
//  What VoiceOver says on worker details' screens (StageSpeaking): Details
//  and its sheets, the Person page, the physical collection, the edition page
//  and Upcoming. Name first, then value or state, then position; nothing
//  sensitive and no test place strings.
//

import FlixorKit
import SwiftUI

// MARK: - Details

extension StageDetailsController: StageSpeaking {
    var spokenFocus: String? {
        guard let row = board.currentRow else { return title }
        let column = board.currentColumn
        let section = enteredSection ? focusedSection?.title : nil
        let item: String?
        switch row.id {
        case RowID.actions: item = spokenAction(column)
        case RowID.tabs:
            let keys = availableSectionKeys
            guard keys.indices.contains(column) else { return nil }
            return StageSpoken.join([keys[column].tabLabel, "tab", keys[column] == selectedTab ? "selected" : nil, StageSpoken.position(column, of: keys.count)])
        case RowID.seasons: item = spokenSeason(column)
        case RowID.episodes: item = spokenEpisode(column)
        case RowID.cast:
            guard people.indices.contains(column) else { return nil }
            item = StageSpoken.join([people[column].name, people[column].role, StageSpoken.position(column, of: people.count)])
        case RowID.related: item = spokenCard(viewModel.related, column)
        case RowID.similar: item = spokenCard(viewModel.similar, column)
        case RowID.collection:
            let parts = extras.collection?.parts ?? []
            guard parts.indices.contains(column) else { return nil }
            let part = parts[column]
            item = StageSpoken.join([part.title ?? part.name, part.releaseDate.map { String($0.prefix(4)) },
                                     part.id == tmdbNumber ? "this movie" : nil, StageSpoken.position(column, of: parts.count)])
        case RowID.trailers:
            let trailers = allTrailers
            guard trailers.indices.contains(column) else { return nil }
            let trailer = trailers[column]
            item = StageSpoken.join([trailer.name, trailer.name == trailer.type ? nil : trailer.type,
                                     trailer.site.lowercased() == "youtube" ? nil : trailer.site, StageSpoken.position(column, of: trailers.count)])
        case RowID.whereToWatch: item = spokenWhereToWatch
        case RowID.physical:
            guard extras.editions.indices.contains(column) else { return nil }
            let edition = extras.editions[column]
            item = StageSpoken.join([edition.editionName, edition.formatName, edition.country?.name ?? edition.country?.code,
                                     edition.releaseDateText, StageSpoken.position(column, of: extras.editions.count)])
        case RowID.guidance: item = spokenGuidance(column)
        case RowID.comments: item = spokenComment(column)
        case RowID.about:
            item = StageSpoken.join([viewModel.tagline, overview])
        default: item = nil
        }
        return StageSpoken.join([section, item])
    }

    private func spokenAction(_ index: Int) -> String? {
        let list = actions
        guard list.indices.contains(index) else { return nil }
        let name: String
        switch list[index] {
        case .play: name = playTitle
        case .myList: name = isInMyList ? "My List, added" : "My List, not added"
        case .watched: name = viewModel.isWatchedState ? "Watched" : "Mark Watched"
        case .trailer: name = "Trailer"
        case .request: name = requestTitle
        case .sources: name = "Sources"
        case .copies: name = "Play From, \(viewModel.preferredCopy?.serverName ?? "")"
        case .catchUp: name = "Catch Up"
        case .ask: name = "Ask Flixor"
        }
        return StageSpoken.join([name, "button", StageSpoken.position(index, of: list.count)])
    }

    private func spokenSeason(_ index: Int) -> String? {
        guard viewModel.seasons.indices.contains(index) else { return nil }
        let season = viewModel.seasons[index]
        let count = seasonNumber(at: index).flatMap { extras.seasonArt[$0]?.episodeCount }
        return StageSpoken.join([season.title, count.map { $0 == 1 ? "1 episode" : "\($0) episodes" },
                                 viewModel.selectedSeasonKey == season.id ? "selected" : nil,
                                 StageSpoken.position(index, of: viewModel.seasons.count)])
    }

    /// "Episode 3, Holly, Jolly, 51 minutes, half watched, 3 of 8". The title
    /// and description stay hidden while spoilers are hidden and it isn't watched.
    private func spokenEpisode(_ index: Int) -> String? {
        guard viewModel.episodes.indices.contains(index) else { return nil }
        let episode = viewModel.episodes[index]
        let watched = episode.isWatched || localWatched.isEpisodeWatched(season: selectedSeasonNumber, episode: index + 1)
        let state: String? = watched ? "watched" : ((episode.progressPct ?? 0) > 0 ? "half watched" : nil)
        return StageSpoken.join([
            "Episode \(index + 1)",
            episode.title,
            episode.durationMin.map { $0 == 1 ? "1 minute" : "\($0) minutes" },
            extras.episodeRatings[index + 1].map { String(format: "rated %.1f", $0) },
            state,
            StageSpoken.position(index, of: viewModel.episodes.count),
        ])
    }

    private func spokenCard(_ items: [MediaItem], _ index: Int) -> String? {
        guard items.indices.contains(index) else { return nil }
        let item = items[index]
        return StageSpoken.join([item.title, item.year.map(String.init), StageSpoken.position(index, of: items.count)])
    }

    private var spokenWhereToWatch: String? {
        guard let content = extras.whereToWatch else { return nil }
        func line(_ label: String, _ stores: [WhereToWatch.Store]) -> String? {
            guard !stores.isEmpty else { return nil }
            return "\(label): " + stores.map { [$0.name, $0.priceText].compactMap { $0 }.joined(separator: " ") }.joined(separator: ", ")
        }
        return StageSpoken.join(["United States"] + content.specs.map(\.title) + [line("Stream", content.stream), line("Rent", content.rent), line("Buy", content.buy)])
    }

    private func spokenGuidance(_ index: Int) -> String? {
        let cards = extras.guidance.cards
        guard cards.indices.contains(index) else { return nil }
        let text: String
        switch cards[index] {
        case .certificate(let certificate):
            text = StageSpoken.join(["Age rating \(certificate.rating)", certificate.reason])
        case .commonSense(let guidance):
            text = StageSpoken.join(["Common Sense Media", guidance.recommendedAge.map { "age \($0) and up" }])
        case .imdb(let category):
            text = StageSpoken.join([category.label ?? category.category, category.severityLabel ?? category.severity, "IMDb parents guide"])
        }
        return StageSpoken.join([text, StageSpoken.position(index, of: cards.count)])
    }

    private func spokenComment(_ index: Int) -> String? {
        switch extras.commentsPhase {
        case .loading: return "Loading comments"
        case .empty: return "No comments yet"
        case .failed(let message): return "\(message), select to try again"
        case .idle: return nil
        case .loaded:
            guard extras.comments.indices.contains(index) else { return nil }
            let comment = extras.comments[index]
            let name = comment.user?.name.flatMap { $0.isEmpty ? nil : $0 } ?? comment.user?.username ?? "Trakt user"
            return StageSpoken.join([
                "Comment by \(name)",
                comment.userRating.map { "rated \($0) of 10" },
                comment.spoiler ? "contains spoilers, select to read"
                    : String(comment.comment.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(300)),
                StageSpoken.position(index, of: extras.comments.count),
            ])
        }
    }
}

// MARK: - Section order sheet

extension StageDetailsOrderController: StageSpeaking {
    var spokenFocus: String? {
        guard !isOnReset else { return "Reset to Defaults, button" }
        guard store.sections.indices.contains(index) else { return nil }
        let key = store.sections[index].key
        return StageSpoken.join([key.title, StageSettingsController.isShown(key) ? nil : "hidden",
                                 grabbed ? "carrying" : nil, StageSpoken.position(index, of: store.sections.count)])
    }
}

// MARK: - Reader sheet

extension StageReaderSheetController: StageSpeaking {
    var spokenFocus: String? {
        guard paragraphs.indices.contains(index) else { return title }
        let paragraph = paragraphs[index]
        let text = paragraph.isSpoiler && !revealed ? "Spoiler, select to show" : paragraph.text
        // The heading with the first paragraph, then each paragraph on its own.
        return index == 0 ? StageSpoken.join([title, subtitle, text]) : text
    }
}

// MARK: - Person

extension StagePersonController: StageSpeaking {
    var spokenFocus: String? {
        guard let row = board.currentRow else { return displayName }
        let column = board.currentColumn
        if row.id == Self.knownForRow {
            guard knownFor.indices.contains(column) else { return nil }
            let credit = knownFor[column]
            return StageSpoken.join([column == 0 ? "Known for" : nil, credit.item.title, credit.subtitle, StageSpoken.position(column, of: knownFor.count)])
        }
        if let line = StageChipGrid.focusedLine(board) {
            let index = line * Self.columns + column
            guard credits.indices.contains(index) else { return nil }
            return StageSpoken.join([credits[index].item.title, credits[index].subtitle, StageSpoken.position(index, of: credits.count)])
        }
        let chips = self.chips
        guard chips.indices.contains(column) else { return nil }
        let chip = chips[column]
        let words = chip.title.replacingOccurrences(of: "  ", with: ", ")
        // The person's name with the first chip, which has focus when the page opens.
        return StageSpoken.join([column == 0 ? displayName : nil, words, chip.selected ? "selected" : nil, "button"])
    }
}

// MARK: - Physical collection and edition page

extension StagePhysicalCollectionController: StageSpeaking {
    var spokenFocus: String? {
        guard let row = board.currentRow else { return "Physical Collection" }
        let column = board.currentColumn
        switch row.id {
        case "message":
            switch store.phase {
            case .idle: return "Physical collection is off. Add a MyBluray key and turn on Library in Settings, MyBluray"
            case .notConnected: return "Blu-ray.com isn't connected, select to check again"
            case .failed(let text): return "Couldn't load your collection, \(text), select to try again"
            default: return "Loading your collection"
            }
        case "chips":
            let chips = self.chips
            guard chips.indices.contains(column) else { return nil }
            return StageSpoken.join([column == 0 ? "Physical Collection" : nil, chips[column].title,
                                     chips[column].selected ? "selected" : nil, "button"])
        default:
            let line = Int(row.id.split(separator: ".").last ?? "") ?? 0
            let lines = self.lines
            guard lines.indices.contains(line), lines[line].indices.contains(column) else { return nil }
            let entry = lines[line][column]
            let summary = entry.summary
            return StageSpoken.join([PlexDiscMatcher.cleaned(summary.title ?? ""), summary.formatName, entry.list?.name,
                                     StageSpoken.position(line * Self.columns + column, of: store.shown.count)])
        }
    }
}

extension StageEditionController: StageSpeaking {
    var spokenFocus: String? {
        guard let row = board.currentRow else { return failed ? "Couldn't load this edition" : "Loading edition" }
        let column = board.currentColumn
        switch row.id {
        case "actions":
            let list = actions
            guard list.indices.contains(column) else { return nil }
            let name: String
            switch list[column] {
            case .details: name = "View Details"
            case .plex: name = "In Your Plex Library"
            case .collection: name = isSaving ? "Saving" : (listName.map { "In \($0), change" } ?? "Add to Collection")
            }
            // The edition's name with the first button, so the page is introduced.
            let intro = column == 0 ? StageSpoken.join([summary.baseTitle, summary.editionName, summary.formatName]) : nil
            return StageSpoken.join([intro, name, "button", StageSpoken.position(column, of: list.count)])
        case "shots":
            return StageSpoken.join(["Screenshot", StageSpoken.position(column, of: screenshots.count)])
        case "art":
            guard artwork.indices.contains(column) else { return nil }
            return StageSpoken.join(["Artwork", artwork[column].type?.replacingOccurrences(of: "-", with: " "), StageSpoken.position(column, of: artwork.count)])
        default: return nil
        }
    }
}

extension StageImageSheetController: StageSpeaking {
    var spokenFocus: String? { "Image, press Back to close" }
}

// MARK: - Upcoming

extension StageUpcomingController: StageSpeaking {
    var spokenFocus: String? {
        guard let row = board.currentRow else { return "Upcoming" }
        if row.id == "message" { return "Couldn't load your upcoming episodes, select to try again" }
        if row.id == "chips" {
            let column = board.currentColumn
            let titles = chipTitles
            guard titles.indices.contains(column) else { return nil }
            let selected = column < Filter.allCases.count && Filter.allCases[column] == filter
            let state: String?
            switch store.state {
            case .loading, .idle: state = "loading"
            case .loaded where flat.isEmpty: state = "nothing upcoming"
            default: state = nil
            }
            return StageSpoken.join([column == 0 ? "Upcoming" : nil, titles[column].replacingOccurrences(of: "…", with: ""),
                                     selected ? "selected" : nil, "button", column == 0 ? state : nil])
        }
        guard let index = focusedEpisode, flat.indices.contains(index) else { return nil }
        let episode = flat[index]
        return StageSpoken.join([episode.showTitle, UpcomingLabels.episodeLine(episode), UpcomingLabels.chip(for: episode),
                                 UpcomingLabels.progress(episode), StageSpoken.position(index, of: flat.count)])
    }
}
