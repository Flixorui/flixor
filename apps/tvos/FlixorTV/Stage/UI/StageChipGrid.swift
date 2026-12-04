//
//  StageChipGrid.swift
//  FlixorTV
//
//  A page of the Mac's browse kind: a title, a row of chips (filters, sort),
//  and a grid under them. Focus lives in a FocusBoard whose rows are "chips"
//  and "line-0", "line-1", ...
//

import SwiftUI

struct StageChipModel: Identifiable {
    let id: Int
    let title: String
    var selected = false
    /// Draws a divider before this chip.
    var startsGroup = false
}

enum StageChipGrid {
    static let chipsRow = "chips"

    static func lineRow(_ line: Int) -> String { "line-\(line)" }

    /// Board rows for a chip row over a grid.
    static func rows(chips: Int, items: Int, columns: Int) -> [BoardRow] {
        var rows = [BoardRow(id: chipsRow, count: chips)]
        let lines = (items + columns - 1) / max(1, columns)
        for line in 0..<lines {
            rows.append(BoardRow(id: lineRow(line), count: min(columns, items - line * columns), isGrid: true))
        }
        return rows
    }

    /// The grid line that has focus, or nil while focus is on the chips.
    @MainActor
    static func focusedLine(_ board: FocusBoard) -> Int? {
        guard let row = board.currentRow, row.isGrid else { return nil }
        return Int(row.id.dropFirst(5))
    }
}

struct StagePortrait {
    let imageURL: URL?
    var facts: [String] = []
    var biography: String?
}

struct StageChipGridView<Cell: View>: View {
    let title: String
    var subtitle: String?
    let chips: [StageChipModel]
    @ObservedObject var board: FocusBoard
    let hasFocus: Bool
    let columns: Int
    let itemCount: Int
    let cellSize: CGSize
    var isLoading = false
    var emptyTitle = "Nothing here yet"
    var emptyMessage: String?
    /// A line under the title on the right (what Play/Pause does here).
    var hint: String?
    /// A person's page: their portrait beside the title, and a few lines about them.
    var portrait: StagePortrait?
    /// Content between the title and the chips (a person's "Known for" row), and
    /// its height. Off unless a page passes it.
    var aboveChips: AnyView?
    var aboveChipsHeight: CGFloat = 0
    @ViewBuilder let cell: (_ index: Int, _ focused: Bool) -> Cell
    @Environment(\.flixorTheme) private var theme

    private let gap: CGFloat = 28
    private let headerHeight: CGFloat = 330
    /// Where the focused line sits once the header has scrolled away.
    private let focusLineTop: CGFloat = 250
    /// Card, the title under it, and the space to the next line.
    private var linePitch: CGFloat { cellSize.height + 96 }
    private var lineCount: Int { (itemCount + columns - 1) / max(1, columns) }

    var body: some View {
        let line = StageChipGrid.focusedLine(board) ?? 0
        let extra = aboveChips == nil ? 0 : aboveChipsHeight + 20
        // With content above the chips, the first line also scrolls into place.
        let scrolls = line >= 1 || (extra > 0 && StageChipGrid.focusedLine(board) != nil)
        let scroll = scrolls ? headerHeight + extra + CGFloat(line) * linePitch - focusLineTop : 0

        ZStack(alignment: .topLeading) {
            theme.background
            LinearGradient(colors: [theme.surface, theme.background], startPoint: .top, endPoint: .center)

            VStack(alignment: .leading, spacing: 0) {
                Group {
                    if let portrait {
                        portraitHeader(portrait)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 20) {
                            Text(title).font(.stage(56, .heavy)).tracking(-1.5).foregroundStyle(theme.textPrimary)
                            if let subtitle {
                                Text(subtitle).font(.stage(22, .semibold)).foregroundStyle(theme.textTertiary)
                            }
                            Spacer()
                            if let hint {
                                Text(hint).font(.stage(20, .medium)).foregroundStyle(theme.textTertiary)
                            }
                        }
                        .padding(.top, 160)
                    }
                }
                .frame(height: 230, alignment: .bottomLeading)

                if let aboveChips {
                    aboveChips
                        .frame(height: aboveChipsHeight, alignment: .topLeading)
                        .padding(.top, 20)
                }

                chipRow
                    .frame(height: 54)
                    .padding(.top, 20)

                grid(focusedLine: line)
                    .padding(.top, 26)
            }
            .padding(.horizontal, StageMetrics.gutter)
            .frame(width: StageMetrics.screen.width, alignment: .topLeading)
            .offset(y: -scroll)
            .animation(StageMotion.rowTravel, value: scroll)

            if itemCount == 0 {
                VStack(spacing: 14) {
                    if isLoading {
                        ProgressView().scaleEffect(1.6)
                    } else {
                        Text(emptyTitle).font(.stage(34, .bold)).foregroundStyle(theme.textPrimary)
                        if let emptyMessage {
                            Text(emptyMessage).font(.stage(24, .medium)).foregroundStyle(theme.textSecondary)
                        }
                    }
                }
                .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
                .offset(y: 80)
            }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
    }

    private func portraitHeader(_ portrait: StagePortrait) -> some View {
        HStack(alignment: .center, spacing: 36) {
            CachedAsyncImage(url: portrait.imageURL, contentMode: .fill, showsErrorView: false) {
                ZStack {
                    theme.surfaceElevated
                    Image(systemName: "person.fill").font(.stage(64)).foregroundStyle(theme.textTertiary)
                }
            }
            .frame(width: 176, height: 176)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.16), lineWidth: 1.5))

            VStack(alignment: .leading, spacing: 8) {
                HStack(alignment: .firstTextBaseline, spacing: 20) {
                    Text(title).font(.stage(56, .heavy)).tracking(-1.5).foregroundStyle(theme.textPrimary).lineLimit(1)
                    if let subtitle {
                        Text(subtitle).font(.stage(22, .semibold)).foregroundStyle(theme.textTertiary)
                    }
                }
                if !portrait.facts.isEmpty {
                    Text(portrait.facts.joined(separator: "  ·  "))
                        .font(.stage(22, .semibold))
                        .foregroundStyle(theme.textSecondary)
                        .lineLimit(1)
                }
                if let biography = portrait.biography, !biography.isEmpty {
                    Text(biography)
                        .font(.stage(21))
                        .lineSpacing(4)
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(2)
                        .frame(maxWidth: 1300, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.top, 44)
    }

    private var chipRow: some View {
        HStack(spacing: 14) {
            ForEach(chips) { chip in
                if chip.id > 0, chip.startsGroup {
                    Rectangle().fill(Color.white.opacity(0.16)).frame(width: 1.5, height: 30).padding(.horizontal, 8)
                }
                let focused = hasFocus && board.isFocused(StageChipGrid.chipsRow, chip.id)
                StageChip(title: chip.title, selected: chip.selected, focused: focused)
                    .edgeNudge(board.nudge, active: focused)
            }
        }
    }

    private func grid(focusedLine: Int) -> some View {
        // Only the lines near focus are built.
        let first = max(0, focusedLine - 2)
        let last = min(lineCount - 1, focusedLine + 4)
        return ZStack(alignment: .topLeading) {
            if first <= last {
                ForEach(first...last, id: \.self) { line in
                    HStack(alignment: .top, spacing: gap) {
                        ForEach(0..<min(columns, itemCount - line * columns), id: \.self) { column in
                            let focused = hasFocus && board.isFocused(StageChipGrid.lineRow(line), column)
                            cell(line * columns + column, focused)
                                .edgeNudge(board.nudge, active: focused)
                        }
                    }
                    .offset(y: CGFloat(line) * linePitch)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(height: CGFloat(max(1, lineCount)) * linePitch, alignment: .top)
    }
}
