//
//  PlexServerPool.swift
//  FlixorKit
//
//  Every Plex server the signed-in account can reach, connected at once.
//
//  FlixorCore still has one "current" server: that is the home server here
//  (see PlexRef), and `FlixorCore.plexServer` keeps returning it, so code that
//  knows only one server is unaffected. The pool adds the others: it asks
//  plex.tv for the account's servers, finds the best address of each in
//  parallel (PlexEndpointPicker) and keeps a status per server. One server
//  failing never affects the others.
//
//  New servers are on by default; the ones the viewer switched off and the
//  viewer's server order are remembered on the device.
//

import Foundation

/// Where a server stands.
public enum PlexServerState: String, Sendable {
    /// Switched off by the viewer: never asked.
    case off
    case connecting
    case ready
    /// None of its addresses answered. Tried again in the background.
    case offline
    /// The server refused the account's access. Only this server is affected.
    case needsSignIn
}

/// One server of the account, as Settings and the merged screens see it.
public struct PlexServerStatus: Identifiable, Equatable, Sendable {
    public let id: String
    public let name: String
    public let owned: Bool
    /// The server the short id form stands for.
    public let isHome: Bool
    public var isEnabled: Bool
    public var state: PlexServerState
    public var route: PlexEndpointPicker.Route?
    public var address: String?
    /// How long its last answer took.
    public var responseTime: TimeInterval?
    /// Its last merged request missed the soft deadline, or it is on a relay.
    public var isSlow: Bool

    /// Asked by merged requests.
    public var isActive: Bool { isEnabled && state == .ready }

    /// One line for Settings: whose server it is, how it is reached and how fast it answers.
    public var statusLine: String {
        let whose = owned ? "Your server" : "Shared with you"
        switch state {
        case .off: return "\(whose) · Off"
        case .connecting: return "\(whose) · Connecting…"
        case .offline: return "\(whose) · Offline, trying again"
        case .needsSignIn: return "\(whose) · Access refused, sign in to Plex again"
        case .ready:
            var parts = [whose]
            switch route {
            case .local?: parts.append("Local network")
            case .remote?: parts.append("Remote")
            case .relay?: parts.append("Plex relay")
            case nil: break
            }
            if let responseTime { parts.append(String(format: "%.0f ms", responseTime * 1000)) }
            if isSlow { parts.append("Slow") }
            return parts.joined(separator: " · ")
        }
    }
}

/// A connected server, for sending requests.
public struct PlexServerHandle: @unchecked Sendable {
    public let id: String
    public let name: String
    public let owned: Bool
    public let route: PlexEndpointPicker.Route
    public let service: PlexServerService
}

@MainActor
public final class PlexServerPool: ObservableObject {
    /// All servers of the account in the viewer's order (home, then owned, then shared by default).
    @Published public private(set) var servers: [PlexServerStatus] = []
    /// Changes whenever the set of connected servers changes, so screens reload.
    @Published public private(set) var generation = 0

    /// A request slower than this marks its server slow.
    public static let slowAfter: TimeInterval = 2

    private struct Entry {
        var resource: PlexServerResource
        var service: PlexServerService?
        var connection: PlexConnectionResource?
    }

    private var entries: [String: Entry] = [:]
    /// The same show or season on several servers, by scoped key (PlexSiblings.swift).
    var links: [String: [String]] = [:]
    /// The connected set `links` was made for; a server coming or going makes them stale.
    var linksGeneration = 0
    /// The copies last found for a title, by each copy's scoped key: still known when the title's own
    /// server has stopped answering (PlexCopies.swift).
    var rememberedCopies: [String: [PlexCopy]] = [:]
    private var homeId: String?
    private var clientId = ""
    private var cache: CacheManager?
    private var fetchServers: (() async throws -> [PlexServerResource])?
    private var moveHome: ((PlexServerResource, PlexConnectionResource) async -> Void)?
    /// Each configure() starts a new epoch; results of an older one are dropped.
    private var epoch = 0
    /// plex.tv answered with the account's servers since the last configure().
    private var accountLoaded = false
    private var retryTask: Task<Void, Never>?
    private let defaults = UserDefaults.standard

    private enum Keys {
        static let disabled = "flixor.plex.pool.disabledServers"
        static let order = "flixor.plex.pool.serverOrder"
    }

    /// Watched, unwatched and the resume position are copied to every other server that has the title.
    public static var syncsWatchState: Bool {
        get { UserDefaults.standard.object(forKey: syncKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: syncKey) }
    }
    public static let syncKey = "flixor.plex.pool.syncWatchState"

    /// The viewer arranged the servers (otherwise: home, their own, then shared ones by name).
    public var hasCustomOrder: Bool { defaults.stringArray(forKey: Keys.order) != nil }

    /// DEBUG stand-in servers added to the account's own (tests).
    public static var extraServers: [PlexServerResource] = []

    public init() {}

    // MARK: Reading

    /// More than one server is switched on: screens then say which server a thing is on.
    public var showsServerNames: Bool { servers.filter(\.isEnabled).count > 1 }

    /// Connected servers in the viewer's order.
    public var active: [PlexServerHandle] {
        servers.compactMap { status in
            guard status.isActive, let service = entries[status.id]?.service else { return nil }
            return PlexServerHandle(id: status.id, name: status.name, owned: status.owned, route: status.route ?? .remote, service: service)
        }
    }

    /// The service of a server; nil for the home server's id means the home server.
    public func service(for serverId: String?) -> PlexServerService? {
        guard let id = serverId ?? homeId, status(id)?.isEnabled != false else { return nil }
        return entries[id]?.service
    }

    /// The service a Plex title id belongs to (`plex:<key>` or `plex:<server>:<key>`).
    public func service(forItem id: String) -> PlexServerService? {
        guard let ref = PlexRef(id) else { return nil }
        return service(for: ref.resolvedServerId)
    }

    public func status(_ serverId: String) -> PlexServerStatus? {
        servers.first { $0.id == serverId }
    }

    public func name(of serverId: String?) -> String? {
        guard let id = serverId ?? homeId else { return nil }
        return status(id)?.name
    }

    /// The viewer's rank of a server (0 first); unknown servers come last.
    public func rank(of serverId: String?) -> Int {
        guard let id = serverId ?? homeId else { return Int.max }
        return servers.firstIndex { $0.id == id } ?? Int.max
    }

    // MARK: Building

    /// Called by FlixorCore whenever the Plex session changes (sign-in, server
    /// change, profile switch). The home server is ready at once; the others
    /// connect in the background.
    func configure(
        home: PlexServerResource?,
        homeConnection: PlexConnectionResource?,
        homeService: PlexServerService?,
        clientId: String,
        cache: CacheManager,
        fetchServers: @escaping () async throws -> [PlexServerResource],
        moveHome: ((PlexServerResource, PlexConnectionResource) async -> Void)? = nil
    ) {
        epoch += 1
        retryTask?.cancel()
        self.clientId = clientId
        self.cache = cache
        self.fetchServers = fetchServers
        self.moveHome = moveHome
        homeId = home?.id
        PlexRef.homeServerId = home?.id
        accountLoaded = false
        entries = [:]
        links = [:]
        rememberedCopies = [:]
        if let home {
            entries[home.id] = Entry(resource: home, service: homeService, connection: homeConnection)
        }
        publish(reset: true)
        if let home, let homeConnection, homeService != nil {
            update(home.id) {
                $0.state = .ready
                $0.route = PlexEndpointPicker.Route(homeConnection)
                $0.address = homeConnection.uri
            }
        }
        generation += 1
        Task { await loadAccountServers() }
    }

    func clear() {
        epoch += 1
        retryTask?.cancel()
        entries = [:]
        links = [:]
        rememberedCopies = [:]
        homeId = nil
        fetchServers = nil
        moveHome = nil
        PlexRef.homeServerId = nil
        servers = []
        generation += 1
    }

    /// Asks plex.tv again and reconnects what is offline (the app returned, the network changed).
    public func refresh() {
        Task { await loadAccountServers() }
    }

    private func loadAccountServers(retries: Bool = true) async {
        guard let fetchServers else { return }
        let started = epoch
        let fetched: [PlexServerResource]
        do {
            fetched = try await fetchServers() + Self.extraServers
        } catch {
            print("⚠️ [PlexPool] Could not load the account's servers: \(error.localizedDescription)")
            if retries { scheduleRetry() }
            return
        }
        guard started == epoch else { return }
        accountLoaded = true

        let known = Set(fetched.map(\.id))
        for resource in fetched {
            if var entry = entries[resource.id] {
                // The home server keeps the connection FlixorCore made; others take fresh addresses and access.
                if resource.id != homeId { entry.resource = resource }
                entries[resource.id] = entry
            } else {
                entries[resource.id] = Entry(resource: resource, service: nil, connection: nil)
            }
        }
        // A server the account no longer lists is dropped, except the home server.
        for id in entries.keys where !known.contains(id) && id != homeId { entries[id] = nil }
        publish(reset: false)

        let waiting = servers.filter { $0.isEnabled && $0.state != .ready && $0.id != homeId }.map(\.id)
        await withTaskGroup(of: Void.self) { group in
            for id in waiting { group.addTask { await self.connect(id, epoch: started) } }
            group.addTask { await self.leaveRelay(fetched, epoch: started) }
        }
        guard started == epoch else { return }
        logSummary()
        if servers.contains(where: { $0.isEnabled && $0.state == .offline }) { scheduleRetry() }
    }

    private func connect(_ id: String, epoch started: Int) async {
        guard started == epoch, let entry = entries[id], let cache else { return }
        update(id) { $0.state = .connecting }
        let answer = await PlexEndpointPicker.bestAnswer(for: entry.resource)
        guard started == epoch, entries[id] != nil, status(id)?.isEnabled == true else { return }
        guard let answer else {
            entries[id]?.service = nil
            update(id) { $0.state = .offline; $0.route = nil; $0.address = nil }
            return
        }
        entries[id]?.connection = answer.connection
        entries[id]?.service = PlexServerService(baseUrl: answer.connection.uri, token: entry.resource.accessToken, clientId: clientId, cache: cache)
        update(id) {
            $0.state = .ready
            $0.route = answer.route
            $0.address = answer.connection.uri
            $0.responseTime = answer.seconds
            $0.isSlow = answer.route == .relay || answer.seconds > Self.slowAfter
        }
        generation += 1
    }

    /// The home server keeps the address it was last saved with. When that is Plex's relay (slow, and
    /// capped for video) and a direct address answers now, the session moves to the direct one.
    private func leaveRelay(_ fetched: [PlexServerResource], epoch started: Int) async {
        guard let homeId, let moveHome, status(homeId)?.route == .relay,
              let fresh = fetched.first(where: { $0.id == homeId }),
              let answer = await PlexEndpointPicker.bestAnswer(for: fresh),
              answer.route < .relay, started == epoch else { return }
        print("[PlexPool] \(fresh.name): leaving the relay for a \(answer.route) address")
        // FlixorCore reconnects and configures the pool again (a new epoch; this pass ends there).
        await moveHome(fresh, answer.connection)
    }

    /// Offline servers are tried again after 15 s, 30 s, 1, 2 and then every 5 minutes.
    private func scheduleRetry() {
        retryTask?.cancel()
        let started = epoch
        retryTask = Task { [weak self] in
            for delay in [15, 30, 60, 120] + Array(repeating: 300, count: 200) {
                try? await Task.sleep(nanoseconds: UInt64(delay) * 1_000_000_000)
                guard !Task.isCancelled, let self, started == self.epoch else { return }
                if !self.accountLoaded {
                    // plex.tv did not answer: ask again (a success takes over from here).
                    await self.loadAccountServers(retries: false)
                    if self.accountLoaded { return }
                    continue
                }
                let offline = self.servers.filter { $0.isEnabled && $0.state == .offline }.map(\.id)
                if offline.isEmpty { return }
                await withTaskGroup(of: Void.self) { group in
                    for id in offline { group.addTask { await self.connect(id, epoch: started) } }
                }
            }
        }
    }

    // MARK: The viewer's choices

    public func setEnabled(_ enabled: Bool, serverId: String) {
        var disabled = Set(defaults.stringArray(forKey: Keys.disabled) ?? [])
        if enabled { disabled.remove(serverId) } else { disabled.insert(serverId) }
        defaults.set(Array(disabled).sorted(), forKey: Keys.disabled)
        update(serverId) {
            $0.isEnabled = enabled
            if !enabled { $0.state = .off } else if $0.state == .off { $0.state = self.entries[serverId]?.service == nil ? .connecting : .ready }
        }
        generation += 1
        if enabled, entries[serverId]?.service == nil {
            let started = epoch
            Task { await connect(serverId, epoch: started) }
        }
    }

    /// The viewer's order of servers, best first. Servers not named keep their place after the named ones.
    public func setOrder(_ ids: [String]) {
        defaults.set(ids, forKey: Keys.order)
        publish(reset: false)
        generation += 1
    }

    public func resetOrder() {
        defaults.removeObject(forKey: Keys.order)
        publish(reset: false)
        generation += 1
    }

    // MARK: What requests report back

    /// A request to a server finished: how long it took, or that it failed.
    public func noteResponse(serverId: String, seconds: TimeInterval?, refused: Bool = false) {
        guard status(serverId) != nil else { return }
        update(serverId) {
            if refused {
                $0.state = .needsSignIn
            } else if let seconds {
                // Under 5 ms the answer came from the cache: it says nothing about the server.
                guard seconds >= 0.005 else { return }
                $0.responseTime = seconds
                $0.isSlow = $0.route == .relay || seconds > Self.slowAfter
            } else {
                $0.isSlow = true
            }
        }
    }

    /// A server stopped answering during use: it goes offline and is tried again in the background.
    public func markOffline(_ serverId: String) {
        guard serverId != homeId, status(serverId)?.state == .ready else { return }
        entries[serverId]?.service = nil
        update(serverId) { $0.state = .offline }
        generation += 1
        scheduleRetry()
    }

    // MARK: Private

    private func update(_ id: String, _ change: (inout PlexServerStatus) -> Void) {
        guard let index = servers.firstIndex(where: { $0.id == id }) else { return }
        var status = servers[index]
        change(&status)
        if status != servers[index] { servers[index] = status }
    }

    /// Rebuilds `servers` from the entries, keeping what is known about each.
    private func publish(reset: Bool) {
        let disabled = Set(defaults.stringArray(forKey: Keys.disabled) ?? [])
        let previous = Dictionary(uniqueKeysWithValues: servers.map { ($0.id, $0) })
        let saved = defaults.stringArray(forKey: Keys.order) ?? []
        func defaultRank(_ resource: PlexServerResource) -> Int {
            resource.id == homeId ? 0 : (resource.owned ? 1 : 2)
        }
        let ordered = entries.values.map(\.resource).sorted { a, b in
            let ia = saved.firstIndex(of: a.id), ib = saved.firstIndex(of: b.id)
            switch (ia, ib) {
            case let (x?, y?): return x < y
            case (_?, nil): return true
            case (nil, _?): return false
            default:
                if defaultRank(a) != defaultRank(b) { return defaultRank(a) < defaultRank(b) }
                return a.name.localizedCaseInsensitiveCompare(b.name) == .orderedAscending
            }
        }
        servers = ordered.map { resource in
            let enabled = !disabled.contains(resource.id)
            if !reset, var old = previous[resource.id] {
                old.isEnabled = enabled
                if !enabled { old.state = .off }
                return old
            }
            return PlexServerStatus(
                id: resource.id, name: resource.name, owned: resource.owned, isHome: resource.id == homeId,
                isEnabled: enabled, state: enabled ? .connecting : .off, route: nil, address: nil, responseTime: nil, isSlow: false
            )
        }
    }

    private func logSummary() {
        let lines = servers.map { status -> String in
            let time = status.responseTime.map { String(format: "%.0f ms", $0 * 1000) } ?? "-"
            let route = status.route.map { "\($0)" } ?? "-"
            return "\(status.name)\(status.isHome ? " (home)" : "") \(status.state.rawValue) \(route) \(time)\(status.isSlow ? " slow" : "")"
        }
        print("[PlexPool] servers: \(lines.joined(separator: " | "))")
    }
}
