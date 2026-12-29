//
//  PlexRef.swift
//  FlixorKit
//
//  The id of a Plex title as the apps pass it around, and the one place that
//  builds or reads it.
//
//  Two forms:
//    plex:<ratingKey>              a title on the home server
//    plex:<serverId>:<ratingKey>   a title on any other connected server
//
//  The home server is the one the app connected to before it could hold
//  several (see PlexServerPool). Its titles keep the short form, so ids saved
//  by earlier versions (Top Shelf entries, per-file choices, row settings)
//  still name the same title. A title therefore has exactly one id: asking for
//  the home server's id by its server id gives the short form too.
//
//  The id without its `plex:` prefix is a *scoped key*: `<ratingKey>` or
//  `<serverId>:<ratingKey>`. The apps pass rating keys around as plain strings
//  (to load metadata, children, markers); a scoped key takes the server along
//  with it, and only the code that talks to a server splits it again.
//

import Foundation

public struct PlexRef: Hashable, Sendable {
    public static let scheme = "plex:"

    /// The server the short form stands for. Set by the server pool; nil until
    /// a server is known (then every id is in the short form anyway).
    public static var homeServerId: String? {
        get { lock.withLock { _homeServerId } }
        set { lock.withLock { _homeServerId = newValue } }
    }
    private static let lock = NSLock()
    private static var _homeServerId: String?

    /// nil for the home server.
    public let serverId: String?
    public let ratingKey: String

    /// `ratingKey` may be a scoped key (`<server>:<key>`) when no server is given.
    public init(ratingKey: String, serverId: String? = nil) {
        var ratingKey = ratingKey
        var serverId = serverId
        if serverId == nil, let colon = ratingKey.lastIndex(of: ":") {
            serverId = String(ratingKey[ratingKey.startIndex..<colon])
            ratingKey = String(ratingKey[ratingKey.index(after: colon)...])
        }
        self.ratingKey = ratingKey
        if let serverId, !serverId.isEmpty, serverId != Self.homeServerId {
            self.serverId = serverId
        } else {
            self.serverId = nil
        }
    }

    /// Reads `plex:<key>` or `plex:<server>:<key>`; nil for any other id.
    public init?(_ id: String) {
        guard id.hasPrefix(Self.scheme) else { return nil }
        let rest = id.dropFirst(Self.scheme.count)
        guard !rest.isEmpty else { return nil }
        if let colon = rest.lastIndex(of: ":") {
            let server = String(rest[rest.startIndex..<colon])
            let key = String(rest[rest.index(after: colon)...])
            guard !key.isEmpty else { return nil }
            self.init(ratingKey: key, serverId: server)
        } else {
            self.init(ratingKey: String(rest))
        }
    }

    /// The id string for this title.
    public var id: String {
        if let serverId { return "\(Self.scheme)\(serverId):\(ratingKey)" }
        return "\(Self.scheme)\(ratingKey)"
    }

    /// The server this title is on: its own, or the home server.
    public var resolvedServerId: String? { serverId ?? Self.homeServerId }

    /// The same server, another title (an episode's show, a show's episode).
    public func sibling(_ ratingKey: String) -> PlexRef {
        PlexRef(ratingKey: ratingKey, serverId: serverId)
    }

    // MARK: Shorthands

    public static func isPlex(_ id: String) -> Bool { id.hasPrefix(scheme) }

    public static func id(ratingKey: String, serverId: String? = nil) -> String {
        PlexRef(ratingKey: ratingKey, serverId: serverId).id
    }

    /// The rating key of a Plex id; nil for any other id.
    public static func ratingKey(of id: String) -> String? { PlexRef(id)?.ratingKey }

    /// The server id written in a Plex id; nil for the home server or any other id.
    public static func serverId(of id: String) -> String? { PlexRef(id)?.serverId }

    /// A Plex id from either a Plex id (returned as it is) or a bare rating key.
    public static func prefixed(_ idOrKey: String, serverId: String? = nil) -> String {
        isPlex(idOrKey) ? idOrKey : id(ratingKey: idOrKey, serverId: serverId)
    }

    // MARK: Scoped keys

    /// This title's key with its server: `<ratingKey>`, or `<serverId>:<ratingKey>` off the home server.
    public var scopedKey: String {
        if let serverId { return "\(serverId):\(ratingKey)" }
        return ratingKey
    }

    /// A scoped key for a server's rating key (unchanged for the home server, or when already scoped or empty).
    public static func scopedKey(_ ratingKey: String, serverId: String?) -> String {
        guard !ratingKey.isEmpty, !ratingKey.contains(":") else { return ratingKey }
        return PlexRef(ratingKey: ratingKey, serverId: serverId).scopedKey
    }

    /// The scoped key of a Plex id; nil for any other id.
    public static func scopedKey(of id: String) -> String? { PlexRef(id)?.scopedKey }

    /// The scoped key whether the value is a Plex id or already a key.
    public static func scopedKey(_ idOrKey: String) -> String {
        isPlex(idOrKey) ? (scopedKey(of: idOrKey) ?? idOrKey) : idOrKey
    }

    /// Reads a scoped key or a Plex id: the server it names (nil: the home server) and the server's own rating key.
    public static func split(_ keyOrId: String) -> (serverId: String?, ratingKey: String) {
        let ref = PlexRef(keyOrId) ?? PlexRef(ratingKey: keyOrId)
        return (ref.serverId, ref.ratingKey)
    }

    /// True for something that can be a Plex key: a number, or a number scoped to a server
    /// (`<serverId>:<number>`). Other ids that end in a number ("tmdb:movie:603", "tvdb:12") are not keys.
    public static func isKey(_ value: String) -> Bool {
        guard !isPlex(value) else { return false }
        guard let colon = value.lastIndex(of: ":") else { return !value.isEmpty && value.allSatisfy(\.isNumber) }
        let server = value[value.startIndex..<colon]
        let key = value[value.index(after: colon)...]
        return !key.isEmpty && key.allSatisfy(\.isNumber)
            && !server.isEmpty && !server.contains(":") && !otherSchemes.contains(server.lowercased())
    }

    /// The schemes of the other ids the apps pass around: never a server's id.
    private static let otherSchemes: Set<String> = [
        "tmdb", "tvdb", "imdb", "trakt", "stremio", "mal", "kitsu", "anilist", "anidb", "simkl", "upcoming", "live",
    ]
}
