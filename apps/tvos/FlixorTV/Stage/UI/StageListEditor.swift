//
//  StageListEditor.swift
//  FlixorTV
//
//  A full-screen list to arrange things with the remote: the Mac's drag-to-
//  reorder lists (Home rows, Library tabs) and lists of switches (collection
//  rows). Select a line's name to pick it up, move it with Up and Down, select
//  again to put it down (Menu puts it back where it was). Rename and the
//  switch sit to the right of the name.
//
//  Focus places: `<prefix>.reset`, `<prefix>.row.N.move|rename|show`,
//  `<prefix>.carry.N` while a line is picked up, `<prefix>.empty`.
//

import Combine
import SwiftUI

struct StageListEntry: Identifiable, Equatable {
    let id: String
    let title: String
    var subtitle: String?
    var icon: String?
    /// Shown with a switch when not nil.
    var isOn: Bool?
    var canRename = false
}

@MainActor
final class StageListEditorController: ObservableObject, StageScreen, StageDescribing {
    enum Column: String { case move, rename, show }

    let title: String
    let note: String
    let placePrefix: String
    var emptyText = "Nothing to arrange yet."
    /// Reorders: moves the entry by -1 or +1. Nil: the list has a fixed order.
    var move: ((String, Int) -> Void)?
    var toggle: ((String, Bool) -> Void)?
    var rename: ((StageListEntry) -> Void)?
    /// An action above the list ("Reset Order").
    var resetTitle: String?
    var canReset: () -> Bool = { false }
    var reset: (() -> Void)?
    /// Called when the list closes (the screen under it redraws).
    var onClose: (() -> Void)?

    @Published private(set) var entries: [StageListEntry] = []
    /// -1 is the reset action above the list.
    @Published private(set) var line = 0
    @Published private(set) var column: Column = .move
    @Published private(set) var carrying: (id: String, from: Int)?
    @Published private(set) var nudge: EdgeNudge?

    private let load: () -> [StageListEntry]
    private var nudgeToken = 0
    private var cancellables: Set<AnyCancellable> = []

    init(title: String, note: String, placePrefix: String, changes: AnyPublisher<Void, Never>, entries load: @escaping () -> [StageListEntry]) {
        self.title = title
        self.note = note
        self.placePrefix = placePrefix
        self.load = load
        entries = load()
        changes
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.reload() }
            .store(in: &cancellables)
    }

    func reload() {
        let next = load()
        if next != entries { entries = next }
        if line >= entries.count { line = max(hasReset ? -1 : 0, entries.count - 1) }
        if !columns.contains(column) { column = columns.first ?? .move }
    }

    var hasReset: Bool { resetTitle != nil }

    /// The columns a line offers, left to right.
    var columns: [Column] {
        var list: [Column] = []
        if move != nil { list.append(.move) }
        if rename != nil { list.append(.rename) }
        if toggle != nil { list.append(.show) }
        return list
    }

    func offers(_ column: Column, for entry: StageListEntry) -> Bool {
        switch column {
        case .move: return move != nil
        case .rename: return rename != nil && entry.canRename
        case .show: return toggle != nil && entry.isOn != nil
        }
    }

    var focusPlace: String {
        if entries.isEmpty, !hasReset { return "\(placePrefix).empty" }
        if line < 0 { return "\(placePrefix).reset" }
        if carrying != nil { return "\(placePrefix).carry.\(line)" }
        return "\(placePrefix).row.\(line).\(column.rawValue)"
    }

    // MARK: StageScreen

    func activate() { reload() }
    func deactivate() { onClose?() }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        if let carried = carrying {
            guard !direction.isHorizontal else { return edge(direction) }
            let target = line + direction.step
            guard entries.indices.contains(target) else { return edge(direction) }
            move?(carried.id, direction.step)
            reload()
            withAnimation(StageMotion.rowSlide) { line = entries.firstIndex { $0.id == carried.id } ?? target }
            return .handled
        }
        switch direction {
        case .up, .down:
            let next = line + direction.step
            let lowest = hasReset ? -1 : 0
            guard next >= lowest, next < entries.count else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { line = next }
            if line >= 0, !offers(column, for: entries[line]) { column = columns.first { offers($0, for: entries[line]) } ?? .move }
        case .left, .right:
            guard line >= 0, entries.indices.contains(line) else { return edge(direction) }
            let available = columns.filter { offers($0, for: entries[line]) }
            guard let index = available.firstIndex(of: column), available.indices.contains(index + direction.step) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { column = available[index + direction.step] }
        }
        return .handled
    }

    func select() {
        if line < 0 {
            guard canReset() else {
                edge(.right)
                return
            }
            reset?()
            reload()
            return
        }
        guard entries.indices.contains(line) else { return }
        let entry = entries[line]
        if carrying != nil {
            withAnimation(StageMotion.focusSpring) { carrying = nil }
            return
        }
        switch column {
        case .move:
            if move != nil {
                withAnimation(StageMotion.focusSpring) { carrying = (entry.id, line) }
            } else if let isOn = entry.isOn {
                toggle?(entry.id, !isOn)
                reload()
            }
        case .rename:
            rename?(entry)
        case .show:
            if let isOn = entry.isOn {
                toggle?(entry.id, !isOn)
                reload()
            }
        }
    }

    func back() -> Bool {
        guard let carried = carrying else { return false }
        // Menu puts the line back where it was picked up.
        let current = entries.firstIndex { $0.id == carried.id } ?? carried.from
        if current != carried.from {
            let step = carried.from > current ? 1 : -1
            for _ in 0..<abs(carried.from - current) { move?(carried.id, step) }
            reload()
        }
        withAnimation(StageMotion.focusSpring) {
            line = entries.firstIndex { $0.id == carried.id } ?? carried.from
            carrying = nil
        }
        return true
    }

    func playPause() {}

    @discardableResult
    private func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .edge
    }
}

// MARK: - View

struct StageListEditorView: View {
    @ObservedObject var controller: StageListEditorController
    @Environment(\.flixorTheme) private var theme

    private let rowHeight: CGFloat = 96
    private let visibleRows = 7
    private let listWidth: CGFloat = 1300

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            LinearGradient(colors: [theme.surface, theme.background], startPoint: .top, endPoint: .center)

            VStack(alignment: .leading, spacing: 0) {
                HStack(alignment: .firstTextBaseline, spacing: 28) {
                    Text(controller.title).font(.stage(56, .heavy)).tracking(-1.5).foregroundStyle(theme.textPrimary)
                    Spacer()
                    if let reset = controller.resetTitle {
                        resetButton(reset)
                    }
                }
                .frame(width: listWidth)
                .padding(.top, 90)

                Text(controller.carrying != nil ? "Move it with Up and Down, then press Select to put it down. Menu puts it back." : controller.note)
                    .font(.stage(23, .medium))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: listWidth, alignment: .leading)
                    .padding(.top, 12)
                    .padding(.bottom, 34)

                if controller.entries.isEmpty {
                    Text(controller.emptyText)
                        .font(.stage(28, .medium))
                        .foregroundStyle(theme.textSecondary)
                        .padding(.top, 40)
                } else {
                    list
                }
            }
            .padding(.leading, StageMetrics.gutter + 40)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
    }

    private func resetButton(_ title: String) -> some View {
        let focused = controller.line < 0
        let enabled = controller.canReset()
        return Text(title)
            .font(.stage(24, .semibold))
            .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (enabled ? theme.textPrimary : theme.textTertiary))
            .padding(.horizontal, 30)
            .frame(height: 60)
            .background(Capsule().fill(focused ? Color.white : Color.white.opacity(0.1)))
            .scaleEffect(focused ? 1.06 : 1)
            .edgeNudge(controller.nudge, active: focused)
            .animation(StageMotion.focusSpring, value: focused)
    }

    private var list: some View {
        let entries = controller.entries
        let index = max(0, controller.line)
        let first = max(0, min(index - visibleRows / 2, entries.count - visibleRows))
        let last = min(entries.count, first + visibleRows + 1)
        return ZStack(alignment: .top) {
            // Keyed by entry, so a carried line keeps its identity and slides
            // to its new place instead of cross-fading with the line it swapped with.
            ForEach(Array(entries.enumerated())[first..<max(first, last)], id: \.element.id) { row, entry in
                line(entry, row: row)
                    .offset(y: CGFloat(row - first) * rowHeight)
            }
        }
        .frame(width: listWidth + 40, height: CGFloat(visibleRows) * rowHeight, alignment: .top)
        .animation(StageMotion.rowTravel, value: first)
        .animation(StageMotion.rowSlide, value: entries.map(\.id))
    }

    private func line(_ entry: StageListEntry, row: Int) -> some View {
        let isLine = controller.line == row
        let carried = isLine && controller.carrying != nil
        let nameFocused = isLine && (controller.column == .move || controller.carrying != nil)
        let dimmed = entry.isOn == false
        return HStack(spacing: 18) {
            HStack(spacing: 20) {
                Image(systemName: carried ? "chevron.up.chevron.down" : "line.3.horizontal")
                    .font(.stage(22, .semibold))
                    .foregroundStyle(nameFocused ? (carried ? theme.accent : Color.black.opacity(0.45)) : theme.textTertiary)
                    .frame(width: 30)
                    .opacity(controller.move == nil ? 0 : 1)
                if let icon = entry.icon {
                    Image(systemName: icon)
                        .font(.stage(24, .semibold))
                        .foregroundStyle(nameFocused ? Color.black.opacity(0.6) : theme.textSecondary)
                        .frame(width: 36)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(entry.title)
                        .font(.stage(27, .semibold))
                        .foregroundStyle(nameFocused ? Color(hex: 0x0A0A0A) : (dimmed ? theme.textTertiary : theme.textPrimary))
                        .lineLimit(1)
                    if let subtitle = entry.subtitle {
                        Text(subtitle)
                            .font(.stage(20, .medium))
                            .foregroundStyle(nameFocused ? Color.black.opacity(0.55) : theme.textTertiary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
            }
            .padding(.horizontal, 24)
            .frame(height: rowHeight - 12)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(nameFocused ? Color.white : Color.white.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(theme.accent.opacity(carried ? 1 : 0), lineWidth: 5))
            .scaleEffect(nameFocused ? 1.02 : 1)
            .edgeNudge(controller.nudge, active: nameFocused)

            if controller.rename != nil {
                pill(title: "Rename", systemImage: "pencil", focused: isLine && controller.carrying == nil && controller.column == .rename)
                    .opacity(entry.canRename ? 1 : 0)
            }
            if controller.toggle != nil, let isOn = entry.isOn {
                switchPill(isOn: isOn, focused: isLine && controller.carrying == nil && controller.column == .show)
            }
        }
        .frame(width: listWidth, alignment: .leading)
        .animation(StageMotion.focusSpring, value: nameFocused)
    }

    private func pill(title: String, systemImage: String, focused: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: systemImage).font(.stage(20, .semibold))
            Text(title).font(.stage(22, .semibold))
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textSecondary)
        .padding(.horizontal, 26)
        .frame(height: 64)
        .background(Capsule().fill(focused ? Color.white : Color.white.opacity(0.08)))
        .scaleEffect(focused ? 1.06 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    private func switchPill(isOn: Bool, focused: Bool) -> some View {
        HStack(spacing: 14) {
            Text(isOn ? "On" : "Off").font(.stage(22, .semibold)).frame(width: 44, alignment: .trailing)
            Capsule()
                .fill(isOn ? theme.accent : Color.white.opacity(0.2))
                .frame(width: 64, height: 36)
                .overlay(alignment: isOn ? .trailing : .leading) {
                    Circle().fill(Color.white).frame(width: 28, height: 28).padding(4)
                }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textSecondary)
        .padding(.horizontal, 22)
        .frame(height: 64)
        .background(Capsule().fill(focused ? Color.white : Color.white.opacity(0.08)))
        .scaleEffect(focused ? 1.06 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
        .animation(StageMotion.swap, value: isOn)
    }
}
