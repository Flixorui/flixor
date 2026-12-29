//
//  PlexVersions.swift
//  FlixorKit
//
//  Which file plays when one library entry holds several (Plex calls them
//  versions: a 4K and a 1080p file of the same film, say). The viewer's pick
//  while the title's page is open ("Play From"), else the best file
//  (PlexCopyQuality), so Play starts the same file from every screen.
//

import Foundation

@MainActor
public enum PlexVersions {
    /// The viewer's picks: the place of the file in its entry, by the entry's scoped key.
    private static var picks: [String: Int] = [:]

    /// "Play From" picked this file of the entry; nil forgets the pick.
    public static func pick(_ index: Int?, for keyOrId: String) {
        picks[PlexRef.scopedKey(keyOrId)] = index
    }

    public static func picked(for keyOrId: String) -> Int? {
        picks[PlexRef.scopedKey(keyOrId)]
    }

    /// The file of `item` that plays: the viewer's pick while the entry still has it, else the best.
    public static func index(for keyOrId: String, in item: PlexMediaItem) -> Int {
        if let picked = picked(for: keyOrId), item.media.indices.contains(picked) { return picked }
        return best(in: item)
    }

    /// The best file of an entry; 0 when it holds one or none. Equal files: the first.
    public nonisolated static func best(in item: PlexMediaItem) -> Int {
        let qualities = item.media.map { PlexCopyQuality($0) }
        var best = 0
        for (index, quality) in qualities.enumerated() where quality.isBetter(than: qualities[best]) { best = index }
        return best
    }
}
