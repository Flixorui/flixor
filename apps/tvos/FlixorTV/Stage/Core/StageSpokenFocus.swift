//
//  StageSpokenFocus.swift
//  FlixorTV
//
//  What VoiceOver says for the shared screens: Settings, the option sheet,
//  Profiles, Phone Setup and Live TV. Each reads its controller's existing
//  state. Short, most important first (name, then value or state, then
//  position), as tvOS reads its own controls. Nothing sensitive: text fields
//  say whether they are set, never what they hold, and Phone Setup never
//  reads its one-time link.
//

import FlixorKit
import SwiftUI

// MARK: - Settings

extension StageSettingsController: StageSpeaking {
    var spokenFocus: String? {
        guard inPane else { return pane.title }
        // The focused control, and the section it sits in.
        var section: String?
        var isFirstInSection = false
        var previousWasItem = false
        for line in lines {
            switch line {
            case .header(let title):
                section = title
                previousWasItem = false
            case .note:
                previousWasItem = false
            case .item(let item, let index):
                if index == itemIndex {
                    isFirstInSection = !previousWasItem
                    return StageSpoken.join([
                        item.title.replacingOccurrences(of: "…", with: ""),
                        // A server's line under its name is its state (reachable, slow, offline): read it.
                        item.id.hasPrefix("plex.server.") ? item.subtitle?.replacingOccurrences(of: " · ", with: ", ") : nil,
                        Self.spokenValue(item),
                        item.enabled ? nil : "dimmed",
                        isFirstInSection && section != item.title ? section : nil,
                    ])
                }
                previousWasItem = true
            }
        }
        return nil
    }

    /// "on, switch", "OpenAI, menu", "set, text field", "button".
    private static func spokenValue(_ item: StageSetting) -> String {
        switch item.kind {
        case .toggle(let isOn, _): return isOn ? "on, switch" : "off, switch"
        case .choice(let options, let selected, _):
            let value = selected.flatMap { options.indices.contains($0) ? options[$0] : nil }
            return StageSpoken.join([value, "menu"])
        case .action: return "button"
        case .text(let value, _, _, _): return value.isEmpty ? "empty, text field" : "set, text field"
        case .info(let value): return value
        }
    }
}

// MARK: - Option sheet

extension StageOptionSheetController: StageSpeaking {
    var spokenFocus: String? {
        guard options.indices.contains(index) else { return nil }
        let detail = details.indices.contains(index) ? details[index].replacingOccurrences(of: " · ", with: ", ") : nil
        return StageSpoken.join([options[index], detail, index == selected ? "selected" : nil, StageSpoken.position(index, of: options.count)])
    }
}

// MARK: - Profiles

extension StageProfilesController: StageSpeaking {
    var spokenFocus: String? {
        if let pinUser {
            let key = Self.pinKeys.indices.contains(pinKeyIndex) ? Self.pinKeys[pinKeyIndex] : ""
            // Digits entered are counted, never read.
            return StageSpoken.join([key == "delete" ? "Delete" : key, "PIN for \(pinUser.title)", "\(pin.count) of 4 entered"])
        }
        if isLoading { return "Loading profiles" }
        guard users.indices.contains(index) else { return message }
        let user = users[index]
        return StageSpoken.join([
            user.title,
            isActive(user) ? "current profile" : nil,
            user.protected ? "PIN required" : nil,
            StageSpoken.position(index, of: users.count),
        ])
    }
}

// MARK: - Phone Setup

extension StagePhoneSetupController: StageSpeaking {
    var spokenFocus: String? {
        if let problem { return StageSpoken.join(["Phone Setup", problem]) }
        guard address != nil else { return "Phone Setup, starting" }
        let received = received.isEmpty ? nil : "received \(received.joined(separator: ", "))"
        return StageSpoken.join(["Phone Setup", "scan the code on screen with your phone", received])
    }
}

// MARK: - Live TV

#if FLIXOR_LIVE_TV
extension StageLiveTVController: StageSpeaking {
    var spokenFocus: String? {
        if isPlaying { return spokenPlayer }
        if let sheet {
            switch sheet {
            case .details(let channel): return StageSpoken.join([channel.displayName, "channel details"])
            case .order(let index, let grabbed):
                let ordered = store.customOrderedLineup
                guard ordered.indices.contains(index) else { return nil }
                let position = StageSpoken.position(index, of: ordered.count)
                return grabbed ? StageSpoken.join(["Moving \(ordered[index].displayName)", position])
                               : StageSpoken.join([ordered[index].displayName, "select to move", position])
            }
        }
        switch zone {
        case .top:
            switch topItem {
            case .flixor: return "Back to Flixor, button"
            case .channels: return StageSpoken.join(["Channels", content == .channels ? "selected" : nil])
            case .guide: return StageSpoken.join(["Guide", content == .guide ? "selected" : nil])
            case .search: return "Search, button"
            case .settings: return "Live TV Settings, button"
            }
        case .side:
            let items = sideItems
            guard items.indices.contains(sideIndex) else { return nil }
            switch items[sideIndex] {
            case .market: return StageSpoken.join(["Market", store.market.title])
            case .favorites: return StageSpoken.join(["Favorites", "\(store.favorites.count) channels"])
            case .recent: return StageSpoken.join(["Recent", "\(store.recents.count) channels"])
            case .languages:
                let languages = LiveTVStore.indiaLanguages
                guard languages.indices.contains(languageIndex) else { return "Language" }
                return StageSpoken.join([languages[languageIndex], "language", store.language == languages[languageIndex] ? "selected" : nil])
            case .genre(let genre): return StageSpoken.join([LiveTVStore.genreLabel(genre, market: store.market), "category"])
            }
        case .main:
            switch content {
            case .loading: return "Loading channels"
            case .message(let message): return StageSpoken.join([message.title, messageIndex == 0 ? message.primary : message.secondary, "button"])
            case .channels:
                if mainRow == 0 { return StageSpoken.join(["Sort", store.sort.rawValue, "menu"]) }
                guard let channel = focusedChannel, let index = channels.firstIndex(where: { $0.id == channel.id }) else { return emptyText }
                let now = guidePrograms(for: channel).first { $0.isAiring(at: store.now) }
                return StageSpoken.join([channel.displayName, now.map { "now \($0.title)" }, StageSpoken.position(index, of: channels.count)])
            case .guide:
                if mainRow == 0 {
                    switch headerIndex {
                    case 0: return "Earlier, button"
                    case 1: return "Now, button"
                    default: return "Later, button"
                    }
                }
                guard let channel = focusedChannel else { return emptyText }
                guard let (_, program) = focusedProgram else { return StageSpoken.join([channel.displayName, "no guide"]) }
                return StageSpoken.join([program.title, Self.spokenTime(program), channel.displayName])
            }
        }
    }

    /// "8:00 to 9:00 PM", or "on now until 9:00 PM".
    private static func spokenTime(_ program: LiveProgram) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        if program.isAiring(at: Date()) { return "on now until \(formatter.string(from: program.end))" }
        return "\(formatter.string(from: program.start)) to \(formatter.string(from: program.end))"
    }

    /// The player's controls and panels.
    private var spokenPlayer: String? {
        let controls = playerControls
        guard let channel = controls.channel else { return nil }
        if controls.isFailed { return StageSpoken.join([channel.displayName, "can't play this channel"]) }
        switch controls.panel {
        case .tracks: return "Audio and Subtitles"
        case .sources: return "Source"
        case .channels: return "Channels"
        case .none: break
        }
        guard controls.showsOverlay else { return StageSpoken.join([channel.displayName, "playing"]) }
        let label: String
        switch controls.focused {
        case .playPause: label = player.isPaused ? "Play" : "Pause"
        case .previous: label = "Previous channel"
        case .next: label = "Next channel"
        case .mute: label = player.isMuted ? "Unmute" : "Mute"
        case .goLive: label = "Go live"
        case .favorite: label = store.isFavorite(channel) ? "Remove from Favorites" : "Add to Favorites"
        case .source: label = "Source"
        case .tracks: label = "Audio and Subtitles"
        case .channels: label = "Channels"
        }
        return StageSpoken.join([label, "button", channel.displayName])
    }
}
#endif
