//
//  ContentSettingsFocusTests.swift
//  FlixorTVUITests
//
//  Settings that change what the screens show: Suggestions Before You Type,
//  Dictation, Hide Unreleased Titles and Prefer TMDB Metadata. Each is passed
//  as a launch argument, so nothing is stored on the simulator.
//

import XCTest

final class ContentSettingsFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared
    private let alpha = "http://127.0.0.1:8811"

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    // MARK: Search

    func testSuggestionsBeforeTyping() {
        launch(["-stageDemo"])
        openSearch()
        waitFor("suggestions", timeout: 40) {
            self.press(.down)
            return self.place.hasPrefix("search.row.0")
        }

        launch(["-stageDemo", "-tvos.showSearchDiscoverContent", "<false/>"])
        openSearch()
        Thread.sleep(forTimeInterval: 8)
        press(.down, 2)
        XCTAssertEqual(place, "search.keys.0", "Nothing under the keys before typing")
        // Typing still finds titles.
        press(.select)
        waitFor("results", timeout: 30) {
            self.press(.down)
            return self.place.hasPrefix("search.row.0")
        }
    }

    /// The switch works on the open app: Search loses its suggestions and gets them back.
    func testSuggestionsSwitchTakesEffectAtOnce() {
        launch(["-stageDemo"])
        flipSuggestions(to: "Off")
        defer { app.terminate() }
        openSearch(from: "bar.settings")
        Thread.sleep(forTimeInterval: 5)
        press(.down, 2)
        XCTAssertEqual(place, "search.keys.0", "Nothing under the keys before typing")
        press(.menu)
        flipSuggestions(to: "On")
        openSearch(from: "bar.settings")
        waitFor("suggestions", timeout: 40) {
            self.press(.down)
            return self.place.hasPrefix("search.row.0")
        }
    }

    func testDictationIsOfferedOnlyWhenOn() {
        launch(["-stageDemo"])
        openSearch()
        press(.up)
        XCTAssertEqual(place, "search.field.0")
        XCTAssertTrue(spoken.contains("hold the mic to dictate"), spoken)

        launch(["-stageDemo", "-tvos.voiceInputEnabled", "<false/>"])
        openSearch()
        press(.up)
        XCTAssertEqual(place, "search.field.0")
        XCTAssertTrue(spoken.hasSuffix("select to type"), spoken)
    }

    // MARK: Unreleased titles

    func testHideUnreleasedTitles() {
        launch(["-stageDemo"])
        XCTAssertTrue(newAndPopularRows().contains("Coming Soon"), "Without the setting, titles still to come have their row")

        launch(["-stageDemo", "-tvos.hideUnreleasedContent", "<true/>"])
        let rows = newAndPopularRows()
        XCTAssertTrue(rows.contains("Trending Movies"), "\(rows)")
        XCTAssertFalse(rows.contains("Coming Soon"), "\(rows)")
        XCTAssertFalse(rows.contains("Worth the Wait"), "\(rows)")
    }

    // MARK: Metadata

    /// A film of the library that TMDB knows by another name and summary (603, The Matrix).
    func testPreferTMDBMetadata() throws {
        try XCTSkipUnless(post("\(alpha)/_guids", #"{"102": ["tmdb://603"]}"#) != nil, "Start apps/tvos/scripts/plex-standin.py serve first")
        defer { post("\(alpha)/_reset") }
        let film = ["-stagePlexStandins", "8811,8812", "-topShelfOpen", "flixor://details?id=plex:102&type=movie"]

        launch(film)
        XCTAssertTrue(aboutText().contains("a stand-in title for testing"), "Plex's own summary: \(spoken)")

        launch(film + ["-tvos.preferExternalMetadata", "<true/>"])
        let text = aboutText()
        XCTAssertFalse(text.contains("a stand-in title for testing"), "TMDB's summary: \(text)")
        XCTAssertTrue(text.contains("computer hacker"), text)
    }

    // MARK: Helpers

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }
    private var spoken: String { value.range(of: " say=").map { String(value[$0.upperBound...]) } ?? "" }

    private func launch(_ arguments: [String]) {
        if app.state != .notRunning { app.terminate() }
        app.launchArguments = ["-stageSpeak"] + arguments
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("Home to load", timeout: 40) { self.value.contains("rows=") && !self.value.contains("rows=0 ") }
    }

    /// Opens Settings, sets Suggestions Before You Type and closes Settings again.
    private func flipSuggestions(to wanted: String) {
        if !place.hasPrefix("bar.") { press(.up) }
        for _ in 0..<10 where place != "bar.settings" { press(.right) }
        press(.select)
        waitFor("Settings", timeout: 8) { self.place.hasPrefix("settings.sidebar") }
        for _ in 0..<20 where place != "settings.sidebar.content" { press(.down) }
        XCTAssertEqual(place, "settings.sidebar.content")
        press(.right)
        for _ in 0..<12 where !spoken.hasPrefix("Suggestions Before You Type") { press(.down) }
        XCTAssertTrue(spoken.hasPrefix("Suggestions Before You Type"), value)
        press(.select)
        XCTAssertTrue(spoken.lowercased().contains(wanted.lowercased()), "Expected \(wanted): \(spoken)")
        press(.menu, 2)
        waitFor("Settings to close", timeout: 5) { self.place == "bar.settings" }
    }

    private func openSearch(from start: String = "bar.home") {
        if !place.hasPrefix("bar.") { press(.up) }
        for _ in 0..<10 where place != "bar.search" { press(.left) }
        waitFor("the Search tab to show", timeout: 5) { self.value.contains("tab=search") }
        press(.down)
        XCTAssertEqual(place, "search.keys.0")
    }

    /// The names of the rows of New & Popular, once they are all in.
    private func newAndPopularRows() -> [String] {
        press(.up)
        for _ in 0..<8 where place != "bar.newPopular" { press(.right) }
        waitFor("New & Popular to show", timeout: 5) { self.value.contains("tab=newPopular") }
        waitFor("its rows to load", timeout: 40) {
            self.press(.down)
            return self.place.hasPrefix("newpopular.row.")
        }
        // The charts look every title up: later rows arrive after the first.
        Thread.sleep(forTimeInterval: 12)
        var names: [String] = []
        var last = ""
        for _ in 0..<20 {
            let parts = spoken.components(separatedBy: ", ")
            names += parts
            if place == last { break }
            last = place
            press(.down)
        }
        return names
    }

    /// The tagline and summary in Details' About.
    private func aboutText() -> String {
        waitFor("Details", timeout: 40) { self.place.hasPrefix("details.") }
        waitFor("About", timeout: 30) {
            for _ in 0..<12 {
                if self.place.hasPrefix("details.about") { return true }
                self.press(.down)
            }
            for _ in 0..<12 { self.press(.up) }
            return false
        }
        return spoken
    }

    private func press(_ button: XCUIRemote.Button, _ count: Int = 1) {
        for _ in 0..<count {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.35)
        }
    }

    private func waitFor(_ what: String, timeout: TimeInterval, _ condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("Timed out waiting for \(what). Surface value: \(value)")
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
}
