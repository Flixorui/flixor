//
//  RemoteServer.swift
//  FlixorTVUITests
//
//  Drives the Apple TV simulator with the Siri Remote, on command.
//
//  `testServe` is not an assertion test: it stays running and executes commands
//  dropped into a folder on the host, one file per command, so a person or an
//  agent can step through the app and take screenshots without rebuilding.
//
//  Folder (FLIXOR_REMOTE_DIR, passed as TEST_RUNNER_FLIXOR_REMOTE_DIR):
//    in/<n>.cmd     one command, numbered from 1
//    out/<n>.done   written when it finished ("ok" or "error: ...")
//    shots/<name>.png, out/<name>.txt
//
//  Commands:
//    launch [arg ...]        (re)launch the app with launch arguments
//    terminate
//    press <button> [count]  up down left right select menu playpause home
//    hold <button> <seconds>
//    wait <seconds>
//    shot <name>             screenshot of the TV screen
//    focus <name>            writes the focused element's label and frame
//    tree <name>             writes the accessibility tree
//    quit                    ends the test
//
//  `scripts/tvremote.sh` on the host wraps this.
//

import XCTest

final class RemoteServer: XCTestCase {
    private let bundleId = "xyz.flixor.tv"
    private var app: XCUIApplication!
    private var dir: URL!

    override func setUp() {
        continueAfterFailure = true
        app = XCUIApplication(bundleIdentifier: bundleId)
        let path = ProcessInfo.processInfo.environment["FLIXOR_REMOTE_DIR"] ?? "/tmp/flixor-tvremote"
        dir = URL(fileURLWithPath: path, isDirectory: true)
        for sub in ["in", "out", "shots"] {
            try? FileManager.default.createDirectory(at: dir.appendingPathComponent(sub), withIntermediateDirectories: true)
        }
    }

    func testServe() throws {
        let idleLimit: TimeInterval = Double(ProcessInfo.processInfo.environment["FLIXOR_REMOTE_IDLE"] ?? "") ?? 3600
        var next = 1
        var lastActivity = Date()
        try? "ready".write(to: dir.appendingPathComponent("out/ready"), atomically: true, encoding: .utf8)

        while Date().timeIntervalSince(lastActivity) < idleLimit {
            let file = dir.appendingPathComponent("in/\(next).cmd")
            guard let text = try? String(contentsOf: file, encoding: .utf8) else {
                Thread.sleep(forTimeInterval: 0.1)
                continue
            }
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var result = "ok"
            do {
                if try run(line) == false {
                    try? result.write(to: dir.appendingPathComponent("out/\(next).done"), atomically: true, encoding: .utf8)
                    return
                }
            } catch {
                result = "error: \(error)"
            }
            try? result.write(to: dir.appendingPathComponent("out/\(next).done"), atomically: true, encoding: .utf8)
            next += 1
            lastActivity = Date()
        }
    }

    /// Returns false to stop serving.
    private func run(_ line: String) throws -> Bool {
        let parts = line.split(separator: " ").map(String.init)
        guard let command = parts.first else { return true }
        let args = Array(parts.dropFirst())
        switch command {
        case "launch":
            app.terminate()
            app.launchArguments = args
            app.launch()
        case "activate":
            app.activate()
        case "terminate":
            app.terminate()
        case "press":
            guard let button = button(args.first) else { throw RemoteError.bad(line) }
            let count = args.count > 1 ? Int(args[1]) ?? 1 : 1
            for _ in 0..<max(1, count) {
                XCUIRemote.shared.press(button)
                Thread.sleep(forTimeInterval: 0.18)
            }
        case "hold":
            guard let button = button(args.first), args.count > 1, let seconds = Double(args[1]) else { throw RemoteError.bad(line) }
            XCUIRemote.shared.press(button, forDuration: seconds)
        case "wait":
            Thread.sleep(forTimeInterval: Double(args.first ?? "1") ?? 1)
        case "shot":
            let name = args.first ?? "shot"
            let png = XCUIScreen.main.screenshot().pngRepresentation
            try png.write(to: dir.appendingPathComponent("shots/\(name).png"))
        case "focus":
            let name = args.first ?? "focus"
            let focused = app.descendants(matching: .any).matching(NSPredicate(format: "hasFocus == true"))
            var lines: [String] = []
            for index in 0..<min(focused.count, 6) {
                let element = focused.element(boundBy: index)
                lines.append("\(element.elementType.rawValue) id=\(element.identifier) label=\(element.label) frame=\(element.frame)")
            }
            try lines.joined(separator: "\n").write(to: dir.appendingPathComponent("out/\(name).txt"), atomically: true, encoding: .utf8)
        case "value":
            // Where the new UI says focus is (the root surface's accessibility value).
            let name = args.first ?? "value"
            let value = (app.buttons["stage.surface"].value as? String) ?? "no surface"
            try value.write(to: dir.appendingPathComponent("out/\(name).txt"), atomically: true, encoding: .utf8)
        case "tree":
            let name = args.first ?? "tree"
            try app.debugDescription.write(to: dir.appendingPathComponent("out/\(name).txt"), atomically: true, encoding: .utf8)
        case "quit":
            return false
        default:
            throw RemoteError.bad(line)
        }
        return true
    }

    private func button(_ name: String?) -> XCUIRemote.Button? {
        switch name?.lowercased() {
        case "up": return .up
        case "down": return .down
        case "left": return .left
        case "right": return .right
        case "select": return .select
        case "menu", "back": return .menu
        case "playpause", "play": return .playPause
        case "home": return .home
        default: return nil
        }
    }

    private enum RemoteError: Error { case bad(String) }
}
