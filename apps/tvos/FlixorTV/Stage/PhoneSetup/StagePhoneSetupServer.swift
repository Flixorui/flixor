//
//  StagePhoneSetupServer.swift
//  FlixorTV
//
//  Typing keys and addresses with a remote is slow, so the Apple TV serves a
//  one-page form on the local network while the Phone Setup screen is open.
//  The page is reached through a QR code whose address carries a one-time
//  code; requests without it are refused, and the server stops when the
//  screen closes.
//

import Foundation
import Network

final class StagePhoneSetupServer: @unchecked Sendable {
    struct Field {
        let key: String
        let label: String
        let hint: String
        let placeholder: String
        let secret: Bool
        /// Shown instead of the value when something is already saved.
        let isSet: Bool
    }

    private let queue = DispatchQueue(label: "xyz.flixor.tv.phone-setup")
    private var listener: NWListener?
    private let token: String
    /// Asks the screen for the current fields (called on the main actor).
    private let fields: @MainActor () -> [Field]
    /// Hands over what the phone sent (called on the main actor). Returns the labels saved.
    private let onSubmit: @MainActor ([String: String]) -> [String]
    private let onState: @MainActor (State) -> Void

    enum State: Equatable {
        case starting
        case ready(port: UInt16)
        case failed(String)
    }

    init(
        fields: @escaping @MainActor () -> [Field],
        onSubmit: @escaping @MainActor ([String: String]) -> [String],
        onState: @escaping @MainActor (State) -> Void
    ) {
        token = Self.makeToken()
        self.fields = fields
        self.onSubmit = onSubmit
        self.onState = onState
    }

    var accessToken: String { token }

    func start() {
        do {
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            let listener = try NWListener(using: parameters, on: .any)
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    let port = listener.port?.rawValue ?? 0
                    Task { @MainActor in self.onState(.ready(port: port)) }
                case .failed(let error):
                    Task { @MainActor in self.onState(.failed(error.localizedDescription)) }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.serve(connection)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            Task { @MainActor in self.onState(.failed(error.localizedDescription)) }
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
    }

    // MARK: Requests

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    /// Reads until the headers and the declared body have arrived (64 KB at most).
    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            if let request = Request(buffer) {
                self.respond(to: request, on: connection)
            } else if error != nil || isComplete || buffer.count > 65_536 {
                connection.cancel()
            } else {
                self.receive(connection, buffer: buffer)
            }
        }
    }

    private func respond(to request: Request, on connection: NWConnection) {
        // The code in the address is the only thing that lets a device on the
        // network reach the form, so it is checked on every request.
        guard request.query["code"] == token || request.form["code"] == token else {
            return send(status: "403 Forbidden", html: Self.page(title: "This link has expired", body: "<p>Scan the code on your Apple TV again.</p>"), on: connection)
        }
        switch (request.method, request.path) {
        case ("GET", "/"):
            Task { @MainActor in
                let html = Self.form(fields: self.fields(), token: self.token)
                self.queue.async { self.send(status: "200 OK", html: html, on: connection) }
            }
        case ("POST", "/save"):
            Task { @MainActor in
                let saved = self.onSubmit(request.form)
                let body = saved.isEmpty
                    ? "<p>Nothing was filled in, so nothing changed.</p>"
                    : "<p>Saved on your Apple TV:</p><ul>" + saved.map { "<li>\(Self.escape($0))</li>" }.joined() + "</ul>"
                let html = Self.page(title: saved.isEmpty ? "Nothing to save" : "Saved", body: body + "<p><a class=\"button\" href=\"/?code=\(self.token)\">Enter more</a></p>")
                self.queue.async { self.send(status: "200 OK", html: html, on: connection) }
            }
        default:
            send(status: "404 Not Found", html: Self.page(title: "Not found", body: ""), on: connection)
        }
    }

    private func send(status: String, html: String, on connection: NWConnection) {
        let body = Data(html.utf8)
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(head.utf8) + body, completion: .contentProcessed { _ in connection.cancel() })
    }

    // MARK: Pages

    private static func form(fields: [Field], token: String) -> String {
        let inputs = fields.map { field in
            """
            <label for="\(field.key)">\(escape(field.label))\(field.isSet ? " <span class=\"set\">saved</span>" : "")</label>
            <input id="\(field.key)" name="\(field.key)" type="\(field.secret ? "password" : "text")" placeholder="\(escape(field.isSet ? "Leave empty to keep the saved value" : field.placeholder))" autocapitalize="off" autocorrect="off" spellcheck="false" autocomplete="off">
            <p class="hint">\(escape(field.hint))</p>
            """
        }.joined(separator: "\n")
        return page(title: "Set up Flixor", body: """
        <p>Fill in what you want to set. Anything left empty stays as it is.</p>
        <form method="post" action="/save">
        <input type="hidden" name="code" value="\(token)">
        \(inputs)
        <button type="submit">Send to Apple TV</button>
        </form>
        """)
    }

    private static func page(title: String, body: String) -> String {
        """
        <!doctype html><html lang="en"><head><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>\(escape(title))</title>
        <style>
        :root{color-scheme:dark}
        body{margin:0;padding:28px 20px 48px;background:#0a0a0a;color:#f5f5f5;font:17px/1.45 -apple-system,system-ui,sans-serif;max-width:560px;margin:0 auto}
        .brand{color:#e50914;font-weight:900;letter-spacing:-1px;font-size:22px}
        h1{font-size:30px;letter-spacing:-.5px;margin:10px 0 6px}
        p{color:#b3b3b3;margin:8px 0 18px}
        label{display:block;font-weight:600;margin:22px 0 8px}
        .set{font-weight:600;font-size:12px;color:#34c759;border:1px solid #34c75966;border-radius:6px;padding:1px 6px;margin-left:6px}
        input[type=text],input[type=password]{width:100%;box-sizing:border-box;padding:14px;border-radius:12px;border:1px solid #333;background:#161616;color:#fff;font-size:17px}
        input:focus{outline:2px solid #e50914;border-color:transparent}
        .hint{font-size:14px;color:#8a8a8a;margin:6px 2px 0}
        button,.button{display:block;width:100%;box-sizing:border-box;margin-top:30px;padding:15px;border:0;border-radius:12px;background:#e50914;color:#fff;font-size:18px;font-weight:700;text-align:center;text-decoration:none}
        ul{color:#f5f5f5;padding-left:22px}
        </style></head><body><div class="brand">FLIXOR</div><h1>\(escape(title))</h1>\(body)</body></html>
        """
    }

    private static func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    private static func makeToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 12)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// This device's address on the local network (Wi-Fi or Ethernet), for the QR code.
    static func localAddress() -> String? {
        var candidates: [(name: String, address: String)] = []
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return nil }
        defer { freeifaddrs(pointer) }
        for interface in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let flags = Int32(interface.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let address = interface.pointee.ifa_addr, address.pointee.sa_family == UInt8(AF_INET) else { continue }
            var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            guard getnameinfo(address, socklen_t(address.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 else { continue }
            candidates.append((String(cString: interface.pointee.ifa_name), String(cString: host)))
        }
        // Prefer the built-in interfaces over tunnels and bridges.
        return (candidates.first { $0.name.hasPrefix("en") } ?? candidates.first)?.address
    }
}

/// The little of HTTP the form needs: the request line, and a form body.
private struct Request {
    let method: String
    let path: String
    let query: [String: String]
    let form: [String: String]

    init?(_ data: Data) {
        guard let headerEnd = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[data.startIndex..<headerEnd.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        let parts = lines.first?.split(separator: " ") ?? []
        guard parts.count >= 2 else { return nil }
        method = String(parts[0])
        let target = String(parts[1])
        var length = 0
        for line in lines.dropFirst() {
            let pieces = line.split(separator: ":", maxSplits: 1)
            if pieces.count == 2, pieces[0].lowercased() == "content-length" {
                length = Int(pieces[1].trimmingCharacters(in: .whitespaces)) ?? 0
            }
        }
        let body = data[headerEnd.upperBound...]
        // Wait for the rest of the body.
        guard body.count >= length else { return nil }
        let components = target.split(separator: "?", maxSplits: 1)
        path = components.first.map(String.init) ?? "/"
        query = components.count > 1 ? Self.decode(String(components[1])) : [:]
        form = method == "POST" ? Self.decode(String(data: body.prefix(length), encoding: .utf8) ?? "") : [:]
    }

    private static func decode(_ encoded: String) -> [String: String] {
        var values: [String: String] = [:]
        for pair in encoded.split(separator: "&") {
            let pieces = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = pieces.first.flatMap({ unescape(String($0)) }) else { continue }
            values[name] = pieces.count > 1 ? (unescape(String(pieces[1])) ?? "") : ""
        }
        return values
    }

    private static func unescape(_ text: String) -> String? {
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding
    }
}
