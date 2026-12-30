//
//  PlaybackFacts.swift
//  FlixorMac
//
//  What is actually being played and how it reaches the screen and speakers, read from the
//  engine in use. Shown at the top of the player's settings menu and in Playback Stats, with the
//  Apple TV app's lines (StagePlayerInfo.swift). A value an engine doesn't report is left out.
//

import Foundation

enum VideoDynamicRange: Equatable {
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

    /// From a transfer curve's name ("pq", "smpte2084", "hlg", "arib-std-b67").
    init?(transfer: String?) {
        guard let transfer = transfer?.lowercased(), !transfer.isEmpty else { return nil }
        if transfer.contains("pq") || transfer.contains("2084") { self = .hdr10 }
        else if transfer.contains("hlg") || transfer.contains("b67") { self = .hlg }
        else { self = .sdr }
    }
}

/// What an engine reports about the title it is playing.
struct PlaybackFacts: Equatable {
    var videoCodec: String?
    /// "Main 10", "High".
    var videoProfile: String?
    var bitDepth: Int?
    var width: Int?
    var height: Int?
    var frameRate: Double?
    var range: VideoDynamicRange?
    /// "8.1", "5", "7 → 8.1 (curve fold)".
    var dolbyVisionProfile: String?
    /// Why Dolby Vision is not shown the way Settings asks.
    var dolbyVisionNote: String?
    /// How the picture reaches the screen.
    var display: String?
    var videoBitrate: Double?

    // The selected audio track, as in the file.
    var audioCodec: String?
    var audioChannels: Int?
    /// "Atmos" or "DTS:X".
    var audioObjects: String?
    /// How it reaches the speakers.
    var audioDelivery: String?
}

/// The lines as shown.
struct NowPlayingInfo: Equatable {
    struct Line: Equatable, Identifiable {
        enum Kind: String { case video, picture, dolbyVision, audio, output, source, server, release, engine }
        let kind: Kind
        let value: String
        var id: Kind { kind }

        var label: String {
            switch kind {
            case .video: return String(localized: "Video")
            case .picture: return String(localized: "Picture")
            case .dolbyVision: return "Dolby Vision"
            case .audio: return String(localized: "Audio")
            case .output: return String(localized: "Output")
            case .source: return String(localized: "Source")
            case .server: return String(localized: "Server")
            case .release: return String(localized: "Release")
            case .engine: return String(localized: "Engine")
            }
        }
    }

    private(set) var lines: [Line] = []

    subscript(_ kind: Line.Kind) -> String? { lines.first { $0.kind == kind }?.value }

    /// Leaves out what is not known.
    mutating func add(_ kind: Line.Kind, _ parts: [String?]) {
        let value = parts.compactMap { $0?.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " · ")
        if !value.isEmpty { lines.append(Line(kind: kind, value: value)) }
    }
}

/// Names and numbers as viewers know them.
enum PlaybackFormat {
    static func resolution(width: Int?, height: Int?) -> String? {
        guard let width, let height, width > 0, height > 0 else { return nil }
        let name: String
        if width >= 3200 || height >= 2000 { name = "4K" }
        else if width >= 1800 || height >= 1000 { name = "1080p" }
        else if width >= 1200 || height >= 700 { name = "720p" }
        else { name = "SD" }
        return "\(name) (\(width)×\(height))"
    }

    /// "24 fps", "23.976 fps".
    static func fps(_ value: Double?) -> String? {
        guard let value, value > 0, value.isFinite else { return nil }
        return String(format: "%g fps", (value * 1000).rounded() / 1000)
    }

    static func layout(_ channels: Int?) -> String? {
        switch channels {
        case nil, 0: return nil
        case 1: return String(localized: "Mono")
        case 2: return String(localized: "Stereo")
        case 3: return "2.1"
        case 6: return "5.1"
        case 7: return "6.1"
        case 8: return "7.1"
        case let count?: return "\(count) ch"
        }
    }

    static func bitrate(_ bitsPerSecond: Double?) -> String? {
        guard let bitsPerSecond, bitsPerSecond > 0 else { return nil }
        return bitsPerSecond >= 1_000_000 ? String(format: "%.1f Mbps", bitsPerSecond / 1_000_000) : String(format: "%.0f kbps", bitsPerSecond / 1000)
    }

    private static let codecs = [
        "h265": "HEVC", "hvc1": "HEVC", "hev1": "HEVC", "dvh1": "HEVC", "dvhe": "HEVC", "h264": "H.264", "avc": "H.264", "avc1": "H.264",
        "av01": "AV1", "vp09": "VP9", "mpeg2video": "MPEG-2", "mpeg1video": "MPEG-1", "mpeg4": "MPEG-4",
        "eac3": "E-AC-3", "ec-3": "E-AC-3", "ac3": "AC-3", "ac-3": "AC-3", "truehd": "TrueHD", "mlp": "TrueHD", "dca": "DTS", "mp4a": "AAC",
        "opus": "Opus", "vorbis": "Vorbis", "lpcm": "PCM",
        "subrip": "SRT", "mov_text": "Text", "hdmv_pgs_subtitle": "PGS", "pgssub": "PGS", "dvd_subtitle": "VobSub", "dvdsub": "VobSub",
        "dvb_subtitle": "DVB", "dvbsub": "DVB", "webvtt": "WebVTT",
    ]

    static func codec(_ raw: String?) -> String? {
        guard let raw = raw?.trimmingCharacters(in: .whitespaces).lowercased(), !raw.isEmpty else { return nil }
        return codecs[raw] ?? (raw.hasPrefix("pcm") ? "PCM" : raw.uppercased())
    }
}
