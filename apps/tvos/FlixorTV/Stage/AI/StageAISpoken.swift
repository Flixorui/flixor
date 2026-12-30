//
//  StageAISpoken.swift
//  FlixorTV
//
//  What VoiceOver says for Ask Flixor, Search (with Search by description)
//  and the recap overlay: the name first, then its value or state, then where
//  it is. Keys are never spoken.
//

import FlixorKit
import SwiftUI

extension StageAskController: StageSpeaking {
    var spokenFocus: String? {
        guard let target = focusedTarget else { return nil }
        let position = { (index: Int, count: Int) in StageSpoken.position(index, of: count) }
        func message(_ id: UUID) -> AskMessage? { model.messages.first { $0.id == id }.map(shown) }
        switch target {
        case .engine: return StageSpoken.join(["Engine", engineName, "button"])
        case .history: return "History, button"
        case .newChat: return "New chat, button"
        case .back: return "Back to the conversation, button"
        case .dismissContext:
            guard let item = context else { return nil }
            return StageSpoken.join(["Looking at \(item.grandparentTitle ?? item.title)", item.year.map(String.init), "select to ask without it"])
        case .suggestion(let index):
            let all = AskFlixorModel.suggestions
            guard all.indices.contains(index) else { return nil }
            return StageSpoken.join([all[index].0, all[index].1, "suggestion", position(index, all.count)])
        case .text(let id):
            guard let m = message(id) else { return nil }
            if m.isError { return "Error: \(m.text)" }
            return StageSpoken.join(["Answer", m.text, m.wasStopped ? "stopped" : nil])
        case .entity(let id, let index):
            guard let list = message(id)?.entities, list.indices.contains(index) else { return nil }
            let entity = list[index]
            return StageSpoken.join([entity.name, entity.label, position(index, list.count)])
        case .person(let id, let index):
            guard let list = message(id)?.people, list.indices.contains(index) else { return nil }
            let person = list[index]
            return StageSpoken.join([person.name, person.subtitle, position(index, list.count)])
        case .card(let id, let index):
            guard let list = message(id)?.cards, list.indices.contains(index) else { return nil }
            let card = list[index]
            let kind = card.item.type == "movie" ? "movie" : "show"
            let rank = card.rank.map { "number \($0)" }
            let owned = card.subtitle.contains("On your Plex") ? "on your Plex" : nil
            return StageSpoken.join([rank, card.item.title, kind, card.item.year.map(String.init), owned, card.note, position(index, list.count)])
        case .followUp(let id, let index):
            guard let list = message(id)?.followUps, list.indices.contains(index) else { return nil }
            return StageSpoken.join([list[index], "ask this next", position(index, list.count + 1)])
        case .retry: return "Retry, asks the last question again"
        case .tryAgain: return "Try again, button"
        case .openSettings: return "Open AI Settings, button"
        case .composer:
            if model.isSending { return "Stop, the answer is being written" }
            return "\(model.messages.isEmpty ? "Ask Flixor" : "Ask a follow-up"), \(StageDictation.hint)"
        case .conversation(let index):
            guard model.conversations.indices.contains(index) else { return nil }
            let conversation = model.conversations[index]
            let questions = conversation.messages.filter { $0.role == .user }.count
            return StageSpoken.join([conversation.title, questions == 1 ? "1 question" : "\(questions) questions",
                                     position(index, model.conversations.count)])
        }
    }
}

extension StageSearchController: StageSpeaking {
    var spokenFocus: String? {
        guard hasFocus, let row = board.currentRow else { return nil }
        let column = board.currentColumn
        switch row.id {
        case RowID.field:
            return StageSpoken.join(["Search", query.isEmpty ? "empty" : query, StageDictation.hint])
        case RowID.keys:
            let key = Self.keys[column]
            switch key {
            case .character(let character): return String(character).uppercased()
            case .space: return "Space"
            case .delete: return "Delete"
            case .clear: return "Clear"
            }
        case RowID.describe:
            if described.isWorking { return "Working out what you're after" }
            return StageSpoken.join(["Find titles that match this description", described.error])
        case RowID.describedClear:
            return StageSpoken.join(["Clear", "understood as \(described.prompt)"])
        case RowID.describedChips:
            let chips = described.chips
            guard chips.indices.contains(column) else { return nil }
            let action = chips[column].id == "type" ? "select to switch" : "select to remove"
            return StageSpoken.join([chips[column].label, "filter", action, StageSpoken.position(column, of: chips.count)])
        default:
            guard let index = focusedRowIndex, rows[index].items.indices.contains(column) else { return nil }
            let result = rows[index].items[column]
            let kind = result.type == .tv ? "show" : (result.type == .collection ? "collection" : "movie")
            return StageSpoken.join([result.title, kind, result.year, result.available ? "in your library" : nil,
                                     column == 0 ? rows[index].title : nil, StageSpoken.position(column, of: rows[index].items.count)])
        }
    }
}

extension StageRecapController: StageSpeaking {
    var spokenFocus: String? {
        let heading = "Recap, \(title), up to \(progress.code)"
        if let recap {
            let points = recap.bullets.map { "\($0.label): \($0.text)" }.joined(separator: ". ")
            return StageSpoken.join([heading, points, "select to close"])
        }
        if let error { return StageSpoken.join([heading, error]) }
        return StageSpoken.join([heading, "writing your recap"])
    }
}

/// How to enter text, with the remote's microphone unless Settings > Content > Dictation is off.
@MainActor
enum StageDictation {
    static var isOffered: Bool { TVProfileSettings.shared.voiceInputEnabled }
    static var hint: String { isOffered ? "select to type or hold the mic to dictate" : "select to type" }
}
