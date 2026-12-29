//
//  PlexCopyRanker.swift
//  FlixorKit
//
//  Which copy of a title plays when several servers have it.
//
//  Best Quality (the default): highest resolution, then Dolby Vision over
//  HDR10+ over HDR10 or HLG over SDR, then bitrate. A server reached only
//  through a Plex relay ranks below every directly reached one, because a
//  relay cannot carry a high bitrate. Ties go to the viewer's server order.
//
//  Server Order: the first server in the viewer's order that has the title,
//  whatever the quality (quality still orders two copies on one server).
//

import Foundation

public enum PlexCopyPreference: String, CaseIterable, Sendable {
    case bestQuality, serverOrder

    public static let defaultsKey = "flixor.plex.pool.copyPreference"

    public static var current: PlexCopyPreference {
        get { UserDefaults.standard.string(forKey: defaultsKey).flatMap(PlexCopyPreference.init) ?? .bestQuality }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: defaultsKey) }
    }
}

/// What is known about one copy's picture.
public struct PlexCopyQuality: Equatable, Sendable {
    public enum Range: Int, Sendable, Comparable {
        case sdr, hdr, hdr10Plus, dolbyVision
        public static func < (a: Range, b: Range) -> Bool { a.rawValue < b.rawValue }
    }

    /// Picture height in lines (2160, 1080, …); 0 when unknown.
    public var height: Int
    /// nil when the server has not said (list responses carry no stream details).
    public var range: Range?
    /// kbps; 0 when unknown.
    public var bitrate: Int
    /// Bytes; 0 when unknown.
    public var size: Int

    public init(height: Int = 0, range: Range? = nil, bitrate: Int = 0, size: Int = 0) {
        self.height = height
        self.range = range
        self.bitrate = bitrate
        self.size = size
    }

    /// The best version of an item (an item can hold several files).
    public init(_ item: PlexMediaItem) {
        self = item.media.map(PlexCopyQuality.init).max { $1.isBetter(than: $0) } ?? PlexCopyQuality()
    }

    public init(_ media: PlexMedia) {
        // A 2.39:1 film in 4K is 3840x1608: the width says more than the height.
        let lines: Int
        switch media.width ?? 0 {
        case 3000...: lines = 2160
        case 1800..<3000: lines = 1080
        case 1200..<1800: lines = 720
        case 1..<1200: lines = max(media.height ?? 0, 480)
        default: lines = media.height ?? 0
        }
        let video = media.parts.flatMap { $0.Stream ?? [] }.first { $0.streamType == 1 }
        self.init(
            height: lines,
            range: video.map { Self.range(displayTitle: $0.displayTitle) },
            bitrate: media.bitrate ?? 0,
            size: media.parts.compactMap(\.size).reduce(0, +)
        )
    }

    /// Plex names the range in a video stream's display title: "4K DoVi/HDR10 (HEVC Main 10)".
    public static func range(displayTitle: String?) -> Range {
        let title = (displayTitle ?? "").lowercased()
        if title.contains("dovi") || title.contains("dolby vision") { return .dolbyVision }
        if title.contains("hdr10+") { return .hdr10Plus }
        if title.contains("hdr") || title.contains("hlg") { return .hdr }
        return .sdr
    }

    public func isBetter(than other: PlexCopyQuality) -> Bool {
        if height != other.height { return height > other.height }
        if let range, let otherRange = other.range, range != otherRange { return range > otherRange }
        return bitrate > other.bitrate
    }

    /// "4K · Dolby Vision · 54 Mbps", with what is known.
    public var label: String {
        var parts: [String] = []
        switch height {
        case 2000...: parts.append("4K")
        case 1...: parts.append("\(height)p")
        default: break
        }
        switch range {
        case .dolbyVision: parts.append("Dolby Vision")
        case .hdr10Plus: parts.append("HDR10+")
        case .hdr: parts.append("HDR")
        case .sdr, nil: break
        }
        if bitrate > 0 { parts.append(bitrate >= 1000 ? String(format: "%.0f Mbps", Double(bitrate) / 1000) : "\(bitrate) kbps") }
        return parts.joined(separator: " · ")
    }
}

/// One copy of a title, as the ranker sees it.
public struct PlexCopyCandidate<Payload> {
    public let payload: Payload
    public let quality: PlexCopyQuality
    /// The viewer's rank of the copy's server, 0 first.
    public let serverRank: Int
    public let viaRelay: Bool

    public init(payload: Payload, quality: PlexCopyQuality, serverRank: Int, viaRelay: Bool) {
        self.payload = payload
        self.quality = quality
        self.serverRank = serverRank
        self.viaRelay = viaRelay
    }
}

public enum PlexCopyRanker {
    /// The copies best first. Stable: equal copies keep their order.
    public static func ranked<Payload>(_ copies: [PlexCopyCandidate<Payload>], preference: PlexCopyPreference = .current) -> [PlexCopyCandidate<Payload>] {
        copies.enumerated().sorted { a, b in
            if precedes(a.element, b.element, preference: preference) { return true }
            if precedes(b.element, a.element, preference: preference) { return false }
            return a.offset < b.offset
        }.map(\.element)
    }

    public static func best<Payload>(_ copies: [PlexCopyCandidate<Payload>], preference: PlexCopyPreference = .current) -> Payload? {
        ranked(copies, preference: preference).first?.payload
    }

    static func precedes<Payload>(_ a: PlexCopyCandidate<Payload>, _ b: PlexCopyCandidate<Payload>, preference: PlexCopyPreference) -> Bool {
        switch preference {
        case .serverOrder:
            if a.serverRank != b.serverRank { return a.serverRank < b.serverRank }
            return a.quality.isBetter(than: b.quality)
        case .bestQuality:
            if a.viaRelay != b.viaRelay { return !a.viaRelay }
            if a.quality.isBetter(than: b.quality) { return true }
            if b.quality.isBetter(than: a.quality) { return false }
            return a.serverRank < b.serverRank
        }
    }
}
