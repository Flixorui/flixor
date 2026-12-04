//
//  StageLiveTVView.swift
//  FlixorTV
//
//  Personal build only (FLIXOR_LIVE_TV). The Mac's Live TV window at TV scale:
//  top bar, sidebar, the channel grid or the guide, and the live player over
//  them. Sizes follow the approved mockup (1920 x 1080 points).
//

#if FLIXOR_LIVE_TV
import SwiftUI

struct StageLiveTVView: View {
    @ObservedObject var controller: StageLiveTVController
    @ObservedObject private var store = LiveTVStore.shared
    @Environment(\.flixorTheme) private var theme

    private enum Layout {
        static let barHeight: CGFloat = 112
        static let sideLeft: CGFloat = 40
        static let sideWidth: CGFloat = 372
        static let mainLeft: CGFloat = 432
        static let mainWidth: CGFloat = 1488
        static let contentLeft: CGFloat = 28
        static let contentWidth: CGFloat = 1440
        static let headerTop: CGFloat = 14
        static let headerHeight: CGFloat = 104
        static let bodyTop: CGFloat = 148
        static let card = CGSize(width: 336, height: 189)
        static let cardGap: CGFloat = 32
        static let lineHeight: CGFloat = 334
        /// Where the focused grid line rests once focus is past the first one.
        static let lineAnchor: CGFloat = 230
        static let guideChannel: CGFloat = 330
        static let guideWidth: CGFloat = 1110
        static let guideRow: CGFloat = 110
        static let guideViewport: CGFloat = 780
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            mainArea
                .frame(width: Layout.mainWidth, height: StageMetrics.screen.height - Layout.barHeight, alignment: .topLeading)
                .clipped()
                .offset(x: Layout.mainLeft, y: Layout.barHeight)
            sidebar
                .frame(width: Layout.sideWidth, alignment: .topLeading)
                .offset(x: Layout.sideLeft, y: 124)
            topBar

            if let focused = guideCardSubject {
                guideCard(focused.channel, focused.program)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                    .padding(.bottom, 36)
                    .padding(.trailing, 36)
                    .transition(.opacity.combined(with: .offset(y: 40)))
            }

            if let sheet = controller.sheet {
                sheetView(sheet).transition(.opacity)
            }

            if controller.isPlaying {
                StageLiveTVPlayerView(controls: controller.playerControls, player: controller.player)
                    .transition(.opacity)
            }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .animation(StageMotion.settle, value: guideCardSubject?.program.id)
    }

    private var mainFocused: Bool { controller.zone == .main && controller.sheet == nil }

    // MARK: Top bar

    private var topBar: some View {
        HStack(spacing: 26) {
            LiveTVPill(icon: "chevron.left", title: "Flixor", focused: topFocused(.flixor))
                .edgeNudge(controller.nudge, active: topFocused(.flixor))
            HStack(spacing: 14) {
                LiveDot()
                Text("Live TV").font(.stage(32, .heavy)).foregroundStyle(theme.textPrimary)
            }
            Spacer(minLength: 16)
            if case .loading = store.loadState { ProgressView().tint(.white) }
            searchField
            LiveTVRoundIcon(icon: "gearshape", focused: topFocused(.settings))
                .edgeNudge(controller.nudge, active: topFocused(.settings))
        }
        .padding(.horizontal, 56)
        .frame(width: StageMetrics.screen.width, height: Layout.barHeight)
        .overlay {
            LiveTVSegmented(
                titles: ["Channels", "Guide"],
                selected: store.screen == .guide ? 1 : 0,
                focused: topFocused(.channels) ? 0 : (topFocused(.guide) ? 1 : nil),
                nudge: controller.nudge
            )
        }
    }

    private func topFocused(_ item: StageLiveTVController.TopItem) -> Bool {
        controller.zone == .top && controller.topItem == item && controller.sheet == nil
    }

    private var searchField: some View {
        let focused = topFocused(.search)
        return HStack(spacing: 12) {
            Image(systemName: "magnifyingglass").font(.stage(24, .semibold))
            Text(store.query.isEmpty ? "Search channels" : store.query)
                .font(.stage(23, .medium))
                .foregroundStyle(store.query.isEmpty && !focused ? theme.textTertiary : theme.textPrimary)
                .lineLimit(1)
            Spacer(minLength: 0)
            if !store.query.isEmpty {
                Image(systemName: "xmark.circle.fill").font(.stage(22, .medium)).foregroundStyle(theme.textTertiary)
            }
        }
        .foregroundStyle(focused ? theme.textPrimary : theme.textTertiary)
        .padding(.horizontal, 24)
        .frame(width: 440, height: 56)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(focused ? Color.white : Color.white.opacity(0.08), lineWidth: focused ? 4 : 1.5))
        .scaleEffect(focused ? 1.03 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    // MARK: Sidebar

    private var sidebar: some View {
        let items = controller.sideItems
        return VStack(alignment: .leading, spacing: 0) {
            ForEach(Array(items.enumerated()), id: \.offset) { index, item in
                let focused = controller.zone == .side && controller.sideIndex == index && controller.sheet == nil
                switch item {
                case .market:
                    LiveTVSegmented(
                        titles: ["USA", "India"], selected: store.market == .us ? 0 : 1, focused: nil,
                        fill: true, ringed: focused, nudge: nil
                    )
                    .edgeNudge(controller.nudge, active: focused)
                    .padding(.bottom, 22)
                case .favorites:
                    sideRow("Favorites", icon: store.section == .favorites ? "star.fill" : "star", count: store.favorites.count,
                            selected: store.section == .favorites, focused: focused)
                case .recent:
                    sideRow("Recent", icon: "clock.arrow.circlepath", count: store.recents.count,
                            selected: store.section == .recent, focused: focused)
                    Text(store.market == .us ? "Channels" : "Indian channels")
                        .font(.stage(19, .semibold))
                        .foregroundStyle(theme.textTertiary)
                        .padding(.horizontal, 20)
                        .padding(.top, 24)
                        .padding(.bottom, 10)
                case .languages:
                    HStack(spacing: 16) {
                        ForEach(Array(LiveTVStore.indiaLanguages.enumerated()), id: \.offset) { chipIndex, language in
                            let chipFocused = focused && controller.languageIndex == chipIndex
                            Text(language)
                                .font(.stage(20, .semibold))
                                .foregroundStyle(store.language == language ? Color(hex: 0x0A0A0A) : theme.textSecondary)
                                .padding(.horizontal, 20)
                                .frame(height: 44)
                                .background(Capsule().fill(store.language == language ? Color.white : Color.white.opacity(DS.Opacity.hover)))
                                .overlay(Capsule().strokeBorder(Color.white.opacity(chipFocused ? 0.95 : 0), lineWidth: 4).padding(-4))
                                .scaleEffect(chipFocused ? 1.04 : 1)
                                .edgeNudge(controller.nudge, active: chipFocused)
                                .animation(StageMotion.focusSpring, value: chipFocused)
                        }
                    }
                    .padding(.horizontal, 12)
                    .padding(.bottom, 14)
                case .genre(let genre):
                    sideRow(LiveTVStore.genreLabel(genre, market: store.market), icon: LiveTVFormat.icon(for: genre),
                            count: store.count(market: store.market, genre: genre),
                            selected: store.section == .channels && store.genre == genre, focused: focused)
                }
            }
        }
    }

    private func sideRow(_ title: String, icon: String, count: Int, selected: Bool, focused: Bool) -> some View {
        HStack(spacing: 18) {
            Image(systemName: icon).font(.stage(24, .medium)).frame(width: 30)
            Text(title).font(.stage(25, selected || focused ? .semibold : .medium)).lineLimit(1)
            Spacer(minLength: 0)
            if count > 0 {
                Text("\(count)").font(.stage(20, .medium)).monospacedDigit()
                    .foregroundStyle(focused ? Color.black.opacity(0.55) : theme.textTertiary)
            }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (selected ? theme.textPrimary : theme.textSecondary))
        .padding(.horizontal, 20)
        .frame(height: 58)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : (selected ? Color.white.opacity(DS.Opacity.pressed) : .clear)))
        .scaleEffect(focused ? 1.03 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
        .padding(.bottom, 4)
    }

    // MARK: Main area

    @ViewBuilder
    private var mainArea: some View {
        switch controller.content {
        case .loading:
            VStack(spacing: 20) {
                ProgressView().scaleEffect(1.6).tint(.white)
                Text("Loading channels…").font(.stage(24, .medium)).foregroundStyle(theme.textSecondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .message(let message):
            messageView(message)
        case .channels:
            channelGrid
        case .guide:
            guide
        }
    }

    private func messageView(_ message: StageLiveTVController.Message) -> some View {
        VStack(spacing: 22) {
            Image(systemName: message.icon).font(.stage(72, .light)).foregroundStyle(theme.textTertiary)
            Text(message.title).font(.stage(44, .bold)).foregroundStyle(theme.textPrimary)
            Text(message.text).font(.stage(26, .medium)).lineSpacing(5).foregroundStyle(theme.textSecondary)
                .multilineTextAlignment(.center).frame(maxWidth: 860)
            HStack(spacing: 28) {
                let primary = mainFocused && controller.messageIndex == 0
                let secondary = mainFocused && controller.messageIndex == 1
                LiveTVPill(title: message.primary, prominent: !secondary, focused: primary)
                    .edgeNudge(controller.nudge, active: primary)
                LiveTVPill(title: message.secondary, focused: secondary)
                    .edgeNudge(controller.nudge, active: secondary)
            }
            .padding(.top, 10)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .offset(y: -60)
    }

    private func header(title: String, subtitle: String, @ViewBuilder trailing: () -> some View) -> some View {
        HStack(alignment: .bottom, spacing: 20) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(.stage(56, .heavy)).tracking(-1.5).foregroundStyle(theme.textPrimary).lineLimit(1)
                Text(subtitle).font(.stage(24, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
            }
            Spacer(minLength: 20)
            trailing()
        }
        .frame(width: Layout.contentWidth, height: Layout.headerHeight, alignment: .bottom)
    }

    // MARK: Channel grid

    private var gridScroll: CGFloat {
        let line = controller.focusedLine
        guard controller.mainRow >= 1, line > 0 else { return 0 }
        return Layout.lineAnchor - (Layout.bodyTop + CGFloat(line) * Layout.lineHeight)
    }

    private var channelGrid: some View {
        let channels = controller.channels
        let line = controller.focusedLine
        let lines = controller.gridLines
        let first = max(0, line - 2)
        let last = min(lines, line + 4)
        return ZStack(alignment: .topLeading) {
            header(title: controller.title, subtitle: controller.subtitle) {
                if store.guideServerError != nil {
                    Label("Guide server unavailable", systemImage: "exclamationmark.triangle.fill")
                        .font(.stage(21, .medium)).foregroundStyle(theme.warning)
                        .padding(.bottom, 14)
                }
                let sortFocused = mainFocused && controller.mainRow == 0
                LiveTVPill(icon: "arrow.up.arrow.down", title: store.sort.rawValue, focused: sortFocused)
                    .edgeNudge(controller.nudge, active: sortFocused)
            }
            .offset(x: Layout.contentLeft, y: Layout.headerTop)

            if channels.isEmpty {
                Text(controller.emptyText)
                    .font(.stage(26, .medium)).foregroundStyle(theme.textSecondary)
                    .multilineTextAlignment(.center)
                    .frame(width: Layout.contentWidth, height: 420)
                    .offset(x: Layout.contentLeft, y: Layout.bodyTop)
            }

            ForEach(Array(first..<max(first, last)), id: \.self) { lineIndex in
                ForEach(0..<controller.itemsInLine(lineIndex), id: \.self) { column in
                    let channel = channels[lineIndex * StageLiveTVController.columns + column]
                    let focused = mainFocused && controller.mainRow == lineIndex + 1 && controller.column == column
                    StageLiveChannelCard(channel: channel, focused: focused, size: Layout.card)
                        .edgeNudge(controller.nudge, active: focused)
                        .zIndex(focused ? 1 : 0)
                        .offset(
                            x: Layout.contentLeft + CGFloat(column) * (Layout.card.width + Layout.cardGap),
                            y: Layout.bodyTop + CGFloat(lineIndex) * Layout.lineHeight
                        )
                        .id(channel.id)
                }
            }
        }
        .frame(width: Layout.mainWidth, alignment: .topLeading)
        .offset(y: gridScroll)
        .animation(StageMotion.rowTravel, value: gridScroll)
    }

    // MARK: Guide

    private var perMinute: CGFloat { Layout.guideWidth / CGFloat(StageLiveTVController.guideWindowMinutes) }

    private var guide: some View {
        let channels = controller.channels
        let origin = controller.guideOrigin
        let first = controller.guideFirstRow
        let drawFrom = max(0, first - 1)
        let drawTo = min(channels.count, first + StageLiveTVController.guideVisibleRows + 2)
        let headerFocus: Int? = mainFocused && controller.mainRow == 0 ? controller.headerIndex : nil
        return ZStack(alignment: .topLeading) {
            header(
                title: "Guide",
                subtitle: "\(store.market.title) · \(LiveTVStore.genreLabel(store.genre, market: store.market)) · \(channels.count) channels"
            ) {
                HStack(spacing: 12) {
                    LiveTVRoundIcon(icon: "chevron.left", focused: headerFocus == 0, dimmed: controller.guideOffsetHours <= -2)
                        .edgeNudge(controller.nudge, active: headerFocus == 0)
                    LiveTVPill(title: "Now", prominent: controller.guideOffsetHours == 0, focused: headerFocus == 1)
                        .edgeNudge(controller.nudge, active: headerFocus == 1)
                    LiveTVRoundIcon(icon: "chevron.right", focused: headerFocus == 2, dimmed: controller.guideOffsetHours >= 12)
                        .edgeNudge(controller.nudge, active: headerFocus == 2)
                }
            }
            .offset(x: Layout.contentLeft, y: Layout.headerTop)

            timeHeader(origin: origin)
                .offset(x: Layout.contentLeft, y: Layout.bodyTop)

            ZStack(alignment: .topLeading) {
                if channels.isEmpty {
                    Text(controller.emptyText)
                        .font(.stage(26, .medium)).foregroundStyle(theme.textSecondary)
                        .frame(width: Layout.contentWidth, height: 300)
                }
                ForEach(Array(drawFrom..<max(drawFrom, drawTo)), id: \.self) { index in
                    guideRow(channels[index], row: index, origin: origin)
                        .offset(y: 12 + CGFloat(index - first) * Layout.guideRow)
                        .id(channels[index].id)
                }
            }
            .frame(width: Layout.contentWidth, height: Layout.guideViewport, alignment: .topLeading)
            .clipped()
            .offset(x: Layout.contentLeft, y: Layout.bodyTop + 48)
            .animation(StageMotion.rowTravel, value: first)
        }
        .frame(width: Layout.mainWidth, alignment: .topLeading)
    }

    private func timeHeader(origin: Date) -> some View {
        HStack(spacing: 0) {
            Text(Calendar.current.isDateInToday(origin) ? "Today" : origin.formatted(.dateTime.weekday(.wide)))
                .font(.stage(21, .semibold)).foregroundStyle(theme.textSecondary)
                .frame(width: Layout.guideChannel, alignment: .leading)
            ZStack(alignment: .topLeading) {
                ForEach(0..<6, id: \.self) { i in
                    Text(LiveTVFormat.time.string(from: origin.addingTimeInterval(Double(i) * 1800)))
                        .font(.stage(21, .medium)).foregroundStyle(theme.textTertiary)
                        .fixedSize()
                        .offset(x: CGFloat(i) * 30 * perMinute + 6)
                }
                let nowX = CGFloat(store.now.timeIntervalSince(origin) / 60) * perMinute
                if nowX >= 0 && nowX <= Layout.guideWidth {
                    Circle().fill(Color.flixorBrand).frame(width: 14, height: 14).offset(x: nowX - 6, y: 30)
                }
            }
            .frame(width: Layout.guideWidth, height: 48, alignment: .topLeading)
        }
        .frame(height: 48, alignment: .top)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1) }
    }

    private func guideRow(_ channel: LiveChannel, row: Int, origin: Date) -> some View {
        let entry = store.guideEntry(for: channel)
        let programs = controller.guidePrograms(for: channel)
        let rowFocused = mainFocused && controller.mainRow == row + 1
        let focusedColumn = rowFocused ? controller.guideColumn(in: programs) : nil
        let window = StageLiveTVController.guideWindowMinutes
        return HStack(spacing: 0) {
            HStack(spacing: 16) {
                LiveTVLogo(channel: channel, width: 84, height: 56)
                Text(channel.displayName).font(.stage(24, .semibold)).foregroundStyle(theme.textPrimary).lineLimit(2)
                Spacer(minLength: 8)
            }
            .frame(width: Layout.guideChannel, height: 104)

            ZStack(alignment: .topLeading) {
                if programs.isEmpty {
                    Text(entry == nil ? "Loading…" : "Schedule not available")
                        .font(.stage(21, .medium)).foregroundStyle(theme.textTertiary)
                        .padding(.leading, 20)
                        .frame(width: Layout.guideWidth - 4, height: 96, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(rowFocused ? 0.2 : 0.03)))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(rowFocused ? 1 : 0), lineWidth: 4))
                        .edgeNudge(controller.nudge, active: rowFocused)
                        .offset(y: 4)
                }
                ForEach(Array(programs.enumerated()), id: \.element.id) { index, program in
                    let x0 = CGFloat(max(0, program.start.timeIntervalSince(origin) / 60)) * perMinute
                    let x1 = CGFloat(min(window, program.end.timeIntervalSince(origin) / 60)) * perMinute
                    programCell(program, width: max(6, x1 - x0 - 4), focused: focusedColumn == index)
                        .offset(x: x0, y: 4)
                }
                let nowX = CGFloat(store.now.timeIntervalSince(origin) / 60) * perMinute
                if nowX >= 0 && nowX <= Layout.guideWidth {
                    Rectangle().fill(Color.flixorBrand.opacity(0.9)).frame(width: 3, height: 104).offset(x: nowX)
                }
            }
            .frame(width: Layout.guideWidth, height: 104, alignment: .topLeading)
            .clipped()
        }
        .frame(height: 104)
    }

    private func programCell(_ program: LiveProgram, width: CGFloat, focused: Bool) -> some View {
        let airing = program.isAiring(at: store.now)
        return VStack(alignment: .leading, spacing: 5) {
            Text(program.title)
                .font(.stage(24, airing ? .semibold : .medium))
                .foregroundStyle(airing || focused ? theme.textPrimary : theme.textSecondary)
                .lineLimit(1)
            Text(LiveTVFormat.range(program)).font(.stage(19, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
        }
        .padding(.horizontal, width > 60 ? 20 : 4)
        .frame(width: width, height: 96, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(focused ? 0.2 : (airing ? 0.11 : 0.05))))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(focused ? 1 : 0), lineWidth: 4))
        .clipped()
        .edgeNudge(controller.nudge, active: focused)
        .animation(.easeInOut(duration: 0.15), value: focused)
    }

    /// The program the details card describes: the guide's focused cell.
    private var guideCardSubject: (channel: LiveChannel, program: LiveProgram)? {
        guard mainFocused, !controller.isPlaying, controller.content == .guide, controller.mainRow >= 1 else { return nil }
        return controller.focusedProgram
    }

    private func guideCard(_ channel: LiveChannel, _ program: LiveProgram) -> some View {
        let airing = program.isAiring(at: store.now)
        let source = store.guideEntry(for: channel)?.source
        return VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Rectangle().fill(theme.surface)
                LiveTVLogo(channel: channel, width: 160, height: 88, plain: true)
                if store.guideServer?.isComplete == true, airing {
                    LiveTVRemoteImage(path: LiveTVArtwork.thumbnailPath(channelId: channel.id, title: program.title)) { Color.clear }
                }
                LinearGradient(colors: [.clear, theme.surfaceElevated], startPoint: .center, endPoint: .bottom)
            }
            .frame(width: 540, height: 150)
            .clipped()

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 12) {
                    if airing { LiveBadge() }
                    Text("\(channel.displayName) · \(LiveTVFormat.range(program))")
                        .font(.stage(20, .medium)).foregroundStyle(theme.textSecondary).lineLimit(1)
                }
                Text(program.title).font(.stage(32, .heavy)).tracking(-0.5).foregroundStyle(theme.textPrimary).lineLimit(2)
                if let metadata = program.metadata, !metadata.isEmpty {
                    Text(metadata).font(.stage(19, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
                }
                if !program.description.isEmpty {
                    Text(program.description).font(.stage(22, .medium)).lineSpacing(4).foregroundStyle(theme.textSecondary).lineLimit(2)
                }
                if airing {
                    LiveTVProgressBar(value: LiveTVFormat.progress(program, now: store.now)).padding(.top, 4)
                }
                HStack(spacing: 14) {
                    if airing {
                        LiveTVPill(icon: "play.fill", title: "Watch live", prominent: true, focused: false)
                    } else {
                        Text("Starts at \(LiveTVFormat.time.string(from: program.start))")
                            .font(.stage(22, .semibold)).foregroundStyle(theme.textSecondary)
                    }
                    Spacer()
                    Image(systemName: store.isFavorite(channel) ? "star.fill" : "star")
                        .font(.stage(28, .semibold))
                        .foregroundStyle(store.isFavorite(channel) ? theme.warning : theme.textSecondary)
                }
                .padding(.top, 6)
                if let source {
                    Text(source).font(.stage(17, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
                }
            }
            .padding(.horizontal, 28)
            .padding(.top, 4)
            .padding(.bottom, 26)
        }
        .frame(width: 540)
        .background(theme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.7), radius: 40, x: 0, y: 40)
    }

    // MARK: Sheets

    @ViewBuilder
    private func sheetView(_ sheet: StageLiveTVController.Sheet) -> some View {
        switch sheet {
        case .details(let channel):
            ZStack {
                Color.black.opacity(0.6)
                channelDetails(channel)
            }
            .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        case .order(let index, let grabbed):
            ZStack(alignment: .trailing) {
                Color.black.opacity(0.5)
                orderPanel(index: index, grabbed: grabbed)
            }
            .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        }
    }

    /// Channel identity and evidence, as in the Mac's details sheet.
    private func channelDetails(_ channel: LiveChannel) -> some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(spacing: 24) {
                LiveTVLogo(channel: channel, width: 132, height: 84)
                VStack(alignment: .leading, spacing: 4) {
                    Text(channel.displayName).font(.stage(40, .bold)).foregroundStyle(theme.textPrimary)
                    Text(channel.category).font(.stage(24, .medium)).foregroundStyle(theme.textSecondary)
                }
                Spacer()
            }
            VStack(alignment: .leading, spacing: 14) {
                detail("Provider name", channel.originalName)
                detail("Feed", channel.feed)
                detail("Genre", channel.genre)
                if let location = channel.location { detail("Station", "\(location.callsign) · \(location.city), \(location.state)") }
                detail("Sources", channel.sources.isEmpty ? "1 (no verified alternates)" : "\(channel.sources.count) verified")
            }
            if let evidence = channel.evidence {
                Rectangle().fill(theme.separator).frame(height: 1)
                Text("Evidence · \(evidence.status)").font(.stage(26, .semibold)).foregroundStyle(theme.textPrimary)
                Text(evidence.note).font(.stage(23, .medium)).lineSpacing(4).foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text("Checked \(evidence.checkedAt)").font(.stage(19, .medium)).foregroundStyle(theme.textTertiary)
            }
            Text("Press Back to close").font(.stage(19, .medium)).foregroundStyle(theme.textTertiary)
        }
        .padding(44)
        .frame(width: 940)
        .background(theme.surfaceElevated)
        .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1.5))
        .shadow(color: .black.opacity(0.6), radius: 50, x: 0, y: 30)
    }

    private func detail(_ label: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 20) {
            Text(label).font(.stage(23, .medium)).foregroundStyle(theme.textTertiary).frame(width: 220, alignment: .leading)
            Text(value).font(.stage(23, .medium)).foregroundStyle(theme.textPrimary).lineLimit(2)
        }
    }

    /// Custom channel order (the Mac's reorder sheet): select a channel to pick
    /// it up, move it with Up and Down, select again to put it down.
    private func orderPanel(index: Int, grabbed: Bool) -> some View {
        let ordered = store.customOrderedLineup
        let rowHeight: CGFloat = 84
        let visible = 9
        let first = max(0, min(index - visible / 2, ordered.count - visible))
        let last = min(ordered.count, first + visible + 1)
        return VStack(alignment: .leading, spacing: 0) {
            Text("Custom channel order").font(.stage(36, .bold)).foregroundStyle(theme.textPrimary)
            Text(grabbed ? "Move it with Up and Down, then press Select to put it down." : "Used when Sort is set to Custom. Select a channel to move it.")
                .font(.stage(21, .medium)).foregroundStyle(theme.textSecondary)
                .padding(.top, 8).padding(.bottom, 26)
            ZStack(alignment: .top) {
                ForEach(Array(first..<max(first, last)), id: \.self) { row in
                    let channel = ordered[row]
                    let focused = row == index
                    HStack(spacing: 18) {
                        Text("\(row + 1)").font(.stage(20, .medium)).monospacedDigit()
                            .foregroundStyle(focused ? Color.black.opacity(0.5) : theme.textTertiary)
                            .frame(width: 48, alignment: .trailing)
                        LiveTVLogo(channel: channel, width: 76, height: 50, onLight: focused)
                        Text(channel.displayName).font(.stage(25, focused ? .semibold : .medium)).lineLimit(1)
                            .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textPrimary)
                        Spacer()
                        if focused {
                            Image(systemName: grabbed ? "chevron.up.chevron.down" : "line.3.horizontal")
                                .font(.stage(24, .semibold))
                                .foregroundStyle(grabbed ? theme.accent : Color.black.opacity(0.45))
                        }
                    }
                    .padding(.horizontal, 18)
                    .frame(width: 560, height: rowHeight - 8)
                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(focused ? Color.white : Color.clear))
                    .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(theme.accent.opacity(focused && grabbed ? 1 : 0), lineWidth: 5))
                    .scaleEffect(focused ? 1.03 : 1)
                    .edgeNudge(controller.nudge, active: focused)
                    .frame(width: 588)
                    .offset(y: CGFloat(row - first) * rowHeight)
                    .id(channel.id)
                }
            }
            .frame(width: 588, height: CGFloat(visible) * rowHeight, alignment: .top)
            // Room for the focused row's growth and nudge; rows past an edge fade.
            .stageClip(x: 20, y: 14, fade: [first > 0 ? .top : [], first + visible < ordered.count ? .bottom : []])
            .animation(StageMotion.rowTravel, value: first)
            .animation(StageMotion.focusSpring, value: index)
        }
        .padding(.horizontal, 56)
        .padding(.top, 80)
        .frame(width: 700, height: StageMetrics.screen.height, alignment: .top)
        .background(.ultraThinMaterial)
        .background(theme.surface.opacity(0.7))
        .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1) }
    }
}

// MARK: - Segmented control

/// Capsule segmented control in Flixor's style (selected = white fill).
struct LiveTVSegmented: View {
    let titles: [String]
    let selected: Int
    /// The segment under focus, when segments take focus one at a time.
    var focused: Int?
    var fill = false
    /// The whole control is one focus stop (the market switch).
    var ringed = false
    var nudge: EdgeNudge?
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        HStack(spacing: 4) {
            ForEach(Array(titles.enumerated()), id: \.offset) { index, title in
                let isSelected = selected == index
                let isFocused = focused == index
                Text(title)
                    .font(.stage(24, .semibold))
                    .foregroundStyle(isSelected ? Color(hex: 0x0A0A0A) : (isFocused ? .white : theme.textSecondary))
                    .lineLimit(1)
                    .padding(.horizontal, fill ? 6 : 30)
                    .frame(maxWidth: fill ? .infinity : nil)
                    .frame(height: 52)
                    .background(Capsule().fill(isSelected ? Color.white : .clear))
                    .overlay(Capsule().strokeBorder(Color.white.opacity(isFocused ? 0.9 : 0), lineWidth: 4).padding(-4))
                    .scaleEffect(isFocused ? 1.08 : 1)
                    .zIndex(isFocused ? 1 : 0)
                    .edgeNudge(nudge, active: isFocused)
                    .animation(StageMotion.focusSpring, value: isFocused)
            }
        }
        .padding(5)
        .background(Capsule().fill(Color.white.opacity(0.08)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(ringed ? 0.9 : 0), lineWidth: 4).padding(-4))
        .scaleEffect(ringed ? 1.03 : 1)
        .animation(StageMotion.focusSpring, value: ringed)
        .animation(.easeInOut(duration: 0.15), value: selected)
    }
}

// MARK: - Channel card

/// One channel: the airing program's artwork (from the xtream-web server), the
/// channel logo, now and next, and a live progress line.
struct StageLiveChannelCard: View {
    let channel: LiveChannel
    let focused: Bool
    let size: CGSize
    @ObservedObject private var store = LiveTVStore.shared
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        let entry = store.guideEntry(for: channel)
        let now = store.now
        let current = entry?.current(at: now)
        let next = entry?.next(after: current?.end ?? now)
        let hasServer = store.guideServer?.isComplete == true
        let favorite = store.isFavorite(channel)

        VStack(alignment: .leading, spacing: 16) {
            ZStack {
                // Artwork: the airing program's picture, else the logo on a quiet tile.
                Rectangle().fill(theme.surface)
                LiveTVLogo(channel: channel, width: 200, height: 106, plain: true)
                if hasServer {
                    LiveTVRemoteImage(path: LiveTVArtwork.thumbnailPath(channelId: channel.id, title: current?.title)) { Color.clear }
                        .frame(width: size.width, height: size.height)
                        .clipped()
                }
                LinearGradient(colors: [.clear, .clear, .black.opacity(0.78)], startPoint: .top, endPoint: .bottom)

                VStack {
                    HStack(alignment: .top) {
                        LiveTVLogo(channel: channel, width: 84, height: 54)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        Spacer()
                        if favorite {
                            Image(systemName: "star.fill")
                                .font(.stage(22, .semibold))
                                .foregroundStyle(theme.warning)
                                .frame(width: 48, height: 48)
                                .background(.ultraThinMaterial, in: Circle())
                        }
                    }
                    Spacer()
                    HStack(alignment: .bottom) {
                        if current != nil { LiveBadge() }
                        Spacer()
                        if let current {
                            Text(LiveTVFormat.remaining(current, now: now))
                                .font(.stage(19, .semibold)).foregroundStyle(.white.opacity(0.9))
                        }
                    }
                }
                .padding(14)
                .padding(.bottom, 2)

                Image(systemName: "play.fill")
                    .font(.stage(34, .semibold))
                    .foregroundStyle(Color(hex: 0x0A0A0A))
                    .frame(width: 84, height: 84)
                    .background(Circle().fill(.white))
                    .shadow(color: .black.opacity(0.5), radius: 20, x: 0, y: 20)
                    .scaleEffect(focused ? 1 : 0.6)
                    .opacity(focused ? 1 : 0)
                    .animation(StageMotion.focusSpring, value: focused)
            }
            .frame(width: size.width, height: size.height)
            .overlay(alignment: .bottom) {
                if let current { LiveTVProgressBar(value: LiveTVFormat.progress(current, now: now), height: 5) }
            }
            .clipShape(RoundedRectangle(cornerRadius: StageMetrics.landscapeRadius, style: .continuous))
            .stageCardFocus(focused, scale: 1.05, radius: StageMetrics.landscapeRadius)

            VStack(alignment: .leading, spacing: 3) {
                Text(current?.title ?? channel.displayName)
                    .font(.stage(26, .semibold))
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                Text(current != nil ? channel.displayName : LiveTVFormat.context(channel))
                    .font(.stage(21, .medium))
                    .foregroundStyle(theme.textSecondary)
                    .lineLimit(1)
                if let next {
                    Text("Next · \(next.title) · \(LiveTVFormat.time.string(from: next.start))")
                        .font(.stage(19, .medium))
                        .foregroundStyle(theme.textTertiary)
                        .lineLimit(1)
                }
            }
            .frame(width: size.width, alignment: .leading)
            .offset(y: focused ? 8 : 0)
            .animation(StageMotion.focusSpring, value: focused)
        }
        .frame(width: size.width, alignment: .topLeading)
    }
}
#endif
