//
//  StremioModeFocusTests.swift
//  FlixorTVUITests
//
//  Focus paths for Stremio: the first screen without Plex (the mode chooser),
//  Stremio-only mode (no Library tab, Settings > Plex offers Connect Plex),
//  and Settings > Stremio. Nothing here signs out, stores a mode or installs
//  an addon: `-stageNoPlex` starts as if never signed in without touching the
//  stored Plex session, and `-appMode <mode>` sets the mode for one launch.
//
//  Places: `welcome.plex`, `welcome.stremio`, `welcome.addon addons=N`;
//  `sources.platform.N`, `sources.detail[.link]`; `configure.<state>`.
//

import XCTest

final class StremioModeFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    func testWelcomeChoosesBetweenPlexAndStremio() throws {
        // Plex mode with no Plex session is the first screen, whatever mode is stored.
        launch(["-stageNoPlex", "-appMode", "plex"])
        waitFor("the first screen", timeout: 20) { !self.place.isEmpty }
        try XCTSkipUnless(place.hasPrefix("welcome."), "The first screen is not the chooser (\(value))")
        XCTAssertEqual(place, "welcome.plex", "Focus starts on Sign in with Plex")
        press(.down)
        XCTAssertEqual(place, "welcome.stremio")
        press(.down)
        XCTAssertEqual(place, "welcome.stremio", "Down at the last choice stays put")
        press(.up)
        XCTAssertEqual(place, "welcome.plex")
        press(.down)
        // Continue without Plex first offers adding a stream addon from a phone.
        press(.select)
        waitFor("the addon step", timeout: 5) { self.place == "welcome.addon" }
        // Back returns to the choice without choosing a mode.
        press(.menu)
        XCTAssertEqual(place, "welcome.stremio")
    }

    func testStremioOnlyHasNoLibraryTab() throws {
        launch(["-stageNoPlex", "-appMode", "stremio"])
        waitFor("the shell", timeout: 40) { self.value.contains("tab=") }
        press(.up)
        waitFor("the top bar", timeout: 5) { self.place.hasPrefix("bar.") }
        var seen: Set<String> = [place]
        for _ in 0..<6 { press(.left); seen.insert(place) }
        for _ in 0..<10 { press(.right); seen.insert(place) }
        XCTAssertFalse(seen.contains("bar.library"), "Library browses Plex libraries, so it is not in the bar: \(seen)")
        XCTAssertTrue(seen.contains("bar.home"), "\(seen)")
        XCTAssertTrue(seen.contains("bar.settings"), "\(seen)")
    }

    func testStremioOnlyPlexPaneOffersConnectPlex() throws {
        launch(["-stageNoPlex", "-appMode", "stremio"])
        waitFor("the shell", timeout: 40) { self.value.contains("tab=") }
        press(.up)
        for _ in 0..<10 where place != "bar.settings" { press(.right) }
        XCTAssertEqual(place, "bar.settings")
        press(.select)
        waitFor("Settings to open", timeout: 10) { self.place == "settings.sidebar.plex" }
        press(.right)
        XCTAssertEqual(place, "settings.plex.0", "Not Connected")
        press(.down)
        XCTAssertEqual(place, "settings.plex.1", "Connect Plex")
        press(.down)
        XCTAssertEqual(place, "settings.plex.1", "Connect Plex is the last row")
        press(.menu)
        XCTAssertEqual(place, "settings.sidebar.plex")
    }

    func testStremioPaneReachesTheAddonRows() throws {
        launch(["-stageDemo"])
        waitFor("the shell", timeout: 40) { self.value.contains("tab=") }
        press(.up)
        for _ in 0..<10 where place != "bar.settings" { press(.right) }
        press(.select)
        waitFor("Settings to open", timeout: 10) { self.place.hasPrefix("settings.sidebar.") }
        for _ in 0..<4 where place != "settings.sidebar.stremio" { press(.down) }
        XCTAssertEqual(place, "settings.sidebar.stremio")
        press(.right)
        XCTAssertEqual(place, "settings.stremio.0", "The addon count")
        press(.down, 3)
        // Row 3 is the first installed addon when there is one; Select opens its actions.
        try XCTSkipUnless(place == "settings.stremio.3", "No addon is installed in this simulator")
    }

    // MARK: Helpers

    private func launch(_ arguments: [String]) {
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new UI did not appear")
    }

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }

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
}
