//
//  AetherPlaybackEngine+Info.swift
//  FlixorMac
//
//  What AetherEngine reports about the playing title (PlaybackFacts), why a title didn't play,
//  and the Dolby Vision choices of a single file. The Apple TV app does the same in
//  StageAetherEngine.swift.
//

import AppKit
import FlixorAether

extension AetherPlaybackEngine {
    // MARK: - Failures

    /// `message` must hold no tokens.
    static func failure(_ info: PlaybackErrorInfo?, message: String) -> PlaybackFailure {
        guard let info else {
            return PlaybackFailure(message: String(localized: "AetherEngine couldn’t play this title. \(plain(message))"), isFormat: true)
        }
        func problem(_ text: String) -> PlaybackFailure { PlaybackFailure(message: text, isFormat: false) }
        switch info.kind {
        case .sourceRefused:
            return problem(String(localized: "The server refused the file (error \(info.underlyingCode ?? 0))."))
        case .sourceRateLimited:
            return problem(String(localized: "The server is limiting requests. Wait a minute and try again."))
        case .sourceCertificateRejected:
            return problem(String(localized: "The server’s certificate isn’t trusted."))
        case .liveSourceUnavailable, .vodSourceFailed, .liveReloadNeverReady:
            var lost = problem(String(localized: "The connection to the server was lost. Check your connection and try again."))
            lost.isUnclear = info.kind != .vodSourceFailed
            return lost
        case .encryptedWithoutKey, .decryptionFailed:
            return problem(String(localized: "This file is copy-protected and can’t be played."))
        case .storageExhausted:
            return problem(String(localized: "This Mac’s disk is too full to play this title."))
        case .audioSessionFailed, .airPlayReceiverRefused:
            return problem(String(localized: "The sound output couldn’t be opened. Choose another one in Control Center and try again."))
        case .sourceOpenFailed where !isUnreadableFile(info):
            return problem(String(localized: "The file couldn’t be reached. Check your connection and try again."))
        default:
            return PlaybackFailure(message: String(localized: "AetherEngine can’t play this file. \(plain(message))"), isFormat: true)
        }
    }

    /// The file was read but not understood, rather than out of reach.
    private static func isUnreadableFile(_ info: PlaybackErrorInfo) -> Bool {
        if let code = info.ffmpegErrorCode {
            // FFmpeg's own errors are large negative numbers, the system's small ones. These are HTTP's.
            let http = [-808465656, -825242872, -858797304, -875574520, -959591672, -1482175736, -1482175992]
            return code < -100_000 && !http.contains(code)
        }
        return info.underlyingDomain != NSURLErrorDomain && info.underlyingDomain != NSPOSIXErrorDomain
    }

    /// Without addresses.
    private static func plain(_ message: String) -> String {
        message.replacingOccurrences(of: #"\w+://\S+"#, with: "…", options: .regularExpression)
    }

    // MARK: - Facts

    func fetchPlaybackFacts(_ completion: @escaping (PlaybackFacts) -> Void) {
        completion(playbackFacts())
        readDolbyVisionContents()
    }

    private func playbackFacts() -> PlaybackFacts {
        var facts = PlaybackFacts()
        guard let engine, isLoaded else { return facts }
        facts.videoCodec = PlaybackFormat.codec(engine.sourceVideoCodecName)
        facts.videoProfile = engine.sourceVideoStreamFormat?.profile
        facts.bitDepth = engine.sourceVideoStreamFormat?.bitDepth
        facts.frameRate = engine.sourceVideoFrameRate
        if engine.sourceVideoWidth > 0 {
            facts.width = Int(engine.sourceVideoWidth)
            facts.height = Int(engine.sourceVideoHeight)
            addPicture(engine, to: &facts)
        } else if let item = engine.currentAVPlayerItem, item.presentationSize.width > 0 {
            // A stream Apple's player opened itself tells its size and frame rate, not its codec.
            facts.width = Int(item.presentationSize.width)
            facts.height = Int(item.presentationSize.height)
            facts.frameRate = item.tracks.compactMap { $0.currentVideoFrameRate > 0 ? Double($0.currentVideoFrameRate).rounded() : nil }.max()
        }
        if let live = engine.liveTelemetry, let rate = live.averageBitrateMbps ?? live.instantBitrateMbps, rate > 0 {
            facts.videoBitrate = rate * 1_000_000
        } else if let event = engine.currentAVPlayerItem?.accessLog()?.events.last, event.indicatedBitrate > 0 {
            // A stream Apple's player opened itself (Plex): the version it plays.
            facts.videoBitrate = event.indicatedBitrate
        } else if engine.sourceVideoBitrate > 0 {
            facts.videoBitrate = Double(engine.sourceVideoBitrate)
        }
        addSound(engine, to: &facts)
        return facts
    }

    private func addPicture(_ engine: AetherEngine, to facts: inout PlaybackFacts) {
        let source = Self.range(engine.sourceVideoFormat), shown = Self.range(engine.videoFormat)
        facts.range = source
        if source == .dolbyVision, let profile = engine.sourceDVProfile {
            var text = "\(profile)"
            if profile == 8, let compatibility = engine.sourceDVBLCompatID, compatibility > 0 { text = "8.\(compatibility)" }
            if profile == 7, options.dolbyVisionHandling != .baseLayerOnly {
                // A MEL title's second layer is empty: 8.1 is the whole picture.
                let isMEL = DualLayerNote.isMEL || dolbyVisionContents?.layer == .mel
                switch profile7Route {
                #if FLIXOR_LIVE_TV
                case .dualLayer: text = "7 (both layers composed)"
                #endif
                case _ where isMEL: text = String(localized: "7 → 8.1 (MEL, nothing lost)")
                case .curveFold: text = String(localized: "7 → 8.1 (curve fold)")
                default: text = String(localized: "7 → 8.1 (enhancement layer dropped)")
                }
            }
            facts.dolbyVisionProfile = text
            facts.dolbyVisionNote = dolbyVisionNote(profile: profile)
        }
        guard source.isHDR else { return }
        let hdrScreen = (videoView?.window?.screen ?? .main)?.maximumPotentialExtendedDynamicRangeColorComponentValue ?? 1 > 1
        if !UserDefaults.standard.hdrEnabled, Self.canTurnOffHDR {
            facts.display = String(localized: "Shown in SDR (HDR is off in Settings)")
        } else if !hdrScreen || !shown.isHDR {
            facts.display = String(localized: "Shown in SDR (this display can’t show \(source.name))")
        } else {
            facts.display = shown == source ? String(localized: "Shown in \(shown.name)") : String(localized: "Shown in \(shown.name) (base layer)")
        }
    }

    private func addSound(_ engine: AetherEngine, to facts: inout PlaybackFacts) {
        let track = engine.audioTracks.first { $0.id == engine.activeAudioTrackIndex }
        let channels = track?.channels ?? 0
        if let track {
            facts.audioCodec = PlaybackFormat.codec(track.codec)
            facts.audioChannels = channels > 0 ? channels : nil
            facts.audioObjects = track.isAtmos ? "Atmos" : track.isDTSX ? "DTS:X" : nil
        }
        let layout = PlaybackFormat.layout(channels) ?? String(localized: "multichannel")
        let heights = facts.audioObjects.map { String(localized: " (no \($0) heights)") } ?? ""
        switch engine.audioDelivery {
        case .streamCopy:
            facts.audioDelivery = facts.audioObjects.map { String(localized: "Passed through as \($0 == "Atmos" ? "Dolby Atmos" : $0)") }
                ?? String(localized: "Passed through unchanged (\(facts.audioCodec ?? "bitstream") \(layout))")
        case .bridged:
            if let objects = engine.liveTelemetry?.objectAudio {
                facts.audioDelivery = String(localized: "Decoded to \(objects.layout.rawValue) PCM (\(facts.audioObjects ?? "object") heights)")
            } else if engine.videoRoute == .software {
                facts.audioDelivery = String(localized: "Decoded to \(layout) PCM") + heights
            } else if options.audioBridgeMode == .lossless || channels <= 2 {
                facts.audioDelivery = String(localized: "Lossless \(layout) PCM") + heights
            } else {
                facts.audioDelivery = String(localized: "Converted to E-AC-3 5.1") + heights
            }
        case .decoded: facts.audioDelivery = String(localized: "Decoded to \(layout) PCM")
        case .playerManaged: facts.audioDelivery = String(localized: "Handled by Apple’s player")
        case .droppedNoPipeline: facts.audioDelivery = String(localized: "No sound: this track can’t be played")
        case .noAudioInSource: facts.audioDelivery = String(localized: "No audio in this file")
        default: break
        }
    }

    private static func range(_ format: VideoFormat) -> VideoDynamicRange {
        switch format {
        case .sdr: return .sdr
        case .hdr10: return .hdr10
        case .hdr10Plus: return .hdr10Plus
        case .dolbyVision: return .dolbyVision
        case .hlg: return .hlg
        }
    }

    // MARK: - Dolby Vision

    /// How a Profile 7 file is being played; nil for others.
    private var profile7Route: DolbyVisionP7Mode? {
        guard let engine, isLoaded, engine.sourceDVProfile == 7 else { return nil }
        #if FLIXOR_LIVE_TV
        if engine.videoRoute == .software, options.preferDualLayerDolbyVision { return .dualLayer }
        #endif
        return engine.dolbyVisionConversion == .profile7ToProfile81 && options.foldsDolbyVisionFEL ? .curveFold : .baseLayer
    }

    /// Why this file's Dolby Vision is not shown the way Settings asks; nil when it is.
    private func dolbyVisionNote(profile: Int) -> String? {
        if options.dolbyVisionHandling == .baseLayerOnly { return String(localized: "Off for this file") }
        guard profile == 7 else { return nil }
        #if FLIXOR_LIVE_TV
        if options.preferDualLayerDolbyVision, profile7Route != .dualLayer {
            return "Dual-Layer not used: \(DualLayerNote.reason ?? "the engine gave no reason")"
        }
        #endif
        return nil
    }

    /// The choice is kept under the file's name; a Plex file's address never carries one ("file.mkv").
    func openDolbyVisionFile(_ source: URL) {
        let file: String
        if let part = source.path.range(of: "/library/parts/") {
            file = "plex:" + source.path[part.upperBound...].split(separator: "/").prefix(2).joined(separator: "/")
        } else {
            file = source.pathExtension.isEmpty ? "\(source.host ?? "")\(source.path)" : source.lastPathComponent
        }
        if file != dolbyVisionFile { dolbyVisionContents = nil; dolbyVisionProbedFile = nil }
        dolbyVisionFile = file
        dolbyVisionChoice = DolbyVisionOverride.find(file).flatMap { DolbyVisionChoice(rawValue: $0.choice) } ?? .automatic
    }

    /// As the engine reads it, else as remembered with the choice, which must stay possible to undo.
    private var dolbyVisionSource: (profile: Int, compatibility: Int?)? {
        guard isLoaded else { return nil }
        if let profile = engine?.sourceDVProfile { return (profile, engine?.sourceDVBLCompatID) }
        guard dolbyVisionChoice != .automatic, let saved = dolbyVisionFile.flatMap(DolbyVisionOverride.find) else { return nil }
        return (saved.profile, saved.compatibility)
    }

    var dolbyVisionOptions: [DolbyVisionOption] {
        guard let source = dolbyVisionSource else { return [] }
        let isProfile7 = source.profile == 7
        // Profile 5 has nothing underneath to fall back to.
        guard isProfile7 || [8, 10].contains(source.profile) && [1, 4].contains(source.compatibility ?? 0) else { return [] }
        var options = [DolbyVisionOption(
            choice: .automatic, title: String(localized: "Automatic"),
            detail: isProfile7 ? String(localized: "From Settings: \(UserDefaults.standard.aetherDolbyVisionP7.name)") : String(localized: "Dolby Vision as the file carries it")
        )]
        if isProfile7 {
            #if FLIXOR_LIVE_TV
            let layer = dolbyVisionContents?.layer
            options.append(DolbyVisionOption(
                choice: .dualLayer, title: "Profile 7 Dual-Layer",
                detail: layer == .mel ? "This file is MEL (empty enhancement layer): plays as 8.1, nothing lost"
                    : layer == .fel ? "This file is FEL: full detail" : "Both layers composed, for FEL titles"
            ))
            #endif
            options.append(DolbyVisionOption(choice: .curveFold, title: String(localized: "Profile 7 → 8.1 Curve Fold"), detail: String(localized: "The enhancement layer’s brightness is folded in")))
            options.append(DolbyVisionOption(choice: .plain, title: String(localized: "Profile 7 → 8.1 Plain"), detail: String(localized: "The enhancement layer is dropped")))
        }
        let isPlus = dolbyVisionContents?.hdr10Plus == true
        options.append(DolbyVisionOption(
            choice: .off,
            title: source.compatibility == 4 ? String(localized: "HLG Only") : isPlus ? String(localized: "HDR10+ Only") : String(localized: "HDR10 Only"),
            detail: String(localized: "Dolby Vision off")
        ))
        return options
    }

    func chooseDolbyVision(_ choice: DolbyVisionChoice) {
        guard let file = dolbyVisionFile, let source = dolbyVisionSource else { return }
        DolbyVisionOverride.set(choice, for: file, profile: source.profile, compatibility: source.compatibility)
        dolbyVisionChoice = choice
    }

    /// Looks for HDR10+ and the kind of enhancement layer at the head of the file, once per file.
    private func readDolbyVisionContents() {
        guard let file = dolbyVisionFile, let source = currentSource, isLoaded, dolbyVisionProbedFile != file,
              engine?.sourceDVProfile != nil, engine?.videoRoute != .remoteBypass else { return }
        dolbyVisionProbedFile = file
        Task.detached(priority: .utility) { [weak self] in
            var options = LoadOptions()
            options.httpHeaders = source.headers
            guard let probe = try? AetherEngine.probe(url: source.url, options: options, detecting: [.hdr10Plus, .dolbyVisionEnhancementLayer]) else { return }
            let contents = (probe.carriesHDR10PlusMetadata, probe.dolbyVisionEnhancementLayer)
            await MainActor.run {
                guard let self, self.dolbyVisionFile == file else { return }
                self.dolbyVisionContents = contents
            }
        }
    }
}

/// The engine's one line per Profile 7 load ("DV P7 dual-layer route: not taken (<reason>), keeps …").
/// Written from the engine's logging thread.
enum DualLayerNote {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored: String?

    static func reset() { lock.withLock { stored = nil } }

    static func record(_ line: String) {
        guard let marker = line.range(of: "DV P7 dual-layer route: ") else { return }
        let rest = line[marker.upperBound...]
        var reason: String?
        if rest.hasPrefix("not taken ("), let close = rest.range(of: "), ", options: .backwards) ?? rest.range(of: ")", options: .backwards) {
            reason = String(rest[rest.index(rest.startIndex, offsetBy: "not taken (".count)..<close.lowerBound])
        }
        lock.withLock { stored = reason }
    }

    /// The second layer is empty (the engine only looks when both layers are asked for).
    static var isMEL: Bool { lock.withLock { stored?.contains("el_type=MEL") ?? false } }

    #if FLIXOR_LIVE_TV
    static var reason: String? {
        guard let raw = lock.withLock({ stored }) else { return nil }
        let known = [
            "el_type=MEL": "this title’s enhancement layer is empty (MEL), so nothing is lost",
            "el_type unknown": "the enhancement layer’s type could not be read",
            "own PID or track": "the enhancement layer is on a separate track that could not be joined",
            "over the real-time budget": "too many pixels per second to compose in real time (4K up to 30 fps)",
            "live or non-seekable": "the source is live or can’t seek",
            "no hardware HEVC": "no hardware decoder for this stream",
            "base-layer size unknown": "the picture size is unknown",
            "AirPlay": "AirPlay video is in use",
        ]
        return known.first { raw.contains($0.key) }?.value ?? raw
    }
    #endif
}
