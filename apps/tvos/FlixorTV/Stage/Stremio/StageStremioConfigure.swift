//
//  StageStremioConfigure.swift
//  FlixorTV
//
//  Configuring a Stremio addon from the Apple TV. The Mac opens the addon's
//  configure page in the browser; a TV has none, so this screen shows two
//  codes: the configure page, to open on a phone, and a one-field form this
//  Apple TV serves (the Phone Setup server) for the new install link the
//  configured addon gives. That link replaces the old installation.
//
//  Focus place: `configure.<state>` (`waiting`, `installing`, `done`, `failed`).
//

import Combine
import SwiftUI

/// Serves a one-field Phone Setup form for an addon link while a screen is
/// open, and reports what came of each link sent.
@MainActor
final class StageAddonLinkReceiver: ObservableObject {
    enum State: Equatable { case waiting, installing, done, failed }

    @Published private(set) var qrCode: UIImage?
    @Published private(set) var address: String?
    @Published private(set) var problem: String?
    @Published private(set) var received: [(text: String, ok: Bool)] = []
    @Published private(set) var state: State = .waiting

    private let label: String
    private let hint: String
    private let onLink: (String) async -> (message: String, ok: Bool)
    private var server: StagePhoneSetupServer?

    init(label: String, hint: String, onLink: @escaping (String) async -> (message: String, ok: Bool)) {
        self.label = label
        self.hint = hint
        self.onLink = onLink
    }

    func start() {
        guard server == nil else { return }
        let label = label, hint = hint
        let server = StagePhoneSetupServer(
            fields: { [.init(key: "stremioAddon", label: label, hint: hint, placeholder: "https://…/manifest.json", secret: true, isSet: false)] },
            onSubmit: { [weak self] values in self?.submitted(values) ?? [] },
            onState: { [weak self] state in self?.serverChanged(state) }
        )
        self.server = server
        server.start()
    }

    func stop() {
        server?.stop()
        server = nil
    }

    private func serverChanged(_ state: StagePhoneSetupServer.State) {
        switch state {
        case .starting:
            break
        case .ready(let port):
            guard let host = StagePhoneSetupServer.localAddress(), let token = server?.accessToken else {
                problem = "This Apple TV isn't on a network. Connect it to Wi-Fi or Ethernet and open this screen again."
                return
            }
            let url = "http://\(host):\(port)/?code=\(token)"
            address = "\(host):\(port)"
            qrCode = StageQRCode.image(for: url)
            problem = nil
            #if DEBUG
            UserDefaults.standard.set(url, forKey: "stage.debug.addonLinkURL")
            #endif
        case .failed(let message):
            problem = "Couldn't start the form: \(message)"
        }
    }

    private func submitted(_ values: [String: String]) -> [String] {
        let link = values["stremioAddon"]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !link.isEmpty, link.count <= 2_000 else { return [] }
        withAnimation(StageMotion.settle) {
            state = .installing
            received.insert(("Addon link received, installing…", true), at: 0)
        }
        Task { [weak self] in
            guard let self else { return }
            let result = await self.onLink(link)
            withAnimation(StageMotion.settle) {
                self.received.insert((result.message, result.ok), at: 0)
                self.state = result.ok ? .done : .failed
            }
        }
        return ["Addon link (installing now: the result shows on your Apple TV)"]
    }
}

@MainActor
final class StageStremioConfigureController: ObservableObject, StageScreen, StageDescribing {
    weak var navigator: StageNavigator?
    let addon: StremioAddonSummary
    let configureURL: URL?
    let configureQR: UIImage?
    let receiver: StageAddonLinkReceiver
    private var observation: AnyCancellable?

    init(addon: StremioAddonSummary) {
        self.addon = addon
        configureURL = addon.configureURL.flatMap(URL.init(string:))
        configureQR = configureURL.flatMap { StageQRCode.image(for: $0.absoluteString) }
        receiver = StageAddonLinkReceiver(
            label: "Configured addon link",
            hint: "The install link the configure page gave you (its Install or Copy link button). It replaces \(addon.name) on your Apple TV."
        ) { link in
            let message = await StageStremioSettingsModel.shared.replace(addon, with: link)
            return (message, !message.hasPrefix("Couldn't"))
        }
        observation = receiver.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.objectWillChange.send() }
        }
    }

    var focusPlace: String { "configure.\(receiver.state)" }

    /// "torrentio.strem.fun", the configure page's host. The whole address can carry account keys.
    var shortAddress: String { configureURL?.host.map { "\($0) · configure page" } ?? "No configure page" }

    func activate() { receiver.start() }
    func deactivate() { receiver.stop() }
    func move(_ direction: RemoteDirection) -> MoveOutcome { .edge }
    func select() { navigator?.pop() }
}

struct StageStremioConfigureView: View {
    @ObservedObject var controller: StageStremioConfigureController
    @ObservedObject private var receiver: StageAddonLinkReceiver
    @Environment(\.flixorTheme) private var theme

    init(controller: StageStremioConfigureController) {
        self.controller = controller
        receiver = controller.receiver
    }

    var body: some View {
        ZStack(alignment: .topLeading) {
            theme.background
            LinearGradient(colors: [theme.surface, theme.background], startPoint: .top, endPoint: .center)

            VStack(alignment: .leading, spacing: 0) {
                Text("Configure \(controller.addon.name)")
                    .font(.stage(60, .heavy))
                    .tracking(-1.5)
                    .foregroundStyle(theme.textPrimary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                Text("Addons are set up on their own web page. Open it on your phone and save your choices: the page then gives you a new install link. Send that link back here and Flixor replaces \(controller.addon.name) with the configured one.")
                    .font(.stage(25, .medium))
                    .lineSpacing(5)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 1500, alignment: .leading)
                    .padding(.top, 14)
                if controller.addon.configurationRequired, receiver.state != .done {
                    Label("This addon requires configuration before it can return results.", systemImage: "exclamationmark.triangle.fill")
                        .font(.stage(22, .semibold))
                        .foregroundStyle(theme.warning)
                        .padding(.top, 16)
                }

                HStack(alignment: .top, spacing: 70) {
                    StageCodeCard(
                        number: 1, title: "Open the configure page",
                        image: controller.configureQR, problem: controller.configureQR == nil ? "This addon has no configure page." : nil,
                        caption: controller.shortAddress, theme: theme
                    )
                    StageCodeCard(
                        number: 2, title: "Send the new install link",
                        image: receiver.qrCode, problem: receiver.problem,
                        caption: receiver.address.map { "Same network as this Apple TV · \($0)" } ?? "Starting…", theme: theme
                    )
                    status
                        .frame(width: 520, alignment: .topLeading)
                        .padding(.top, 70)
                }
                .padding(.top, 44)
            }
            .padding(.leading, StageMetrics.gutter)
            .padding(.top, 80)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height, alignment: .topLeading)
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 14) {
            if receiver.received.isEmpty {
                Text("Waiting for the link…")
                    .font(.stage(24, .semibold))
                    .foregroundStyle(theme.textSecondary)
                Text("The form stops working when you leave this screen.")
                    .font(.stage(20, .medium))
                    .foregroundStyle(theme.textTertiary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                ForEach(Array(receiver.received.prefix(5).enumerated()), id: \.offset) { _, entry in
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Image(systemName: entry.ok ? "checkmark.circle.fill" : "exclamationmark.triangle.fill")
                            .foregroundStyle(entry.ok ? Color(hex: 0x34C759) : theme.warning)
                        Text(entry.text)
                            .foregroundStyle(theme.textPrimary)
                            .lineLimit(3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.stage(23, .semibold))
                }
            }
        }
    }
}

/// A numbered step with its QR code and a line under it.
struct StageCodeCard: View {
    let number: Int
    let title: String
    let image: UIImage?
    let problem: String?
    let caption: String
    let theme: FlixorTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                Text("\(number)")
                    .font(.stage(24, .bold))
                    .foregroundStyle(.white)
                    .frame(width: 48, height: 48)
                    .background(Circle().fill(theme.accent))
                Text(title).font(.stage(28, .semibold)).foregroundStyle(theme.textPrimary).lineLimit(1)
            }
            ZStack {
                RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Color.white)
                if let image {
                    Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(28)
                } else if let problem {
                    Text(problem)
                        .font(.stage(22, .semibold))
                        .foregroundStyle(Color(hex: 0x0A0A0A))
                        .multilineTextAlignment(.center)
                        .padding(30)
                } else {
                    ProgressView().tint(.black).scaleEffect(1.5)
                }
            }
            .frame(width: 400, height: 400)
            .shadow(color: .black.opacity(0.45), radius: 30, x: 0, y: 20)
            Text(caption)
                .font(.stage(21, .medium))
                .foregroundStyle(theme.textTertiary)
                .lineLimit(2)
                .frame(width: 400, alignment: .leading)
        }
        .frame(width: 440, alignment: .leading)
    }
}

extension StageNavigator {
    /// Settings > Stremio > an addon > Configure.
    func openAddonConfiguration(_ addon: StremioAddonSummary) {
        let controller = StageStremioConfigureController(addon: addon)
        controller.navigator = self
        push(pushed(controller, view: AnyView(StageStremioConfigureView(controller: controller))))
    }
}
