//
//  StageAIStandin.swift
//  FlixorTV
//
//  DEBUG only: with the launch argument  -stageAIStandin http://localhost:8841
//  the requests the shared AIEngine makes to api.openai.com and
//  api.anthropic.com go to a local stand-in (apps/tvos/scripts/ai-standin.py)
//  instead, so the AI features can be driven without a real key. AIEngine is
//  unchanged: its ephemeral URLSession picks up this protocol. With it,
//  -stageAIDemo also turns AI on with a made-up Anthropic key (UI tests).
//  Not compiled into Release.
//

import Foundation
import ObjectiveC

enum StageAIStandin {
    /// Installs the redirect when the launch argument asks for it. Safe to call more than once.
    @MainActor static func installIfRequested() {
        #if DEBUG
        guard !installed, let raw = UserDefaults.standard.string(forKey: "stageAIStandin"),
              let url = URL(string: raw), let host = url.host, ["localhost", "127.0.0.1"].contains(host) else { return }
        installed = true
        StageAIStandinProtocol.target = url
        URLProtocol.registerClass(StageAIStandinProtocol.self)
        // AIEngine builds its session from `.ephemeral`; add the protocol to every such configuration.
        let cls: AnyClass = URLSessionConfiguration.self
        if let original = class_getClassMethod(cls, NSSelectorFromString("ephemeralSessionConfiguration")),
           let replacement = class_getClassMethod(cls, #selector(URLSessionConfiguration.stageAIStandinEphemeral)) {
            method_exchangeImplementations(original, replacement)
        }
        print("[AI] Stand-in: provider requests go to \(host):\(url.port ?? 80)")
        // -stageAIDemo: AI on with Anthropic and a made-up key, for the UI tests.
        if ProcessInfo.processInfo.arguments.contains("-stageAIDemo") {
            let settings = AISettings.shared
            settings.isEnabled = true
            if settings.engine == .apple { settings.engine = .anthropic }
            if !settings.hasKey(for: settings.engine) {
                settings.setAPIKey("sk-ant-standin-demo-" + UUID().uuidString.lowercased(), for: settings.engine)
            }
        }
        #endif
    }

    #if DEBUG
    private static var installed = false
    #endif
}

#if DEBUG
extension URLSessionConfiguration {
    /// Swapped with `ephemeralSessionConfiguration`: calling it calls the original.
    @objc class func stageAIStandinEphemeral() -> URLSessionConfiguration {
        let config = stageAIStandinEphemeral()
        config.protocolClasses = [StageAIStandinProtocol.self] + (config.protocolClasses ?? [])
        return config
    }
}

/// Forwards provider requests to the stand-in, streaming its answer back as it arrives.
final class StageAIStandinProtocol: URLProtocol, URLSessionDataDelegate, @unchecked Sendable {
    nonisolated(unsafe) static var target: URL?
    private static let hosts: Set<String> = ["api.openai.com", "api.anthropic.com"]
    private static let forwarder: URLSession = URLSession(configuration: .default, delegate: Relay.shared, delegateQueue: nil)

    private var forwardTask: URLSessionDataTask?

    override class func canInit(with request: URLRequest) -> Bool {
        guard target != nil, let host = request.url?.host else { return false }
        return hosts.contains(host)
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let target = Self.target, let original = request.url,
              var parts = URLComponents(url: original, resolvingAgainstBaseURL: false) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        parts.scheme = target.scheme
        parts.host = target.host
        parts.port = target.port
        var forwarded = request
        forwarded.url = parts.url
        forwarded.timeoutInterval = 120
        if forwarded.httpBody == nil, let stream = request.httpBodyStream {
            forwarded.httpBody = Self.read(stream)
        }
        let task = Self.forwarder.dataTask(with: forwarded)
        Relay.shared.register(task, for: self)
        self.forwardTask = task
        task.resume()
    }

    override func stopLoading() {
        forwardTask?.cancel()
        forwardTask = nil
    }

    private static func read(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 16_384)
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 { break }
            data.append(buffer, count: count)
        }
        return data
    }

    fileprivate func received(_ response: URLResponse) {
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
    }
    fileprivate func received(_ data: Data) { client?.urlProtocol(self, didLoad: data) }
    fileprivate func finished(_ error: Error?) {
        if let error { client?.urlProtocol(self, didFailWithError: error) } else { client?.urlProtocolDidFinishLoading(self) }
    }

    /// The forwarding session's delegate: hands each task's events to its protocol.
    private final class Relay: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        static let shared = Relay()
        private let lock = NSLock()
        private var owners: [Int: StageAIStandinProtocol] = [:]

        func register(_ task: URLSessionTask, for owner: StageAIStandinProtocol) {
            lock.lock(); owners[task.taskIdentifier] = owner; lock.unlock()
        }

        private func owner(_ task: URLSessionTask, remove: Bool = false) -> StageAIStandinProtocol? {
            lock.lock(); defer { lock.unlock() }
            return remove ? owners.removeValue(forKey: task.taskIdentifier) : owners[task.taskIdentifier]
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
            owner(dataTask)?.received(response)
            completionHandler(.allow)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            owner(dataTask)?.received(data)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            owner(task, remove: true)?.finished(error)
        }
    }
}
#endif

#if DEBUG
/// DEBUG: `-stageAIToolProbe` runs every Ask Flixor tool once with a sample
/// argument, against the real services and no AI provider, and logs one line
/// per tool: how many refs it returned and the first few titles.
enum StageAIToolProbe {
    @MainActor static func runIfRequested() {
        guard ProcessInfo.processInfo.arguments.contains("-stageAIToolProbe") else { return }
        Task.detached {
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            let samples: [String: String] = [
                "search_titles": #"{"query":"Inception","type":"any"}"#,
                "title_details": #"{"ref":"tmdb:movie:27205"}"#,
                "search_people": #"{"query":"Christopher Nolan"}"#,
                "person_credits": #"{"person_ref":"tmdb:person:525"}"#,
                "search_studios_networks": #"{"query":"A24"}"#,
                "titles_from": #"{"ref":"tmdb:company:41077","type":"movie","sort":"popular"}"#,
                "search_collections": #"{"query":"Dune"}"#,
                "search_my_library": #"{"query":"the"}"#,
                "my_watchlist": "{}",
                "my_recent_history": "{}",
                "upcoming_episodes": "{}",
            ]
            let toolbox = AskToolbox()
            for tool in toolbox.tools() {
                let result = await tool.run(Data((samples[tool.name] ?? "{}").utf8))
                print("[AIProbe] \(tool.name): \(summary(result))")
            }
            let genre = await tool(toolbox, "search_my_library", #"{"query":"something funny and short"}"#)
            print("[AIProbe] search_my_library (genre, length): \(summary(genre))")
            let watched = await StageAskPlexData.watchedTitles()
            print("[AIProbe] why taste from Plex: \(watched.count) titles; \(watched.prefix(3).map(\.title).joined(separator: " | "))")
            if let show = watched.first(where: { $0.key.hasPrefix("tv:") && $0.started }), let id = Int(show.key.dropFirst(3)) {
                let progress = await AIRecapService.progress(tmdbId: id, imdbId: nil)
                print("[AIProbe] recap progress for \(show.title): \(progress?.code ?? "none")")
            }
            let rows = await MainActor.run { StageMoodPicks.shared.debugCandidateCount }
            print("[AIProbe] mood pick candidates on Home: \(rows)")
        }
    }

    private static func tool(_ toolbox: AskToolbox, _ name: String, _ args: String) async -> String {
        guard let tool = toolbox.tools().first(where: { $0.name == name }) else { return "" }
        return await tool.run(Data(args.utf8))
    }

    private static func summary(_ text: String) -> String {
        guard let data = text.data(using: .utf8), let json = try? JSONSerialization.jsonObject(with: data) else {
            return "text: \(text.prefix(140))"
        }
        var titles: [String] = []
        var refs = 0
        var flags: [String] = []
        func walk(_ value: Any) {
            if let dict = value as? [String: Any] {
                if dict["ref"] != nil { refs += 1 }
                if let t = (dict["title"] ?? dict["name"] ?? dict["show"]) as? String, titles.count < 4 { titles.append(t) }
                if let owned = dict["in_plex_library"] as? Bool { flags.append("in_plex_library=\(owned)") }
                if let q = dict["quality"] as? String ?? dict["plex_quality"] as? String { flags.append("quality=\(q)") }
                dict.values.forEach(walk)
            } else if let list = value as? [Any] { list.forEach(walk) }
        }
        walk(json)
        return "\(refs) refs; \(titles.joined(separator: " | "))\(flags.isEmpty ? "" : "; " + flags.prefix(3).joined(separator: ", "))"
    }
}
#endif
