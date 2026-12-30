//
//  ASSRenderer.swift
//  FlixorMac
//
//  Draws text subtitles with libass, the library mpv uses, so plain text keeps the look
//  chosen in Settings and ASS/SSA tracks keep their own styles, positions and effects.
//  AetherEngine only hands over cues; SubtitleOverlayView shows what this renders.
//

import AppKit
import Libass

/// One text cue for `ASSRenderer`.
struct ASSCue {
    let start: Double
    let end: Double
    /// Raw ASS event fields ("ReadOrder,Layer,Style,…,Text"), or just the text with
    /// override tags for tracks that carry no styles of their own.
    let text: String
    let isRawEvent: Bool

    fileprivate var key: String { "\(Int(start * 1000)) \(Int(end * 1000)) \(text)" }
}

/// Everything libass runs on `queue`, one frame at a time.
final class ASSRenderer: @unchecked Sendable {
    struct Layout: Equatable {
        /// Size of the overlay in pixels.
        var frame: CGSize = .zero
        /// Where the picture is inside the overlay, in pixels from the top left.
        var picture: CGRect = .zero
        /// The video's own size.
        var video: CGSize = .zero
    }

    struct Frame {
        /// nil clears the overlay.
        let image: CGImage?
        /// In pixels from the top left of the overlay.
        let rect: CGRect
    }

    private let queue = DispatchQueue(label: "com.flixor.mac.subtitles", qos: .userInteractive)
    private var library: OpaquePointer?
    private var renderer: OpaquePointer?
    private var track: UnsafeMutablePointer<ASS_Track>?

    private var layout = Layout()
    private var appearance = SubtitleAppearance.fromDefaults()
    /// Header of a styled track, nil for plain text.
    private var header: String?
    private var cues: [ASSCue] = []
    private var loadedKeys: Set<String> = []
    private var readOrder = 0
    private var needsTrack = true
    private var needsRedraw = true

    private let busyLock = NSLock()
    private var isBusy = false

    init() {
        library = ass_library_init()
        guard let library else { return }
        ass_set_extract_fonts(library, 1)
        // libass prints to stderr by default.
        ass_set_message_cb(library, { _, _, _, _ in }, nil)
        renderer = ass_renderer_init(library)
        queue.async { self.reloadFonts() }
    }

    deinit { free() }

    /// Gives libass's memory (about 4 MB) back. SwiftUI can keep a closed player around for long after.
    func close() {
        queue.async { self.free() }
    }

    private func free() {
        if let track { ass_free_track(track) }
        if let renderer { ass_renderer_done(renderer) }
        if let library { ass_library_done(library) }
        track = nil
        renderer = nil
        library = nil
    }

    // MARK: Input (any thread)

    /// Starts a track. `header` is the script header of a styled track, nil for plain text.
    func beginTrack(header: String?) {
        queue.async {
            self.header = header
            self.cues = []
            self.needsTrack = true
        }
    }

    /// The cues known so far. Ones already loaded are kept, so a growing list is cheap.
    func setCues(_ cues: [ASSCue]) {
        queue.async {
            self.cues = cues
            self.loadCues()
        }
    }

    /// Fonts attached to the file.
    func setFonts(_ fonts: [(name: String, data: Data)]) {
        queue.async {
            guard let library = self.library else { return }
            ass_clear_fonts(library)
            for font in fonts {
                font.data.withUnsafeBytes { bytes in
                    ass_add_font(library, font.name, bytes.bindMemory(to: CChar.self).baseAddress, Int32(bytes.count))
                }
            }
            self.reloadFonts()
        }
    }

    func setAppearance(_ appearance: SubtitleAppearance) {
        queue.async {
            guard appearance != self.appearance else { return }
            self.appearance = appearance
            self.needsTrack = true
        }
    }

    func setLayout(_ layout: Layout) {
        queue.async {
            guard layout != self.layout else { return }
            // Plain text is laid out in the window's shape, so its script depends on it.
            self.needsTrack = self.needsTrack || (self.header == nil && layout.frame != self.layout.frame)
            self.layout = layout
            self.needsRedraw = true
        }
    }

    /// Renders the subtitles at `seconds`. `completion` runs on the main thread, and only
    /// when the picture changed. A call while one is running is dropped.
    func render(at seconds: Double, completion: @escaping (Frame) -> Void) {
        busyLock.lock()
        defer { busyLock.unlock() }
        guard !isBusy else { return }
        isBusy = true
        queue.async {
            let frame = self.draw(at: seconds)
            self.busyLock.lock()
            self.isBusy = false
            self.busyLock.unlock()
            if let frame { DispatchQueue.main.async { completion(frame) } }
        }
    }

    // MARK: libass (queue only)

    private func reloadFonts() {
        guard let renderer else { return }
        ass_set_fonts(renderer, nil, "sans-serif", Int32(ASS_FONTPROVIDER_AUTODETECT.rawValue), nil, 1)
        needsRedraw = true
    }

    private func makeTrack() {
        guard let library else { return }
        if let track { ass_free_track(track) }
        track = ass_new_track(library)
        needsTrack = false
        needsRedraw = true
        loadedKeys = []
        readOrder = 0
        guard let track else { return }
        let script = header ?? Self.plainHeader(appearance, frame: layout.frame)
        script.withCString { ass_process_codec_private(track, $0, Int32(strlen($0))) }
        loadCues()
    }

    private func loadCues() {
        guard let track, !needsTrack else { return }
        for cue in cues {
            guard loadedKeys.insert(cue.key).inserted else { continue }
            // ReadOrder must be unique: libass drops repeats, and many files number every line 0.
            let fields = cue.isRawEvent
                ? String(cue.text.drop { $0 != "," }.dropFirst())
                : "0,Default,,0,0,0,,\(cue.text)"
            let event = "\(readOrder),\(fields)"
            readOrder += 1
            event.withCString {
                ass_process_chunk(track, $0, Int32(strlen($0)), Int64(cue.start * 1000), Int64(max(0, cue.end - cue.start) * 1000))
            }
            needsRedraw = true
        }
    }

    private func draw(at seconds: Double) -> Frame? {
        guard let renderer, layout.frame.width >= 1, layout.frame.height >= 1 else { return nil }
        if needsTrack { makeTrack() }
        guard let track else { return nil }

        let frame = layout.frame
        ass_set_frame_size(renderer, Int32(frame.width), Int32(frame.height))
        if header == nil {
            // Plain text uses the whole window, black bars included (as mpv does).
            ass_set_storage_size(renderer, 0, 0)
            ass_set_margins(renderer, 0, 0, 0, 0)
        } else {
            let picture = layout.picture
            ass_set_storage_size(renderer, Int32(layout.video.width), Int32(layout.video.height))
            ass_set_margins(renderer, Int32(picture.minY), Int32(frame.height - picture.maxY),
                            Int32(picture.minX), Int32(frame.width - picture.maxX))
        }
        ass_set_line_position(renderer, Double(100 - min(150, max(0, appearance.position))))

        var change: Int32 = 0
        let images = ass_render_frame(renderer, track, Int64(seconds * 1000), &change)
        guard change != 0 || needsRedraw else { return nil }
        needsRedraw = false
        return Self.compose(images, in: frame)
    }

    /// Blends libass's coverage maps into one premultiplied image covering only what is drawn.
    private static func compose(_ first: UnsafeMutablePointer<ASS_Image>?, in frame: CGSize) -> Frame {
        let limits = CGRect(origin: .zero, size: frame)
        var bounds = CGRect.null
        var next = first
        while let image = next?.pointee {
            if image.w > 0, image.h > 0, image.color & 0xFF != 0xFF {
                bounds = bounds.union(CGRect(x: Int(image.dst_x), y: Int(image.dst_y), width: Int(image.w), height: Int(image.h)))
            }
            next = image.next
        }
        bounds = bounds.intersection(limits)
        guard !bounds.isNull, bounds.width >= 1, bounds.height >= 1 else { return Frame(image: nil, rect: .zero) }

        let width = Int(bounds.width), height = Int(bounds.height)
        let originX = Int(bounds.minX), originY = Int(bounds.minY)
        let count = width * height * 4
        let pixels = UnsafeMutablePointer<UInt8>.allocate(capacity: count)
        pixels.initialize(repeating: 0, count: count)

        next = first
        while let image = next?.pointee {
            defer { next = image.next }
            let alpha = 255 - UInt32(image.color & 0xFF)
            guard alpha > 0, let bitmap = image.bitmap else { continue }
            let red = (image.color >> 24) & 0xFF, green = (image.color >> 16) & 0xFF, blue = (image.color >> 8) & 0xFF
            let left = Int(image.dst_x) - originX, top = Int(image.dst_y) - originY
            let columns = max(0, -left)..<max(max(0, -left), min(Int(image.w), width - left))
            let rows = max(0, -top)..<max(max(0, -top), min(Int(image.h), height - top))
            for row in rows {
                let source = bitmap + row * Int(image.stride)
                var target = pixels + ((top + row) * width + left + columns.lowerBound) * 4
                for column in columns {
                    let coverage = UInt32(source[column]) * alpha / 255
                    if coverage > 0 {
                        let keep = 255 - coverage
                        target[0] = UInt8((red * coverage + UInt32(target[0]) * keep) / 255)
                        target[1] = UInt8((green * coverage + UInt32(target[1]) * keep) / 255)
                        target[2] = UInt8((blue * coverage + UInt32(target[2]) * keep) / 255)
                        target[3] = UInt8(min(255, coverage + UInt32(target[3]) * keep / 255))
                    }
                    target += 4
                }
            }
        }

        let provider = CGDataProvider(dataInfo: nil, data: pixels, size: count) { _, data, _ in
            data.assumingMemoryBound(to: UInt8.self).deallocate()
        }
        guard let provider else { pixels.deallocate(); return Frame(image: nil, rect: .zero) }
        let image = CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        )
        return Frame(image: image, rect: bounds)
    }

    // MARK: Plain text style

    /// A script with the viewer's subtitle style. Sizes are for a 720-line window, as mpv's are.
    private static func plainHeader(_ look: SubtitleAppearance, frame: CGSize) -> String {
        let shape = frame.height > 0 ? frame.width / frame.height : 16 / 9
        let font = look.fontName.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: "")
        let hasBox = look.backgroundOpacity > 0
        let style = [
            "Default", font.isEmpty ? "sans-serif" : font, "\(look.fontSize)",
            color(look.textColor), color(look.textColor), color(look.borderColor), color(look.backgroundColor, opacity: look.backgroundOpacity),
            look.bold ? "-1" : "0", "0", "0", "0", "100", "100", "0", "0",
            hasBox ? "4" : "1", String(format: "%.2f", max(0, look.borderSize)), "0", "2", "19", "19", "34", "1",
        ].joined(separator: ",")
        return """
        [Script Info]
        ScriptType: v4.00+
        PlayResX: \(Int((720 * shape).rounded()))
        PlayResY: 720
        ScaledBorderAndShadow: yes
        WrapStyle: 0

        [V4+ Styles]
        Format: Name, Fontname, Fontsize, PrimaryColour, SecondaryColour, OutlineColour, BackColour, Bold, Italic, Underline, StrikeOut, ScaleX, ScaleY, Spacing, Angle, BorderStyle, Outline, Shadow, Alignment, MarginL, MarginR, MarginV, Encoding
        Style: \(style)

        [Events]
        Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text

        """
    }

    /// "#RRGGBB" as ASS writes it: &HAABBGGRR, where AA is transparency.
    private static func color(_ hex: String, opacity: Double = 1) -> String {
        let digits = String(hex.filter(\.isHexDigit).suffix(6))
        let value = digits.count == 6 ? UInt32(digits, radix: 16) ?? 0xFFFFFF : 0xFFFFFF
        let transparency = UInt32(((1 - min(1, max(0, opacity))) * 255).rounded())
        return String(format: "&H%02X%02X%02X%02X", transparency, value & 0xFF, (value >> 8) & 0xFF, (value >> 16) & 0xFF)
    }
}
