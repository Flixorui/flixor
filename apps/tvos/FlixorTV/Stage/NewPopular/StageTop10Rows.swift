//
//  StageTop10Rows.swift
//  FlixorTV
//
//  The Mac's Top 10 Lists rows (StreamingAvailabilityStore: FlixPatrol and
//  Streaming Availability charts, "New on" rows) as Stage rows: ranked posters
//  with their numerals for the Top 10 charts, posters for "New on". New & Popular
//  shows them; Home (worker home) asks for the same rows with `homeRows()`.
//

import FlixorKit
import SwiftUI

@MainActor
enum StageTop10Rows {
    /// Posted when the lists or their settings change, so screens load them again
    /// (the Mac's StreamingAvailabilityStore.didUpdateNotification).
    static var didChange: Notification.Name { StreamingAvailabilityStore.didUpdateNotification }

    static func changed() {
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    /// The Top 10 and "New on" rows for Home, in the Mac's order. Cached lists
    /// come back at once; due ones are fetched within the call budget. Empty
    /// when Top 10 Lists is off or has no source.
    static func homeRows() async -> [StageHomeController.Row] {
        let store = StreamingAvailabilityStore.shared
        guard store.isActive else { return [] }
        return await store.sections().map(row)
    }

    /// Rows already saved on this Apple TV, without any network.
    static func cachedRows() -> [StageHomeController.Row] {
        StreamingAvailabilityStore.shared.cachedSections().map(row)
    }

    /// Home's one call (worker home): the rows saved on this Apple TV, at once.
    /// Lists that are due are fetched in the background, and every Home that
    /// asked is rebuilt when they arrive or when Settings changes them.
    static func homeRows(for home: StageHomeController) -> [StageHomeController.Row] {
        homes.removeAll { $0.controller == nil }
        if !homes.contains(where: { $0.controller === home }) { homes.append(WeakHome(controller: home)) }
        observeChanges()
        refreshIfDue()
        return StreamingAvailabilityStore.shared.isActive ? cachedRows() : []
    }

    private struct WeakHome { weak var controller: StageHomeController? }
    private static var homes: [WeakHome] = []
    private static var nextRefresh = Date.distantPast
    private static var refreshing = false
    private static var observer: NSObjectProtocol?

    private static func observeChanges() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: didChange, object: nil, queue: .main) { _ in
            Task { @MainActor in
                nextRefresh = .distantPast
                homes.forEach { $0.controller?.rebuild() }
            }
        }
    }

    /// The store keeps each list until its refresh interval; this only decides
    /// how often Home asks it to look (it spends no calls on fresh lists).
    private static func refreshIfDue() {
        let store = StreamingAvailabilityStore.shared
        guard store.isActive, !refreshing, Date() >= nextRefresh else { return }
        refreshing = true
        Task {
            _ = await store.sections()
            refreshing = false
            nextRefresh = Date().addingTimeInterval(10 * 60)
            homes.forEach { $0.controller?.rebuild() }
        }
    }

    private static func row(_ section: LibrarySection) -> StageHomeController.Row {
        let ranked = section.id.hasPrefix(StreamingAvailabilityStore.rowIdPrefix + "top-")
        return StageHomeController.Row(id: section.id, title: section.title, kind: ranked ? .ranked : .poster, items: section.items)
    }
}
