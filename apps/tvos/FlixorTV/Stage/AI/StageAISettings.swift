//
//  StageAISettings.swift
//  FlixorTV
//
//  Settings > AI, from the Mac's AISettingsView: the master switch (off by
//  default), the engine, the key, models, Test, and the per-feature switches.
//  Settings are the Mac's (AISettings, symlinked), keys go to the Keychain and
//  are only ever shown masked. Apple Intelligence (FoundationModels) is not
//  available on tvOS, so the Apple TV offers the two key-based engines; the
//  pane says so. X-Ray runs in the Apple TV player (mpv engine).
//  Keys are also a field in Phone Setup.
//

import Combine
import SwiftUI

@MainActor
final class StageAISettingsModel: ObservableObject {
    static let shared = StageAISettingsModel()

    enum TestState: Equatable {
        case idle, running, passed(String), failed(String)
    }

    /// The engines the Apple TV can use.
    static let engines: [AIEngineKind] = [.openAI, .anthropic]

    @Published private(set) var models: [AIModelInfo] = []
    @Published private(set) var isLoadingModels = false
    @Published private(set) var modelsError: String?
    @Published private(set) var testState: TestState = .idle

    private let settings = AISettings.shared
    private var loadedFor: AIEngineKind?
    private var cancellables: Set<AnyCancellable> = []

    private init() {
        // A new engine starts from scratch, as on the Mac.
        settings.$engine.removeDuplicates().dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async {
                self?.models = []
                self?.modelsError = nil
                self?.testState = .idle
                self?.loadedFor = nil
                self?.loadModelsIfPossible()
            }
        }
        .store(in: &cancellables)
    }

    /// The engine in use on the Apple TV: an unset engine (the Mac's default,
    /// Apple Intelligence) counts as not chosen yet.
    var engine: AIEngineKind? { settings.engine == .apple ? nil : settings.engine }

    /// AI is on, an engine is chosen and it has a key: what the Mac calls set up.
    var isReady: Bool {
        guard settings.isEnabled, let engine else { return false }
        return settings.hasKey(for: engine)
    }

    /// "sk-ant-…••••••• 7Q2f": enough to recognise the key, not to use it (the Mac's rule).
    static func masked(_ key: String) -> String {
        guard key.count > 12 else { return "••••••••" }
        let head = key.prefix(10)
        let prefix = head.lastIndex(of: "-").map { String(head[...$0]) } ?? String(key.prefix(3))
        return "\(prefix)…••••••• \(key.suffix(4))"
    }

    func paneAppeared() { loadModelsIfPossible() }

    func choose(_ kind: AIEngineKind) {
        guard settings.engine != kind else { return }
        settings.engine = kind
    }

    /// Saves a key for an engine and tests it, as the Mac's Save does.
    func saveKey(_ value: String, for kind: AIEngineKind) {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        settings.setAPIKey(trimmed, for: kind)
        if settings.engine == .apple { settings.engine = kind }
        guard kind == settings.engine else { return }
        loadedFor = nil
        loadModelsIfPossible()
        runTest()
    }

    func removeKey() {
        guard let engine else { return }
        settings.setAPIKey("", for: engine)
        models = []
        testState = .idle
        loadedFor = nil
    }

    func runTest() {
        guard let kind = engine, testState != .running else { return }
        testState = .running
        let key = settings.apiKey(for: kind)
        let model = settings.model(for: kind, quick: true)
        Task { @MainActor in
            let request = AIStructuredRequest(
                instructions: "Answer with the JSON requested.",
                prompt: "Name one well-known 1990s heist film.",
                schema: .object(name: "Answer", properties: [
                    AISchemaProperty(name: "title", description: "Film title", schema: .string()),
                    AISchemaProperty(name: "year", description: "Release year", schema: .integer)
                ])
            )
            let started = Date()
            do {
                let data = try await AIService.generate(request, kind: kind, key: key, model: model)
                struct Answer: Decodable { let title: String; let year: Int }
                let answer = try JSONDecoder().decode(Answer.self, from: data)
                let seconds = String(format: "%.1f", Date().timeIntervalSince(started))
                testState = .passed("\(model) answered “\(answer.title) (\(String(answer.year)))” in \(seconds)s")
                settings.setKeyVerified(true, for: kind)
            } catch {
                testState = .failed(error.localizedDescription)
                settings.setKeyVerified(false, for: kind)
            }
        }
    }

    func loadModelsIfPossible() {
        guard let kind = engine, settings.isEnabled, settings.hasKey(for: kind), !isLoadingModels, loadedFor != kind else { return }
        isLoadingModels = true
        modelsError = nil
        let key = settings.apiKey(for: kind)
        Task { @MainActor in
            defer { isLoadingModels = false }
            do {
                let list = try await AIService.listModels(kind: kind, key: key)
                guard kind == settings.engine else { return }
                models = list
                loadedFor = kind
                if kind == .openAI, settings.openAIModel.isEmpty, let first = list.first {
                    settings.openAIModel = first.id
                    if settings.openAIQuickModel.isEmpty {
                        settings.openAIQuickModel = list.first { $0.id.contains("mini") }?.id ?? first.id
                    }
                }
            } catch {
                modelsError = error.localizedDescription
            }
        }
    }

    // MARK: Phone Setup

    static let phoneKeys = (openAI: "aiOpenAIKey", anthropic: "aiAnthropicKey")

    var phoneFields: [StagePhoneSetupServer.Field] {
        [
            .init(key: Self.phoneKeys.anthropic, label: "Anthropic API key", hint: "For Flixor's AI features (Settings → AI). Stored in this Apple TV's Keychain; requests are billed to your Anthropic account.",
                  placeholder: "sk-ant-…", secret: true, isSet: settings.hasKey(for: .anthropic)),
            .init(key: Self.phoneKeys.openAI, label: "OpenAI API key", hint: "For Flixor's AI features (Settings → AI). Stored in this Apple TV's Keychain; requests are billed to your OpenAI account.",
                  placeholder: "sk-…", secret: true, isSet: settings.hasKey(for: .openAI)),
        ]
    }

    /// Saves keys sent from the phone; returns what was saved, by name (never the key).
    func applyFromPhone(_ value: (String) -> String?) -> [String] {
        var saved: [String] = []
        if let key = value(Self.phoneKeys.anthropic) {
            saveKey(key, for: .anthropic)
            saved.append("Anthropic API key")
        }
        if let key = value(Self.phoneKeys.openAI) {
            saveKey(key, for: .openAI)
            saved.append("OpenAI API key")
        }
        return saved
    }
}

extension StageSettingsController {
    var aiPane: [StageSettingSection] {
        let ai = AISettings.shared
        let model = StageAISettingsModel.shared
        let on = ai.isEnabled
        _ = ai.keyRevision

        var first: [StageSetting] = [
            StageSetting(id: "ai.enabled", title: "AI Features", subtitle: "Off by default", kind: .toggle(on) { ai.isEnabled = $0; model.loadModelsIfPossible() }),
            StageSetting(
                id: "ai.engine", title: "Engine", subtitle: model.engine == nil ? "Choose OpenAI or Anthropic" : "Which model answers",
                kind: .choice(options: StageAISettingsModel.engines.map(\.label),
                              selected: model.engine.flatMap { StageAISettingsModel.engines.firstIndex(of: $0) }) { index in
                    model.choose(StageAISettingsModel.engines[index])
                },
                enabled: on
            ),
        ]

        if let engine = model.engine {
            let key = ai.apiKey(for: engine)
            let hasKey = !key.isEmpty
            let status: String = {
                switch model.testState {
                case .running: return "Testing…"
                case .passed(let detail): return "Works · \(detail)"
                case .failed(let message): return "Didn't work · \(message)"
                case .idle: return hasKey && ai.isKeyVerified(for: engine) ? "Works" : (hasKey ? "Not tested yet" : "")
                }
            }()
            first.append(StageSetting(
                id: "ai.key", title: "\(engine.label) API Key",
                subtitle: hasKey ? "Stored in your Keychain · \(StageAISettingsModel.masked(key))" : "Stored in your Keychain",
                kind: .text(value: "", placeholder: hasKey ? "Change" : "Paste your \(engine.label) API key", secure: true) { text in
                    model.saveKey(text, for: engine)
                },
                enabled: on
            ))
            first.append(StageSetting(id: "ai.phone", title: "Enter the Key from Your Phone", subtitle: "Paste it on your phone instead of typing it",
                                      kind: .action { [weak self] in self?.openPhoneSetup?() }, enabled: on))
            if hasKey {
                first.append(StageSetting(id: "ai.test", title: model.testState == .running ? "Testing…" : "Test",
                                          subtitle: status.isEmpty ? nil : status,
                                          kind: .action { model.runTest() }, enabled: on && model.testState != .running))
                first.append(modelChoice(engine: engine, quick: false))
                first.append(modelChoice(engine: engine, quick: true))
                first.append(StageSetting(id: "ai.removeKey", title: "Remove Key", kind: .action { model.removeKey() }, enabled: on, destructive: true))
            }
        }

        var firstNote = "When off, Flixor makes no AI requests and hides every AI button, row and line. Apple Intelligence isn't available on Apple TV, so the AI features here use your own OpenAI or Anthropic key."
        if on, model.engine != nil, let error = model.modelsError {
            firstNote = "Couldn't list models: \(error)"
        }

        func feature(_ id: String, _ title: String, _ subtitle: String?, _ keyPath: ReferenceWritableKeyPath<AISettings, Bool>) -> StageSetting {
            StageSetting(id: "ai.\(id)", title: title, subtitle: subtitle, kind: .toggle(ai[keyPath: keyPath]) { ai[keyPath: keyPath] = $0 }, enabled: on)
        }
        let features: [StageSetting] = [
            feature("describe", "Search by Description", "In Search, for text that reads like a description", \.describeSearchEnabled),
            feature("ask", "Ask Flixor", "The ✦ button in the top bar", \.askFlixorEnabled),
            feature("recaps", "\"Previously on\" Recaps", "Catch up on a show's Details page", \.recapsEnabled),
            feature("why", "\"Why You'd Like It\"", "A line on Details from your ratings and history", \.whyEnabled),
            feature("mood", "Mood Picks Row", "On Home, from Continue Watching and your watchlist", \.moodPicksEnabled),
            // X-Ray (Stage/Player/StageXRay.swift): matched on the Apple TV, nothing is sent.
            feature("xray", "X-Ray in the Player", "Who's in each scene, matched on this Apple TV · the X-Ray button while playing", \.xrayEnabled),
            StageSetting(id: "ai.xrayClear", title: "Clear Saved X-Ray Data", subtitle: "Face references and scene timelines kept on this Apple TV",
                         kind: .action { [weak self] in
                             Task {
                                 await XRayStore.shared.clearAll()
                                 self?.navigator?.showToast("Saved X-Ray data cleared")
                             }
                         }, enabled: on, destructive: true),
        ]
        let sent = model.engine.map { "With \($0.label), each request sends only what that feature needs: what you asked, and for some features titles, years, genres, episode summaries from TMDB and your ratings. Never account names, server addresses, tokens or file paths. Requests are billed to your \($0.label) account." }
            ?? "Titles, years, genres and your ratings for the request at hand. Never account names, server addresses, tokens or file paths."

        return [
            StageSettingSection(title: nil, note: firstNote, items: first),
            StageSettingSection(title: "Features", note: "What's sent: \(sent)", items: features),
        ]
    }

    private func modelChoice(engine: AIEngineKind, quick: Bool) -> StageSetting {
        let ai = AISettings.shared
        let model = StageAISettingsModel.shared
        let current: String = {
            switch (engine, quick) {
            case (.anthropic, false): return ai.anthropicModel
            case (.anthropic, true): return ai.anthropicQuickModel
            case (_, false): return ai.openAIModel
            case (_, true): return ai.openAIQuickModel
            }
        }()
        var options = model.models
        if !current.isEmpty, !options.contains(where: { $0.id == current }) {
            options.insert(AIModelInfo(id: current, name: current), at: 0)
        }
        return StageSetting(
            id: quick ? "ai.quickModel" : "ai.model",
            title: quick ? "Quick Tasks Model" : "Model",
            subtitle: quick ? "Search parsing, one-liners (cheaper and faster)" : (model.isLoadingModels ? "Loading models…" : "Listed from your account"),
            kind: .choice(options: options.map(\.name), selected: options.firstIndex { $0.id == current }) { index in
                let id = options[index].id
                switch (engine, quick) {
                case (.anthropic, false): ai.anthropicModel = id
                case (.anthropic, true): ai.anthropicQuickModel = id
                case (_, false): ai.openAIModel = id
                case (_, true): ai.openAIQuickModel = id
                }
            },
            enabled: ai.isEnabled && !options.isEmpty
        )
    }
}
