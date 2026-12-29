//
//  StagePlexNotes.swift
//  FlixorTV
//
//  DEBUG `-stagePlexNotes`: keeps two short lists in the app's defaults so a
//  check on real servers can read them from the simulator's container (the
//  app's console is not captured there):
//    stage.debug.plexCopies    titles Home found on several servers, with the servers' names
//    stage.debug.plexSyncLog   what the watch-state sync wrote to other servers
//  Titles and server names only. Remove both keys after the check.
//

#if DEBUG
import FlixorKit
import Foundation

@MainActor
enum StagePlexNotes {
    static let copiesKey = "stage.debug.plexCopies"
    static let syncKey = "stage.debug.plexSyncLog"
    static let isOn = ProcessInfo.processInfo.arguments.contains("-stagePlexNotes")

    /// Called once the stored session is restored.
    static func startIfAsked() {
        guard isOn else { return }
        UserDefaults.standard.removeObject(forKey: copiesKey)
        UserDefaults.standard.removeObject(forKey: syncKey)
        FlixorCore.shared.plexWatchSync.log = { line in
            print("[PlexSync] \(line)")
            append(line, to: syncKey, limit: 40)
        }
    }

    /// A title Home folded from several servers' copies.
    static func noteCopies(_ title: PlexMergedTitle) {
        guard isOn, title.copies.count > 1 else { return }
        let pool = FlixorCore.shared.plexPool
        let servers = title.copies.compactMap { copy -> String? in
            guard let key = copy.ratingKey else { return nil }
            return "\(pool.name(of: PlexRef.split(key).serverId ?? PlexRef.homeServerId) ?? "home") \(PlexCopyQuality(copy).label)"
        }
        let name = [title.item.grandparentTitle, title.item.title].compactMap { $0 }.joined(separator: " - ")
        append("\(title.item.type ?? "?") | \(name) | \(servers.joined(separator: ", "))", to: copiesKey, limit: 60)
    }

    private static func append(_ line: String, to key: String, limit: Int) {
        var lines = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !lines.contains(line) else { return }
        lines.append(line)
        UserDefaults.standard.set(Array(lines.suffix(limit)), forKey: key)
    }
}
#endif
