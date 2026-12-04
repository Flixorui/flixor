//
//  AIFocusTests.swift
//  FlixorTVUITests
//
//  Focus paths through the AI features: Settings > AI, the ✦ Ask Flixor
//  button in the top bar and the Ask Flixor panel. The panel tests launch
//  with -stageAIStandin http://localhost:8841 -stageAIDemo, which turns AI on
//  with a made-up key and sends provider requests to apps/tvos/scripts/
//  ai-standin.py (start it with `ai-standin.py serve`); without the stand-in
//  running the answers come back as errors, and the paths still hold.
//

import XCTest

final class AIFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared
    private let aiArguments = ["-stageDemo", "-stageAIStandin", "http://localhost:8841", "-stageAIDemo"]

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    func testAIPaneSitsInIntegrations() {
        launch(["-stageDemo"])
        press(.up)
        for _ in 0..<10 where place != "bar.settings" { press(.right) }
        XCTAssertEqual(place, "bar.settings")
        press(.select)
        waitFor("Settings", timeout: 10) { self.place.hasPrefix("settings.") }
        for _ in 0..<30 where place != "settings.sidebar.ai" { press(.down) }
        XCTAssertEqual(place, "settings.sidebar.ai")
        // AI comes right before Phone Setup, at the end of Integrations.
        press(.down)
        XCTAssertEqual(place, "settings.sidebar.phone")
        press(.up)
        press(.right)
        XCTAssertEqual(place, "settings.ai.0", "The master switch is the first control")
        press(.down)
        XCTAssertEqual(place, "settings.ai.1", "Engine follows the master switch")
        press(.menu)
        XCTAssertEqual(place, "settings.sidebar.ai")
    }

    func testAskButtonOpensThePanelAndBackCloses() {
        launch(aiArguments)
        press(.up)
        for _ in 0..<10 where place != "bar.ask" && place != "bar.settings" { press(.right) }
        XCTAssertEqual(place, "bar.ask", "The ✦ button sits left of Settings while AI and Ask Flixor are on")
        press(.select)
        waitFor("the panel", timeout: 10) { self.place.hasPrefix("ask.") }
        XCTAssertEqual(place, "ask.composer", "The panel opens on the question field")
        press(.menu)
        waitFor("the panel to close", timeout: 5) { self.place == "bar.ask" }
    }

    func testPanelFocusPaths() {
        launch(aiArguments)
        openAsk()
        // Start a new chat so the suggestions show.
        for _ in 0..<40 where !place.hasPrefix("ask.header.") { press(.up) }
        while place != "ask.header.new" && place.hasPrefix("ask.header.") { press(.right) }
        XCTAssertEqual(place, "ask.header.new")
        press(.select)
        XCTAssertEqual(place, "ask.composer")

        // Up: the suggestions, a two-by-two grid that keeps its column.
        press(.up)
        XCTAssertEqual(place, "ask.suggest.2")
        press(.right)
        XCTAssertEqual(place, "ask.suggest.3")
        press(.up)
        XCTAssertEqual(place, "ask.suggest.1")
        press(.up)
        XCTAssertTrue(place.hasPrefix("ask.header."), place)
        press(.up)
        XCTAssertTrue(place.hasPrefix("ask.header."), "Up at the header stays in the panel")

        // History and back.
        while place != "ask.header.history" { press(place == "ask.header.new" ? .left : .right) }
        press(.select)
        XCTAssertTrue(place.hasPrefix("ask.history.") || place.hasPrefix("ask.header."), place)
        press(.menu)
        XCTAssertEqual(place, "ask.composer", "Back from History returns to the question field")

        // A suggestion asks; the answer (or the error without a stand-in) gets its own rows.
        press(.up)
        press(.select)
        XCTAssertTrue(place.hasPrefix("ask.composer"), place)
        waitFor("the answer", timeout: 40) { self.place == "ask.composer" }
        press(.up)
        XCTAssertTrue(place.hasPrefix("ask.msg.1."), "Up from the field enters the answer: \(place)")
    }

    func testAskFromDetailsShowsLookingAt() {
        launch(aiArguments)
        press(.up)
        for _ in 0..<8 where place != "bar.newPopular" { press(.right) }
        XCTAssertEqual(place, "bar.newPopular")
        Thread.sleep(forTimeInterval: 2)
        press(.down)
        press(.select)
        waitFor("Details", timeout: 15) { self.place.hasPrefix("details.actions.") }
        Thread.sleep(forTimeInterval: 3)
        // Ask Flixor is the last action on the row.
        var last = ""
        while last != place { last = place; press(.right) }
        press(.select)
        waitFor("the panel over Details", timeout: 10) { self.place.hasPrefix("ask.") }
        XCTAssertEqual(place, "ask.composer")
        for _ in 0..<6 where place != "ask.context" && !place.hasPrefix("ask.header.") { press(.up) }
        XCTAssertEqual(place, "ask.context", "The Looking at chip names the title under the panel")
        press(.menu)
        waitFor("Details again", timeout: 5) { self.place.hasPrefix("details.actions.") }
    }

    // MARK: Helpers

    private func openAsk() {
        press(.up)
        for _ in 0..<10 where place != "bar.ask" { press(.right) }
        XCTAssertEqual(place, "bar.ask")
        press(.select)
        waitFor("the panel", timeout: 10) { self.place.hasPrefix("ask.") }
    }

    private func launch(_ arguments: [String]) {
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("Home to load", timeout: 40) { self.value.contains("rows=") && !self.value.contains("rows=0 ") }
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
