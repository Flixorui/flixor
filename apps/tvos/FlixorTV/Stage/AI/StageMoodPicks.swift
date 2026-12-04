//
//  StageMoodPicks.swift
//  FlixorTV
//
//  Mood picks on Home, from the Mac's MoodPicksRow ("Tonight ✦"): the AI
//  chooses among the user's own Continue Watching and watchlist by mood
//  (AIMoodPicksService, symlinked), each card with a few words on why. The
//  row sits after Continue Watching, as on the Mac. Moods are chips on the
//  Mac; here they are the cards at the end of the row ("Edge of your seat",
//  …), and selecting one switches the row to that mood.
//

import Combine
import FlixorKit
import SwiftUI

/// The Mac's id for the row (Views/Upcoming/MoodPicksRow.swift).
let homeMoodPicksRowId = "ai-mood-picks"

@MainActor
final class StageMoodPicks {
    static let shared = StageMoodPicks()

    /// Home rebuilds when picks arrive (set by the shell).
    var onChange: (() -> Void)?

    private(set) var mood: MoodPickMood = .lightShort
    /// How many titles the row could pick from at its last build (DEBUG probe).
    private(set) var debugCandidateCount = 0
    private var picks: [MoodPick] = []
    private var message: String?
    private var loadedKey: String?
    private var loadingKey: String?
    private var task: Task<Void, Never>?

    private static let moodPrefix = "ai-mood:"
    private var settingsObserver: AnyCancellable?

    private init() {
        // Turning AI or the row on or off, or switching engine, redraws Home.
        settingsObserver = AISettings.shared.objectWillChange
            .debounce(for: .milliseconds(150), scheduler: RunLoop.main)
            .sink { [weak self] _ in
                self?.loadedKey = nil
                self?.onChange?()
            }
    }

    /// Home's rows with the mood picks row added after Continue Watching (and
    /// On Deck), while AI and the feature are on.
    func insert(into rows: [StageHomeController.Row]) -> [StageHomeController.Row] {
        guard AISettings.shared.isMoodPicksActive else { return rows }
        let candidates = Self.candidates(from: rows)
        debugCandidateCount = candidates.count
        load(candidates)
        var items = picks.map(\.item)
        var badges: [String: String] = [:]
        for pick in picks { badges[pick.item.id] = "✦ " + Self.shortened(pick.reason) }
        // The other moods, as cards at the end of the row.
        for other in MoodPickMood.allCases where other != mood {
            let item = MediaItem(id: Self.moodPrefix + other.rawValue, title: other.label, type: "mood", thumb: nil, art: nil,
                                 year: nil, rating: nil, duration: nil, viewOffset: nil, summary: nil,
                                 grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil, parentIndex: nil, index: nil)
            items.append(item)
            badges[item.id] = "✦ Mood"
        }
        var title = "Tonight · \(mood.label)"
        if let message, picks.isEmpty { title += " · \(message)" }
        let row = StageHomeController.Row(id: homeMoodPicksRowId, title: title, kind: .poster, items: items, badges: badges)
        var result = rows
        // The Mac's place: Continue Watching, Upcoming, then this row.
        let anchor = result.firstIndex { $0.id == "upcoming-episodes" }
            ?? result.firstIndex { $0.id == homeContinueWatchingRowId }
            ?? result.firstIndex { $0.id == "on-deck" }
        result.insert(row, at: anchor.map { $0 + 1 } ?? 0)
        return result
    }

    /// A reason that fits two badge lines, cut only between words (the Mac asks
    /// the model for at most 6 words; small models run over).
    static func shortened(_ reason: String, limit: Int = 38) -> String {
        guard reason.count > limit else { return reason }
        var result = ""
        for word in reason.split(separator: " ") {
            let next = result.isEmpty ? String(word) : result + " " + word
            if next.count > limit - 1 { break }
            result = next
        }
        return (result.isEmpty ? String(reason.prefix(limit - 1)) : result.trimmingCharacters(in: CharacterSet(charactersIn: ",;:-–"))) + "…"
    }

    /// Select on a mood card switches the mood; true when it was one.
    func handleSelect(_ item: MediaItem) -> Bool {
        guard item.id.hasPrefix(Self.moodPrefix) else { return false }
        if let next = MoodPickMood(rawValue: String(item.id.dropFirst(Self.moodPrefix.count))) {
            mood = next
            picks = []
            message = "Choosing…"
            loadedKey = nil
            onChange?()
        }
        return true
    }

    /// Continue Watching, then the watchlist (HomeViewModel.moodPickCandidates on the Mac).
    private static func candidates(from rows: [StageHomeController.Row]) -> [MoodPickCandidate] {
        var seen = Set<String>()
        var list: [MoodPickCandidate] = []
        let continueWatching = rows.first { $0.id == homeContinueWatchingRowId }?.items ?? []
        for item in continueWatching.prefix(15) where seen.insert(item.id).inserted {
            var note: String?
            if item.type == "episode", let s = item.parentIndex, let e = item.index {
                note = (item.viewOffset ?? 0) > 0 ? "S\(s) E\(e) in progress" : "Next: S\(s) E\(e)"
            } else if let offset = item.viewOffset, let duration = item.duration, duration > 0, offset > 0 {
                note = "\(Int(Double(offset) / Double(duration) * 100))% watched"
            }
            list.append(MoodPickCandidate(item: item, source: .continueWatching, note: note))
        }
        let watchlist = rows.first { $0.id == homeWatchlistRowId || $0.id == "plex-watchlist" }?.items ?? []
        for item in watchlist.prefix(30) where seen.insert(item.id).inserted {
            list.append(MoodPickCandidate(item: item, source: .watchlist, note: nil))
        }
        return list
    }

    private func load(_ candidates: [MoodPickCandidate]) {
        let key = mood.rawValue + "|" + candidates.map(\.item.id).joined(separator: ",")
        guard key != loadedKey, key != loadingKey else { return }
        loadingKey = key
        task?.cancel()
        let mood = mood
        if picks.isEmpty { message = "Choosing…" }
        task = Task { @MainActor [weak self] in
            var result: [MoodPick] = []
            var note: String?
            do {
                result = try await AIMoodPicksService.picks(mood: mood, candidates: candidates)
                if result.isEmpty {
                    note = candidates.isEmpty
                        ? "Add titles to your watchlist and they'll show up here by mood."
                        : "Nothing in your list fits this mood. Try another."
                }
            } catch {
                guard !Task.isCancelled else { return }
                note = error.localizedDescription
            }
            guard let self, !Task.isCancelled, self.mood == mood else { return }
            self.picks = result
            self.message = note
            self.loadedKey = key
            self.loadingKey = nil
            self.onChange?()
        }
    }
}
