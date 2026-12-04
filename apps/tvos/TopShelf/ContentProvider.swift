//
//  ContentProvider.swift
//  Flixor Top Shelf
//
//  The Top Shelf extension: reads the snapshot the app wrote into the App
//  Group container (TopShelfSnapshot.swift) and turns it into rows of 16:9
//  items (Continue Watching first) or a carousel of Home's featured titles.
//  No network, no Keychain: the system fetches the image URLs itself.
//

import Foundation
import TVServices
import os

final class ContentProvider: TVTopShelfContentProvider {
    private static let log = Logger(subsystem: "xyz.flixor.tv.TopShelf", category: "TopShelf")

    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        guard let snapshot = TopShelfSnapshot.read() else {
            Self.log.notice("[TopShelf] extension: no snapshot yet")
            completionHandler(nil)
            return
        }
        switch snapshot.style {
        case .off:
            Self.log.notice("[TopShelf] extension: off")
            completionHandler(nil)
        case .carousel where !snapshot.featured.isEmpty:
            Self.log.notice("[TopShelf] extension: carousel with \(snapshot.featured.count) titles")
            completionHandler(TVTopShelfCarouselContent(style: .actions, items: snapshot.featured.map(Self.carouselItem)))
        default:
            let sections = snapshot.sections.filter { !$0.items.isEmpty }.map(Self.collection)
            Self.log.notice("[TopShelf] extension: \(sections.count) sections, \(sections.reduce(0) { $0 + $1.items.count }) items")
            completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
        }
    }

    private static func collection(_ section: TopShelfSnapshot.Section) -> TVTopShelfItemCollection<TVTopShelfSectionedItem> {
        let collection = TVTopShelfItemCollection(items: section.items.map(sectionedItem))
        collection.title = section.title
        return collection
    }

    private static func sectionedItem(_ entry: TopShelfSnapshot.Item) -> TVTopShelfSectionedItem {
        let item = TVTopShelfSectionedItem(identifier: entry.id)
        item.title = entry.title
        item.imageShape = .hdtv
        apply(entry, to: item)
        if let progress = entry.progress { item.playbackProgress = min(max(progress, 0), 1) }
        return item
    }

    private static func carouselItem(_ entry: TopShelfSnapshot.Item) -> TVTopShelfCarouselItem {
        let item = TVTopShelfCarouselItem(identifier: entry.id)
        item.title = entry.title
        item.contextTitle = entry.context
        item.summary = entry.summary
        if let duration = entry.duration, duration > 0 { item.duration = duration }
        if let year = entry.year { item.creationDate = Calendar(identifier: .gregorian).date(from: DateComponents(year: year)) }
        apply(entry, to: item)
        return item
    }

    private static func apply(_ entry: TopShelfSnapshot.Item, to item: TVTopShelfItem) {
        if let one = entry.image1x.flatMap(URL.init(string:)) { item.setImageURL(one, for: .screenScale1x) }
        if let two = (entry.image2x ?? entry.image1x).flatMap(URL.init(string:)) { item.setImageURL(two, for: .screenScale2x) }
        if let play = URL(string: entry.playURL) { item.playAction = TVTopShelfAction(url: play) }
        if let display = URL(string: entry.displayURL) { item.displayAction = TVTopShelfAction(url: display) }
    }
}
