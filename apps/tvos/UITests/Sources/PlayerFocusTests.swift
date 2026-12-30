//
//  PlayerFocusTests.swift
//  FlixorTVUITests
//
//  The Stage player (focus places `player.*`) on generated stand-in media:
//  run `apps/tvos/scripts/player-standin.py serve` first (port 8801). The app
//  opens the player directly with the DEBUG argument -stagePlayerURL. Each
//  test is skipped when the stand-in is not running.
//
//  The surface value carries what the engine really has selected
//  (`aid=… sid=… ext=…`), so track switches are asserted on the engine.
//

import XCTest

final class PlayerFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared
    private let base = "http://localhost:8801"

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    func testOverlayPanelsAndTrackSwitching() throws {
        try openPlayer(["-stagePlayerURL", "\(base)/media/multi.mkv", "-stagePlayerSubtitle", "\(base)/subs/files/addon-en.srt"])

        // Menu hides the controls; Down brings them back on the button row.
        if place != "player.hidden" { press(.menu) }
        waitFor("controls to hide", timeout: 6) { self.place == "player.hidden" }
        press(.down)
        XCTAssertTrue(place.hasPrefix("player.button."), place)
        for _ in 0..<6 where place != "player.button.tracks" { press(.left) }
        XCTAssertEqual(place, "player.button.tracks")

        // Audio & Subtitles: the second audio track becomes mpv's aid.
        press(.select)
        XCTAssertTrue(place.hasPrefix("player.subs.") || place.hasPrefix("player.audio."), place)
        press(.left)
        XCTAssertTrue(place.hasPrefix("player.audio."), place)
        for _ in 0..<3 where place != "player.audio.1" { press(.down) }
        press(.select)
        waitFor("audio track 2", timeout: 5) { self.value.contains("aid=2") }

        // The second embedded subtitle, then the addon subtitle (an added track).
        press(.right)
        for _ in 0..<6 where place != "player.subs.2" { place < "player.subs.2" ? press(.down) : press(.up) }
        press(.select)
        waitFor("subtitle track 2", timeout: 5) { self.value.contains("sid=2") }
        press(.down)
        XCTAssertEqual(place, "player.subs.3")
        press(.select)
        waitFor("the addon subtitle", timeout: 10) { self.value.contains("ext=uitest-subtitle") && self.value.contains("sid=3") }

        // Menu: panel, then controls, then the player.
        press(.menu)
        XCTAssertEqual(place, "player.button.tracks")
        press(.menu)
        XCTAssertEqual(place, "player.hidden")
        press(.menu)
        waitFor("the player to close", timeout: 5) { !self.place.hasPrefix("player.") }
    }

    func testScrubLandsAfterAPause() throws {
        try openPlayer(["-stagePlayerURL", "\(base)/media/multi.mkv"])
        let before = time
        // While presses keep coming the target moves; it lands 1.1 s after the last one.
        for _ in 0..<3 {
            remote.press(.right)
            Thread.sleep(forTimeInterval: 0.3)
        }
        XCTAssertEqual(place, "player.bar.scrub")
        waitFor("the jump to land", timeout: 4) { self.place == "player.bar" && self.time >= before + 25 }
        press(.select)
        waitFor("pause", timeout: 3) { self.value.contains("state=paused") }
        press(.playPause)
        waitFor("play", timeout: 3) { self.value.contains("state=playing") }
    }

    func testHeaderGatedSourcePlaysOnlyWithItsHeader() throws {
        try openPlayer(["-stagePlayerURL", "\(base)/gated/multi.mkv", "-stagePlayerHeader", "X-Standin-Key: flixor-standin-gate"])
        XCTAssertTrue(value.contains("state=playing") || value.contains("state=paused"), value)

        app.terminate()
        app.launchArguments = ["-stagePlayerURL", "\(base)/gated/multi.mkv"]
        app.launch()
        waitFor("the error card", timeout: 30) { self.place.hasPrefix("player.error.") }
        press(.right, 2)
        XCTAssertEqual(place, "player.error.2")
        press(.select)
        waitFor("the player to close", timeout: 5) { !self.place.hasPrefix("player.") }
    }

    func testDeadLinkRecoversOnAnotherServer() throws {
        // The first address answers 404; the same file on another server takes over.
        try XCTSkipUnless(standinIsRunning, "Start apps/tvos/scripts/player-standin.py serve first")
        app.launchArguments = ["-stagePlayerURL", "\(base)/media/gone.mkv", "-stagePlayerFallback", "\(base)/mirror/multi.mkv"]
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("the replacement source", timeout: 40) { self.value.contains("recovery=1") && self.value.contains("state=playing") }

        // With every server dead, the error card offers another source.
        app.terminate()
        app.launchArguments = ["-stagePlayerURL", "\(base)/media/gone.mkv", "-stagePlayerFallback", "\(base)/media/gone2.mkv"]
        app.launch()
        waitFor("the error card", timeout: 40) { self.place.hasPrefix("player.error.") }
    }

    /// The connection drops soon after the start, with 18 s of the title already here: it plays
    /// those without a spinner, and the spinner comes when they run out.
    func testADroppedConnectionShowsNoSpinnerWhileThePicturePlays() throws {
        try XCTSkipUnless(standinIsRunning, "Start apps/tvos/scripts/player-standin.py serve first")
        app.launchArguments = ["-playerBackend", "aether", "-stagePlayerURL", "\(base)/dropping/multi.mkv"]
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("playback", timeout: 40) { self.value.contains("state=playing") }
        let started = Date()
        while Date().timeIntervalSince(started) < 11 {
            XCTAssertFalse(value.contains(" buffering"), "Spinner after \(Date().timeIntervalSince(started)) s: \(value)")
            Thread.sleep(forTimeInterval: 0.25)
        }
        waitFor("the spinner or another try once the title has run dry", timeout: 40) {
            self.value.contains(" buffering") || self.value.contains("recovery=1") || self.place.hasPrefix("player.error")
        }
    }

    func testOptionsAspectStatsAndSyncByLine() throws {
        try openPlayer(["-stagePlayerURL", "\(base)/media/multi.mkv", "-stagePlayerSubtitle", "\(base)/subs/files/addon-en.srt"])
        if place != "player.hidden" { press(.menu) }
        press(.down)
        for _ in 0..<6 where place != "player.button.options" { press(.right) }
        XCTAssertEqual(place, "player.button.options")
        press(.select)
        XCTAssertEqual(place, "player.options.0")

        // Options: Sources, Chapters, Aspect Ratio, Playback Stats.
        press(.down, 2)
        press(.select)
        XCTAssertTrue(place.hasPrefix("player.aspect."), place)
        for _ in 0..<5 where place != "player.aspect.1" { place < "player.aspect.1" ? press(.down) : press(.up) }
        press(.select)
        waitFor("Fill", timeout: 3) { self.value.contains("aspect=fill") }
        press(.up)
        press(.select)
        waitFor("Fit", timeout: 3) { self.value.contains("aspect=fit") }
        press(.menu)
        XCTAssertEqual(place, "player.options.2")
        press(.down)
        press(.select)
        waitFor("stats", timeout: 3) { self.value.contains("stats=on") }
        press(.select)
        waitFor("stats off", timeout: 3) { !self.value.contains("stats=on") }

        // Sync by Line on the addon subtitle: picking a line sets the offset.
        press(.menu)
        if place == "player.hidden" { press(.down) }
        for _ in 0..<6 where place != "player.button.tracks" { press(.left) }
        press(.select)
        for _ in 0..<6 where place != "player.subs.3" { place < "player.subs.3" ? press(.down) : press(.up) }
        press(.select)
        waitFor("the addon subtitle", timeout: 10) { self.value.contains("ext=uitest-subtitle") }
        press(.down)
        XCTAssertEqual(place, "player.subs.4")
        press(.select)
        XCTAssertEqual(place, "player.syncline.0")
        press(.down)
        XCTAssertEqual(place, "player.syncline.1")
        press(.select)
        waitFor("a subtitle offset", timeout: 3) { self.value.contains("subdelay=") }
        press(.up)
        press(.select)
        waitFor("the offset reset", timeout: 3) { !self.value.contains("subdelay=") }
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
    private var time: Int {
        value.split(separator: " ").first { $0.hasPrefix("t=") }.flatMap { Int($0.dropFirst(2)) } ?? 0
    }

    private func press(_ button: XCUIRemote.Button, _ count: Int = 1) {
        for _ in 0..<count {
            remote.press(button)
            Thread.sleep(forTimeInterval: 0.35)
        }
        // The readout follows the player at most once a second.
        Thread.sleep(forTimeInterval: 0.9)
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
