//
//  PlayerInfoFocusTests.swift
//  FlixorTVUITests
//
//  AetherEngine's one-way fall back to MPV and the Now Playing block in
//  Options, on generated stand-in media: run
//  `apps/tvos/scripts/player-standin.py serve` first (port 8801). The DEBUG
//  argument -stageAetherFailLoad makes AetherEngine fail before the first
//  frame; -stageAetherFailAt <s> makes it fail mid-playback. Tests are skipped
//  when the stand-in is not running.
//
//  The surface value says which engine plays (`engine=…`), `fallback=mpv`
//  after the fall back, and `info=<lines>` while Options is open.
//

import XCTest

final class PlayerInfoFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared
    private let base = "http://localhost:8801"

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    /// AetherEngine cannot start the title: MPV plays it, tracks switch, and Options says so.
    func testFallbackToMPVPlaysWithTracksAndInfo() throws {
        try openPlayer(["-playerBackend", "aether", "-stageAetherFailLoad",
                        "-stagePlayerURL", "\(base)/media/multi.mkv", "-stagePlayerSubtitle", "\(base)/subs/files/addon-en.srt"])
        XCTAssertTrue(value.contains("engine=mpv"), "Expected MPV after the fall back: \(value)")
        XCTAssertTrue(value.contains("fallback=mpv"), "Expected the fall back marker: \(value)")

        // Audio & Subtitles still works on MPV: pick the other audio track.
        waitFor("controls to hide", timeout: 8) { self.place == "player.hidden" }
        press(.down)
        waitFor("the button row", timeout: 3) { self.place == "player.button.tracks" }
        press(.select)
        waitFor("the tracks panel", timeout: 3) { self.place.hasPrefix("player.subs.") || self.place.hasPrefix("player.audio.") }
        if place.hasPrefix("player.subs.") { press(.left) }
        // The track not playing now (a remembered language may have picked either).
        let audioBefore = value.split(separator: " ").first { $0.hasPrefix("aid=") }.map(String.init) ?? ""
        let target = audioBefore.hasPrefix("aid=1") ? "player.audio.1" : "player.audio.0"
        for _ in 0..<3 where place != target { press(place < target ? .down : .up) }
        XCTAssertEqual(place, target, "Could not reach the other audio track: \(value)")
        press(.select)
        waitFor("another audio track", timeout: 5) { !self.value.contains(audioBefore) }

        // Options opens with the Now Playing block above its rows.
        press(.menu)
        waitFor("the button row", timeout: 3) { self.place.hasPrefix("player.button.") }
        while place != "player.button.options", place.hasPrefix("player.button.") { press(.right) }
        press(.select)
        waitFor("Options with Now Playing", timeout: 4) { self.place == "player.options.0" && !self.value.contains("info=0") }
        press(.menu)
        press(.menu)
        press(.menu)
        waitFor("the player to close", timeout: 5) { !self.place.hasPrefix("player.") }
    }

    /// A failure after playback started keeps AetherEngine (no engine switch).
    func testMidPlaybackFailureDoesNotSwitchEngines() throws {
        try openPlayer(["-playerBackend", "aether", "-stageAetherFailAt", "6", "-stagePlayerURL", "\(base)/media/multi.mkv"])
        XCTAssertTrue(value.contains("engine=aether"), "Expected AetherEngine: \(value)")
        waitFor("the error card", timeout: 20) { self.place.hasPrefix("player.error.") }
        XCTAssertTrue(value.contains("engine=aether"), "The engine changed after a mid-playback failure: \(value)")
        XCTAssertFalse(value.contains("fallback=mpv"), "Fell back after a mid-playback failure: \(value)")
        press(.menu)
        waitFor("the player to close", timeout: 5) { !self.place.hasPrefix("player.") }
    }

    /// Neither engine can start the source: one fall back, then the error card, no loop.
    func testDeadSourceEndsOnTheErrorCardAfterOneFallback() throws {
        try XCTSkipUnless(standinIsRunning, "Start apps/tvos/scripts/player-standin.py serve first")
        app.launchArguments = ["-playerBackend", "aether", "-stageAetherFailLoad", "-stagePlayerURL", "\(base)/media/gone.mkv"]
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("the error card", timeout: 60) { self.place.hasPrefix("player.error.") }
        XCTAssertTrue(value.contains("engine=mpv") && value.contains("fallback=mpv"), "Expected MPV after one fall back: \(value)")
        Thread.sleep(forTimeInterval: 6)
        XCTAssertTrue(place.hasPrefix("player.error."), "The error card did not stay: \(value)")
        press(.menu)
        waitFor("the player to close", timeout: 5) { !self.place.hasPrefix("player.") }
    }

    /// Options > Dolby Vision: the choice for this file reloads the title and is remembered.
    /// `-stageDolbyVisionDemo 7` offers a Profile 7 file's rows on the stand-in clip (which has no Dolby Vision).
    func testDolbyVisionChoiceForThisFile() throws {
        try openPlayer(["-playerBackend", "aether", "-stageDolbyVisionDemo", "7", "-stagePlayerURL", "\(base)/media/multi.mkv"])
        XCTAssertTrue(value.contains("engine=aether"), "Expected AetherEngine: \(value)")
        openOptions()
        XCTAssertEqual(place, "player.options.0", "Dolby Vision is the first row for an addon source")
        press(.select)
        waitFor("the Dolby Vision panel", timeout: 4) { self.place.hasPrefix("player.dolbyvision.") }
        // Whatever an earlier run left selected, Automatic is the top row.
        press(.up, 5)
        XCTAssertEqual(place, "player.dolbyvision.0")
        // Automatic, Dual-Layer, Curve Fold, Plain, HDR10 Only.
        press(.down, 5)
        XCTAssertEqual(place, "player.dolbyvision.4", "Five choices for a Profile 7 file: \(value)")
        press(.up, 2)
        XCTAssertEqual(place, "player.dolbyvision.2")
        press(.select)
        waitFor("the panel to close", timeout: 4) { !self.place.hasPrefix("player.dolbyvision.") }
        waitFor("playback after the reload", timeout: 40) { self.value.contains("state=playing") }
        XCTAssertTrue(value.contains("engine=aether"), "The reload changed engines: \(value)")

        // The panel opens on the remembered choice; put Automatic back.
        openOptions()
        press(.select)
        waitFor("the remembered choice", timeout: 4) { self.place == "player.dolbyvision.2" }
        press(.up, 2)
        XCTAssertEqual(place, "player.dolbyvision.0")
        press(.select)
        waitFor("playback after the second reload", timeout: 40) { !self.place.hasPrefix("player.dolbyvision.") && self.value.contains("state=playing") }
    }

    // MARK: Helpers

    private func openOptions() {
        waitFor("controls to hide", timeout: 12) { self.place == "player.hidden" }
        press(.down)
        waitFor("the button row", timeout: 3) { self.place.hasPrefix("player.button.") }
        while place != "player.button.options", place.hasPrefix("player.button.") { press(.right) }
        press(.select)
        waitFor("Options", timeout: 4) { self.place.hasPrefix("player.options.") }
    }

    private func openPlayer(_ arguments: [String]) throws {
        try XCTSkipUnless(standinIsRunning, "Start apps/tvos/scripts/player-standin.py serve first")
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("playback", timeout: 60) { self.place.hasPrefix("player.") && self.value.contains("state=playing") }
    }

    private var standinIsRunning: Bool {
        guard let url = URL(string: "\(base)/streams/manifest.json") else { return false }
        return (try? Data(contentsOf: url)) != nil
    }

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }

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
