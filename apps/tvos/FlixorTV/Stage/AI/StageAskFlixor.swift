//
//  StageAskFlixor.swift
//  FlixorTV
//
//  Ask Flixor on the Apple TV: the Mac's chat (AskFlixorModel, symlinked) as a
//  panel over the right of the screen, opened from the ✦ button in the top bar.
//  Questions come from the system keyboard (where the remote's microphone
//  dictates); answers stream in with their lookups, then become cards, cast and
//  crew chips, studio, network and series chips, and follow-up questions.
//  Cards open Details on top of the panel (Back returns to the conversation);
//  Play/Pause on a card plays a Plex movie straight away. History lists the
//  saved conversations. Focus places start with "ask.".
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageAskController: ObservableObject, StageScreen, StageDescribing {
    static let shared = StageAskController()

    /// One focusable thing in the panel.
    enum Target: Equatable {
        case engine, history, newChat, back
        case dismissContext
        case suggestion(Int)
        case text(UUID)
        case entity(UUID, Int)
        case person(UUID, Int)
        case card(UUID, Int)
        case followUp(UUID, Int)
        case tryAgain(UUID), openSettings(UUID), retry(UUID)
        case composer
        case conversation(Int)
    }

    /// A row of targets, top to bottom; `id` also names the row's frame.
    struct Line: Equatable {
        let id: String
        let targets: [Target]
    }

    let model = AskFlixorModel()
    let board = FocusBoard()
    weak var navigator: StageNavigator?
    /// Opens Settings > AI (set by the shell).
    var openSettings: (() -> Void)?

    @Published private(set) var showsHistory = false
    @Published private(set) var lines: [Line] = []
    /// The title on screen under the panel ("Looking at"), until dismissed.
    @Published private(set) var context: MediaItem?
    /// How far the conversation is scrolled, in points from its top.
    @Published private(set) var scroll: CGFloat = 0
    /// Answers that arrived while the panel was closed.
    @Published private(set) var unread = 0

    private var frames: [String: CGRect] = [:]
    private var contentHeight: CGFloat = 0
    private var viewport: CGFloat = 600
    private var cancellables: Set<AnyCancellable> = []
    private var isOpen = false
    private var lastMessageCount = 0
    /// Stop was pressed: the answer that ends next is a stop, not an error.
    private var stopRequested = false
    /// The answer as it streamed, kept for a stop.
    private var liveText = ""
    private var liveSteps: [AskStep] = []
    /// Answers stopped part way, shown with what had streamed (see `shown`).
    private var stopped: [UUID: StageAskStopped] = StageAskStopped.load()

    private init() {
        model.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] in self?.modelChanged() }
            .store(in: &cancellables)
        board.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &cancellables)
        rebuild()
    }

    // MARK: Opening and closing

    /// Pushes the panel, with the title on screen as its context.
    func open(on navigator: StageNavigator) {
        self.navigator = navigator
        model.loadForProfile()
        stopped = StageAskStopped.load()
        let top = navigator.stack.last?.screen
        context = (top as? StageDetailsController)?.item
        showsHistory = false
        unread = 0
        model.isVisible = true
        rebuild()
        board.focus(row: "composer")
        scrollToBottom()
        navigator.push(navigator.pushed(self, view: AnyView(StageAskView(controller: self))))
    }

    func activate() { isOpen = true; model.isVisible = true }
    func deactivate() {
        // Covered by Details or closed: answers still arrive and count as unread when closed.
        // Checked after the pop that called this has removed the panel.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isOpen = self.navigator?.stack.contains { $0.screen === self } ?? false
            self.model.isVisible = self.isOpen
        }
    }

    // MARK: Focus

    var focusPlace: String { place(of: focusedTarget) }

    var focusedTarget: Target? {
        guard let row = board.currentRow, let line = lines.first(where: { $0.id == row.id }) else { return nil }
        let column = board.column(row.id)
        return line.targets.indices.contains(column) ? line.targets[column] : nil
    }

    func isFocused(_ target: Target) -> Bool { focusedTarget == target }

    private func place(of target: Target?) -> String {
        guard let target else { return "ask" }
        func index(_ id: UUID) -> Int { model.messages.firstIndex { $0.id == id } ?? -1 }
        switch target {
        case .engine: return "ask.header.engine"
        case .history: return "ask.header.history"
        case .newChat: return "ask.header.new"
        case .back: return "ask.header.back"
        case .dismissContext: return "ask.context"
        case .suggestion(let n): return "ask.suggest.\(n)"
        case .text(let id): return "ask.msg.\(index(id)).text"
        case .entity(let id, let n): return "ask.msg.\(index(id)).entity.\(n)"
        case .person(let id, let n): return "ask.msg.\(index(id)).person.\(n)"
        case .card(let id, let n): return "ask.msg.\(index(id)).card.\(n)"
        case .followUp(let id, let n): return "ask.msg.\(index(id)).followup.\(n)"
        case .tryAgain(let id): return "ask.msg.\(index(id)).tryagain"
        case .openSettings(let id): return "ask.msg.\(index(id)).settings"
        case .retry(let id): return "ask.msg.\(index(id)).retry"
        case .composer: return model.isSending ? "ask.composer.stop" : "ask.composer"
        case .conversation(let n): return "ask.history.\(n)"
        }
    }

    // MARK: Rows

    private func modelChanged() {
        let count = model.messages.count
        let grew = count != lastMessageCount
        lastMessageCount = count
        if model.isSending {
            if !model.liveText.isEmpty { liveText = model.liveText }
            if !model.liveSteps.isEmpty { liveSteps = model.liveSteps }
        }
        if grew, let last = model.messages.last, last.role == .assistant {
            // The shared model reports a stop during a request as an error
            // (URLSession's "cancelled"): keep what had streamed and read "Stopped".
            if stopRequested, last.isError {
                stopped[last.id] = StageAskStopped(text: liveText, steps: liveSteps.map { var step = $0; step.done = true; return step })
                StageAskStopped.save(stopped)
            }
            stopRequested = false
            liveText = ""
            liveSteps = []
            if !isOpen { unread += 1 }
        }
        rebuild()
        // Following the answer while focus rests at the bottom.
        if case .composer = focusedTarget { scrollToBottom() }
        objectWillChange.send()
    }

    func rebuild() {
        var built: [Line] = []
        if showsHistory {
            built.append(Line(id: "header", targets: [.back, .newChat]))
            for index in model.conversations.indices {
                built.append(Line(id: "history.\(index)", targets: [.conversation(index)]))
            }
        } else {
            built.append(Line(id: "header", targets: [.engine, .history, .newChat]))
            if context != nil { built.append(Line(id: "context", targets: [.dismissContext])) }
            if model.messages.isEmpty && !model.isSending {
                let count = AskFlixorModel.suggestions.count
                for line in stride(from: 0, to: count, by: 2) {
                    built.append(Line(id: "suggest.\(line / 2)", targets: (line..<min(line + 2, count)).map(Target.suggestion)))
                }
            }
            let lastID = model.messages.last?.id
            for message in model.messages.map(shown) where message.role == .assistant {
                let id = message.id
                if message.isError {
                    built.append(Line(id: "\(id).text", targets: [.text(id)]))
                    built.append(Line(id: "\(id).actions", targets: [.tryAgain(id), .openSettings(id)]))
                    continue
                }
                if !message.text.isEmpty { built.append(Line(id: "\(id).text", targets: [.text(id)])) }
                if !message.entities.isEmpty {
                    built.append(Line(id: "\(id).entities", targets: message.entities.indices.map { .entity(id, $0) }))
                }
                if !message.people.isEmpty {
                    built.append(Line(id: "\(id).people", targets: message.people.indices.map { .person(id, $0) }))
                }
                if Self.cardsAsRows(message.cards) {
                    for index in message.cards.indices { built.append(Line(id: "\(id).card.\(index)", targets: [.card(id, index)])) }
                } else if !message.cards.isEmpty {
                    built.append(Line(id: "\(id).cards", targets: message.cards.indices.map { .card(id, $0) }))
                }
                if id == lastID {
                    var last: [Target] = message.followUps.indices.map { .followUp(id, $0) }
                    last.append(.retry(id))
                    built.append(Line(id: "\(id).followups", targets: last))
                }
            }
            built.append(Line(id: "composer", targets: [.composer]))
        }
        if built != lines { lines = built }
        board.setRows(built.map { BoardRow(id: $0.id, count: $0.targets.count, isGrid: $0.id.hasPrefix("suggest.")) })
    }

    /// Up to three cards read as rows with a backdrop; more as a row of posters (the Mac's narrow layout).
    static func cardsAsRows(_ cards: [AskTitleCard]) -> Bool { !cards.isEmpty && cards.count <= 3 }

    // MARK: Scrolling

    /// The view reports where each row is in the conversation, and how tall it is.
    func layoutChanged(frames: [String: CGRect], contentHeight: CGFloat, viewport: CGFloat) {
        self.frames = frames
        self.contentHeight = contentHeight
        self.viewport = viewport
        if case .composer = focusedTarget { scrollToBottom() } else { ensureVisible() }
    }

    private var maxScroll: CGFloat { max(0, contentHeight - viewport) }

    private func setScroll(_ value: CGFloat) {
        let clamped = min(max(0, value), maxScroll)
        guard abs(clamped - scroll) > 0.5 else { return }
        withAnimation(StageMotion.rowTravel) { scroll = clamped }
    }

    private func scrollToBottom() { setScroll(maxScroll) }

    /// Keeps the focused row in view. A row taller than the view shows its top
    /// when focus arrives from above and its end when it arrives from below,
    /// then pages through it.
    private func ensureVisible(arriving direction: RemoteDirection? = nil) {
        guard let row = board.currentRow else { return }
        if row.id == "header" { return setScroll(0) }
        if row.id == "composer" { return scrollToBottom() }
        guard let frame = frames[row.id] else { return }
        let margin: CGFloat = 40
        if frame.height > viewport - margin * 2 {
            if direction == .up {
                setScroll(frame.maxY - viewport + margin)
            } else if direction == .down || frame.minY > scroll + viewport || frame.maxY < scroll {
                setScroll(frame.minY - margin)
            }
        } else if frame.minY < scroll + margin {
            setScroll(frame.minY - margin)
        } else if frame.maxY > scroll + viewport - margin {
            setScroll(frame.maxY - viewport + margin)
        }
    }

    // MARK: Remote

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        // A tall answer scrolls a page at a time before focus leaves it.
        if !direction.isHorizontal, let row = board.currentRow, let frame = frames[row.id] {
            let margin: CGFloat = 40
            let page = viewport * 0.6
            if direction == .down {
                let target = min(min(scroll + page, frame.maxY - viewport + margin), maxScroll)
                if target > scroll + 1 {
                    setScroll(target)
                    return .handled
                }
            }
            if direction == .up, row.id != "header" {
                let target = max(max(scroll - page, frame.minY - margin), 0)
                if target < scroll - 1 {
                    setScroll(target)
                    return .handled
                }
            }
        }
        let outcome = board.move(direction)
        if outcome == .exitUp {
            board.edge(.up)
            return .edge
        }
        ensureVisible(arriving: direction.isHorizontal ? nil : direction)
        return outcome
    }

    func select() {
        guard let target = focusedTarget else { return }
        switch target {
        case .engine: chooseEngine()
        case .history:
            showsHistory = true
            rebuild()
            board.focus(row: model.conversations.isEmpty ? "header" : "history.0")
            setScroll(0)
        case .back:
            closeHistory()
        case .newChat:
            if model.isSending { stopRequested = true }
            model.newConversation()
            showsHistory = false
            rebuild()
            board.focus(row: "composer")
            setScroll(0)
        case .dismissContext:
            context = nil
            rebuild()
            board.focus(row: "composer")
        case .suggestion(let index):
            model.send(AskFlixorModel.suggestions[index].0, context: nil)
            board.focus(row: "composer")
        case .text:
            break
        case .entity(let id, let index):
            guard let entity = message(id)?.entities.askElement(index) else { return }
            open(entity)
        case .person(let id, let index):
            guard let person = message(id)?.people.askElement(index) else { return }
            navigator?.openPerson(id: String(person.id), name: person.name, image: person.profileURL)
        case .card(let id, let index):
            guard let card = message(id)?.cards.askElement(index) else { return }
            navigator?.openDetails(card.item)
        case .followUp(let id, let index):
            guard let question = message(id)?.followUps.askElement(index) else { return }
            model.send(question, context: context)
            board.focus(row: "composer")
        case .tryAgain, .retry:
            model.retry()
            board.focus(row: "composer")
        case .openSettings:
            openSettings?()
        case .composer:
            if model.isSending { stop() } else { askForQuestion() }
        case .conversation(let index):
            guard model.conversations.indices.contains(index) else { return }
            if model.isSending { stopRequested = true }
            model.open(model.conversations[index])
            closeHistory()
        }
    }

    func back() -> Bool {
        if showsHistory {
            closeHistory()
            return true
        }
        return false
    }

    /// Play/Pause on a card plays a Plex movie; anything else opens its Details
    /// page, where Play decides how. In History it offers to delete.
    func playPause() {
        guard let target = focusedTarget else { return }
        switch target {
        case .card(let id, let index):
            guard let card = message(id)?.cards.askElement(index) else { return }
            if card.item.id.hasPrefix("plex:"), card.item.type == "movie" {
                navigator?.play(card.item)
            } else {
                navigator?.openDetails(card.item)
            }
        case .conversation(let index):
            guard model.conversations.indices.contains(index) else { return }
            let conversation = model.conversations[index]
            navigator?.pick(title: conversation.title, options: ["Delete Conversation"], selected: nil) { [weak self] _ in
                self?.model.delete(conversation)
                self?.rebuild()
            }
        default:
            break
        }
    }

    private func closeHistory() {
        showsHistory = false
        rebuild()
        board.focus(row: "composer")
        scrollToBottom()
    }

    private func message(_ id: UUID) -> AskMessage? { model.messages.first { $0.id == id }.map(shown) }

    /// Stops the answer being written; it keeps what has streamed (the Mac's Stop).
    func stop() {
        guard model.isSending else { return }
        stopRequested = true
        model.stop()
    }

    /// A message as the panel shows it: a stopped answer with its streamed text.
    func shown(_ message: AskMessage) -> AskMessage {
        guard let stop = stopped[message.id] else { return message }
        var copy = message
        copy.text = stop.text.isEmpty ? "Stopped." : stop.text
        copy.steps = stop.steps
        copy.isError = false
        copy.wasStopped = true
        return copy
    }

    /// Studios and networks have no page of their own on the Apple TV: the chip
    /// asks for their titles instead. A film series opens its first film, as on the Mac.
    private func open(_ entity: AskEntityCard) {
        switch entity.kind {
        case .company, .network:
            model.send("What are the most popular titles from \(entity.name)?", context: nil)
            board.focus(row: "composer")
        case .collection:
            if let first = entity.firstPart {
                navigator?.openDetails(first)
                return
            }
            Task { @MainActor [weak self] in
                guard let details = try? await FlixorCore.shared.tmdb.getCollection(id: entity.tmdbId),
                      let first = details.sortedByRelease().parts.first else { return }
                let item = MediaItem(
                    id: "tmdb:movie:\(first.id)", title: first.title ?? first.name ?? entity.name, type: "movie",
                    thumb: TMDBImageURL.url(first.posterPath, size: .w500)?.absoluteString,
                    art: TMDBImageURL.url(first.backdropPath, size: .w780)?.absoluteString,
                    year: first.releaseDate.flatMap { Int($0.prefix(4)) }, rating: nil, duration: nil, viewOffset: nil, summary: nil,
                    grandparentTitle: nil, grandparentThumb: nil, grandparentArt: nil, parentIndex: nil, index: nil
                )
                self?.navigator?.openDetails(item)
            }
        }
    }

    /// The engine pill: the engines with a key, and AI Settings.
    private func chooseEngine() {
        let settings = AISettings.shared
        let engines = StageAISettingsModel.engines.filter { settings.hasKey(for: $0) }
        let options = engines.map(\.label) + ["AI Settings…"]
        navigator?.pick(title: "Engine", options: options, selected: engines.firstIndex(of: settings.engine)) { [weak self] index in
            if engines.indices.contains(index) { settings.engine = engines[index] } else { self?.openSettings?() }
        }
    }

    var engineName: String {
        let settings = AISettings.shared
        switch settings.engine {
        case .apple: return "Choose an engine"
        case .anthropic: return AskModelNames.friendly(settings.model(for: .anthropic, quick: false))
        case .openAI: return AskModelNames.friendly(settings.openAIModel)
        }
    }

    // MARK: Asking

    private func askForQuestion() {
        let placeholder = model.messages.isEmpty ? "Ask about movies, shows, your library…" : "Ask a follow-up…"
        let send: (String) -> Void = { [weak self] text in
            guard let self, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            self.model.send(text, context: self.context)
            self.board.focus(row: "composer")
        }
        #if DEBUG
        if let typed = StageAIDebugTyping.next() { return send(typed) }
        #endif
        navigator?.textEntry = StageTextEntryRequest(title: "Ask Flixor", text: "", placeholder: placeholder, secure: false, commit: send)
    }
}

fileprivate extension Array {
    func askElement(_ index: Int) -> Element? { indices.contains(index) ? self[index] : nil }
}

#if DEBUG
/// DEBUG: questions for the UI tests, which cannot type into the system
/// keyboard. Each line of `stage-ai-typed.txt` in the app's temporary folder
/// is used once, in place of the keyboard, by Ask Flixor and Search.
enum StageAIDebugTyping {
    static func next() -> String? {
        let url = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("stage-ai-typed.txt")
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        var lines = text.components(separatedBy: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        guard !lines.isEmpty else { return nil }
        let first = lines.removeFirst()
        if lines.isEmpty { try? FileManager.default.removeItem(at: url) } else { try? lines.joined(separator: "\n").write(to: url, atomically: true, encoding: .utf8) }
        return first
    }
}
#endif

// MARK: - Top bar

extension StageAskController {
    /// The ✦ button shows while AI is on, Ask Flixor is on and an engine is
    /// chosen (the Mac's `isAskFlixorActive`; the Apple TV has no on-device engine).
    static var showsButton: Bool {
        AISettings.shared.isAskFlixorActive && AISettings.shared.engine != .apple
    }
}

extension StageShell {
    /// Called once from the shell's init.
    func installAskFlixor() {
        StageAIStandin.installIfRequested()
        #if DEBUG
        StageAIToolProbe.runIfRequested()
        #endif
        StageAskController.shared.openSettings = { [weak self] in self?.openSettings(pane: "ai") }
        StageMoodPicks.shared.onChange = { [weak self] in
            self?.home.rebuild()
            self?.home.objectWillChange.send()
        }
    }
}

/// An answer the viewer stopped, kept per profile so History shows it the same way.
struct StageAskStopped: Codable {
    let text: String
    let steps: [AskStep]

    private static var key: String { UserDefaults.standard.profileKey("stageAskStoppedAnswers") }

    static func load() -> [UUID: StageAskStopped] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let decoded = try? JSONDecoder().decode([String: StageAskStopped].self, from: data) else { return [:] }
        return Dictionary(uniqueKeysWithValues: decoded.compactMap { key, value in UUID(uuidString: key).map { ($0, value) } })
    }

    static func save(_ all: [UUID: StageAskStopped]) {
        let kept = Dictionary(uniqueKeysWithValues: all.suffix(100).map { ($0.key.uuidString, $0.value) })
        if let data = try? JSONEncoder().encode(kept) { UserDefaults.standard.set(data, forKey: key) }
    }
}

/// The count of answers that arrived while the panel was closed, on the ✦
/// button in the top bar (the Mac's "1 new" on its minimised pill).
struct StageAskBadge: View {
    @ObservedObject private var controller = StageAskController.shared

    var body: some View {
        if controller.unread > 0 {
            Text(controller.unread == 1 ? "1 new" : "\(controller.unread) new")
                .font(.stage(15, .bold))
                .foregroundStyle(Color(hex: 0x0A0A0A))
                .padding(.horizontal, 8)
                .frame(height: 24)
                .background(Capsule().fill(stageAskTint))
                .fixedSize()
                .offset(x: 14, y: -10)
                .accessibilityLabel(Text(controller.unread == 1 ? "1 new answer" : "\(controller.unread) new answers"))
        }
    }
}
