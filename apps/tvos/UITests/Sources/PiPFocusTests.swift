//
//  PiPFocusTests.swift
//  FlixorTVUITests
//
//  Picture in Picture in the Stage player (Stage/Player/StagePlayerPiP.swift):
//  the button `player.button.pip` shows only where the engine can do PiP, and
//  starting it leaves the player with the session kept (`pip=active`). The
//  tvOS simulator has no system PiP window, so the start runs through the
//  DEBUG stand-in `-stagePiPSimulate`. Needs `apps/tvos/scripts/player-standin.py
//  serve` (port 8801); skipped when it is not running.
//

import XCTest

final class PiPFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared
    private let base = "http://localhost:8801"

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    /// Apple's plain player: the button is last in the row; Select leaves the player, video kept.
    func testPiPStartsAndLeavesThePlayer() throws {
        try openPlayer(["-playerBackend", "avkit", "-stagePiPSimulate", "-stagePlayerURL", "\(base)/media/multi.mp4"])
        XCTAssertTrue(value.contains("pip=inactive"), value)
        press(.down)
        for _ in 0..<8 where place != "player.button.pip" { press(.right) }
        XCTAssertEqual(place, "player.button.pip")
        press(.select)
        waitFor("the player to leave with the window up", timeout: 5) {
            !self.place.hasPrefix("player.") && self.value.contains("pip=active")
        }
    }

    /// Home under the window: its hero trailer stays off, muted or not (with sound it used to pause the video in the window).
    func testHeroTrailerStaysOffWhileTheWindowShows() throws {
        try openPlayer(["-playerBackend", "avkit", "-stagePiPSimulate", "-stagePlayerURL", "\(base)/media/multi.mp4"])
        press(.down)
        for _ in 0..<8 where place != "player.button.pip" { press(.right) }
        press(.select)
        waitFor("Home with the window up", timeout: 8) { self.place.hasPrefix("home.") && self.value.contains("pip=active") }
        // Without the window the trailer starts within a few seconds of Home showing.
        let deadline = Date().addingTimeInterval(14)
        while Date() < deadline {
            XCTAssertFalse(value.contains("trailer=playing") || value.contains("trailer=loading"), "A hero trailer started under the window: \(value)")
            XCTAssertTrue(value.contains("pip=active"), value)
            Thread.sleep(forTimeInterval: 0.5)
        }
    }

    /// mpv cannot: no PiP button, and the readout says so.
    func testNoPiPOnMPV() throws {
        try openPlayer(["-playerBackend", "mpv", "-stagePiPForce", "-stagePlayerURL", "\(base)/media/multi.mkv"])
        press(.down)
        for _ in 0..<8 { press(.right) }
        XCTAssertEqual(place, "player.button.options")
        XCTAssertTrue(value.contains("pip=unavailable"), value)
    }

    // MARK: Helpers

    private func openPlayer(_ arguments: [String]) throws {
        try XCTSkipUnless(standinIsRunning, "Start apps/tvos/scripts/player-standin.py serve first")
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("playback", timeout: 40) { self.place.hasPrefix("player.") && self.value.contains("state=playing") }
    }

    private var standinIsRunning: Bool {
        guard let url = URL(string: "\(base)/streams/manifest.json") else { return false }
        return (try? Data(contentsOf: url)) != nil
    }

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }

    private func press(_ button: XCUIRemote.Button) {
        remote.press(button)
        // The readout follows the player at most once a second.
        Thread.sleep(forTimeInterval: 1.0)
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
