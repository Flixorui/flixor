//
//  PlexWatchSync.swift
//  FlixorKit
//
//  Watch state follows the title, not the server. When a title is marked
//  watched or unwatched, or its playback position changes, the same is written
//  to every other connected server that has the title (Settings > Plex > Sync
//  Watch State Across Servers; on by default).
//
//    - A position is copied only to a copy of the same length (within 1%):
//      another cut has other positions. Watched and unwatched always are.
//    - A position in the last tenth of the title is copied as "watched", which
//      is what the playing server makes of it too.
//    - A server that is not reachable gets the change when it next connects:
//      up to 200 changes are kept, for 30 days, the newest per title winning.
//    - Servers switched off in Settings are left alone.
//
//  Only what this app does is copied. Nothing is read back from a server and
//  pushed elsewhere, so a server never has its state overwritten by another
//  server's older state. Every write is logged ("[PlexSync] …").
//

import Combine
import Foundation

@MainActor
public final class PlexWatchSync {
    public enum Change: Codable, Equatable {
        case watched
        case unwatched
        /// Where the title was left, in milliseconds.
        case position(Int)

        var name: String {
            switch self {
            case .watched: return "watched"
            case .unwatched: return "unwatched"
            case let .position(ms): return "position \(ms / 1000) s"
            }
        }
    }

    /// What is needed to find a title on a server later, without its own server.
    struct Identity: Codable, Equatable {
        var type: String?
        var title: String?
        var year: Int?
        var guid: String?
        var guids: [String]
        var grandparentGuid: String?
        var parentGuid: String?
        var grandparentTitle: String?
        var parentTitle: String?
        var parentIndex: Int?
        var index: Int?
        var duration: Int?
        var showKeys: [String]

        init(_ item: PlexMediaItem, showKeys: Set<String>) {
            type = item.type
            title = item.title
            year = item.year
            guid = item.guid
            guids = item.guids
            grandparentGuid = item.grandparentGuid
            parentGuid = item.parentGuid
            grandparentTitle = item.grandparentTitle
            parentTitle = item.parentTitle
            parentIndex = item.parentIndex
            index = item.index
            duration = item.duration
            self.showKeys = showKeys.sorted()
        }

        /// The identity as an item the finder understands.
        var item: PlexMediaItem? {
            var fields: [String: Any] = ["Guid": guids.map { ["id": $0] }]
            fields["type"] = type
            fields["title"] = title
            fields["year"] = year
            fields["guid"] = guid
            fields["grandparentGuid"] = grandparentGuid
            fields["parentGuid"] = parentGuid
            fields["grandparentTitle"] = grandparentTitle
            fields["parentTitle"] = parentTitle
            fields["parentIndex"] = parentIndex
            fields["index"] = index
            fields["duration"] = duration
            guard let data = try? JSONSerialization.data(withJSONObject: fields) else { return nil }
            return try? JSONDecoder().decode(PlexMediaItem.self, from: data)
        }

        /// Two changes are about the same title.
        func isSame(as other: Identity) -> Bool {
            type == other.type && guid == other.guid && guids == other.guids && grandparentGuid == other.grandparentGuid
                && parentGuid == other.parentGuid && parentIndex == other.parentIndex && index == other.index && title == other.title
        }
    }

    struct Pending: Codable {
        /// Whose watch state it is (the Plex Home profile that was active).
        var account: String
        var serverId: String
        var identity: Identity
        var change: Change
        var date: Date
    }

    public static let queueLimit = 200
    public static let keepFor: TimeInterval = 30 * 24 * 3600
    /// A position this far into a title counts as watched.
    public static let watchedFraction = 0.9
    /// While a title plays, its position is copied this often (and when it pauses or stops).
    public static let positionInterval: TimeInterval = 60
    /// A connected server that did not take a change is asked again this much later (once; after
    /// that, when the servers are next connected).
    public static let retryAfter: TimeInterval = 120

    /// Whose watch state is being written: the active Plex Home profile. A change belongs to the
    /// profile that made it and is never written as another one.
    public var account: () -> String = { "main" }

    /// Every write and every decision not to write; the app may point this at its own log.
    public var log: (String) -> Void = { print("[PlexSync] \($0)") }

    private let pool: PlexServerPool
    private let defaults: UserDefaults
    private let queueKey = "flixor.plex.sync.pending"
    private var lastPosition: [String: Date] = [:]
    private var tail: Task<Void, Never>?
    private var poolWatch: AnyCancellable?
    private var retry: Task<Void, Never>?

    public init(pool: PlexServerPool, defaults: UserDefaults = .standard) {
        self.pool = pool
        self.defaults = defaults
        // A server that comes back gets what it missed.
        poolWatch = pool.$generation.dropFirst().sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.enqueueJob { await $0.drain() } }
        }
    }

    /// The number of changes waiting for a server to come back.
    public var pendingCount: Int { pending.count }

    // MARK: What the app did

    /// The title `key` (a scoped rating key or a Plex id) was marked watched or unwatched on its own server.
    public func marked(_ change: Change, key: String) {
        guard PlexServerPool.syncsWatchState else { return }
        let key = PlexRef.scopedKey(key)
        let account = account()
        enqueueJob { await $0.propagate(change, from: key, account: account) }
    }

    /// Forgets what is waiting (sign-out).
    public func forget() {
        pending = []
        lastPosition = [:]
        retry?.cancel()
        retry = nil
    }

    /// A progress report was sent to the title's own server. Copied when playback pauses or stops,
    /// and once a minute while it plays.
    public func reported(key: String, timeMs: Int, durationMs: Int, state: String) {
        guard PlexServerPool.syncsWatchState, timeMs >= 10_000 else { return }
        let key = PlexRef.scopedKey(key)
        let settled = state == "stopped" || state == "paused"
        if !settled, let last = lastPosition[key], Date().timeIntervalSince(last) < Self.positionInterval { return }
        lastPosition[key] = Date()
        if lastPosition.count > 50 { lastPosition = [key: Date()] }
        let change: Change = durationMs > 0 && Double(timeMs) >= Double(durationMs) * Self.watchedFraction ? .watched : .position(timeMs)
        let account = account()
        enqueueJob { await $0.propagate(change, from: key, account: account) }
    }

    /// Runs after everything asked before it (tests wait on this).
    public func settle() async {
        await tail?.value
    }

    // MARK: Copying

    private func enqueueJob(_ job: @escaping @MainActor (PlexWatchSync) async -> Void) {
        let previous = tail
        tail = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            await job(self)
        }
    }

    private func propagate(_ change: Change, from key: String, account: String) async {
        guard account == self.account() else { return }
        let others = pool.servers.filter { $0.isEnabled && $0.id != (PlexRef.split(key).serverId ?? PlexRef.homeServerId) }
        guard !others.isEmpty else { return }
        let lookup = await pool.finalCopyLookup(of: key)
        let copies = lookup.copies
        guard let origin = copies.first(where: { $0.key == key }) else {
            log("\(change.name): not copied, the title's own server did not answer")
            return
        }
        // The profile changed while the servers were asked: this is no longer its state to write.
        guard account == self.account() else { return }
        var refused = Set<String>()
        // An entry with several files is several copies: each entry is written once.
        var entries = Set<String>()
        for copy in copies where copy.serverId != origin.serverId && entries.insert(copy.key).inserted {
            if await apply(change, to: copy.item, on: copy.serverId, lengthOf: origin.item.duration) {
                // What was waiting for this server and title is older than what it has now.
                let written = Identity(origin.item, showKeys: [])
                let waiting = pending
                let left = waiting.filter { !($0.account == account && $0.serverId == copy.serverId && $0.identity.isSame(as: written)) }
                if left.count != waiting.count { pending = left }
            } else {
                refused.insert(copy.serverId)
            }
        }
        // Servers that are on but could not be told now get it later: not reachable, too slow to
        // say whether they have the title, or the write failed.
        let reached = Set(pool.active.map(\.id))
        let missed = others.filter { !reached.contains($0.id) || lookup.unanswered.contains($0.id) || refused.contains($0.id) }
        guard !missed.isEmpty else { return }
        var showKeys = Set<String>()
        if origin.item.type == "episode" || origin.item.type == "season",
           let showKey = origin.item.type == "episode" ? origin.item.grandparentRatingKey : origin.item.parentRatingKey,
           let target = pool.resolve(showKey), let show = try? await target.service.getMetadata(ratingKey: target.ratingKey) {
            showKeys = PlexTitleIdentity.keys(for: show)
        }
        let identity = Identity(origin.item, showKeys: showKeys)
        for server in missed { remember(Pending(account: account, serverId: server.id, identity: identity, change: change, date: Date())) }
        log("\(change.name): kept for \(missed.map(\.name).joined(separator: ", ")) (no answer now)")
        // A server that is connected but slow gets another try shortly; one that is away, when it is back.
        if missed.contains(where: { reached.contains($0.id) }) { retryLater() }
    }

    /// One more pass over what is waiting, a while after a connected server failed to take a change.
    private func retryLater() {
        guard retry == nil else { return }
        retry = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(Self.retryAfter * 1_000_000_000))
            guard let self else { return }
            self.retry = nil
            self.enqueueJob { await $0.drain() }
        }
    }

    /// Writes one change to one server's copy (a scoped item). False when the request failed.
    @discardableResult
    private func apply(
        _ change: Change, to copy: PlexMediaItem, on serverId: String, lengthOf originDuration: Int?, madeAt: Date? = nil
    ) async -> Bool {
        let name = pool.name(of: serverId) ?? serverId
        guard let key = copy.ratingKey, let target = pool.resolve(key) else { return false }
        let title = [copy.grandparentTitle, copy.title].compactMap { $0 }.joined(separator: " – ")
        // A change that waited: the title has been played on this server since, so its state is newer.
        if let madeAt, let seen = copy.lastViewedAt, TimeInterval(seen) > madeAt.timeIntervalSince1970 {
            log("\(change.name): \(name) has newer state for \(title), left alone")
            return true
        }
        do {
            switch change {
            case .watched:
                if (copy.viewCount ?? 0) > 0, (copy.viewOffset ?? 0) == 0, copy.type == "movie" || copy.type == "episode" {
                    log("watched: \(name) already has \(title) watched")
                    return true
                }
                try await target.service.markWatched(ratingKey: target.ratingKey)
            case .unwatched:
                try await target.service.markUnwatched(ratingKey: target.ratingKey)
            case let .position(ms):
                if let own = copy.duration, let other = originDuration, own > 0, other > 0,
                   abs(Double(own - other)) > Double(max(own, other)) * 0.01 {
                    log("position: not copied to \(name), its copy of \(title) is another length (\(own / 1000) s, not \(other / 1000) s)")
                    return true
                }
                if let had = copy.viewOffset, abs(had - ms) < 5_000 { return true }
                try await target.service.setResumePoint(ratingKey: target.ratingKey, timeMs: ms)
            }
            await target.service.invalidateWatchStateCache(ratingKeys: [target.ratingKey])
            log("\(change.name): written to \(name) for \(title)")
            return true
        } catch {
            log("\(change.name): \(name) refused it for \(title) (\(error.localizedDescription))")
            return false
        }
    }

    // MARK: Servers that were away

    private var pending: [Pending] {
        get { (defaults.data(forKey: queueKey)).flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? [] }
        set {
            if newValue.isEmpty { defaults.removeObject(forKey: queueKey) } else { defaults.set(try? JSONEncoder().encode(newValue), forKey: queueKey) }
        }
    }

    private func remember(_ entry: Pending) {
        var list = pending.filter { !($0.account == entry.account && $0.serverId == entry.serverId && $0.identity.isSame(as: entry.identity)) }
        list.append(entry)
        let cutoff = Date().addingTimeInterval(-Self.keepFor)
        list = list.filter { $0.date > cutoff }
        if list.count > Self.queueLimit { list.removeFirst(list.count - Self.queueLimit) }
        pending = list
    }

    private func drain() async {
        guard PlexServerPool.syncsWatchState else { return }
        let cutoff = Date().addingTimeInterval(-Self.keepFor)
        let waiting = pending.filter { $0.date > cutoff }
        guard !waiting.isEmpty else {
            if !pending.isEmpty { pending = [] }
            return
        }
        let reachable = Dictionary(uniqueKeysWithValues: pool.active.map { ($0.id, $0) })
        var kept: [Pending] = []
        let account = account()
        for entry in waiting {
            // Another profile's change waits for that profile.
            guard entry.account == account else {
                kept.append(entry)
                continue
            }
            guard let handle = reachable[entry.serverId], let origin = entry.identity.item else {
                // Still away; or a server that left the account (dropped once it is no longer listed).
                if pool.status(entry.serverId) != nil { kept.append(entry) }
                continue
            }
            do {
                let found = try await PlexCopyFinder.find(origin, showKeys: Set(entry.identity.showKeys), on: handle.service)
                if found.isEmpty { log("\(entry.change.name): \(handle.name) does not have \(entry.identity.title ?? "the title"), dropped") }
                var done = true
                for item in found where account == self.account() {
                    let ok = await apply(
                        entry.change, to: item.scoped(to: handle.id, service: handle.service), on: handle.id,
                        lengthOf: entry.identity.duration, madeAt: entry.date
                    )
                    done = done && ok
                }
                if !done { kept.append(entry) }
            } catch {
                kept.append(entry)
            }
        }
        // Changes kept while this ran stay too.
        let added = pending.filter { entry in !waiting.contains { $0.serverId == entry.serverId && $0.date == entry.date } }
        pending = kept + added
    }
}
