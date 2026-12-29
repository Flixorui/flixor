//
//  PlexFanOut.swift
//  FlixorKit
//
//  One request sent to several Plex servers at once, with results handed over
//  as they arrive.
//
//  A snapshot is yielded:
//    - first when every server has answered, or a moment after the first one
//      did (`gather`), or at the soft deadline, whichever comes first;
//    - then each time a late server answers;
//    - last when all have answered or the hard deadline passed.
//  A server that has not answered by the soft deadline is reported slow; one
//  that fails or misses the hard deadline is in `failed`, which says nothing
//  about what it holds: callers must not remember it as "has nothing".
//

import Foundation

/// The state of one fanned-out request.
public struct PlexPartial<Item> {
    /// The servers asked, in the viewer's order.
    public let order: [String]
    /// What each server that answered returned.
    public var lists: [String: [Item]] = [:]
    public var succeeded: Set<String> = []
    public var failed: Set<String> = []
    public var pending: Set<String>

    public init(order: [String]) {
        self.order = order
        pending = Set(order)
    }

    /// Every server answered or failed.
    public var isComplete: Bool { pending.isEmpty }

    /// The items of the servers that answered, in server order, each with its server.
    public var items: [(serverId: String, item: Item)] {
        order.flatMap { id in (lists[id] ?? []).map { (serverId: id, item: $0) } }
    }
}

extension PlexPartial: Sendable where Item: Sendable {}

public enum PlexFanOut {
    public struct Timing: Sendable {
        /// After the first answer, wait this long for the others before showing anything.
        public var gather: TimeInterval = 0.35
        /// Show what has arrived; servers still silent are slow.
        public var soft: TimeInterval = 2
        /// Give up on servers still silent, for this pass.
        public var hard: TimeInterval = 15

        public init(gather: TimeInterval = 0.35, soft: TimeInterval = 2, hard: TimeInterval = 15) {
            self.gather = gather
            self.soft = soft
            self.hard = hard
        }
    }

    /// What a server's request came to, for the pool's status.
    public enum Report: Sendable {
        case answered(seconds: TimeInterval)
        case slow
        case failed(refused: Bool)
    }

    private enum Event<Item: Sendable>: Sendable {
        case answer(String, [Item], TimeInterval)
        case failure(String, refused: Bool, cancelled: Bool)
        case gather, soft, hard
    }

    public static func stream<Source: Sendable, Item: Sendable>(
        _ sources: [(id: String, source: Source)],
        timing: Timing = Timing(),
        report: (@Sendable (String, Report) -> Void)? = nil,
        fetch: @escaping @Sendable (String, Source) async throws -> [Item]
    ) -> AsyncStream<PlexPartial<Item>> {
        AsyncStream { continuation in
            let task = Task {
                var partial = PlexPartial<Item>(order: sources.map(\.id))
                guard !sources.isEmpty else {
                    continuation.yield(partial)
                    continuation.finish()
                    return
                }
                await withTaskGroup(of: Event<Item>.self) { group in
                    for entry in sources {
                        group.addTask {
                            let started = Date()
                            do {
                                let items = try await fetch(entry.id, entry.source)
                                return .answer(entry.id, items, Date().timeIntervalSince(started))
                            } catch {
                                let cancelled = error is CancellationError || (error as? URLError)?.code == .cancelled
                                return .failure(entry.id, refused: isRefusal(error), cancelled: cancelled)
                            }
                        }
                    }
                    group.addTask { await pause(timing.soft); return .soft }
                    group.addTask { await pause(timing.hard); return .hard }

                    var shown = false
                    var gathering = false
                    for await event in group {
                        if Task.isCancelled { break }
                        switch event {
                        case let .answer(id, items, seconds):
                            guard partial.pending.remove(id) != nil else { continue }
                            partial.lists[id] = items
                            partial.succeeded.insert(id)
                            report?(id, .answered(seconds: seconds))
                            if !shown, !gathering, !partial.isComplete {
                                gathering = true
                                group.addTask { await pause(timing.gather); return .gather }
                            }
                        case let .failure(id, refused, cancelled):
                            guard partial.pending.remove(id) != nil else { continue }
                            partial.failed.insert(id)
                            if !cancelled { report?(id, .failed(refused: refused)) }
                        case .gather:
                            if !shown { shown = true; continuation.yield(partial) }
                            continue
                        case .soft:
                            for id in partial.pending { report?(id, .slow) }
                            if !shown { shown = true; continuation.yield(partial) }
                            continue
                        case .hard:
                            for id in partial.pending { report?(id, .failed(refused: false)) }
                            partial.failed.formUnion(partial.pending)
                            partial.pending = []
                        }
                        if partial.isComplete {
                            continuation.yield(partial)
                            continuation.finish()
                            group.cancelAll()
                            return
                        }
                        if shown { continuation.yield(partial) }
                    }
                    group.cancelAll()
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The final state: every server answered, failed or missed the hard deadline.
    public static func all<Source: Sendable, Item: Sendable>(
        _ sources: [(id: String, source: Source)],
        timing: Timing = Timing(),
        report: (@Sendable (String, Report) -> Void)? = nil,
        fetch: @escaping @Sendable (String, Source) async throws -> [Item]
    ) async -> PlexPartial<Item> {
        var last = PlexPartial<Item>(order: sources.map(\.id))
        for await partial in stream(sources, timing: timing, report: report, fetch: fetch) { last = partial }
        return last
    }

    /// The server answered and said no (401 or 403): signing in again is needed, waiting is not.
    static func isRefusal(_ error: Error) -> Bool {
        if case let PlexServerError.httpError(statusCode) = error { return statusCode == 401 || statusCode == 403 }
        return false
    }

    private static func pause(_ seconds: TimeInterval) async {
        try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}

// MARK: - The pool's servers

public extension PlexServerPool {
    /// Sends one request to every connected server; see PlexFanOut.stream.
    func stream<Item: Sendable>(
        timing: PlexFanOut.Timing = PlexFanOut.Timing(),
        only serverIds: Set<String>? = nil,
        _ fetch: @escaping @Sendable (PlexServerHandle) async throws -> [Item]
    ) -> AsyncStream<PlexPartial<Item>> {
        let handles = active.filter { serverIds?.contains($0.id) ?? true }
        return PlexFanOut.stream(handles.map { (id: $0.id, source: $0) }, timing: timing, report: reporter) { _, handle in
            try await fetch(handle)
        }
    }

    /// Sends one request to every connected server and waits for all of them (up to the hard deadline).
    func all<Item: Sendable>(
        timing: PlexFanOut.Timing = PlexFanOut.Timing(),
        only serverIds: Set<String>? = nil,
        _ fetch: @escaping @Sendable (PlexServerHandle) async throws -> [Item]
    ) async -> PlexPartial<Item> {
        let handles = active.filter { serverIds?.contains($0.id) ?? true }
        return await PlexFanOut.all(handles.map { (id: $0.id, source: $0) }, timing: timing, report: reporter) { _, handle in
            try await fetch(handle)
        }
    }

    /// For callers that want one answer: every connected server's results when all have answered, or
    /// at the soft deadline what has arrived by then. If nothing has arrived by then, it waits for the
    /// first server to answer (so one slow server still answers as it did when it was the only one).
    /// Requests still running when this returns are cancelled.
    func settled<Item: Sendable>(
        timing: PlexFanOut.Timing = PlexFanOut.Timing(),
        only serverIds: Set<String>? = nil,
        _ fetch: @escaping @Sendable (PlexServerHandle) async throws -> [Item]
    ) async -> PlexPartial<Item> {
        var timing = timing
        timing.gather = timing.soft
        var last = PlexPartial<Item>(order: [])
        for await partial in stream(timing: timing, only: serverIds, fetch) {
            last = partial
            if partial.isComplete || !partial.succeeded.isEmpty { break }
        }
        return last
    }

    private var reporter: @Sendable (String, PlexFanOut.Report) -> Void {
        { [weak self] id, report in
            Task { @MainActor in
                switch report {
                case let .answered(seconds): self?.noteResponse(serverId: id, seconds: seconds)
                case .slow: self?.noteResponse(serverId: id, seconds: nil)
                case let .failed(refused): if refused { self?.noteResponse(serverId: id, seconds: nil, refused: true) }
                }
            }
        }
    }
}
