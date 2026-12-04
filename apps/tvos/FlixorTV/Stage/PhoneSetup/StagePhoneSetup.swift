//
//  StagePhoneSetup.swift
//  FlixorTV
//
//  The Phone Setup screen: a QR code to a form the Apple TV serves, and a
//  running list of what the phone has sent.
//

import CoreImage.CIFilterBuiltins
import SwiftUI

@MainActor
final class StagePhoneSetupController: ObservableObject, StageScreen, StageDescribing {
    weak var navigator: StageNavigator?
    /// Settings redraws after values arrive (set by the shell).
    var onSaved: (() -> Void)?

    @Published private(set) var address: String?
    @Published private(set) var qrCode: UIImage?
    @Published private(set) var problem: String?
    @Published private(set) var received: [String] = []

    private var server: StagePhoneSetupServer?
    private let settings = TVProfileSettings.shared

    var focusPlace: String { "phonesetup" }

    // MARK: StageScreen

    func activate() {
        guard server == nil else { return }
        let server = StagePhoneSetupServer(
            fields: { [weak self] in self?.fields ?? [] },
            onSubmit: { [weak self] values in self?.apply(values) ?? [] },
            onState: { [weak self] state in self?.serverChanged(state) }
        )
        self.server = server
        server.start()
    }

    /// The form is only reachable while this screen is open.
    func deactivate() {
        server?.stop()
        server = nil
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome { .edge }
    func select() { navigator?.pop() }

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
            qrCode = Self.qrCode(for: url)
            problem = nil
            #if DEBUG
            print("[PhoneSetup] \(url)")
            UserDefaults.standard.set(url, forKey: "stage.debug.phoneSetupURL")
            #endif
        case .failed(let message):
            problem = "Couldn't start phone setup: \(message)"
        }
    }

    // MARK: Fields

    private var fields: [StagePhoneSetupServer.Field] {
        let defaults = UserDefaults.standard
        return liveTVFields + [
            .init(key: "stremioAddon", label: "Stremio addon link", hint: "A manifest link, from the addon's Install or Share button. Send one at a time to add several.", placeholder: "https://…/manifest.json", secret: true, isSet: false),
            .init(key: "overseerrUrl", label: "Overseerr server", hint: "The address you open Overseerr at.", placeholder: "https://overseerr.example.com", secret: false, isSet: !settings.overseerrUrl.isEmpty),
            .init(key: "overseerrKey", label: "Overseerr API key", hint: "In Overseerr under Settings → General. Leave empty to sign in with Plex on the TV instead.", placeholder: "API key", secret: true, isSet: !settings.overseerrApiKey.isEmpty),
            .init(key: "mdblistKey", label: "MDBList API key", hint: "Free at mdblist.com, under Preferences. Adds ratings to details pages.", placeholder: "API key", secret: true, isSet: !settings.mdblistApiKey.isEmpty),
            .init(key: "tmdbKey", label: "TMDB API key", hint: "Optional. Flixor uses its own key when this is empty.", placeholder: "API key", secret: true, isSet: !defaults.tmdbApiKey.isEmpty),
        ] + StageAISettingsModel.shared.phoneFields + StageIntegrationSettingsModel.shared.phoneFields
    }

    /// Saves the fields that were filled in and says which ones.
    private func apply(_ values: [String: String]) -> [String] {
        func value(_ key: String) -> String? {
            let text = values[key]?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return text.isEmpty || text.count > 2_000 ? nil : text
        }
        var saved: [String] = []
        if let url = value("overseerrUrl") {
            settings.overseerrUrl = url
            saved.append("Overseerr server")
        }
        if let key = value("overseerrKey") {
            settings.overseerrApiKey = key
            settings.overseerrAuthMethod = .apiKey
            saved.append("Overseerr API key")
        }
        if let key = value("mdblistKey") {
            settings.mdblistApiKey = key
            settings.mdblistEnabled = true
            saved.append("MDBList API key")
        }
        if let key = value("tmdbKey") {
            UserDefaults.standard.tmdbApiKey = key
            saved.append("TMDB API key")
        }
        #if FLIXOR_LIVE_TV
        saved += StageLiveTVSettingsModel.shared.applyFromPhone(value)
        #endif
        saved += StageAISettingsModel.shared.applyFromPhone(value)
        saved += StageIntegrationSettingsModel.shared.applyFromPhone(value)
        if !saved.isEmpty {
            withAnimation(StageMotion.settle) { received.insert(contentsOf: saved.map { "\($0) saved" }, at: 0) }
            onSaved?()
        }
        // An addon has to be fetched before it counts: the result shows here when it is in.
        if let link = value("stremioAddon") {
            saved.append("Stremio addon link (installing now: the result shows on your Apple TV)")
            withAnimation(StageMotion.settle) { received.insert("Stremio addon link received, installing…", at: 0) }
            Task { [weak self] in
                let message = await StageStremioSettingsModel.shared.install(link)
                guard let self else { return }
                withAnimation(StageMotion.settle) { self.received.insert(message, at: 0) }
                self.onSaved?()
            }
        }
        return saved
    }

    /// Live TV's account and guide server (personal build only).
    private var liveTVFields: [StagePhoneSetupServer.Field] {
        #if FLIXOR_LIVE_TV
        let store = LiveTVStore.shared
        guard store.featureEnabled else { return [] }
        let keys = StageLiveTVSettingsModel.phoneKeys
        let hasAccount = store.account?.isComplete == true
        let hasGuide = store.guideServer?.isComplete == true
        return [
            .init(key: keys.server, label: "Live TV server", hint: "Your Xtream provider's address, with http:// or https:// and the port.", placeholder: "http://provider.example:8080", secret: false, isSet: hasAccount),
            .init(key: keys.username, label: "Live TV username", hint: "The Xtream account's username.", placeholder: "Username", secret: false, isSet: hasAccount),
            .init(key: keys.password, label: "Live TV password", hint: "The Xtream account's password.", placeholder: "Password", secret: true, isSet: hasAccount),
            .init(key: keys.guideURL, label: "Live TV guide server", hint: "Optional. Your xtream-web address, for the merged guide and artwork.", placeholder: "https://tv.example.app", secret: false, isSet: hasGuide),
            .init(key: keys.guidePassword, label: "Live TV guide password", hint: "The password you sign in to xtream-web with.", placeholder: "Password", secret: true, isSet: hasGuide),
        ]
        #else
        return []
        #endif
    }

    private static func qrCode(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 16, y: 16)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

struct StagePhoneSetupView: View {
    @ObservedObject var controller: StagePhoneSetupController
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        ZStack {
            theme.background
            LinearGradient(colors: [theme.surface, theme.background], startPoint: .top, endPoint: .center)

            HStack(alignment: .center, spacing: 110) {
                code
                VStack(alignment: .leading, spacing: 0) {
                    Text("Set Up from Your Phone")
                        .font(.stage(60, .heavy))
                        .tracking(-1.5)
                        .foregroundStyle(theme.textPrimary)
                    Text("Paste keys and addresses on your phone instead of typing them with the remote.")
                        .font(.stage(26, .medium))
                        .lineSpacing(5)
                        .foregroundStyle(theme.textSecondary)
                        .padding(.top, 16)
                        .padding(.bottom, 44)

                    step(1, "Point your phone's camera at the code.")
                    step(2, "Fill in what you want to set, then tap Send.")
                    step(3, "The values appear here and are saved straight away.")

                    if let address = controller.address {
                        Text("Your phone needs to be on the same network. The page is at \(address) and stops working when you leave this screen.")
                            .font(.stage(20, .medium))
                            .lineSpacing(4)
                            .foregroundStyle(theme.textTertiary)
                            .padding(.top, 30)
                    }

                    if !controller.received.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(controller.received.prefix(5).enumerated()), id: \.offset) { _, label in
                                HStack(spacing: 12) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(Color(hex: 0x34C759))
                                    Text(label).foregroundStyle(theme.textPrimary).lineLimit(1)
                                }
                                .font(.stage(24, .semibold))
                            }
                        }
                        .padding(.top, 34)
                    }
                }
                .frame(width: 860, alignment: .leading)
            }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
    }

    @ViewBuilder private var code: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 36, style: .continuous).fill(Color.white)
            if let image = controller.qrCode {
                Image(uiImage: image)
                    .interpolation(.none)
                    .resizable()
                    .scaledToFit()
                    .padding(34)
            } else if let problem = controller.problem {
                Text(problem)
                    .font(.stage(24, .semibold))
                    .foregroundStyle(Color(hex: 0x0A0A0A))
                    .multilineTextAlignment(.center)
                    .padding(40)
            } else {
                ProgressView().tint(.black).scaleEffect(1.6)
            }
        }
        .frame(width: 520, height: 520)
        .shadow(color: .black.opacity(0.5), radius: 40, x: 0, y: 26)
    }

    private func step(_ number: Int, _ text: String) -> some View {
        HStack(alignment: .center, spacing: 20) {
            Text("\(number)")
                .font(.stage(24, .bold))
                .foregroundStyle(.white)
                .frame(width: 48, height: 48)
                .background(Circle().fill(theme.accent))
            Text(text).font(.stage(28, .medium)).foregroundStyle(theme.textPrimary)
        }
        .padding(.bottom, 20)
    }
}
