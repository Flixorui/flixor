//
//  PlayerViewModel+Tracks.swift
//  FlixorMac
//
//  Audio/subtitle tracks, external (Stremio) subtitles, remembered track preferences, subtitle styling and sync
//

import Foundation

extension PlayerViewModel {
    // MARK: - Subtitle Styling
    // Persisted per profile (UserDefaults subtitle* keys, shared with Settings) and
    // applied live. Affects text subtitles; styled ASS keeps its own styles and
    // bitmap subtitles (PGS/VobSub) can't be restyled.

    func setSubtitleFontSize(_ size: Int) {
        subtitleFontSize = size
        subtitleAppearance.fontSize = size
        ProfileSettings.shared.subtitleFontSize = size
        playbackEngine?.changeSubtitleStyle(.fontSize(size))
    }

    func setSubtitleBorderSize(_ size: Double) {
        subtitleBorderSize = size
        subtitleAppearance.borderSize = size
        ProfileSettings.shared.subtitleBorderSize = size
        playbackEngine?.changeSubtitleStyle(.borderSize(size))
    }

    /// Background box opacity 0...1 (0 = no box).
    func setSubtitleBackgroundOpacity(_ opacity: Double) {
        let clamped = min(1, max(0, opacity))
        subtitleBackgroundOpacity = clamped
        subtitleAppearance.backgroundOpacity = clamped
        ProfileSettings.shared.subtitleBackgroundOpacity = clamped
        playbackEngine?.changeSubtitleStyle(.background(color: subtitleAppearance.backgroundColor, opacity: clamped))
    }

    /// Font family name ("" = default sans-serif).
    func setSubtitleFont(_ family: String) {
        subtitleAppearance.fontName = family
        UserDefaults.standard.subtitleFontName = family
        playbackEngine?.changeSubtitleStyle(.font(family))
    }

    func setSubtitleBold(_ bold: Bool) {
        subtitleAppearance.bold = bold
        UserDefaults.standard.subtitleBold = bold
        playbackEngine?.changeSubtitleStyle(.bold(bold))
    }

    /// Vertical position, mpv `sub-pos` (0 = top ... 100 = bottom).
    func setSubtitlePosition(_ position: Int) {
        let clamped = min(150, max(0, position))
        subtitleAppearance.position = clamped
        UserDefaults.standard.subtitlePosition = clamped
        playbackEngine?.changeSubtitleStyle(.position(clamped))
    }

    /// Text colour as "#RRGGBB".
    func setSubtitleTextColor(_ hex: String) {
        subtitleAppearance.textColor = hex
        UserDefaults.standard.subtitleTextColor = hex
        playbackEngine?.changeSubtitleStyle(.textColor(hex))
    }

    /// Outline colour as "#RRGGBB".
    func setSubtitleBorderColor(_ hex: String) {
        subtitleAppearance.borderColor = hex
        UserDefaults.standard.subtitleBorderColor = hex
        playbackEngine?.changeSubtitleStyle(.borderColor(hex))
    }

    /// Background box colour as "#RRGGBB" (visible when the opacity is above 0).
    func setSubtitleBackgroundColor(_ hex: String) {
        subtitleAppearance.backgroundColor = hex
        UserDefaults.standard.subtitleBackgroundColor = hex
        playbackEngine?.changeSubtitleStyle(.background(color: hex, opacity: subtitleAppearance.backgroundOpacity))
    }

    /// Replaces the whole appearance (e.g. a preset or "reset"), saves and applies it.
    func setSubtitleAppearance(_ appearance: SubtitleAppearance) {
        let defaults = UserDefaults.standard
        defaults.subtitleFontName = appearance.fontName
        defaults.subtitleBold = appearance.bold
        defaults.subtitlePosition = appearance.position
        defaults.subtitleTextColor = appearance.textColor
        defaults.subtitleBorderColor = appearance.borderColor
        defaults.subtitleBackgroundColor = appearance.backgroundColor
        ProfileSettings.shared.subtitleFontSize = appearance.fontSize
        ProfileSettings.shared.subtitleBorderSize = appearance.borderSize
        ProfileSettings.shared.subtitleBackgroundOpacity = appearance.backgroundOpacity
        applySubtitleAppearanceFromDefaults()
    }

    /// Loads the profile's saved appearance into the published state and applies it to mpv.
    func applySubtitleAppearanceFromDefaults() {
        let appearance = SubtitleAppearance.fromDefaults()
        subtitleAppearance = appearance
        subtitleFontSize = appearance.fontSize
        subtitleBorderSize = appearance.borderSize
        subtitleBackgroundOpacity = appearance.backgroundOpacity
        playbackEngine?.applySubtitleAppearance(appearance)
    }

    /// Called on every file-loaded: subtitle appearance + SDH filter, then the
    /// rest of the per-file engine state (aspect, speed sync, subtitle cues/hash).
    func applySubtitleStyling() {
        applySubtitleAppearanceFromDefaults()
        // Every engine starts with this off
        if subtitleFilterSDH { playbackEngine?.setSubtitleFilterSDH(true) }
        applyEngineStateForLoadedFile()
    }

    // MARK: - Audio/Subtitle Sync

    func setAudioDelay(_ seconds: Double) {
        audioDelay = seconds
        playbackEngine?.setAudioDelay(seconds)
        print("🔊 [Player] Audio delay set to \(seconds)s")
    }

    func setSubtitleDelay(_ seconds: Double) {
        subtitleDelay = seconds
        playbackEngine?.setSubtitleDelay(seconds)
        print("💬 [Player] Subtitle delay set to \(seconds)s")
    }

    func resetSyncOffsets() {
        setAudioDelay(0)
        setSubtitleDelay(0)
    }

    // MARK: - Track Management (MPV only)

    /// Load available audio and subtitle tracks (MPV only)
    func loadTracks() {
        guard let engine = playbackEngine else {
            return
        }

        readTracks()

        print("🎵 [Player] Loaded \(availableAudioTracks.count) audio tracks")
        print("💬 [Player] Loaded \(availableSubtitleTracks.count) subtitle tracks")

        defer { refreshSubtitleCues() }

        if sourceKind == .stream {
            print("💬 [Player] Stream subtitle options: internal=\(availableSubtitleTracks.count), external=\(availableExternalSubtitleOptions.count)")
            return
        }

        if subtitlesEnabled {
            print("💬 [Player] Subtitles enabled by preference, track: \(currentSubtitleTrackId ?? -1)")
        } else {
            // User prefers subtitles off - disable them
            engine.disableSubtitles()
            currentSubtitleTrackId = nil
            print("💬 [Player] Subtitles disabled by preference")
        }
    }

    /// Picks up track changes mpv reports after loading (external subtitles added,
    /// selection changed) without re-applying preferences, which `loadTracks` does.
    func refreshTrackListsFromEngine() {
        let previousSubtitle = currentSubtitleTrackId
        readTracks()
        if currentSubtitleTrackId != previousSubtitle {
            refreshSubtitleCues()
        }
    }

    /// Set audio track (MPV only)
    /// - Parameter remember: Save the track's language for this title/show
    ///   ("Remember Track Selection"). Pass `false` for automatic selection.
    func setAudioTrack(_ trackId: Int, remember: Bool = true) {
        guard let engine = playbackEngine else {
            return
        }

        if !selectPlexTrack(trackId) {
            engine.setAudioTrack(trackId)
            currentAudioTrackId = trackId
        }

        if remember, let lang = availableAudioTracks.first(where: { $0.id == trackId })?.lang, !lang.isEmpty {
            TrackPreferenceService.shared.saveAudioPreference(for: item.id, languageCode: lang)
            if let seriesId = trackPreferenceSeriesId {
                TrackPreferenceService.shared.saveSeriesAudioPreference(for: seriesId, languageCode: lang)
            }
        }
    }

    /// Set subtitle track (MPV only)
    func setSubtitleTrack(_ trackId: Int, remember: Bool = true) {
        guard let engine = playbackEngine else {
            return
        }

        if !selectPlexTrack(trackId) {
            plexSubtitleFile = nil
            engine.setSubtitleTrack(trackId)
            currentSubtitleTrackId = trackId
        }
        selectedExternalSubtitleId = nil

        if remember, let lang = availableSubtitleTracks.first(where: { $0.id == trackId })?.lang, !lang.isEmpty {
            saveSubtitleLanguagePreference(lang)
        }
        if remember {
            subtitlesEnabled = true  // Remember that user wants subtitles
        }
        refreshSubtitleCues()
        print("💬 [Player] Subtitle track set to \(trackId) (remember: \(remember))")
    }

    /// Disable subtitles (MPV only)
    func disableSubtitles() {
        guard let engine = playbackEngine else {
            return
        }

        engine.disableSubtitles()
        removePlexSubtitle()
        currentSubtitleTrackId = nil
        selectedExternalSubtitleId = nil
        subtitlesEnabled = false  // Remember that user wants subtitles off
        saveSubtitleLanguagePreference("none")
        refreshSubtitleCues()
        print("💬 [Player] Subtitles disabled, preference saved: disabled")
    }

    private func saveSubtitleLanguagePreference(_ languageCode: String) {
        TrackPreferenceService.shared.saveSubtitlePreference(for: item.id, languageCode: languageCode)
        if let seriesId = trackPreferenceSeriesId {
            TrackPreferenceService.shared.saveSeriesSubtitlePreference(for: seriesId, languageCode: languageCode)
        }
    }

    /// Show-level id for remembered tracks: the Plex show, or the addon series
    /// (stream episodes have no grandparent rating key).
    var trackPreferenceSeriesId: String? {
        if let key = item.grandparentRatingKey { return key }
        return streamPlaybackItem.flatMap { StreamSeriesRef(item: $0)?.baseId }
    }

    /// True once the user has turned subtitles off. Never having chosen is not
    /// "off": automatic selection is on by default and must still work then.
    var subtitlesTurnedOff: Bool {
        UserDefaults.standard.object(forKey: "playerSubtitlesEnabled") != nil && !subtitlesEnabled
    }

    /// Applies the audio/subtitle language the user last picked for this title,
    /// or for its show. Only per-title and per-show choices are used; a global
    /// "most used" language would leak one choice into unrelated titles.
    /// - Returns: Which track types were set from a remembered choice.
    @discardableResult
    func applyRememberedTrackPreferences() -> (audio: Bool, subtitle: Bool) {
        guard let engine = playbackEngine else { return (false, false) }
        let service = TrackPreferenceService.shared
        var applied: (audio: Bool, subtitle: Bool) = (false, false)

        let audioTracks = availableAudioTracks.compactMap { track in track.lang.map { (index: track.id, languageCode: $0) } }
        if let trackId = service.recommendedAudioTrackIndex(
            tracks: audioTracks, mediaId: item.id, seriesId: trackPreferenceSeriesId, includeGlobal: false
        ) {
            if trackId != currentAudioTrackId { setAudioTrack(trackId, remember: false) }
            applied.audio = true
        }

        let subtitleTracks = availableSubtitleTracks.compactMap { track in track.lang.map { (index: track.id, languageCode: $0) } }
        if let trackId = service.recommendedSubtitleTrackIndex(
            tracks: subtitleTracks, mediaId: item.id, seriesId: trackPreferenceSeriesId, includeGlobal: false
        ) {
            if trackId == -1 {
                engine.disableSubtitles()
                currentSubtitleTrackId = nil
            } else if trackId != currentSubtitleTrackId {
                setSubtitleTrack(trackId, remember: false)
            }
            applied.subtitle = true
        }

        if applied.audio || applied.subtitle {
            print("🎵 [Player] Applied remembered tracks (audio: \(applied.audio), subtitles: \(applied.subtitle))")
        }

        // Plex: preferred languages fill in what wasn't remembered.
        // (Addon streams do this in applyStreamTrackAutoSelectionIfNeeded.)
        if sourceKind == .plex {
            applyPlexTrackPreferences(skipAudio: applied.audio, skipSubtitles: applied.subtitle)
        }
        refreshSubtitleCues()
        return applied
    }

    // MARK: - Preferred languages

    /// The preferred audio language with "Original language" resolved to the
    /// title's original language (TMDB). Nil when unset or unresolvable.
    func resolvedPreferredAudioLanguage() async -> String? {
        let preference = UserDefaults.standard.preferredAudioLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !preference.isEmpty else { return nil }
        if preference.lowercased() == PlaybackLanguagePreference.original {
            // Bounded: switching audio long after playback started would be jarring
            let item = self.item
            let stream = streamPlaybackItem
            let lookup = Task { await OriginalLanguageResolver.shared.originalLanguage(for: item, stream: stream) }
            let timeout = Task {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if !Task.isCancelled { lookup.cancel() }
            }
            defer { timeout.cancel() }
            return await lookup.value
        }
        return preference
    }

    /// Preferred audio/subtitle languages for Plex playback, applied after
    /// remembered per-title choices (which win). Subtitles follow the existing
    /// on/off preference: they are only switched when subtitles are on.
    private func applyPlexTrackPreferences(skipAudio: Bool, skipSubtitles: Bool) {
        if !skipSubtitles, subtitlesEnabled, UserDefaults.standard.enableSubtitleAutoSelect,
           !UserDefaults.standard.preferredSubtitleLanguage.trimmingCharacters(in: .whitespaces).isEmpty,
           let match = preferredInternalSubtitleTrack(), match.id != currentSubtitleTrackId {
            setSubtitleTrack(match.id, remember: false)
            print("💬 [Player] Preferred subtitle language -> track \(match.id) (\(match.lang ?? "?"))")
        }

        guard !skipAudio, !UserDefaults.standard.preferredAudioLanguage.isEmpty else { return }
        let audioAtStart = currentAudioTrackId
        languageSelectionTask?.cancel()
        languageSelectionTask = Task { [weak self] in
            guard let self, let language = await self.resolvedPreferredAudioLanguage(), !Task.isCancelled else { return }
            // Don't override a choice the user made while the language was resolving
            guard self.currentAudioTrackId == audioAtStart,
                  let match = self.preferredAudioTrack(language: language),
                  match.id != self.currentAudioTrackId else { return }
            self.setAudioTrack(match.id, remember: false)
            print("🎵 [Player] Preferred audio language \(language) -> track \(match.id)")
        }
    }

    func loadExternalSubtitle(_ subtitle: StremioSubtitleCandidate) {
        guard sourceKind == .stream, loadingSubtitleId != subtitle.id else { return }
        loadingSubtitleId = subtitle.id
        Task {
            do {
                try await attachExternalSubtitle(subtitle)
            } catch {
                subtitleFailed(subtitle.id, error)
            }
            if loadingSubtitleId == subtitle.id { loadingSubtitleId = nil }
        }
    }

    func subtitleFailed(_ id: String, _ error: Error) {
        AppLogger.shared.error("[Player] A subtitle file did not load", data: ["subtitleId": id, "error": error.localizedDescription])
        guard loadingSubtitleId == id else { return }
        failedSubtitleId = id
        show(notice: String(localized: "The subtitles couldn’t be loaded"))
    }

    func applyStreamTrackAutoSelectionIfNeeded(skipAudio: Bool = false, skipSubtitles: Bool = false) async {
        guard sourceKind == .stream else { return }

        if !skipAudio {
            let audioAtStart = currentAudioTrackId
            if let language = await resolvedPreferredAudioLanguage(),
               currentAudioTrackId == audioAtStart,
               let audioMatch = preferredAudioTrack(language: language),
               audioMatch.id != currentAudioTrackId {
                setAudioTrack(audioMatch.id, remember: false)
            }
        }

        guard !skipSubtitles else { return }

        // "Subtitles off" wins over automatic selection, same as Plex.
        if subtitlesTurnedOff {
            playbackEngine?.disableSubtitles()
            currentSubtitleTrackId = nil
            refreshSubtitleCues()
            return
        }

        guard UserDefaults.standard.enableSubtitleAutoSelect else { return }

        let internalMatch = preferredInternalSubtitleTrack()
        let externalMatch = preferredExternalSubtitleCandidate()
        let preference = UserDefaults.standard.subtitleSourcePreference

        switch preference {
        case .internal:
            if let internalMatch {
                setSubtitleTrack(internalMatch.id, remember: false)
            } else if let externalMatch {
                do { try await attachExternalSubtitle(externalMatch, remember: false) } catch {}
            }
        case .external:
            if let externalMatch {
                do { try await attachExternalSubtitle(externalMatch, remember: false) } catch {}
            } else if let internalMatch {
                setSubtitleTrack(internalMatch.id, remember: false)
            }
        case .any:
            if let internalMatch {
                setSubtitleTrack(internalMatch.id, remember: false)
            } else if let externalMatch {
                do { try await attachExternalSubtitle(externalMatch, remember: false) } catch {}
            }
        }
    }

    /// Best audio track for a language code (region variants and ISO 639-1/-2 aware).
    func preferredAudioTrack(language: String, in tracks: [PlayerTrack]? = nil) -> PlayerTrack? {
        let tracks = tracks ?? availableAudioTracks
        return LanguageMatcher.bestMatch(
            in: tracks,
            preference: language,
            lang: { $0.lang },
            title: { $0.title },
            isDefault: { $0.isDefault }
        ).map { tracks[$0] }
    }

    /// Best embedded subtitle track for the preferred subtitle language; forced
    /// (signs-only) tracks only when nothing else matches. With no preference
    /// set, the first track (previous behaviour).
    func preferredInternalSubtitleTrack(in tracks: [PlayerTrack]? = nil) -> PlayerTrack? {
        let tracks = tracks ?? availableSubtitleTracks
        let preferredLanguage = UserDefaults.standard.preferredSubtitleLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !preferredLanguage.isEmpty else { return tracks.first }
        return LanguageMatcher.bestMatch(
            in: tracks,
            preference: preferredLanguage,
            lang: { $0.lang },
            title: { $0.title },
            isForced: { $0.forced || ($0.title?.lowercased().contains("forced") ?? false) },
            isDefault: { $0.isDefault }
        ).map { tracks[$0] }
    }

    /// Best addon subtitle for the preferred subtitle language (first one when unset).
    func preferredExternalSubtitleCandidate(in candidates: [StremioSubtitleCandidate]? = nil) -> StremioSubtitleCandidate? {
        let options = candidates ?? availableExternalSubtitleOptions
        let preferredLanguage = UserDefaults.standard.preferredSubtitleLanguage.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !preferredLanguage.isEmpty else { return options.first }
        return LanguageMatcher.bestMatch(
            in: options,
            preference: preferredLanguage,
            lang: { $0.lang },
            title: { _ in nil }
        ).map { options[$0] }
    }

    /// - Parameter remember: Save this as the user's choice. Pass `false` for automatic selection.
    func attachExternalSubtitle(_ subtitle: StremioSubtitleCandidate, remember: Bool = true) async throws {
        guard let remoteURL = URL(string: subtitle.url) else {
            throw NSError(domain: "PlayerError", code: -2, userInfo: [NSLocalizedDescriptionKey: String(localized: "Invalid subtitle URL")])
        }

        let title = item.id
        let data = try await Self.subtitleData(URLRequest(url: remoteURL, timeoutInterval: 20))
        guard item.id == title else { return }
        let format = subtitle.format.flatMap { $0.isEmpty ? nil : $0 } ?? (remoteURL.pathExtension.isEmpty ? "srt" : remoteURL.pathExtension)
        try showSubtitleFile(data, name: "\(subtitle.id).\(format)", title: subtitle.addonName ?? subtitle.lang.uppercased(), language: subtitle.lang)
        selectedExternalSubtitleId = subtitle.id
        if remember {
            subtitlesEnabled = true
            // Also replaces a remembered "off", which now carries across the series.
            saveSubtitleLanguagePreference(subtitle.lang)
        }

        try? await Task.sleep(nanoseconds: 200_000_000)
        readTracks()
        refreshSubtitleCues()

        AppLogger.shared.info("[Stremio] External subtitle loaded", data: [
            "subtitleId": subtitle.id,
            "language": subtitle.lang,
        ])
    }

    /// The file's contents; an error page or an empty answer is not a subtitle file.
    static func subtitleData(_ request: URLRequest) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 200
        guard (200..<300).contains(status), !data.isEmpty, !data.starts(with: Data("<!DOCTYPE".utf8)), !data.starts(with: Data("<html".utf8)) else {
            throw NSError(domain: "PlayerError", code: status, userInfo: [NSLocalizedDescriptionKey: String(localized: "The server sent no subtitles (error \(status))")])
        }
        return data
    }

    /// Replaces the subtitle file added before, and shows this one.
    func showSubtitleFile(_ data: Data, name: String, title: String?, language: String?) throws {
        guard let engine = playbackEngine else {
            throw NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: String(localized: "The player isn’t ready")])
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("FlixorMac-StremioSubs", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        // Ids come from addons: a slash in one is not a folder.
        let file = folder.appendingPathComponent(name.replacingOccurrences(of: "/", with: "_"))
        cleanupExternalSubtitleFiles()
        try data.write(to: file, options: .atomic)
        externalSubtitleTempFiles = [file]
        externalSubtitleTitle = title
        externalSubtitleLanguage = language
        plexSubtitleFile = nil
        failedSubtitleId = nil
        engine.addExternalSubtitleFile(path: file.path, title: title, language: language, select: true)
    }

    func cleanupExternalSubtitleFiles() {
        externalSubtitleTempFiles.forEach { url in
            try? FileManager.default.removeItem(at: url)
        }
        externalSubtitleTempFiles.removeAll()
        playbackEngine?.clearExternalSubtitleTracks()
    }
}
