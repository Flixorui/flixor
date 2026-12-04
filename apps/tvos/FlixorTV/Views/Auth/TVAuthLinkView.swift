import SwiftUI
import CoreImage.CIFilterBuiltins
import FlixorKit

struct TVAuthLinkView: View {
    @EnvironmentObject private var api: APIClient
    @EnvironmentObject private var session: SessionManager

    @Binding var isPresented: Bool
    @EnvironmentObject private var appState: AppState

    @State private var pin: PlexPinInitResponse?
    @State private var clientId: String = UUID().uuidString
    @State private var isLoading = false
    @State private var error: String?
    @State private var pollTask: Task<Void, Never>?
    @State private var startedAt = Date()
    @State private var secondsRemaining: Int = 900 // default TTL fallback
    /// The code was accepted and a server is being contacted.
    @State private var isConnecting = false
    /// Signed in, but no server answered: offer to try again without a new code.
    @State private var connectionFailed = false

    private let context = CIContext()
    private let filter = CIFilter.qrCodeGenerator()

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            VStack(spacing: 28) {
                Text("Sign in to Plex")
                    .font(.system(size: 64, weight: .bold))
                    .foregroundStyle(.white)

                if isConnecting {
                    VStack(spacing: 24) {
                        ProgressView().tint(.white).scaleEffect(1.6)
                        Text("Signed in. Connecting to your Plex server…")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    .padding(.vertical, 120)
                } else if connectionFailed {
                    VStack(spacing: 18) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.system(size: 72, weight: .light))
                            .foregroundStyle(.white.opacity(0.6))
                        Text("You're signed in, but no Plex server answered")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.white)
                        Text("Check that the server is on and reachable from this network, then try again.")
                            .font(.title3)
                            .foregroundStyle(.white.opacity(0.7))
                    }
                    .padding(.vertical, 70)
                } else if let code = pin?.code.uppercased() {
                    HStack(spacing: 14) {
                        ForEach(Array(code.enumerated()), id: \.offset) { _, ch in
                            Text(String(ch))
                                .font(.system(size: 48, weight: .heavy, design: .monospaced))
                                .foregroundStyle(.black)
                                .frame(width: 64, height: 64)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Color.white))
                        }
                    }
                    .padding(.top, 12)

                    Text("Go to plex.tv/link on your phone or scan the QR")
                        .font(.title3)
                        .foregroundStyle(.white.opacity(0.75))

                    if let qr = qrImage(for: "https://www.plex.tv/link?code=\(code)") {
                        Image(uiImage: qr)
                            .interpolation(.none)
                            .resizable()
                            .frame(width: 220, height: 220)
                            .cornerRadius(12)
                            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.white.opacity(0.2), lineWidth: 1))
                            .padding(.top, 8)
                    }

                    Text("Code expires in \(secondsRemaining)s")
                        .foregroundStyle(.white.opacity(0.6))
                        .font(.callout)
                }

                if isLoading { ProgressView().tint(.white).scaleEffect(1.3) }
                if let error, !connectionFailed { Text(error).foregroundStyle(.orange) }

                HStack(spacing: 16) {
                    if connectionFailed {
                        Button("Try Again") { Task { await connectAndFinish() } }
                            .buttonStyle(.bordered)
                    } else if !isConnecting {
                        Button("Refresh Code") { Task { await begin() } }
                            .buttonStyle(.bordered)
                    }
                    Button("Cancel") { cancelAndDismiss() }
                        .buttonStyle(.bordered)
                }
                .padding(.top, 8)
            }
            .padding(.top, 40)
        }
        .onAppear { Task { await begin() } }
        .onDisappear { pollTask?.cancel() }
    }

    private func begin() async {
        isLoading = true
        error = nil
        connectionFailed = false
        pollTask?.cancel()
        do {
            let p = try await api.authPlexPinInit(clientId: clientId)
            await MainActor.run {
                self.pin = p
                self.startedAt = Date()
                self.secondsRemaining = p.expiresIn
            }
            startTimersAndPolling()
        } catch {
            await MainActor.run { self.error = error.localizedDescription }
        }
        isLoading = false
    }

    private func startTimersAndPolling() {
        pollTask?.cancel()
        pollTask = Task { @MainActor in
            // countdown timer & polling loop
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                secondsRemaining = max(0, secondsRemaining - 1)

                if secondsRemaining % 2 == 0, let pin = pin {
                    do {
                        let status = try await api.authPlexPinStatus(id: String(pin.id), clientId: pin.clientId)
                        if status.authenticated == true {
                            // The code is used up: stop polling and connect once.
                            // Connecting runs in its own task so nothing on this
                            // screen can cancel it half way.
                            Task { await connectAndFinish() }
                            break
                        }
                    } catch {
                        // keep polling quietly
                    }
                }

                if secondsRemaining == 0 { break }
            }
        }
    }

    private func cancelAndDismiss() {
        pollTask?.cancel()
        isPresented = false
        // Back to where sign-in started: the app, or the first screen without Plex.
        if appState.phase == .linking { appState.phase = session.isAuthenticated ? .authenticated : .unauthenticated }
    }

    /// Connects to a server after sign-in and closes the screen, or leaves a
    /// "Try Again" state when none answers.
    @MainActor
    private func connectAndFinish() async {
        guard !isConnecting else { return }
        isConnecting = true
        connectionFailed = false
        error = nil
        await connectDefaultServerIfNeeded()
        // Signing in from Stremio-only mode (or the first screen) is Plex mode.
        StageAppMode.plexSignInCompleted()
        await session.restoreSession()
        isConnecting = false
        if session.isAuthenticated {
            appState.completeAuth()
            cancelAndDismiss()
        } else {
            connectionFailed = true
        }
    }

    /// Tries the account's servers in order (your own first) until one answers.
    private func connectDefaultServerIfNeeded() async {
        if FlixorCore.shared.isPlexServerConnected {
            return
        }

        do {
            let servers = try await FlixorCore.shared.getPlexServers()
            let ordered = servers.filter(\.owned) + servers.filter { !$0.owned }
            guard let match = await PlexEndpointPicker.firstReachable(among: ordered) else {
                print("⚠️ [TVAuth] No Plex server answered on any address (\(servers.count) servers)")
                return
            }
            _ = try await FlixorCore.shared.connectToPlexServerWithUri(match.server, uri: match.endpoint.uri)
        } catch {
            print("⚠️ [TVAuth] Unable to auto-connect Plex server after auth: \(error)")
        }
    }

    private func qrImage(for string: String) -> UIImage? {
        filter.message = Data(string.utf8)
        if let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 10, y: 10)) {
            if let cg = context.createCGImage(output, from: output.extent) {
                return UIImage(cgImage: cg)
            }
        }
        return nil
    }
}
