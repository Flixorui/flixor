//
//  StageBrowseHeader.swift
//  FlixorTV
//
//  The Mac's browse header (LibraryFilterBarView, MyListView) at TV scale:
//  the page names as large text tabs, the current one bright with its count
//  beside it and the others dimmed; small controls on the right of the same
//  line (search, menus, the grid/list toggle); and a row of small chips under
//  it. Screens keep the tabs and controls as one FocusBoard row, left to
//  right, and the chips as another.
//

import SwiftUI

/// One stop on the header line.
struct StageHeaderItem: Identifiable {
    enum Kind {
        /// A page name ("Movies"), with its count while it is the current one.
        case tab(title: String, count: String?, selected: Bool)
        /// The round search button, or the search text while searching.
        case search(query: String)
        /// The Mac's pill menu: "Year  Any ⌄", "⇅ Newest added ⌄".
        case menu(label: String?, value: String, systemImage: String?, active: Bool)
        /// One half of the grid/list toggle.
        case segment(systemImage: String, selected: Bool)
    }

    let id: String
    let kind: Kind
    /// What VoiceOver says for it.
    let spoken: String

    var isTab: Bool { if case .tab = kind { return true }; return false }
    var isSegment: Bool { if case .segment = kind { return true }; return false }
}

/// A chip under the header line: "All", "Action", "Movies 12".
struct StageHeaderChip: Identifiable {
    let id: Int
    let title: String
    var count: String?
    var selected = false
}

enum StageBrowseHeaderMetrics {
    /// Top of the header line, under the floating top bar.
    static let lineTop: CGFloat = 146
    static let lineHeight: CGFloat = 72
    static let chipsGap: CGFloat = 16
    static let chipHeight: CGFloat = 44
    /// Space between the header and the first line of the grid.
    static let gridGap: CGFloat = 38

    /// Where the grid starts.
    static func gridTop(hasChips: Bool) -> CGFloat {
        lineTop + lineHeight + (hasChips ? chipsGap + chipHeight : 0) + gridGap
    }
}

/// The header line: tabs on the left, controls on the right.
struct StageBrowseHeaderLine: View {
    let items: [StageHeaderItem]
    /// The item with focus, or nil while focus is elsewhere.
    let focused: Int?
    let nudge: EdgeNudge?
    /// How many names the page has, shown or not (a search shows only the current one).
    var tabTotal: Int?
    @Environment(\.flixorTheme) private var theme

    /// How wide each name is in the sliding strip, by its place on the line. Widths, not places:
    /// a place moves with the strip, and the strip would then chase it.
    @State private var tabWidths: [Int: CGFloat] = [:]
    @State private var stripWidth: CGFloat = 0

    /// Four or more names start smaller; the names step down further if the
    /// line still does not fit. Past that the names slide like a row (many
    /// libraries, or several servers).
    private var tabSizes: [CGFloat] {
        let first: CGFloat = (tabTotal ?? items.filter(\.isTab).count) >= 4 ? 40 : 46
        return [first, 36, Self.stripSize].filter { $0 <= first }
    }

    private static let stripSize: CGFloat = 32
    /// How much of the name before shows, fading, once the strip has slid.
    private static let stripPeek: CGFloat = 72
    private static let stripFade: CGFloat = 56

    var body: some View {
        let indexed = Array(items.enumerated())
        let tabs = indexed.filter { $0.element.isTab }
        let controls = indexed.filter { !$0.element.isTab && !$0.element.isSegment }
        let segments = indexed.filter { $0.element.isSegment }
        HStack(alignment: .center, spacing: 0) {
            ViewThatFits(in: .horizontal) {
                ForEach(tabSizes, id: \.self) { size in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        ForEach(tabs, id: \.element.id) { index, item in
                            tab(item, size: size, focused: focused == index)
                        }
                    }
                }
                strip(tabs)
            }
            // The focus capsule's padding sits outside the text column.
            .padding(.leading, -20)
            // The names get the line's width before the spacer does.
            .layoutPriority(1)
            Spacer(minLength: 24)
            HStack(spacing: 14) {
                ForEach(controls, id: \.element.id) { index, item in
                    control(item, focused: focused == index)
                }
                if !segments.isEmpty {
                    HStack(spacing: 0) {
                        ForEach(segments, id: \.element.id) { index, item in
                            segment(item, focused: focused == index)
                        }
                    }
                    .padding(3)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1.5))
                }
            }
            .fixedSize()
        }
        .frame(height: StageBrowseHeaderMetrics.lineHeight)
    }

    /// The names when they do not fit the line: the strip slides so the focused name (the current
    /// one while focus is elsewhere) leads, as a row does; it stops when the last name reaches the
    /// right edge. Names past either edge fade out.
    private func strip(_ tabs: [(offset: Int, element: StageHeaderItem)]) -> some View {
        let current = tabs.first { item in
            if case .tab(_, _, true) = item.element.kind { return true }
            return false
        }
        let target = tabs.first { $0.offset == focused } ?? current ?? tabs.first
        let gap = Self.stripGap
        let widths = tabs.map { tabWidths[$0.offset] ?? 0 }
        let content = widths.reduce(0, +) + gap * CGFloat(max(0, tabs.count - 1))
        let before = tabs.firstIndex { $0.offset == target?.offset } ?? 0
        let start = widths.prefix(before).reduce(0, +) + gap * CGFloat(before)
        let furthest = max(0, content - stripWidth)
        let shift = start > 0 ? min(max(0, start - Self.stripPeek), furthest) : 0
        let more = furthest - shift > 0.5
        return Color.clear
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { stripWidth = $0 }
            .overlay(alignment: .leading) {
                HStack(alignment: .firstTextBaseline, spacing: gap) {
                    ForEach(tabs, id: \.element.id) { index, item in
                        tab(item, size: Self.stripSize, focused: focused == index)
                            .onGeometryChange(for: CGFloat.self) { $0.size.width.rounded() } action: { tabWidths[index] = $0 }
                    }
                }
                .fixedSize()
                .offset(x: -shift)
            }
            .mask {
                // Room around the line for the focused name's growth and shadow, where no name fades.
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                        .frame(width: shift > 0 ? Self.stripFade : 0)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                        .frame(width: more ? Self.stripFade : 0)
                }
                .padding(.vertical, -40)
                .padding(.leading, shift > 0 ? 0 : -24)
                .padding(.trailing, more ? 0 : -24)
            }
            .animation(StageMotion.rowSlide, value: shift)
    }

    private static let stripGap: CGFloat = 12

    @ViewBuilder
    private func tab(_ item: StageHeaderItem, size: CGFloat, focused: Bool) -> some View {
        if case let .tab(title, count, selected) = item.kind {
            // The count sits inside the focus capsule, so the two never overlap.
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title)
                    .font(.stage(size, .heavy))
                    .tracking(-1)
                    .lineLimit(1)
                    .fixedSize()
                    .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (selected ? theme.textPrimary : Color.white.opacity(0.38)))
                if let count {
                    Text(count)
                        .font(.stage(24, .semibold))
                        .monospacedDigit()
                        .foregroundStyle(focused ? Color(hex: 0x0A0A0A).opacity(0.55) : theme.textTertiary)
                        .fixedSize()
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 2)
            .background {
                if focused {
                    Capsule().fill(Color.white).shadow(color: .black.opacity(0.4), radius: 15, x: 0, y: 10)
                }
            }
            .scaleEffect(focused ? 1.04 : 1)
            .edgeNudge(nudge, active: focused)
            .animation(StageMotion.focusSpring, value: focused)
        }
    }

    @ViewBuilder
    private func control(_ item: StageHeaderItem, focused: Bool) -> some View {
        let ink = focused ? Color(hex: 0x0A0A0A) : theme.textPrimary
        let dim = focused ? Color(hex: 0x0A0A0A).opacity(0.6) : theme.textTertiary
        Group {
            switch item.kind {
            case .search(let query) where query.isEmpty:
                Image(systemName: "magnifyingglass")
                    .font(.stage(22, .semibold))
                    .foregroundStyle(ink)
                    .frame(width: 52, height: 52)
                    .background(Circle().fill(focused ? Color.white : Color.white.opacity(0.1)))
                    .overlay(Circle().strokeBorder(focused ? Color.clear : Color.white.opacity(0.12), lineWidth: 1.5))
            case .search(let query):
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").font(.stage(19, .semibold)).foregroundStyle(dim)
                    Text(query).font(.stage(21, .semibold)).foregroundStyle(ink).lineLimit(1).truncationMode(.tail)
                    Image(systemName: "xmark.circle.fill").font(.stage(19)).foregroundStyle(dim)
                }
                .padding(.horizontal, 20)
                .frame(maxWidth: 380)
                .frame(height: 52)
                .background(pill(focused))
            case let .menu(label, value, systemImage, active):
                HStack(spacing: 9) {
                    if active { Circle().fill(focused ? Color(hex: 0x0A0A0A) : theme.accent).frame(width: 9, height: 9) }
                    if let systemImage { Image(systemName: systemImage).font(.stage(18, .semibold)).foregroundStyle(dim) }
                    if let label { Text(label).font(.stage(21, .medium)).foregroundStyle(dim) }
                    Text(value).font(.stage(21, .semibold)).foregroundStyle(ink).lineLimit(1)
                    Image(systemName: "chevron.down").font(.stage(13, .bold)).foregroundStyle(dim)
                }
                .fixedSize()
                .padding(.horizontal, 20)
                .frame(height: 52)
                .background(pill(focused))
            case .tab, .segment:
                EmptyView()
            }
        }
        .scaleEffect(focused ? StageMotion.focusScaleControl : 1)
        .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 16, x: 0, y: 10)
        .edgeNudge(nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    private func pill(_ focused: Bool) -> some View {
        Capsule()
            .fill(focused ? Color.white : Color.white.opacity(0.1))
            .overlay(Capsule().strokeBorder(focused ? Color.clear : Color.white.opacity(0.12), lineWidth: 1.5))
    }

    @ViewBuilder
    private func segment(_ item: StageHeaderItem, focused: Bool) -> some View {
        if case let .segment(systemImage, selected) = item.kind {
            Image(systemName: systemImage)
                .font(.stage(20, .semibold))
                .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (selected ? theme.textPrimary : theme.textTertiary))
                .frame(width: 58, height: 46)
                .background {
                    if focused {
                        Capsule().fill(Color.white).shadow(color: .black.opacity(0.45), radius: 12, x: 0, y: 8)
                    } else if selected {
                        Capsule().fill(Color.white.opacity(0.18))
                    }
                }
                .scaleEffect(focused ? StageMotion.focusScaleControl : 1)
                .zIndex(focused ? 1 : 0)
                .edgeNudge(nudge, active: focused)
                .animation(StageMotion.focusSpring, value: focused)
        }
    }
}

/// The row of small chips under the header line. It shifts so the focused
/// chip stays in view; chips past the right edge fade out.
struct StageHeaderChipRow: View {
    let chips: [StageHeaderChip]
    /// The chip with focus, or nil while focus is elsewhere.
    let focused: Int?
    /// While focus is elsewhere, the row keeps the selected chip in view.
    var resting: Int { chips.first(where: \.selected)?.id ?? 0 }
    let nudge: EdgeNudge?

    var body: some View {
        let first = max(0, (focused ?? resting) - 8)
        HStack(spacing: 10) {
            ForEach(chips.filter { $0.id >= first }) { chip in
                StageSmallChip(title: chip.title, count: chip.count, selected: chip.selected, focused: focused == chip.id)
                    .edgeNudge(nudge, active: focused == chip.id)
            }
        }
        .frame(width: StageMetrics.screen.width - StageMetrics.gutter * 2, height: StageBrowseHeaderMetrics.chipHeight, alignment: .leading)
        // Room for the focused chip's growth and nudge on every side.
        .stageClip(x: 24, y: 14, fade: .trailing)
        .animation(StageMotion.rowSlide, value: first)
    }
}

/// The Mac's compact genre chip at TV scale: accent tint when selected, white when focused.
struct StageSmallChip: View {
    let title: String
    var count: String?
    let selected: Bool
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        HStack(spacing: 8) {
            Text(title).font(.stage(20, .semibold)).lineLimit(1)
            if let count {
                Text(count).font(.stage(18, .medium)).monospacedDigit()
                    .foregroundStyle(focused ? Color(hex: 0x0A0A0A).opacity(0.55) : theme.textTertiary)
            }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (selected ? theme.textPrimary : theme.textSecondary))
        .fixedSize()
        .padding(.horizontal, 18)
        .frame(height: StageBrowseHeaderMetrics.chipHeight)
        .background(Capsule().fill(focused ? Color.white : (selected ? theme.accent.opacity(0.26) : Color.white.opacity(0.08))))
        .overlay(Capsule().strokeBorder(focused ? Color.clear : (selected ? theme.accent : Color.white.opacity(0.12)), lineWidth: 1.5))
        .scaleEffect(focused ? 1.1 : 1)
        .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 12, x: 0, y: 8)
        .animation(StageMotion.focusSpring, value: focused)
    }
}
