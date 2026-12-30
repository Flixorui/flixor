//
//  PlexThumbnailIndex.swift
//  FlixorMac
//
//  The seek-bar pictures a Plex server made in advance (its BIF index), downloaded once and
//  read from disk. Shared with the Apple TV app.
//

import CoreGraphics
import CryptoKit
import Foundation
import ImageIO

/// A parsed BIF file (Roku's trick-play format, which Plex serves): the JPEG
/// slices stay in the (memory-mapped) data; nothing is decoded up front.
struct PlexThumbnailIndex {
    let data: Data
    /// Frame times in seconds, ascending, with the byte range of each JPEG.
    let times: [Double]
    let ranges: [Range<Int>]

    private static let magic: [UInt8] = [0x89, 0x42, 0x49, 0x46, 0x0D, 0x0A, 0x1A, 0x0A]

    static func parse(_ data: Data) -> PlexThumbnailIndex? {
        guard data.count > 64, Array(data.prefix(8)) == magic else { return nil }
        func u32(_ offset: Int) -> UInt32 {
            data.withUnsafeBytes { raw in
                var value: UInt32 = 0
                withUnsafeMutableBytes(of: &value) { $0.copyMemory(from: UnsafeRawBufferPointer(rebasing: raw[(raw.startIndex + offset)..<(raw.startIndex + offset + 4)])) }
                return UInt32(littleEndian: value)
            }
        }
        let count = Int(u32(12))
        let multiplier = Double(u32(16) == 0 ? 1000 : u32(16))
        guard count > 0, 64 + (count + 1) * 8 <= data.count else { return nil }
        var times: [Double] = []
        var ranges: [Range<Int>] = []
        times.reserveCapacity(count)
        ranges.reserveCapacity(count)
        for i in 0..<count {
            let entry = 64 + i * 8
            let start = Int(u32(entry + 4))
            let end = Int(u32(entry + 12))
            guard start < end, end <= data.count else { continue }
            times.append(Double(u32(entry)) * multiplier / 1000)
            ranges.append(start..<end)
        }
        return times.isEmpty ? nil : PlexThumbnailIndex(data: data, times: times, ranges: ranges)
    }

    /// The last frame at or before `seconds` (the first one before the first frame).
    func frame(at seconds: Double) -> (time: Double, jpeg: Data)? {
        guard !times.isEmpty else { return nil }
        var low = 0, high = times.count - 1
        while low < high {
            let mid = (low + high + 1) / 2
            if times[mid] <= seconds { low = mid } else { high = mid - 1 }
        }
        let range = ranges[low]
        return (times[low], data.subdata(in: (data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound)))
    }
}

/// Finds, downloads and caches Plex BIF files (Caches/PlexBIF, oldest files go past 120 MB).
@MainActor
enum PlexThumbnailIndexStore {
    private static let folder: URL = {
        let url = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("PlexBIF", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
    private static let limitBytes = 120 * 1024 * 1024

    static func index(baseURL: String, token: String, ratingKey: String, mediaIndex: Int) async -> PlexThumbnailIndex? {
        do {
            guard let part = try await indexedPart(baseURL: baseURL, token: token, ratingKey: ratingKey, mediaIndex: mediaIndex) else {
                AppLogger.shared.info("[Player] thumbnail: no BIF index for this Plex title")
                return nil
            }
            let digest = SHA256.hash(data: Data(baseURL.utf8)).prefix(6).map { String(format: "%02x", $0) }.joined()
            guard let url = URL(string: "\(baseURL)/library/parts/\(part.id)/indexes/\(part.index)") else { return nil }
            return await index(download: url, headers: ["X-Plex-Token": token], name: "\(digest)-\(part.id)-\(part.index)")
        } catch {
            AppLogger.shared.info("[Player] thumbnail: BIF unavailable (\((error as NSError).domain) \((error as NSError).code))")
            return nil
        }
    }

    /// The BIF at `url` (headers carry the token), downloaded once into Caches/PlexBIF/<name>.bif
    /// and read memory-mapped.
    static func index(download url: URL, headers: [String: String], name: String) async -> PlexThumbnailIndex? {
        let file = folder.appendingPathComponent("\(name).bif")
        do {
            if !FileManager.default.fileExists(atPath: file.path) {
                var request = URLRequest(url: url, timeoutInterval: 30)
                headers.forEach { request.setValue($0.value, forHTTPHeaderField: $0.key) }
                let started = Date()
                let (temp, response) = try await URLSession.shared.download(for: request)
                guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                    try? FileManager.default.removeItem(at: temp)
                    AppLogger.shared.info("[Player] thumbnail: BIF download refused (\((response as? HTTPURLResponse)?.statusCode ?? 0))")
                    return nil
                }
                try? FileManager.default.removeItem(at: file)
                try FileManager.default.moveItem(at: temp, to: file)
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                AppLogger.shared.info("[Player] thumbnail: BIF fetched \(size / 1024) KB in \(Int(Date().timeIntervalSince(started) * 1000)) ms")
                trim(keeping: file)
            } else {
                try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: file.path)
            }
            let data = try Data(contentsOf: file, options: .alwaysMapped)
            guard let index = PlexThumbnailIndex.parse(data) else {
                try? FileManager.default.removeItem(at: file)
                AppLogger.shared.info("[Player] thumbnail: BIF unreadable, removed")
                return nil
            }
            AppLogger.shared.info("[Player] thumbnail: BIF ready, \(index.times.count) pictures")
            return index
        } catch {
            AppLogger.shared.info("[Player] thumbnail: BIF unavailable (\((error as NSError).domain) \((error as NSError).code))")
            return nil
        }
    }

    /// The first part's id and its index name ("sd") when the server made thumbnails for it.
    private static func indexedPart(baseURL: String, token: String, ratingKey: String, mediaIndex: Int) async throws -> (id: Int, index: String)? {
        guard let url = URL(string: "\(baseURL)/library/metadata/\(ratingKey)") else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(token, forHTTPHeaderField: "X-Plex-Token")
        let (data, _) = try await URLSession.shared.data(for: request)
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let container = root["MediaContainer"] as? [String: Any],
              let metadata = (container["Metadata"] as? [[String: Any]])?.first,
              let files = metadata["Media"] as? [[String: Any]],
              let media = files.indices.contains(mediaIndex) ? files[mediaIndex] : files.first,
              let part = (media["Part"] as? [[String: Any]])?.first,
              let id = (part["id"] as? Int) ?? (part["id"] as? String).flatMap(Int.init),
              let indexes = part["indexes"] as? String, !indexes.isEmpty else { return nil }
        let name = indexes.split(separator: ",").map(String.init).first { $0 == "sd" } ?? String(indexes.split(separator: ",").first ?? "sd")
        return (id, name)
    }

    private static func trim(keeping current: URL) {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey]
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else { return }
        let entries = files.compactMap { url -> (URL, Int, Date)? in
            guard let values = try? url.resourceValues(forKeys: Set(keys)) else { return nil }
            return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
        }.sorted { $0.2 > $1.2 }
        var total = 0
        for (url, size, _) in entries {
            total += size
            if total > limitBytes, url != current { try? FileManager.default.removeItem(at: url) }
        }
    }
}

enum ThumbnailDecode {
    /// Decodes one JPEG at most `maxWidth` wide (ImageIO, no full-size intermediate).
    nonisolated static func jpeg(_ data: Data, maxWidth: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxWidth,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
