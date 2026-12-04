//
//  StageLetterbox.swift
//  FlixorTV
//
//  Finds black bars baked into a trailer (a 2.39:1 film inside a 16:9 upload)
//  so the stage and the Details hero can zoom past them. The detector and the
//  tracker are the Mac's, copied from Services/Trailers/TrailerPlayer.swift
//  (that file is the Mac's own player and is not shared): keep them in step.
//

import CoreGraphics
import CoreVideo
import Foundation

// MARK: - Letterbox detection

/// Finds black bars baked into a video frame (a 2.39:1 film inside a 16:9
/// upload). Same rules as Nuvio's LetterboxDetector: a row is dark when at
/// most 3% of its sampled pixels are brighter than luma 40.
enum LetterboxDetector {
    static let sampleIntervalNanos: UInt64 = 400_000_000
    /// Only sample during the first 20% of the trailer.
    static let sampleWindowFraction = 0.2

    private static let sampleColumns = 64
    private static let sampleRows = 120
    private static let darkLuma = 40
    private static let brightPixelTolerance = 0.03
    private static let minBarFraction = 0.03
    private static let maxBarFraction = 0.2
    private static let edgePadding = 0.01

    /// Bar height as a fraction of the frame (0 = no bars), or nil when the
    /// frame can't tell (all dark, or bars too large to be letterboxing).
    static func detectBar(in buffer: CVPixelBuffer) -> Double? {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return nil }
        let width = CVPixelBufferGetWidth(buffer)
        let height = CVPixelBufferGetHeight(buffer)
        let bytesPerRow = CVPixelBufferGetBytesPerRow(buffer)
        guard width > 0, height > 0 else { return nil }
        let pixels = base.assumingMemoryBound(to: UInt8.self)
        let allowedBright = Int(Double(sampleColumns) * brightPixelTolerance)

        func isDark(_ row: Int) -> Bool {
            let y = min(height - 1, row * height / sampleRows)
            let rowStart = pixels + y * bytesPerRow
            var bright = 0
            for column in 0..<sampleColumns {
                let x = min(width - 1, column * width / sampleColumns + width / (sampleColumns * 2))
                let pixel = rowStart + x * 4
                let luma = (Int(pixel[2]) * 299 + Int(pixel[1]) * 587 + Int(pixel[0]) * 114) / 1000
                if luma > darkLuma {
                    bright += 1
                    if bright > allowedBright { return false }
                }
            }
            return true
        }

        guard let top = (0..<sampleRows).first(where: { !isDark($0) }),
              let bottom = (0..<sampleRows).reversed().first(where: { !isDark($0) }) else { return nil }
        let bar = Double(min(top, sampleRows - 1 - bottom)) / Double(sampleRows)
        if bar > maxBarFraction { return nil }
        if bar < minBarFraction { return 0 }
        return bar + edgePadding
    }

    static func zoom(for bar: Double) -> CGFloat {
        bar <= 0 ? 1 : CGFloat(1 / (1 - 2 * bar))
    }
}

/// Accepts a bar size once it has been seen in 4 samples in a row (within
/// 1.5%), so a dark scene or a title card doesn't trigger a zoom.
struct LetterboxTracker {
    private static let stableSamples = 4
    private static let stableTolerance = 0.015

    private var streakBar: Double?
    private var streak = 0

    /// The zoom to apply once the bar is stable and non-zero.
    mutating func onSample(_ bar: Double) -> CGFloat? {
        if let current = streakBar, abs(bar - current) <= Self.stableTolerance {
            streak += 1
            streakBar = min(current, bar)
        } else {
            streak = 1
            streakBar = bar
        }
        guard streak >= Self.stableSamples, let stable = streakBar, stable > 0 else { return nil }
        return LetterboxDetector.zoom(for: stable)
    }
}
