//
//  PlayerThumbnailFocusTests.swift
//  FlixorTVUITests
//
//  Scrub thumbnails (StagePlayerThumbnails.swift) on generated stand-in media:
//  run `apps/tvos/scripts/player-standin.py serve` first (port 8801). While
//  scrubbing, the surface value carries `thumb=plex|engine|none|loading` and
//  `thumbt=<seconds of the picture shown>`. Skipped when the stand-in is not
//  running.
//

import XCTest

final class PlayerThumbnailFocusTests: XCTestCase {
    private var app: XCUIApplication!
    private var surface: XCUIElement { app.buttons["stage.surface"] }
    private let remote = XCUIRemote.shared
    private let base = "http://localhost:8801"

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication(bundleIdentifier: "xyz.flixor.tv")
    }

    /// AetherEngine: the picture comes from the engine, for the scrub target, and
    /// Menu drops the jump (and the picture) without moving playback.
    func testEngineThumbnailFollowsTheScrubTarget() throws {
        try openPlayer(["-playerBackend", "aether", "-stagePlayerURL", "\(base)/media/multi.mkv"])
        let before = time
        remote.press(.right)
        Thread.sleep(forTimeInterval: 0.3)
        remote.press(.right)
        waitFor("an engine thumbnail", timeout: 8) { self.place == "player.bar.scrub" && self.value.contains("thumb=engine") }
        let shown = thumbTime
        XCTAssertGreaterThan(shown, before + 5, value)
        // A further press moves the picture with the target.
        remote.press(.right)
        waitFor("the picture to follow", timeout: 8) { self.value.contains("thumb=engine") && self.thumbTime > shown }
        remote.press(.menu)
        Thread.sleep(forTimeInterval: 1.2)
        XCTAssertEqual(place, "player.bar", value)
        XCTAssertFalse(value.contains("thumb="), value)
        XCTAssertLessThan(time, before + 8, "Menu should drop the jump: \(value)")
    }

    /// mpv on an addon source has no thumbnail provider: the label shows alone.
    func testMPVAddonSourceShowsTheLabelOnly() throws {
        try openPlayer(["-playerBackend", "mpv", "-stagePlayerURL", "\(base)/media/multi.mkv"])
        remote.press(.right)
        waitFor("the scrub", timeout: 4) { self.place == "player.bar.scrub" }
        XCTAssertTrue(value.contains("thumb=none"), value)
        remote.press(.menu)
    }

    // MARK: Helpers

    private var standinIsRunning: Bool {
        guard let url = URL(string: "\(base)/streams/manifest.json") else { return false }
        let done = expectation(description: "stand-in")
        var ok = false
        URLSession.shared.dataTask(with: url) { _, response, _ in
            ok = (response as? HTTPURLResponse)?.statusCode == 200
            done.fulfill()
        }.resume()
        wait(for: [done], timeout: 3)
        return ok
    }

    private func openPlayer(_ arguments: [String]) throws {
        try XCTSkipUnless(standinIsRunning, "Start apps/tvos/scripts/player-standin.py serve first")
        app.launchArguments = arguments
        app.launch()
        XCTAssertTrue(surface.waitForExistence(timeout: 30), "The new shell did not appear")
        waitFor("playback", timeout: 40) { self.place.hasPrefix("player.") && self.value.contains("state=playing") && self.time >= 2 }
    }

    private var value: String { (surface.value as? String) ?? "" }
    private var place: String { value.split(separator: " ").first.map(String.init) ?? "" }
    private func number(_ key: String) -> Int {
        value.split(separator: " ").first { $0.hasPrefix("\(key)=") }.flatMap { Int($0.dropFirst(key.count + 1)) } ?? -1
    }
    private var time: Int { number("t") }
    private var thumbTime: Int { number("thumbt") }

    private func waitFor(_ what: String, timeout: TimeInterval, _ condition: @escaping () -> Bool) {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return }
            Thread.sleep(forTimeInterval: 0.25)
        }
        XCTFail("Timed out waiting for \(what). Surface value: \(value)")
    }
}
