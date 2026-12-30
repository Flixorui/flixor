//
//  StagePlayerController.swift
//  FlixorTV
//
//  The player overlay's focus and remote, on the Stage model: the root
//  surface forwards every press here while the player is on top.
//
//  Remote (Apple TV conventions, the Mac's shortcuts where they map):
//  Select / Play-Pause toggle playback (Select on the skip pill skips);
//  Left / Right scrub by "Small Seek", repeated or held presses switch to
//  "Large Seek" (the Mac's Shift+arrow) and the jump lands when you stop or
//  press Select; Down shows the controls and moves to the buttons; Menu closes
//  a panel, then hides the controls, then leaves the player.
//
//  Focus places (stage.surface value, prefix `player.`):
//    player.loading, player.hidden, player.skip, player.bar, player.bar.scrub,
//    player.button.<episodes|next|tracks|speed|quality|sources|chapters|pip>,
//    player.next.<play|credits>, player.error.<N>,
//    player.audio.<N>, player.subs.<N>, player.appearance.<N>,
//    player.speed.<N>, player.quality.<N>, player.dolbyvision.<N>, player.sources.<N>,
//    player.chapters.<N>, player.episodes.<N>
//  followed by `state=… t=… dur=… aid=… sid=…` (what the engine has selected),
//  while scrubbing `thumb=plex|engine|none|loading thumbt=<seconds>` (the scrub
//  thumbnail and the position of its picture, StagePlayerThumbnails.swift),
//  `engine=…`, `fallback=mpv` once AetherEngine handed the title to MPV, and
//  `info=<lines>` (the Now Playing block) while Options is open.
//  DEBUG: `-stageAetherFailLoad` (AetherEngine fails before the first frame) and
//  `-stageAetherFailAt <seconds>` (it fails mid-playback) exercise the fallback.
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StagePlayerController: ObservableObject, StageScreen, StageDescribing {
    enum Control: String, CaseIterable {
        /// `options` is the Mac's gear: Quality, Sources, Chapters, Aspect Ratio and Stats.
        case episodes, next, xray, tracks, speed, options
        /// Picture in Picture (StagePlayerPiP.swift), only where the engine can.
        case pip

        var title: String {
            switch self {
            case .episodes: return "Episodes"
            case .next: return "Next Episode"
            case .xray: return "X-Ray"
            case .tracks: return "Audio & Subtitles"
            case .speed: return "Speed"
            case .options: return "Options"
            case .pip: return "Picture in Picture"
            }
        }

        var systemImage: String {
            switch self {
            case .episodes: return "rectangle.stack"
            case .next: return "forward.end.fill"
            case .xray: return "person.crop.rectangle.stack"
            case .tracks: return "captions.bubble"
            case .speed: return "speedometer"
            case .options: return "gearshape"
            case .pip: return "pip.enter"
            }
        }
    }

    enum Panel: Equatable { case none, tracks, appearance, syncLine, speed, options, quality, dolbyVision, sources, chapters, aspect, episodes, xray }

    /// X-Ray panel tabs (the Mac's In this scene / All cast / Scenes).
    enum XRayTab: Int, CaseIterable { case scene, cast, scenes }
    @Published private(set) var xrayTab: XRayTab = .scene

    /// One row of the Options panel (the Mac's settings menu, in its order).
    enum OptionRow: Equatable { case quality, dolbyVision, sources, chapters, aspect, stats }
    enum Zone: Equatable { case skip, bar, buttons }
    enum ErrorAction: Equatable { case retry, sources, close }

    /// One row of "Sync & Appearance".
    enum Adjust: String, CaseIterable {
        case subtitleSync, audioSync, font, bold, sdh, size, position, textColor, borderColor, thickness, background, opacity
    }

    static let speeds: [Float] = [0.25, 0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0]
    static let fonts = ["Helvetica Neue", "Arial", "Avenir Next", "Futura", "Gill Sans", "Verdana", "Trebuchet MS", "Georgia", "Times New Roman", "Menlo"]
    static let textColors: [(String, String)] = [("White", "#FFFFFF"), ("Yellow", "#FFD60A"), ("Cyan", "#64D2FF"), ("Green", "#30D158"), ("Black", "#000000")]
    static let boxColors: [(String, String)] = [("Black", "#000000"), ("Grey", "#3A3A3C"), ("White", "#FFFFFF")]

    let session: StagePlayerSession
    /// The picture above the scrubber while scrubbing.
    let preview = StageScrubPreview()
    weak var navigator: StageNavigator?
    /// Takes the player off the screen stack (set by whoever pushed it).
    var onLeave: (() -> Void)?

    @Published private(set) var overlayVisible = true {
        didSet { session.liftSubtitles(overlayVisible) }
    }
    @Published private(set) var zone: Zone = .bar
    @Published private(set) var control: Control = .tracks
    @Published private(set) var panel: Panel = .none
    /// Audio & Subtitles: 0 = audio column, 1 = subtitles column.
    @Published private(set) var column = 1
    @Published private(set) var rowIndex: [Int] = [0, 0]
    @Published private(set) var listIndex = 0
    @Published private(set) var scrubTime: Double?
    @Published private(set) var nextFocus = 0
    @Published private(set) var errorIndex = 0
    @Published private(set) var centerPop: (icon: String, token: Int)?
    @Published private(set) var nudge: EdgeNudge?

    private var hideTask: Task<Void, Never>?
    private var commitTask: Task<Void, Never>?
    private var repeatCount = 0
    private var lastSeekPress = Date.distantPast
    private var nudgeToken = 0
    private var popToken = 0
    private var cancellables: Set<AnyCancellable> = []
    private var left = false
    private var lastPhase: StagePlayerSession.Phase = .loading
    private var countdownShown = false
    private var lastMarkerId: String?

    init(item: MediaItem) {
        session = StagePlayerSession(item: item)
        session.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.sessionChanged() }
            .store(in: &cancellables)
        // The focus readout (stage.surface) follows the session, at most once a second.
        session.objectWillChange
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // X-Ray publishes on its own object.
        session.$xray
            .map { $0?.objectWillChange.eraseToAnyPublisher() ?? Empty().eraseToAnyPublisher() }
            .switchToLatest()
            .throttle(for: .seconds(1), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        // The readout follows the scrub thumbnail too.
        preview.objectWillChange
            .throttle(for: .milliseconds(300), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        session.onClose = { [weak self] in self?.leave() }
        session.onToast = { [weak self] in self?.navigator?.showToast($0) }
        session.onOpenSources = { [weak self] destination in
            guard let self else { return }
            let navigator = self.navigator
            self.leave()
            // Choose a Source replaces the one the player was opened from.
            if navigator?.stack.last?.screen is StageSourcesController { navigator?.pop() }
            navigator?.openSources(destination)
        }
    }

    // MARK: Derived state

    var controls: [Control] {
        var list: [Control] = []
        if session.isEpisode, !session.seasonEpisodes.isEmpty { list.append(.episodes) }
        if session.isEpisode, session.nextEpisode != nil { list.append(.next) }
        if session.xray != nil { list.append(.xray) }
        list += [.tracks, .speed, .options]
        if session.pipAvailable { list.append(.pip) }
        return list
    }

    var optionRows: [OptionRow] {
        var rows: [OptionRow] = []
        if session.capabilities.quality, !session.isStream, !session.availableQualities.isEmpty { rows.append(.quality) }
        if !session.dolbyVisionOptions.isEmpty { rows.append(.dolbyVision) }
        if session.isStream { rows.append(.sources) }
        if session.capabilities.chapters, !session.chapters.isEmpty { rows.append(.chapters) }
        if session.capabilities.aspect { rows.append(.aspect) }
        rows.append(.stats)
        return rows
    }

    /// X-Ray rows for the open tab: people (with a scene to jump to) or scenes.
    enum XRayRow { case person(XRayCastMember, seconds: Double?), scene(XRayScene, number: Int) }

    var xrayRows: [XRayRow] {
        guard let xray = session.xray else { return [] }
        switch xrayTab {
        case .scene: return xray.scenePeople.map { .person($0, seconds: nil) }
        case .cast:
            let seen = xray.seenCast
            let ids = Set(seen.map(\.member.id))
            return seen.map { .person($0.member, seconds: $0.seconds) } + xray.cast.filter { !ids.contains($0.id) }.map { .person($0, seconds: nil) }
        case .scenes: return xray.scenes.enumerated().map { .scene($0.element, number: $0.offset + 1) }
        }
    }

    /// Aspect panel: the four modes, then the Zoom row.
    var aspectRowCount: Int { PlayerAspectMode.allCases.count + 1 }

    /// Sync by Line: the Offset row, then lines (frozen while focus is on them).
    @Published private(set) var syncLines: [SubtitleCue] = []
    @Published private(set) var syncedCueId: String?

    /// Lines are listed when the selected subtitles can give them (mpv, or an addon file).
    var offersSyncByLine: Bool { session.capabilities.liveSubtitleText || session.selectedExternalId != nil }

    var isFailed: Bool {
        if case .failed = session.phase { return true }
        return false
    }

    var errorActions: [ErrorAction] { session.isStream ? [.retry, .sources, .close] : [.retry, .close] }

    var skipVisible: Bool { session.currentMarker != nil && session.phase == .playing && !nextCardVisible }
    var nextCardVisible: Bool { session.nextCountdown != nil && !overlayVisible && panel == .none }

    /// What the overlay draws as the play position (the scrub target while scrubbing).
    var displayTime: Double { scrubTime ?? session.currentTime }

    var audioRows: [StageTrack] { session.audioTracks }

    /// Subtitles column: Off, embedded tracks, addon subtitles, then "Sync & Appearance".
    enum SubtitleRow: Equatable { case off, track(StageTrack), external(StremioSubtitleCandidate), syncLine, adjust }

    var subtitleRows: [SubtitleRow] {
        var rows: [SubtitleRow] = [.off]
        rows += session.subtitleTracks.map { .track($0) }
        rows += session.externalSubtitles.map { .external($0) }
        if offersSyncByLine { rows.append(.syncLine) }
        if !adjustRows.isEmpty { rows.append(.adjust) }
        return rows
    }

    var adjustRows: [Adjust] {
        let caps = session.capabilities
        var rows: [Adjust] = []
        if caps.subtitleDelay || session.overlayCueText != nil || (session.selectedExternalId != nil && !caps.externalSubtitleTracks) { rows.append(.subtitleSync) }
        if caps.audioDelay { rows.append(.audioSync) }
        if caps.subtitleStyling { rows += [.font, .bold, .sdh, .size, .position, .textColor, .borderColor, .thickness, .background, .opacity] }
        return rows
    }

    var listCount: Int {
        switch panel {
        case .speed: return Self.speeds.count
        case .quality: return session.availableQualities.count
        case .dolbyVision: return session.dolbyVisionOptions.count
        case .sources: return session.stream?.availableStreams.count ?? 0
        case .chapters: return session.chapters.count
        case .episodes: return session.seasonEpisodes.count + (session.episodeSeasons.count > 1 ? 1 : 0)
        case .appearance: return adjustRows.count
        case .options: return optionRows.count
        case .aspect: return aspectRowCount
        case .syncLine: return 1 + syncLines.count
        case .xray: return xrayRows.count
        default: return 0
        }
    }

    var focusPlace: String {
        let place: String
        if isFailed {
            place = "player.error.\(errorIndex)"
        } else {
            switch panel {
            case .tracks: place = column == 0 ? "player.audio.\(rowIndex[0])" : "player.subs.\(rowIndex[1])"
            case .appearance: place = "player.appearance.\(listIndex)"
            case .syncLine: place = "player.syncline.\(listIndex)"
            case .options: place = "player.options.\(listIndex)"
            case .aspect: place = "player.aspect.\(listIndex)"
            case .xray: place = "player.xray.\(["scene", "cast", "scenes"][xrayTab.rawValue]).\(listIndex)"
            case .speed: place = "player.speed.\(listIndex)"
            case .quality: place = "player.quality.\(listIndex)"
            case .dolbyVision: place = "player.dolbyvision.\(listIndex)"
            case .sources: place = "player.sources.\(listIndex)"
            case .chapters: place = "player.chapters.\(listIndex)"
            case .episodes: place = "player.episodes.\(listIndex)"
            case .none:
                if nextCardVisible {
                    place = nextFocus == 0 ? "player.next.play" : "player.next.credits"
                } else if !overlayVisible {
                    place = skipVisible ? "player.skip" : (session.phase == .loading ? "player.loading" : "player.hidden")
                } else {
                    switch zone {
                    case .skip: place = "player.skip"
                    case .bar: place = scrubTime != nil ? "player.bar.scrub" : "player.bar"
                    case .buttons: place = "player.button.\(control.rawValue)"
                    }
                }
            }
        }
        let state: String = {
            switch session.phase {
            case .loading: return "loading"
            case .failed: return "failed"
            case .playing: return session.isPaused ? "paused" : "playing"
            }
        }()
        var extra = session.isBuffering ? " buffering" : ""
        if let marker = session.currentMarker { extra += " marker=\(marker.type)" }
        if let count = session.nextCountdown { extra += " next=\(count)" }
        if let xray = session.xray {
            let state: String = { switch xray.state { case .preparing: return "preparing"; case .working: return "working"; case .unavailable: return "unavailable" } }()
            extra += " xray=\(state):\(xray.cast.count)cast:\(xray.scenes.count)scenes:\(xray.scenePeople.count)here"
        }
        extra += " aspect=\(session.aspect.rawValue)\(session.aspect == .zoom ? String(format: "%g", session.zoomFactor) : "")"
        if session.showStats { extra += " stats=on" }
        if session.engineFallbackUsed { extra += " fallback=mpv" }
        if let server = session.plexServerName { extra += " server=\(server.replacingOccurrences(of: " ", with: "_"))" }
        if scrubTime != nil { extra += preview.readout }
        if panel == .options { extra += " info=\(session.nowPlaying?.lines.count ?? 0)" }
        return "\(place) state=\(state) t=\(Int(session.currentTime)) dur=\(Int(session.effectiveDuration)) \(session.engineSummary) engine=\(session.engine.backend.shortName)\(extra)"
    }

    // MARK: Lifecycle

    func activate() {
        session.start()
        session.liftSubtitles(true)
        showOverlay()
    }

    func deactivate() {}

    private func sessionChanged() {
        preview.sync(with: session)
        if session.phase == .playing, lastPhase != .playing { preview.prepare() }
        if !controls.contains(control) { control = controls.contains(.tracks) ? .tracks : (controls.first ?? .tracks) }
        if zone == .skip, !skipVisible { zone = .bar }
        if errorIndex >= errorActions.count { errorIndex = 0 }
        if panel == .appearance, listIndex >= adjustRows.count { listIndex = max(0, adjustRows.count - 1) }
        if session.phase != .playing { overlayVisible = true }
        // Back to playing (a recovered source, a new episode): the controls hide again.
        if session.phase == .playing, lastPhase != .playing { showOverlay() }
        lastPhase = session.phase
        // A skip button appeared: say so (it takes Select while the controls are hidden).
        let markerId = session.currentMarker?.id
        if markerId != lastMarkerId {
            lastMarkerId = markerId
            if let marker = session.currentMarker, skipVisible {
                StageFeedback.shared.announce(overlayVisible ? "\(marker.skipButtonTitle) available" : spokenFocus)
            }
        }
        // The next-episode countdown started: its card comes to the front with focus,
        // over whatever panel or controls were open (the Mac shows it over them too).
        if session.nextCountdown != nil, !countdownShown {
            countdownShown = true
            nextFocus = 0
            if panel != .none { withAnimation(StageMotion.settle) { panel = .none } }
            if overlayVisible { hideOverlay() }
            StageFeedback.shared.forgetLastAnnouncement()
            StageFeedback.shared.announce(spokenFocus)
        } else if session.nextCountdown == nil {
            countdownShown = false
        }
    }

    /// Leaves the player: progress saved, engine shut down, screen popped.
    private func leave(pop: Bool = true) {
        guard !left else { return }
        left = true
        hideTask?.cancel()
        commitTask?.cancel()
        preview.close()
        session.close()
        if pop { onLeave?() }
    }

    // MARK: Remote

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        if isFailed {
            guard direction.isHorizontal else { return edge(direction) }
            let next = errorIndex + direction.step
            guard errorActions.indices.contains(next) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { errorIndex = next }
            return .handled
        }
        if panel != .none { return movePanel(direction) }

        if nextCardVisible {
            switch direction {
            case .left, .right:
                let next = nextFocus + direction.step
                guard (0...1).contains(next) else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { nextFocus = next }
            case .up:
                showOverlay(zone: .bar)
            case .down:
                return edge(direction)
            }
            return .handled
        }

        if !overlayVisible {
            switch direction {
            case .left, .right:
                showOverlay(zone: .bar)
                scrub(direction.step)
            case .down:
                showOverlay(zone: .buttons)
            case .up:
                showOverlay(zone: skipVisible ? .skip : .bar)
            }
            return .handled
        }

        showOverlay(zone: zone)
        switch zone {
        case .skip:
            switch direction {
            case .down: withAnimation(StageMotion.focusSpring) { zone = .bar }
            case .up: hideOverlay()
            default: return edge(direction)
            }
        case .bar:
            switch direction {
            case .left, .right:
                scrub(direction.step)
            case .down:
                commitScrub()
                withAnimation(StageMotion.focusSpring) { zone = .buttons }
            case .up:
                commitScrub()
                if skipVisible { withAnimation(StageMotion.focusSpring) { zone = .skip } } else { hideOverlay() }
            }
        case .buttons:
            switch direction {
            case .up:
                withAnimation(StageMotion.focusSpring) { zone = .bar }
            case .down:
                return edge(direction)
            case .left, .right:
                let list = controls
                let index = (list.firstIndex(of: control) ?? 0) + direction.step
                guard list.indices.contains(index) else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { control = list[index] }
            }
        }
        return .handled
    }

    private func movePanel(_ direction: RemoteDirection) -> MoveOutcome {
        switch panel {
        case .tracks:
            if direction.isHorizontal {
                let next = column + direction.step
                guard (0...1).contains(next) else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { column = next }
            } else {
                let count = column == 0 ? audioRows.count : subtitleRows.count
                let next = rowIndex[column] + direction.step
                guard next >= 0, next < count else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { rowIndex[column] = next }
            }
        case .appearance:
            if direction.isHorizontal {
                adjust(adjustRows[min(listIndex, adjustRows.count - 1)], by: direction.step)
            } else {
                let next = listIndex + direction.step
                guard next >= 0, next < adjustRows.count else { return edge(direction) }
                withAnimation(StageMotion.focusSpring) { listIndex = next }
            }
        case .xray where direction.isHorizontal:
            guard let next = XRayTab(rawValue: xrayTab.rawValue + direction.step) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { xrayTab = next; listIndex = 0 }
        case .aspect where direction.isHorizontal:
            // The Zoom row: Left zooms out, Right zooms in (the Mac's − / +).
            guard listIndex == PlayerAspectMode.allCases.count else { return edge(direction) }
            if direction == .right { session.zoomIn() } else { session.zoomOut() }
        case .syncLine where !direction.isHorizontal:
            let next = listIndex + direction.step
            if listIndex == 0, next == 1 { syncLines = session.nearbySubtitleCues() }
            guard next >= 0, next < 1 + syncLines.count else { return edge(direction) }
            if next == 0 { syncLines = session.nearbySubtitleCues() }
            withAnimation(StageMotion.focusSpring) { listIndex = next }
        case .episodes where direction.isHorizontal:
            // The season row switches season with Left and Right.
            guard session.episodeSeasons.count > 1, listIndex == 0, let current = session.episodeSeason,
                  let index = session.episodeSeasons.firstIndex(of: current),
                  session.episodeSeasons.indices.contains(index + direction.step) else { return edge(direction) }
            session.showSeason(session.episodeSeasons[index + direction.step])
        default:
            guard !direction.isHorizontal else { return edge(direction) }
            let next = listIndex + direction.step
            guard next >= 0, next < listCount else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { listIndex = next }
        }
        return .handled
    }

    func select() {
        if isFailed {
            switch errorActions[min(errorIndex, errorActions.count - 1)] {
            case .retry: session.retry()
            case .sources: session.openSourcesForCurrentTitle()
            case .close: leave()
            }
            return
        }
        if panel != .none { return selectInPanel() }
        if nextCardVisible {
            if nextFocus == 0 { session.playNext() } else { session.dismissCountdown() }
            return
        }
        if !overlayVisible {
            if skipVisible { return skip() }
            return togglePlayback()
        }
        switch zone {
        case .skip:
            skip()
        case .bar:
            if scrubTime != nil { commitScrub(); showOverlay() } else { togglePlayback() }
        case .buttons:
            perform(control)
        }
    }

    func playPause() {
        guard !isFailed else { return }
        commitScrub()
        togglePlayback()
    }

    func back() -> Bool {
        if panel == .appearance || panel == .syncLine {
            let row = panel == .syncLine ? SubtitleRow.syncLine : SubtitleRow.adjust
            withAnimation(StageMotion.settle) { panel = .tracks }
            rowIndex[1] = subtitleRows.firstIndex(of: row) ?? rowIndex[1]
            return true
        }
        if [.quality, .dolbyVision, .sources, .chapters, .aspect].contains(panel) {
            let row: OptionRow = panel == .quality ? .quality : panel == .dolbyVision ? .dolbyVision : panel == .sources ? .sources : panel == .chapters ? .chapters : .aspect
            withAnimation(StageMotion.settle) { panel = .options }
            listIndex = optionRows.firstIndex(of: row) ?? 0
            return true
        }
        if panel != .none {
            closePanel()
            return true
        }
        if scrubTime != nil {
            // Back while scrubbing drops the jump.
            commitTask?.cancel()
            withAnimation(.easeOut(duration: 0.2)) { scrubTime = nil }
            preview.end()
            repeatCount = 0
            return true
        }
        if overlayVisible, !isFailed, session.phase == .playing {
            hideOverlay()
            return true
        }
        // The shell pops the screen when Back is not used.
        leave(pop: false)
        return false
    }

    // MARK: Actions

    private func togglePlayback() {
        session.togglePause()
        // VoiceOver hears the change (the shell only announces focus).
        StageFeedback.shared.forgetLastAnnouncement()
        StageFeedback.shared.announce(session.isPaused ? "Paused" : "Playing")
        popToken += 1
        centerPop = (session.isPaused ? "pause.fill" : "play.fill", popToken)
        showOverlay()
    }

    private func skip() {
        guard let marker = session.currentMarker else { return }
        session.skipMarker()
        navigator?.showToast("Skipped \(marker.segmentType?.displayName ?? marker.type.capitalized)")
        if zone == .skip { zone = .bar }
    }

    private func perform(_ control: Control) {
        switch control {
        case .next:
            session.playNext()
            showOverlay()
            return
        case .episodes: open(.episodes)
        case .tracks: open(.tracks)
        case .speed: open(.speed)
        case .options: open(.options)
        case .xray: open(.xray)
        case .pip: navigator?.pip.start(from: self)
        }
    }

    private func open(_ next: Panel) {
        switch next {
        case .tracks:
            session.refreshTracks()
            rowIndex = [max(0, audioRows.firstIndex(where: \.isSelected) ?? 0), selectedSubtitleRow]
            column = audioRows.count > 1 ? (rowIndex[1] > 0 ? 1 : 0) : 1
        case .speed:
            listIndex = Self.speeds.indices.min { abs(Self.speeds[$0] - session.rate) < abs(Self.speeds[$1] - session.rate) } ?? 3
        case .quality:
            listIndex = session.availableQualities.firstIndex(of: session.selectedQuality) ?? 0
        case .dolbyVision:
            session.prepareDolbyVisionOptions()
            listIndex = session.dolbyVisionOptions.firstIndex { $0.choice == session.dolbyVisionChoice } ?? 0
        case .sources:
            listIndex = session.stream?.availableStreams.firstIndex { $0.url == session.stream?.uri } ?? 0
        case .chapters:
            listIndex = session.chapters.lastIndex { $0.time <= session.currentTime } ?? 0
        case .episodes:
            let offset = session.episodeSeasons.count > 1 ? 1 : 0
            let current = session.seasonEpisodes.firstIndex { $0.index == session.item.index && $0.parentIndex == session.item.parentIndex }
            listIndex = (current ?? 0) + offset
        case .appearance, .options:
            listIndex = 0
        case .xray:
            xrayTab = .scene
            listIndex = 0
        case .aspect:
            listIndex = PlayerAspectMode.allCases.firstIndex(of: session.aspect) ?? 0
        case .syncLine:
            listIndex = 0
            syncLines = session.nearbySubtitleCues()
            syncedCueId = nil
        case .none:
            break
        }
        hideTask?.cancel()
        withAnimation(StageMotion.settle) { panel = next }
    }

    private func closePanel() {
        withAnimation(StageMotion.settle) { panel = .none }
        showOverlay()
    }

    private var selectedSubtitleRow: Int {
        let rows = subtitleRows
        if let id = session.selectedExternalId, let index = rows.firstIndex(where: { if case .external(let s) = $0 { return s.id == id }; return false }) { return index }
        if let index = rows.firstIndex(where: { if case .track(let t) = $0 { return t.isSelected }; return false }) { return index }
        return 0
    }

    private func selectInPanel() {
        switch panel {
        case .tracks:
            if column == 0 {
                guard audioRows.indices.contains(rowIndex[0]) else { return }
                session.selectAudio(audioRows[rowIndex[0]])
            } else {
                let rows = subtitleRows
                guard rows.indices.contains(rowIndex[1]) else { return }
                switch rows[rowIndex[1]] {
                case .off: session.subtitlesOffChosen()
                case .track(let track): session.selectSubtitle(track)
                case .external(let subtitle): session.selectExternal(subtitle)
                case .syncLine: open(.syncLine)
                case .adjust: open(.appearance)
                }
            }
        case .appearance:
            let row = adjustRows[min(listIndex, adjustRows.count - 1)]
            switch row {
            case .bold, .sdh: adjust(row, by: 1)
            case .subtitleSync: session.setSubtitleDelay(0)
            case .audioSync: session.setAudioDelay(0)
            default: adjust(row, by: 1)
            }
        case .syncLine:
            if listIndex == 0 {
                syncedCueId = nil
                session.setSubtitleDelay(0)
            } else if syncLines.indices.contains(listIndex - 1) {
                let cue = syncLines[listIndex - 1]
                syncedCueId = cue.id
                session.syncSubtitle(to: cue)
            }
        case .xray:
            let rows = xrayRows
            guard rows.indices.contains(listIndex), let xray = session.xray else { return }
            switch rows[listIndex] {
            case .person(let member, _):
                // The Mac's "Next scene ▸".
                guard let next = xray.nextScene(with: member.id, after: session.currentTime) else {
                    navigator?.showToast("No later scene with \(member.name) found yet")
                    return
                }
                session.seek(to: next.start + 0.5)
            case .scene(let scene, _):
                session.seek(to: scene.start + 0.5)
            }
        case .options:
            guard optionRows.indices.contains(listIndex) else { return }
            switch optionRows[listIndex] {
            case .quality: open(.quality)
            case .dolbyVision: open(.dolbyVision)
            case .sources: open(.sources)
            case .chapters: open(.chapters)
            case .aspect: open(.aspect)
            case .stats: session.setStatsShown(!session.showStats)
            }
        case .aspect:
            if listIndex < PlayerAspectMode.allCases.count {
                session.setAspect(PlayerAspectMode.allCases[listIndex])
            } else {
                session.zoomIn()
            }
        case .speed:
            session.setRate(Self.speeds[listIndex])
            closePanel()
        case .quality:
            guard session.availableQualities.indices.contains(listIndex) else { return }
            session.changeQuality(session.availableQualities[listIndex])
            closePanel()
        case .dolbyVision:
            guard session.dolbyVisionOptions.indices.contains(listIndex) else { return }
            session.changeDolbyVision(session.dolbyVisionOptions[listIndex].choice)
            closePanel()
        case .sources:
            guard let sources = session.stream?.availableStreams, sources.indices.contains(listIndex) else { return }
            session.switchSource(sources[listIndex])
            closePanel()
        case .chapters:
            guard session.chapters.indices.contains(listIndex) else { return }
            session.seek(to: session.chapters[listIndex].time)
            closePanel()
        case .episodes:
            let offset = session.episodeSeasons.count > 1 ? 1 : 0
            guard listIndex >= offset, session.seasonEpisodes.indices.contains(listIndex - offset) else { return }
            session.playEpisode(session.seasonEpisodes[listIndex - offset])
            closePanel()
        case .none:
            break
        }
    }

    /// Left/Right (or Select) on a "Sync & Appearance" row.
    private func adjust(_ row: Adjust, by step: Int) {
        let a = session.appearance
        func cycle(_ options: [(String, String)], _ current: String) -> String {
            let index = options.firstIndex { $0.1.caseInsensitiveCompare(current) == .orderedSame } ?? -1
            return options[((index + step) % options.count + options.count) % options.count].1
        }
        switch row {
        case .subtitleSync: session.setSubtitleDelay(session.subtitleDelay + 0.05 * Double(step))
        case .audioSync: session.setAudioDelay(session.audioDelay + 0.05 * Double(step))
        case .font:
            let options = [""] + Self.fonts
            let index = options.firstIndex(of: a.fontName) ?? 0
            session.updateAppearance { $0.fontName = options[((index + step) % options.count + options.count) % options.count] }
        case .bold: session.updateAppearance { $0.bold.toggle() }
        case .sdh: session.setFilterSDH(!session.filterSDH)
        case .size: session.updateAppearance { $0.fontSize = min(80, max(30, a.fontSize + 5 * step)) }
        case .position: session.updateAppearance { $0.position = min(100, max(0, a.position + 5 * step)) }
        case .textColor: session.updateAppearance { $0.textColor = cycle(Self.textColors, a.textColor) }
        case .borderColor: session.updateAppearance { $0.borderColor = cycle(Self.boxColors, a.borderColor) }
        case .thickness: session.updateAppearance { $0.borderSize = min(5, max(0, a.borderSize + 0.5 * Double(step))) }
        case .background: session.updateAppearance { $0.backgroundColor = cycle(Self.boxColors, a.backgroundColor) }
        case .opacity: session.updateAppearance { $0.backgroundOpacity = min(1, max(0, ((a.backgroundOpacity + 0.1 * Double(step)) * 10).rounded() / 10)) }
        }
    }

    // MARK: Scrubbing

    /// One press moves the target by Small Seek; after six quick presses (or a
    /// held button) each press moves by Large Seek. The jump lands 1.1 s after
    /// the last press, or on Select.
    private func scrub(_ step: Int) {
        guard session.phase == .playing else { return }
        let now = Date()
        repeatCount = now.timeIntervalSince(lastSeekPress) < 0.6 ? repeatCount + 1 : 0
        lastSeekPress = now
        let small = Double(max(1, session.profile.seekTimeSmall))
        let large = Double(max(1, session.profile.seekTimeLarge))
        let amount = repeatCount >= 6 ? large : small
        let total = session.effectiveDuration
        var target = (scrubTime ?? session.currentTime) + Double(step) * amount
        target = max(0, total > 0 ? min(target, total - 1) : target)
        withAnimation(.easeOut(duration: 0.15)) { scrubTime = target }
        preview.request(target, duration: total)
        commitTask?.cancel()
        commitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_100_000_000)
            guard let self, !Task.isCancelled else { return }
            self.commitScrub()
        }
        showOverlay(zone: .bar)
    }

    private func commitScrub() {
        commitTask?.cancel()
        guard let target = scrubTime else { return }
        session.seek(to: target)
        scrubTime = nil
        preview.end()
        repeatCount = 0
    }

    // MARK: Overlay visibility

    /// Shows the controls; they hide after 4.5 s of playback with no panel open.
    func showOverlay(zone: Zone? = nil) {
        if let zone { self.zone = zone }
        if !overlayVisible { withAnimation(.easeInOut(duration: 0.3)) { overlayVisible = true } }
        hideTask?.cancel()
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard let self, !Task.isCancelled, self.panel == .none, self.scrubTime == nil,
                  self.session.phase == .playing, !self.session.isPaused else { return }
            self.hideOverlay()
        }
    }

    private func hideOverlay() {
        hideTask?.cancel()
        commitScrub()
        withAnimation(.easeInOut(duration: 0.35)) { overlayVisible = false }
        zone = .bar
    }

    @discardableResult
    private func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .handled
    }
}

// MARK: - Presenting

extension StageNavigator {
    /// Plays an item in the Stage player, pushed over whatever is showing; Back
    /// returns to it. Plex items and addon sources (`playStream`) both come here.
    func openPlayer(_ item: MediaItem) {
        let controller = StagePlayerController(item: item)
        controller.navigator = self
        controller.onLeave = { [weak self, weak controller] in
            guard let self, let controller, self.stack.last?.screen === controller else { return }
            self.pop()
        }
        push(pushed(controller, view: AnyView(StagePlayerView(controller: controller))))
    }
}

#if DEBUG
extension StageNavigator {
    /// UI tests: `-stagePlayerURL <address>` opens the player on a direct
    /// address as an addon source, with `-stagePlayerHeader "Name: value"` and
    /// `-stagePlayerSubtitle <address>` (an addon subtitle, English) and
    /// `-stagePlayerFallback <address>` (another server of the same file, for
    /// dead-link recovery).
    func openPlayerForUITestsIfAsked() {
        let defaults = UserDefaults.standard
        guard let uri = defaults.string(forKey: "stagePlayerURL"), !uri.isEmpty else { return }
        print("[Player] -stagePlayerURL: opening the player on \(URL(string: uri)?.host ?? "address") with \(defaults.playerBackend.shortName)")
        var headers: [HTTPHeaderField] = []
        if let raw = defaults.string(forKey: "stagePlayerHeader"), let colon = raw.firstIndex(of: ":") {
            headers.append(HTTPHeaderField(name: String(raw[..<colon]).trimmingCharacters(in: .whitespaces),
                                           value: String(raw[raw.index(after: colon)...]).trimmingCharacters(in: .whitespaces)))
        }
        let subtitles = defaults.string(forKey: "stagePlayerSubtitle").map {
            [StremioSubtitleCandidate(id: "uitest-subtitle", url: $0, lang: "eng", format: nil, addonId: nil, addonName: "UI Test")]
        } ?? []
        func source(_ url: String, index: Int) -> StremioPlayableStream {
            StremioPlayableStream(
                id: "uitest-\(index)", url: url, externalUrl: nil, ytId: nil, infoHash: nil, nzbUrl: nil, rarUrls: nil, zipUrls: nil,
                sevenZipUrls: nil, tgzUrls: nil, tarUrls: nil, fileIdx: nil, fileMustInclude: nil, servers: nil,
                name: "UI Test\n1080p", title: "Player.Test.2026.1080p.WEB-DL.mkv", description: nil, addonId: "uitest",
                addonName: "UI Test", addonInstallationId: "uitest", size: nil, isFree: nil, isDebrid: nil, quality: "1080p",
                headers: nil, subtitles: nil, sources: nil,
                behaviorHints: StremioStreamBehaviorHints(bingeGroup: "uitest|file", notWebReady: nil, countryWhitelist: nil, cached: nil,
                                                          proxyHeaders: nil, videoHash: nil, videoSize: nil, filename: "Player.Test.2026.1080p.WEB-DL.mkv"),
                streamIndex: index, sourceType: .url, playable: true, disabledReason: nil
            )
        }
        let fallback = defaults.string(forKey: "stagePlayerFallback").map { [$0] } ?? []
        let sources = fallback.isEmpty ? [] : ([uri] + fallback).enumerated().map { source($0.element, index: $0.offset) }
        let stream = StreamPlaybackItem(
            id: "uitest", provider: .stremio, uri: uri, headers: headers, title: "Player Test", showTitle: nil,
            mediaType: .movie, contentKey: "movie:uitest", imdbId: nil, tmdbId: nil, seasonNumber: nil, episodeNumber: nil,
            episodeTitle: nil, backdropURL: nil, posterURL: nil, streamLabel: "UI Test", addonId: nil, addonName: "UI Test",
            availableStreams: sources, externalSubtitles: subtitles, resumePositionMs: nil
        )
        playStream(stream)
    }
}
#endif
