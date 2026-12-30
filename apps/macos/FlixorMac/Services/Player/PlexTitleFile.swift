//
//  PlexTitleFile.swift
//  FlixorMac
//
//  The file of a Plex title that plays, as its server describes it: where it is, and its tracks.
//  A stream Plex makes carries one audio track and no subtitles, so the player lists the file's
//  own tracks then; subtitle files kept beside the video are only known to the server.
//

import Foundation

struct PlexTitleFile {
    struct Track: Decodable {
        let id: Int
        let streamType: Int?
        let codec: String?
        let channels: Int?
        let title: String?
        let language: String?
        let languageTag: String?
        let languageCode: String?
        /// "TrueHD 7.1 Atmos", "DTS:X"…
        let displayTitle: String?
        let extendedDisplayTitle: String?
        /// Where a separate file is; tracks inside the video have none.
        let key: String?
        let isDefault: Bool?
        let forced: Bool?
        let hearingImpaired: Bool?
        let selected: Bool?

        enum CodingKeys: String, CodingKey {
            case id, streamType, codec, channels, title, language, languageTag, languageCode, displayTitle, extendedDisplayTitle, key, forced, hearingImpaired, selected
            case isDefault = "default"
        }

        var isAudio: Bool { streamType == 2 }
        var isSubtitle: Bool { streamType == 3 }
        /// Pictures (PGS, VobSub) can only be drawn into the video by the server.
        var isTextFile: Bool { key != nil && !["pgs", "vobsub", "dvd_subtitle", "hdmv_pgs_subtitle", "dvb_subtitle"].contains(codec ?? "") }

        /// Above any number an engine gives its own tracks.
        private static let firstTrackId = 100_000_000
        var trackId: Int { Self.firstTrackId + id }
        static func isPlexTrack(_ trackId: Int) -> Bool { trackId >= firstTrackId }

        func playerTrack(selected: Bool) -> PlayerTrack {
            var track = PlayerTrack()
            track.id = trackId
            track.type = isAudio ? "audio" : "sub"
            track.title = title?.isEmpty == false ? title : nil
            track.lang = languageCode ?? languageTag
            if track.title == nil, track.lang == nil { track.title = displayTitle }
            track.selected = selected
            track.isDefault = isDefault == true
            track.forced = forced == true
            track.hearingImpaired = hearingImpaired == true
            track.codec = codec
            track.channels = channels
            let names = [title, displayTitle, extendedDisplayTitle].compactMap { $0?.lowercased() }.joined(separator: " ")
            if isAudio, names.contains("atmos") { track.objects = "Dolby Atmos" } else if isAudio, names.contains("dts:x") || names.contains("dts-x") { track.objects = "DTS:X" }
            track.isCommentary = names.contains("commentary")
            return track
        }
    }

    private struct Answer: Decodable {
        struct Container: Decodable { let Metadata: [Title]? }
        struct Title: Decodable { let parentRatingKey: String?, grandparentRatingKey: String?, Media: [Media]? }
        struct Media: Decodable { let width: Int?, height: Int?, Part: [Part]? }
        struct Part: Decodable { let key: String?, file: String?, Stream: [Track]? }
        let MediaContainer: Container
    }

    /// Path of the original file on the server.
    let path: String?
    /// The file's name, as the release was called.
    let name: String?
    let width: Int?
    let height: Int?
    let tracks: [Track]
    let seasonKey: String?
    let showKey: String?

    /// Always asks the server: a file's address changes when Plex rescans.
    static func read(_ source: PlexPlaybackSource, headers: [String: String]) async throws -> PlexTitleFile {
        guard let url = URL(string: "\(source.baseURL)/library/metadata/\(source.ratingKey)") else {
            throw failure(String(localized: "Invalid stream URL"))
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw failure(status == 404 ? String(localized: "This title is no longer on \(source.serverName ?? "Plex").")
                : String(localized: "\(source.serverName ?? "Plex") didn’t answer (error \(status))."))
        }
        let title = try JSONDecoder().decode(Answer.self, from: data).MediaContainer.Metadata?.first
        let files = title?.Media ?? []
        let file = files.indices.contains(source.mediaIndex) ? files[source.mediaIndex] : files.first
        let part = file?.Part?.first
        return PlexTitleFile(
            path: part?.key, name: part?.file.map { $0.components(separatedBy: CharacterSet(charactersIn: "/\\")).last ?? $0 },
            width: file?.width, height: file?.height, tracks: part?.Stream ?? [],
            seasonKey: title?.parentRatingKey, showKey: title?.grandparentRatingKey
        )
    }

    private static func failure(_ message: String) -> NSError {
        NSError(domain: "PlayerError", code: -1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
