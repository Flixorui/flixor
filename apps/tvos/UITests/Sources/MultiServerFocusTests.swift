//
//  MultiServerFocusTests.swift
//  FlixorTVUITests
//
//  Several Plex servers at once, on the two stand-in servers of
//  `apps/tvos/scripts/plex-standin.py serve` (ports 8811 and 8812; skipped
//  when they are not running). The app is launched with
//  `-stagePlexStandins 8811,8812`, which replaces the account's servers for
//  that launch only.
//
//  The stand-ins hold, on purpose, the same rating keys for different titles:
//    Alpha (home, the viewer's own): "Shared Feature" 1080p, "Alpha Only",
//      "Shared Show" S1E1-E2, collections "Favorites" and "Alpha Picks".
//    Beta (shared): "Shared Feature" 4K HDR, "Beta Only", "Shared Show"
//      S1E2-E3, collection "Favorites".
//  Beta can be made slow (`/_control {"delay": n}`), which is how fill-in is
//  tested.
//

import XCTest

final class MultiServerFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared
    private let alpha = "http://127.0.0.1:8811"
    private let beta = "http://127.0.0.1:8812"

    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(get("\(alpha)/identity") != nil && get("\(beta)/identity") != nil,
                          "Start apps/tvos/scripts/plex-standin.py serve first")
        post("\(alpha)/_reset")
        post("\(beta)/_reset")
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    override func tearDown() {
        post("\(alpha)/_reset")
        post("\(beta)/_reset")
    }

    // MARK: Home

    /// The same film on both servers is one card; rows hold both servers' titles; a collection of
    /// the same name on both is one row.
    func testHomeMergesBothServers() {
        launch()
        for _ in 0..<3 where !place.hasPrefix("home.row") { press(.down) }
        XCTAssertEqual(place, "home.row.0.0")
        XCTAssertTrue(spoken.contains("Continue Watching"), spoken)
        // Beta's copy was watched last (60 s of 150 s): its position shows.
        XCTAssertTrue(spoken.hasPrefix("Shared Feature"), spoken)
        XCTAssertTrue(spoken.contains("1 minute left"), spoken)

        let movies = row(named: "Movies")
        XCTAssertEqual(Set(titles(in: movies, count: 3)), ["Shared Feature", "Alpha Only", "Beta Only"])
        XCTAssertTrue(spoken.contains("3 of 3"), "Shared Feature must be one card, not two: \(spoken)")

        let favorites = row(named: "Favorites")
        XCTAssertEqual(Set(titles(in: favorites, count: 3)), ["Shared Feature", "Alpha Only", "Beta Only"])
        _ = row(named: "Alpha Picks")
        XCTAssertTrue(spoken.contains("1 of 1"), spoken)
    }

    /// With Beta answering after 6 s, Home is usable at once with Alpha's titles; Beta's titles
    /// arrive later and focus stays on the card it was on.
    func testASlowServerFillsInWithoutMovingFocus() {
        post("\(beta)/_control", #"{"delay": 6}"#)
        let started = Date()
        launch()
        XCTAssertLessThan(Date().timeIntervalSince(started), 12, "Home waited for the slow server")
        _ = row(named: "Movies")
        // Alpha's two films, newest first: Alpha Only, Shared Feature.
        XCTAssertTrue(spoken.contains("of 2"), "Only Alpha's films should be here yet: \(spoken)")
        press(.right)
        XCTAssertTrue(spoken.hasPrefix("Shared Feature"), spoken)
        waitFor("Beta's films to arrive", timeout: 25) { self.spoken.contains("of 3") }
        XCTAssertTrue(spoken.hasPrefix("Shared Feature"), "Focus left its card when the row grew: \(spoken)")
    }

    // MARK: Settings

    /// Settings > Plex lists both servers with a switch and their state; the slow one reads "Slow".
    func testSettingsListsServersAndTheSlowOne() {
        post("\(beta)/_control", #"{"delay": 3}"#)
        launch()
        // Home has asked both servers by now; Beta missed the soft deadline.
        openSettingsPane("plex")
        let alphaRow = settingsRow(startingWith: "Stand-in Alpha")
        XCTAssertTrue(alphaRow.contains("Your server"), alphaRow)
        XCTAssertTrue(alphaRow.contains("Local network"), alphaRow)
        XCTAssertTrue(alphaRow.contains("on, switch"), alphaRow)
        let betaRow = settingsRow(startingWith: "Stand-in Beta")
        XCTAssertTrue(betaRow.contains("Shared with you"), betaRow)
        XCTAssertTrue(betaRow.contains("Slow"), betaRow)

        // Off and on again.
        press(.select)
        waitFor("Beta to switch off", timeout: 5) { self.spoken.contains("off, switch") && self.spoken.contains("Off") }
        press(.select)
        waitFor("Beta to switch on", timeout: 10) { self.spoken.contains("on, switch") }

        _ = settingsRow(startingWith: "Preferred Copy")
        XCTAssertTrue(spoken.contains("Best Quality"), spoken)
        _ = settingsRow(startingWith: "Server Order")
        press(.select)
        waitFor("the server list", timeout: 5) { self.place == "servers.row.0.move" }
        XCTAssertTrue(spoken.hasPrefix("Stand-in Alpha"), spoken)
        press(.menu)
        _ = settingsRow(startingWith: "Sync Watch State Across Servers")
    }

    /// A server switched off leaves Home.
    func testAServerSwitchedOffLeavesHome() {
        launch()
        openSettingsPane("plex")
        _ = settingsRow(startingWith: "Stand-in Beta")
        press(.select)
        waitFor("Beta to switch off", timeout: 5) { self.spoken.contains("off, switch") }
        addTeardownBlock { [self] in
            // Back on, so the next launch has both.
            if spoken.hasPrefix("Stand-in Beta"), spoken.contains("off, switch") { press(.select) }
        }
        press(.menu, 2)
        walk(.left, toPrefix: "bar.home")
        waitFor("Home", timeout: 8) { self.value.contains("tab=home") }
        press(.down)
        waitFor("Home's rows", timeout: 10) { self.place.hasPrefix("home.") }
        if place.hasPrefix("home.hero") { press(.down) }
        let movies = row(named: "Movies")
        XCTAssertTrue(spoken.contains("of 2"), "Beta's films should be gone: \(spoken)")
        XCTAssertEqual(Set(titles(in: movies, count: 2)), ["Shared Feature", "Alpha Only"])
        // Switch it back on.
        press(.up, 12)
        openSettingsPane("plex")
        _ = settingsRow(startingWith: "Stand-in Beta")
        press(.select)
        waitFor("Beta to switch on", timeout: 10) { self.spoken.contains("on, switch") }
    }

    // MARK: Library

    /// Each server's libraries are listed with the server's name and browse on their own.
    func testLibraryListsEveryServersLibraries() {
        launch()
        press(.up)
        walk(.right, toPrefix: "bar.library")
        waitFor("the Library tab", timeout: 8) { self.value.contains("tab=library") }
        press(.down)
        waitFor("the library chooser", timeout: 10) { self.place == "library.header.0" }
        XCTAssertTrue(spoken.hasPrefix("Movies · Stand-in Alpha"), spoken)
        press(.right, 2)
        XCTAssertTrue(spoken.hasPrefix("Movies · Stand-in Beta"), spoken)
        press(.select)
        waitFor("Beta's films", timeout: 10) { self.spoken.contains("2 titles") }
        // Its grid holds Beta's own two films (both servers number them 101 and 102).
        press(.down)
        for _ in 0..<3 where !place.hasPrefix("library.line") { press(.down) }
        XCTAssertTrue(place.hasPrefix("library.line"), value)
        let first = spokenTitle
        press(.right)
        XCTAssertEqual(Set([first, spokenTitle]), ["Shared Feature", "Beta Only"])
    }

    // MARK: Search

    /// A title on both servers is one result; a title only on the slow server arrives after it.
    func testSearchMergesAndFillsIn() {
        post("\(beta)/_control", #"{"delay": 8}"#)
        launch()
        press(.up)
        walk(.left, toPrefix: "bar.search")
        waitFor("the Search tab", timeout: 5) { self.value.contains("tab=search") }
        press(.down)
        XCTAssertEqual(place, "search.keys.0")
        press(.select)  // "a": every stand-in title has one.
        waitFor("the results", timeout: 7) {
            self.press(.down)
            return self.place.hasPrefix("search.row.")
        }
        // Results from the web can arrive first; Plex's row then takes the first place, above them.
        waitFor("Alpha's results", timeout: 10) {
            if !self.place.hasPrefix("search.row.0.") { self.press(.up) }
            return self.place.hasPrefix("search.row.0.") && self.spoken.contains("Results from Your Plex")
        }
        XCTAssertTrue(spoken.contains("Results from Your Plex"), spoken)
        XCTAssertTrue(spoken.contains("of 3"), "Shared Feature, Alpha Only and Shared Show, without Beta yet: \(spoken)")
        let focused = spokenTitle
        waitFor("Beta's result", timeout: 25) { self.spoken.contains("of 4") }
        XCTAssertEqual(spokenTitle, focused, "Focus left its result when Beta answered")
        XCTAssertEqual(Set(titles(inSearchRowOf: 4)), ["Shared Feature", "Alpha Only", "Shared Show", "Beta Only"])
    }

    // MARK: Details

    /// A film on both servers offers both copies; Play starts the better one (Beta's 4K HDR).
    func testDetailsOffersBothCopiesBestFirst() {
        launch()
        openDetails(of: "Shared Feature", inRow: "Movies")
        walkToAction("Play From")
        XCTAssertTrue(spoken.hasPrefix("Play From, Stand-in Beta"), spoken)
        press(.select)
        waitFor("the list of copies", timeout: 5) { self.place == "sheet" }
        XCTAssertTrue(spoken.hasPrefix("Stand-in Beta, 4K, HDR"), spoken)
        XCTAssertTrue(spoken.contains("selected") && spoken.contains("1 of 2"), spoken)
        press(.down)
        XCTAssertTrue(spoken.hasPrefix("Stand-in Alpha, 1080p"), spoken)
        XCTAssertFalse(spoken.contains("selected"), spoken)
        press(.menu)
        waitFor("Details again", timeout: 5) { self.place.hasPrefix("details.actions") }
    }

    /// With Preferred Copy set to Server Order, the first server's copy plays although the other is better.
    func testServerOrderPrefersTheFirstServersCopy() {
        launch(["-flixor.plex.pool.copyPreference", "serverOrder"])
        openDetails(of: "Shared Feature", inRow: "Movies")
        walkToAction("Play From")
        XCTAssertTrue(spoken.hasPrefix("Play From, Stand-in Alpha"), spoken)
        press(.select)
        waitFor("the list of copies", timeout: 5) { self.place == "sheet" }
        XCTAssertTrue(spoken.hasPrefix("Stand-in Alpha, 1080p"), spoken)
        XCTAssertTrue(spoken.contains("selected") && spoken.contains("1 of 2"), spoken)
    }

    /// A film only one server has offers no choice.
    func testATitleOnOneServerHasNoCopyChoice() {
        launch()
        openDetails(of: "Alpha Only", inRow: "Movies")
        Thread.sleep(forTimeInterval: 3)
        for _ in 0..<8 {
            XCTAssertFalse(spoken.hasPrefix("Play From"), spoken)
            press(.right)
        }
    }

    /// A show on both servers lists each episode once: E1 is only on Alpha, E3 only on Beta, E2 on both.
    func testAShowListsEveryServersEpisodes() {
        launch()
        openDetails(of: "Shared Show", inRow: "TV Shows")
        waitFor("the episodes", timeout: 12) {
            if !self.place.hasPrefix("details.episodes") { self.press(.down) }
            return self.place.hasPrefix("details.episodes")
        }
        waitFor("both servers' episodes", timeout: 12) { self.spoken.contains("of 3") }
        XCTAssertTrue(spoken.hasPrefix("Episode 1, Pilot"), spoken)
        XCTAssertTrue(spoken.contains("watched"), "Alpha's watched state of E1 should show: \(spoken)")
        press(.right)
        XCTAssertTrue(spoken.hasPrefix("Episode 2, Second"), spoken)
        press(.right)
        XCTAssertTrue(spoken.hasPrefix("Episode 3, Third") && spoken.contains("3 of 3"), spoken)
    }

    // MARK: Playback

    /// One entry with two files (Plex's versions) on one server offers both, the better one first
    /// although it is the entry's second file.
    func testAFilmWithTwoFilesOffersBoth() {
        launch()
        openDetails(of: "Beta Only", inRow: "Movies")
        walkToAction("Play From")
        XCTAssertTrue(spoken.hasPrefix("Play From, Stand-in Beta"), spoken)
        press(.select)
        waitFor("the list of files", timeout: 5) { self.place == "sheet" }
        XCTAssertTrue(spoken.hasPrefix("Stand-in Beta, 1080p"), spoken)
        XCTAssertTrue(spoken.contains("selected") && spoken.contains("1 of 2"), spoken)
        press(.down)
        XCTAssertTrue(spoken.hasPrefix("Stand-in Beta, 720p"), spoken)
        XCTAssertFalse(spoken.contains("selected"), spoken)
        press(.menu)
        waitFor("Details again", timeout: 5) { self.place.hasPrefix("details.actions") }
    }

    /// Play starts the better file of an entry; the file picked in Play From plays instead, and
    /// Play keeps to it for the visit. On both engines that read the file themselves.
    func testThePickedFilePlaysOnEveryEngine() throws {
        try XCTSkipUnless(get("http://localhost:8801/streams/manifest.json") != nil, "Start apps/tvos/scripts/player-standin.py serve first")
        // Beta Only: part 101 is the 720p file, part 10101 the 1080p one.
        for backend in ["aether", "mpv"] {
            post("\(alpha)/_reset")
            post("\(beta)/_reset")
            launch(["-playerBackend", backend])
            openDetails(of: "Beta Only", inRow: "Movies")
            walkToAction("Play From")
            for _ in 0..<8 where !spoken.hasPrefix("Play") || spoken.hasPrefix("Play From") { press(.left) }
            post("\(beta)/_log/clear")
            press(.select)
            waitFor("playback of the better file on \(backend)", timeout: 60) { self.place.hasPrefix("player.") && self.value.contains("state=playing") }
            XCTAssertTrue(requests(beta).contains { $0.contains("/library/parts/10101/") }, "\(backend): the 1080p file was not asked for: \(requests(beta))")
            XCTAssertFalse(requests(beta).contains { $0.contains("/library/parts/101/") }, "\(backend): the first file played")
            XCTAssertTrue(requests(beta).contains { $0.contains("decision") && $0.contains("mediaIndex=1") }, "\(backend): the server was not asked about the second file: \(requests(beta))")
            // Back first hides the player's controls when they are showing.
            Thread.sleep(forTimeInterval: 4)
            waitFor("Details after playback on \(backend)", timeout: 25) {
                if self.place.hasPrefix("player.") { self.press(.menu) }
                return self.place.hasPrefix("details.actions")
            }

            walkToAction("Play From")
            press(.select)
            waitFor("the list of files", timeout: 5) { self.place == "sheet" }
            press(.down)
            XCTAssertTrue(spoken.hasPrefix("Stand-in Beta, 720p"), spoken)
            post("\(beta)/_log/clear")
            press(.select)
            waitFor("playback of the picked file on \(backend)", timeout: 60) { self.place.hasPrefix("player.") && self.value.contains("state=playing") }
            XCTAssertTrue(requests(beta).contains { $0.contains("/library/parts/101/") }, "\(backend): the 720p file was not asked for: \(requests(beta))")
            XCTAssertFalse(requests(beta).contains { $0.contains("/library/parts/10101/") }, "\(backend): the other file played")
            XCTAssertFalse(requests(alpha).contains { $0.contains("/library/parts/") }, "\(backend): a file came from Alpha")
            app.terminate()
        }
    }

    /// The copy picked in Play From plays from its own server, on every engine, and its progress
    /// goes to that server under that server's key.
    func testThePickedCopyPlaysFromItsServerOnEveryEngine() throws {
        try XCTSkipUnless(get("http://localhost:8801/streams/manifest.json") != nil, "Start apps/tvos/scripts/player-standin.py serve first")
        // AVKit plays a Plex title through the server's transcoder, which the stand-in does not have.
        for backend in ["aether", "mpv"] {
            post("\(alpha)/_reset")
            post("\(beta)/_reset")
            launch(["-playerBackend", backend])
            openDetails(of: "Shared Feature", inRow: "Movies")
            walkToAction("Play From")
            press(.select)
            waitFor("the list of copies", timeout: 5) { self.place == "sheet" }
            XCTAssertTrue(spoken.hasPrefix("Stand-in Beta"), spoken)
            post("\(alpha)/_log/clear")
            post("\(beta)/_log/clear")
            press(.select)
            waitFor("playback from Beta on \(backend)", timeout: 60) { self.place.hasPrefix("player.") && self.value.contains("state=playing") }
            XCTAssertTrue(value.contains("server=Stand-in_Beta"), "\(backend): \(value)")
            XCTAssertTrue(value.contains("engine=\(backend)"), "\(backend) did not play it: \(value)")
            // Beta's copy was left at 60 s; it resumes there and its file comes from Beta.
            waitFor("the resume point on \(backend)", timeout: 20) { self.playerTime >= 58 }
            XCTAssertTrue(requests(beta).contains { $0.contains("/library/parts/") }, "\(backend): Beta never served the file: \(requests(beta))")
            XCTAssertFalse(requests(alpha).contains { $0.contains("/library/parts/") }, "\(backend): the file came from Alpha")
            // Skip markers are asked of the copy's own server, by its own key.
            XCTAssertFalse(requests(alpha).contains { $0.contains("includeMarkers") }, "\(backend): Alpha was asked for Beta's markers: \(requests(alpha))")
            Thread.sleep(forTimeInterval: 6)
            press(.menu)
            waitFor("Details after playback on \(backend)", timeout: 15) { self.place.hasPrefix("details.") }
            waitFor("Beta to hear the position on \(backend)", timeout: 15) { self.offset(self.beta, "102") > 62_000 }
            // Alpha's copy (left at 30 s, the same length) is given the position reached on Beta.
            waitFor("Alpha to be given the position on \(backend)", timeout: 25) {
                self.offset(self.alpha, "101") > 62_000 && abs(self.offset(self.alpha, "101") - self.offset(self.beta, "102")) < 8_000
            }
            app.terminate()
        }
    }

    /// The server of the copy that was picked stops answering: the other server's copy plays, from
    /// where the title was left.
    func testACopyThatFailsFallsBackToTheOtherServer() throws {
        try XCTSkipUnless(get("http://localhost:8801/streams/manifest.json") != nil, "Start apps/tvos/scripts/player-standin.py serve first")
        launch(["-playerBackend", "mpv"])
        openDetails(of: "Shared Feature", inRow: "Movies")
        walkToAction("Play From")
        press(.select)
        waitFor("the list of copies", timeout: 5) { self.place == "sheet" }
        XCTAssertTrue(spoken.hasPrefix("Stand-in Beta"), spoken)
        post("\(beta)/_control", #"{"down": true}"#)
        press(.select)
        waitFor("playback from Alpha", timeout: 90) {
            self.place.hasPrefix("player.") && self.value.contains("state=playing") && self.value.contains("server=Stand-in_Alpha")
        }
        waitFor("the position Beta's copy was left at", timeout: 20) { self.playerTime >= 58 }
    }

    // MARK: Top Shelf

    /// A Top Shelf entry carries its server: key 101 is "Shared Feature" on Alpha and "Beta Only"
    /// on Beta, and the link to Beta's plays "Beta Only" from Beta: the better of its two files
    /// (part 10101), as Play on its page would.
    func testATopShelfLinkPlaysFromItsServer() throws {
        try XCTSkipUnless(get("http://localhost:8801/streams/manifest.json") != nil, "Start apps/tvos/scripts/player-standin.py serve first")
        post("\(alpha)/_log/clear")
        post("\(beta)/_log/clear")
        app.launchArguments = ["-stageSpeak", "-stagePlexStandins", "8811,8812", "-topShelfOpen", "flixor://play?id=plex:standin-beta:101&type=movie"]
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("playback from the link", timeout: 70) { self.place.hasPrefix("player.") && self.value.contains("state=playing") }
        XCTAssertTrue(value.contains("server=Stand-in_Beta"), value)
        XCTAssertTrue(requests(beta).contains { $0.contains("/library/parts/10101/") }, "Beta never served its better file: \(requests(beta))")
        XCTAssertFalse(requests(alpha).contains { $0.contains("/library/parts/") }, "The file came from Alpha")
    }

    // MARK: Watch state

    /// Mark Watched on a film both servers have marks it on both; Mark Unwatched clears both.
    func testMarkingWatchedReachesBothServers() {
        launch()
        openDetails(of: "Shared Feature", inRow: "Movies")
        walkToAction("Mark Watched")
        press(.select)
        waitFor("both servers to have it watched", timeout: 25) { self.count(self.alpha, "101") > 0 && self.count(self.beta, "102") > 0 }
        XCTAssertEqual(offset(alpha, "101"), 0)
        XCTAssertEqual(offset(beta, "102"), 0)
        waitFor("the button to say Watched", timeout: 8) { self.spoken.hasPrefix("Watched") }
        press(.select)
        waitFor("both servers to have it unwatched", timeout: 25) { self.count(self.alpha, "101") == 0 && self.count(self.beta, "102") == 0 }
    }

    /// A server that is away when a title is marked watched is told when it is back.
    func testAServerThatWasAwayIsToldLater() {
        post("\(beta)/_control", #"{"down": true}"#)
        launch()
        openDetails(of: "Shared Feature", inRow: "Movies")
        walkToAction("Mark Watched")
        press(.select)
        waitFor("Alpha to have it watched", timeout: 20) { self.count(self.alpha, "101") > 0 }
        XCTAssertEqual(count(beta, "102"), 0)
        Thread.sleep(forTimeInterval: 2)
        post("\(beta)/_control", #"{"down": false}"#)
        // Offline servers are tried again 15 s and 45 s after launch.
        waitFor("Beta to be told once it is back", timeout: 75) { self.count(self.beta, "102") > 0 }
    }

    // MARK: Helpers

    private func offset(_ server: String, _ key: String) -> Int { (state(server)[key]?["viewOffset"] as? Int) ?? 0 }
    private func count(_ server: String, _ key: String) -> Int { (state(server)[key]?["viewCount"] as? Int) ?? 0 }

    /// `t=<seconds>` of the player's readout.
    private var playerTime: Int {
        value.split(separator: " ").first { $0.hasPrefix("t=") }.flatMap { Int($0.dropFirst(2)) } ?? -1
    }

    /// The paths a stand-in was asked for since its log was cleared.
    private func requests(_ server: String) -> [String] {
        guard let data = get("\(server)/_log"),
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return [] }
        return list.compactMap { $0["path"] as? String }
    }

    /// Opens Details from a Home row.
    private func openDetails(of title: String, inRow name: String) {
        row(named: name)
        for _ in 0..<6 where spokenTitle != title { press(.right) }
        XCTAssertEqual(spokenTitle, title, value)
        press(.select)
        waitFor("Details of \(title)", timeout: 12) { self.place.hasPrefix("details.actions") }
    }

    /// Walks the Details action row to the button whose spoken name starts so (the copies of a
    /// title arrive a moment after the page).
    private func walkToAction(_ name: String) {
        waitFor("the \(name) button", timeout: 12) {
            for _ in 0..<8 where !self.spoken.hasPrefix(name) { self.press(.right) }
            if self.spoken.hasPrefix(name) { return true }
            for _ in 0..<8 { self.press(.left) }
            return false
        }
    }

    private func launch(_ extra: [String] = []) {
        app.launchArguments = ["-stageSpeak", "-stagePlexStandins", "8811,8812"] + extra
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("Home to load from the stand-ins", timeout: 40) { self.value.contains("rows=") && !self.value.contains("rows=0 ") }
        // The Plex rows come a moment after the first rows.
        waitFor("the stand-in titles", timeout: 30) {
            if self.place.hasPrefix("home.hero") { self.press(.down) }
            let found = self.spoken.contains("Continue Watching")
            return found
        }
        press(.up, 2)
    }

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }
    /// What VoiceOver would say for the focused thing (`-stageSpeak`).
    private var spoken: String { value.range(of: " say=").map { String(value[$0.upperBound...]) } ?? "" }
    private var spokenTitle: String { spoken.components(separatedBy: ", ").first ?? "" }

    /// Walks down Home to the row of that name; returns its row index.
    @discardableResult
    private func row(named name: String) -> Int {
        if !place.hasPrefix("home.row") { press(.down) }
        for _ in 0..<40 {
            if spoken.contains(", \(name), ") { break }
            press(.down)
        }
        XCTAssertTrue(spoken.contains(", \(name), "), "No Home row named \(name). \(value)")
        return Int(place.split(separator: ".").dropFirst(2).first ?? "") ?? -1
    }

    /// The titles of the focused Home row, walking right.
    private func titles(in row: Int, count: Int) -> [String] {
        var found = [spokenTitle]
        for _ in 1..<count {
            press(.right)
            found.append(spokenTitle)
        }
        return found
    }

    private func titles(inSearchRowOf count: Int) -> [String] {
        for _ in 0..<count { press(.left) }
        var found = [spokenTitle]
        for _ in 1..<count {
            press(.right)
            found.append(spokenTitle)
        }
        return found
    }

    private func openSettingsPane(_ pane: String) {
        press(.up, 2)
        walk(.right, toPrefix: "bar.settings")
        press(.select)
        waitFor("Settings", timeout: 8) { self.place.hasPrefix("settings.sidebar") }
        for _ in 0..<20 where place != "settings.sidebar.\(pane)" { press(.up) }
        for _ in 0..<20 where place != "settings.sidebar.\(pane)" { press(.down) }
        XCTAssertEqual(place, "settings.sidebar.\(pane)")
        press(.right)
        waitFor("the \(pane) pane", timeout: 5) { self.place.hasPrefix("settings.\(pane).") }
    }

    /// Walks the open pane to the row whose spoken text starts so; returns what is spoken there.
    private func settingsRow(startingWith title: String) -> String {
        for _ in 0..<20 where !spoken.hasPrefix(title) { press(.up) }
        for _ in 0..<20 where !spoken.hasPrefix(title) { press(.down) }
        XCTAssertTrue(spoken.hasPrefix(title), "No row \(title) in the pane. \(value)")
        return spoken
    }

    private func press(_ button: XCUIRemote.Button, _ count: Int = 1) {
        for _ in 0..<count {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.35)
        }
    }

    private func walk(_ button: XCUIRemote.Button, toPrefix target: String, limit: Int = 12) {
        for _ in 0..<limit where !place.hasPrefix(target) { press(button) }
        XCTAssertTrue(place.hasPrefix(target), "Expected \(target), at \(place)")
    }

    private func waitFor(_ what: String, timeout: TimeInterval, _ condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("Timed out waiting for \(what). Surface value: \(value)")
    }

    // MARK: The stand-ins' control paths

    private func get(_ address: String) -> Data? {
        guard let url = URL(string: address) else { return nil }
        return try? Data(contentsOf: url)
    }

    @discardableResult
    private func post(_ address: String, _ body: String = "{}") -> Data? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = Data(body.utf8)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let done = DispatchSemaphore(value: 0)
        var result: Data?
        URLSession.shared.dataTask(with: request) { data, _, _ in
            result = data
            done.signal()
        }.resume()
        _ = done.wait(timeout: .now() + 5)
        return result
    }

    /// A stand-in's watch state: rating key -> (viewOffset, viewCount).
    func state(_ server: String) -> [String: [String: Any]] {
        guard let data = get("\(server)/_state"),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: [String: Any]] else { return [:] }
        return object
    }
}
