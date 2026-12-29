//
//  PlexScope.swift
//  FlixorKit
//
//  Marks what a server returned with that server, so it can travel through
//  code that knows nothing about servers.
//
//  For the home server nothing changes. For any other server:
//    - rating keys become scoped keys (`<serverId>:<ratingKey>`, see PlexRef);
//    - artwork paths become complete addresses on that server (its photo
//      transcoder, sized for a poster or a backdrop). Every image helper
//      already passes complete addresses through untouched.
//

import Foundation

public extension PlexMediaItem {
    /// This item as it travels through the app when it came from `serverId` (nil or the home server: unchanged).
    func scoped(to serverId: String?, service: PlexServerService?) -> PlexMediaItem {
        guard let serverId, serverId != PlexRef.homeServerId else { return self }
        var item = self
        item.ratingKey = ratingKey.map { PlexRef.scopedKey($0, serverId: serverId) }
        item.parentRatingKey = parentRatingKey.map { PlexRef.scopedKey($0, serverId: serverId) }
        item.grandparentRatingKey = grandparentRatingKey.map { PlexRef.scopedKey($0, serverId: serverId) }
        if let service {
            // An episode's thumb is a frame (landscape); everything else is a poster.
            let frame = type == "episode" || type == "clip"
            item.thumb = service.scopedImage(thumb, width: frame ? 800 : 600, height: frame ? 450 : 900)
            item.art = service.scopedImage(art, width: 1920, height: 1080)
            item.grandparentThumb = service.scopedImage(grandparentThumb, width: 600, height: 900)
            item.grandparentArt = service.scopedImage(grandparentArt, width: 1920, height: 1080)
        }
        return item
    }
}

public extension PlexCollection {
    func scoped(to serverId: String?, service: PlexServerService?) -> PlexCollection {
        guard let serverId, serverId != PlexRef.homeServerId else { return self }
        var collection = self
        collection.ratingKey = PlexRef.scopedKey(ratingKey, serverId: serverId)
        if let service { collection.thumb = service.scopedImage(thumb, width: 600, height: 900) }
        return collection
    }
}

public extension PlexLibrary {
    /// The library with its key scoped; `label` (the server's name) is added to the title when several servers show.
    func scoped(to serverId: String?, label: String?) -> PlexLibrary {
        var library = self
        library.key = PlexRef.scopedKey(key, serverId: serverId)
        if let label, !label.isEmpty { library.title = "\(title) · \(label)" }
        return library
    }
}

public extension PlexServerService {
    /// A complete, sized address for one of this server's artwork paths.
    func scopedImage(_ path: String?, width: Int, height: Int) -> String? {
        guard let path, !path.isEmpty else { return path }
        return getTranscodedImageUrl(path: path, width: width, height: height) ?? path
    }
}

public extension PlexServerPool {
    /// The connected server a complete address (an artwork address made by `scoped`) is on; nil for a
    /// path, or an address elsewhere.
    func service(forAddress address: String) -> PlexServerService? {
        guard address.hasPrefix("http") else { return nil }
        return active.lazy.map(\.service).first { address.hasPrefix($0.address) }
    }

    /// The server a scoped key or Plex id names, with the server's own rating key.
    /// Throws nothing: nil when that server is not connected.
    func resolve(_ keyOrId: String) -> (service: PlexServerService, serverId: String?, ratingKey: String)? {
        let (serverId, ratingKey) = PlexRef.split(keyOrId)
        guard let service = service(for: serverId) else { return nil }
        return (service, serverId, ratingKey)
    }
}
