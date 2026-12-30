//
//  DetailsViewModel+Versions.swift
//  FlixorMac
//
//  Technical badges, edition title, media versions
//

import Foundation
import SwiftUI
import FlixorKit

extension DetailsViewModel {
    func addBadge(_ badge: String) {
        guard !badge.isEmpty else { return }
        if !badges.contains(badge) {
            badges.append(badge)
        }
    }

    private func addBadges(_ list: [String]) {
        for badge in list where !badge.isEmpty {
            addBadge(badge)
        }
    }

    func appendTechnicalBadges(from media: [PlexMedia]) {
        guard let first = media.first else { return }
        var extra: [String] = []
        let width = first.width ?? 0
        let height = first.height ?? 0
        if width >= 3800 || height >= 2100 {
            extra.append("4K")
        }

        // Check videoProfile for HDR info
        let profile = (first.videoProfile ?? "").lowercased()
        var hasHDR = false
        var hasDV = false

        // Dolby Vision detection
        if profile.contains("dv") || profile.contains("dolby vision") || profile.contains("dovi") {
            hasDV = true
        }
        // HDR detection - include "main 10" which indicates HDR capability
        if profile.contains("hdr") || profile.contains("hlg") || profile.contains("pq") ||
           profile.contains("smpte2084") || profile.contains("main 10") || profile.contains("main10") {
            hasHDR = true
        }

        // Also check video stream's displayTitle (streamType == 1) which often has HDR info
        if let part = first.Part?.first, let streams = part.Stream {
            for stream in streams where stream.streamType == 1 {
                let displayTitle = (stream.displayTitle ?? "").lowercased()
                if displayTitle.contains("dolby vision") || displayTitle.contains("dovi") || displayTitle.contains(" dv") {
                    hasDV = true
                }
                if displayTitle.contains("hdr") || displayTitle.contains("hlg") {
                    hasHDR = true
                }
            }
        }

        // Add badges - DV implies HDR so only add one
        if hasDV {
            extra.append("Dolby Vision")
        } else if hasHDR {
            extra.append("HDR")
        }

        let audioProfile = (first.audioProfile ?? "").lowercased()
        let audioCodec = (first.audioCodec ?? "").lowercased()
        if audioProfile.contains("atmos") || audioCodec.contains("atmos") || audioCodec.contains("truehd") {
            extra.append("Atmos")
        }
        addBadges(extra)
    }

    func extractEditionTitle(from media: [PlexMedia]) {
        guard let first = media.first else { return }
        // Priority 1: Use explicit editionTitle from API
        if let edition = first.editionTitle, !edition.isEmpty {
            self.editionTitle = edition
            return
        }
        // Priority 2: Parse from filename {edition-XXX} pattern
        if let filePath = first.Part?.first?.file {
            if let match = filePath.range(of: #"\{edition-([^}]+)\}"#, options: .regularExpression) {
                let fullMatch = String(filePath[match])
                // Extract the edition name between {edition- and }
                let start = fullMatch.index(fullMatch.startIndex, offsetBy: 9) // "{edition-".count
                let end = fullMatch.index(fullMatch.endIndex, offsetBy: -1) // remove "}"
                self.editionTitle = String(fullMatch[start..<end])
                return
            }
        }
        self.editionTitle = nil
    }

    func hydrateVersions(from media: [PlexMedia]) {
        print("🎞️ [hydrateVersions] Processing \(media.count) media item(s)")
        let vds = media.enumerated().map { versionDetail(from: $1, index: $0) }
        if !vds.isEmpty {
            versions = vds
            if activeVersionId == nil {
                activeVersionId = vds.first?.id
            }
            audioTracks = vds.first?.audioTracks ?? []
            subtitleTracks = vds.first?.subtitleTracks ?? []

            // Add CC badge if there are any subtitles
            if !subtitleTracks.isEmpty {
                addBadges(["CC"])
            }

            // Add SDH badge if any subtitle contains "SDH" in its name
            if subtitleTracks.contains(where: { $0.name.uppercased().contains("SDH") }) {
                addBadges(["SDH"])
            }

            print("✅ [hydrateVersions] Successfully populated \(vds.count) version(s): \(vds.map { $0.label }.joined(separator: ", "))")
            print("   Active version: \(activeVersionId ?? "nil"), \(audioTracks.count) audio track(s), \(subtitleTracks.count) subtitle(s)")
        } else {
            print("⚠️ [hydrateVersions] No versions created from media array")
        }
    }

    private func versionDetail(from mm: PlexMedia, index: Int, copy: PlexCopy? = nil) -> VersionDetail {
        let id = mm.id ?? String(index)
        let width = mm.width ?? 0
        let height = mm.height ?? 0
        let resoLabel: String? = {
            if width >= 3800 || height >= 2100 { return "4K" }
            if width >= 1900 || height >= 1000 { return "1080p" }
            if width >= 1260 || height >= 700 { return "720p" }
            if width > 0 && height > 0 { return "\(width)x\(height)" }
            return nil
        }()
        let vcodec = (mm.videoCodec ?? "").uppercased()
        let ach = mm.audioChannels.map { "\($0)CH" } ?? ""
        let labelParts = [resoLabel, vcodec.isEmpty ? nil : vcodec, ach.isEmpty ? nil : ach].compactMap { $0 }
        let part = mm.Part?.first
        let streams = part?.Stream ?? []
        let audio = streams.enumerated().filter { $0.element.streamType == 2 }.map { offset, stream -> Track in
            let name = stream.displayTitle ?? stream.languageTag ?? stream.language ?? String(localized: "Audio \(offset + 1)")
            return Track(id: stream.id ?? String(offset), name: name, language: stream.languageTag ?? stream.language)
        }
        let subs = streams.enumerated().filter { $0.element.streamType == 3 }.map { offset, stream -> Track in
            let name = stream.displayTitle ?? stream.languageTag ?? stream.language ?? String(localized: "Sub \(offset + 1)")
            return Track(id: stream.id ?? String(offset), name: name, language: stream.languageTag ?? stream.language)
        }
        // Get video stream displayTitle (streamType == 1) for HDR detection
        let videoDisplayTitle = streams.first { $0.streamType == 1 }?.displayTitle
        let sizeMB = part?.size.map { Double($0) / (1024.0 * 1024.0) }
        let tech = VersionDetail.TechnicalInfo(
            resolution: (width > 0 && height > 0) ? "\(width)x\(height)" : nil,
            videoCodec: mm.videoCodec,
            videoProfile: mm.videoProfile,
            videoDisplayTitle: videoDisplayTitle,
            audioCodec: mm.audioCodec,
            audioChannels: mm.audioChannels,
            bitrate: mm.bitrate,
            fileSizeMB: sizeMB,
            durationMin: mm.duration.map { Int($0 / 60000) },
            subtitleCount: subs.count,
            container: mm.container
        )
        let label = labelParts.isEmpty ? String(localized: "Version \(index + 1)") : labelParts.joined(separator: " ")
        return VersionDetail(id: copy?.id ?? id, label: label, technical: tech, audioTracks: audio, subtitleTracks: subs, copy: copy)
    }

    // MARK: - Copies on several servers

    /// The copy Play starts: the viewer's pick, else the best one (Settings › Plex › Preferred Copy).
    var preferredCopy: PlexCopy? { copies.first { $0.id == chosenCopyId } ?? copies.first }

    /// A film or an episode with more than one file: on several servers, or as several versions on one.
    var offersCopies: Bool {
        copies.count > 1 && ["movie", "episode"].contains(copies[0].item.type ?? "")
    }

    /// "Play From": this copy plays for the rest of the visit.
    func chooseCopy(_ id: String) {
        chosenCopyId = id
        showPreferredCopy()
    }

    /// `item`, played from this copy: the file, and where the title was last left on any server.
    func playing(_ item: MediaItem, from copy: PlexCopy, of copies: [PlexCopy]) -> MediaItem {
        MediaItem(
            id: copy.playId, title: item.title, type: item.type, thumb: item.thumb, art: item.art, year: item.year,
            rating: item.rating, duration: copy.item.duration ?? item.duration,
            viewOffset: (copies.latestProgress(for: copy) ?? copy.item).viewOffset, summary: item.summary,
            grandparentTitle: item.grandparentTitle, grandparentThumb: item.grandparentThumb,
            grandparentArt: item.grandparentArt, grandparentRatingKey: item.grandparentRatingKey,
            parentIndex: item.parentIndex, index: item.index, parentRatingKey: item.parentRatingKey,
            parentTitle: item.parentTitle, leafCount: item.leafCount, viewedLeafCount: item.viewedLeafCount,
            mediaIndex: copy.versions > 1 ? copy.mediaIndex : nil, editionTitle: item.editionTitle
        )
    }

    /// The files of a movie or an episode on every server, best first, for the version picker.
    func findCopies(of ratingKey: String) async -> [VersionDetail] {
        versionDetails(of: await FlixorCore.shared.plexPool.allCopies(of: ratingKey))
    }

    func versionDetails(of copies: [PlexCopy]) -> [VersionDetail] {
        copies.map { copy in
            let media = plexItemToMeta(copy.item).Media ?? []
            let index = media.indices.contains(copy.mediaIndex) ? copy.mediaIndex : 0
            guard media.indices.contains(index) else {
                return VersionDetail(id: copy.id, label: copy.qualityLine, technical: .unknown, audioTracks: [], subtitleTracks: [], copy: copy)
            }
            return versionDetail(from: media[index], index: index, copy: copy)
        }
    }

    func forgetCopies() {
        copiesTask?.cancel()
        copies = []
        chosenCopyId = nil
        isLoadingPlexSeasons = false
    }

    /// Looks for the title on the other servers; `copies` fills in as they answer.
    func watchCopies(of key: String) {
        copiesTask?.cancel()
        copies = []
        let token = loadToken
        copiesTask = Task { @MainActor [weak self] in
            for await found in FlixorCore.shared.plexPool.copies(of: key) {
                guard let self, !Task.isCancelled, token == self.loadToken else { return }
                await self.apply(copies: found, of: key)
            }
        }
    }

    /// Back from the player: where each copy was left has changed.
    func refreshCopies() async {
        guard offersCopies, let key = heroPlexRatingKey else { return }
        let token = loadToken
        await FlixorCore.shared.plexWatchSync.settle()
        let found = await FlixorCore.shared.plexPool.allCopies(of: key)
        guard token == loadToken, !found.isEmpty else { return }
        copies = found
    }

    private func apply(copies found: [PlexCopy], of key: String) async {
        copies = found
        guard found.count > 1 else { return }
        let pool = FlixorCore.shared.plexPool
        let type = found[0].item.type
        guard type == "show" || type == "season" else { return showPreferredCopy() }
        // One show: the seasons and episodes of every server (PlexSiblings).
        let before = pool.siblings(of: key)
        pool.link(found.map(\.key))
        guard pool.siblings(of: key) != before else { return }
        if type == "season" {
            if isSeason { await loadPlexEpisodes(seasonKey: key) }
        } else if !isLoadingPlexSeasons, !seasons.isEmpty {
            await loadPlexSeasons(showKey: key, keepSelection: true)
        }
    }

    /// The page's technical details describe the copy that plays.
    private func showPreferredCopy() {
        guard offersCopies, let copy = preferredCopy else { return }
        versions = versionDetails(of: copies)
        activeVersionId = copy.id
        guard let version = activeVersionDetail else { return }
        audioTracks = version.audioTracks
        subtitleTracks = version.subtitleTracks
        guard let media = plexItemToMeta(copy.item).Media, media.indices.contains(copy.mediaIndex) else { return }
        badges.removeAll { ["4K", "HDR", "Dolby Vision", "Atmos"].contains($0) }
        appendTechnicalBadges(from: [media[copy.mediaIndex]])
    }
}
