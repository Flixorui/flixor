//
//  HomeFocusTests.swift
//  FlixorTVUITests
//
//  Focus paths on the new Home, driven with the Siri Remote.
//
//  The new UI keeps focus in its own model (one focusable surface at the root),
//  so these tests read where focus is from that surface's accessibility value,
//  for example "home.row.2.3 rows=7 trailer=idle".
//
//  The app is launched with -stageDemo, which fills Home from TMDB so the tests
//  do not need a Plex account in the simulator.
//

import XCTest

final class HomeFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
        app.launchArguments = ["-stageDemo"]
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("rows to load", timeout: 40) { self.rowCount > 1 }
        waitForRowsToSettle()
    }

    /// With several Plex servers, rows keep arriving as each server answers, and a row that arrives
    /// above the focused one moves it down the list (focus stays on its card). These tests name rows
    /// by their place in the list, so they start once the list has stopped growing.
    private func waitForRowsToSettle() {
        let deadline = Date().addingTimeInterval(120)
        var count = rowCount
        var since = Date()
        while Date() < deadline, Date().timeIntervalSince(since) < 6 {
            Thread.sleep(forTimeInterval: 0.5)
            if rowCount != count {
                count = rowCount
                since = Date()
            }
        }
    }

    // MARK: Tests

    func testStartsOnHeroPlay() {
        XCTAssertEqual(place, "home.hero.play")
    }

    func testHeroButtonsAndEdges() {
        press(.right)
        XCTAssertEqual(place, "home.hero.info")
        press(.right)
        XCTAssertEqual(place, "home.hero.info", "Right at the last hero button should stay put")
        press(.left)
        XCTAssertEqual(place, "home.hero.play")
    }

    func testRowsKeepTheirColumn() {
        press(.down)
        XCTAssertEqual(place, "home.row.0.0")
        press(.right, 3)
        XCTAssertEqual(place, "home.row.0.3")
        press(.down)
        XCTAssertEqual(place, "home.row.1.0")
        press(.right)
        press(.up)
        XCTAssertEqual(place, "home.row.0.3", "Going back up should return to the card left in that row")
        press(.down)
        XCTAssertEqual(place, "home.row.1.1")
    }

    func testLeftEdgeOfARowStaysPut() {
        press(.down)
        press(.left)
        XCTAssertEqual(place, "home.row.0.0")
    }

    func testBackStepsOutOfRowsThenToTheBar() {
        press(.down, 3)
        XCTAssertEqual(place, "home.row.2.0")
        press(.menu)
        XCTAssertEqual(place, "home.hero.play")
        press(.menu)
        XCTAssertEqual(place, "bar.home")
    }

    func testTopBarMovesAndReturnsToHome() {
        press(.up)
        XCTAssertEqual(place, "bar.home")
        press(.right)
        XCTAssertEqual(place, "bar.library")
        press(.left)
        XCTAssertEqual(place, "bar.home")
        waitFor("Home to show again after resting on its tab", timeout: 5) { self.value.contains("tab=home") }
        press(.left)
        XCTAssertEqual(place, "bar.search")
        press(.left)
        XCTAssertEqual(place, "bar.search", "Left at the first tab should stay put")
        press(.right)
        XCTAssertEqual(place, "bar.home")
        waitFor("Home to show again", timeout: 5) { self.value.contains("tab=home") }
        press(.down)
        XCTAssertEqual(place, "home.hero.play")
    }

    func testRestingOnLibraryShowsIt() {
        press(.up)
        press(.right)
        XCTAssertEqual(place, "bar.library")
        waitFor("the Library tab to show", timeout: 5) { self.value.contains("tab=library") }
        press(.down)
        XCTAssertEqual(place, "library.header.0")
        press(.right)
        XCTAssertEqual(place, "library.header.1")
        press(.menu)
        XCTAssertEqual(place, "bar.library")
        press(.menu)
        XCTAssertEqual(place, "bar.home", "Back on the bar returns to Home from another tab")
        waitFor("Home to show", timeout: 5) { self.value.contains("tab=home") }
    }

    func testLibraryGridCarriesTheColumn() throws {
        press(.up)
        press(.right)
        waitFor("the Library tab to show", timeout: 5) { self.value.contains("tab=library") }
        press(.down)
        // The grid needs a Plex library in the simulator.
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline, !place.hasPrefix("library.line") {
            press(.down)
            Thread.sleep(forTimeInterval: 1)
        }
        try XCTSkipUnless(place.hasPrefix("library.line"), "No library items in this simulator")
        XCTAssertEqual(place, "library.line.0.0")
        press(.right, 2)
        XCTAssertEqual(place, "library.line.0.2")
        press(.down)
        try XCTSkipUnless(place.hasPrefix("library.line.1"), "The library has a single line")
        XCTAssertEqual(place, "library.line.1.2", "Moving down a grid keeps the column")
        press(.menu)
        XCTAssertEqual(place, "library.header.0")
    }

    func testDetailsOpensAndBackReturnsToTheCard() {
        // The second row: with a Plex account the first is Continue Watching, where Select plays.
        press(.down, 2)
        press(.right, 2)
        XCTAssertEqual(place, "home.row.1.2")
        press(.select)
        waitFor("Details to open", timeout: 10) { self.place == "details.actions.0" }
        press(.right)
        XCTAssertEqual(place, "details.actions.1")
        waitFor("the Details sections to load", timeout: 30) {
            self.press(.down)
            return self.place.hasPrefix("details.") && !self.place.hasPrefix("details.actions")
        }
        press(.menu)
        XCTAssertEqual(place, "details.actions.1", "Back inside Details returns to the actions first")
        press(.menu)
        // Back on the card it came from. A slow Plex server may have added rows above it meanwhile,
        // which moves its row down the list: the column is what must hold.
        waitFor("Details to close", timeout: 5) { self.place.hasPrefix("home.row.") && self.place.hasSuffix(".2") }
    }

    func testStageTrailerStartsAfterResting() {
        press(.down)
        press(.right)
        waitFor("the stage trailer to start", timeout: 30) { self.value.contains("trailer=playing") }
        press(.right)
        waitFor("the trailer to stop when focus moves", timeout: 5) { !self.value.contains("trailer=playing") }
    }

    // MARK: Helpers

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }
    private var rowCount: Int {
        value.split(separator: " ").first { $0.hasPrefix("rows=") }.flatMap { Int($0.dropFirst(5)) } ?? 0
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
}
