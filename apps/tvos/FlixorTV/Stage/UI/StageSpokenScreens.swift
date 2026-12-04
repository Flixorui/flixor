//
//  StageSpokenScreens.swift
//  FlixorTV
//
//  What VoiceOver says for Home (and New & Popular), Library, My List and the
//  list editors, since the new UI keeps focus itself. Short, most important
//  first: the name, then what it is or its state, then where it is.
//

import FlixorKit
import SwiftUI

/// Words for a title shared by the screens below.
enum StageSpoken {
    /// "Dune, movie", "Severance, show", "The Bear, season 2 episode 3, Fishes".
    static func title(_ item: MediaItem) -> String {
        switch item.type {
        case "episode":
            var parts = [item.grandparentTitle ?? item.title]
            if let season = item.parentIndex, let episode = item.index { parts.append("season \(season) episode \(episode)") }
            if item.grandparentTitle != nil { parts.append(item.title) }
            return parts.joined(separator: ", ")
        case "show": return "\(item.title), show"
        case "season": return "\(item.title), season"
        case "movie": return "\(item.title), movie"
        default: return item.title
        }
    }

    /// "40 minutes left" for something part watched.
    static func timeLeft(_ item: MediaItem) -> String? {
        guard let duration = item.duration, duration > 0, let offset = item.viewOffset, offset > 0 else { return nil }
        let minutes = max(1, (duration - offset) / 60_000)
        if minutes >= 60 { return "\(minutes / 60) hours \(minutes % 60) minutes left" }
        return minutes == 1 ? "1 minute left" : "\(minutes) minutes left"
    }

    static func position(_ index: Int, of count: Int) -> String { "\(index + 1) of \(count)" }

    static func join(_ parts: [String?]) -> String {
        parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
    }
}

// MARK: - Home and New & Popular

extension StageHomeController: StageSpeaking {
    var spokenFocus: String? {
        guard hasFocus else { return nil }
        switch mode {
        case .hero:
            guard let item = heroItem else { return nil }
            let featured = heroItems.count > 1 ? "featured title \(heroIndex + 1) of \(heroItems.count)" : nil
            return StageSpoken.join([heroAction == .play ? "Play" : "More Info", item.grandparentTitle ?? item.title, featured])
        case .rows:
            guard let row = currentRow, !row.items.isEmpty else { return nil }
            let index = column(of: row)
            let item = row.items[index]
            let position = StageSpoken.position(index, of: row.items.count)
            return StageSpoken.join([card(item, in: row, at: index), spokenEntersRow ? row.title : nil, position])
        }
    }

    /// One card: the title and what it is, then progress, rank or a label.
    private func card(_ item: MediaItem, in row: Row, at index: Int) -> String {
        if row.kind == .upcoming {
            let episodes = upcomingEpisodes
            guard episodes.indices.contains(index) else { return "See All, opens the Upcoming page" }
            let episode = episodes[index]
            return StageSpoken.join([episode.showTitle, UpcomingLabels.chip(for: episode), UpcomingLabels.episodeLine(episode)])
        }
        if item.type == "mood" { return "\(item.title), mood" }
        var parts = [StageSpoken.title(item)]
        if row.id == continueWatchingRowID { parts.append(StageSpoken.timeLeft(item) ?? "") }
        if row.kind == .ranked { parts.append("number \(index + 1)") }
        if let badge = row.badges[item.id] { parts.append(badge.replacingOccurrences(of: "✦", with: "").trimmingCharacters(in: .whitespaces)) }
        return StageSpoken.join(parts)
    }
}

// MARK: - Library

extension StageLibraryController: StageSpeaking {
    var spokenFocus: String? {
        guard hasFocus else { return nil }
        if let line = focusedLine {
            let index = line * gridColumns + board.currentColumn
            if showsCollections {
                guard collections.indices.contains(index) else { return nil }
                let collection = collections[index]
                return StageSpoken.join([collection.title, "collection", "\(collection.count) titles", StageSpoken.position(index, of: collections.count)])
            }
            guard entries.indices.contains(index) else { return nil }
            let media = entries[index].media
            return StageSpoken.join([media.title, media.year.map(String.init), StageSpoken.position(index, of: entries.count)])
        }
        let column = board.currentColumn
        if board.currentRow?.id == StageLibraryController.genresRow {
            let labels = genreChips
            guard labels.indices.contains(column) else { return nil }
            return StageSpoken.join([labels[column], "genre", isGenreSelected(column) ? "selected" : nil, StageSpoken.position(column, of: labels.count)])
        }
        // The header line: the library tabs ("Movies, 57 titles, selected, 1 of 3"), then the controls.
        let items = headerItems
        return items.indices.contains(column) ? items[column].spoken : nil
    }
}

// MARK: - My List

extension StageMyListController: StageSpeaking {
    var spokenFocus: String? {
        guard hasFocus else { return nil }
        if focusedLine != nil {
            guard let item = focusedItem, let index = items.firstIndex(where: { $0.id == item.id }) else { return nil }
            return StageSpoken.join([item.title, item.year, StageSpoken.position(index, of: items.count)])
        }
        let column = board.currentColumn
        if board.currentRow?.id == StageMyListController.chipsRow {
            let chips = headerChips
            guard chips.indices.contains(column) else { return nil }
            let chip = chips[column]
            return StageSpoken.join([chip.title, chip.count, chip.selected ? "selected" : nil, StageSpoken.position(column, of: chips.count)])
        }
        let items = headerItems
        return items.indices.contains(column) ? items[column].spoken : nil
    }
}

// MARK: - List editors (Home rows, Library order, collection rows)

extension StageListEditorController: StageSpeaking {
    var spokenFocus: String? {
        if line < 0, let resetTitle {
            return StageSpoken.join([resetTitle, "button", canReset() ? nil : "dimmed"])
        }
        guard entries.indices.contains(line) else { return entries.isEmpty ? emptyText : nil }
        let entry = entries[line]
        let position = StageSpoken.position(line, of: entries.count)
        if carrying != nil { return StageSpoken.join(["Carrying \(entry.title)", position]) }
        let state = entry.isOn == false ? "hidden" : nil
        switch column {
        case .move:
            let hint = move != nil ? "select to move" : (entry.isOn.map { $0 ? "on" : "off" })
            return StageSpoken.join([entry.title, state, hint, position])
        case .rename:
            return StageSpoken.join(["Rename \(entry.title)", "button"])
        case .show:
            return StageSpoken.join(["Show \(entry.title)", entry.isOn == true ? "on" : "off", "switch"])
        }
    }
}
