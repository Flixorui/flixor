//
//  LiveTVFocusTests.swift
//  FlixorTVUITests
//
//  Focus paths through Live TV (personal build only). These hold whether or
//  not an Xtream account is set up: with one the main area is the channel
//  grid, without one it is the "Set up Live TV" message. In a build without
//  Live TV the tests are skipped.
//

import XCTest

final class LiveTVFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    func testOpensFromTheBarAndBackReturnsToIt() throws {
        launch(["-stageDemo"])
        waitFor("Home to load", timeout: 40) { self.value.contains("rows=") && !self.value.contains("rows=0 ") }
        press(.up)
        for _ in 0..<8 where place != "bar.liveTV" && place != "bar.settings" { press(.right) }
        try XCTSkipUnless(place == "bar.liveTV", "This build has no Live TV tab")
        // Resting on the tab does not open it: Live TV is a mode, opened with Select.
        Thread.sleep(forTimeInterval: 1)
        XCTAssertEqual(place, "bar.liveTV")
        press(.select)
        waitFor("Live TV to open", timeout: 10) { self.place.hasPrefix("livetv.") }
        // Back steps out of Live TV to the tab it was opened from.
        for _ in 0..<4 where place.hasPrefix("livetv.") { press(.menu) }
        XCTAssertEqual(place, "bar.liveTV")
    }

    func testZonesTopBarSidebarAndMain() throws {
        launch(["-stageDemo", "-stageLiveTV"])
        Thread.sleep(forTimeInterval: 3)
        try XCTSkipUnless(place.hasPrefix("livetv."), "This build has no Live TV")
        waitFor("Live TV to settle", timeout: 30) { self.place != "livetv.loading" }
        let start = place
        XCTAssertTrue(start.hasPrefix("livetv.grid.") || start.hasPrefix("livetv.header.") || start.hasPrefix("livetv.message."), start)

        // Left from the main area reaches the sidebar; Back returns to where focus was.
        for _ in 0..<5 where !place.hasPrefix("livetv.side.") { press(.left) }
        XCTAssertTrue(place.hasPrefix("livetv.side."), place)
        press(.menu)
        XCTAssertEqual(place, start, "Back from the sidebar returns to the main area")

        // Up from the top of the sidebar reaches the Flixor button, then the rest of the top bar.
        for _ in 0..<5 where !place.hasPrefix("livetv.side.") { press(.left) }
        for _ in 0..<14 where place != "livetv.top.flixor" { press(.up) }
        XCTAssertEqual(place, "livetv.top.flixor")
        press(.right)
        XCTAssertEqual(place, "livetv.top.channels")
        press(.right)
        XCTAssertEqual(place, "livetv.top.guide")
        press(.right)
        XCTAssertEqual(place, "livetv.top.search")
        press(.right)
        XCTAssertEqual(place, "livetv.top.settings")
        press(.right)
        XCTAssertEqual(place, "livetv.top.settings", "Right at the last button should stay put")

        // The gear opens Settings on the Live TV pane; Back returns to Live TV.
        press(.select)
        waitFor("Settings to open on Live TV", timeout: 10) { self.place.hasPrefix("settings.livetv.") }
        for _ in 0..<3 where place.hasPrefix("settings.") { press(.menu) }
        XCTAssertEqual(place, "livetv.top.settings")

        // The Flixor button leaves Live TV.
        press(.left, 4)
        XCTAssertEqual(place, "livetv.top.flixor")
        press(.select)
        waitFor("Live TV to close", timeout: 10) { !self.place.hasPrefix("livetv.") }
    }

    func testGuideSwitchAndBack() throws {
        launch(["-stageDemo", "-stageLiveTV"])
        Thread.sleep(forTimeInterval: 3)
        try XCTSkipUnless(place.hasPrefix("livetv."), "This build has no Live TV")
        waitFor("channels to load", timeout: 30) { self.place != "livetv.loading" }
        try XCTSkipUnless(place.hasPrefix("livetv.grid."), "No Xtream account is set up in this simulator")

        // Up from the first line: the sort button, then the Channels segment.
        press(.up)
        XCTAssertEqual(place, "livetv.header.0")
        press(.up)
        XCTAssertEqual(place, "livetv.top.channels")
        press(.right)
        press(.select)
        // Focus stays on the segment; Down enters the guide on its first channel.
        XCTAssertEqual(place, "livetv.top.guide")
        press(.down)
        XCTAssertTrue(place.hasPrefix("livetv.guide.0."), place)
        press(.down)
        XCTAssertTrue(place.hasPrefix("livetv.guide.1."), place)
        // Back in the guide returns to Channels before it leaves Live TV.
        press(.menu)
        waitFor("the channel grid", timeout: 5) { self.place.hasPrefix("livetv.grid.") }
    }

    // MARK: Helpers

    private func launch(_ arguments: [String]) {
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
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
