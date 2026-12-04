//
//  ScreensFocusTests.swift
//  FlixorTVUITests
//
//  Focus paths through the screens beyond Home: Search, My List, New & Popular
//  and Settings. Like HomeFocusTests, these read where focus is from the root
//  surface's accessibility value.
//

import XCTest

final class ScreensFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
        app.launchArguments = ["-stageDemo"]
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("Home to load", timeout: 40) { self.value.contains("rows=") && !self.value.contains("rows=0 ") }
    }

    func testSearchTypesAndReachesResults() {
        press(.up)
        press(.left)
        XCTAssertEqual(place, "bar.search")
        waitFor("the Search tab to show", timeout: 5) { self.value.contains("tab=search") }
        press(.down)
        XCTAssertEqual(place, "search.keys.0")
        press(.up)
        XCTAssertEqual(place, "search.field.0")
        press(.down)
        // Type "ab": the keys search as they are pressed.
        press(.select)
        press(.right)
        XCTAssertEqual(place, "search.keys.1")
        press(.select)
        waitFor("results to arrive", timeout: 30) {
            self.press(.down)
            return self.place.hasPrefix("search.row.0")
        }
        // The first row may hold a single title (one match in the library).
        XCTAssertEqual(place, "search.row.0.0")
        press(.menu)
        XCTAssertEqual(place, "search.keys.1", "Back from results returns to the keys")
    }

    func testSettingsSidebarAndPane() {
        press(.up)
        walk(.right, to: "bar.settings")
        press(.select)
        waitFor("Settings to open", timeout: 10) { self.place == "settings.sidebar.plex" }
        walk(.down, to: "settings.sidebar.home")
        press(.right)
        XCTAssertEqual(place, "settings.home.0")
        press(.down, 2)
        XCTAssertEqual(place, "settings.home.2")
        press(.left)
        XCTAssertEqual(place, "settings.sidebar.home")
        press(.right)
        XCTAssertEqual(place, "settings.home.2", "A pane remembers the row that had focus")
        press(.menu)
        XCTAssertEqual(place, "settings.sidebar.home")
        press(.menu)
        waitFor("Settings to close", timeout: 5) { self.place == "bar.settings" }
    }

    func testSettingsPickerOpensAndCloses() {
        press(.up)
        walk(.right, to: "bar.settings")
        press(.select)
        waitFor("Settings to open", timeout: 10) { self.place == "settings.sidebar.plex" }
        walk(.down, to: "settings.sidebar.home")
        press(.right)
        // Home > Stage Preview > Delay is a picker.
        press(.down, 3)
        XCTAssertEqual(place, "settings.home.3")
        press(.select)
        waitFor("the option sheet", timeout: 5) { self.place == "sheet" }
        press(.menu)
        waitFor("the sheet to close", timeout: 5) { self.place == "settings.home.3" }
    }

    func testStremioSettingsPane() {
        press(.up)
        walk(.right, to: "bar.settings")
        press(.select)
        waitFor("Settings to open", timeout: 10) { self.place == "settings.sidebar.plex" }
        // Stremio follows Plex in the sidebar, as on the Mac.
        press(.down)
        XCTAssertEqual(place, "settings.sidebar.stremio")
        press(.right)
        XCTAssertEqual(place, "settings.stremio.0")
        press(.down)
        XCTAssertEqual(place, "settings.stremio.1", "Install an Addon")
        press(.menu)
        XCTAssertEqual(place, "settings.sidebar.stremio")
        press(.menu)
        waitFor("Settings to close", timeout: 5) { self.place == "bar.settings" }
    }

    func testNewAndPopularRows() {
        press(.up)
        press(.right, 3)
        XCTAssertEqual(place, "bar.newPopular")
        waitFor("New & Popular to show", timeout: 5) { self.value.contains("tab=newPopular") }
        waitFor("its rows to load", timeout: 40) {
            self.press(.down)
            return self.place.hasPrefix("newpopular.row.")
        }
        // Back steps up to the first row, then to the bar.
        for _ in 0..<3 where place != "bar.newPopular" { press(.menu) }
        XCTAssertEqual(place, "bar.newPopular")
        press(.menu)
        XCTAssertEqual(place, "bar.home", "Back on the bar returns to Home")
    }

    func testMyListTab() {
        press(.up)
        press(.right, 2)
        XCTAssertEqual(place, "bar.myList")
        waitFor("My List to show", timeout: 5) { self.value.contains("tab=myList") }
        press(.down)
        XCTAssertEqual(place, "mylist.header.0", "My List, the title tab")
        press(.right)
        XCTAssertEqual(place, "mylist.header.1", "Search, on the same line")
        press(.down)
        XCTAssertEqual(place, "mylist.chips.0", "All, under the header")
        press(.right)
        XCTAssertEqual(place, "mylist.chips.1")
        press(.menu)
        XCTAssertEqual(place, "bar.myList")
    }

    // MARK: Helpers

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }

    private func press(_ button: XCUIRemote.Button, _ count: Int = 1) {
        for _ in 0..<count {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.35)
        }
    }

    /// Presses until focus is at a place. The bar and the Settings sidebar have
    /// one more entry in the personal build (Live TV), so counts are not fixed.
    private func walk(_ button: XCUIRemote.Button, to target: String, limit: Int = 10) {
        for _ in 0..<limit where place != target { press(button) }
        XCTAssertEqual(place, target)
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
