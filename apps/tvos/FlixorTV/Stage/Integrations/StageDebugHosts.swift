//
//  StageDebugHosts.swift
//  FlixorTV
//
//  DEBUG only: sends the fixed MyBluray and Streaming Availability hosts the
//  Mac's clients call to a local stand-in server (apps/tvos/scripts/
//  integrations-standin.py), so these features can be tested without real
//  keys. Off unless the app's defaults hold `stage.debug.integrationsHost`
//  (for example http://localhost:8831). Release builds contain none of it.
//

import Foundation

enum StageDebugHosts {
    static let defaultsKey = "stage.debug.integrationsHost"
    /// When true, Trakt comment requests fail with a 500 here (the Comments
    /// section's failed state), without reaching Trakt.
    static let failCommentsKey = "stage.debug.failTraktComments"

    /// Called once at launch by the shell.
    static func install() {
        #if DEBUG
        URLProtocol.registerClass(StageDebugHostProtocol.self)
        #endif
    }
}

#if DEBUG
final class StageDebugHostProtocol: URLProtocol, @unchecked Sendable {
    private static let hosts: Set<String> = ["mybluray-api.devhomelab.app", "api.movieofthenight.com"]
    private static let handledKey = "StageDebugHostHandled"
    private static let session = URLSession(configuration: .ephemeral)
    private var forwarded: URLSessionDataTask?

    private static var target: URLComponents? {
        guard let raw = UserDefaults.standard.string(forKey: StageDebugHosts.defaultsKey), !raw.isEmpty else { return nil }
        return URLComponents(string: raw)
    }

    private static func failsComments(_ request: URLRequest) -> Bool {
        request.url?.host == "api.trakt.tv" && (request.url?.path.contains("/comments") ?? false)
            && UserDefaults.standard.bool(forKey: StageDebugHosts.failCommentsKey)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        if failsComments(request), URLProtocol.property(forKey: handledKey, in: request) == nil { return true }
        guard let host = request.url?.host, hosts.contains(host), target != nil,
              URLProtocol.property(forKey: handledKey, in: request) == nil else { return false }
        return true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if Self.failsComments(request), let url = request.url,
           let response = HTTPURLResponse(url: url, statusCode: 500, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"]) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data("{}".utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        guard let url = request.url, var components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let target = Self.target else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        components.scheme = target.scheme
        components.host = target.host
        components.port = target.port
        guard let redirected = components.url, let mutable = (request as NSURLRequest).mutableCopy() as? NSMutableURLRequest else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        mutable.url = redirected
        URLProtocol.setProperty(true, forKey: Self.handledKey, in: mutable)
        forwarded = Self.session.dataTask(with: mutable as URLRequest) { [weak self] data, response, error in
            guard let self else { return }
            if let error {
                self.client?.urlProtocol(self, didFailWithError: error)
                return
            }
            if let response { self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed) }
            if let data { self.client?.urlProtocol(self, didLoad: data) }
            self.client?.urlProtocolDidFinishLoading(self)
        }
        forwarded?.resume()
    }

    override func stopLoading() {
        forwarded?.cancel()
    }
}
#endif
