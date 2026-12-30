//
//  PlayerViewModel+EngineSwitch.swift
//  FlixorMac
//
//  Playing a title again without losing the viewer's place: with MPV when AetherEngine can't
//  (offered before macOS 26 only, never by itself), another quality, or another Dolby Vision
//  choice. Also what the player knows about the playing title (the settings menu, Playback Stats).
//

import Foundation

/// Sound, subtitles and transport of the title being reopened.
struct CarriedTracks {
    var audio: PlayerTrack?
    var subtitle: PlayerTrack?
    /// The subtitle file added while playing, when it is the one shown.
    var subtitleFile: (path: String, title: String?, language: String?)?
    let subtitleFileId: String?
    let audioDelay: Double
    let subtitleDelay: Double
    let isPaused: Bool
    /// The engine is a new one and starts from its defaults.
    var speed: Float?
}

extension PlayerViewModel {
    // MARK: - MPV instead

    /// The viewer may play this title with MPV after `failure`.
    func offersMPV(for failure: PlaybackFailure?) -> Bool {
        PlayerBackend.offersMPVFallback && playbackEngine?.backend == .aether && failure?.isFormat == true
    }

    /// Plays this title with MPV from the same place. The next title uses the player chosen in Settings.
    func playWithMPV() {
        guard let old = playbackEngine, old.backend == .aether else { return }
        AppLogger.shared.info("[Player] Playing this title with MPV", data: ["type": item.type])
        engineOverride = .mpv
        offersMPV = false
        error = nil
        isLoading = true
        carryTracks()
        carriedTracks?.speed = playbackSpeed
        old.shutdown()
        thumbnailGenerator?.shutdown()
        stopXRay()
        directPlayRetryCount = 0
        plexStreamReason = nil
        setupPlaybackEngine()
        playbackEngine?.setVolume(Double(volume * 100))
        if isMuted { playbackEngine?.setMute(true) }
        reload()
    }

    /// The original file failed and the viewer lets Plex convert it instead.
    func streamFromPlex() {
        error = nil
        offersMPV = false
        plexStreamReason = String(localized: "direct play failed")
        carryTracks()
        reload()
    }

    /// Opens the title again, from where it stopped.
    func reload() {
        resumeAtCurrentPosition()
        Task {
            switch sourceKind {
            case .plex: await loadStreamURL()
            case .offline: loadOfflineFile()
            case .stream:
                if let streamPlaybackItem { await loadExternalStream(streamPlaybackItem, resumeAt: currentTime > 2 ? currentTime : nil) }
            }
        }
    }

    // MARK: - Tracks

    /// Remembers what is chosen now for the next `.fileLoaded`.
    func carryTracks() {
        // Nothing is loaded yet, or an earlier reload is still on its way.
        guard carriedTracks == nil, !availableAudioTracks.isEmpty || !availableSubtitleTracks.isEmpty else { return }
        let added = externalSubtitleTempFiles.first?.path
        carriedTracks = CarriedTracks(
            audio: availableAudioTracks.first { $0.id == currentAudioTrackId },
            subtitle: availableSubtitleTracks.first { $0.id == currentSubtitleTrackId },
            subtitleFile: selectedExternalSubtitleId == nil ? nil : added.map { ($0, externalSubtitleTitle, externalSubtitleLanguage) },
            subtitleFileId: selectedExternalSubtitleId,
            audioDelay: audioDelay, subtitleDelay: subtitleDelay, isPaused: !isLoading && playbackEngine?.isPaused == true
        )
    }

    /// On `.fileLoaded`. Tells which kinds of track it chose, so nothing else should.
    func applyCarriedTracks() -> (audio: Bool, subtitle: Bool)? {
        guard let carried = carriedTracks, let engine = playbackEngine else { return nil }
        carriedTracks = nil
        if let speed = carried.speed { engine.setSpeed(Double(speed)); playbackSpeed = speed }
        var chose = (audio: false, subtitle: true)
        // A stream Plex makes was asked for with these tracks already.
        let isPlexStream = sourceKind == .plex && currentURLIsHLS
        if !isPlexStream, let match = Self.match(carried.audio, in: availableAudioTracks) {
            if match != currentAudioTrackId { setAudioTrack(match, remember: false) }
            chose.audio = true
        }
        if let file = carried.subtitleFile, FileManager.default.fileExists(atPath: file.path) {
            engine.addExternalSubtitleFile(path: file.path, title: file.title, language: file.language, select: true)
            selectedExternalSubtitleId = carried.subtitleFileId
        } else if isPlexStream {
            attachChosenPlexSubtitle()
        } else if let subtitle = carried.subtitle {
            if let match = Self.match(subtitle, in: availableSubtitleTracks) {
                if match != currentSubtitleTrackId { setSubtitleTrack(match, remember: false) }
            } else {
                chose.subtitle = false
            }
        } else {
            engine.disableSubtitles()
            currentSubtitleTrackId = nil
        }
        if carried.subtitleDelay != 0 { setSubtitleDelay(carried.subtitleDelay) }
        if carried.audioDelay != 0, engine.canDelayAudio { setAudioDelay(carried.audioDelay) }
        if carried.isPaused {
            startsPaused = true
            engine.pause()
        }
        refreshSubtitleCues()
        return chose
    }

    /// The same track of the file as this engine or stream lists it: numbers differ between them.
    static func match(_ track: PlayerTrack?, in tracks: [PlayerTrack]) -> Int? {
        guard let track else { return nil }
        func same(_ checks: (PlayerTrack) -> Bool...) -> Int? { tracks.first { candidate in checks.allSatisfy { $0(candidate) } }?.id }
        func language(_ other: PlayerTrack) -> Bool {
            guard let mine = track.lang, let theirs = other.lang else { return track.lang == other.lang }
            return LanguageMatcher.bestMatch(in: [other], preference: mine, lang: { $0.lang }, title: { _ in nil }) != nil || mine == theirs
        }
        func title(_ other: PlayerTrack) -> Bool { other.title == track.title }
        func kind(_ other: PlayerTrack) -> Bool { other.forced == track.forced && other.hearingImpaired == track.hearingImpaired && other.isCommentary == track.isCommentary }
        return same({ $0.id == track.id }, language, title) ?? same(language, title, kind) ?? same(language, kind, { $0.channels == track.channels }) ?? same(language, kind)
            ?? (tracks.count == 1 && track.type == "audio" ? tracks[0].id : nil)
    }

    // MARK: - Dolby Vision for this file

    func chooseDolbyVision(_ choice: DolbyVisionChoice) {
        guard let engine = playbackEngine, choice != engine.dolbyVisionChoice else { return }
        engine.chooseDolbyVision(choice)
        carryTracks()
        reload()
    }

    // MARK: - What is playing

    /// Reads the engine's facts for the settings menu and Playback Stats.
    func refreshNowPlaying(then done: (() -> Void)? = nil) {
        playbackEngine?.fetchPlaybackFacts { [weak self] facts in
            guard let self else { return }
            let info = self.nowPlayingInfo(facts)
            if self.statsModel.nowPlaying != info { self.statsModel.nowPlaying = info }
            done?()
        }
    }

    private func nowPlayingInfo(_ facts: PlaybackFacts) -> NowPlayingInfo {
        var info = NowPlayingInfo()
        let codec = [facts.videoCodec, facts.videoProfile ?? facts.bitDepth.map { "\($0)-bit" }].compactMap { $0 }.joined(separator: " ")
        info.add(.video, [PlaybackFormat.resolution(width: facts.width, height: facts.height), codec, PlaybackFormat.fps(facts.frameRate)])
        if let range = facts.range {
            info.add(.picture, [facts.dolbyVisionProfile.map { "\(range.name) \($0)" } ?? range.name, facts.display])
            info.add(.dolbyVision, [facts.dolbyVisionNote])
        }
        let track = availableAudioTracks.first { $0.id == currentAudioTrackId }
        info.add(.audio, [
            [facts.audioCodec, facts.audioObjects, PlaybackFormat.layout(facts.audioChannels)].compactMap { $0 }.joined(separator: " "),
            track?.lang.map(LanguageMatcher.displayName(for:)),
        ])
        info.add(.output, [facts.audioDelivery])

        let bitrate = PlaybackFormat.bitrate(facts.videoBitrate)
        switch sourceKind {
        case .plex:
            info.add(.source, [plexDelivery?.summary, selectedQuality == .original ? nil : selectedQuality.rawValue, bitrate])
            info.add(.server, [plexSource?.shownServerName])
            info.add(.release, [plexFile?.name])
        case .stream:
            let source = currentStremioStream.map { StremioStreamFacts($0, addonName: $0.addonName ?? streamPlaybackItem?.addonName ?? "Stremio") }
            info.add(.source, [String(localized: "Addon source"), source?.resolution, source?.sizeText, source?.provider ?? streamPlaybackItem?.addonName, bitrate])
            let label = source?.filename ?? currentStremioStream?.title ?? streamPlaybackItem?.streamLabel
            if label != streamPlaybackItem?.addonName { info.add(.release, [label?.replacingOccurrences(of: "\n", with: " · ")]) }
        case .offline:
            info.add(.source, [String(localized: "Downloaded file"), bitrate])
        }
        info.add(.engine, [playbackEngine?.backend.rawValue])
        return info
    }

    // MARK: - Notices

    /// A line over the picture for a few seconds.
    func show(notice: String) {
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task { [weak self] in
            // Not lost behind the spinner of a title that is still opening.
            while self?.isLoading == true, self?.error == nil, !Task.isCancelled { try? await Task.sleep(nanoseconds: 200_000_000) }
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { self?.notice = nil }
        }
    }
}
