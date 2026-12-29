//
//  PlexSiblings.swift
//  FlixorKit
//
//  One show kept on several servers lists as one show: its seasons are the
//  union of every server's seasons, a season's episodes the union of every
//  server's episodes, and each episode is its best copy (PlexCopyRanker),
//  showing where it was last left on any server.
//
//  The pool remembers which shows and seasons are the same thing ("linked").
//  Details links a show once it has found its copies; asking for a linked
//  show's children links its seasons.
//

import Foundation

@MainActor
public extension PlexServerPool {
    /// These scoped keys are the same show (or the same season) on different servers.
    func link(_ keys: [String]) {
        dropStaleLinks()
        let group = Array(Set(keys.filter { !$0.isEmpty }))
        guard group.count > 1 else { return }
        let ordered = group.sorted { rank(of: PlexRef.split($0).serverId) < rank(of: PlexRef.split($1).serverId) }
        for key in ordered { links[key] = ordered }
    }

    /// The scoped keys of the same show or season on every server, `key` included; servers in the viewer's order.
    func siblings(of key: String) -> [String] {
        dropStaleLinks()
        return links[PlexRef.scopedKey(key)] ?? [PlexRef.scopedKey(key)]
    }

    /// Finds a show (or season) on the other servers and links what it finds, unless that was done
    /// already. For screens that reach a show without going through Details (the player's episode list).
    func linkCopies(of key: String) async {
        dropStaleLinks()
        let scoped = PlexRef.scopedKey(key)
        guard links[scoped] == nil, active.count > 1 else { return }
        let found = await allCopies(of: scoped).map(\.key)
        if found.count > 1 { link(found) } else if links[scoped] == nil { links[scoped] = [scoped] }
    }

    private func dropStaleLinks() {
        guard linksGeneration != generation else { return }
        linksGeneration = generation
        links = [:]
    }

    /// The seasons of a show or the episodes of a season, from every server that has it. Items are
    /// marked with their server. Seasons keep the key of the server that was asked when it has that
    /// season, so a list already on screen keeps its entries.
    func children(of key: String) async throws -> [PlexMediaItem] {
        let asked = PlexRef.scopedKey(key)
        let group = siblings(of: asked)
        var lists: [String: [PlexMediaItem]] = [:]
        var firstError: Error?
        await withTaskGroup(of: (String, Result<[PlexMediaItem], Error>).self) { tasks in
            for sibling in group {
                guard let target = resolve(sibling) else { continue }
                tasks.addTask {
                    do {
                        let items = try await target.service.getChildren(ratingKey: target.ratingKey)
                        return (sibling, .success(items.map { $0.scoped(to: target.serverId, service: target.service) }))
                    } catch {
                        return (sibling, .failure(error))
                    }
                }
            }
            for await (sibling, result) in tasks {
                switch result {
                case let .success(items): lists[sibling] = items
                case let .failure(error): if sibling == asked || firstError == nil { firstError = error }
                }
            }
        }
        if lists.isEmpty {
            throw firstError ?? PlexServerError.notFound
        }
        guard group.count > 1 else { return lists[asked] ?? [] }

        // Servers in the viewer's order; the asked one first among the seasons so its keys stay.
        let all = group.flatMap { lists[$0] ?? [] }
        var numbered: [Int: [PlexMediaItem]] = [:]
        var unnumbered: [PlexMediaItem] = []
        for item in all {
            if let index = item.index { numbered[index, default: []].append(item) } else { unnumbered.append(item) }
        }
        let askedServer = PlexRef.split(asked).serverId
        var merged: [PlexMediaItem] = []
        for index in numbered.keys.sorted() {
            let same = numbered[index] ?? []
            if same.first?.type == "season" {
                link(same.compactMap(\.ratingKey))
                let own = same.first { $0.ratingKey.map { PlexRef.split($0).serverId } == .some(askedServer) }
                merged.append(own ?? same[0])
            } else {
                merged += PlexMerge.fold([same], facts: factsSnapshot).map(\.item)
            }
        }
        return merged + unnumbered
    }

    /// The next episode to watch of a show, from whichever server is furthest along, as the best
    /// copy of that episode. nil when no server has the show in progress.
    func onDeck(ofShow key: String) async -> PlexMediaItem? {
        var candidates: [PlexMediaItem] = []
        await withTaskGroup(of: [PlexMediaItem].self) { tasks in
            for sibling in siblings(of: key) {
                guard let target = resolve(sibling) else { continue }
                tasks.addTask {
                    let items = (try? await target.service.getOnDeck()) ?? []
                    return items.filter { $0.grandparentRatingKey == target.ratingKey }
                        .map { $0.scoped(to: target.serverId, service: target.service) }
                }
            }
            for await items in tasks { candidates += items }
        }
        let furthest = candidates.max { a, b in
            let first = (a.parentIndex ?? 0, a.index ?? 0), second = (b.parentIndex ?? 0, b.index ?? 0)
            return first != second ? first < second : (a.viewOffset ?? 0) < (b.viewOffset ?? 0)
        }
        guard let furthest, siblings(of: key).count > 1,
              let seasonNumber = furthest.parentIndex, let number = furthest.index else { return furthest }
        // The same episode as the union lists it: its best copy, with the latest position.
        guard let seasons = try? await children(of: key),
              let season = seasons.first(where: { $0.index == seasonNumber })?.ratingKey,
              let episode = try? await children(of: season).first(where: { $0.index == number }) else { return furthest }
        return episode
    }
}
