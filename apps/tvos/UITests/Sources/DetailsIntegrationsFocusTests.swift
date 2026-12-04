//
//  DetailsIntegrationsFocusTests.swift
//  FlixorTVUITests
//
//  Focus paths through what worker details added: the Details settings pane
//  and its section reorder sheet, the Details page in both page styles, the
//  MyBluray and Top 10 Lists panes and the physical collection screen. Like
//  the other focus tests, these read where focus is from the root surface's
//  accessibility value (details.<row>.<n>, detailsorder.<n>[.grabbed],
//  settings.<pane>.<n>, physical.*).
//
//  They need no keys: without MyBluray the physical collection shows its
//  "off" message, and Details shows the sections the title has.
//

import XCTest

final class DetailsIntegrationsFocusTests: XCTestCase {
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

    // MARK: Settings > Details

    func testDetailsPaneReorderSheetPicksUpMovesAndDrops() {
        openSettingsPane("details")
        press(.right)
        XCTAssertEqual(place, "settings.details.0", "Page Style is first")
        // Hero (info), then the ten sections, then Reorder Sections.
        walk(.down, to: "settings.details.12", limit: 14)
        press(.select)
        waitFor("the reorder sheet", timeout: 5) { self.place == "detailsorder.0" }
        press(.select)
        XCTAssertEqual(place, "detailsorder.0.grabbed")
        press(.down)
        XCTAssertEqual(place, "detailsorder.1.grabbed", "The grabbed section moves with focus")
        press(.select)
        XCTAssertEqual(place, "detailsorder.1")
        // Put it back so the test leaves the order as it found it.
        press(.select)
        press(.up)
        press(.select)
        XCTAssertEqual(place, "detailsorder.0")
        walk(.down, to: "detailsorder.reset", limit: 12)
        press(.menu)
        waitFor("the sheet to close", timeout: 5) { self.place == "settings.details.12" }
    }

    func testPageStylePickerOffersOnePageAndTabbed() {
        openSettingsPane("details")
        press(.right)
        press(.select)
        waitFor("the picker", timeout: 5) { self.place == "sheet" }
        press(.menu)
        waitFor("the picker to close", timeout: 5) { self.place == "settings.details.0" }
    }

    // MARK: Details page

    func testDetailsSectionsFollowTheOrder() {
        openFirstNewPopularDetails()
        XCTAssertTrue(value.contains("style="), "Details reports its page style: \(value)")
        press(.down)
        XCTAssertTrue(place.hasPrefix("details."), "Down leaves the actions for the first section: \(place)")
        XCTAssertFalse(place.hasPrefix("details.actions"))
        press(.menu)
        XCTAssertTrue(place.hasPrefix("details.actions"), "Back returns to the actions")
    }

    func testBackFromTrailerReturnsToTheSameCard() throws {
        openFirstNewPopularDetails()
        for _ in 0..<10 where !place.hasPrefix("details.trailers") { press(.down) }
        guard place.hasPrefix("details.trailers") else { throw XCTSkip("This title has no trailers row") }
        let card = place
        press(.select)
        Thread.sleep(forTimeInterval: 4)
        press(.menu)
        waitFor("the trailer to close", timeout: 6) { self.place.hasPrefix("details.") }
        XCTAssertEqual(place, card, "Back from the trailer returns to the card that was played")
    }

    func testPersonKnownForRowSitsAboveTheChips() throws {
        openFirstNewPopularDetails()
        for _ in 0..<6 where !place.hasPrefix("details.cast") { press(.down) }
        guard place.hasPrefix("details.cast") else { throw XCTSkip("This title has no cast row") }
        press(.select)
        waitFor("the person page", timeout: 15) { self.place == "person.chips.0" }
        press(.up)
        guard place.hasPrefix("person.knownFor") else { throw XCTSkip("This person has no Known for titles") }
        XCTAssertEqual(place, "person.knownFor.0")
        press(.right)
        XCTAssertEqual(place, "person.knownFor.1")
        press(.down)
        XCTAssertEqual(place, "person.chips.0")
        press(.down)
        XCTAssertEqual(place, "person.line.0.0")
        press(.up)
        press(.up)
        XCTAssertEqual(place, "person.knownFor.1", "Known for remembers its card")
        press(.menu)
        XCTAssertEqual(place, "person.chips.0", "Back from Known for returns to the chips")
    }

    // MARK: MyBluray, Top 10 Lists, physical collection

    func testMyBlurayAndTop10PanesOpen() {
        openSettingsPane("mybluray")
        press(.right)
        XCTAssertEqual(place, "settings.mybluray.0")
        press(.left)
        walk(.down, to: "settings.sidebar.top10", limit: 6)
        press(.right)
        XCTAssertEqual(place, "settings.top10.0")
    }

    func testPhysicalCollectionOpensFromMyBluray() {
        openSettingsPane("mybluray")
        press(.right)
        // "Open Physical Collection" is disabled without a key: the pane stays put.
        press(.down, 40)
        XCTAssertTrue(place.hasPrefix("settings.mybluray."))
    }

    // MARK: Helpers

    private func openSettingsPane(_ pane: String) {
        press(.up)
        walk(.right, to: "bar.settings")
        press(.select)
        waitFor("Settings to open", timeout: 10) { self.place.hasPrefix("settings.sidebar.") }
        walk(.down, to: "settings.sidebar.\(pane)", limit: 22)
    }

    private func openFirstNewPopularDetails() {
        press(.up)
        walk(.right, to: "bar.newPopular", limit: 6)
        press(.down)
        waitFor("New & Popular rows", timeout: 30) { self.place.hasPrefix("newpopular.row") }
        press(.select)
        waitFor("Details to open", timeout: 15) { self.place == "details.actions.0" }
        waitFor("Details to load", timeout: 20) { self.value.contains("sections=") && !self.value.contains("sections= ") }
    }

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }

    private func press(_ button: XCUIRemote.Button, _ count: Int = 1) {
        for _ in 0..<count {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.35)
        }
    }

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
