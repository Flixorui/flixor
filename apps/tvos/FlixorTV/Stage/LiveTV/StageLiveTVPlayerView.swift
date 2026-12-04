//
//  StageLiveTVPlayerView.swift
//  FlixorTV
//
//  Personal build only (FLIXOR_LIVE_TV). The live player as on the Mac: the
//  channel and program block, a live progress line, one row of controls, and
//  panels for the source, audio and subtitles, and the channel list. Up and
//  Down change channel; Left and Right walk the controls.
//
//  Not here, because an Apple TV has no use for them: the volume slider, the
//  full screen button and typing a channel number.
//

#if FLIXOR_LIVE_TV
import Combine
import SwiftUI

@MainActor
final class StageLiveTVPlayerControls: ObservableObject {
    enum Control: String, Equatable {
        case playPause, previous, next, mute, goLive, favorite, source, tracks, channels
    }

    enum Panel: Equatable { case none, tracks, sources, channels }

    /// What the "Can't play this channel" card offers.
    enum ErrorAction: Equatable { case retry, useAuto, back }

    let player: StageLiveTVPlayerModel
    private let store = LiveTVStore.shared

    /// Set by the Live TV controller.
    var onTune: ((LiveChannel) -> Void)?
    var onClose: (() -> Void)?
    var onNeedsGuide: (([String]) -> Void)?

    @Published private(set) var overlayVisible = true
    @Published private(set) var focused: Control = .playPause
    @Published private(set) var panel: Panel = .none
    @Published private(set) var panelIndex = 0
    @Published private(set) var tracksTab = 0
    @Published private(set) var errorIndex = 0
    /// The list the viewer zaps through: the filter at the time playback began.
    @Published private(set) var zapList: [LiveChannel] = []
    @Published private(set) var returnsTo: LiveTVScreen = .channels
    @Published private(set) var nudge: EdgeNudge?

    private var previousChannel: LiveChannel?
    private var hideTask: Task<Void, Never>?
    private var nudgeToken = 0
    private var cancellables: Set<AnyCancellable> = []

    init(player: StageLiveTVPlayerModel) {
        self.player = player
        // The controls change with the player (Go live appears while paused).
        player.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.playerChanged() }
            .store(in: &cancellables)
    }

    var channel: LiveChannel? { store.playing }

    var controls: [Control] {
        var list: [Control] = [.playPause, .previous, .next, .mute]
        if player.isPaused { list.append(.goLive) }
        list.append(.favorite)
        if player.sourceIndexLabel != nil { list.append(.source) }
        list += [.tracks, .channels]
        return list
    }

    var isFailed: Bool {
        if case .failed = player.state { return true }
        return false
    }

    /// A pinned source that fails stays pinned, so the card offers Auto again.
    var errorActions: [ErrorAction] {
        player.pinnedSourceId != nil ? [.retry, .useAuto, .back] : [.retry, .back]
    }

    /// The overlay stays up while nothing is playing or a panel is open.
    var showsOverlay: Bool { overlayVisible || player.state != .playing || panel != .none }

    var sourceRows: Int { (channel?.sources.count ?? 0) + 1 }

    var trackRows: Int {
        tracksTab == 0 ? player.audioTracks.count : player.subtitleTracks.count + 1
    }

    var focusPlace: String {
        if isFailed { return "error.\(errorIndex)" }
        switch panel {
        case .tracks: return "tracks.\(tracksTab).\(panelIndex)"
        case .sources: return "sources.\(panelIndex)"
        case .channels: return "channels.\(panelIndex)"
        case .none: return showsOverlay ? focused.rawValue : "hidden"
        }
    }

    // MARK: Lifecycle

    func begin(list: [LiveChannel], channel: LiveChannel, returnsTo: LiveTVScreen) {
        zapList = list
        if !zapList.contains(channel) { zapList.insert(channel, at: 0) }
        self.returnsTo = returnsTo
        previousChannel = nil
        panel = .none
        focused = .playPause
        errorIndex = 0
        showOverlay()
    }

    func end() {
        hideTask?.cancel()
        panel = .none
    }

    private func playerChanged() {
        if !controls.contains(focused) { focused = .playPause }
        if player.state != .playing { overlayVisible = true }
        if errorIndex >= errorActions.count { errorIndex = 0 }
    }

    // MARK: Remote

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        if isFailed {
            if direction.isHorizontal {
                let next = errorIndex + direction.step
                guard errorActions.indices.contains(next) else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { errorIndex = next }
            } else {
                zap(direction.step)
            }
            return .handled
        }
        switch panel {
        case .none:
            if !direction.isHorizontal {
                zap(direction.step)
                showOverlay()
                return .handled
            }
            guard showsOverlay else {
                showOverlay()
                return .handled
            }
            let list = controls
            let index = (list.firstIndex(of: focused) ?? 0) + direction.step
            guard list.indices.contains(index) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { focused = list[index] }
            showOverlay()
        case .channels:
            switch direction {
            case .left:
                close(panel: .channels)
            case .right:
                return edge(direction)
            case .up, .down:
                let next = panelIndex + direction.step
                guard zapList.indices.contains(next) else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { panelIndex = next }
                requestGuideAroundPanel()
            }
        case .sources:
            guard !direction.isHorizontal else { return edge(direction) }
            let next = panelIndex + direction.step
            guard (0..<sourceRows).contains(next) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { panelIndex = next }
        case .tracks:
            if direction.isHorizontal {
                let next = tracksTab + direction.step
                guard (0...1).contains(next) else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) {
                    tracksTab = next
                    panelIndex = 0
                }
            } else {
                let next = panelIndex + direction.step
                guard (0..<trackRows).contains(next) else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { panelIndex = next }
            }
        }
        return .handled
    }

    func select() {
        if isFailed {
            let actions = errorActions
            switch actions[min(errorIndex, actions.count - 1)] {
            case .retry: player.retry()
            case .useAuto: player.selectSource(nil)
            case .back: onClose?()
            }
            errorIndex = 0
            panel = .none
            return
        }
        switch panel {
        case .none:
            guard showsOverlay else { return showOverlay() }
            perform(focused)
        case .channels:
            guard zapList.indices.contains(panelIndex) else { return }
            let chosen = zapList[panelIndex]
            close(panel: .channels)
            tune(chosen)
        case .sources:
            guard let channel else { return }
            if panelIndex == 0 {
                player.selectSource(nil)
            } else if channel.sources.indices.contains(panelIndex - 1) {
                player.selectSource(channel.sources[panelIndex - 1].id)
            }
        case .tracks:
            if tracksTab == 0 {
                if player.audioTracks.indices.contains(panelIndex) { player.selectAudio(player.audioTracks[panelIndex].id) }
            } else if panelIndex == 0 {
                player.selectSubtitle(nil)
            } else if player.subtitleTracks.indices.contains(panelIndex - 1) {
                player.selectSubtitle(player.subtitleTracks[panelIndex - 1].id)
            }
        }
    }

    func playPause() {
        guard !isFailed else { return }
        player.togglePause()
        showOverlay()
    }

    /// Back closes a panel first, then the player.
    func back() {
        if panel != .none {
            close(panel: panel)
        } else {
            onClose?()
        }
    }

    private func perform(_ control: Control) {
        switch control {
        case .playPause:
            player.togglePause()
        case .previous:
            zap(-1)
        case .next:
            zap(1)
        case .mute:
            player.isMuted.toggle()
        case .goLive:
            player.goLive()
            focused = .playPause
        case .favorite:
            if let channel { store.toggleFavorite(channel) }
        case .source:
            open(.sources)
        case .tracks:
            open(.tracks)
        case .channels:
            open(.channels)
        }
        showOverlay()
    }

    private func open(_ next: Panel) {
        switch next {
        case .channels:
            panelIndex = channel.flatMap { zapList.firstIndex(of: $0) } ?? 0
            requestGuideAroundPanel()
        case .sources:
            let pinned = player.pinnedSourceId
            panelIndex = pinned.flatMap { id in channel?.sources.firstIndex { $0.id == id } }.map { $0 + 1 } ?? 0
        case .tracks:
            tracksTab = 0
            panelIndex = max(0, player.audioTracks.firstIndex { $0.selected } ?? 0)
        case .none:
            break
        }
        withAnimation(StageMotion.settle) { panel = next }
    }

    private func close(panel closing: Panel) {
        withAnimation(StageMotion.settle) { panel = .none }
        showOverlay()
    }

    private func requestGuideAroundPanel() {
        let first = max(0, panelIndex - 4)
        let last = min(zapList.count, panelIndex + 8)
        guard first < last else { return }
        onNeedsGuide?(zapList[first..<last].map(\.id))
    }

    private func tune(_ next: LiveChannel) {
        guard next != channel else { return }
        previousChannel = channel
        errorIndex = 0
        onTune?(next)
        showOverlay()
    }

    private func zap(_ step: Int) {
        guard !zapList.isEmpty else { return }
        let index = channel.flatMap { zapList.firstIndex(of: $0) } ?? 0
        tune(zapList[(index + step + zapList.count) % zapList.count])
    }

    /// Shows the overlay and hides it again after four seconds of playback.
    func showOverlay() {
        withAnimation(.easeInOut(duration: 0.25)) { overlayVisible = true }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            guard let self, !Task.isCancelled, self.player.state == .playing, self.panel == .none else { return }
            withAnimation(.easeInOut(duration: 0.35)) { self.overlayVisible = false }
        }
    }

    @discardableResult
    private func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .edge
    }
}

// MARK: - View

struct StageLiveTVPlayerView: View {
    @ObservedObject var controls: StageLiveTVPlayerControls
    @ObservedObject var player: StageLiveTVPlayerModel
    @ObservedObject private var store = LiveTVStore.shared
    @Environment(\.flixorTheme) private var theme

    private var channel: LiveChannel? { store.playing }

    var body: some View {
        ZStack {
            Color.black
            // The channel's mark sits behind the picture until the first frame arrives.
            if let channel, player.state == .starting {
                LiveTVLogo(channel: channel, width: 420, height: 236, plain: true).opacity(0.5)
            }
            StageTrailerSurface(player: player.player, gravity: .resizeAspect)
                .brightness(player.isPaused ? -0.25 : 0)

            if player.state == .starting || (player.isBuffering && player.state == .playing) {
                VStack(spacing: 20) {
                    ProgressView().scaleEffect(1.8).tint(.white)
                    if let label = player.sourceIndexLabel, player.state == .starting {
                        Text("Trying source \(label)").font(.stage(22, .medium)).foregroundStyle(.white.opacity(0.7))
                    }
                }
                .offset(y: 110)
            }

            if controls.showsOverlay { overlay.transition(.opacity) }

            if case .failed(let message) = player.state {
                errorView(message)
            } else {
                panelView
            }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        .foregroundStyle(.white)
    }

    // MARK: Overlay

    private var overlay: some View {
        VStack(spacing: 0) {
            HStack(spacing: 24) {
                LiveTVRoundIcon(icon: "chevron.left", focused: false)
                if let channel {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(channel.displayName).font(.stage(28, .semibold))
                        Text(controls.returnsTo == .guide ? "Back to Guide" : "Back to Channels")
                            .font(.stage(20, .medium)).foregroundStyle(.white.opacity(0.6))
                    }
                }
                Spacer()
                LiveTVPill(icon: "chevron.left", title: "Flixor", focused: false)
            }
            .padding(.horizontal, 56)
            .padding(.top, 36)
            .padding(.bottom, 100)
            .background(LinearGradient(colors: [.black.opacity(0.75), .clear], startPoint: .top, endPoint: .bottom))

            Spacer()

            if let channel, !controls.isFailed { bottomBlock(channel) }
        }
    }

    private func bottomBlock(_ channel: LiveChannel) -> some View {
        let entry = store.guideEntry(for: channel)
        let now = store.now
        let current = entry?.current(at: now)
        let next = entry?.next(after: current?.end ?? now)
        return VStack(alignment: .leading, spacing: 24) {
            HStack(alignment: .center, spacing: 28) {
                LiveTVLogo(channel: channel, width: 148, height: 92)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 14) {
                        LiveBadge()
                        Text(current != nil ? channel.displayName : LiveTVFormat.context(channel))
                            .font(.stage(24, .semibold)).foregroundStyle(.white.opacity(0.75))
                    }
                    Text(current?.title ?? channel.displayName)
                        .font(.stage(52, .bold)).tracking(-1).lineLimit(1)
                    if let current, !current.description.isEmpty {
                        Text(current.description).font(.stage(24, .medium)).foregroundStyle(.white.opacity(0.7)).lineLimit(1)
                    }
                }
                Spacer(minLength: 40)
                if let next {
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("Up next · \(LiveTVFormat.time.string(from: next.start))")
                            .font(.stage(20, .medium)).foregroundStyle(.white.opacity(0.55))
                        Text(next.title).font(.stage(24, .semibold)).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
                    }
                    .frame(maxWidth: 480, alignment: .trailing)
                }
            }

            if let current {
                HStack(spacing: 20) {
                    Text(LiveTVFormat.time.string(from: current.start)).font(.stage(20, .medium)).monospacedDigit()
                    LiveTVProgressBar(value: LiveTVFormat.progress(current, now: now), height: 6)
                    Text(LiveTVFormat.time.string(from: current.end)).font(.stage(20, .medium)).monospacedDigit()
                }
            }

            controlRow(channel)
        }
        .padding(.horizontal, 56)
        .padding(.bottom, 44)
        .padding(.top, 150)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.88)], startPoint: .top, endPoint: .bottom))
    }

    private func controlRow(_ channel: LiveChannel) -> some View {
        let list = controls.controls
        let split = list.firstIndex { [.favorite, .source, .tracks, .channels].contains($0) } ?? list.count
        return HStack(spacing: 22) {
            ForEach(list[..<split], id: \.self) { control(_: $0, channel: channel) }
            Spacer()
            ForEach(list[split...], id: \.self) { control(_: $0, channel: channel) }
        }
    }

    @ViewBuilder
    private func control(_ control: StageLiveTVPlayerControls.Control, channel: LiveChannel) -> some View {
        let focused = controls.focused == control && controls.panel == .none
        Group {
            switch control {
            case .goLive:
                LiveTVPill(title: "Go live", prominent: true, focused: focused)
            default:
                Image(systemName: icon(for: control, channel: channel))
                    .font(.stage(control == .playPause ? 36 : 30, .semibold))
                    .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (control == .favorite && store.isFavorite(channel) ? theme.warning : .white))
                    .frame(width: control == .playPause ? 84 : 68, height: control == .playPause ? 84 : 68)
                    .background(Circle().fill(focused ? Color.white : Color.white.opacity(control == .playPause ? 0.14 : 0)))
                    .scaleEffect(focused ? 1.12 : 1)
                    .animation(StageMotion.focusSpring, value: focused)
            }
        }
        .edgeNudge(controls.nudge, active: focused)
        .accessibilityLabel(label(for: control, channel: channel))
    }

    private func icon(for control: StageLiveTVPlayerControls.Control, channel: LiveChannel) -> String {
        switch control {
        case .playPause: return player.isPaused ? "play.fill" : "pause.fill"
        case .previous: return "chevron.up"
        case .next: return "chevron.down"
        case .mute: return player.isMuted ? "speaker.slash.fill" : "speaker.wave.2.fill"
        case .goLive: return "dot.radiowaves.left.and.right"
        case .favorite: return store.isFavorite(channel) ? "star.fill" : "star"
        case .source: return "antenna.radiowaves.left.and.right"
        case .tracks: return "captions.bubble"
        case .channels: return "list.bullet"
        }
    }

    private func label(for control: StageLiveTVPlayerControls.Control, channel: LiveChannel) -> String {
        switch control {
        case .playPause: return player.isPaused ? "Play" : "Pause"
        case .previous: return "Previous channel"
        case .next: return "Next channel"
        case .mute: return player.isMuted ? "Unmute" : "Mute"
        case .goLive: return "Go live"
        case .favorite: return store.isFavorite(channel) ? "Remove from Favorites" : "Add to Favorites"
        case .source: return "Source"
        case .tracks: return "Audio and Subtitles"
        case .channels: return "Channels"
        }
    }

    // MARK: Panels

    @ViewBuilder
    private var panelView: some View {
        switch controls.panel {
        case .none:
            EmptyView()
        case .tracks:
            floatingPanel(width: 600) { tracksPanel }
        case .sources:
            if let channel { floatingPanel(width: 700) { sourcesPanel(channel) } }
        case .channels:
            HStack(spacing: 0) {
                Spacer()
                channelPanel
            }
            .transition(.move(edge: .trailing))
        }
    }

    private func floatingPanel<Content: View>(width: CGFloat, @ViewBuilder content: () -> Content) -> some View {
        content()
            .frame(width: width)
            .background(.ultraThinMaterial)
            .background(Color(hex: 0x141414).opacity(0.75))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.5), radius: 40, x: 0, y: 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
            .padding(.trailing, 56)
            .padding(.bottom, 170)
            .transition(.opacity.combined(with: .offset(y: 30)))
    }

    private func sourcesPanel(_ channel: LiveChannel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Source").font(.stage(26, .semibold)).padding(.horizontal, 16).padding(.bottom, 8)
            trackRow("Auto", detail: "Switches after an error or 25 s without progress",
                     selected: player.pinnedSourceId == nil, focused: controls.panelIndex == 0)
            ForEach(Array(channel.sources.enumerated()), id: \.element.id) { index, source in
                trackRow("Source \(index + 1)\(player.currentSourceId == source.id ? " · playing" : "")",
                         detail: [source.coast, source.quality, source.language].filter { !$0.isEmpty }.joined(separator: " · "),
                         selected: player.pinnedSourceId == source.id, focused: controls.panelIndex == index + 1)
            }
        }
        .padding(20)
    }

    private var tracksPanel: some View {
        VStack(spacing: 0) {
            HStack(spacing: 6) {
                tracksTab("Audio", 0)
                tracksTab("Subtitles", 1)
            }
            .padding(.horizontal, 12).padding(.top, 12)
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1).padding(.top, 12)
            VStack(spacing: 4) {
                if controls.tracksTab == 0 {
                    if player.audioTracks.isEmpty { emptyRow("This channel has one audio track.") }
                    ForEach(Array(player.audioTracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track.title, selected: track.selected, focused: controls.panelIndex == index)
                    }
                } else {
                    trackRow("Off", selected: !player.subtitleTracks.contains { $0.selected }, focused: controls.panelIndex == 0)
                    if player.subtitleTracks.isEmpty { emptyRow("No subtitles on this channel.") }
                    ForEach(Array(player.subtitleTracks.enumerated()), id: \.element.id) { index, track in
                        trackRow(track.title, selected: track.selected, focused: controls.panelIndex == index + 1)
                    }
                }
            }
            .padding(14)
        }
    }

    private func tracksTab(_ title: String, _ index: Int) -> some View {
        let selected = controls.tracksTab == index
        return Text(title)
            .font(.stage(24, selected ? .semibold : .regular))
            .foregroundStyle(selected ? .white : .white.opacity(0.5))
            .frame(maxWidth: .infinity)
            .frame(height: 58)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected ? Color.white.opacity(0.1) : .clear))
    }

    private func emptyRow(_ text: String) -> some View {
        Text(text).font(.stage(21, .medium)).foregroundStyle(.white.opacity(0.5))
            .frame(maxWidth: .infinity, alignment: .leading).padding(16)
    }

    /// A selectable row with a check circle, as in the Flixor player's track panel.
    private func trackRow(_ title: String, detail: String? = nil, selected: Bool, focused: Bool) -> some View {
        HStack(spacing: 16) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.stage(26, .medium))
                .foregroundStyle(selected ? theme.accent : (focused ? Color.black.opacity(0.35) : .white.opacity(0.3)))
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.stage(24, .medium)).lineLimit(1)
                    .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (selected ? .white : .white.opacity(0.75)))
                if let detail, !detail.isEmpty {
                    Text(detail).font(.stage(19, .medium)).lineLimit(1)
                        .foregroundStyle(focused ? Color.black.opacity(0.55) : .white.opacity(0.45))
                }
            }
            Spacer()
        }
        .padding(.vertical, 12)
        .padding(.horizontal, 16)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : (selected ? Color.white.opacity(0.08) : .clear)))
        .scaleEffect(focused ? 1.02 : 1)
        .edgeNudge(controls.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    private var channelPanel: some View {
        let label = LiveTVStore.genreLabel(store.genre, market: store.market)
        let rowHeight: CGFloat = 104
        let visible = 8
        let first = max(0, min(controls.panelIndex - 3, controls.zapList.count - visible))
        let last = min(controls.zapList.count, first + visible + 1)
        return VStack(alignment: .leading, spacing: 0) {
            Text(label == "All" ? store.market.title : label)
                .font(.stage(30, .bold))
                .padding(.horizontal, 30).padding(.top, 70).padding(.bottom, 20)
            ZStack(alignment: .top) {
                ForEach(Array(first..<max(first, last)), id: \.self) { index in
                    zapRow(controls.zapList[index], focused: controls.panelIndex == index)
                        .frame(height: rowHeight - 8)
                        .offset(y: CGFloat(index - first) * rowHeight)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .padding(.horizontal, 18)
            // Room above for the first row's growth and nudge; rows scrolled past it fade.
            .stageClip(y: 14, fade: first > 0 ? .top : [])
            .animation(StageMotion.rowTravel, value: first)
        }
        .frame(width: 620)
        .frame(maxHeight: .infinity)
        .background(.ultraThinMaterial)
        .background(Color(hex: 0x141414).opacity(0.75))
        .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1) }
    }

    private func zapRow(_ c: LiveChannel, focused: Bool) -> some View {
        let current = store.guideEntry(for: c)?.current(at: store.now)
        let isCurrent = c == channel
        return HStack(spacing: 18) {
            LiveTVLogo(channel: c, width: 92, height: 60, onLight: focused)
            VStack(alignment: .leading, spacing: 4) {
                Text(current?.title ?? c.displayName).font(.stage(24, .semibold)).lineLimit(1)
                    .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
                Text(current != nil ? c.displayName : LiveTVFormat.context(c)).font(.stage(19, .medium)).lineLimit(1)
                    .foregroundStyle(focused ? Color.black.opacity(0.55) : .white.opacity(0.6))
                if let current { LiveTVProgressBar(value: LiveTVFormat.progress(current, now: store.now), height: 3).padding(.top, 3) }
            }
            Spacer(minLength: 0)
            if isCurrent { LiveDot(size: 12) }
        }
        .padding(.horizontal, 14)
        .frame(maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(focused ? Color.white : (isCurrent ? Color.white.opacity(0.12) : .clear)))
        .scaleEffect(focused ? 1.02 : 1)
        .edgeNudge(controls.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    private func errorView(_ message: String) -> some View {
        VStack(spacing: 22) {
            Image(systemName: "antenna.radiowaves.left.and.right.slash").font(.stage(64, .light))
            Text("Can't play this channel").font(.stage(36, .bold))
            Text(message).font(.stage(24, .medium)).foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center).frame(maxWidth: 760)
            HStack(spacing: 28) {
                ForEach(Array(controls.errorActions.enumerated()), id: \.offset) { index, action in
                    let focused = controls.errorIndex == index
                    LiveTVPill(title: action == .retry ? "Try again" : (action == .useAuto ? "Use Auto" : "Back"), focused: focused)
                        .edgeNudge(controls.nudge, active: focused)
                }
            }
            .padding(.top, 8)
        }
        .padding(56)
        .background(Color(hex: 0x141414).opacity(0.85), in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }
}
#endif
