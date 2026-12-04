//
//  StageSourcesView.swift
//  FlixorTV
//
//  "Choose a Source" at TV scale: the title's poster on the left, the list on
//  the right, the focused line held in place while the list moves under it.
//

import SwiftUI

struct StageSourcesView: View {
    @ObservedObject var controller: StageSourcesController
    @Environment(\.flixorTheme) private var theme

    private enum Layout {
        static let listLeft: CGFloat = 480
        static let listWidth: CGFloat = 1360
        static let listTop: CGFloat = 236
        /// Where the focused line rests once the list has scrolled.
        static let anchor: CGFloat = 300
        /// Room beside the list for focus growth and shadows.
        static let room: CGFloat = 40
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            RadialGradient(colors: [Color(hex: 0x3C1816).opacity(0.55), .clear], center: UnitPoint(x: 0.85, y: -0.1), startRadius: 0, endRadius: 1400)

            poster
                .offset(x: StageMetrics.gutter, y: 150)

            header
                .frame(width: Layout.listWidth, alignment: .leading)
                .offset(x: Layout.listLeft, y: 74)

            // The clip leaves `room` on both sides for a focused card's growth,
            // outline and shadow.
            list
                .frame(width: Layout.listWidth + Layout.room * 2, height: StageMetrics.screen.height - Layout.listTop, alignment: .topLeading)
                .clipped()
                .offset(x: Layout.listLeft - Layout.room, y: Layout.listTop)

            if controller.isStarting {
                ZStack {
                    Color.black.opacity(0.55)
                    VStack(spacing: 20) {
                        ProgressView().scaleEffect(1.6).tint(.white)
                        Text("Starting…").font(.stage(26, .semibold)).foregroundStyle(.white)
                    }
                }
                .transition(.opacity)
            }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .animation(.easeInOut(duration: 0.2), value: controller.isStarting)
    }

    // MARK: Left column

    private var poster: some View {
        let d = controller.destination
        return VStack(alignment: .leading, spacing: 0) {
            CachedAsyncImage(url: d.posterURL.flatMap(URL.init(string:)), contentMode: .fill, showsErrorView: false) {
                ZStack {
                    theme.surface
                    Image(systemName: "film").font(.stage(60, .light)).foregroundStyle(theme.textTertiary)
                }
            }
            .frame(width: 320, height: 480)
            .clipShape(RoundedRectangle(cornerRadius: StageMetrics.posterRadius, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: StageMetrics.posterRadius, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.6), radius: 30, x: 0, y: 24)

            Text(d.title)
                .font(.stage(32, .bold))
                .foregroundStyle(theme.textPrimary)
                .lineLimit(3)
                .padding(.top, 28)
            if let episode = controller.episodeLine {
                Text(episode)
                    .font(.stage(22, .medium))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(2)
                    .padding(.top, 6)
            }
        }
        .frame(width: 320, alignment: .leading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Choose a Source")
                .font(.stage(60, .heavy))
                .tracking(-1.5)
                .foregroundStyle(theme.textPrimary)
            (Text(controller.destination.title).foregroundColor(theme.textPrimary).fontWeight(.semibold)
                + Text(controller.episodeLine.map { " · \($0)" } ?? "").foregroundColor(theme.textSecondary))
                .font(.stage(26, .medium))
                .lineLimit(1)
        }
    }

    // MARK: List

    private var scroll: CGFloat {
        let offsets = controller.offsets()
        guard let id = controller.focusID, let top = offsets[id] else { return 0 }
        let viewport = StageMetrics.screen.height - Layout.listTop
        let limit = max(0, controller.contentHeight + 120 - viewport)
        return -min(max(0, top - Layout.anchor), limit)
    }

    private var list: some View {
        let offsets = controller.offsets()
        let scroll = scroll
        let viewport = StageMetrics.screen.height - Layout.listTop
        return ZStack(alignment: .topLeading) {
            ForEach(controller.lines) { line in
                let top = offsets[line.id] ?? 0
                // Only what is on screen (and a little around it) is drawn.
                if top + scroll > -300, top + scroll < viewport + 300 {
                    lineView(line)
                        .frame(width: Layout.listWidth, height: line.height, alignment: .topLeading)
                        .offset(x: Layout.room, y: top)
                        .zIndex(controller.isFocused(line) ? 1 : 0)
                }
            }
        }
        .frame(width: Layout.listWidth + Layout.room * 2, alignment: .topLeading)
        .offset(y: scroll)
        .animation(StageMotion.rowTravel, value: scroll)
    }

    @ViewBuilder
    private func lineView(_ line: StageSourcesController.Line) -> some View {
        let focused = controller.isFocused(line)
        switch line {
        case .notice(let text):
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Image(systemName: "info.circle.fill").foregroundStyle(theme.warning)
                Text(text).foregroundStyle(theme.textPrimary).lineLimit(2)
                Spacer(minLength: 0)
            }
            .font(.stage(22, .medium))
            .padding(.horizontal, 22)
            .frame(height: 80)
            .background(theme.warning.opacity(DS.Opacity.hover), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        case .chips:
            chipRow(focused: focused)
        case .loading:
            VStack(spacing: 22) {
                ProgressView().scaleEffect(1.6).tint(.white)
                Text("Loading sources…").font(.stage(24, .medium)).foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .empty(let title, let message):
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.stage(30, .semibold)).foregroundStyle(theme.textPrimary)
                Text(message).font(.stage(23, .medium)).lineSpacing(4).foregroundStyle(theme.textSecondary).lineLimit(3)
            }
            .padding(28)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.white.opacity(0.04), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        case .hiddenNote(let count, let showing):
            HStack(spacing: 16) {
                Image(systemName: "eye.slash").foregroundStyle(theme.textSecondary)
                Text("\(count) hidden · for a different title or year").foregroundStyle(theme.textPrimary)
                Spacer(minLength: 12)
                Text(showing ? "Hide" : "Show")
                    .font(.stage(20, .semibold))
                    .padding(.horizontal, 18)
                    .frame(height: 38)
                    .overlay(Capsule().strokeBorder(Color.white.opacity(0.3), lineWidth: 1.5))
            }
            .font(.stage(23, .medium))
            .padding(.horizontal, 22)
            .frame(height: 70)
            .modifier(SourceLineFocus(focused: focused, radius: 16, nudge: controller.nudge))
        case .cached(let cached):
            card(
                caption: "Resume Cached Source",
                title: cached.playbackItem.streamLabel ?? cached.playbackItem.addonName ?? "Previously selected source",
                detail: "Cached until \(cached.expiresAt.formatted(date: .abbreviated, time: .shortened))",
                button: "Resume", focused: focused
            ) { EmptyView() }
        case .recommended(let entry, let usesRules):
            card(
                caption: usesRules ? "Recommended · matches your source rules" : "Recommended · best quality available",
                title: nil,
                detail: [entry.facts.provider, entry.facts.filename].compactMap { $0 }.joined(separator: " · "),
                button: "Play", focused: focused
            ) { StageStreamBadges(facts: entry.facts) }
        case .categoryHeader(let category, let count, let breakdown, let collapsed):
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text(category.label).font(.stage(28, .bold)).foregroundStyle(theme.textPrimary)
                    Text("\(count)").font(.stage(23, .medium)).foregroundStyle(theme.textSecondary)
                    Text(breakdown).font(.stage(19, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
                    Spacer(minLength: 12)
                    Text(collapsed ? "Expand" : "Collapse").font(.stage(20, .semibold)).foregroundStyle(theme.textSecondary)
                    Image(systemName: collapsed ? "chevron.down" : "chevron.up").font(.stage(18, .semibold)).foregroundStyle(theme.textSecondary)
                }
                if category == .preRelease {
                    Label("Recorded in a cinema or from a screener. Picture and sound are poor.", systemImage: "exclamationmark.triangle.fill")
                        .font(.stage(19, .medium))
                        .foregroundStyle(theme.warning)
                }
            }
            .padding(.horizontal, 22)
            .frame(height: line.height - 16, alignment: .center)
            .modifier(SourceLineFocus(focused: focused, radius: 16, nudge: controller.nudge, quiet: true))
            .padding(.top, 12)
        case .heading(let title, let subtitle):
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.stage(28, .bold)).foregroundStyle(theme.textPrimary)
                if let subtitle { Text(subtitle).font(.stage(20, .medium)).foregroundStyle(theme.textSecondary) }
            }
            .padding(.horizontal, 22)
            .padding(.top, 26)
        case .entry(let entry, let dimmed):
            entryRow(entry, focused: focused).opacity(dimmed ? 0.6 : 1)
        case .showAll(_, let total):
            Text("Show all \(total)")
                .font(.stage(21, .semibold))
                .foregroundStyle(theme.textSecondary)
                .padding(.horizontal, 22)
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 58)
                .modifier(SourceLineFocus(focused: focused, radius: 14, nudge: controller.nudge, quiet: true))
        case .text(let text, let warning):
            Label {
                Text(text).lineLimit(1)
            } icon: {
                if warning { Image(systemName: "exclamationmark.triangle") }
            }
            .font(.stage(20, .medium))
            .foregroundStyle(theme.textSecondary)
            .padding(.horizontal, 22)
            .frame(height: 44)
        case .groupTitle(let name):
            Text(name)
                .font(.stage(23, .semibold))
                .foregroundStyle(theme.textPrimary.opacity(0.9))
                .lineLimit(1)
                .padding(.horizontal, 22)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 10)
        case .unsupported(let stream, let addonName):
            unsupportedRow(stream, addonName: addonName, focused: focused)
        }
    }

    /// Chips keep their full titles; when they don't all fit, the row slides so
    /// the focused chip is in view.
    private func chipRow(focused: Bool) -> some View {
        let widths = controller.chips.map { chip in
            CGFloat(chip.title.count) * 12 + 52 + (chip.startsGroup ? 25 : 0) + 12
        }
        let focusedRight = widths.prefix(controller.chipIndex + 1).reduce(0, +)
        let slide = focused ? min(0, Layout.listWidth - 40 - focusedRight) : 0
        return HStack(spacing: 12) {
            ForEach(Array(controller.chips.enumerated()), id: \.element.id) { index, chip in
                if chip.startsGroup {
                    Rectangle().fill(Color.white.opacity(0.12)).frame(width: 1, height: 30).padding(.horizontal, 6)
                }
                let chipFocused = focused && controller.chipIndex == index
                StageChip(title: chip.title, selected: chip.selected, focused: chipFocused)
                    .fixedSize()
                    .edgeNudge(controller.nudge, active: chipFocused)
            }
        }
        .fixedSize()
        .offset(x: slide)
        .frame(width: Layout.listWidth, height: 70, alignment: .leading)
        // Chips slid past the edges stop 20 points out (room for the focused chip).
        .stageClip(x: 20)
        .animation(StageMotion.rowSlide, value: slide)
    }

    private func card<Badges: View>(caption: String, title: String?, detail: String, button: String, focused: Bool, @ViewBuilder badges: () -> Badges) -> some View {
        HStack(spacing: 26) {
            VStack(alignment: .leading, spacing: 10) {
                Text(caption).font(.stage(20, .semibold)).foregroundStyle(theme.textSecondary)
                if let title {
                    Text(title).font(.stage(26, .semibold)).foregroundStyle(theme.textPrimary).lineLimit(1).truncationMode(.middle)
                }
                badges()
                Text(detail).font(.stage(20, .medium)).foregroundStyle(theme.textSecondary).lineLimit(1).truncationMode(.middle)
            }
            Spacer(minLength: 16)
            HStack(spacing: 12) {
                Image(systemName: "play.fill").font(.stage(22, .bold))
                Text(button).font(.stage(25, .semibold))
            }
            .foregroundStyle(Color(hex: 0x0A0A0A))
            .padding(.horizontal, 30)
            .frame(height: 64)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(focused ? 1 : 0.75)))
        }
        .padding(.horizontal, 26)
        .frame(height: 144)
        .background(
            LinearGradient(colors: [Color.white.opacity(0.09), Color.white.opacity(0.03)], startPoint: .leading, endPoint: .trailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .stageCardFocus(focused, scale: 1.02, radius: 20)
        .edgeNudge(controller.nudge, active: focused)
    }

    /// Badges on the left, provider and file name beside them.
    private func entryRow(_ entry: StageSourcesController.Entry, focused: Bool) -> some View {
        HStack(spacing: 20) {
            StageStreamBadges(facts: entry.facts, fitting: true)
                .frame(width: 600, alignment: .leading)
                .clipped()
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.providerName).font(.stage(24, .semibold)).foregroundStyle(theme.textPrimary).lineLimit(1)
                if let filename = entry.facts.filename {
                    Text(filename).font(.stage(19, .medium)).foregroundStyle(theme.textSecondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Spacer(minLength: 12)
            if entry.streams.count > 1 {
                // Select chooses the server; Play/Pause starts the first.
                HStack(spacing: 8) {
                    Text("\(entry.streams.count) servers")
                    if focused { Image(systemName: "chevron.down").font(.stage(15, .bold)) }
                }
                .font(.stage(19, .medium))
                .foregroundStyle(focused ? theme.textPrimary : theme.textSecondary)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .overlay(Capsule().strokeBorder(Color.white.opacity(focused ? 0.5 : 0.2), lineWidth: 1.5))
                .fixedSize()
            }
            Image(systemName: "play.fill")
                .font(.stage(18, .bold))
                .foregroundStyle(Color(hex: 0x0A0A0A))
                .frame(width: 46, height: 46)
                .background(Circle().fill(Color.white))
                .opacity(focused ? 1 : 0)
        }
        .padding(.horizontal, 22)
        .frame(height: 88)
        .modifier(SourceLineFocus(focused: focused, radius: 16, nudge: controller.nudge))
    }

    /// A source an addon returned that the app cannot play: the Mac's
    /// StremioStreamRow (title, addon, badges, the reason). Select shows it whole.
    private func unsupportedRow(_ stream: StremioPlayableStream, addonName: String, focused: Bool) -> some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text(StageSourceDetail.title(of: stream))
                    .font(.stage(23, .semibold)).foregroundStyle(focused ? theme.textPrimary : theme.textSecondary)
                    .lineLimit(1).truncationMode(.middle)
                Text(addonName).font(.stage(19, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
                StageSourceDetailBadges(stream: stream)
                if let reason = stream.disabledReason {
                    Text(reason).font(.stage(19, .medium)).foregroundStyle(theme.warning).lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            Image(systemName: stream.sourceType == .externalUrl ? "qrcode" : "info.circle")
                .font(.stage(24, .semibold))
                .foregroundStyle(theme.textSecondary)
                .opacity(focused ? 1 : 0)
        }
        .padding(.horizontal, 22)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: 150)
        .background(Color.white.opacity(focused ? 0.16 : 0.03), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(focused ? Color.white.opacity(0.95) : theme.warning.opacity(0.14), lineWidth: focused ? 4 : 1.5)
        )
        .scaleEffect(focused ? 1.015 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }
}

/// Focus for a line of the list: a lighter fill and the white edge.
private struct SourceLineFocus: ViewModifier {
    let focused: Bool
    let radius: CGFloat
    let nudge: EdgeNudge?
    /// Headers and "Show all" have no fill of their own until focused.
    var quiet = false

    func body(content: Content) -> some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(Color.white.opacity(focused ? 0.16 : (quiet ? 0 : 0.04)))
            )
            .overlay(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(Color.white.opacity(focused ? 0.95 : (quiet ? 0 : 0.06)), lineWidth: focused ? 4 : 1.5)
            )
            .scaleEffect(focused ? 1.015 : 1)
            .edgeNudge(nudge, active: focused)
            .animation(StageMotion.focusSpring, value: focused)
    }
}

/// Resolution, HDR, codec, audio, size, languages and Cached, in the Mac's colours.
struct StageStreamBadges: View {
    let facts: StremioStreamFacts
    /// In a fixed-width column: drop the least useful badges rather than overflow.
    var fitting = false

    var body: some View {
        if fitting {
            ViewThatFits(in: .horizontal) {
                badges(languageLimit: 2, showCached: true)
                badges(languageLimit: 0, showCached: true)
                badges(languageLimit: 0, showCached: false)
            }
        } else {
            badges(languageLimit: 3, showCached: true)
        }
    }

    private func badges(languageLimit: Int, showCached: Bool) -> some View {
        HStack(spacing: 8) {
            if let resolution = facts.resolution { badge(resolution, style: .resolution) }
            if let hdr = facts.hdr { badge(hdr, style: hdr.hasPrefix("DV") ? .dolbyVision : .hdr) }
            if let codec = facts.codec { badge(codec) }
            if let audio = facts.audio { badge(audio) }
            if let size = facts.sizeText { badge(size) }
            if languageLimit > 0, !facts.languages.isEmpty {
                let shown = facts.languages.prefix(languageLimit).joined(separator: " · ")
                let extra = facts.languages.count - min(languageLimit, facts.languages.count)
                badge(extra > 0 ? "\(shown) +\(extra)" : shown)
            }
            if showCached, facts.cached { badge("Cached", style: .cached) }
        }
        .lineLimit(1)
        .fixedSize()
    }

    private enum Style { case plain, resolution, hdr, dolbyVision, cached }

    private func badge(_ text: String, style: Style = .plain) -> some View {
        let colors: (Color, Color) = {
            switch style {
            case .plain: return (Color.white.opacity(0.1), Color.white.opacity(0.9))
            case .resolution: return (.white, .black)
            case .hdr: return (Color.yellow.opacity(0.18), Color(red: 0.99, green: 0.9, blue: 0.54))
            case .dolbyVision: return (Color.purple.opacity(0.24), Color(red: 0.91, green: 0.84, blue: 1))
            case .cached: return (Color.green.opacity(0.16), Color(red: 0.6, green: 0.92, blue: 0.68))
            }
        }()
        return Text(text)
            .font(.stage(17, .bold))
            .foregroundStyle(colors.1)
            .padding(.horizontal, 10)
            .frame(height: 32)
            .background(colors.0, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
            .fixedSize()
    }
}
