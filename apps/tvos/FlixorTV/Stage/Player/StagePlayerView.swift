//
//  StagePlayerView.swift
//  FlixorTV
//
//  Draws the player from the approved mockup (section "player"): title block
//  top left, the play/pause pop in the centre, Skip pill and Next Episode card
//  bottom right, the scrubber with buffer and marks, the scrub thumbnail and
//  label (StagePlayerThumbnails.swift), time labels, the button
//  row, and the side panel. It only draws StagePlayerController's state.
//

import SwiftUI

struct StagePlayerView: View {
    @ObservedObject var controller: StagePlayerController
    @ObservedObject private var session: StagePlayerSession
    @Environment(\.flixorTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var videoView: AnyView?
    @State private var popScale: CGFloat = 0.8
    @State private var popOpacity: Double = 0

    init(controller: StagePlayerController) {
        self.controller = controller
        _session = ObservedObject(wrappedValue: controller.session)
    }

    private var ui: Bool { controller.overlayVisible || controller.panel != .none }
    private var shrink: Bool { controller.nextCardVisible }

    var body: some View {
        ZStack {
            Color.black

            video
                .clipShape(RoundedRectangle(cornerRadius: shrink ? 50 : 0, style: .continuous))
                .scaleEffect(shrink ? 0.56 : 1, anchor: .topLeading)
                .offset(x: shrink ? 70 : 0, y: shrink ? 70 : 0)
                .animation(reduceMotion ? nil : StageMotion.settle, value: shrink)

            if let cue = session.overlayCueText { cueText(cue) }

            dim.opacity(ui ? 1 : 0).animation(.easeInOut(duration: 0.35), value: ui)

            if !controller.isFailed, session.phase == .loading || session.isBuffering || session.statusMessage != nil {
                VStack(spacing: 22) {
                    ProgressView().scaleEffect(1.8).tint(.white)
                    if let status = session.statusMessage {
                        Text(status).font(.stage(26, .medium)).foregroundStyle(.white.opacity(0.8))
                    }
                }
            }

            centerPop

            topBlock
                .opacity(ui ? 1 : 0)
                .offset(y: ui || reduceMotion ? 0 : -14)
                .animation(StageMotion.settle, value: ui)

            bottomBlock
                .opacity(ui && !controller.isFailed ? 1 : 0)
                .offset(y: ui || reduceMotion ? 0 : 22)
                .animation(StageMotion.settle, value: ui)

            skipPill
            nextCard

            if let stats = session.stats, session.showStats { statsOverlay(stats) }

            if case .failed(let message) = session.phase { errorCard(message) }

            panelView
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        .foregroundStyle(.white)
        .onAppear { if videoView == nil { videoView = session.engine.makeView(aspect: session.aspect) } }
        // The engine was replaced (AetherEngine could not start the title): show the new one's picture.
        .onChange(of: session.engineGeneration) { _, _ in videoView = session.engine.makeView(aspect: session.aspect) }
        .onChange(of: controller.centerPop?.token) { _, token in
            guard token != nil else { return }
            if reduceMotion {
                popScale = 1; popOpacity = 1
                withAnimation(.easeOut(duration: 0.6).delay(0.3)) { popOpacity = 0 }
                return
            }
            popScale = 0.8; popOpacity = 0
            withAnimation(.timingCurve(0.66, 0, 0.34, 1, duration: 0.18)) { popScale = 1; popOpacity = 1 }
            withAnimation(.timingCurve(0.66, 0, 0.34, 1, duration: 0.3).delay(0.5)) { popScale = 1.08; popOpacity = 0 }
        }
    }

    // MARK: Video

    @ViewBuilder private var video: some View {
        if let videoView {
            videoView.frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        } else {
            Color.black
        }
    }

    private var dim: some View {
        ZStack {
            LinearGradient(stops: [.init(color: .black.opacity(0.72), location: 0), .init(color: .clear, location: 0.26)],
                           startPoint: .top, endPoint: .bottom)
            LinearGradient(stops: [.init(color: .black.opacity(0.88), location: 0), .init(color: .black.opacity(0.5), location: 0.22), .init(color: .clear, location: 0.46)],
                           startPoint: .bottom, endPoint: .top)
        }
        .allowsHitTesting(false)
    }

    /// An addon subtitle the engine cannot load itself (AVKit), in the saved appearance.
    private func cueText(_ text: String) -> some View {
        let a = session.appearance
        return VStack {
            Spacer()
            Text(text)
                .font(.system(size: CGFloat(a.fontSize) * 0.9, weight: a.bold ? .bold : .semibold))
                .foregroundStyle(Color(hex: a.textColor))
                .multilineTextAlignment(.center)
                .shadow(color: Color(hex: a.borderColor), radius: max(1, a.borderSize), x: 0, y: 0)
                .padding(.horizontal, 24).padding(.vertical, 10)
                .background(Color(hex: a.backgroundColor).opacity(a.backgroundOpacity), in: RoundedRectangle(cornerRadius: 8))
                .padding(.bottom, ui ? 330 : 80 + CGFloat(100 - min(100, a.position)) * 6)
        }
        .frame(maxWidth: 1500)
        .animation(StageMotion.settle, value: ui)
    }

    @ViewBuilder private var centerPop: some View {
        if let pop = controller.centerPop {
            Image(systemName: pop.icon)
                .font(.system(size: 72, weight: .semibold))
                .frame(width: 150, height: 150)
                .background(.ultraThinMaterial, in: Circle())
                .background(Circle().fill(Color.black.opacity(0.5)))
                .scaleEffect(popScale)
                .opacity(popOpacity)
                .allowsHitTesting(false)
        }
    }

    // MARK: Top

    private var topBlock: some View {
        let item = session.item
        let isEpisode = item.type == "episode"
        let title = isEpisode ? (item.grandparentTitle ?? item.title) : item.title
        let episode = [item.parentIndex.map { "S\($0)" }, item.index.map { "E\($0)" }].compactMap { $0 }.joined(separator: " ")
        let subtitle: String? = isEpisode
            ? [episode.isEmpty ? nil : episode, item.grandparentTitle == nil ? nil : item.title].compactMap { $0 }.joined(separator: " · ")
            : item.year.map(String.init)
        return VStack(alignment: .leading, spacing: 6) {
            Text(title.isEmpty ? "Now Playing" : title)
                .font(.stage(42, .heavy)).tracking(-1).lineLimit(1)
            if let subtitle, !subtitle.isEmpty {
                Text(subtitle).font(.stage(26, .medium)).foregroundStyle(theme.textSecondary).lineLimit(1)
            }
            if let label = session.stream?.addonName {
                Text(label).font(.stage(21, .medium)).foregroundStyle(theme.textTertiary).lineLimit(1)
            }
        }
        .frame(maxWidth: 1300, alignment: .leading)
        .padding(.leading, StageMetrics.gutter)
        .padding(.top, 64)
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
    }

    // MARK: Bottom

    private var bottomBlock: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let xray = session.xray {
                XRayStripView(xray: xray).padding(.bottom, 26)
            }
            scrubber
            HStack {
                Text(Self.clock(controller.displayTime))
                Spacer()
                Text("-" + Self.clock(max(0, session.effectiveDuration - controller.displayTime)))
                    .foregroundStyle(theme.textSecondary)
            }
            .font(.stage(24, .semibold)).monospacedDigit()
            .padding(.top, 14)
            HStack(spacing: 16) {
                ForEach(controller.controls, id: \.self) { control in
                    controlButton(control)
                }
            }
            .padding(.top, 20)
        }
        .padding(.horizontal, StageMetrics.gutter)
        .padding(.bottom, 60)
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .bottom)
    }

    private var barFocused: Bool { controller.overlayVisible && controller.zone == .bar && controller.panel == .none }

    private var scrubber: some View {
        let total = max(session.effectiveDuration, 1)
        let width = StageMetrics.screen.width - StageMetrics.gutter * 2
        let fraction = min(1, max(0, controller.displayTime / total))
        let buffered = min(1, max(0, (session.currentTime + session.bufferedAhead) / total))
        let height: CGFloat = barFocused ? 16 : 10
        return ZStack(alignment: .leading) {
            Capsule().fill(Color.white.opacity(0.22)).frame(width: width, height: height)
            Capsule().fill(Color.white.opacity(0.3)).frame(width: width * buffered, height: height)
            marks(width: width, total: total, height: height)
            Capsule().fill(theme.accent).frame(width: max(height, width * fraction), height: height)
            Circle().fill(Color.white)
                .frame(width: 30, height: 30)
                .shadow(color: .black.opacity(0.5), radius: 7, x: 0, y: 4)
                .scaleEffect(barFocused ? 1 : 0.6)
                .offset(x: width * fraction - 15)
        }
        .frame(width: width, height: height)
        .overlay(alignment: .bottomLeading) {
            if let scrub = controller.scrubTime {
                // The thumbnail and label follow the target, clamped to the bar's ends.
                VStack(spacing: 12) {
                    StageScrubThumbnailView(preview: controller.preview)
                    scrubLabel(scrub)
                }
                .offset(x: min(max(width * fraction - 180, 0), width - 360), y: -34)
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.94, anchor: .bottom)).combined(with: .offset(y: 14)))
            }
        }
        .animation(StageMotion.focusSpring, value: barFocused)
        .edgeNudge(controller.nudge, active: barFocused)
    }

    /// Skip segments as soft bands, chapters as ticks (the Mac's seek bar marks).
    private func marks(width: CGFloat, total: Double, height: CGFloat) -> some View {
        ZStack(alignment: .leading) {
            ForEach(session.markers) { marker in
                let start = Double(marker.startTimeOffset) / 1000 / total
                let end = Double(marker.endTimeOffset) / 1000 / total
                RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.45))
                    .frame(width: max(3, width * (end - start)), height: height)
                    .offset(x: width * start)
            }
            ForEach(session.chapters.dropFirst()) { chapter in
                Rectangle().fill(Color.white.opacity(0.55))
                    .frame(width: 3, height: height + 10)
                    .offset(x: width * min(1, chapter.time / total))
            }
        }
        .frame(width: width, height: height, alignment: .leading)
    }

    private func scrubLabel(_ time: Double) -> some View {
        let ms = Int(time * 1000)
        let marker = session.markers.first { ms >= $0.startTimeOffset && ms <= $0.endTimeOffset }
        let chapter = session.chapters.last { $0.time <= time }
        let place = [marker.map { $0.segmentType?.displayName ?? $0.type.capitalized }, chapter?.title].compactMap { $0 }.joined(separator: " · ")
        return VStack(spacing: 4) {
            Text(Self.clock(time)).font(.stage(30, .bold)).monospacedDigit()
            if !place.isEmpty { Text(place).font(.stage(20, .medium)).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }
        }
        .frame(width: 360)
        .padding(.vertical, 14)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white, lineWidth: 3))
        .shadow(color: .black.opacity(0.6), radius: 20, x: 0, y: 20)
    }

    private func controlButton(_ control: StagePlayerController.Control) -> some View {
        let focused = controller.overlayVisible && controller.panel == .none && controller.zone == .buttons && controller.control == control
        let title: String = {
            switch control {
            case .speed: return "\(String(format: "%g", session.rate))×"
            default: return control.title
            }
        }()
        return HStack(spacing: 12) {
            Image(systemName: control.systemImage).font(.stage(28, .semibold))
            Text(title).font(.stage(24, .semibold)).lineLimit(1).fixedSize()
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
        .padding(.horizontal, 26)
        .frame(height: 64)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : Color.white.opacity(0.14)))
        .scaleEffect(focused && !reduceMotion ? StageMotion.focusScaleControl : 1)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    // MARK: Skip and Next

    @ViewBuilder private var skipPill: some View {
        let visible = controller.skipVisible && controller.panel == .none
        let focused = visible && ((!controller.overlayVisible) || controller.zone == .skip)
        let marker = session.currentMarker
        let progress: Double = {
            if let count = session.autoSkipCountdown {
                let total = Double(max(1, UserDefaults.standard.autoSkipDelay))
                return min(1, max(0, (total - Double(count) + 1) / total))
            }
            guard let marker else { return 0 }
            let span = Double(marker.endTimeOffset - marker.startTimeOffset)
            return span > 0 ? min(1, max(0, (session.currentTime * 1000 - Double(marker.startTimeOffset)) / span)) : 0
        }()
        HStack(spacing: 14) {
            Text(marker?.skipButtonTitle ?? "Skip").font(.stage(28, .semibold))
            if let count = session.autoSkipCountdown {
                Text("\(count)").font(.stage(24, .bold)).monospacedDigit().opacity(0.7)
            }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
        .padding(.horizontal, 36)
        .frame(height: 76)
        .background {
            ZStack(alignment: .bottomLeading) {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : Color(white: 0.16).opacity(0.72))
                GeometryReader { geo in
                    Rectangle().fill(theme.accent).frame(width: geo.size.width * progress, height: 5)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0 : 0.5), lineWidth: 2))
        .scaleEffect(focused && !reduceMotion ? 1.06 : 1)
        .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 20, x: 0, y: 18)
        .opacity(visible ? 1 : 0)
        .offset(x: visible || reduceMotion ? 0 : 40)
        .padding(.trailing, StageMetrics.gutter)
        .padding(.bottom, controller.overlayVisible ? 250 : 90)
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .bottomTrailing)
        .animation(StageMotion.settle, value: visible)
        .animation(StageMotion.settle, value: controller.overlayVisible)
        .animation(StageMotion.focusSpring, value: focused)
    }

    @ViewBuilder private var nextCard: some View {
        let visible = controller.nextCardVisible
        let next = session.nextEpisode
        HStack(spacing: 22) {
            CachedAsyncImage(url: next?.thumb.flatMap { $0.hasPrefix("http") ? URL(string: $0) : ImageService.shared.plexImageURL(path: $0, width: 500, height: 281) }, contentMode: .fill, showsErrorView: false) {
                Color.white.opacity(0.08)
            }
            .frame(width: 250, height: 141)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("NEXT EPISODE").font(.stage(19, .semibold)).tracking(0.8).foregroundStyle(theme.textTertiary)
                Text(next.map { e in [e.index.map { "E\($0)" }, e.title].compactMap { $0 }.joined(separator: " · ") } ?? "")
                    .font(.stage(28, .bold)).lineLimit(1).frame(width: 480, alignment: .leading)
                    .padding(.bottom, 14)
                HStack(spacing: 12) {
                    nextButton(focused: controller.nextFocus == 0) {
                        CountdownRing(fraction: Double(session.nextCountdown ?? 0) / Double(StagePlayerSession.nextCountdownSeconds))
                            .frame(width: 30, height: 30)
                        Text("Play in \(session.nextCountdown ?? 0)").monospacedDigit()
                    }
                    nextButton(focused: controller.nextFocus == 1) { Text("Watch Credits") }
                }
            }
        }
        .padding(22)
        .frame(width: 800, alignment: .leading)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color(white: 0.11).opacity(0.72)))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
        .shadow(color: .black.opacity(0.6), radius: 30, x: 0, y: 30)
        .opacity(visible ? 1 : 0)
        .scaleEffect(visible || reduceMotion ? 1 : 0.96)
        .offset(y: visible || reduceMotion ? 0 : 50)
        .padding(.trailing, StageMetrics.gutter)
        .padding(.bottom, 90)
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .bottomTrailing)
        .animation(StageMotion.settle, value: visible)
    }

    private func nextButton<Label: View>(focused: Bool, @ViewBuilder label: () -> Label) -> some View {
        HStack(spacing: 10) { label() }
            .font(.stage(22, .semibold))
            .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
            .padding(.horizontal, 22)
            .frame(height: 58)
            .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(focused ? Color.white : Color.white.opacity(0.14)))
            .scaleEffect(focused && !reduceMotion ? StageMotion.focusScaleControl : 1)
            .edgeNudge(controller.nudge, active: focused)
            .animation(StageMotion.focusSpring, value: focused)
    }

    // MARK: Error

    private func errorCard(_ message: String) -> some View {
        VStack(spacing: 22) {
            Image(systemName: "exclamationmark.triangle").font(.stage(60, .light))
            Text("Playback Error").font(.stage(36, .bold))
            Text(message).font(.stage(24, .medium)).foregroundStyle(.white.opacity(0.7))
                .multilineTextAlignment(.center).frame(maxWidth: 820).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 24) {
                ForEach(Array(controller.errorActions.enumerated()), id: \.offset) { index, action in
                    let focused = controller.errorIndex == index
                    StagePillButton(
                        title: action == .retry ? "Try Again" : (action == .sources ? "Choose Another Source" : "Close"),
                        systemImage: action == .retry ? "arrow.clockwise" : (action == .sources ? "square.stack.3d.up" : "xmark"),
                        focused: focused
                    )
                    .edgeNudge(controller.nudge, active: focused)
                }
            }
            .padding(.top, 8)
        }
        .padding(56)
        .background(Color(hex: 0x141414).opacity(0.9), in: RoundedRectangle(cornerRadius: 32, style: .continuous))
    }

    // MARK: Side panel

    @ViewBuilder private var panelView: some View {
        if controller.panel == .aspect {
            // No scrim and a small card, so the change to the picture stays visible (as on the Mac).
            aspectPanel
                .frame(width: 560)
                .background(.ultraThinMaterial)
                .background(Color(hex: 0x141414).opacity(0.75))
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1.5))
                .shadow(color: .black.opacity(0.5), radius: 40, x: 0, y: 16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                .padding(.trailing, StageMetrics.gutter)
                .padding(.bottom, 170)
                .transition(.opacity.combined(with: .offset(y: 30)))
        } else if controller.panel != .none {
            HStack(spacing: 0) {
                Spacer(minLength: 0)
                VStack(alignment: .leading, spacing: 0) { panelContent }
                    .padding(.horizontal, 36)
                    .padding(.top, 70)
                    .frame(width: 760, height: StageMetrics.screen.height, alignment: .topLeading)
                    .background(.ultraThinMaterial)
                    .background(Color(hex: 0x141414).opacity(0.82))
                    .overlay(alignment: .leading) { Rectangle().fill(Color.white.opacity(0.1)).frame(width: 1) }
            }
            .transition(reduceMotion ? .opacity : .move(edge: .trailing))
        }
    }

    @ViewBuilder private var panelContent: some View {
        switch controller.panel {
        case .tracks: tracksPanel
        case .appearance: appearancePanel
        case .speed:
            listPanel("Playback Speed", count: StagePlayerController.speeds.count) { index in
                let speed = StagePlayerController.speeds[index]
                return (String(format: "%gx", speed), speed == 1 ? "Normal" : nil, abs(speed - session.rate) < 0.01)
            }
        case .quality:
            listPanel("Quality", count: session.availableQualities.count) { index in
                let quality = session.availableQualities[index]
                let detail = quality == session.selectedQuality ? session.playbackModeLabel : nil
                return (quality.rawValue, detail ?? (quality == .original ? "Direct Play" : "Transcoded"), quality == session.selectedQuality)
            }
        case .dolbyVision:
            let options = session.dolbyVisionOptions
            listPanel("Dolby Vision · This File", count: options.count) { index in
                let option = options[index]
                return (option.title, option.detail, option.choice == session.dolbyVisionChoice)
            }
        case .sources:
            let sources = session.stream?.availableStreams ?? []
            listPanel("Sources", count: sources.count) { index in
                let source = sources[index]
                let title = (source.title ?? source.name ?? "Source").replacingOccurrences(of: "\n", with: " · ")
                return (title, source.addonName, source.url == session.stream?.uri)
            }
        case .chapters:
            listPanel("Chapters", count: session.chapters.count) { index in
                let chapter = session.chapters[index]
                let current = session.chapters.lastIndex { $0.time <= session.currentTime } == index
                return (chapter.title.flatMap { $0.isEmpty ? nil : $0 } ?? "Chapter \(index + 1)", Self.clock(chapter.time), current)
            }
        case .episodes: episodesPanel
        case .options: optionsPanel
        case .syncLine: syncLinePanel
        case .aspect: EmptyView()
        case .xray: if let xray = session.xray { xrayPanel(xray) }
        case .none: EmptyView()
        }
    }

    private func panelHeader(_ title: String) -> some View {
        Text(title).font(.stage(22, .semibold)).tracking(1).textCase(.uppercase)
            .foregroundStyle(theme.textTertiary).padding(.leading, 20).padding(.bottom, 18)
    }

    private var tracksPanel: some View {
        HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 6) {
                panelHeader("Audio")
                if controller.audioRows.isEmpty {
                    Text(session.phase == .loading ? "Loading…" : "No audio tracks").font(.stage(22, .medium)).foregroundStyle(.white.opacity(0.5))
                }
                scrollingRows(count: controller.audioRows.count, focusedIndex: controller.column == 0 ? controller.rowIndex[0] : nil, visible: 11) { index in
                    let track = controller.audioRows[index]
                    return optionRow(track.title, detail: track.detail, selected: track.isSelected,
                                     focused: controller.column == 0 && controller.rowIndex[0] == index)
                }
            }
            .frame(width: 326, alignment: .leading)
            VStack(alignment: .leading, spacing: 6) {
                panelHeader("Subtitles")
                let rows = controller.subtitleRows
                scrollingRows(count: rows.count, focusedIndex: controller.column == 1 ? controller.rowIndex[1] : nil, visible: 11) { index in
                    subtitleRow(rows[index], index: index, rows: rows)
                }
            }
            .frame(width: 326, alignment: .leading)
        }
    }

    @ViewBuilder private func subtitleRow(_ row: StagePlayerController.SubtitleRow, index: Int, rows: [StagePlayerController.SubtitleRow]) -> some View {
        let focused = controller.column == 1 && controller.rowIndex[1] == index
        switch row {
        case .off:
            optionRow("Off", detail: nil, selected: session.subtitlesOff, focused: focused)
        case .track(let track):
            optionRow(track.title, detail: track.detail, selected: track.isSelected && session.selectedExternalId == nil, focused: focused)
        case .external(let subtitle):
            let firstExternal = rows.firstIndex { if case .external = $0 { return true }; return false } == index
            VStack(alignment: .leading, spacing: 6) {
                if firstExternal {
                    Text("External").font(.stage(19, .semibold)).foregroundStyle(theme.textTertiary).padding(.leading, 20).padding(.top, 10)
                }
                optionRow("\(LanguageMatcher.displayName(for: subtitle.lang))", detail: subtitle.addonName ?? "Stremio",
                          selected: session.selectedExternalId == subtitle.id, focused: focused,
                          loading: session.loadingExternalId == subtitle.id)
            }
        case .syncLine:
            optionRow("Sync by Line…", detail: nil, selected: false, focused: focused, chevron: true)
                .padding(.top, 10)
        case .adjust:
            optionRow("Sync & Appearance…", detail: session.subtitleDelay == 0 ? nil : String(format: "%+.0f ms", session.subtitleDelay * 1000),
                      selected: false, focused: focused, chevron: true)
                .padding(.top, 10)
        }
    }

    private var appearancePanel: some View {
        let rows = controller.adjustRows
        let a = session.appearance
        return VStack(alignment: .leading, spacing: 6) {
            panelHeader("Sync & Appearance")
            scrollingRows(count: rows.count, focusedIndex: controller.listIndex, visible: 11) { index in
                let row = rows[index]
                let focused = controller.listIndex == index
                switch row {
                case .subtitleSync: return adjustRow("Subtitle Sync", String(format: "%+.0f ms", session.subtitleDelay * 1000), focused: focused)
                case .audioSync: return adjustRow("Audio Sync", String(format: "%+.0f ms", session.audioDelay * 1000), focused: focused)
                case .font: return adjustRow("Font", a.fontName.isEmpty ? "Default" : a.fontName, focused: focused)
                case .bold: return adjustRow("Bold", a.bold ? "On" : "Off", focused: focused)
                case .sdh: return adjustRow("Hide hearing-impaired text", session.filterSDH ? "On" : "Off", focused: focused)
                case .size: return adjustRow("Size", "\(a.fontSize)", focused: focused)
                case .position: return adjustRow("Position", "\(a.position)", focused: focused)
                case .textColor: return adjustRow("Text", Self.colorName(a.textColor, StagePlayerController.textColors), focused: focused)
                case .borderColor: return adjustRow("Border", Self.colorName(a.borderColor, StagePlayerController.boxColors), focused: focused)
                case .thickness: return adjustRow("Thickness", String(format: "%.1f", a.borderSize), focused: focused)
                case .background: return adjustRow("Background", Self.colorName(a.backgroundColor, StagePlayerController.boxColors), focused: focused)
                case .opacity: return adjustRow("Opacity", "\(Int((a.backgroundOpacity * 100).rounded()))%", focused: focused)
                }
            }
            Text(session.capabilities.subtitleStyling
                 ? "Left and Right change the value. Applies to plain text subtitles. Styled ASS and image subtitles (PGS, VobSub) keep their own look."
                 : "Left and Right change the value.")
                .font(.stage(19, .medium)).foregroundStyle(theme.textTertiary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 12)
        }
    }

    private var episodesPanel: some View {
        let hasSeasonRow = session.episodeSeasons.count > 1
        let episodes = session.seasonEpisodes
        return VStack(alignment: .leading, spacing: 6) {
            panelHeader("Episodes")
            if hasSeasonRow {
                adjustRow("Season \(session.episodeSeason.map(String.init) ?? "")", "‹  ›", focused: controller.listIndex == 0)
                    .padding(.bottom, 8)
            }
            if session.isLoadingEpisodes { ProgressView().tint(.white).padding(20) }
            let offset = hasSeasonRow ? 1 : 0
            scrollingRows(count: episodes.count, focusedIndex: controller.listIndex >= offset ? controller.listIndex - offset : nil, visible: 7, rowHeight: 128) { index in
                episodeRow(episodes[index], focused: controller.listIndex == index + offset)
            }
        }
    }

    private func episodeRow(_ episode: EpisodeMetadata, focused: Bool) -> some View {
        let playing = episode.index == session.item.index && episode.parentIndex == session.item.parentIndex
        return HStack(spacing: 18) {
            CachedAsyncImage(url: episode.thumb.flatMap { $0.hasPrefix("http") ? URL(string: $0) : ImageService.shared.plexImageURL(path: $0, width: 320, height: 180) }, contentMode: .fill, showsErrorView: false) {
                Color.white.opacity(0.08)
            }
            .frame(width: 176, height: 99)
            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text("\(episode.index.map { "\($0). " } ?? "")\(episode.title)").font(.stage(23, .semibold)).lineLimit(1)
                Text(playing ? "Playing" : (episode.duration.map { "\($0 / 60000) min" } ?? ""))
                    .font(.stage(19, .medium)).foregroundStyle(focused ? Color.black.opacity(0.55) : .white.opacity(0.55))
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : (playing ? Color.white.opacity(0.1) : .clear)))
        .scaleEffect(focused && !reduceMotion ? 1.02 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    private func listPanel(_ title: String, count: Int, row: @escaping (Int) -> (String, String?, Bool)) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            panelHeader(title)
            if count == 0 { Text("Nothing here").font(.stage(22, .medium)).foregroundStyle(.white.opacity(0.5)) }
            scrollingRows(count: count, focusedIndex: controller.listIndex, visible: 11) { index in
                let (text, detail, selected) = row(index)
                return optionRow(text, detail: detail, selected: selected, focused: controller.listIndex == index)
            }
        }
    }

    /// Rows that scroll so the focused one stays in view.
    private func scrollingRows<Row: View>(count: Int, focusedIndex: Int?, visible: Int, rowHeight: CGFloat = 78, @ViewBuilder row: @escaping (Int) -> Row) -> some View {
        let first = max(0, min((focusedIndex ?? 0) - visible / 2, count - visible))
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(0..<count, id: \.self) { index in row(index) }
        }
        .offset(y: -CGFloat(first) * rowHeight)
        .animation(StageMotion.rowTravel, value: first)
        .frame(maxHeight: CGFloat(visible) * rowHeight, alignment: .top)
        // Room on every side for the focused row's growth and nudge; rows
        // scrolled past the top or bottom fade out in that room.
        .stageClip(x: 24, y: 14, fade: [first > 0 ? .top : [], first + visible < count ? .bottom : []])
    }

    private func optionRow(_ title: String, detail: String?, selected: Bool, focused: Bool, loading: Bool = false, chevron: Bool = false) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.stage(25, selected || focused ? .semibold : .medium)).lineLimit(1)
                if let detail, !detail.isEmpty {
                    Text(detail).font(.stage(18, .medium)).lineLimit(1)
                        .foregroundStyle(focused ? Color.black.opacity(0.55) : .white.opacity(0.5))
                }
            }
            Spacer(minLength: 4)
            if loading {
                ProgressView().tint(focused ? .black : .white).scaleEffect(0.8)
            } else if chevron {
                Image(systemName: "chevron.right").font(.stage(20, .semibold))
            } else if selected {
                Image(systemName: "checkmark").font(.stage(22, .bold)).foregroundStyle(focused ? theme.accent : theme.accentBright)
            }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (selected ? .white : theme.textSecondary))
        .padding(.horizontal, 20)
        .frame(minHeight: 66)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : Color.clear))
        .scaleEffect(focused && !reduceMotion ? 1.03 : 1)
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    private func adjustRow(_ title: String, _ value: String, focused: Bool) -> some View {
        HStack(spacing: 12) {
            Text(title).font(.stage(24, .medium)).lineLimit(1)
            Spacer(minLength: 8)
            if focused { Image(systemName: "chevron.left").font(.stage(18, .bold)).opacity(0.5) }
            Text(value).font(.stage(24, .semibold)).monospacedDigit().lineLimit(1)
            if focused { Image(systemName: "chevron.right").font(.stage(18, .bold)).opacity(0.5) }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
        .padding(.horizontal, 20)
        .frame(height: 66)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : Color.white.opacity(0.06)))
        .edgeNudge(controller.nudge, active: focused)
        .animation(StageMotion.focusSpring, value: focused)
    }

    // MARK: Options, Aspect, Sync by Line, Stats

    /// The Mac's gear menu: Quality, Sources, Chapters, Aspect Ratio and Playback Stats,
    /// under what is playing now (not focusable; StagePlayerInfo.swift).
    private var optionsPanel: some View {
        let rows = controller.optionRows
        return VStack(alignment: .leading, spacing: 6) {
            if let info = session.nowPlaying, !info.lines.isEmpty {
                panelHeader("Now Playing")
                StageNowPlayingBlock(info: info)
                    .padding(.bottom, 26)
            }
            panelHeader("Options")
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                let focused = controller.listIndex == index
                switch row {
                case .quality:
                    optionRow("Quality: \(session.selectedQuality.rawValue)", detail: session.playbackModeLabel ?? (session.selectedQuality == .original ? "Direct Play" : "Transcoded"),
                              selected: false, focused: focused, chevron: true)
                case .dolbyVision:
                    let current = session.dolbyVisionOptions.first { $0.choice == session.dolbyVisionChoice }
                    optionRow("Dolby Vision: \(current?.title ?? "Automatic")", detail: session.dolbyVisionChoice == .automatic ? current?.detail : "For this file only",
                              selected: false, focused: focused, chevron: true)
                case .sources:
                    optionRow("Sources…", detail: session.stream?.addonName, selected: false, focused: focused, chevron: true)
                case .chapters:
                    optionRow("Chapters…", detail: "\(session.chapters.count) chapters", selected: false, focused: focused, chevron: true)
                case .aspect:
                    optionRow("Aspect Ratio: \(session.aspect.displayName)…", detail: nil, selected: false, focused: focused, chevron: true)
                case .stats:
                    optionRow("Playback Stats", detail: nil, selected: session.showStats, focused: focused)
                }
            }
        }
    }

    private var aspectPanel: some View {
        let modes = PlayerAspectMode.allCases
        let zoomFocused = controller.listIndex == modes.count
        return VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(modes.enumerated()), id: \.offset) { index, mode in
                let focused = controller.listIndex == index
                HStack(spacing: 18) {
                    Image(systemName: mode.systemImage).font(.stage(24, .semibold)).frame(width: 36)
                        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (session.aspect == mode ? theme.accent : .white.opacity(0.7)))
                    Text(mode.displayName).font(.stage(25, session.aspect == mode || focused ? .semibold : .medium))
                    Spacer()
                    if session.aspect == mode {
                        Image(systemName: "checkmark").font(.stage(22, .bold)).foregroundStyle(focused ? theme.accent : theme.accentBright)
                    }
                }
                .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
                .padding(.horizontal, 20)
                .frame(height: 66)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : Color.clear))
                .edgeNudge(controller.nudge, active: focused)
                .animation(StageMotion.focusSpring, value: focused)
            }
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1).padding(.vertical, 6)
            adjustRow("Zoom", session.aspect == .zoom ? String(format: "%g×", session.zoomFactor) : "–", focused: zoomFocused)
        }
        .padding(20)
    }

    private var syncLinePanel: some View {
        let explanation: String = {
            switch session.cueSource {
            case .none: return "Turn on a subtitle track first, then match a line to the moment it is spoken."
            case .fullFile: return "Listen for a line, then select it the moment it is spoken. The subtitles shift so that line appears right now."
            case .observedOnly: return "Select a line the moment it is spoken. This track is embedded in the video, so only lines already shown can be listed, and upcoming ones are unknown. If subtitles run late, use the offset instead (Sync & Appearance)."
            }
        }()
        let lines = controller.syncLines
        let active = session.activeSubtitleCue?.id
        let position = session.subtitleTimelinePosition
        return VStack(alignment: .leading, spacing: 6) {
            panelHeader("Sync by Line")
            Text(explanation).font(.stage(20, .medium)).foregroundStyle(theme.textSecondary)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 20).padding(.bottom, 10)
            adjustRow("Offset", String(format: "%+.3f s", session.subtitleDelay), focused: controller.listIndex == 0)
            if lines.isEmpty {
                Text(session.cueSource == .observedOnly
                     ? "No lines shown yet. Keep playing until a few subtitles have appeared."
                     : "No subtitle lines to show.")
                    .font(.stage(20, .medium)).foregroundStyle(theme.textTertiary).padding(20)
            }
            scrollingRows(count: lines.count, focusedIndex: controller.listIndex > 0 ? controller.listIndex - 1 : nil, visible: 8, rowHeight: 86) { index in
                let cue = lines[index]
                let focused = controller.listIndex == index + 1
                let isActive = cue.id == active
                let seconds = Int((cue.start - position).rounded())
                HStack(alignment: .top, spacing: 16) {
                    Text(isActive || seconds == 0 ? "now" : String(format: "%+d s", seconds))
                        .font(.stage(19, .semibold)).monospacedDigit()
                        .foregroundStyle(focused ? Color.black.opacity(0.6) : (isActive ? theme.accent : theme.textTertiary))
                        .frame(width: 70, alignment: .trailing)
                    Text(cue.text).font(.stage(22, .medium)).lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if cue.id == controller.syncedCueId {
                        Image(systemName: "checkmark").font(.stage(20, .bold)).foregroundStyle(theme.success)
                    }
                }
                .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white.opacity(isActive ? 1 : 0.75))
                .padding(.horizontal, 16).padding(.vertical, 10)
                .frame(minHeight: 80, alignment: .center)
                .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : (isActive ? Color.white.opacity(0.08) : .clear)))
                .edgeNudge(controller.nudge, active: focused)
            }
        }
    }

    /// The Mac's PerformanceOverlayView at TV scale, under the title.
    private func statsOverlay(_ stats: PerformanceStats) -> some View {
        func section(_ icon: String, _ title: String) -> some View {
            HStack(spacing: 8) {
                Image(systemName: icon).font(.stage(16, .semibold)).foregroundStyle(.white.opacity(0.7))
                Text(title).font(.stage(19, .semibold))
            }.padding(.top, 6)
        }
        func row(_ label: String, _ value: String) -> some View {
            HStack(spacing: 10) {
                Text("\(label):").font(.stage(17, .medium)).foregroundStyle(.white.opacity(0.6))
                Text(value).font(.system(size: 17, weight: .medium, design: .monospaced)).lineLimit(1)
            }
        }
        return HStack(alignment: .top, spacing: 36) {
            VStack(alignment: .leading, spacing: 6) {
                section("video", "Video")
                row("Codec", stats.videoCodec ?? "N/A")
                row("Resolution", stats.formattedResolution)
                row("FPS", stats.formattedFps)
                row("Bitrate", stats.formattedVideoBitrate)
                row("Decoder", stats.decoderType)
                if let range = nowPlayingValue("Picture") { row("Range", range) }
                section("paintpalette", "Color")
                row("Pixel Fmt", stats.pixelFormat ?? "N/A")
                if let hw = stats.hwPixelFormat, hw != stats.pixelFormat { row("HW Fmt", hw) }
                row("Matrix", stats.colorMatrix ?? "N/A")
                row("Primaries", stats.videoParamsPrimaries ?? "N/A")
                row("Transfer", stats.videoParamsGamma ?? "N/A")
                if stats.hasHdrMetadata {
                    section("sun.max", "HDR")
                    if stats.maxLuma != nil { row("Max Luma", stats.formattedMaxLuma) }
                    if stats.minLuma != nil { row("Min Luma", stats.formattedMinLuma) }
                    if stats.maxCll != nil { row("MaxCLL", stats.formattedMaxCll) }
                    if stats.maxFall != nil { row("MaxFALL", stats.formattedMaxFall) }
                }
            }
            VStack(alignment: .leading, spacing: 6) {
                section("speaker.wave.2", "Audio")
                row("Codec", stats.audioCodec ?? "N/A")
                row("Sample Rate", stats.formattedSampleRate)
                row("Channels", stats.formattedAudioChannels)
                row("Bitrate", stats.formattedAudioBitrate)
                if let output = nowPlayingValue("Output") { row("Output", output) }
                section("speedometer", "Performance")
                row("Render FPS", stats.formattedEstimatedFps)
                row("Display FPS", stats.formattedDisplayFps)
                row("A/V Sync", stats.formattedAvsync)
                row("Dropped", stats.formattedDroppedFrames)
                section("externaldrive", "Buffer")
                row("Duration", stats.formattedCacheDuration)
                row("Cache Used", stats.formattedCacheUsed)
                row("Speed", stats.formattedCacheSpeed)
                section("app", "App")
                row("Engine", session.engineLabel)
                if let source = nowPlayingValue("Source") { row("Source", source) }
                row("Memory", stats.formattedAppMemory)
            }
        }
        .foregroundStyle(.white)
        .padding(20)
        .background(Color.black.opacity(0.8), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .padding(.leading, StageMetrics.gutter)
        .padding(.top, ui ? 200 : 64)
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
        .animation(StageMotion.settle, value: ui)
        .allowsHitTesting(false)
    }

    private func nowPlayingValue(_ label: String) -> String? {
        session.nowPlaying?.lines.first { $0.label == label }?.value
    }

    // MARK: X-Ray

    private func xrayPanel(_ xray: XRayController) -> some View {
        let rows = controller.xrayRows
        let tabs = ["In this scene", "All cast", "Scenes"]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                panelHeader("X-Ray")
                Spacer()
                Text("On this Apple TV").font(.stage(18, .medium)).foregroundStyle(theme.textTertiary).padding(.bottom, 18)
            }
            HStack(spacing: 6) {
                ForEach(Array(tabs.enumerated()), id: \.offset) { index, title in
                    let selected = controller.xrayTab.rawValue == index
                    Text(title).font(.stage(22, selected ? .semibold : .regular))
                        .foregroundStyle(selected ? .white : .white.opacity(0.5))
                        .frame(maxWidth: .infinity).frame(height: 54)
                        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(selected ? Color.white.opacity(0.12) : .clear))
                }
            }
            .padding(.bottom, 12)
            if rows.isEmpty {
                Text(xrayEmptyText(xray)).font(.stage(21, .medium)).foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true).padding(20)
            }
            scrollingRows(count: rows.count, focusedIndex: controller.listIndex, visible: 8, rowHeight: 98) { index in
                xrayRow(rows[index], xray: xray, focused: controller.listIndex == index)
            }
        }
    }

    private func xrayEmptyText(_ xray: XRayController) -> String {
        if case .unavailable(let reason) = xray.state { return reason }
        switch controller.xrayTab {
        case .scene:
            if xray.currentScene != nil { return "No one recognised in this scene." }
            if xray.isPlayheadCovered { return "No one recognised here." }
            return xray.state == .preparing ? "X-Ray is getting ready…" : "Analysing this part of the film…"
        case .cast: return "X-Ray is getting ready…"
        case .scenes: return "Scenes appear here as X-Ray works through the film."
        }
    }

    @ViewBuilder private func xrayRow(_ row: StagePlayerController.XRayRow, xray: XRayController, focused: Bool) -> some View {
        switch row {
        case .person(let member, let seconds):
            let next = xray.nextScene(with: member.id, after: session.currentTime)
            HStack(spacing: 16) {
                XRayFace(member: member, size: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(member.name).font(.stage(23, .semibold)).lineLimit(1)
                    if let character = member.character {
                        Text(character).font(.stage(18, .medium)).lineLimit(1).opacity(0.6)
                    }
                    if let seconds {
                        Text(seconds < 60 ? "\(Int(seconds)) s on screen" : "\(Int(seconds / 60)) min on screen").font(.stage(17, .medium)).opacity(0.5)
                    }
                }
                Spacer(minLength: 4)
                if next != nil { Text("Next scene ▸").font(.stage(18, .semibold)).opacity(0.7) }
            }
            .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
            .padding(.horizontal, 16).frame(height: 90)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : .clear))
            // All cast: people not seen yet are dimmed, as on the Mac.
            .opacity(controller.xrayTab == .cast && seconds == nil && !focused ? 0.6 : 1)
            .edgeNudge(controller.nudge, active: focused)
        case .scene(let scene, let number):
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Scene \(number)").font(.stage(23, .semibold))
                    Text("\(Self.clock(scene.start))–\(Self.clock(scene.end))").font(.stage(18, .medium)).monospacedDigit().opacity(0.6)
                }
                Spacer(minLength: 4)
                HStack(spacing: -12) {
                    ForEach(xray.people(in: scene).prefix(5)) { XRayFace(member: $0, size: 44) }
                }
            }
            .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : .white)
            .padding(.horizontal, 16).frame(height: 90)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(focused ? Color.white : (scene == xray.currentScene ? Color.white.opacity(0.08) : .clear)))
            .edgeNudge(controller.nudge, active: focused)
        }
    }

    // MARK: Helpers

    static func clock(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds.rounded(.down) : 0))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func colorName(_ hex: String, _ options: [(String, String)]) -> String {
        options.first { $0.1.caseInsensitiveCompare(hex) == .orderedSame }?.0 ?? hex
    }
}

/// The scrub thumbnail (mockup `#prev`, the Mac's ThumbnailPreviewView at TV
/// scale): the picture, a spinner over it while the next one is made, a
/// placeholder before the first. Nothing when no source can give pictures.
private struct StageScrubThumbnailView: View {
    @ObservedObject var preview: StageScrubPreview

    var body: some View {
        if preview.available {
            let size = StageScrubPreview.size
            ZStack {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.black.opacity(0.6))
                if let image = preview.image {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fill)
                        .frame(width: size.width, height: size.height)
                } else if !preview.loading {
                    Image(systemName: "photo").font(.system(size: 44, weight: .regular)).foregroundStyle(.white.opacity(0.3))
                }
                if preview.loading {
                    ProgressView().tint(.white)
                        .padding(preview.image == nil ? 0 : 10)
                        .background(preview.image == nil ? Color.clear : Color.black.opacity(0.45), in: Circle())
                }
            }
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white, lineWidth: 3))
            .shadow(color: .black.opacity(0.6), radius: 20, x: 0, y: 20)
            .accessibilityHidden(true)
        }
    }
}

/// The ring on "Play in N".
private struct CountdownRing: View {
    let fraction: Double

    var body: some View {
        ZStack {
            Circle().stroke(Color.gray.opacity(0.4), lineWidth: 3.5)
            Circle().trim(from: 0, to: max(0, min(1, fraction)))
                .stroke(style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 1), value: fraction)
        }
    }
}


/// "In this scene" above the scrubber while the controls show (the Mac's XRayStrip).
private struct XRayStripView: View {
    @ObservedObject var xray: XRayController
    private static let maxChips = 3

    var body: some View {
        let content = stripContent
        if !content.people.isEmpty || content.status != nil {
            VStack(alignment: .leading, spacing: 10) {
                Text(content.label).font(.stage(18, .semibold)).textCase(.uppercase).tracking(0.8).foregroundStyle(.white.opacity(0.6))
                HStack(spacing: 14) {
                    ForEach(content.people.prefix(Self.maxChips)) { member in
                        HStack(spacing: 10) {
                            XRayFace(member: member, size: 44)
                            Text(member.name).font(.stage(21, .semibold)).lineLimit(1)
                        }
                        .padding(.leading, 4).padding(.trailing, 16).frame(height: 54)
                        .background(Capsule().fill(Color.black.opacity(0.45)))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
                    }
                    if content.people.count > Self.maxChips {
                        Text("+\(content.people.count - Self.maxChips)").font(.stage(21, .semibold))
                            .frame(minWidth: 54, minHeight: 54).background(Capsule().fill(Color.black.opacity(0.45)))
                    }
                    if let status = content.status {
                        HStack(spacing: 10) {
                            ProgressView().tint(.white).scaleEffect(0.7)
                            Text(status).font(.stage(19, .medium)).foregroundStyle(.white.opacity(0.7))
                        }
                    }
                }
            }
            .foregroundStyle(.white)
            .transition(.opacity)
        }
    }

    private var stripContent: (label: String, people: [XRayCastMember], status: String?) {
        switch xray.state {
        case .unavailable: return ("", [], nil)
        case .preparing: return ("Cast", Array(xray.cast.prefix(Self.maxChips)), "X-Ray getting ready…")
        case .working:
            if !xray.isPlayheadCovered { return ("Cast", Array(xray.cast.prefix(Self.maxChips)), "Analysing this part…") }
            return ("In this scene", xray.scenePeople, nil)
        }
    }
}

/// A cast member's TMDB photo in a circle (initials while it loads).
private struct XRayFace: View {
    let member: XRayCastMember
    let size: CGFloat

    var body: some View {
        CachedAsyncImage(url: TMDBImageURL.url(member.profilePath, size: .w185), contentMode: .fill, showsErrorView: false) {
            ZStack {
                Color.white.opacity(0.15)
                Text(member.name.split(separator: " ").compactMap(\.first).prefix(2).map(String.init).joined())
                    .font(.system(size: size * 0.36, weight: .semibold)).foregroundStyle(.white)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .overlay(Circle().strokeBorder(Color.white.opacity(0.2), lineWidth: 1))
    }
}
