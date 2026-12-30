//
//  PlexStreamSession.swift
//  FlixorMac
//
//  How Plex delivers a title: whether the server lets the original file be played, and a
//  stream it makes while the title plays (HLS), for a quality other than Original or when
//  the original can't be played.
//

import Foundation

/// How the playing Plex title reaches this Mac.
struct PlexDelivery: Equatable {
    enum Mode { case directPlay, directStream, transcode }
    var mode: Mode
    /// Why it isn't the original file, though that was wanted.
    var reason: String?

    var label: String {
        switch mode {
        case .directPlay: return String(localized: "Direct Play")
        case .directStream: return String(localized: "Direct Stream by Plex")
        case .transcode: return String(localized: "Transcoded by Plex")
        }
    }

    var summary: String { reason.map { "\(label) (\($0))" } ?? label }
}

struct PlexStreamSession {
    /// What to ask the server for.
    struct Request {
        let source: PlexPlaybackSource
        var quality = PlaybackQuality.original
        /// The picture may be passed on as it is.
        var allowsCopy = true
        /// The track the stream carries; nil: the server's choice.
        var audioStreamId: Int?
        /// Drawn into the picture by the server.
        var subtitleStreamId: Int?
        /// Where playback begins, so the server starts converting there.
        var startAt: Double?
        let headers: [String: String]

        fileprivate var root: String { "\(source.baseURL)/video/:/transcode/universal" }

        fileprivate func items(session: String, directPlay: Bool) -> [URLQueryItem] {
            var items = [
                URLQueryItem(name: "hasMDE", value: "1"),
                URLQueryItem(name: "path", value: "/library/metadata/\(source.ratingKey)"),
                URLQueryItem(name: "mediaIndex", value: "\(source.mediaIndex)"),
                URLQueryItem(name: "partIndex", value: "0"),
                URLQueryItem(name: "protocol", value: "hls"),
                URLQueryItem(name: "fastSeek", value: "1"),
                URLQueryItem(name: "directPlay", value: directPlay ? "1" : "0"),
                URLQueryItem(name: "directStream", value: quality == .original && allowsCopy && subtitleStreamId == nil ? "1" : "0"),
                URLQueryItem(name: "directStreamAudio", value: "1"),
                URLQueryItem(name: "videoQuality", value: "100"),
                URLQueryItem(name: "autoAdjustQuality", value: "0"),
                URLQueryItem(name: "subtitles", value: subtitleStreamId == nil ? "none" : "burn"),
                URLQueryItem(name: "audioBoost", value: "100"),
                URLQueryItem(name: "session", value: session),
                URLQueryItem(name: "X-Plex-Session-Identifier", value: session),
                URLQueryItem(name: "X-Plex-Client-Profile-Extra", value: directPlay ? "\(PlexStreamSession.anyFile)+\(PlexStreamSession.profile)" : PlexStreamSession.profile),
            ]
            if let startAt, startAt > 1 { items.append(URLQueryItem(name: "offset", value: "\(Int(startAt))")) }
            if let audioStreamId { items.append(URLQueryItem(name: "audioStreamID", value: "\(audioStreamId)")) }
            if let subtitleStreamId { items.append(URLQueryItem(name: "subtitleStreamID", value: "\(subtitleStreamId)")) }
            if let bitrate = quality.bitrate { items.append(URLQueryItem(name: "maxVideoBitrate", value: "\(bitrate)")) }
            if let resolution = quality.resolution { items.append(URLQueryItem(name: "videoResolution", value: resolution)) }
            for (name, value) in headers where name.hasPrefix("X-Plex-") { items.append(URLQueryItem(name: name, value: value)) }
            return items
        }
    }

    let id: String
    /// The session's own playlist, ready to play.
    let playlist: URL
    let delivery: PlexDelivery
    private let request: Request

    // MARK: - Decision

    /// Why the server won't hand out the original file (a bandwidth limit, say); nil when it will,
    /// or when it doesn't say.
    static func refusal(_ request: Request) async -> String? {
        guard let answer = try? await decision(request, session: UUID().uuidString.lowercased(), directPlay: true),
              let part = answer.part(request.source.mediaIndex), let decision = part.decision, decision != "directplay" else { return nil }
        let text = [answer.MediaContainer?.directPlayDecisionText, answer.MediaContainer?.transcodeDecisionText].compactMap { $0 }.joined(separator: " ")
        AppLogger.shared.info("[Player] Plex won't direct play this title", data: ["reason": text])
        if let limit = text.range(of: #"only (\d+) ?kbps"#, options: .regularExpression) {
            return String(localized: "server limit \(text[limit].filter(\.isNumber)) kbps")
        }
        return text.localizedCaseInsensitiveContains("bandwidth") ? String(localized: "server bandwidth limit") : String(localized: "Plex chose to stream it")
    }

    private struct Decision: Decodable {
        struct Container: Decodable { let directPlayDecisionText: String?, transcodeDecisionText: String?, Metadata: [Title]? }
        struct Title: Decodable { let Media: [Media]? }
        struct Media: Decodable { let Part: [Part]? }
        struct Part: Decodable { let decision: String?, Stream: [Stream]? }
        struct Stream: Decodable { let streamType: Int?, decision: String? }
        let MediaContainer: Container?

        /// The answer lists the file that was asked for, alone or among the title's files.
        func part(_ index: Int) -> Part? {
            let files = MediaContainer?.Metadata?.first?.Media ?? []
            return (files.count > 1 && files.indices.contains(index) ? files[index] : files.first)?.Part?.first
        }
    }

    private static func decision(_ request: Request, session: String, directPlay: Bool) async throws -> Decision {
        let text = try await get("\(request.root)/decision", request.items(session: session, directPlay: directPlay), request.headers)
        return try JSONDecoder().decode(Decision.self, from: Data(text.utf8))
    }

    // MARK: - Session

    /// Asks the server to start converting and waits until the first part is there.
    static func start(_ request: Request) async throws -> PlexStreamSession {
        let id = UUID().uuidString.lowercased()
        // The server only starts a session it has decided on first.
        let answer = try await decision(request, session: id, directPlay: false)
        let picture = answer.part(request.source.mediaIndex)?.Stream?.first { $0.streamType == 1 }?.decision
        let master = try await get("\(request.root)/start.m3u8", request.items(session: id, directPlay: false), request.headers)
        guard let path = lines(master).first(where: { !$0.hasPrefix("#") }),
              let folder = URL(string: "\(request.root)/"), let address = URL(string: path, relativeTo: folder)?.absoluteURL,
              var parts = URLComponents(url: address, resolvingAgainstBaseURL: false) else {
            throw failure(String(localized: "Plex couldn't convert this title."))
        }
        if parts.queryItems?.contains(where: { $0.name == "X-Plex-Token" }) != true {
            parts.queryItems = (parts.queryItems ?? []) + [URLQueryItem(name: "X-Plex-Token", value: request.source.token)]
        }
        guard let playlist = parts.url else { throw failure(String(localized: "Plex couldn't convert this title.")) }

        let session = PlexStreamSession(id: id, playlist: playlist, delivery: PlexDelivery(mode: picture == "copy" ? .directStream : .transcode), request: request)
        do {
            for _ in 0..<60 {
                if let text = try? await get(playlist.absoluteString, [], request.headers), text.contains("#EXTINF") { return session }
                try await Task.sleep(nanoseconds: 500_000_000)
            }
            throw failure(String(localized: "Plex took too long to convert this title."))
        } catch {
            await session.stop()
            throw error
        }
    }

    /// Tells the server it can stop converting.
    func stop() async {
        _ = try? await Self.get("\(request.root)/stop", [URLQueryItem(name: "session", value: id)], request.headers)
    }

    /// What this Mac plays, on top of Plex's generic profile.
    private static let profile = [
        "add-transcode-target(type=videoProfile&context=streaming&protocol=hls&container=mpegts&videoCodec=h264,hevc&audioCodec=aac,ac3,eac3&replace=true)",
        "add-limitation(scope=videoCodec&scopeName=hevc&type=upperBound&name=video.bitDepth&value=10)",
    ].joined(separator: "+")

    /// Both engines read nearly any file, so only the server's own limits should refuse one.
    private static let anyFile = "add-direct-play-profile(type=videoProfile&container=mkv,mp4,mov,m4v,avi,mpegts,ts,webm,wmv,asf&videoCodec=hevc,h264,av1,vp9,vp8,mpeg2video,mpeg4,vc1,wmv3&audioCodec=aac,ac3,eac3,mp3,mp2,truehd,dca,dts,flac,alac,opus,vorbis,pcm,wmav2,wmapro&subtitleCodec=*)"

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
