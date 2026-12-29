//
//  HomeSettingsFocusTests.swift
//  FlixorTVUITests
//
//  Focus paths for the Mac's Home, Library and Navigation settings on the
//  Apple TV: the row list (pick up, move, put back, rename, switch), the hero's
//  featured-title arrows, the Library's genre chips and the Stremio-only Home.
//  Nothing here changes a setting for good: rows are picked up and put back
//  with Menu, which restores their place.
//
//  Places: `homerows.row.N.move|rename|show`, `homerows.carry.N`,
//  `homerows.reset`, `collections.*`, `libraryorder.*`, `library.genres.N`,
//  `home.hero.<action> hero=I/N`.
//

import XCTest

final class HomeSettingsFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    private func launchHome(_ arguments: [String] = ["-stageDemo"]) {
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("Home to load", timeout: 40) { self.value.contains("rows=") && !self.value.contains("rows=0 ") }
    }

    private func openHomeSettings() {
        press(.up)
        walk(.right, to: "bar.settings")
        press(.select)
        waitFor("Settings to open", timeout: 10) { self.place.hasPrefix("settings.sidebar.") }
        walk(.up, to: "settings.sidebar.plex", limit: 30)
        walk(.down, to: "settings.sidebar.home")
        press(.right)
        XCTAssertEqual(place, "settings.home.0", "Show Hero")
    }

    func testRowListPicksUpMovesAndPutsBack() {
        launchHome()
        openHomeSettings()
        // Hero: Show Hero, Layout, Auto-Rotate, Hero Source; Stage Preview: 3; then Edit Rows….
        press(.down, 7)
        XCTAssertEqual(place, "settings.home.7")
        press(.select)
        waitFor("the row list", timeout: 10) { self.place.hasPrefix("homerows.") }
        XCTAssertEqual(place, "homerows.row.0.move", "Focus starts on the first row's name")
        press(.right)
        XCTAssertEqual(place, "homerows.row.0.rename")
        press(.right)
        XCTAssertEqual(place, "homerows.row.0.show")
        press(.right)
        XCTAssertEqual(place, "homerows.row.0.show", "The switch is the last column")
        press(.left, 2)
        XCTAssertEqual(place, "homerows.row.0.move")
        press(.up)
        XCTAssertEqual(place, "homerows.reset", "Reset Order sits above the list")
        press(.down)
        // Pick up the first row, carry it down one, then put it back with Menu.
        press(.select)
        XCTAssertEqual(place, "homerows.carry.0")
        press(.right)
        XCTAssertEqual(place, "homerows.carry.0", "Left and right do nothing while carrying")
        press(.down)
        XCTAssertEqual(place, "homerows.carry.1")
        press(.menu)
        XCTAssertEqual(place, "homerows.row.0.move", "Menu puts the row back where it was")
        press(.menu)
        XCTAssertEqual(place, "settings.home.7", "Menu leaves the row list")
    }

    func testHeroArrowsStepThroughFeaturedTitles() throws {
        launchHome()
        waitFor("the hero", timeout: 20) { self.place.hasPrefix("home.hero.") }
        // The featured titles arrive as the servers answer: one title at first is not the final word.
        let deadline = Date().addingTimeInterval(20)
        while !value.contains(" hero="), Date() < deadline { Thread.sleep(forTimeInterval: 0.5) }
        try XCTSkipUnless(value.contains(" hero="), "The hero has a single title here (\(value))")
        XCTAssertTrue(value.contains(" hero=1/"), value)
        press(.right)
        XCTAssertEqual(place, "home.hero.info")
        press(.right)
        XCTAssertTrue(value.contains(" hero=2/"), "Right past More Info moves to the next title: \(value)")
        press(.left)
        XCTAssertEqual(place, "home.hero.play")
        press(.left)
        XCTAssertTrue(value.contains(" hero=1/"), "Left past Play moves back: \(value)")
    }

    func testNavigationPaneHasBarStyle() {
        launchHome()
        press(.up)
        walk(.right, to: "bar.settings")
        press(.select)
        waitFor("Settings to open", timeout: 10) { self.place.hasPrefix("settings.sidebar.") }
        walk(.down, to: "settings.sidebar.navigation")
        press(.right)
        XCTAssertEqual(place, "settings.navigation.0", "Bar Style")
        press(.down, 2)
        XCTAssertEqual(place, "settings.navigation.2", "New & Popular Tab")
        press(.menu)
        XCTAssertEqual(place, "settings.sidebar.navigation")
    }

    func testLibraryGenreChipsSitUnderTheOptions() throws {
        launchHome([])
        press(.up)
        walk(.right, to: "bar.library")
        waitFor("the Library tab", timeout: 5) { self.value.contains("tab=library") }
        press(.down)
        waitFor("the Library options", timeout: 20) { self.place.hasPrefix("library.") }
        XCTAssertTrue(place.hasPrefix("library.header."), value)
        // Genres load with the library; the chip row appears once they have.
        waitFor("genres", timeout: 20) {
            self.press(.down)
            return self.place.hasPrefix("library.genres.") || self.place.hasPrefix("library.line.")
        }
        try XCTSkipUnless(place.hasPrefix("library.genres."), "No genre chips here (\(value))")
        XCTAssertEqual(place, "library.genres.0", "All")
        press(.right)
        XCTAssertEqual(place, "library.genres.1")
        press(.up)
        XCTAssertTrue(place.hasPrefix("library.header."), value)
    }

    func testStremioOnlyHomeShowsRows() {
        // `-appMode stremio` sets the mode for this launch only.
        launchHome(["-appMode", "stremio"])
        waitFor("the Home rows", timeout: 30) {
            self.press(.down)
            return self.place.hasPrefix("home.row.")
        }
        XCTAssertEqual(place, "home.row.0.0")
        press(.right)
        if place == "home.row.0.0" {
            // Continue Watching from this device's history can hold a single title.
            press(.down)
            XCTAssertEqual(place, "home.row.1.0")
            press(.right)
            XCTAssertEqual(place, "home.row.1.1")
        } else {
            XCTAssertEqual(place, "home.row.0.1")
        }
    }

    // MARK: Helpers

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }

    private func press(_ button: XCUIRemote.Button, _ count: Int = 1) {
        for _ in 0..<count {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.4)
        }
    }

    private func walk(_ button: XCUIRemote.Button, to target: String, limit: Int = 12) {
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
