//
//  StagePlayerSession+Copies.swift
//  FlixorTV
//
//  A title kept on several Plex servers. While it plays, the session learns
//  where else the title is (PlexCopies). When the copy that is playing will
//  not start, or stops answering, the next best copy on another connected
//  server is played from the same position, each copy once. The server the
//  title plays from is named in Player Info when the account has several.
//

import FlixorKit
import Foundation

extension StagePlayerSession {
    /// Called when a Plex title starts loading.
    func noteCopies(of key: String) {
        let pool = FlixorCore.shared.plexPool
        plexServerName = pool.showsServerNames ? pool.name(of: PlexRef.split(key).serverId) : nil
        copiesTask?.cancel()
        if !knownCopies.contains(where: { $0.key == key }) { knownCopies = [] }
        guard pool.active.count > 1 else { return }
        copiesTask = Task { @MainActor [weak self] in
            for await copies in pool.copies(of: key) {
                guard let self, !Task.isCancelled, self.ratingKey == key else { return }
                self.knownCopies = copies
            }
        }
    }

    /// Where the player would otherwise give up on a Plex title: another server's copy, from where
    /// this one was. True when that has begun.
    func fallBackToAnotherCopy(reason: String) -> Bool {
        guard !isClosed, !isFindingCopy, let key = ratingKey else { return false }
        let pool = FlixorCore.shared.plexPool
        guard pool.active.count > 1 || knownCopies.count > 1 else { return false }
        triedCopyKeys.insert(key)
        // Where it was; a copy that never started begins where the title was left.
        let position = currentTime > 5 ? Int(currentTime * 1000) : item.viewOffset
        let known = knownCopies.contains { $0.key == key } ? knownCopies : []
        isFindingCopy = true
        phase = .loading
        Task { @MainActor [weak self] in
            // Known from when playback began; asked now otherwise (answers only if this copy's server still does).
            let copies = known.count > 1 ? known : await pool.allCopies(of: key)
            guard let self else { return }
            self.isFindingCopy = false
            guard !self.isClosed, self.ratingKey == key else { return }
            let next = copies.first { !self.triedCopyKeys.contains($0.key) && pool.status($0.serverId)?.isActive == true }
            guard let next else {
                print("[Player] copies: no other server has this title (\(copies.count) known)")
                self.phase = .failed("Playback failed (\(reason)).")
                return
            }
            self.triedCopyKeys.insert(next.key)
            AppLogger.shared.warn("[Player] This copy failed; playing another server's", data: ["server": next.serverName, "reason": reason])
            print("[Player] copies: \(pool.name(of: PlexRef.split(key).serverId) ?? "server") failed (\(reason)); playing from \(next.serverName) at \((position ?? 0) / 1000) s")
            self.onToast?("Playing from \(next.serverName)")
            let item = self.item
            self.replace(with: MediaItem(
                id: next.id, title: item.title, type: item.type, thumb: item.thumb, art: item.art, logo: item.logo, year: item.year,
                rating: item.rating, duration: next.item.duration ?? item.duration, viewOffset: position, summary: item.summary,
                grandparentTitle: item.grandparentTitle, grandparentThumb: item.grandparentThumb, grandparentArt: item.grandparentArt,
                parentIndex: item.parentIndex, index: item.index, parentRatingKey: item.parentRatingKey, parentTitle: item.parentTitle,
                leafCount: item.leafCount, viewedLeafCount: item.viewedLeafCount
            ), stream: nil, fromRecovery: true)
        }
        return true
    }
}
