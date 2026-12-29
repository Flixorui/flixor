//
//  StagePlayerInfo.swift
//  FlixorTV
//
//  "Now Playing" at the top of the player's Options panel (and in Playback
//  Stats): what is actually being played and delivered, read from the engine
//  in use, not what the file could do. Each engine reports its facts
//  (`StagePlaybackFacts`); the session adds the source (Plex mode and quality,
//  or the addon source) and which engine plays it. A value an engine does not
//  report is left out, never guessed.
//

import AVFoundation
import SwiftUI

/// Dynamic range of the picture.
enum StageDynamicRange: Equatable {
    case sdr, hdr10, hdr10Plus, hlg, dolbyVision

    var name: String {
        switch self {
        case .sdr: return "SDR"
        case .hdr10: return "HDR10"
        case .hdr10Plus: return "HDR10+"
        case .hlg: return "HLG"
        case .dolbyVision: return "Dolby Vision"
        }
    }

    var isHDR: Bool { self != .sdr }
}

/// What an engine reports about the title it is playing.
struct StagePlaybackFacts: Equatable {
    // Video
    var videoCodec: String?
    /// Codec profile ("Main 10", "High"); nil when unknown.
    var videoProfile: String?
    var width: Int?
    var height: Int?
    var frameRate: Double?
    var bitDepth: Int?
    /// The source's dynamic range.
    var range: StageDynamicRange?
    /// "8.1", "5", "7 → 8.1".
    var dolbyVisionProfile: String?
    /// Why a Profile 7 title is not played the way Settings asks ("Dual-Layer not used: …"); nil when it is.
    var dolbyVisionNote: String?
    /// How the picture reaches the TV ("TV switched to Dolby Vision", "Tone-mapped to SDR by MPV").
    var display: String?
    var videoBitrate: Double?

    // Audio (the selected track, as in the file)
    var audioCodec: String?
    var audioChannels: Int?
    /// "Atmos" or "DTS:X" when the track carries objects.
    var audioObjects: String?
    /// How it is delivered ("Passed through as Dolby Atmos", "Decoded to 7.1 PCM", "Downmixed to stereo").
    var audioDelivery: String?
}

/// The block's lines, as drawn and spoken.
struct StageNowPlaying: Equatable {
    struct Line: Equatable, Identifiable {
        let label: String
        let value: String
        var id: String { label }
    }

    var lines: [Line]
    /// Stable facts only (no bitrate), for the console when they change.
    var logLine: String

    /// For VoiceOver: "Video, 4K HEVC Main 10. Picture, Dolby Vision …".
    var spoken: String {
        lines.map { "\($0.label), \($0.value.replacingOccurrences(of: " · ", with: ", "))" }.joined(separator: ". ")
    }
}

// MARK: - Composition

extension StagePlayerSession {
    /// The engine's name for the block ("MPV (fallback)" after AetherEngine could not start the title).
    var engineLabel: String {
        switch engine.backend {
        case .aether: return "AetherEngine"
        case .avkit: return "AVKit"
        case .mpv: return engineFallbackUsed ? "MPV (fallback)" : "MPV"
        }
    }

    func makeNowPlaying() -> StageNowPlaying {
        let facts = engine.playbackFacts()
        var lines: [StageNowPlaying.Line] = []
        func add(_ label: String, _ parts: [String?]) {
            let value = parts.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ")
            if !value.isEmpty { lines.append(.init(label: label, value: value)) }
        }

        // Video: resolution, codec, frame rate.
        let resolution = StagePlayerInfoFormat.resolution(width: facts.width, height: facts.height)
        let codec = [facts.videoCodec, facts.videoProfile ?? facts.bitDepth.map { "\($0)-bit" }].compactMap { $0 }.joined(separator: " ")
        add("Video", [resolution, codec, facts.frameRate.flatMap(StagePlayerInfoFormat.fps)])

        // Picture: the dynamic range in effect and what the display did with it.
        if let range = facts.range {
            var name = range.name
            if range == .dolbyVision, let profile = facts.dolbyVisionProfile { name += " Profile \(profile)" }
            add("Picture", [name, facts.display])
            if let note = facts.dolbyVisionNote { add("Dolby Vision", [note]) }
        }

        // Audio: the selected track as in the file, then how it reaches the speakers.
        let track = audioTracks.first(where: \.isSelected)
        var audio = [facts.audioCodec, facts.audioChannels.map(StagePlayerInfoFormat.layout)].compactMap { $0 }.joined(separator: " ")
        if let objects = facts.audioObjects { audio += audio.isEmpty ? objects : " \(objects)" }
        add("Audio", [audio, track?.language.map(LanguageMatcher.displayName(for:))])
        add("Output", [facts.audioDelivery, StagePlayerInfoFormat.route(limited: engine.backend == .mpv && StageAudioChannelLimit.current != nil)])

        // Source: Plex mode and quality, or the addon source as Choose a Source shows it.
        add("Source", sourceParts(bitrate: facts.videoBitrate))
        // Which Plex server, when the account has several.
        if ratingKey != nil { add("Server", [plexServerName]) }
        if let release = sourceRelease { add("Release", [release]) }
        add("Engine", [engineLabel])

        let log = lines.filter { $0.label != "Source" }.map { "\($0.label.lowercased())=\($0.value)" } + ["source=\(sourceParts(bitrate: nil).compactMap { $0 }.joined(separator: " · "))"]
        return StageNowPlaying(lines: lines, logLine: log.joined(separator: " | "))
    }

    private func sourceParts(bitrate: Double?) -> [String?] {
        let rate = bitrate.flatMap { $0 > 0 ? StagePlayerInfoFormat.bitrate($0) : nil }
        if let stream {
            let facts = currentSource.map { StremioStreamFacts($0, addonName: $0.addonName ?? stream.addonName ?? "Stremio") }
            return ["Addon source", facts?.resolution, facts?.sizeText, facts?.provider ?? stream.addonName, rate]
        }
        guard ratingKey != nil else { return [rate] }
        let mode = engine.playbackModeLabel ?? playbackModeLabel
        let quality = "Quality: \(selectedQuality.rawValue)"
        return [mode, quality, rate]
    }

    /// The release name of an addon source (file name, else its title).
    private var sourceRelease: String? {
        guard let stream else { return nil }
        if let source = currentSource {
            let facts = StremioStreamFacts(source, addonName: source.addonName ?? "Stremio")
            if let name = facts.filename, !name.isEmpty { return name }
            if let title = source.title, !title.isEmpty { return title.replacingOccurrences(of: "\n", with: " · ") }
        }
        // A label that only repeats the addon's name says nothing more.
        guard let label = stream.streamLabel, !label.isEmpty, label != stream.addonName else { return nil }
        return label.replacingOccurrences(of: "\n", with: " · ")
    }
}

// MARK: - Wording

enum StagePlayerInfoFormat {
    /// "4K", "1080p", "720p", "SD", from the picture size.
    static func resolution(width: Int?, height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let label: String
        if width >= 3200 || height >= 2000 { label = "4K" }
        else if width >= 1800 || height >= 1000 { label = "1080p" }
        else if width >= 1200 || height >= 700 { label = "720p" }
        else { label = "SD" }
        return "\(label) (\(width)×\(height))"
    }

    /// "24 fps", "23.976 fps", "29.97 fps".
    static func fps(_ value: Double) -> String? {
        guard value > 0, value.isFinite else { return nil }
        if abs(value - value.rounded()) < 0.005 { return "\(Int(value.rounded())) fps" }
        var text = String(format: "%.3f", value)
        while text.hasSuffix("0") { text.removeLast() }
        return "\(text) fps"
    }

    /// Channel count as a layout: "Mono", "Stereo", "5.1", "7.1", "10 ch".
    static func layout(_ channels: Int) -> String {
        switch channels {
        case 1: return "Mono"
        case 2: return "Stereo"
        case 3: return "2.1"
        case 6: return "5.1"
        case 7: return "6.1"
        case 8: return "7.1"
        default: return "\(channels) ch"
        }
    }

    /// Codec names as viewers know them.
    static func codec(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else { return nil }
        switch raw.lowercased() {
        case "hevc", "h265", "hvc1", "hev1": return "HEVC"
        case "h264", "avc", "avc1": return "H.264"
        case "dvh1", "dvhe": return "HEVC"
        case "av1", "av01": return "AV1"
        case "vp9", "vp09": return "VP9"
        case "vp8": return "VP8"
        case "mpeg2video": return "MPEG-2"
        case "mpeg1video": return "MPEG-1"
        case "mpeg4": return "MPEG-4"
        case "eac3", "ec-3": return "E-AC-3"
        case "ac3", "ac-3": return "AC-3"
        case "truehd", "mlp": return "TrueHD"
        case "dts", "dca": return "DTS"
        case "aac", "mp4a": return "AAC"
        case "flac": return "FLAC"
        case "opus": return "Opus"
        case "mp3": return "MP3"
        case "alac": return "ALAC"
        case "vorbis": return "Vorbis"
        default:
            if raw.lowercased().hasPrefix("pcm") || raw == "lpcm" { return "PCM" }
            return raw.uppercased()
        }
    }

    static func bitrate(_ bitsPerSecond: Double) -> String {
        bitsPerSecond >= 1_000_000 ? String(format: "%.1f Mbps", bitsPerSecond / 1_000_000) : String(format: "%.0f kbps", bitsPerSecond / 1000)
    }

    /// Where sound goes: "HDMI, 8 channels" (with the mpv stereo limit when it applies).
    static func route(limited: Bool) -> String? {
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        guard let port = outputs.max(by: { ($0.channels?.count ?? 0) < ($1.channels?.count ?? 0) }) else { return nil }
        let name: String
        switch port.portType {
        case .HDMI: name = "HDMI"
        case .airPlay: name = "AirPlay"
        case .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: name = "Bluetooth"
        case .builtInSpeaker: name = "Speaker"
        case .headphones: name = "Headphones"
        case .usbAudio: name = "USB"
        default: name = port.portName.isEmpty ? port.portType.rawValue : port.portName
        }
        let channels = StageAudioSession.rawOutputChannels
        var text = channels > 0 ? "\(name), \(channels) \(channels == 1 ? "channel" : "channels")" : name
        if limited { text += " (stereo limit for MPV)" }
        return text
    }

    /// "pq" / "smpte2084" / "hlg" / "arib-std-b67" as a dynamic range; nil when it says nothing.
    static func range(transfer: String?) -> StageDynamicRange? {
        guard let transfer = transfer?.lowercased(), !transfer.isEmpty else { return nil }
        if transfer.contains("pq") || transfer.contains("2084") { return .hdr10 }
        if transfer.contains("hlg") || transfer.contains("b67") { return .hlg }
        return .sdr
    }
}

// MARK: - mpv

extension StageMPVEngine {
    /// Read from mpv's properties: the decoder's view of the file and what goes to the audio output.
    func playbackFacts() -> StagePlaybackFacts {
        func string(_ name: String) -> String? { controller.getString(name).flatMap { $0.isEmpty ? nil : $0 } }
        func double(_ name: String) -> Double? { string(name).flatMap(Double.init) }
        func int(_ name: String) -> Int? { double(name).map { Int($0) } }
        var facts = StagePlaybackFacts()
        guard string("video-params/w") != nil || string("audio-params/channel-count") != nil else { return facts }

        facts.videoCodec = StagePlayerInfoFormat.codec(string("video-format"))
        facts.videoProfile = string("current-tracks/video/codec-profile")
        facts.width = int("video-params/w")
        facts.height = int("video-params/h")
        facts.frameRate = double("container-fps") ?? double("estimated-vf-fps")
        if let pixel = string("video-params/hw-pixelformat") ?? string("video-params/pixelformat") {
            facts.bitDepth = pixel.contains("10") || pixel.contains("p010") ? 10 : (pixel.contains("12") ? 12 : nil)
        }
        if facts.width != nil {
            var range = StagePlayerInfoFormat.range(transfer: string("video-params/gamma")) ?? .sdr
            if let profile = string("current-tracks/video/dolby-vision-profile") {
                range = .dolbyVision
                facts.dolbyVisionProfile = profile
            }
            facts.range = range
            if range.isHDR {
                // mpv never switches the TV's mode: it renders into its own output colour space.
                let target = StagePlayerInfoFormat.range(transfer: string("video-target-params/gamma"))
                switch target {
                case .some(.sdr): facts.display = "Tone-mapped to SDR by MPV"
                case .some: facts.display = "Sent as HDR by MPV (no TV mode switch)"
                case nil: facts.display = "No TV mode switch (MPV)"
                }
            }
        }
        facts.videoBitrate = double("video-bitrate")

        facts.audioCodec = StagePlayerInfoFormat.codec(string("audio-codec-name"))
        let source = int("audio-params/channel-count")
        facts.audioChannels = source
        if let profile = string("current-tracks/audio/codec-profile")?.lowercased() {
            if profile.contains("atmos") { facts.audioObjects = "Atmos" } else if profile.contains("dts:x") || profile.contains("dts-x") { facts.audioObjects = "DTS:X" }
        }
        if let out = int("audio-out-params/channel-count"), out > 0 {
            if let source, out < source {
                facts.audioDelivery = out == 2 ? "Downmixed to stereo" : "Downmixed to \(StagePlayerInfoFormat.layout(out)) PCM"
            } else {
                facts.audioDelivery = "Decoded to \(StagePlayerInfoFormat.layout(out)) PCM"
            }
            if facts.audioObjects != nil { facts.audioDelivery! += " (no Atmos heights)" }
        } else if source != nil, string("aid") == "no" {
            facts.audioDelivery = "No sound: the audio output did not open"
        }
        return facts
    }

    /// Plex's decision for the file mpv plays (mpv asks the server itself).
    var mpvPlexModeLabel: String? {
        guard isPlexLoad else { return nil }
        switch controller.sessionMode {
        case .directPlay: return "Direct Play"
        case .directStream: return "Direct Stream by Plex"
        case .transcode: return "Transcoded by Plex"
        }
    }
}

// MARK: - AVKit

extension StageAVKitEngine {
    /// Read from the item's tracks and format descriptions, and the access log.
    func playbackFacts() -> StagePlaybackFacts {
        var facts = StagePlaybackFacts()
        guard let item = controller.player.currentItem, item.status == .readyToPlay else { return facts }
        let size = item.presentationSize
        if size.width > 0 { facts.width = Int(size.width); facts.height = Int(size.height) }
        for track in item.tracks where track.isEnabled {
            guard let asset = track.assetTrack else { continue }
            let descriptions = (asset.formatDescriptions as? [CMFormatDescription]) ?? []
            switch asset.mediaType {
            case .video:
                // The file's rate (currentVideoFrameRate is measured and wanders).
                if asset.nominalFrameRate > 0 { facts.frameRate = Double(asset.nominalFrameRate) }
                guard let description = descriptions.first else { continue }
                let fourCC = Self.fourCC(CMFormatDescriptionGetMediaSubType(description))
                facts.videoCodec = StagePlayerInfoFormat.codec(fourCC)
                let transfer = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_TransferFunction) as? String
                var range = StagePlayerInfoFormat.range(transfer: transfer.map { $0 == (kCMFormatDescriptionTransferFunction_SMPTE_ST_2084_PQ as String) ? "pq" : ($0 == (kCMFormatDescriptionTransferFunction_ITU_R_2100_HLG as String) ? "hlg" : $0) }) ?? .sdr
                if fourCC == "dvh1" || fourCC == "dvhe" { range = .dolbyVision }
                if let depth = CMFormatDescriptionGetExtension(description, extensionKey: kCMFormatDescriptionExtension_BitsPerComponent) as? Int { facts.bitDepth = depth }
                facts.range = range
                if range.isHDR {
                    let matching = StageDisplayCriteria.matchContentEnabled
                    facts.display = matching ? "TV switched to \(range.name) (Match Content)" : "\(range.name) output (Match Content is off)"
                }
            case .audio:
                guard let description = descriptions.first,
                      let basic = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee else { continue }
                facts.audioCodec = StagePlayerInfoFormat.codec(Self.fourCC(basic.mFormatID))
                if basic.mChannelsPerFrame > 0 { facts.audioChannels = Int(basic.mChannelsPerFrame) }
                facts.audioDelivery = "Handled by Apple's player"
            default:
                break
            }
        }
        if let event = item.accessLog()?.events.last, event.indicatedBitrate > 0 { facts.videoBitrate = event.indicatedBitrate }
        return facts
    }

    fileprivate static func fourCC(_ code: FourCharCode) -> String {
        let bytes = [UInt8((code >> 24) & 0xFF), UInt8((code >> 16) & 0xFF), UInt8((code >> 8) & 0xFF), UInt8(code & 0xFF)]
        return String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }
}

/// The Apple TV's Match Content setting (Settings > Video and Audio > Match Content > Match Dynamic Range).
@MainActor
enum StageDisplayCriteria {
    static var matchContentEnabled: Bool {
        let window = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first
        return window?.avDisplayManager.isDisplayCriteriaMatchingEnabled ?? false
    }
}

// MARK: - The block

/// The "Now Playing" lines at the top of the Options panel: not focusable,
/// label column and a value that wraps to two lines at most.
struct StageNowPlayingBlock: View {
    let info: StageNowPlaying
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(info.lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text(line.label)
                        .font(.stage(19, .semibold))
                        .foregroundStyle(theme.textTertiary)
                        .frame(width: 112, alignment: .leading)
                    Text(line.value)
                        .font(.stage(21, line.label == "Release" ? .regular : .medium))
                        .foregroundStyle(line.label == "Release" ? theme.textSecondary : .white)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 16)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(0.06)))
        .accessibilityElement(children: .combine)
    }
}
