//
//  PlexStreamSession.swift
//  FlixorMac
//
//  A title Plex converts while it plays, as HLS: for a quality other than Original, or
//  when the original file can't be played directly.
//

import Foundation

struct PlexStreamSession {
    let id: String
    /// The session's own playlist, ready to play.
    let playlist: URL

    /// Asks the server to start converting and waits until the first part is there.
    static func start(
        baseURL: String, token: String, ratingKey: String, mediaIndex: Int, quality: PlaybackQuality, headers: [String: String]
    ) async throws -> PlexStreamSession {
        let id = UUID().uuidString.lowercased()
        var items = [
            URLQueryItem(name: "hasMDE", value: "1"),
            URLQueryItem(name: "path", value: "/library/metadata/\(ratingKey)"),
            URLQueryItem(name: "mediaIndex", value: "\(mediaIndex)"),
            URLQueryItem(name: "partIndex", value: "0"),
            URLQueryItem(name: "protocol", value: "hls"),
            URLQueryItem(name: "fastSeek", value: "1"),
            URLQueryItem(name: "directPlay", value: "0"),
            // Original: repackage the video as it is where possible.
            URLQueryItem(name: "directStream", value: quality == .original ? "1" : "0"),
            URLQueryItem(name: "directStreamAudio", value: "1"),
            URLQueryItem(name: "videoQuality", value: "100"),
            URLQueryItem(name: "autoAdjustQuality", value: "0"),
            URLQueryItem(name: "subtitles", value: "none"),
            URLQueryItem(name: "audioBoost", value: "100"),
            URLQueryItem(name: "session", value: id),
            URLQueryItem(name: "X-Plex-Session-Identifier", value: id),
            URLQueryItem(name: "X-Plex-Client-Profile-Extra", value: profile),
        ]
        if let bitrate = quality.bitrate { items.append(URLQueryItem(name: "maxVideoBitrate", value: "\(bitrate)")) }
        if let resolution = quality.resolution { items.append(URLQueryItem(name: "videoResolution", value: resolution)) }
        for (name, value) in headers where name.hasPrefix("X-Plex-") { items.append(URLQueryItem(name: name, value: value)) }

        let root = "\(baseURL)/video/:/transcode/universal"
        // The server only starts a session it has decided on first.
        _ = try await get("\(root)/decision", items, headers)
        let master = try await get("\(root)/start.m3u8", items, headers)
        guard let path = lines(master).first(where: { !$0.hasPrefix("#") }),
              let folder = URL(string: "\(root)/"), let address = URL(string: path, relativeTo: folder)?.absoluteURL,
              var parts = URLComponents(url: address, resolvingAgainstBaseURL: false) else {
            throw failure(String(localized: "Plex couldn't convert this title."))
        }
        if parts.queryItems?.contains(where: { $0.name == "X-Plex-Token" }) != true {
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "X-Plex-Token", value: token)]
        }
        guard let playlist = parts.url else { throw failure(String(localized: "Plex couldn't convert this title.")) }

        for _ in 0..<60 {
            if let text = try? await get(playlist.absoluteString, [], headers), text.contains("#EXTINF") {
                return PlexStreamSession(id: id, playlist: playlist)
            }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        throw failure(String(localized: "Plex took too long to convert this title."))
    }

    /// What this Mac plays, on top of Plex's generic profile.
    private static let profile = [
        "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264,hevc&audioCodec=aac,ac3,eac3&replace=true)",
        "add-limitation(scope=videoCodec&scopeName=hevc&type=upperBound&name=video.bitDepth&value=10)",
    ].joined(separator: "+")

    private static func lines(_ text: String) -> [String] {
        text.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func get(_ address: String, _ items: [URLQueryItem], _ headers: [String: String]) async throws -> String {
        guard var parts = URLComponents(string: address) else { throw failure(String(localized: "Invalid stream URL")) }
        if !items.isEmpty { parts.queryItems = items }
        // "+" means a space to the server unless it is written out.
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw failure(String(localized: "Invalid stream URL")) }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            throw failure(String(localized: "Plex couldn't convert this title (error \(status))."), code: status)
        }
        return String(decoding: data, as: UTF8.self)
    }

    private static func failure(_ message: String, code: Int = -1) -> NSError {
        NSError(domain: "PlexStream", code: code, userInfo: [NSLocalizedDescriptionKey: message])
    }
}
