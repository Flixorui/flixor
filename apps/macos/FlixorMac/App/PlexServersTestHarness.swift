//
//  PlexServersTestHarness.swift
//  FlixorMac
//
//  Test builds only (compile with FLIXOR_PLAYER_TEST; no edition that ships sets it).
//  Points the app at the two stand-in Plex servers of `apps/tvos/scripts/plex-standin.py serve`
//  (overlapping titles and rating keys) and checks that they read as one library:
//
//    open -g -n --stdout log Flixor.app --args -testPlay plexmerge [-testPorts 8811,8812]
//
//  With -testShots <folder> it also draws the server settings and the version picker there; with
//  -testReal YES it reads the account's own servers instead (counts only, nothing is written).
//
//  Started by PlayerTestHarness; shows no window. The account, Trakt and the stored session are
//  not touched.
//

#if FLIXOR_PLAYER_TEST
import AppKit
import FlixorKit
import SwiftUI

@MainActor
enum PlexServersTest {
    private static var failures = 0
    private static var ports = [8811, 8812]
    private static var pool: PlexServerPool { FlixorCore.shared.plexPool }
    private static let api = APIClient.shared

    private static func say(_ text: String) {
        FileHandle.standardOutput.write(Data("TEST \(text)\n".utf8))
    }

    private static func check(_ name: String, _ passed: Bool, _ detail: String = "") {
        if !passed { failures += 1 }
        say("\(passed ? "ok  " : "FAIL") \(name)\(detail.isEmpty ? "" : ": \(detail)")")
    }

    static func run() async {
        if UserDefaults.standard.bool(forKey: "testReal") { return await readOwnServers() }
        if let given = UserDefaults.standard.string(forKey: "testPorts") { ports = given.split(separator: ",").compactMap { Int($0) } }
        guard ports.count == 2 else { return say("FAIL two ports are needed") }
        for server in 0...1 { await post(server, "_reset") }
        FlixorCore.shared.debugUsePlexServers(standIns)
        await wait(15) { pool.active.count == 2 }
        check("two servers connected", pool.active.count == 2, pool.servers.map { "\($0.name) \($0.isActive)" }.joined(separator: ", "))
        say("preferred copy: \(PlexCopyPreference.current.rawValue)")

        if let folder = UserDefaults.standard.string(forKey: "testShots") { return await draw(into: folder) }

        await libraries()
        await searching()
        await oldIds()
        await film()
        await show()
        await home()
        await playback()
        await watched()
        await oneServerDown()
        for server in 0...1 { await post(server, "_reset") }
        say(failures == 0 ? "DONE all passed" : "DONE \(failures) failed")
    }

    // MARK: - Checks

    private struct Library: Decodable { let key: String; let title: String; let type: String }
    private struct Item: Decodable { let ratingKey: String; let title: String?; let viewOffset: Int?; let viewCount: Int? }
    private struct Children: Decodable { let Metadata: [Item]? }

    private static func libraries() async {
        let all: [Library] = (try? await api.get("/api/plex/libraries")) ?? []
        check("libraries of both", Set(all.map(\.key)) == ["1", "2", "standin-beta:1", "standin-beta:2"], all.map { "\($0.key)=\($0.title)" }.joined(separator: ", "))
        let filter = PlexLibraryFilter(enabledKeys: ["1", "2"])
        check("saved library choice", filter.shows("1") && filter.shows("2"), "from another server, not chosen: \(filter.shows("standin-beta:1"))")

        let settings = LibraryScreenSettings.shared
        let lastTab = settings.lastTab
        defer { settings.lastTab = lastTab }
        let model = LibraryViewModel()
        await model.loadIfNeeded()
        check("library tabs", !model.sections.isEmpty, model.sections.map(\.title).joined(separator: ", "))
        if let beta = model.sections.first(where: { $0.id == "standin-beta:1" }) {
            model.selectSection(beta)
            await wait(8) { !model.isLoading && !model.items.isEmpty && model.items.allSatisfy { $0.id.contains("standin-beta") } }
            check("the other server's library", Set(model.items.map(\.id)) == ["plex:standin-beta:101", "plex:standin-beta:102"],
                  model.items.map { "\($0.id) \($0.media.title)" }.joined(separator: ", "))
        }
    }

    private static func searching() async {
        let found: [Item] = (try? await api.get("/api/plex/search", queryItems: [.init(name: "query", value: "Shared"), .init(name: "type", value: "1")])) ?? []
        check("search lists the film once", found.count == 1, found.map(\.ratingKey).joined(separator: ", "))
        let model = SearchViewModel()
        await wait(1) { false }
        model.query = "only"
        await wait(10) { model.plexResults.count >= 2 }
        check("search screen finds both servers' films", Set(model.plexResults.map(\.id)) == ["plex:102", "plex:standin-beta:101"],
              model.plexResults.map { "\($0.id) \($0.title)" }.joined(separator: ", "))
        model.query = ""
    }

    private static func oldIds() async {
        let bare: Item? = try? await api.get("/api/plex/metadata/102")
        let scoped: Item? = try? await api.get("/api/plex/metadata/standin-beta:102")
        check("an id without a server is the home server's", bare?.title == "Alpha Only" && bare?.ratingKey == "102", bare?.title ?? "nil")
        check("an id with a server is that server's", scoped?.title == "Shared Feature" && scoped?.ratingKey == "standin-beta:102", scoped?.ratingKey ?? "nil")
        let source = DownloadManager.source(of: "standin-beta:102", serverId: "standin-alpha")
        let old = DownloadManager.source(of: "102", serverId: "standin-alpha")
        check("download keys", source == ("standin-beta", "102") && old == ("standin-alpha", "102"))
    }

    private static func film() async {
        let model = DetailsViewModel()
        let item = mediaItem("plex:101", "Shared Feature", "movie")
        await model.load(for: item)
        await wait(10) { model.copies.count == 2 }
        let versions = model.versionDetails(of: model.copies)
        check("copies of a film", versions.count == 2, versions.map { "\($0.copy?.serverName ?? "?") \($0.label) \($0.copy?.playId ?? "")" }.joined(separator: " | "))
        check("Play From is offered", model.offersCopies)
        guard let best = model.preferredCopy else { return check("best copy", false) }
        let playing = model.playing(item, from: best, of: model.copies)
        if PlexCopyPreference.current == .bestQuality {
            check("the 4K copy plays", playing.id == "plex:standin-beta:102", playing.id)
            check("page badges follow it", model.badges.contains("4K"), model.badges.joined(separator: ", "))
        }
        check("resumes where it was last left", playing.viewOffset == 60000, "\(playing.viewOffset ?? 0)")
        if let own = model.copies.first(where: { $0.key == "101" }) {
            model.chooseCopy(own.id)
            check("the picked copy plays", model.preferredCopy?.key == "101" && model.playing(item, from: own, of: model.copies).id == "plex:101")
            check("and resumes at the newer position", model.playing(item, from: own, of: model.copies).viewOffset == 60000)
        }
    }

    private static func show() async {
        for id in ["plex:201", "plex:standin-beta:301"] {
            let model = DetailsViewModel()
            await model.load(for: mediaItem(id, "Shared Show", "show"))
            await wait(10) { model.episodes.count == 3 }
            check("seasons of \(id)", model.seasons.count == 1, model.seasons.map(\.id).joined(separator: ", "))
            check("episodes of \(id)", model.episodes.map(\.title) == ["Pilot", "Second", "Third"],
                  model.episodes.map { "\($0.title) \($0.id) \($0.progressPct ?? 0)%" }.joined(separator: ", "))
        }
        let model = DetailsViewModel()
        await model.load(for: mediaItem("plex:222", "Second", "episode"))
        await wait(10) { model.copies.count == 2 }
        check("copies of an episode", model.offersCopies, model.copies.map(\.playId).joined(separator: ", "))
        check("its show", model.showRatingKey == "201", model.showRatingKey ?? "nil")
        let scoped = DetailsViewModel()
        await scoped.load(for: mediaItem("plex:standin-beta:323", "Third", "episode"))
        check("the show of the other server's episode", scoped.showRatingKey == "standin-beta:301", scoped.showRatingKey ?? "nil")
    }

    private static func home() async {
        let model = HomeViewModel()
        await model.loadPlexContinueWatching()
        await wait(6) { model.continueWatchingItems.contains { $0.title == "Shared Feature" } }
        let films = model.continueWatchingItems.filter { $0.title == "Shared Feature" }
        check("Continue Watching lists the film once", films.count == 1 && films.first?.viewOffset == 60000,
              films.map { "\($0.id) at \($0.viewOffset ?? 0)" }.joined(separator: ", "))
        await model.loadRecentlyAddedSections()
        await wait(6) { !model.recentlyAddedSections.isEmpty }
        let rows = model.recentlyAddedSections.map { "\($0.title) [\($0.items.map(\.id).joined(separator: " "))]" }
        let shared = model.recentlyAddedSections.flatMap(\.items).filter { $0.title == "Shared Feature" }
        check("Recently Added lists the film once", shared.count == 1, rows.joined(separator: "; "))
        let favorites = ((try? await api.plexCollections()) ?? []).filter { $0.title == "Favorites" }
        check("Favorites is one collection", favorites.count == 1, favorites.first?.keys.joined(separator: ", ") ?? "none")
        let inside = (try? await api.plexCollectionItems(keys: favorites.first?.keys ?? [], size: 50)) ?? []
        check("with the films of both", Set(inside.compactMap(\.title)) == ["Shared Feature", "Alpha Only", "Beta Only"] && inside.count == 3,
              inside.compactMap(\.ratingKey).joined(separator: ", "))
    }

    private static func playback() async {
        do {
            let own = try await PlexPlaybackSource.resolve("plex:101")
            let other = try await PlexPlaybackSource.resolve("plex:standin-beta:102")
            check("playback address", own.baseURL.hasSuffix(":\(ports[0])") && own.ratingKey == "101" && other.baseURL.hasSuffix(":\(ports[1])") && other.ratingKey == "102",
                  "\(own.itemId) \(other.itemId)")
            check("each with its own access", own.token != other.token)
        } catch { check("playback address", false, error.localizedDescription) }
        let next = await PlexPlaybackSource.nextCopy(after: "plex:101")
        check("the copy to fall back to", next?.itemId == "plex:standin-beta:102", next?.itemId ?? "nil")
    }

    private static func watched() async {
        guard PlexServerPool.syncsWatchState else { return say("watch state is not synced between servers (setting)") }
        struct Body: Encodable { let ratingKey: String; var time: Int?; var duration: Int?; var state: String? }
        do {
            let _: Anything = try await api.post("/api/plex/progress", body: Body(ratingKey: "standin-beta:102", time: 75000, duration: 150_000, state: "paused"))
            await FlixorCore.shared.plexWatchSync.settle()
            var (a, b) = (await state(0, "101"), await state(1, "102"))
            check("progress on both", abs((a?.viewOffset ?? 0) - 75000) < 2000 && b?.viewOffset == 75000, "\(a?.viewOffset ?? -1) and \(b?.viewOffset ?? -1)")
            let _: Anything = try await api.post("/api/plex/scrobble", body: Body(ratingKey: "101"))
            await FlixorCore.shared.plexWatchSync.settle()
            (a, b) = (await state(0, "101"), await state(1, "102"))
            check("watched on both", (a?.viewCount ?? 0) > 0 && (b?.viewCount ?? 0) > 0, "\(a?.viewCount ?? 0) and \(b?.viewCount ?? 0)")
            let _: Anything = try await api.post("/api/plex/unscrobble", body: Body(ratingKey: "standin-beta:102"))
            await FlixorCore.shared.plexWatchSync.settle()
            (a, b) = (await state(0, "101"), await state(1, "102"))
            check("unwatched on both", a?.viewCount == 0 && b?.viewCount == 0, "\(a?.viewCount ?? -1) and \(b?.viewCount ?? -1)")
            let untouched = await state(0, "102")
            check("the other film with that key is untouched", (untouched?.viewCount ?? 0) == 0 && (untouched?.viewOffset ?? 0) == 0)
        } catch { check("watch state", false, error.localizedDescription) }
    }

    private static func oneServerDown() async {
        // Words not searched yet: answers are kept for a while.
        await post(1, "_control", ["delay": 4])
        var began = Date()
        var steps: [String] = []
        let stream: AsyncStream<APIClient.PlexSnapshot<Item>> = api.plexSearchSnapshots(query: "Onl", type: 1)
        for await snapshot in stream { steps.append("\(snapshot.items.count) after \(String(format: "%.1f", Date().timeIntervalSince(began))) s") }
        check("a server that takes 4 s fills in", steps.count >= 2 && steps.last?.hasPrefix("2 ") == true, steps.joined(separator: ", "))
        await post(1, "_control", ["delay": 0, "down": true])
        began = Date()
        let left: [Item] = (try? await api.get("/api/plex/search", queryItems: [.init(name: "query", value: "Feature"), .init(name: "type", value: "1")])) ?? []
        check("search with a server down", left.map(\.ratingKey) == ["101"], "\(left.map(\.ratingKey)) after \(String(format: "%.1f", Date().timeIntervalSince(began))) s")
        let children: Children? = try? await api.get("/api/plex/dir/library/metadata/201/children")
        check("a show with a server down", children?.Metadata?.count == 1)
        let model = DetailsViewModel()
        await model.load(for: mediaItem("plex:101", "Shared Feature", "movie"))
        check("a film with a server down", model.playableId == "plex:101" && model.error == nil, model.playableId ?? "nil")
        await post(1, "_control", ["down": false])
        await post(0, "_control", ["down": true])
        let next = await PlexPlaybackSource.nextCopy(after: "plex:101")
        check("fallback once the title's own server is gone", next?.itemId == "plex:standin-beta:102", next?.itemId ?? "nil")
        let other: [Item] = (try? await api.get("/api/plex/search", queryItems: [.init(name: "query", value: "Featur"), .init(name: "type", value: "1")])) ?? []
        check("search with the home server down", other.map(\.ratingKey) == ["standin-beta:102"], "\(other.map(\.ratingKey))")
        await post(0, "_control", ["down": false])
    }

    // MARK: - The account's own servers

    private static func readOwnServers() async {
        await wait(15) { !pool.active.isEmpty }
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        say("servers: \(pool.servers.count), connected \(pool.active.count)")
        let libraries: [Library] = (try? await api.get("/api/plex/libraries")) ?? []
        say("libraries: \(libraries.count), of other servers \(libraries.filter { $0.key.contains(":") }.count)")
        let home = HomeViewModel()
        await home.loadPlexContinueWatching()
        await home.loadRecentlyAddedSections()
        await wait(20) { !home.recentlyAddedSections.isEmpty }
        say("continue watching: \(home.continueWatchingItems.count), recently added: \(home.recentlyAddedSections.map(\.items.count))")
        guard let item = home.recentlyAddedSections.flatMap(\.items).first(where: { $0.type == "movie" }) else { return say("no film") }
        let model = DetailsViewModel()
        await model.load(for: item)
        await wait(8) { model.copies.count > 1 }
        say("a film: copies \(model.copies.count), servers \(Set(model.copies.map(\.serverId)).count), error \(model.error ?? "none")")
        guard let show = home.recentlyAddedSections.flatMap(\.items).first(where: { $0.type == "show" }) else { return say("no show") }
        let series = DetailsViewModel()
        await series.load(for: show)
        await wait(8) { series.copies.count > 1 }
        say("a show: seasons \(series.seasons.count), episodes \(series.episodes.count), servers \(Set(series.copies.map(\.serverId)).count), error \(series.error ?? "none")")
    }

    // MARK: - Pictures

    private static func draw(into folder: String) async {
        let model = DetailsViewModel()
        await model.load(for: mediaItem("plex:101", "Shared Feature", "movie"))
        await wait(10) { model.copies.count == 2 }
        await draw(VersionPickerSheet(versions: model.versionDetails(of: model.copies), title: "Shared Feature", onSelect: { _ in }, onCancel: {}), 500, 420, "\(folder)/picker.png")
        await draw(ScrollView { PlexServersView().padding(24) }.environmentObject(SessionManager.shared).environmentObject(APIClient.shared).environmentObject(FlixorCore.shared).flixorAppearance(), 720, 900, "\(folder)/servers.png")
    }

    private static func draw(_ view: some View, _ width: CGFloat, _ height: CGFloat, _ path: String) async {
        let window = NSPanel(contentRect: NSRect(x: -4000, y: 0, width: width, height: height), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .darkAqua)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view.frame(width: width, height: height).background(Color(white: 0.12)).environment(\.colorScheme, .dark))
        window.contentView = host
        window.orderFrontRegardless()
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        if let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
            host.cacheDisplay(in: host.bounds, to: image)
            try? image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
        }
        window.orderOut(nil)
        say("drew \(path)")
    }

    // MARK: - Stand-ins

    /// As `plex-standin.py resources` describes them; made-up access values, not secrets.
    private static var standIns: [PlexServerResource] {
        [("alpha", "Alpha", true), ("beta", "Beta", false)].enumerated().map { index, server in
            PlexServerResource(
                id: "standin-\(server.0)", name: "Stand-in \(server.1)", owned: server.2, accessToken: "standin-token-\(server.0)",
                publicAddress: "127.0.0.1", presence: true,
                connections: [PlexConnectionResource(uri: "http://127.0.0.1:\(ports[index])", protocol: "http", local: true, relay: false, IPv6: false)]
            )
        }
    }

    private struct Anything: Decodable { init(from decoder: Decoder) throws {} }
    private struct State: Decodable { let viewOffset: Int?; let viewCount: Int? }

    private static func state(_ server: Int, _ key: String) async -> State? {
        guard let url = URL(string: "http://127.0.0.1:\(ports[server])/_state"),
              let (data, _) = try? await URLSession.shared.data(from: url) else { return nil }
        return (try? JSONDecoder().decode([String: State].self, from: data))?[key]
    }

    private static func post(_ server: Int, _ path: String, _ body: [String: Any] = [:]) async {
        guard let url = URL(string: "http://127.0.0.1:\(ports[server])/\(path)") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        _ = try? await URLSession.shared.data(for: request)
    }

    private static func wait(_ seconds: Double, until done: () -> Bool) async {
        let end = Date().addingTimeInterval(seconds)
        while !done(), Date() < end { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    private static func mediaItem(_ id: String, _ title: String, _ type: String) -> MediaItem {
        MediaItem(
            id: id, title: title, type: type, thumb: nil, art: nil, year: nil, rating: nil, duration: nil, viewOffset: nil,
            summary: nil, grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil, grandparentRatingKey: nil,
            parentIndex: nil, index: nil, parentRatingKey: nil, parentTitle: nil, leafCount: nil, viewedLeafCount: nil
        )
    }
}
#endif
