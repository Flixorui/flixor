//
//  StagePlayerSpeech.swift
//  FlixorTV
//
//  What VoiceOver says in the player (StageSpeaking): short, the name first,
//  then the value or state, then where it is. Never a test place, never an
//  address. Play and pause are announced by the controller as they happen.
//

import Foundation

extension StagePlayerController: StageSpeaking {
    var spokenFocus: String? {
        if isFailed {
            let actions = errorActions
            let index = min(errorIndex, actions.count - 1)
            let name: String = {
                switch actions[index] {
                case .retry: return "Try Again"
                case .sources: return "Choose Another Source"
                case .close: return "Close"
                }
            }()
            var message: String?
            if index == 0, case .failed(let text) = session.phase {
                message = "Playback error, " + text.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
            }
            return StageSpoken.join([message, name, "button", StageSpoken.position(index, of: actions.count)])
        }
        switch panel {
        case .none: return spokenOverlay
        case .tracks: return spokenTracks
        case .appearance: return spokenAdjust
        case .syncLine: return spokenSyncLine
        case .speed:
            guard Self.speeds.indices.contains(listIndex) else { return nil }
            let speed = Self.speeds[listIndex]
            return StageSpoken.join(["Speed \(String(format: "%g", speed))", speed == 1 ? "normal" : nil,
                                     abs(speed - session.rate) < 0.01 ? "selected" : nil, StageSpoken.position(listIndex, of: Self.speeds.count)])
        case .quality:
            let list = session.availableQualities
            guard list.indices.contains(listIndex) else { return nil }
            let quality = list[listIndex]
            return StageSpoken.join([quality.rawValue, quality == .original ? "direct play" : "transcoded",
                                     quality == session.selectedQuality ? "selected" : nil, StageSpoken.position(listIndex, of: list.count)])
        case .dolbyVision:
            let list = session.dolbyVisionOptions
            guard list.indices.contains(listIndex) else { return nil }
            let option = list[listIndex]
            return StageSpoken.join([option.title, option.detail, option.choice == session.dolbyVisionChoice ? "selected" : nil,
                                     StageSpoken.position(listIndex, of: list.count)])
        case .sources:
            let list = session.stream?.availableStreams ?? []
            guard list.indices.contains(listIndex) else { return nil }
            let source = list[listIndex]
            let title = (source.title ?? source.name ?? "Source").replacingOccurrences(of: "\n", with: ", ")
            return StageSpoken.join([title, source.addonName, source.url == session.stream?.uri ? "playing" : nil, StageSpoken.position(listIndex, of: list.count)])
        case .chapters:
            guard session.chapters.indices.contains(listIndex) else { return nil }
            let chapter = session.chapters[listIndex]
            let current = session.chapters.lastIndex { $0.time <= session.currentTime } == listIndex
            return StageSpoken.join([chapter.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(listIndex + 1)", "at \(Self.spokenTime(chapter.time))",
                                     current ? "current" : nil, StageSpoken.position(listIndex, of: session.chapters.count)])
        case .episodes: return spokenEpisodes
        case .options: return spokenOptions
        case .aspect: return spokenAspect
        case .xray: return spokenXRay
        }
    }

    // MARK: Overlay

    private var spokenOverlay: String? {
        if nextCardVisible {
            if nextFocus == 0 {
                let next = session.nextEpisode
                let title = next.map { e in StageSpoken.join([e.index.map { "episode \($0)" }, e.title]) }
                let seconds = session.nextCountdown ?? 0
                return StageSpoken.join(["Next episode", title, "plays in \(seconds) \(seconds == 1 ? "second" : "seconds")", "button"])
            }
            return "Watch Credits, button"
        }
        if !overlayVisible || zone == .skip {
            if skipVisible, let marker = session.currentMarker {
                let countdown = session.autoSkipCountdown.map { "skips in \($0) \($0 == 1 ? "second" : "seconds")" }
                return StageSpoken.join([marker.skipButtonTitle, countdown, "button"])
            }
            if session.phase == .loading { return session.statusMessage ?? "Loading" }
            return StageSpoken.join([StageSpoken.title(session.item), session.isPaused ? "paused" : "playing"])
        }
        switch zone {
        case .bar, .skip:
            let total = session.effectiveDuration
            if let target = scrubTime {
                return StageSpoken.join(["Jump to \(Self.spokenTime(target))", total > 0 ? "of \(Self.spokenTime(total))" : nil])
            }
            return StageSpoken.join([
                "Playback position",
                total > 0 ? "\(Self.spokenTime(session.currentTime)) of \(Self.spokenTime(total))" : Self.spokenTime(session.currentTime),
                session.isPaused ? "paused" : "playing",
            ])
        case .buttons:
            let list = controls
            guard let index = list.firstIndex(of: control) else { return nil }
            let name: String = {
                switch control {
                case .speed: return "Speed \(String(format: "%g", session.rate))"
                case .next: return StageSpoken.join(["Next Episode", session.nextEpisode?.title])
                case .pip: return StageSpoken.join(["Picture in Picture", "keeps playing in a corner while you browse"])
                default: return control.title
                }
            }()
            return StageSpoken.join([name, "button", StageSpoken.position(index, of: list.count)])
        }
    }

    // MARK: Audio and subtitles

    private var spokenTracks: String? {
        if column == 0 {
            let rows = audioRows
            guard rows.indices.contains(rowIndex[0]) else { return nil }
            let track = rows[rowIndex[0]]
            return StageSpoken.join([track.title, Self.spokenDetail(track.detail, title: track.title), track.isSelected ? "selected" : nil,
                                     "audio", StageSpoken.position(rowIndex[0], of: rows.count)])
        }
        let rows = subtitleRows
        guard rows.indices.contains(rowIndex[1]) else { return nil }
        let position = StageSpoken.position(rowIndex[1], of: rows.count)
        switch rows[rowIndex[1]] {
        case .off:
            return StageSpoken.join(["Subtitles off", session.subtitlesOff ? "selected" : nil, position])
        case .track(let track):
            return StageSpoken.join([track.title, Self.spokenDetail(track.detail, title: track.title),
                                     track.isSelected && session.selectedExternalId == nil ? "selected" : nil, "subtitles", position])
        case .external(let subtitle):
            return StageSpoken.join([LanguageMatcher.displayName(for: subtitle.lang), subtitle.addonName, "external subtitles",
                                     session.loadingExternalId == subtitle.id ? "loading" : nil,
                                     session.selectedExternalId == subtitle.id ? "selected" : nil, position])
        case .syncLine:
            return StageSpoken.join(["Sync by Line", "button", position])
        case .adjust:
            return StageSpoken.join(["Sync and Appearance", "button", position])
        }
    }

    private var spokenAdjust: String? {
        let rows = adjustRows
        guard rows.indices.contains(listIndex) else { return nil }
        let a = session.appearance
        let position = StageSpoken.position(listIndex, of: rows.count)
        func color(_ hex: String, _ options: [(String, String)]) -> String {
            options.first { $0.1.caseInsensitiveCompare(hex) == .orderedSame }?.0 ?? "custom"
        }
        switch rows[listIndex] {
        case .subtitleSync: return StageSpoken.join(["Subtitle Sync", Self.spokenOffset(session.subtitleDelay), "adjustable", position])
        case .audioSync: return StageSpoken.join(["Audio Sync", Self.spokenOffset(session.audioDelay), "adjustable", position])
        case .font: return StageSpoken.join(["Font", a.fontName.isEmpty ? "default" : a.fontName, "adjustable", position])
        case .bold: return StageSpoken.join(["Bold", a.bold ? "on" : "off", "switch", position])
        case .sdh: return StageSpoken.join(["Hide hearing-impaired text", session.filterSDH ? "on" : "off", "switch", position])
        case .size: return StageSpoken.join(["Size", "\(a.fontSize)", "adjustable", position])
        case .position: return StageSpoken.join(["Position", "\(a.position)", "adjustable", position])
        case .textColor: return StageSpoken.join(["Text colour", color(a.textColor, Self.textColors), "adjustable", position])
        case .borderColor: return StageSpoken.join(["Border colour", color(a.borderColor, Self.boxColors), "adjustable", position])
        case .thickness: return StageSpoken.join(["Thickness", String(format: "%g", a.borderSize), "adjustable", position])
        case .background: return StageSpoken.join(["Background colour", color(a.backgroundColor, Self.boxColors), "adjustable", position])
        case .opacity: return StageSpoken.join(["Background opacity", "\(Int((a.backgroundOpacity * 100).rounded())) percent", "adjustable", position])
        }
    }

    private var spokenSyncLine: String? {
        if listIndex == 0 {
            return StageSpoken.join(["Offset", Self.spokenOffset(session.subtitleDelay), session.subtitleDelay != 0 ? "select to reset" : nil])
        }
        guard syncLines.indices.contains(listIndex - 1) else { return nil }
        let cue = syncLines[listIndex - 1]
        let seconds = Int((cue.start - session.subtitleTimelinePosition).rounded())
        let when: String = {
            if cue.id == session.activeSubtitleCue?.id || seconds == 0 { return "now" }
            let n = abs(seconds)
            let unit = n == 1 ? "second" : "seconds"
            return seconds < 0 ? "\(n) \(unit) ago" : "in \(n) \(unit)"
        }()
        return StageSpoken.join([cue.text.replacingOccurrences(of: "\n", with: " "), when, cue.id == syncedCueId ? "synced" : nil,
                                 StageSpoken.position(listIndex - 1, of: syncLines.count)])
    }

    // MARK: Episodes, options, aspect, X-Ray

    private var spokenEpisodes: String? {
        let hasSeasonRow = session.episodeSeasons.count > 1
        if hasSeasonRow, listIndex == 0 {
            return StageSpoken.join(["Season \(session.episodeSeason.map(String.init) ?? "")", "adjustable"])
        }
        let index = listIndex - (hasSeasonRow ? 1 : 0)
        let episodes = session.seasonEpisodes
        guard episodes.indices.contains(index) else { return nil }
        let episode = episodes[index]
        let playing = episode.index == session.item.index && episode.parentIndex == session.item.parentIndex
        return StageSpoken.join([episode.index.map { "Episode \($0)" }, episode.title,
                                 playing ? "playing" : episode.duration.map { "\($0 / 60000) minutes" },
                                 StageSpoken.position(index, of: episodes.count)])
    }

    private var spokenOptions: String? {
        let rows = optionRows
        guard rows.indices.contains(listIndex) else { return nil }
        let position = StageSpoken.position(listIndex, of: rows.count)
        // The first row also reads what is playing (the block above the rows cannot take focus).
        let row = optionRowSpoken(rows[listIndex], position: position)
        guard listIndex == 0, let playing = session.nowPlaying, !playing.lines.isEmpty else { return row }
        return "Now playing. \(playing.spoken). \(row ?? "")"
    }

    private func optionRowSpoken(_ row: OptionRow, position: String?) -> String? {
        switch row {
        case .quality: return StageSpoken.join(["Quality", session.selectedQuality.rawValue, "button", position])
        case .dolbyVision:
            return StageSpoken.join(["Dolby Vision", session.dolbyVisionOptions.first { $0.choice == session.dolbyVisionChoice }?.title,
                                     session.dolbyVisionChoice == .automatic ? nil : "for this file only", "button", position])
        case .sources: return StageSpoken.join(["Sources", session.stream?.addonName, "button", position])
        case .chapters: return StageSpoken.join(["Chapters", "\(session.chapters.count) chapters", "button", position])
        case .aspect: return StageSpoken.join(["Aspect Ratio", session.aspect.displayName, "button", position])
        case .stats: return StageSpoken.join(["Playback Stats", session.showStats ? "on" : "off", "switch", position])
        }
    }

    private var spokenAspect: String? {
        let modes = PlayerAspectMode.allCases
        if listIndex == modes.count {
            return StageSpoken.join(["Zoom", session.aspect == .zoom ? "\(String(format: "%g", session.zoomFactor)) times" : "off", "adjustable"])
        }
        guard modes.indices.contains(listIndex) else { return nil }
        let mode = modes[listIndex]
        return StageSpoken.join([mode.displayName, session.aspect == mode ? "selected" : nil, StageSpoken.position(listIndex, of: modes.count + 1)])
    }

    private var spokenXRay: String? {
        let tab = ["In this scene", "All cast", "Scenes"][xrayTab.rawValue]
        let rows = xrayRows
        guard rows.indices.contains(listIndex) else {
            guard let xray = session.xray else { return "X-Ray, \(tab)" }
            if case .unavailable(let reason) = xray.state { return StageSpoken.join(["X-Ray", tab, reason]) }
            return StageSpoken.join(["X-Ray", tab, xray.state == .preparing ? "getting ready" : "nothing here yet"])
        }
        let position = StageSpoken.position(listIndex, of: rows.count)
        let tabName = listIndex == 0 ? "\(tab) tab" : nil
        switch rows[listIndex] {
        case .person(let member, let seconds):
            let next = session.xray?.nextScene(with: member.id, after: session.currentTime)
            let screen = seconds.map { $0 < 60 ? "\(Int($0)) seconds on screen" : "\(Int($0 / 60)) minutes on screen" }
            return StageSpoken.join([member.name, member.character.map { "as \($0)" }, screen,
                                     next != nil ? "select for their next scene" : nil, position, tabName])
        case .scene(let scene, let number):
            let people = session.xray?.people(in: scene).prefix(3).map(\.name).joined(separator: ", ")
            return StageSpoken.join(["Scene \(number)", "at \(Self.spokenTime(scene.start))", people, position, tabName])
        }
    }

    // MARK: Words

    /// "1 hour 52 minutes", "12 minutes 4 seconds", "45 seconds".
    static func spokenTime(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds.rounded(.down) : 0))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        func unit(_ n: Int, _ word: String) -> String { "\(n) \(word)\(n == 1 ? "" : "s")" }
        if h > 0 { return m > 0 ? "\(unit(h, "hour")) \(unit(m, "minute"))" : unit(h, "hour") }
        if m > 0 { return s > 0 ? "\(unit(m, "minute")) \(unit(s, "second"))" : unit(m, "minute") }
        return unit(s, "second")
    }

    /// "plus 100 milliseconds", "minus 2.5 seconds", "none".
    static func spokenOffset(_ seconds: Double) -> String {
        guard seconds != 0 else { return "no offset" }
        let sign = seconds > 0 ? "plus" : "minus"
        let value = abs(seconds)
        return value < 1 ? "\(sign) \(Int((value * 1000).rounded())) milliseconds" : "\(sign) \(String(format: "%g", (value * 10).rounded() / 10)) seconds"
    }

    /// Track details read as a list: "AAC, Stereo" (codec names stay as written).
    /// The language is left out when the title already says it.
    static func spokenDetail(_ detail: String?, title: String) -> String? {
        guard let detail else { return nil }
        let parts = detail.replacingOccurrences(of: " • ", with: " · ").components(separatedBy: " · ")
            .filter { $0.caseInsensitiveCompare(title) != .orderedSame }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}
