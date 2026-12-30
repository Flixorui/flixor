//
//  StageSettingsView.swift
//  FlixorTV
//
//  The Mac's Settings window at TV scale: grouped sidebar on the left, the
//  selected pane on the right. Both columns scroll to keep focus in view.
//

import SwiftUI

struct StageSettingsView: View {
    @ObservedObject var controller: StageSettingsController
    @Environment(\.flixorTheme) private var theme

    private let sidebarWidth: CGFloat = 470
    private let paneWidth: CGFloat = 1180
    private let listTop: CGFloat = 196
    private var viewport: CGFloat { StageMetrics.screen.height - listTop }

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            LinearGradient(colors: [theme.surface, theme.background], startPoint: .top, endPoint: .center)

            sidebar
                .offset(x: StageMetrics.gutter)

            pane
                .offset(x: StageMetrics.gutter + sidebarWidth + 70)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .clipped()
    }

    // MARK: Sidebar

    private struct SidebarEntry: Identifiable {
        enum Kind { case group(String), pane(StageSettingsController.Pane, Int) }
        let id: String
        let kind: Kind
        let top: CGFloat
        let height: CGFloat
    }

    private var sidebarEntries: [SidebarEntry] {
        var entries: [SidebarEntry] = []
        var top: CGFloat = 0
        var group = ""
        for (index, pane) in controller.panes.enumerated() {
            if pane.group != group {
                group = pane.group
                if !entries.isEmpty { top += 14 }
                entries.append(.init(id: "g:\(group)", kind: .group(group), top: top, height: 44))
                top += 44
            }
            entries.append(.init(id: pane.id, kind: .pane(pane, index), top: top, height: 64))
            top += 70
        }
        return entries
    }

    private var sidebar: some View {
        let entries = sidebarEntries
        let total = (entries.last.map { $0.top + $0.height } ?? 0) + 60
        let focused = entries.first { $0.id == controller.pane.id }
        let scroll = scrollOffset(focusTop: focused?.top ?? 0, focusHeight: 64, content: total)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Settings")
                .font(.stage(56, .heavy))
                .tracking(-1.5)
                .foregroundStyle(theme.textPrimary)
                .frame(height: listTop, alignment: .leading)
                .padding(.top, 6)

            ZStack(alignment: .topLeading) {
                ForEach(entries) { entry in
                    Group {
                        switch entry.kind {
                        case .group(let title):
                            Text(title)
                                .font(.stage(19, .bold))
                                .tracking(1.2)
                                .textCase(.uppercase)
                                .foregroundStyle(theme.textTertiary)
                                .padding(.leading, 20)
                                .frame(width: sidebarWidth, height: entry.height, alignment: .leading)
                        case .pane(let pane, let index):
                            sidebarRow(pane, index: index)
                        }
                    }
                    .offset(y: entry.top)
                }
            }
            .frame(width: sidebarWidth, height: total, alignment: .topLeading)
            .offset(y: -scroll)
            .animation(StageMotion.rowTravel, value: scroll)
            .frame(width: sidebarWidth + 40, height: viewport, alignment: .topLeading)
            .padding(.horizontal, 20)
            // The fade is applied before the shift, so it also covers the room
            // a focused row grows into on the left.
            .mask(edgeFade)
            .offset(x: -20)
        }
    }

    private func sidebarRow(_ pane: StageSettingsController.Pane, index: Int) -> some View {
        let current = controller.paneIndex == index
        let focused = current && !controller.inPane
        return HStack(spacing: 16) {
            Image(systemName: pane.icon)
                .font(.stage(22, .semibold))
                .frame(width: 34)
            Text(pane.title)
                .font(.stage(25, focused || current ? .semibold : .medium))
                .lineLimit(1)
            Spacer(minLength: 0)
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (current ? theme.textPrimary : theme.textSecondary))
        .padding(.horizontal, 20)
        .frame(width: sidebarWidth, height: 64)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(focused ? Color.white : (current ? theme.accent.opacity(0.24) : Color.clear))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(current && !focused ? theme.accent.opacity(0.7) : Color.clear, lineWidth: 1.5)
        )
        .scaleEffect(focused ? 1.03 : 1)
        .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 18, x: 0, y: 12)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    // MARK: Pane

    private struct PlacedLine: Identifiable {
        let line: StageSettingsController.Line
        let top: CGFloat
        let height: CGFloat
        var id: String { line.id }
    }

    private var placedLines: [PlacedLine] {
        var placed: [PlacedLine] = []
        var top: CGFloat = 0
        for line in controller.lines {
            switch line {
            case .header:
                if !placed.isEmpty { top += 26 }
                placed.append(.init(line: line, top: top, height: 50))
                top += 50
            case .note(let text):
                let height: CGFloat = text.count > 110 ? 84 : 54
                placed.append(.init(line: line, top: top, height: height))
                top += height
            case .item(let item, _):
                let height: CGFloat = item.subtitle == nil ? 76 : 96
                placed.append(.init(line: line, top: top, height: height))
                top += height + 8
            }
        }
        return placed
    }

    private var pane: some View {
        let placed = placedLines
        let total = (placed.last.map { $0.top + $0.height } ?? 0) + 80
        let focused = placed.first { line in
            if case .item(let item, _) = line.line { return item.id == controller.focusedItemID }
            return false
        }
        let scroll = controller.inPane ? scrollOffset(focusTop: focused?.top ?? 0, focusHeight: focused?.height ?? 0, content: total) : 0
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                Text(controller.pane.title)
                    .font(.stage(44, .bold))
                    .tracking(-0.8)
                    .foregroundStyle(theme.textPrimary)
                if !controller.pane.subtitle.isEmpty {
                    Text(controller.pane.subtitle)
                        .font(.stage(22, .medium))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: paneWidth, height: listTop, alignment: .leading)
            .padding(.top, 6)

            ZStack(alignment: .topLeading) {
                ForEach(placed) { entry in
                    lineView(entry.line)
                        .frame(width: paneWidth, height: entry.height, alignment: .leading)
                        .offset(y: entry.top)
                }
                if placed.isEmpty {
                    Text("Nothing to set here yet")
                        .font(.stage(24, .medium))
                        .foregroundStyle(theme.textTertiary)
                }
            }
            .frame(width: paneWidth, height: total, alignment: .topLeading)
            .offset(y: -scroll)
            .animation(StageMotion.rowTravel, value: scroll)
            .frame(width: paneWidth + 60, height: viewport, alignment: .topLeading)
            .padding(.horizontal, 30)
            .mask(edgeFade)
            .offset(x: -30)
        }
        .id(controller.pane.id)
        .transition(.opacity)
    }

    @ViewBuilder
    private func lineView(_ line: StageSettingsController.Line) -> some View {
        switch line {
        case .header(let title):
            Text(title)
                .font(.stage(20, .bold))
                .tracking(1.2)
                .textCase(.uppercase)
                .foregroundStyle(theme.textTertiary)
                .padding(.leading, 6)
                .frame(maxHeight: .infinity, alignment: .center)
        case .note(let text):
            Text(text)
                .font(.stage(20, .medium))
                .lineSpacing(3)
                .foregroundStyle(theme.textTertiary)
                .lineLimit(3)
                .padding(.horizontal, 6)
                .frame(maxHeight: .infinity, alignment: .top)
        case .item(let item, _):
            StageSettingRow(item: item, focused: controller.focusedItemID == item.id)
                .edgeNudge(controller.nudge, active: controller.focusedItemID == item.id)
        }
    }

    // MARK: Scrolling

    /// Keeps the focused element a little above the middle of its column.
    private func scrollOffset(focusTop: CGFloat, focusHeight: CGFloat, content: CGFloat) -> CGFloat {
        guard content > viewport else { return 0 }
        let wanted = focusTop + focusHeight / 2 - viewport * 0.42
        return max(0, min(wanted, content - viewport))
    }

    private var edgeFade: some View {
        LinearGradient(
            stops: [
                .init(color: .clear, location: 0),
                .init(color: .black, location: 0.025),
                .init(color: .black, location: 0.93),
                .init(color: .clear, location: 1),
            ],
            startPoint: .top, endPoint: .bottom
        )
    }
}

// MARK: - Row

struct StageSettingRow: View {
    let item: StageSetting
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    private var ink: Color { focused ? Color(hex: 0x0A0A0A) : theme.textPrimary }
    private var dim: Color { focused ? Color(hex: 0x0A0A0A).opacity(0.62) : theme.textTertiary }

    var body: some View {
        HStack(spacing: 24) {
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title)
                    .font(.stage(25, .semibold))
                    .foregroundStyle(item.destructive ? Color(hex: focused ? 0xC81E1E : 0xFF5A52) : ink)
                    .lineLimit(1)
                if let subtitle = item.subtitle {
                    Text(subtitle)
                        .font(.stage(19, .medium))
                        .foregroundStyle(dim)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            accessory
        }
        .padding(.horizontal, 28)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(focused ? Color.white : Color.white.opacity(0.06))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(focused ? 0 : 0.07), lineWidth: 1)
        )
        .opacity(item.enabled ? 1 : 0.45)
        .scaleEffect(focused ? 1.02 : 1)
        .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 22, x: 0, y: 14)
        .animation(StageMotion.focusSpring, value: focused)
    }

    @ViewBuilder private var accessory: some View {
        switch item.kind {
        case .toggle(let isOn, _):
            StageSwitch(isOn: isOn, focused: focused)
        case .choice(let options, let selected, _):
            HStack(spacing: 12) {
                if let swatch = item.swatch {
                    Circle().fill(swatch).frame(width: 24, height: 24)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1))
                }
                Text(selected.flatMap { options.indices.contains($0) ? options[$0] : nil } ?? "Choose")
                    .font(.stage(23, .medium))
                    .foregroundStyle(dim)
                    .lineLimit(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.stage(18, .semibold))
                    .foregroundStyle(dim)
            }
            .frame(maxWidth: 520, alignment: .trailing)
        case .action:
            Image(systemName: "chevron.right")
                .font(.stage(20, .semibold))
                .foregroundStyle(dim)
        case .text(let value, let placeholder, let secure, _):
            HStack(spacing: 12) {
                Text(value.isEmpty ? placeholder : (secure ? String(repeating: "•", count: min(12, value.count)) : value))
                    .font(.stage(23, .medium))
                    .foregroundStyle(dim)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "keyboard")
                    .font(.stage(20, .semibold))
                    .foregroundStyle(dim)
            }
            .frame(maxWidth: 560, alignment: .trailing)
        case .info(let value):
            Text(value)
                .font(.stage(23, .medium))
                .foregroundStyle(dim)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 620, alignment: .trailing)
        }
    }
}

struct StageSwitch: View {
    let isOn: Bool
    let focused: Bool
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        Capsule()
            .fill(isOn ? theme.accent : (focused ? Color.black.opacity(0.22) : Color.white.opacity(0.18)))
            .frame(width: 72, height: 42)
            .overlay(alignment: isOn ? .trailing : .leading) {
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.3), radius: 3, x: 0, y: 1)
                    .padding(4)
            }
            .animation(.spring(response: 0.28, dampingFraction: 0.8), value: isOn)
    }
}

// MARK: - Keyboard

/// Text entry for a setting. tvOS only shows its keyboard for a text field
/// that has the system focus, so this is a cover of its own.
struct StageTextEntryView: View {
    let request: StageTextEntryRequest
    let onClose: () -> Void
    @State private var text: String
    @FocusState private var fieldFocused: Bool
    @Environment(\.flixorTheme) private var theme

    init(request: StageTextEntryRequest, onClose: @escaping () -> Void) {
        self.request = request
        self.onClose = onClose
        _text = State(initialValue: request.text)
    }

    var body: some View {
        ZStack {
            theme.background.ignoresSafeArea()
            VStack(spacing: 34) {
                Text(request.title)
                    .font(.stage(44, .bold))
                    .foregroundStyle(theme.textPrimary)

                Group {
                    if request.secure {
                        SecureField(request.placeholder, text: $text)
                    } else {
                        TextField(request.placeholder, text: $text)
                            .autocorrectionDisabled()
                            .textInputAutocapitalization(.never)
                    }
                }
                .focused($fieldFocused)
                .frame(width: 1100)
                .onSubmit { save() }

                HStack(spacing: 24) {
                    Button("Save") { save() }
                    Button("Clear") { text = "" }
                    Button("Cancel") { onClose() }
                }
            }
        }
        .onAppear {
            // tvOS has no way to turn its keyboard's microphone off; this tells it not to expect speech.
            UITextInputContext.current().isDictationInputExpected = StageDictation.isOffered && !request.secure
            fieldFocused = true
        }
    }

    private func save() {
        request.commit(text.trimmingCharacters(in: .whitespacesAndNewlines))
        onClose()
    }
}
