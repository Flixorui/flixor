//
//  PlayerTestHarness.swift
//  FlixorMac
//
//  Test builds only (compile with FLIXOR_PLAYER_TEST; no edition that ships sets it).
//  Opens the real player in a small corner window that never takes focus, runs a list of
//  commands and prints what the player reports:
//
//    open -g -n --stdout log Flixor.app --args -testPlay /path/film.mkv \
//      -testScript "wait:4,state,seek:30,wait:2,state,quit" [-videoEngine aether]
//
//  -testPlay takes a file path, an http(s) URL (played as an addon stream; headers as
//  "Name=value" in -testHeader) or plex:<ratingKey>.
//

#if FLIXOR_PLAYER_TEST
import AppKit
import SwiftUI
import FlixorKit

@MainActor
final class PlayerTestHarness {
    static let shared = PlayerTestHarness()
    static let itemId = "flixor-player-test"
    static weak var viewModel: PlayerViewModel?
    static var isRequested: Bool { UserDefaults.standard.string(forKey: "testPlay") != nil }

    private var window: NSWindow?
    private let router = NavigationRouter()
    private let mainViewState = MainViewState()
    private let started = Date()

    static func startIfRequested() {
        guard isRequested else { return }
        // The app's own window stays out of sight.
        NotificationCenter.default.addObserver(forName: NSWindow.didUpdateNotification, object: nil, queue: .main) { note in
            guard let window = note.object as? NSWindow, !(window is NSPanel) else { return }
            window.alphaValue = 0
            window.ignoresMouseEvents = true
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didFinishLaunchingNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in await shared.run() }
        }
    }

    private func say(_ text: String) {
        FileHandle.standardOutput.write(Data(String(format: "TEST %.2f %@\n", Date().timeIntervalSince(started), text).utf8))
    }

    private func run() async {
        NSApp.setActivationPolicy(.accessory)
        let defaults = UserDefaults.standard
        let target = defaults.string(forKey: "testPlay") ?? ""
        _ = await FlixorCore.shared.initialize()
        NSApp.windows.forEach { $0.orderOut(nil) }

        if let name = defaults.string(forKey: "testPlexServer"), await !usePlexServer(name) { say("no such plex server"); exit(2) }
        if let ports = defaults.string(forKey: "testStandins") { await useStandIns(ports.split(separator: ",").map(String.init)) }
        if target == "bifs" { await listPreviewIndexes(); exit(0) }
        if target == "plexlist" { await listPlex(); exit(0) }
        if target == "plexmerge" { await PlexServersTest.run(); exit(0) }
        if target == "moved" { checkMovedSettings(); exit(0) }
        if target == "settings" { return await showSettings() }
        if target.hasPrefix("page:") { return await showPage(String(target.dropFirst(5))) }
        if target.hasPrefix("live:") { return await playLive(String(target.dropFirst(5))) }
        guard let destination = await destination(for: target) else { say("no such item"); exit(2) }
        let size = defaults.string(forKey: "testSize")?.split(separator: "x").compactMap { Double($0) } ?? [480, 270]
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let window = NSPanel(
            contentRect: NSRect(x: screen.maxX - size[0] - 12, y: screen.minY + 12, width: size[0], height: size[1]),
            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false
        )
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        let cycles = defaults.integer(forKey: "testCycles")
        if cycles == 0 { window.contentView = playerView(destination) }
        window.orderFrontRegardless()
        self.window = window
        say("opened window=\(window.windowNumber)")

        if cycles > 0 { return await cycle(cycles, destination) }

        // Silent unless asked: tests run while someone works on this Mac.
        for _ in 0..<100 where Self.viewModel?.playbackEngine?.isInitialized != true { try? await Task.sleep(nanoseconds: 20_000_000) }
        if !defaults.bool(forKey: "testSound") { Self.viewModel?.playbackEngine?.setMute(true) }

        for command in (defaults.string(forKey: "testScript") ?? "wait:5,state,quit").split(separator: ",") {
            let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
            await perform(parts[0], parts.count > 1 ? parts[1] : "")
        }
        await quit()
    }

    /// Another server of the account becomes the home server, in memory only.
    private func usePlexServer(_ name: String) async -> Bool {
        guard let servers = try? await FlixorCore.shared.getPlexServers(), let server = servers.first(where: { $0.name == name }) else { return false }
        for connection in server.connections.sorted(by: { !$0.relay && $1.relay }) where !connection.local {
            guard let url = URL(string: connection.uri + "/identity") else { continue }
            var request = URLRequest(url: url); request.timeoutInterval = 6
            if let (_, response) = try? await URLSession.shared.data(for: request), (response as? HTTPURLResponse)?.statusCode == 200 {
                FlixorCore.shared.debugUsePlexServers([PlexServerResource(
                    id: server.id, name: server.name, owned: server.owned, accessToken: server.accessToken,
                    publicAddress: server.publicAddress, presence: server.presence, connections: [connection])])
                return true
            }
        }
        return false
    }

    /// The stand-in servers of apps/tvos/scripts/plex-standin.py instead of the account's, in memory only.
    private func useStandIns(_ ports: [String]) async {
        // The app's own start brings the account's servers once.
        for _ in 0..<60 where FlixorCore.shared.plexPool.active.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        FlixorCore.shared.debugUsePlexServers(zip(["alpha", "beta"], ports).map { name, port in
            PlexServerResource(
                id: "standin-\(name)", name: "Stand-in \(name)", owned: name == "alpha", accessToken: "standin-token-\(name)",
                publicAddress: "127.0.0.1", presence: true,
                connections: [PlexConnectionResource(uri: "http://127.0.0.1:\(port)", protocol: "http", local: true, relay: false, IPv6: false)])
        })
        for _ in 0..<100 where FlixorCore.shared.plexPool.active.count != ports.count { try? await Task.sleep(nanoseconds: 100_000_000) }
        say("stand-ins \(FlixorCore.shared.plexPool.active.count)")
    }

    /// Keys and formats of the library's titles, to pick test material from.
    private func listPlex() async {
        for _ in 0..<50 where FlixorCore.shared.plexServer == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        guard let server = FlixorCore.shared.plexServer else { return say("no plex server") }
        for library in (try? await server.getLibraries()) ?? [] where library.type == "movie" || library.type == "show" {
            let items = (try? await server.getLibraryItems(key: library.key, type: library.type == "movie" ? 1 : 4, limit: 60)) ?? []
            say("library \(library.key) \(library.type) \(items.count)")
            for item in items {
                let m = item.Media?.first
                say("key \(item.ratingKey) \(m?.container ?? "-") \(m?.videoCodec ?? "-") \(m?.videoProfile ?? "-") \(m?.width ?? 0) \(m?.audioCodec ?? "-") \(m?.audioChannels ?? 0)ch \(m?.bitrate ?? 0)k \((m?.duration ?? 0) / 60000)min")
            }
        }
    }

    /// Titles whose server made seek-bar pictures.
    private func listPreviewIndexes() async {
        func json(_ url: String, _ token: String) async -> [String: Any]? {
            guard let url = URL(string: url) else { return nil }
            var request = URLRequest(url: url, timeoutInterval: 12)
            request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
            return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["MediaContainer"] as? [String: Any]
        }
        for server in (try? await FlixorCore.shared.getPlexServers()) ?? [] {
            var found: [String] = [], seen = 0, sections: [[String: Any]]?, base = ""
            for connection in server.connections.sorted(by: { !$0.relay && $1.relay }) where sections == nil {
                base = connection.uri
                sections = await json(base + "/library/sections", server.accessToken)?["Directory"] as? [[String: Any]]
            }
            for section in sections ?? [] {
                guard let key = section["key"] as? String, let kind = section["type"] as? String, kind == "movie" || kind == "show" else { continue }
                let titles = await json(base + "/library/sections/\(key)/all?type=\(kind == "movie" ? 1 : 4)&sort=addedAt:desc&X-Plex-Container-Start=0&X-Plex-Container-Size=150", server.accessToken)
                for title in titles?["Metadata"] as? [[String: Any]] ?? [] {
                    seen += 1
                    let parts = ((title["Media"] as? [[String: Any]]) ?? []).compactMap { ($0["Part"] as? [[String: Any]])?.first }
                    if parts.first?["indexes"] != nil, let key = title["ratingKey"] as? String { found.append(key) }
                }
            }
            say("bifs \(server.name) sections=\(sections?.count ?? -1) titles=\(seen) with=\(found.count) \(found.prefix(6))")
        }
    }

    /// Live TV against a local server ("live:http://127.0.0.1:9480"), never the real provider.
    private func playLive(_ server: String) async {
        #if FLIXOR_LIVE_TV
        LiveTVStore.shared.useTestAccount(LiveTVAccount(name: "Test", serverURL: server, username: "u", password: "p"))
        func source(_ id: String) -> VerifiedSource {
            VerifiedSource(id: id, channelId: nil, channel: "Test", region: "", language: "", coast: "", quality: "", checkedAt: "", evidence: "")
        }
        let sources = (UserDefaults.standard.string(forKey: "testLiveSources") ?? "404,1").split(separator: ",").map(String.init)
        func channel(_ sources: [String], _ id: String = "1") -> LiveChannel { LiveChannel(id: id, name: "Test", originalName: "Test", category: "", categoryId: "", genre: "", epgId: "",
                                  quality: "", feed: "", core: false, sources: sources.map(source), variants: 1) }
        let player = LiveTVPlayerModel()
        player.isMuted = true
        let screen = NSScreen.main?.visibleFrame ?? .zero
        let window = NSPanel(contentRect: NSRect(x: screen.maxX - 492, y: screen.minY + 12, width: 480, height: 270),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: LiveTVPlayerView(player: player)
            .environmentObject(mainViewState).environmentObject(router).flixorAppearance().preferredColorScheme(.dark))
        window.orderFrontRegardless()
        self.window = window
        func state(_ name: String) {
            func list(_ tracks: [PlayerTrack]) -> String { tracks.map { "\($0.id):\($0.displayName)\($0.selected ? "*" : "")" }.joined(separator: " | ") }
            say(String(format: "live %@ state=%@ source=%@ t=%.1f paused=%@ buffering=%@ audio=[%@] subs=[%@] ", name, "\(player.state)", player.currentSourceId ?? "-",
                       player.controller?.currentTimePosition ?? -1, "\(player.isPaused)", "\(player.isBuffering)", list(player.audioTracks), list(player.subtitleTracks))
                + ((player.controller as? AetherPlaybackEngine)?.debugSummary ?? "mpv"))
        }
        /// Seconds until the channel plays.
        func started(_ limit: Double) async -> Double? {
            let from = Date()
            while Date().timeIntervalSince(from) < limit {
                if player.state == .playing { return Date().timeIntervalSince(from) }
                if case .failed = player.state { return nil }
                try? await Task.sleep(nanoseconds: 50_000_000)
            }
            return nil
        }
        // The app's own start replaces the account once.
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        LiveTVStore.shared.useTestAccount(LiveTVAccount(name: "Test", serverURL: server, username: "u", password: "p"))
        LiveTVStore.shared.showForTest(channel(sources))
        player.play(channel(sources))
        for command in (UserDefaults.standard.string(forKey: "testScript") ?? "wait:4,state,wait:12,state").split(separator: ",") {
            let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : "", number = Double(value) ?? 0
            switch parts[0] {
            case "wait": try? await Task.sleep(nanoseconds: UInt64(number * 1e9)); continue
            case "started": say("live started after \(await started(number).map { String(format: "%.1f", $0) } ?? "never")")
            case "pause": player.togglePause()
            case "golive": player.goLive()
            case "mpv": say("live offers MPV \(player.offersMPV) failure=\(player.controller?.lastFailure.map { "\($0.isFormat) \($0.message)" } ?? "-")"); player.playWithMPV()
            case "snap": snap(value); continue
            case "source": player.selectSource(value == "auto" ? nil : value)
            case "retry": player.retry()
            case "audio": player.selectAudio(Int(number))
            case "sub": player.selectSubtitle(number > 0 ? Int(number) : nil)
            case "pip": await openPiP()
            case "press": press(value)
            case "zap":
                // Channel after channel.
                var failures = 0, times: [Double] = []
                for n in 1...max(1, Int(number)) {
                    player.play(channel(["\(n % 9 + 1)"], "zap\(n)"))
                    if let seconds = await started(20) { times.append(seconds) } else { failures += 1 }
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    if n % 10 == 0 {
                        var info = task_vm_info_data_t(), count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / 4)
                        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) } }
                        say(String(format: "zap %d failures=%d mean=%.2f max=%.2f memory=%lluMB", n, failures, times.reduce(0, +) / Double(max(1, times.count)), times.max() ?? 0, info.phys_footprint >> 20))
                    }
                }
            default: break
            }
            try? await Task.sleep(nanoseconds: 100_000_000)
            state(String(command))
        }
        player.stop()
        window.contentView = nil
        say("live stopped state=\(player.state)")
        #endif
        exit(0)
    }

    /// Opens, seeks and closes the title again and again in the same app.
    private func cycle(_ count: Int, _ destination: PlayerDestination) async {
        var failures = 0
        final class Weak { weak var object: AnyObject?; init(_ object: AnyObject?) { self.object = object } }
        var models: [Weak] = [], engines: [Weak] = []
        for index in 1...count {
            // Not the player before this one, which may live a moment longer.
            Self.viewModel = nil
            window?.contentView = playerView(destination)
            for _ in 0..<200 where !(Self.viewModel?.isPlaying == true && (Self.viewModel?.currentTime ?? 0) > 0.1) { try? await Task.sleep(nanoseconds: 50_000_000) }
            Self.viewModel?.playbackEngine?.setMute(true)
            Self.viewModel?.seek(to: Double(5 + index % 40))
            try? await Task.sleep(nanoseconds: 400_000_000)
            let position = Self.viewModel?.currentTime ?? 0
            if Self.viewModel?.error != nil || abs(position - Double(5 + index % 40)) > 3 { failures += 1; say("cycle \(index) at \(position) error=\(Self.viewModel?.error ?? "-")") }
            models.append(Weak(Self.viewModel)); engines.append(Weak(Self.viewModel?.playbackEngine))
            Self.viewModel?.stopPlayback()
            window?.contentView = nil
            try? await Task.sleep(nanoseconds: 200_000_000)
            if index == 1 || index % 10 == 0 { say("cycle \(index) failures=\(failures) memory=\((MPVPlayerController.appMemoryUsage() ?? 0) / 1_048_576)MB alive: models \(models.filter { $0.object != nil }.count) engines \(engines.filter { $0.object != nil }.count)") }
        }
        // Time for a leaks/heap look from outside.
        try? await Task.sleep(nanoseconds: UInt64(UserDefaults.standard.integer(forKey: "testHold")) * 1_000_000_000)
        exit(0)
    }

    private func playerView(_ destination: PlayerDestination) -> NSView {
        NSHostingView(rootView: NavigationStack { PlayerView(destination: destination) }
            .environmentObject(SessionManager.shared).environmentObject(APIClient.shared).environmentObject(FlixorCore.shared)
            .environmentObject(router).environmentObject(mainViewState)
            .flixorAppearance().preferredColorScheme(.dark))
    }

    /// Updating from versions with other saved settings, in a scratch settings file of its own.
    private func checkMovedSettings() {
        let entry = { (key: String, value: String, on: Bool) in Data(#"[{"id":"\#(UUID())","key":"\#(key)","value":"\#(value)","isEnabled":\#(on)}]"#.utf8) }
        let cases: [(String, [String: Any])] = [
            ("fresh", [:]), ("stored MPV", ["playerBackend": "MPV"]), ("stored AVPlayer", ["playerBackend": "AVPlayer"]),
            ("own settings", ["playerBackend": "MPV", "mpvHardwareDecoding": false, "mpvHdrEnabled": false, "mpvBufferSize": 512, "maxVolume": 200]),
            ("hwdec=no", ["mpvConfigEntries": entry("hwdec", "no", true)]),
            ("hwdec=no in a profile", ["profile_7_mpvConfigEntries": entry("hwdec", "no", true)]),
            ("hwdec=no switched off", ["mpvConfigEntries": entry("hwdec", "no", false)]),
            ("damaged entries", ["mpvConfigEntries": Data("x".utf8)]),
        ]
        for (name, values) in cases {
            let suite = "com.flixor.mac.player-test"
            guard let store = UserDefaults(suiteName: suite) else { say("no suite"); return }
            store.removePersistentDomain(forName: suite)
            values.forEach { store.set($1, forKey: $0) }
            store.movePlayerSettingsToAether()
            let after = "\(store.playerBackend) hw=\(store.hardwareDecoding) hdr=\(store.hdrEnabled) buffer=\(store.bufferSize) quiet=\(store.raiseQuietAudio)"
            store.set("MPV", forKey: "playerBackend")
            store.movePlayerSettingsToAether()
            say("moved \(name): \(after); MPV chosen later: \(store.playerBackend)")
            store.removePersistentDomain(forName: suite)
        }
    }

    private func showSettings() async {
        let window = NSPanel(contentRect: NSRect(x: 40, y: 40, width: 700, height: 760), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        window.contentView = NSHostingView(rootView: ScrollView { PlayerSettingsView().padding() }.background(Color.black)
            .environmentObject(SessionManager.shared).environmentObject(APIClient.shared).environmentObject(FlixorCore.shared)
            .flixorAppearance().preferredColorScheme(.dark))
        window.orderBack(nil)
        self.window = window
        say("opened window=\(window.windowNumber)")
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        snap("settings")
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        exit(0)
    }

    /// A whole page with the account's own data, behind every other window: home, new, search, details:<id>,
    /// appearance, rows, detailsettings. Commands: wait, scroll:<points from the top>, click:<x>/<y>, find:<text>, snap:<name>.
    private func showPage(_ page: String) async {
        for _ in 0..<60 where FlixorCore.shared.plexPool.active.isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
        let size = UserDefaults.standard.string(forKey: "testSize")?.split(separator: "x").compactMap { Double($0) } ?? [1280, 820]
        let metrics = WindowMetrics(width: size[0], height: size[1])
        let window = NSPanel(contentRect: NSRect(x: 40, y: 40, width: size[0], height: size[1]), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.ignoresMouseEvents = true
        window.isReleasedWhenClosed = false
        // "main": the whole app window, which measures itself, under a title bar like the app's.
        if page == "main" {
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView, .nonactivatingPanel]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.toolbar = NSToolbar()
            window.toolbarStyle = .unified
            window.contentView = NSHostingView(rootView: RootView()
                .environmentObject(SessionManager.shared).environmentObject(APIClient.shared).environmentObject(FlixorCore.shared)
                .frame(minWidth: 1024, minHeight: 768)
                .flixorAppearance().trackWindowMetrics().preferredColorScheme(.dark))
        } else {
        window.contentView = NSHostingView(rootView: PageHost(page: page, router: router, mainView: mainViewState)
            .environment(\.windowMetrics, metrics)
            .environmentObject(SessionManager.shared).environmentObject(APIClient.shared).environmentObject(FlixorCore.shared)
            .environmentObject(router).environmentObject(mainViewState)
            .flixorAppearance().preferredColorScheme(.dark))
        }
        window.orderBack(nil)
        self.window = window
        say("opened window=\(window.windowNumber)")
        for command in (UserDefaults.standard.string(forKey: "testScript") ?? "wait:8,snap:page").split(separator: ",") {
            let parts = command.split(separator: ":", maxSplits: 1).map(String.init)
            let value = parts.count > 1 ? parts[1] : ""
            switch parts[0] {
            case "wait": try? await Task.sleep(nanoseconds: UInt64((Double(value) ?? 1) * 1_000_000_000))
            case "scroll":
                let scrolls = Self.views(in: window.contentView).compactMap { $0 as? NSScrollView }
                guard let view = scrolls.max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height }) else { say("no scroll view"); continue }
                view.contentView.scroll(to: NSPoint(x: 0, y: Double(value) ?? 0))
                view.reflectScrolledClipView(view.contentView)
            case "click":
                let xy = value.split(separator: "/").compactMap { Double($0) }
                guard xy.count == 2 else { continue }
                let point = NSPoint(x: xy[0], y: window.frame.height - xy[1])
                for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                    if let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1) { window.sendEvent(event) }
                    try? await Task.sleep(nanoseconds: 60_000_000)
                }
                say("click \(value) home=\(router.homePath.count) new=\(router.newPopularPath.count)")
            case "snap": snap(value)
            case "size":
                let to = value.split(separator: "x").compactMap { Double($0) }
                if to.count == 2 { window.setContentSize(NSSize(width: to[0], height: to[1])) }
            case "menu":
                // The next click opens a menu: this item is chosen and the menu closed at once.
                let title = value
                var token: NSObjectProtocol?
                token = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { [weak self] note in
                    guard let menu = note.object as? NSMenu else { return }
                    if let token { NotificationCenter.default.removeObserver(token) }
                    RunLoop.main.perform(inModes: [.eventTracking, .common]) {
                        MainActor.assumeIsolated {
                            self?.say("menu \(menu.items.map { ($0.state == .on ? "*" : "") + $0.title })")
                            if let index = menu.items.firstIndex(where: { $0.title == title }) { menu.performActionForItem(at: index) }
                            menu.cancelTrackingWithoutAnimation()
                        }
                    }
                }
            case "libraries":
                struct Library: Decodable { let key: String; let title: String }
                for library in (try? await APIClient.shared.get("/api/plex/libraries") as [Library]) ?? [] { say("library \(library.key) \(library.title)") }
            case "widths":
                // Scroll views whose page is wider than they are.
                for view in Self.views(in: window.contentView).compactMap({ $0 as? NSScrollView }) {
                    say("scroll \(Int(view.frame.width))x\(Int(view.frame.height)) at \(Int(view.convert(NSPoint.zero, to: nil).x)) page \(Int(view.documentView?.frame.width ?? 0))x\(Int(view.documentView?.frame.height ?? 0))")
                }
            default: say("unknown \(command)")
            }
        }
        exit(0)
    }

    private func destination(for target: String) async -> PlayerDestination? {
        if target.hasPrefix("plex:") {
            struct Meta: Decodable { let title: String?; let type: String?; let grandparentTitle: String?; let grandparentRatingKey: String?; let parentIndex: Int?; let index: Int? }
            let key = String(target.dropFirst(5))
            guard let m: Meta = try? await APIClient.shared.get("/api/plex/metadata/\(key)") else { return nil }
            return .plex(MediaItem(
                id: target, title: m.title ?? key, type: m.type ?? "movie", thumb: nil, art: nil, year: nil, rating: nil, duration: nil,
                viewOffset: nil, summary: nil, grandparentTitle: m.grandparentTitle, grandparentThumb: nil, grandparentArt: nil,
                grandparentRatingKey: m.grandparentRatingKey, parentIndex: m.parentIndex, index: m.index, parentRatingKey: nil,
                parentTitle: nil, leafCount: nil, viewedLeafCount: nil))
        }
        let header = UserDefaults.standard.string(forKey: "testHeader")?.split(separator: "=", maxSplits: 1).map(String.init)
        let subtitle = UserDefaults.standard.string(forKey: "testSubtitle")
        let uri = target.hasPrefix("http") ? target : URL(fileURLWithPath: target).absoluteString
        return .stream(StreamPlaybackItem(
            id: Self.itemId, provider: .stremio, uri: uri, headers: header.map { [HTTPHeaderField(name: $0[0], value: $0[1])] } ?? [],
            title: "Test", showTitle: nil, mediaType: .movie, contentKey: "movie:test-\(abs(target.hashValue))", imdbId: nil, tmdbId: nil,
            seasonNumber: nil, episodeNumber: nil, episodeTitle: nil, backdropURL: nil, posterURL: nil, streamLabel: "Test",
            addonId: nil, addonName: nil, availableStreams: [],
            externalSubtitles: subtitle.map { [StremioSubtitleCandidate(id: "test-sub", url: $0, lang: "eng", format: nil, addonId: "test", addonName: "Test")] } ?? [],
            resumePositionMs: UserDefaults.standard.string(forKey: "testResume").flatMap(Int.init)))
    }

    private func perform(_ name: String, _ value: String) async {
        guard let vm = Self.viewModel else { say("no player yet"); try? await Task.sleep(nanoseconds: 500_000_000); return }
        let number = Double(value) ?? 0
        switch name {
        case "wait": try? await Task.sleep(nanoseconds: UInt64(number * 1e9)); return
        case "playing":
            for _ in 0..<Int(number * 20) where !(vm.isPlaying && !vm.isLoading && vm.currentTime > 0.1) && vm.error == nil { try? await Task.sleep(nanoseconds: 50_000_000) }
        case "state", "say": break
        case "seek": vm.seek(to: number)
        case "skip": vm.skip(seconds: number)
        case "toggle": vm.togglePlayPause()
        case "speed": vm.setPlaybackSpeed(Float(number))
        case "boost": number > 0 ? vm.beginSpeedBoost() : vm.endSpeedBoost()
        case "vol": vm.setVolume(Float(number / 100))
        case "mute": vm.toggleMute()
        case "audio": vm.setAudioTrack(Int(number), remember: false)
        case "sub": number > 0 ? vm.setSubtitleTrack(Int(number), remember: false) : { vm.playbackEngine?.disableSubtitles(); vm.removePlexSubtitle(); vm.readTracks() }()
        case "addsub":
            let option = StremioSubtitleCandidate(id: "test-sub", url: value, lang: "eng", format: nil, addonId: "test", addonName: "Test")
            do { try await vm.attachExternalSubtitle(option, remember: false) } catch { say("addsub failed \(error)") }
        case "set":
            // Changes a setting for this run only: arguments outrank what is saved.
            let pair = value.split(separator: "=").map(String.init)
            var arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
            arguments[pair[0]] = ["YES": true, "NO": false][pair[1]] ?? pair[1]
            UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
            NotificationCenter.default.post(name: .playbackEngineSettingsDidChange, object: nil)
        case "subdelay": vm.setSubtitleDelay(number)
        case "audiodelay": vm.setAudioDelay(number)
        case "sdh": vm.playbackEngine?.setSubtitleFilterSDH(number > 0)
        case "sync": if let cue = vm.nearbySubtitleCues().last { vm.syncSubtitle(to: cue); say("synced to \(cue.text) at \(cue.start)") }
        case "aspect": vm.playbackEngine?.applyAspect(PlayerAspectMode(rawValue: value) ?? .fit, zoomFactor: 1.5)
        case "quality": if let q = PlaybackQuality.allCases.first(where: { $0.rawValue == value }) { vm.changeQuality(q) } else { say("qualities \(vm.availableQualities.map(\.rawValue))") }
        case "chapter": number < 0 ? vm.previousChapter() : (number == 99 ? vm.nextChapter() : vm.seekToChapter(Int(number)))
        case "tocue":
            // Half a second into the next subtitle the engine has read.
            let summary = (vm.playbackEngine as? AetherPlaybackEngine)?.debugSummary ?? ""
            guard let next = summary.range(of: #"next=[0-9.]+"#, options: .regularExpression).flatMap({ Double(summary[$0].dropFirst(5)) }) else { say("no next cue"); return }
            vm.seek(to: next + 0.5)
        case "drops":
            vm.playbackEngine?.fetchPerformanceStats { [weak self] s in
                self?.say("drops \(s.frameDropCount.map(String.init) ?? "-") fps \(s.estimatedVfFps ?? 0) buffer \(s.demuxerCacheDuration ?? 0)")
            }
            return
        case "faildirect":
            // As if the original file kept failing to open.
            vm.directPlayRetryCount = 9
            vm.handlePlaybackFailure(early: true)
        case "engine": say("engine \((vm.playbackEngine as? AetherPlaybackEngine)?.debugSummary ?? "mpv")"); return
        case "stats":
            if !vm.showPerformanceOverlay { vm.togglePerformanceOverlay() }
            try? await Task.sleep(nanoseconds: 1_300_000_000)
            say("stats \(vm.performanceStats.map { "\($0)" } ?? "none")"); return
        case "tracks":
            say("audio \(vm.availableAudioTracks.map { "\($0.id):\($0.displayName)\($0.selected ? "*" : "")" }) subs \(vm.availableSubtitleTracks.map { "\($0.id):\($0.displayName)\($0.selected ? "*" : "")" }) chapters \(vm.chapters.map { "\($0.displayName)@\($0.time)" })"); return
        case "cues":
            say("cues source=\(vm.subtitleCueSource) all=\(vm.subtitleCues.count) seen=\(vm.observedSubtitleCues.map(\.text)) active=\(vm.activeSubtitleCue?.text ?? "-")"); return
        case "snap": snap(value); return
        case "info":
            await withCheckedContinuation { done in vm.refreshNowPlaying { done.resume() } }
            say("info \(vm.statsModel.nowPlaying.lines.map { "\($0.kind.rawValue)=\($0.value)" }) delivery=\(vm.plexDelivery?.summary ?? "-") notice=\(vm.notice ?? "-")"); return
        case "dv":
            guard let engine = vm.playbackEngine else { return }
            if let choice = DolbyVisionChoice(rawValue: value) { vm.chooseDolbyVision(choice) }
            say("dv options \(engine.dolbyVisionOptions.map { "\($0.choice.rawValue):\($0.title)" }) now \(engine.dolbyVisionChoice.rawValue)"); return
        case "mpv": say("offers MPV \(vm.offersMPV)"); vm.playWithMPV()
        case "convert": vm.streamFromPlex()
        case "retry": vm.retry()
        case "next": vm.playNext()
        case "previous": vm.playPrevious()
        case "episodes": say("previous=\(vm.previousEpisode.map { "S\($0.parentIndex ?? 0)E\($0.index ?? 0)" } ?? "-") next=\(vm.nextEpisode.map { "S\($0.parentIndex ?? 0)E\($0.index ?? 0)" } ?? "-") season=\(vm.seasonEpisodes.count) title=\(vm.item.title)"); return
        case "stop": vm.stopPlayback()
        case "move": await move()
        case "thumb":
            // A seek-bar picture, as the hover asks for it.
            let started = Date()
            let image: NSImage? = await withCheckedContinuation { done in
                guard let generator = vm.thumbnailGenerator else { done.resume(returning: nil); return }
                generator.generateThumbnail(at: number) { done.resume(returning: $0) }
            }
            say(String(format: "thumb \(value) %.0f ms size=\(image?.size ?? .zero)", Date().timeIntervalSince(started) * 1000))
            if let folder = UserDefaults.standard.string(forKey: "testShots"), let data = image?.tiffRepresentation {
                try? data.write(to: URL(fileURLWithPath: "\(folder)/thumb-\(UserDefaults.standard.playerBackend.rawValue)-\(value).tiff"))
            }
            return
        case "xrayread":
            // X-Ray's reader alone, from here on for up to 40 seconds of work: how far, how many.
            guard let engine = vm.playbackEngine as? AetherPlaybackEngine, let options = engine.currentLoadOptions else { say("no engine"); return }
            let summary: String = await withCheckedContinuation { done in
                Thread.detachNewThread {
                    let source = AetherXRaySource(engine: engine, untimed: true)
                    let started = Date()
                    source.seek(to: number)
                    let isOpen = source.load(options)
                    var count = 0, first = -1.0, last = -1.0, idle = 0, end = "time", opened = Date().timeIntervalSince(started)
                    source.setPaused(false)
                    read: while isOpen, Date().timeIntervalSince(started) < 40 {
                        switch source.pump(timeout: 0.1, wants: { _ in true }) {
                        case .frame(let frame): count += 1; if first < 0 { first = frame.time }; last = frame.time
                        case .ended: end = "end"; break read
                        case .idle:
                            idle += 1
                            if source.loadedURL == nil, idle > 3 || !source.load(options) { end = "lost"; break read }
                        case .skipped: break
                        }
                    }
                    if !isOpen { opened = -1 }
                    source.shutdown()
                    done.resume(returning: String(format: "open=%.2fs pictures=%d from=%.1f to=%.1f stopped=%@ idle=%d in %.1fs", opened, count, first, last, end, idle, Date().timeIntervalSince(started)))
                }
            }
            say("xrayread \(summary)"); return
        case "xray":
            let xray = vm.xray
            let names = xray?.scenePeople.map(\.name).joined(separator: ", ") ?? ""
            let covered = xray?.coverage.reduce(0) { $0 + $1[1] - $1[0] } ?? 0
            say("xray \(xray.map { "\($0.state)" } ?? "off") cast=\(xray?.cast.count ?? 0) covered=\(Int(covered))s scenes=\(xray?.scenes.count ?? 0) seen=\(xray?.seenCast.count ?? 0) now=[\(names)]")
        case "pip": await openPiP()
        case "press": press(value)
        case "quit": await quit()
        default: say("unknown command \(name)")
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        say(String(format: "%@ t=%.2f/%.2f playing=%@ loading=%@\(vm.isBuffering ? " BUFFERING" : "") speed=%.2f vol=%.2f audio=%@ sub=%@ transcoding=%@ hls=%@ error=%@",
                   value.isEmpty ? name : "\(name):\(value)", vm.playbackEngine?.currentTimePosition ?? -1, vm.duration, "\(vm.isPlaying)", "\(vm.isLoading)",
                   vm.playbackSpeed, vm.volume, "\(vm.currentAudioTrackId ?? 0)", "\(vm.currentSubtitleTrackId ?? 0)", "\(vm.isTranscoding)", "\(vm.currentURLIsHLS)", vm.error ?? "-"))
    }

    private func openPiP() async {
        NotificationCenter.default.post(name: .togglePictureInPicture, object: nil)
        try? await Task.sleep(nanoseconds: 600_000_000)
        let pip = pipWindow
        pip?.ignoresMouseEvents = true
        say("pip window=\(pip?.windowNumber ?? 0) frame=\(pip?.frame ?? .zero) video=\(Self.videoView(in: pip?.contentView)?.frame ?? .zero)")
    }

    /// A button of the Picture in Picture window, by its accessibility name.
    private func press(_ value: String) {
        guard let button = Self.views(in: pipWindow?.contentView).first(where: { $0.accessibilityLabel() == value }) else { say("no button \(value)"); return }
        _ = button.accessibilityPerformPress()
    }

    private var pipWindow: NSWindow? { NSApp.windows.first { $0.isVisible && $0.level == .floating && $0 !== window } }

    private static func views(in view: NSView?) -> [NSView] { view.map { [$0] + $0.subviews.flatMap { views(in: $0) } } ?? [] }
    private static func videoView(in view: NSView?) -> PlayerVideoHostView? { views(in: view).lazy.compactMap { $0 as? PlayerVideoHostView }.first }

    /// Moves the video to another window and back, as the Picture in Picture window does.
    private func move() async {
        guard let video = Self.videoView(in: window?.contentView), let home = video.superview, let screen = NSScreen.main?.visibleFrame else { say("move: no video view"); return }
        let other = NSPanel(contentRect: NSRect(x: screen.maxX - 332, y: screen.minY + 300, width: 320, height: 180), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        other.isReleasedWhenClosed = false
        other.orderFrontRegardless()
        for host in [other.contentView!, home] {
            let before = Self.viewModel?.playbackEngine?.currentTimePosition ?? 0
            video.isPiPTransitioning = true
            video.removeFromSuperview(); video.frame = host.bounds; host.addSubview(video)
            video.adoptWindow(scale: host.window?.backingScaleFactor ?? 2)
            video.isPiPTransitioning = false
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            say(String(format: "moved, advanced %.2f", (Self.viewModel?.playbackEngine?.currentTimePosition ?? 0) - before))
        }
        other.orderOut(nil)
    }

    /// Draws the window's controls and text (not the video) into the -testShots folder, also while the screen is locked.
    private func snap(_ name: String) {
        guard let folder = UserDefaults.standard.string(forKey: "testShots"), let view = (window?.attachedSheet ?? window)?.contentView,
              let picture = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: picture)
        try? picture.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
        say("snap \(name) \(Int(view.bounds.width))x\(Int(view.bounds.height))")
    }

    private func quit() async {
        Self.viewModel?.stopPlayback()
        window?.contentView = nil
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        say("closed, view model released=\(Self.viewModel == nil)")
        exit(0)
    }
}

/// One page as the app shows it, for PlayerTestHarness.showPage.
private struct PageHost: View {
    let page: String
    @ObservedObject var router: NavigationRouter
    let mainView: MainViewState
    @StateObject private var watchlist = WatchlistController()

    var body: some View {
        content
            .background(Color.black)
            .environmentObject(watchlist)
            .environment(\.cardWatchlistController, watchlist)
            .environment(\.cardNavigationContext, CardNavigationContext(router: router, mainViewState: mainView))
    }

    @ViewBuilder private var content: some View {
        switch page {
        case "home": NavigationStack(path: $router.homePath) { HomeView().navigationDestinations() }
        case "new": NavigationStack(path: $router.newPopularPath) { NewPopularView().navigationDestinations() }
        case "appearance": settings { AppearanceSettingsView() }
        case "library": settings { LibraryScreenSettingsView() }
        case "rows": settings { HomeScreenAppearanceView() }
        case "detailsettings": settings { DetailsScreenSettingsView() }
        default:
            let id = String(page.dropFirst("details:".count))
            let isShow = id.hasPrefix("show=")
            NavigationStack(path: $router.homePath) {
                DetailsView(item: MediaItem(
                    id: isShow ? String(id.dropFirst(5)) : id, title: "", type: isShow ? "show" : "movie", thumb: nil, art: nil, year: nil, rating: nil, duration: nil,
                    viewOffset: nil, summary: nil, grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil, grandparentRatingKey: nil,
                    parentIndex: nil, index: nil, parentRatingKey: nil, parentTitle: nil, leafCount: nil, viewedLeafCount: nil))
                    .navigationDestinations()
            }
        }
    }

    private func settings<Content: View>(@ViewBuilder _ view: () -> Content) -> some View {
        ScrollView { view().padding() }
    }
}
#endif
