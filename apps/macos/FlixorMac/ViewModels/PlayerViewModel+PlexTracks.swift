//
//  PlayerViewModel+PlexTracks.swift
//  FlixorMac
//
//  Tracks only the Plex server knows: subtitle files kept beside the video, and all of the
//  file's tracks while Plex converts it. Text files are fetched and drawn by the player; other
//  subtitles and another audio track need a new stream from the server.
//

import Foundation

extension PlayerViewModel {
    /// Plex is making the stream, so the engine sees one audio track and no subtitles.
    private var isPlexStream: Bool { sourceKind == .plex && currentURLIsHLS }

    private var plexTracks: [PlexTitleFile.Track] { sourceKind == .plex ? plexFile?.tracks ?? [] : [] }

    /// Reads the tracks to choose from and which are on.
    func readTracks() {
        guard let engine = playbackEngine else { return }
        let sound = isPlexStream ? plexTracks.filter(\.isAudio) : []
        if sound.isEmpty {
            availableAudioTracks = engine.getAudioTracks()
            currentAudioTrackId = engine.getCurrentAudioTrack()
        } else {
            let current = sound.first { $0.id == plexStreamAudio } ?? sound.first { $0.selected == true } ?? sound[0]
            availableAudioTracks = sound.map { $0.playerTrack(selected: $0.id == current.id) }
            currentAudioTrackId = current.trackId
        }

        let shown = plexSubtitleFile ?? (isPlexStream ? plexStreamSubtitle : nil)
        let extra = plexTracks.filter { $0.isSubtitle && (isPlexStream || $0.isTextFile) }
        availableSubtitleTracks = engine.getSubtitleTracks().filter { !$0.external } + extra.map { $0.playerTrack(selected: $0.id == shown) }
        currentSubtitleTrackId = shown.flatMap { id in extra.first { $0.id == id }?.trackId } ?? engine.getCurrentSubtitleTrack()
    }

    /// Picks what the server puts into the stream it is about to make: what was on before a
    /// reload, else what is remembered or preferred.
    func chooseStreamTracks() async {
        let sound = plexTracks.filter(\.isAudio), text = plexTracks.filter(\.isSubtitle)
        let soundRows = sound.map { $0.playerTrack(selected: false) }, textRows = text.map { $0.playerTrack(selected: false) }
        let service = TrackPreferenceService.shared

        var audio: Int?
        if let carried = carriedTracks {
            audio = Self.match(carried.audio, in: soundRows)
        } else {
            audio = service.recommendedAudioTrackIndex(
                tracks: soundRows.compactMap { track in track.lang.map { (track.id, $0) } }, mediaId: item.id, seriesId: trackPreferenceSeriesId, includeGlobal: false
            )
            if audio == nil, let language = await resolvedPreferredAudioLanguage() { audio = preferredAudioTrack(language: language, in: soundRows)?.id }
        }
        plexStreamAudio = sound.first { $0.trackId == audio }?.id

        var subtitle: Int?
        if let carried = carriedTracks {
            subtitle = Self.match(carried.subtitle, in: textRows)
        } else if subtitlesEnabled {
            subtitle = service.recommendedSubtitleTrackIndex(
                tracks: textRows.compactMap { track in track.lang.map { (track.id, $0) } }, mediaId: item.id, seriesId: trackPreferenceSeriesId, includeGlobal: false
            )
            if subtitle == nil, UserDefaults.standard.enableSubtitleAutoSelect, !UserDefaults.standard.preferredSubtitleLanguage.isEmpty {
                subtitle = preferredInternalSubtitleTrack(in: textRows)?.id
            }
        }
        let chosen = text.first { $0.trackId == subtitle }
        plexStreamSubtitle = chosen.flatMap { $0.isTextFile ? nil : $0.id }
        plexSubtitleFile = nil
        plexSubtitleToAttach = chosen.flatMap { $0.isTextFile ? $0 : nil }
    }

    /// On `.fileLoaded` of a stream: the text file `chooseStreamTracks` picked.
    func attachChosenPlexSubtitle() {
        guard let track = plexSubtitleToAttach else { return }
        plexSubtitleToAttach = nil
        attachPlexSubtitle(track)
    }

    /// True when `trackId` is one of the server's tracks and has been taken care of.
    func selectPlexTrack(_ trackId: Int) -> Bool {
        guard PlexTitleFile.Track.isPlexTrack(trackId), let track = plexTracks.first(where: { $0.trackId == trackId }) else { return false }
        if track.isAudio {
            guard track.id != plexStreamAudio else { return true }
            restartPlexStream { $0.audio = track.playerTrack(selected: true) }
        } else if track.isTextFile {
            if plexStreamSubtitle != nil, isPlexStream {
                restartPlexStream { $0.subtitle = track.playerTrack(selected: true) }
            } else {
                attachPlexSubtitle(track)
            }
        } else if track.id != plexStreamSubtitle {
            restartPlexStream { $0.subtitle = track.playerTrack(selected: true) }
        }
        return true
    }

    /// Turning subtitles off that the server draws into the picture needs a new stream.
    func removePlexSubtitle() {
        plexSubtitleFile = nil
        guard isPlexStream, plexStreamSubtitle != nil else { return }
        restartPlexStream { $0.subtitle = nil; $0.subtitleFile = nil }
    }

    private func restartPlexStream(_ change: (inout CarriedTracks) -> Void) {
        carriedTracks = nil
        carryTracks()
        if carriedTracks != nil { change(&carriedTracks!) }
        Task { await reloadPlexTitle() }
    }

    private func attachPlexSubtitle(_ track: PlexTitleFile.Track) {
        guard let source = plexSource, let path = track.key, let url = URL(string: "\(source.baseURL)\(path)") else { return }
        let row = track.playerTrack(selected: true)
        loadingSubtitleId = "\(track.trackId)"
        let title = item.id
        Task {
            do {
                var request = URLRequest(url: url, timeoutInterval: 20)
                request.setValue(source.token, forHTTPHeaderField: "X-Plex-Token")
                let data = try await Self.subtitleData(request)
                guard item.id == title else { return }
                let format = track.codec.map { $0 == "subrip" ? "srt" : $0 } ?? "srt"
                try showSubtitleFile(data, name: "plex-\(track.id).\(format)", title: row.displayName, language: row.lang)
                selectedExternalSubtitleId = nil
                plexSubtitleFile = track.id
                readTracks()
                refreshSubtitleCues()
            } catch {
                subtitleFailed("\(track.trackId)", error)
            }
            if loadingSubtitleId == "\(track.trackId)" { loadingSubtitleId = nil }
        }
    }
}
