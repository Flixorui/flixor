//
//  StageAskView.swift
//  FlixorTV
//
//  Draws the Ask Flixor panel (the approved mockup: a glass panel down the
//  right of the screen over the dimmed page): header with the engine, the
//  conversation, and the question field. The controller owns focus and
//  scrolling; this view reports where each row landed.
//

import FlixorKit
import SwiftUI

/// Ask Flixor's tint (the Mac's askTint).
let stageAskTint = Color(hex: 0xA78BFA)

struct StageAskView: View {
    @ObservedObject var controller: StageAskController
    @ObservedObject private var model: AskFlixorModel
    @ObservedObject private var board: FocusBoard
    /// The engine pill follows Settings > AI.
    @ObservedObject private var settings = AISettings.shared
    @Environment(\.flixorTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shown = false

    init(controller: StageAskController) {
        self.controller = controller
        _model = ObservedObject(wrappedValue: controller.model)
        _board = ObservedObject(wrappedValue: controller.board)
    }

    static let panelWidth: CGFloat = 780
    static let inset: CGFloat = 44
    static var contentWidth: CGFloat { panelWidth - inset * 2 }
    /// Room beside the conversation for focus growth (less than the gap to
    /// the next card in a sliding row, so none peeks in).
    static let focusRoom: CGFloat = 20

    var body: some View {
        ZStack(alignment: .trailing) {
            Color.black.opacity(0.5).opacity(shown ? 1 : 0)
            panel
                .offset(x: shown || reduceMotion ? 0 : Self.panelWidth + 60)
                .opacity(reduceMotion && !shown ? 0 : 1)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        .onAppear {
            withAnimation(reduceMotion ? .easeInOut(duration: 0.2) : StageMotion.settle) { shown = true }
        }
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
                .padding(.bottom, 24)
            if let context = controller.context, !controller.showsHistory {
                contextChip(context).padding(.bottom, 18)
            }
            conversationViewport
            if !controller.showsHistory {
                composer.padding(.top, 20)
            } else {
                Text("Kept on this Apple TV for this profile. Play/Pause on a conversation to delete it.")
                    .font(.stage(20, .medium))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.top, 16)
            }
        }
        .padding(.horizontal, Self.inset)
        .padding(.top, 44)
        .padding(.bottom, 36)
        .frame(width: Self.panelWidth, height: StageMetrics.screen.height - 56, alignment: .topLeading)
        .background {
            RoundedRectangle(cornerRadius: 36, style: .continuous)
                .fill(.ultraThinMaterial)
                .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(Color(hex: 0x161618).opacity(0.84)))
        }
        .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous).strokeBorder(stageAskTint.opacity(0.35), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.6), radius: 40, x: 0, y: 40)
        .padding(.trailing, 28)
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 14) {
            Image(systemName: "sparkles").font(.stage(36, .bold)).foregroundStyle(stageAskTint)
            Text(controller.showsHistory ? "Conversations" : "Ask Flixor")
                .font(.stage(34, .heavy))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(1)
                .fixedSize()
            Spacer(minLength: 8)
            if controller.showsHistory {
                headerButton(.back, symbol: "chevron.left")
            } else {
                enginePill
                headerButton(.history, symbol: "clock")
            }
            headerButton(.newChat, symbol: "square.and.pencil")
        }
        .frame(height: 60)
    }

    private var enginePill: some View {
        let focused = controller.isFocused(.engine)
        return HStack(spacing: 8) {
            Circle().fill(Color(hex: 0x34C759)).frame(width: 10, height: 10)
            Text(controller.engineName).font(.stage(20, .semibold)).lineLimit(1)
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : Color.white.opacity(0.85))
        .padding(.horizontal, 16)
        .frame(height: 46)
        .background(Capsule().fill(focused ? Color.white : Color.white.opacity(0.08)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(focused ? 0 : 0.12), lineWidth: 1))
        .scaleEffect(focused && !reduceMotion ? 1.06 : 1)
        .edgeNudge(board.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
        .fixedSize()
    }

    private func headerButton(_ target: StageAskController.Target, symbol: String) -> some View {
        let focused = controller.isFocused(target)
        return Image(systemName: symbol)
            .font(.stage(22, .semibold))
            .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textSecondary)
            .frame(width: 56, height: 56)
            .background(Circle().fill(focused ? Color.white : Color.white.opacity(0.07)))
            .scaleEffect(focused && !reduceMotion ? 1.1 : 1)
            .edgeNudge(board.nudge, active: focused)
            .animation(StageMotion.focusSpring, value: focused)
    }

    private func contextChip(_ item: MediaItem) -> some View {
        let focused = controller.isFocused(.dismissContext)
        let name = item.type == "episode" ? (item.grandparentTitle ?? item.title) : item.title
        return HStack(spacing: 12) {
            (Text("Looking at ").foregroundColor(focused ? Color(hex: 0x3B2A7A) : Color(hex: 0xD8D0FF))
                + Text(name).bold().foregroundColor(focused ? Color(hex: 0x0A0A0A) : .white)
                + Text(item.year.map { " (\(String($0)))" } ?? "").foregroundColor(focused ? Color(hex: 0x0A0A0A).opacity(0.6) : theme.textSecondary))
                .font(.stage(21, .medium))
                .lineLimit(1)
            Spacer(minLength: 6)
            Text(focused ? "Ask without it" : "")
                .font(.stage(18, .semibold))
                .foregroundStyle(Color(hex: 0x0A0A0A).opacity(0.6))
            Image(systemName: "xmark").font(.stage(16, .bold))
                .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textTertiary)
        }
        .padding(.horizontal, 18)
        .frame(height: 52)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : stageAskTint.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(stageAskTint.opacity(focused ? 0 : 0.22), lineWidth: 1))
        .edgeNudge(board.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    // MARK: Conversation

    private var conversationViewport: some View {
        GeometryReader { outer in
            content
                .frame(width: Self.contentWidth, alignment: .topLeading)
                .offset(y: -controller.scroll)
                .onPreferenceChange(StageAskFramesKey.self) { frames in
                    let height = frames["__content"]?.height ?? 0
                    controller.layoutChanged(frames: frames, contentHeight: height, viewport: outer.size.height)
                }
        }
        .frame(width: Self.contentWidth)
        .frame(maxHeight: .infinity)
        // Room at the sides for a focused full-width row's growth and nudge;
        // the mask goes on the wider frame, so only the top and bottom cut.
        .padding(.horizontal, Self.focusRoom)
        // Rows fade at the edges instead of being cut.
        .mask(
            LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.04),
                                   .init(color: .black, location: 0.96), .init(color: .clear, location: 1)],
                           startPoint: .top, endPoint: .bottom)
        )
        .padding(.horizontal, -Self.focusRoom)
    }

    @ViewBuilder private var content: some View {
        VStack(alignment: .leading, spacing: 22) {
            if controller.showsHistory {
                StageAskHistoryList(controller: controller)
            } else if model.messages.isEmpty && !model.isSending {
                emptyState
            } else {
                ForEach(model.messages.map(controller.shown)) { message in
                    StageAskMessageView(controller: controller, message: message, isLast: message.id == model.messages.last?.id)
                }
                if model.isSending {
                    StageAskLiveView(steps: model.liveSteps, text: model.liveText)
                }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 40)
        .frame(width: Self.contentWidth, alignment: .topLeading)
        .coordinateSpace(name: "askContent")
        .background(GeometryReader { geo in
            Color.clear.preference(key: StageAskFramesKey.self, value: ["__content": geo.frame(in: .named("askContent"))])
        })
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("What are you in the mood for?")
                .font(.stage(32, .bold))
                .foregroundStyle(theme.textPrimary)
            Text("Answers come from your watchlist, history, Plex library and TMDB. Every title is a card you can open.")
                .font(.stage(22, .medium))
                .lineSpacing(4)
                .foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.bottom, 10)
            let suggestions = AskFlixorModel.suggestions
            ForEach(Array(stride(from: 0, to: suggestions.count, by: 2)), id: \.self) { start in
                HStack(spacing: 16) {
                    ForEach(start..<min(start + 2, suggestions.count), id: \.self) { index in
                        suggestion(index, suggestions[index])
                    }
                }
                .reportFrame("suggest.\(start / 2)")
            }
        }
        .padding(.top, 120)
    }

    private func suggestion(_ index: Int, _ text: (String, String)) -> some View {
        let focused = controller.isFocused(.suggestion(index))
        return VStack(alignment: .leading, spacing: 6) {
            Text(text.0).font(.stage(22, .semibold)).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Text(text.1).font(.stage(18, .medium)).opacity(0.6)
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textPrimary)
        .padding(18)
        .frame(width: (Self.contentWidth - 16) / 2, height: 124, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(focused ? Color.white : Color.white.opacity(0.05)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0 : 0.08), lineWidth: 1))
        .scaleEffect(focused && !reduceMotion ? 1.03 : 1)
        .edgeNudge(board.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    // MARK: Composer

    private var composer: some View {
        let focused = controller.isFocused(.composer)
        let sending = model.isSending
        return HStack(spacing: 14) {
            Image(systemName: sending ? "stop.fill" : StageDictation.isOffered ? "mic.fill" : "keyboard").font(.stage(26, .semibold))
            if sending {
                Text("Stop").font(.stage(24, .semibold))
                Spacer()
                Text("Writing the answer…").font(.stage(20, .medium)).opacity(0.7)
            } else {
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.messages.isEmpty ? "Ask about movies, shows, your library…" : "Ask a follow-up…")
                        .font(.stage(23, .medium))
                        .lineLimit(1)
                    Text(StageDictation.isOffered ? "Select to type, or hold the mic to dictate" : "Select to type").font(.stage(17, .medium)).opacity(0.7).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
        }
        .foregroundStyle(focused ? Color.white : theme.textTertiary)
        .padding(.horizontal, 24)
        .frame(width: Self.contentWidth, height: 76)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(focused ? stageAskTint.opacity(0.14) : Color.white.opacity(0.08)))
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(stageAskTint.opacity(focused ? 1 : 0.4), lineWidth: focused ? 4 : 1.5))
        .scaleEffect(focused && !reduceMotion ? 1.02 : 1)
        .edgeNudge(board.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }
}

// MARK: - Frames

struct StageAskFramesKey: PreferenceKey {
    static var defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { $1 }
    }
}

extension View {
    /// Reports this row's frame in the conversation, for scrolling.
    func reportFrame(_ id: String) -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: StageAskFramesKey.self, value: [id: geo.frame(in: .named("askContent"))])
        })
    }
}

// MARK: - Messages

private struct StageAskMessageView: View {
    @ObservedObject var controller: StageAskController
    let message: AskMessage
    let isLast: Bool
    @Environment(\.flixorTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var width: CGFloat { StageAskView.contentWidth }
    private var id: UUID { message.id }

    var body: some View {
        if message.role == .user {
            VStack(alignment: .trailing, spacing: 6) {
                if let context = message.contextTitle {
                    Text("About \(context)").font(.stage(18, .medium)).foregroundStyle(theme.textTertiary)
                }
                Text(message.text)
                    .font(.stage(25, .medium))
                    .foregroundStyle(.white)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 16)
                    .background(UnevenRoundedRectangle(topLeadingRadius: 24, bottomLeadingRadius: 24, bottomTrailingRadius: 6, topTrailingRadius: 24, style: .continuous)
                        .fill(Color(hex: 0x7C3AED)))
                    .frame(maxWidth: 560, alignment: .trailing)
            }
            .frame(width: width, alignment: .trailing)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                if !message.steps.isEmpty { stepsLine }
                if message.isError {
                    textBlock(color: Color(hex: 0xFFD27A))
                    HStack(spacing: 12) {
                        StageAskChip(title: "↻ Try again", focused: controller.isFocused(.tryAgain(id)), nudge: controller.board.nudge)
                        StageAskChip(title: "Open AI Settings", focused: controller.isFocused(.openSettings(id)), nudge: controller.board.nudge)
                    }
                    .reportFrame("\(id).actions")
                } else {
                    if !message.text.isEmpty { textBlock(color: Color.white.opacity(0.88)) }
                    if message.wasStopped {
                        Text("Stopped").font(.stage(18, .medium)).foregroundStyle(theme.textTertiary)
                    }
                    if !message.entities.isEmpty {
                        StageAskFlow(spacing: 12) {
                            ForEach(Array(message.entities.enumerated()), id: \.offset) { index, entity in
                                StageAskEntityChip(entity: entity, focused: controller.isFocused(.entity(id, index)), nudge: controller.board.nudge)
                            }
                        }
                        .frame(width: width, alignment: .leading)
                        .reportFrame("\(id).entities")
                    }
                    if !message.people.isEmpty { people }
                    if StageAskController.cardsAsRows(message.cards) {
                        ForEach(Array(message.cards.enumerated()), id: \.offset) { index, card in
                            StageAskCardRow(card: card, focused: controller.isFocused(.card(id, index)), nudge: controller.board.nudge)
                                .reportFrame("\(id).card.\(index)")
                        }
                    } else if !message.cards.isEmpty {
                        posters
                    }
                    if !message.used.isEmpty {
                        Text("Used: " + message.used.joined(separator: " · "))
                            .font(.stage(18, .medium)).foregroundStyle(theme.textTertiary)
                    }
                    if isLast {
                        StageAskFlow(spacing: 12) {
                            ForEach(Array(message.followUps.enumerated()), id: \.offset) { index, question in
                                StageAskChip(title: question, tinted: true, focused: controller.isFocused(.followUp(id, index)), nudge: controller.board.nudge)
                            }
                            StageAskChip(title: "↻ Retry", focused: controller.isFocused(.retry(id)), nudge: controller.board.nudge)
                        }
                        .frame(width: width, alignment: .leading)
                        .reportFrame("\(id).followups")
                    }
                }
            }
            .frame(width: width, alignment: .leading)
        }
    }

    private func textBlock(color: Color) -> some View {
        let focused = controller.isFocused(.text(id))
        return HStack(alignment: .top, spacing: 14) {
            StageAskAvatar(isError: message.isError)
            Text(Self.markdown(message.text))
                .font(.stage(25, .regular))
                .lineSpacing(6)
                .foregroundStyle(color)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.white.opacity(focused ? 0.06 : 0)))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0.9 : 0), lineWidth: 3))
        .frame(width: width, alignment: .leading)
        .reportFrame("\(id).text")
        .edgeNudge(controller.board.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    private var stepsLine: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Image(systemName: "checkmark").font(.stage(15, .bold)).foregroundStyle(Color(hex: 0x34C759))
                let first = message.steps.first?.label ?? ""
                Text(message.steps.count == 1 ? first : "\(first) · \(message.steps.count) steps")
                    .font(.stage(18, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
            }
        }
    }

    private var people: some View {
        let column = controller.board.column("\(id).people")
        let pitch: CGFloat = 170
        let focusedRow = controller.board.currentRow?.id == "\(id).people"
        return ZStack(alignment: .topLeading) {
            ForEach(Array(message.people.enumerated()), id: \.offset) { index, person in
                StageAskPersonChip(person: person, focused: focusedRow && column == index, nudge: controller.board.nudge)
                    .offset(x: CGFloat(index) * pitch)
            }
        }
        .offset(x: -CGFloat(max(0, column - 2)) * pitch)
        .animation(StageMotion.rowSlide, value: column)
        .frame(width: width, height: 210, alignment: .topLeading)
        .reportFrame("\(id).people")
    }

    private var posters: some View {
        let rowID = "\(id).cards"
        let column = controller.board.column(rowID)
        let size = CGSize(width: 150, height: 225)
        let pitch = size.width + 22
        return ZStack(alignment: .topLeading) {
            ForEach(Array(message.cards.enumerated()), id: \.offset) { index, card in
                StageAskPosterTile(card: card, size: size, focused: controller.isFocused(.card(id, index)), nudge: controller.board.nudge)
                    .offset(x: CGFloat(index) * pitch)
            }
        }
        .offset(x: -CGFloat(max(0, column - 2)) * pitch)
        .animation(StageMotion.rowSlide, value: column)
        .padding(.vertical, 12)
        .frame(width: width, height: size.height + 110, alignment: .topLeading)
        .reportFrame(rowID)
    }

    static func markdown(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

private struct StageAskAvatar: View {
    var isError = false
    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(isError ? AnyShapeStyle(Color(hex: 0x3A3A40))
                      : AnyShapeStyle(LinearGradient(colors: [Color(hex: 0x7C3AED), stageAskTint], startPoint: .topLeading, endPoint: .bottomTrailing)))
            Text(isError ? "!" : "✦").font(.stage(20, .bold)).foregroundStyle(.white)
        }
        .frame(width: 36, height: 36)
    }
}

/// The answer being written: lookups as they happen, then the text as it streams.
private struct StageAskLiveView: View {
    let steps: [AskStep]
    let text: String
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            StageAskAvatar()
            VStack(alignment: .leading, spacing: 10) {
                if steps.isEmpty && text.isEmpty {
                    HStack(spacing: 12) {
                        ProgressView().tint(.white)
                        Text("Thinking…").font(.stage(22, .medium)).foregroundStyle(theme.textSecondary)
                    }
                }
                ForEach(steps) { step in
                    HStack(spacing: 12) {
                        if step.done {
                            Image(systemName: "checkmark").font(.stage(16, .bold)).foregroundStyle(Color(hex: 0x34C759)).frame(width: 24)
                        } else {
                            ProgressView().tint(.white).scaleEffect(0.7).frame(width: 24)
                        }
                        Text(step.label).font(.stage(21, .medium)).foregroundStyle(step.done ? theme.textSecondary : .white)
                    }
                }
                if !text.isEmpty {
                    (Text(text) + Text(" ▍").foregroundColor(stageAskTint))
                        .font(.stage(25))
                        .lineSpacing(6)
                        .foregroundStyle(Color.white.opacity(0.88))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(width: StageAskView.contentWidth, alignment: .leading)
    }
}

// MARK: - Chips and cards

struct StageAskChip: View {
    let title: String
    var tinted = false
    let focused: Bool
    let nudge: EdgeNudge?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var fill: Color {
        if focused { return .white }
        return tinted ? stageAskTint.opacity(0.14) : Color.white.opacity(0.07)
    }

    private var edge: Color {
        if focused { return .clear }
        return tinted ? stageAskTint.opacity(0.4) : Color.white.opacity(0.12)
    }

    var body: some View {
        let ink: Color = focused ? Color(hex: 0x0A0A0A) : .white
        return Text(title)
            .font(.stage(21, .semibold))
            .foregroundStyle(ink)
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
            .frame(minHeight: 50)
            .background(Capsule().fill(fill))
            .overlay(Capsule().strokeBorder(edge, lineWidth: 1.5))
            .scaleEffect(focused && !reduceMotion ? 1.05 : 1)
            .edgeNudge(nudge, active: focused)
            .animation(StageMotion.focusSpring, value: focused)
    }
}

private struct StageAskEntityChip: View {
    let entity: AskEntityCard
    let focused: Bool
    let nudge: EdgeNudge?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.white.opacity(entity.logoURL == nil ? 0.1 : 0.92))
                if let url = entity.logoURL {
                    CachedAsyncImage(url: url, contentMode: .fit, showsErrorView: false) { Color.clear }.padding(5)
                } else {
                    Image(systemName: entity.kind == .collection ? "film.stack" : "building.2").font(.stage(18, .semibold)).foregroundStyle(.white)
                }
            }
            .frame(width: 52, height: 36)
            VStack(alignment: .leading, spacing: 0) {
                Text(entity.name).font(.stage(21, .semibold)).lineLimit(1)
                Text(entity.label).font(.stage(16, .medium)).opacity(0.6)
            }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
        .padding(.leading, 10)
        .padding(.trailing, 20)
        .frame(height: 62)
        .background(Capsule().fill(focused ? Color.white : Color.white.opacity(0.07)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(focused ? 0 : 0.12), lineWidth: 1.5))
        .scaleEffect(focused && !reduceMotion ? 1.05 : 1)
        .edgeNudge(nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }
}

private struct StageAskPersonChip: View {
    let person: AskPersonCard
    let focused: Bool
    let nudge: EdgeNudge?
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        VStack(spacing: 10) {
            CachedAsyncImage(url: person.profileURL, contentMode: .fill, showsErrorView: false) {
                Image(systemName: "person.fill").font(.stage(40)).foregroundStyle(theme.textTertiary)
            }
            .frame(width: 110, height: 110)
            .background(Color.white.opacity(0.06))
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(focused ? 0.95 : 0.12), lineWidth: focused ? 4 : 1.5))
            .scaleEffect(focused ? 1.08 : 1)
            .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 18, x: 0, y: 12)
            VStack(spacing: 2) {
                Text(person.name).font(.stage(19, .semibold)).foregroundStyle(focused ? .white : theme.textPrimary)
                Text(person.subtitle).font(.stage(16, .medium)).foregroundStyle(theme.textTertiary)
            }
            .lineLimit(2)
            .multilineTextAlignment(.center)
            .frame(width: 156)
        }
        .frame(width: 156)
        .edgeNudge(nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }
}

/// A card as a row (the mockup's answer cards): backdrop, title, and what the model said about it.
private struct StageAskCardRow: View {
    let card: AskTitleCard
    let focused: Bool
    let nudge: EdgeNudge?
    @Environment(\.flixorTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var owned: Bool { card.subtitle.contains("On your Plex") }
    private var image: URL? {
        if card.item.id.hasPrefix("tmdb:"), let art = card.item.art { return URL(string: art) }
        return card.posterURL
    }

    var body: some View {
        HStack(spacing: 20) {
            CachedAsyncImage(url: image, contentMode: .fill, showsErrorView: false) { StageArtPlaceholder(title: card.item.title) }
                .frame(width: card.item.id.hasPrefix("tmdb:") ? 200 : 76, height: 112)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white.opacity(0.06)))
            VStack(alignment: .leading, spacing: 4) {
                Text(card.rank.map { "\($0) · \(card.item.title)" } ?? card.item.title)
                    .font(.stage(25, .bold)).lineLimit(2)
                Text(card.subtitle)
                    .font(.stage(19, .medium))
                    .foregroundStyle(focused ? Color(hex: 0x0A0A0A).opacity(0.6) : (owned ? Color(hex: 0x34C759) : theme.textTertiary))
                    .lineLimit(1)
                if let note = card.note {
                    Text(note).font(.stage(20, .medium)).opacity(0.85).lineLimit(2)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.stage(18, .semibold)).opacity(0.5)
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
        .padding(12)
        .frame(width: StageAskView.contentWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(focused ? Color.white : Color.white.opacity(0.07)))
        .scaleEffect(focused && !reduceMotion ? 1.03 : 1)
        .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 22, x: 0, y: 14)
        .edgeNudge(nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }
}

private struct StageAskPosterTile: View {
    let card: AskTitleCard
    let size: CGSize
    let focused: Bool
    let nudge: EdgeNudge?
    @Environment(\.flixorTheme) private var theme

    private var plexBadge: String? {
        guard card.subtitle.contains("On your Plex") else { return nil }
        let quality = card.subtitle.components(separatedBy: " · ").last ?? ""
        return quality.contains("p") || quality.contains("4K") ? "PLEX \(quality.uppercased())" : "PLEX"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CachedAsyncImage(url: card.posterURL, contentMode: .fill, showsErrorView: false) { StageArtPlaceholder(title: card.item.title) }
                .frame(width: size.width, height: size.height)
                .background(Color.white.opacity(0.06))
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(alignment: .topLeading) {
                    if let rank = card.rank {
                        Text("\(rank)").font(.stage(18, .heavy)).foregroundStyle(.white)
                            .padding(.horizontal, 8).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 6).fill(Color.black.opacity(0.65)))
                            .padding(8)
                    }
                }
                .overlay(alignment: .bottomLeading) {
                    if let badge = plexBadge {
                        Text(badge).font(.stage(14, .bold)).foregroundStyle(Color(hex: 0x34C759))
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(RoundedRectangle(cornerRadius: 5).fill(Color.black.opacity(0.7)))
                            .padding(8)
                    }
                }
                .stageCardFocus(focused, scale: StageMotion.focusScalePoster, radius: 12)
                .edgeNudge(nudge, active: focused)
            VStack(alignment: .leading, spacing: 2) {
                Text(card.item.title).font(.stage(18, .semibold)).foregroundStyle(theme.textPrimary).lineLimit(2)
                Text(card.note ?? card.item.year.map(String.init) ?? "")
                    .font(.stage(16, .medium)).foregroundStyle(theme.textTertiary).lineLimit(2)
            }
            .frame(width: size.width, alignment: .leading)
            .padding(.top, focused ? 12 : 4)
        }
    }
}

// MARK: - History

private struct StageAskHistoryList: View {
    @ObservedObject var controller: StageAskController
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        let conversations = controller.model.conversations
        VStack(alignment: .leading, spacing: 10) {
            if conversations.isEmpty {
                Text("No saved conversations yet.").font(.stage(22, .medium)).foregroundStyle(theme.textSecondary)
            }
            ForEach(Array(conversations.enumerated()), id: \.element.id) { index, conversation in
                if index == 0 || group(conversations[index - 1]) != group(conversation) {
                    Text(group(conversation).uppercased())
                        .font(.stage(17, .bold)).tracking(0.8).foregroundStyle(theme.textTertiary)
                        .padding(.top, index == 0 ? 0 : 12)
                }
                row(index, conversation).reportFrame("history.\(index)")
            }
        }
    }

    private func group(_ c: AskConversation) -> String {
        if Calendar.current.isDateInToday(c.updatedAt) { return "Today" }
        if Calendar.current.isDateInYesterday(c.updatedAt) { return "Yesterday" }
        return "Earlier"
    }

    private func row(_ index: Int, _ conversation: AskConversation) -> some View {
        let focused = controller.isFocused(.conversation(index))
        let questions = conversation.messages.filter { $0.role == .user }.count
        let time = Calendar.current.isDateInToday(conversation.updatedAt)
            ? DateFormatter.localizedString(from: conversation.updatedAt, dateStyle: .none, timeStyle: .short)
            : DateFormatter.localizedString(from: conversation.updatedAt, dateStyle: .medium, timeStyle: .none)
        return VStack(alignment: .leading, spacing: 4) {
            Text(conversation.title).font(.stage(23, .semibold)).lineLimit(1)
            Text("\(questions == 1 ? "1 question" : "\(questions) questions") · \(time)").font(.stage(18, .medium)).opacity(0.6)
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textPrimary)
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
        .frame(width: StageAskView.contentWidth, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(focused ? Color.white : Color.white.opacity(0.05)))
        .scaleEffect(focused ? 1.02 : 1)
        .edgeNudge(controller.board.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }
}

// MARK: - Flow layout

/// Chips that wrap onto more lines (the Mac's AskFlow).
struct StageAskFlow: Layout {
    var spacing: CGFloat = 12

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: width, height: nil))
            if x > 0, x + size.width > width { y += line + spacing; x = 0; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
            if x > bounds.minX, x + size.width > bounds.maxX { y += line + spacing; x = bounds.minX; line = 0 }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}
