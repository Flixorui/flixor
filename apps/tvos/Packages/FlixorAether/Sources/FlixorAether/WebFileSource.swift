#if os(macOS)
import Foundation

/// A file on a web server, read in order with occasional jumps. One connection at a time;
/// a dropped one is opened again where it stopped. Reads block the calling thread.
final class WebFileSource: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    /// The connection pauses above the first and goes on below the second.
    private static let highWater = 16 << 20, lowWater = 4 << 20
    /// Shorter jumps ahead are read through instead of asked for anew.
    private static let readThrough = 1 << 20
    private static let patience: TimeInterval = 20
    private static let attempts = 4

    private let url: URL
    private let headers: [String: String]
    private let trustsAnyCertificate: Bool
    private let condition = NSCondition()
    private var session: URLSession!

    // Under `condition`.
    private var task: URLSessionDataTask?
    private var chunks: [Data] = []
    private var firstChunkOffset = 0
    private var buffered = 0
    private var isPaused = false
    private var hasEnded = false
    private var refusal: Int?
    private var failures = 0
    private var isCancelled = false
    /// Where the next read starts.
    private var position: Int64 = 0
    private(set) var size: Int64 = -1

    init(url: URL, headers: [String: String], trustsAnyCertificate: Bool) {
        self.url = url
        self.headers = headers
        self.trustsAnyCertificate = trustsAnyCertificate
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = Self.patience
        configuration.urlCache = nil
        configuration.networkServiceType = .background
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    /// Bytes read, 0 at the end, -1 on failure.
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(Self.patience * 2)
        while true {
            if isCancelled { return -1 }
            if buffered > 0 { return take(into: buffer, count: count) }
            if size >= 0, position >= size { return 0 }
            if task == nil || hasEnded {
                // Refused for good (the address expired, no such file) or failing over and over.
                if let refusal, (400..<500).contains(refusal), refusal != 429 { return -1 }
                guard failures < Self.attempts else { return -1 }
                if failures > 0 { _ = condition.wait(until: Date().addingTimeInterval(Double(failures))) }
                if isCancelled { return -1 }
                failures += 1
                connect()
            }
            guard condition.wait(until: deadline) || Date() < deadline else { return -1 }
        }
    }

    func seek(to offset: Int64) -> Bool {
        condition.lock()
        defer { condition.unlock() }
        guard offset >= 0, size < 0 || offset <= size else { return false }
        let ahead = offset - position
        if ahead >= 0, ahead <= Int64(buffered) {
            drop(Int(ahead))
        } else if ahead > 0, ahead <= Int64(Self.readThrough), task != nil, !hasEnded {
            var left = Int(ahead)
            let deadline = Date().addingTimeInterval(2)
            while left > 0, !hasEnded, !isCancelled {
                let step = min(left, buffered)
                if step > 0 { drop(step); left -= step } else if !condition.wait(until: deadline) { break }
            }
            if left > 0 { disconnect() }
        } else if ahead != 0 {
            disconnect()
        }
        position = offset
        return true
    }

    /// Asks for the size when no read has answered it yet.
    func fetchSize() -> Int64 {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date().addingTimeInterval(Self.patience)
        if size < 0, task == nil { connect() }
        while size < 0, !hasEnded, !isCancelled, condition.wait(until: deadline) {}
        return size
    }

    /// Any thread: a blocked read gives up.
    func cancel() {
        condition.lock()
        isCancelled = true
        condition.broadcast()
        condition.unlock()
    }

    func close() {
        cancel()
        session.invalidateAndCancel()
    }

    // MARK: Under the lock

    private func connect() {
        disconnect()
        var request = URLRequest(url: url)
        headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
        request.setValue("bytes=\(position)-", forHTTPHeaderField: "Range")
        // Compressed answers would shift the offsets.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        hasEnded = false
        refusal = nil
        let task = session.dataTask(with: request)
        self.task = task
        task.resume()
    }

    private func disconnect() {
        task?.cancel()
        task = nil
        chunks = []
        firstChunkOffset = 0
        buffered = 0
        isPaused = false
        hasEnded = false
    }

    private func take(into buffer: UnsafeMutablePointer<UInt8>, count: Int) -> Int {
        let chunk = chunks[0]
        let length = min(count, chunk.count - firstChunkOffset)
        chunk.withUnsafeBytes { raw in
            buffer.update(from: raw.baseAddress!.assumingMemoryBound(to: UInt8.self) + firstChunkOffset, count: length)
        }
        drop(length)
        return length
    }

    private func drop(_ count: Int) {
        var left = count
        while left > 0 {
            let step = min(left, chunks[0].count - firstChunkOffset)
            firstChunkOffset += step
            left -= step
            if firstChunkOffset == chunks[0].count { chunks.removeFirst(); firstChunkOffset = 0 }
        }
        buffered -= count
        position += Int64(count)
        if isPaused, buffered < Self.lowWater { isPaused = false; task?.resume() }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        condition.lock()
        defer { condition.unlock() }
        guard dataTask === task, let answer = response as? HTTPURLResponse else { return completionHandler(.cancel) }
        switch answer.statusCode {
        case 206:
            if let total = answer.value(forHTTPHeaderField: "Content-Range")?.split(separator: "/").last.flatMap({ Int64($0) }) { size = total }
        case 200 where position == 0:
            if answer.expectedContentLength > 0 { size = answer.expectedContentLength }
        default:
            // 200 for a later part: this server can't start in the middle.
            refusal = answer.statusCode == 200 ? 416 : answer.statusCode
            return completionHandler(.cancel)
        }
        condition.broadcast()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        condition.lock()
        defer { condition.unlock() }
        guard dataTask === task, !data.isEmpty else { return }
        // One block of its own: `Data` from the network may be many pieces.
        chunks.append(data.withUnsafeBytes { Data($0) })
        buffered += data.count
        failures = 0
        if !isPaused, buffered > Self.highWater { isPaused = true; dataTask.suspend() }
        condition.broadcast()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        condition.lock()
        defer { condition.unlock() }
        guard task === self.task else { return }
        hasEnded = true
        condition.broadcast()
    }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard trustsAnyCertificate, challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else { return completionHandler(.performDefaultHandling, nil) }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }
}
#endif
