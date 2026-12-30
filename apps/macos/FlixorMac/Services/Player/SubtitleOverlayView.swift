//
//  SubtitleOverlayView.swift
//  FlixorMac
//
//  All subtitles for AetherEngine, which publishes cues and draws none itself: plain
//  text in the viewer's style, ASS/SSA with its own styling (both through ASSRenderer),
//  and image subtitles (PGS, VobSub, DVB) where the disc placed them.
//

import AppKit
import FlixorAether

@MainActor
final class SubtitleOverlayView: NSView {
    /// The source time on screen now (cues are on the file's own timeline).
    var clock: () -> Double = { 0 }
    /// A text cue appeared: text and its times on the file's timeline.
    var onCueShown: ((_ text: String, _ start: Double, _ end: Double) -> Void)?

    /// Positive shows subtitles later.
    var delay: Double = 0 { didSet { refresh() } }
    var filterSDH = false {
        didSet {
            guard filterSDH != oldValue else { return }
            loadedEnds = [:]
            renderer.beginTrack(header: header)
            reloadText()
        }
    }
    var aspect: PlayerAspectMode = .fit { didSet { updateLayout() } }
    var zoom: Double = 1 { didSet { updateLayout() } }
    /// Height at the bottom that the player's controls cover.
    var raise: CGFloat = 0 { didSet { if raise != oldValue { placeLayers() } } }
    private var textFrame = CGRect.zero
    private var position = 100
    /// Displayed size of the video (pixel aspect applied).
    var videoSize: CGSize = .zero { didSet { if videoSize != oldValue { updateLayout() } } }
    /// Styled tracks can move, so they are drawn on every screen refresh while this is true.
    var isPlaying = false { didSet { updateTicking() } }

    private struct TextCue {
        let start: Double
        let end: Double
        let plain: String
    }

    private let renderer = ASSRenderer()
    private let textLayer = CALayer()
    private var imageLayers: [Int: CALayer] = [:]
    private var cues: [AetherSubtitleCue] = []
    private var textCues: [TextCue] = []
    private var imageCues: [(cue: AetherSubtitleCue, image: SubtitleImage)] = []
    private var header: String?
    private var isStyled: Bool { header != nil }
    /// End time of each cue libass has, by cue id.
    private var loadedEnds: [Int: Double] = [:]
    private var shownText: [Int] = []
    private var ticker: CADisplayLink?
    /// Raised by every change that empties the overlay, so a frame rendered before it is dropped.
    private var generation = 0

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        layer?.masksToBounds = true
        layer?.addSublayer(textLayer)
        textLayer.contentsGravity = .resize
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    // MARK: Input

    /// A track was selected (or none). `header` is the script header of an ASS/SSA track.
    func beginTrack(header: String?) {
        self.header = header
        clear()
        renderer.beginTrack(header: header)
    }

    func setCues(_ cues: [AetherSubtitleCue]) {
        self.cues = cues
        imageCues = cues.compactMap { cue in
            if case .image(let image) = cue.body { return (cue, image) } else { return nil }
        }
        reloadText()
    }

    func setFonts(_ fonts: [FontAttachment]) {
        renderer.setFonts(fonts.map { ($0.filename, $0.data) })
        drawText()
    }

    func setAppearance(_ appearance: SubtitleAppearance) {
        if position != appearance.position {
            position = appearance.position
            updateLayout()
        }
        renderer.setAppearance(appearance)
        drawText()
    }

    /// The player closed; nothing is drawn after this.
    func close() {
        clear()
        renderer.close()
    }

    private func clear() {
        generation += 1
        cues = []
        textCues = []
        loadedEnds = [:]
        imageCues = []
        shownText = []
        withoutAnimation {
            textLayer.contents = nil
            imageLayers.values.forEach { $0.removeFromSuperlayer() }
        }
        imageLayers = [:]
        updateTicking()
    }

    private func reloadText() {
        var plain: [TextCue] = []
        var styled: [ASSCue] = []
        var ends: [Int: Double] = [:]
        for cue in cues {
            guard let text = eventText(cue), !text.event.isEmpty else { continue }
            plain.append(TextCue(start: cue.startTime, end: cue.endTime, plain: text.shown))
            styled.append(ASSCue(start: cue.startTime, end: cue.endTime, text: text.event, isRawEvent: isStyled))
            ends[cue.id] = cue.endTime
        }
        // libass only takes additions: start over when a cue it has went away or changed.
        if loadedEnds.contains(where: { ends[$0.key] != $0.value }) { renderer.beginTrack(header: header) }
        loadedEnds = ends
        textCues = plain
        renderer.setCues(styled)
        updateTicking()
        refresh()
    }

    // MARK: Cue text

    /// What libass gets for a cue, and the readable text for the sync panel.
    private func eventText(_ cue: AetherSubtitleCue) -> (event: String, shown: String)? {
        switch cue.body {
        case .image:
            return nil
        case .text(let text) where isStyled:
            // ReadOrder,Layer,Style,Name,MarginL,MarginR,MarginV,Effect,Text
            let fields = text.split(separator: ",", maxSplits: 8, omittingEmptySubsequences: false)
            guard fields.count == 9 else { return nil }
            let line = filterSDH ? SDHText.cleanASS(String(fields[8])) : String(fields[8])
            guard !line.isEmpty else { return nil }
            return (fields[0..<8].joined(separator: ",") + "," + line, Self.readable(line))
        case .text(let text):
            let line = filterSDH ? SDHText.clean(text) : text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !line.isEmpty else { return nil }
            return (Self.placement(cue) + Self.escaped(line), line)
        case .richText(let runs):
            let whole = runs.map(\.text).joined()
            if filterSDH {
                let line = SDHText.clean(whole)
                if line.isEmpty { return nil }
                if line != whole.trimmingCharacters(in: .whitespacesAndNewlines) { return (Self.placement(cue) + Self.escaped(line), line) }
            }
            return (Self.placement(cue) + runs.map(Self.tagged).joined(), whole.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    /// An ASS line without its tags. Drawings (\p1) have nothing to read.
    private static func readable(_ line: String) -> String {
        if line.range(of: #"\\p[1-9]"#, options: .regularExpression) != nil { return "" }
        return line.replacingOccurrences(of: #"\{[^}]*\}"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\\[Nn]"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: "\\h", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func placement(_ cue: AetherSubtitleCue) -> String {
        guard let alignment = cue.placement?.alignment, (1...9).contains(alignment), alignment != 2 else { return "" }
        return "{\\an\(alignment)}"
    }

    private static func tagged(_ run: SubtitleTextRun) -> String {
        var tags = ""
        if run.isBold { tags += "\\b1" }
        if run.isItalic { tags += "\\i1" }
        if run.isUnderlined { tags += "\\u1" }
        if run.isStruckThrough { tags += "\\s1" }
        if let color = run.color { tags += String(format: "\\c&H%02X%02X%02X&", color.b, color.g, color.r) }
        return tags.isEmpty ? escaped(run.text) : "{\(tags)}\(escaped(run.text)){\\r}"
    }

    /// Text that libass must not read as tags.
    private static func escaped(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\u{2060}")
            .replacingOccurrences(of: "{", with: "\\{")
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "\\N")
    }

    // MARK: Layout

    override func layout() {
        super.layout()
        updateLayout()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateLayout()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        ticker?.invalidate()
        ticker = nil
        updateLayout()
        updateTicking()
    }

    private var scale: CGFloat { window?.backingScaleFactor ?? 2 }

    /// Where the picture lands in the view for the current aspect mode.
    private var pictureRect: CGRect {
        guard videoSize.width > 0, videoSize.height > 0, bounds.width > 0, bounds.height > 0, aspect != .stretch else { return bounds }
        let fit = min(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let fill = max(bounds.width / videoSize.width, bounds.height / videoSize.height)
        let factor = aspect == .fill ? fill : (aspect == .zoom ? fit * zoom : fit)
        let size = CGSize(width: videoSize.width * factor, height: videoSize.height * factor)
        return CGRect(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2, width: size.width, height: size.height)
    }

    private func updateLayout() {
        let scale = scale
        let picture = pictureRect
        renderer.setLayout(ASSRenderer.Layout(
            frame: CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded()),
            picture: CGRect(x: (picture.minX * scale).rounded(), y: (picture.minY * scale).rounded(),
                            width: (picture.width * scale).rounded(), height: (picture.height * scale).rounded()),
            video: videoSize
        ))
        placeLayers()
        drawText()
    }

    private func placeLayers() {
        withoutAnimation {
            textLayer.frame = raised(textFrame)
            for (id, layer) in imageLayers {
                if let entry = imageCues.first(where: { $0.cue.id == id }) { layer.frame = raised(frame(of: entry.image)) }
            }
        }
    }

    /// Lines at the bottom move up over the controls; anything taller or higher up stays.
    private func raised(_ frame: CGRect) -> CGRect {
        guard raise > 0, frame.midY > bounds.midY, frame.minY > raise else { return frame }
        return frame.offsetBy(dx: 0, dy: -max(0, frame.maxY - (bounds.height - raise)))
    }

    /// Image subtitles say where they go relative to their canvas, which spans the picture's width.
    private func frame(of image: SubtitleImage) -> CGRect {
        let picture = pictureRect
        var canvas = picture
        if image.canvasSize.width > 0, image.canvasSize.height > 0, aspect != .stretch {
            canvas.size.height = picture.width * image.canvasSize.height / image.canvasSize.width
            canvas.origin.y = picture.midY - canvas.height / 2
        }
        var frame = CGRect(x: canvas.minX + image.position.minX * canvas.width, y: canvas.minY + image.position.minY * canvas.height,
                           width: image.position.width * canvas.width, height: image.position.height * canvas.height)
        // The viewer's position moves the lines at the bottom, not signs further up.
        if image.position.midY > 0.5 { frame.origin.y -= Double(100 - position) / 100 * canvas.height }
        // A disc's canvas can be taller than a cropped picture; keep its lines on screen.
        frame.origin.y = max(0, min(frame.minY, bounds.height - frame.height))
        return frame
    }

    // MARK: Drawing

    private func updateTicking() {
        let wanted = isPlaying && window != nil && !cues.isEmpty
        if wanted, ticker == nil {
            let link = displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            ticker = link
        } else if !wanted, let link = ticker {
            link.invalidate()
            ticker = nil
        }
    }

    @objc private func tick() { refresh() }

    /// Shows what belongs on screen now.
    func refresh() {
        let time = clock() - delay
        showImages(at: time)

        var now: [Int] = []
        for (index, cue) in textCues.enumerated() where cue.start <= time && time < cue.end { now.append(index) }
        let changed = now != shownText
        if changed {
            let new = now.filter { !shownText.contains($0) }
            shownText = now
            if let last = new.last(where: { !textCues[$0].plain.isEmpty }) { onCueShown?(textCues[last].plain, textCues[last].start, textCues[last].end) }
        }
        // Plain text only changes with the cue; styled lines may move or fade.
        if changed || (isStyled && !now.isEmpty) { drawText() }
    }

    private func drawText() {
        guard !textCues.isEmpty else { return }
        let generation = generation
        renderer.render(at: clock() - delay) { [weak self] frame in
            MainActor.assumeIsolated {
                guard let self, generation == self.generation else { return }
                let scale = self.scale
                self.withoutAnimation {
                    self.textLayer.contents = frame.image
                    self.textFrame = CGRect(x: frame.rect.minX / scale, y: frame.rect.minY / scale,
                                            width: frame.rect.width / scale, height: frame.rect.height / scale)
                    self.textLayer.frame = self.raised(self.textFrame)
                }
            }
        }
    }

    private func showImages(at time: Double) {
        guard !imageCues.isEmpty || !imageLayers.isEmpty else { return }
        let now = imageCues.filter { $0.cue.startTime <= time && time < $0.cue.endTime }
        let ids = Set(now.map(\.cue.id))
        guard ids != Set(imageLayers.keys) else { return }
        withoutAnimation {
            for (id, layer) in imageLayers where !ids.contains(id) {
                layer.removeFromSuperlayer()
                imageLayers[id] = nil
            }
            for entry in now where imageLayers[entry.cue.id] == nil {
                let layer = CALayer()
                layer.contents = entry.image.cgImage
                layer.frame = raised(frame(of: entry.image))
                self.layer?.addSublayer(layer)
                imageLayers[entry.cue.id] = layer
            }
        }
    }

    private func withoutAnimation(_ body: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        body()
        CATransaction.commit()
    }

    /// For tests: what is on screen.
    var debugSummary: String {
        let box = textLayer.contents == nil ? "none" : "\(Int(textLayer.frame.width))x\(Int(textLayer.frame.height))@\(Int(textLayer.frame.minX)),\(Int(textLayer.frame.minY))"
        return "cues=\(cues.count) next=\(cues.first { $0.startTime > clock() }?.startTime ?? -1) styled=\(isStyled) text=\(shownText.map { textCues[$0].plain }) drawn=\(box) images=\(imageLayers.values.map { "\($0.frame.integral)" })"
    }
}

/// Takes hearing-impaired notes out of subtitle text: [MUSIC], (laughs), ♪ lines and SPEAKER: labels.
enum SDHText {
    private static let patterns = [
        #"\[[^\]]*\]"#, #"\([^)]*\)"#, #"(?m)^\s*[-–]?\s*[A-Z][A-Z0-9 .'’-]{1,30}:\s*"#, #"(?m)^\s*♪.*♪?\s*$"#,
    ].map { try! NSRegularExpression(pattern: $0) }

    static func clean(_ text: String) -> String {
        strip(text).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && $0 != "-" }.joined(separator: "\n")
    }

    /// The text of an ASS line, leaving its {override tags} alone. "" when no text is left.
    static func cleanASS(_ line: String) -> String {
        var result = "", text = "", hasText = false
        func flush() {
            let kept = strip(text.replacingOccurrences(of: "\\N", with: "\n")).replacingOccurrences(of: "\n", with: "\\N")
            if !kept.replacingOccurrences(of: "\\N", with: "").trimmingCharacters(in: .whitespaces).isEmpty { hasText = true }
            result += kept
            text = ""
        }
        var inTags = false
        for character in line {
            if character == "{", !inTags { flush(); inTags = true }
            if inTags { result.append(character) } else { text.append(character) }
            if character == "}" { inTags = false }
        }
        flush()
        return hasText ? result : ""
    }

    private static func strip(_ text: String) -> String {
        patterns.reduce(text) { text, pattern in
            pattern.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "")
        }
    }
}
