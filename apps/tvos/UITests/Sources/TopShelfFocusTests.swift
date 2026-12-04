//
//  TopShelfFocusTests.swift
//  FlixorTVUITests
//
//  The Top Shelf's deep links (flixor://details, flixor://play). A UI test
//  cannot select a Top Shelf item, so `-topShelfOpen <link>` (DEBUG) hands
//  the app a link the way `.onOpenURL` does, once Home is up. TMDB ids are
//  used so nothing plays and no Plex item is touched; `xcrun simctl openurl`
//  covers the real system path (see the Top Shelf report).
//
//  Places: `details.<row>.<col> …` once Details is open; Home's places otherwise.
//

import XCTest

final class TopShelfFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    override func tearDown() {
        app.terminate()
    }

    func testDetailsLinkOpensDetails() {
        launch(["-stageDemo", "-topShelfOpen", "flixor://details?id=tmdb:movie:603&type=movie"])
        waitFor("Details from the link", timeout: 40) { self.place.hasPrefix("details") }
        // Back returns to Home, which was under it.
        XCUIRemote.shared.press(.menu)
        waitFor("Home after Back", timeout: 10) { self.place.hasPrefix("home.") || self.place.hasPrefix("bar.") }
    }

    func testPlayLinkInStremioOnlyOpensDetails() {
        // Without Plex, Play resumes through Details and its sources (as Home's Continue Watching does).
        launch(["-stageNoPlex", "-appMode", "stremio", "-topShelfOpen", "flixor://play?id=tmdb:movie:603&type=movie"])
        waitFor("Details from the Play link", timeout: 40) { self.place.hasPrefix("details") }
        XCTAssertFalse(value.hasPrefix("player"), "Stremio-only Play does not start a player directly: \(value)")
    }

    func testUnknownTitleStaysOnHome() {
        launch(["-stageDemo", "-topShelfOpen", "flixor://details?id=stremio:not-a-title&type=movie"])
        waitFor("Home", timeout: 40) { self.value.contains("tab=") }
        Thread.sleep(forTimeInterval: 3)
        XCTAssertFalse(place.hasPrefix("details"), "An unknown id fails quietly (a toast), without opening anything: \(value)")
    }

    // MARK: Helpers

    private func launch(_ arguments: [String]) {
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new UI did not appear")
    }

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }

    private func waitFor(_ what: String, timeout: TimeInterval, _ condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("Timed out waiting for \(what). Surface value: \(value)")
    }
}
