//
//  PlexServersView.swift
//  FlixorMac
//
//  Settings > Plex: the account and its servers. Flixor shows what is on every
//  server that is switched on; here is which ones, in which order, and which copy
//  plays when several have the same title.
//

import SwiftUI
import FlixorKit

struct PlexServersView: View {
    @EnvironmentObject private var flixorCore: FlixorCore
    @ObservedObject private var appMode = AppModeStore.shared
    @ObservedObject private var pool = FlixorCore.shared.plexPool
    @StateObject private var authViewModel = PlexAuthViewModel()
    @AppStorage(PlexCopyPreference.defaultsKey) private var copyPreference = PlexCopyPreference.bestQuality.rawValue
    @AppStorage(PlexServerPool.syncKey) private var syncsWatchState = true

    @State private var statusMessage: String?
    @State private var isPerformingAction = false
    @State private var selectedServer: PlexServer?
    @State private var showLogoutConfirmation = false
    @State private var showingServerFlow = false
    @State private var plexUsername: String?
    @State private var plexEmail: String?
    @State private var plexThumb: String?

    private var connectedServers: [PlexServerStatus] { pool.servers.filter(\.isActive) }

    /// The connection sheet's own model of the home server.
    private var homeServer: PlexServer? {
        flixorCore.currentServer.map {
            PlexServer(id: $0.id, name: $0.name, host: flixorCore.currentConnection?.uri, port: nil, protocolName: nil,
                       preferredUri: nil, publicAddress: nil, localAddresses: nil, machineIdentifier: $0.id,
                       isActive: true, owned: $0.owned, presence: $0.presence)
        }
    }

    private var isAuthenticated: Bool {
        flixorCore.isPlexAuthenticated
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s16) {
            // Account Status Section
            accountSection

            // Servers Section
            if isAuthenticated {
                serversSection
                if pool.servers.count > 1 { sameTitleSection }
            }

            // Switching to Stremio-only keeps every setting; signing out resets them.
            if isAuthenticated && !appMode.isStremioOnly {
                modeSection
            }

            if let statusMessage, !statusMessage.isEmpty {
                messageRow(text: statusMessage, style: .success)
            }
        }
        .onAppear {
            Task { await loadPlexUser() }
        }
        .onReceive(authViewModel.$authToken) { token in
            // PIN authorized from Settings - pick a server next.
            if token != nil {
                showingServerFlow = true
            }
        }
        .sheet(isPresented: $showingServerFlow) {
            ServerEndpointFlowView {
                showingServerFlow = false
                appMode.select(.plex)
                Task {
                    SessionManager.shared.updateFromFlixorCore()
                    await loadPlexUser()
                }
            }
            .frame(minWidth: 900, minHeight: 700)
        }
        .sheet(item: $selectedServer) { server in
            ServerConnectionView(server: server, isPresented: Binding(get: { selectedServer != nil }, set: { if !$0 { selectedServer = nil } }))
        }
        .alert(appMode.isStremioOnly ? "Disconnect Plex" : "Sign Out", isPresented: $showLogoutConfirmation) {
            Button("Cancel", role: .cancel) { }
            Button(appMode.isStremioOnly ? "Disconnect" : "Sign Out", role: .destructive) {
                Task { await signOut() }
            }
        } message: {
            Text(appMode.isStremioOnly
                 ? "Disconnect your Plex account? Flixor keeps working as a standalone Stremio app - your addons, watch history and settings are preserved."
                 : "Are you sure you want to sign out of Plex? You'll need to sign in again to access your libraries.")
        }
    }

    // MARK: - Account Section

    private var accountSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.s16) {
            SettingsGroupCard {
                if isAuthenticated {
                    HStack(spacing: DS.Space.s12) {
                        // User avatar or Plex icon
                        ZStack {
                            if let thumbUrl = plexThumb, let url = URL(string: thumbUrl) {
                                AsyncImage(url: url) { image in
                                    image
                                        .resizable()
                                        .aspectRatio(contentMode: .fill)
                                } placeholder: {
                                    Color(hex: "E5A00D")
                                }
                                .frame(width: 32, height: 32)
                                .clipShape(Circle())
                            } else {
                                Circle()
                                    .fill(Color(hex: "E5A00D").gradient)
                                    .frame(width: 32, height: 32)
                                    .overlay(
                                        Text(plexUsername?.prefix(1).uppercased() ?? "P")
                                            .font(.flixor(.title3, weight: .bold))
                                            .foregroundStyle(.white)
                                    )
                            }
                        }

                        VStack(alignment: .leading, spacing: DS.Space.s2) {
                            Text(plexUsername ?? String(localized: "Signed In"))
                                .font(.flixor(.callout, weight: .semibold))
                            if let email = plexEmail {
                                Text(email)
                                    .font(.flixor(.caption))
                                    .foregroundStyle(.secondary)
                            } else if let server = connectedServers.first {
                                Text(connectedServers.count == 1 ? "Connected to \(server.name)"
                                     : "Connected to \(connectedServers.count) of \(pool.servers.count) servers")
                                    .font(.flixor(.caption))
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Spacer()

                        if !flixorCore.isPlexServerConnected {
                            Button("Choose Server") {
                                showingServerFlow = true
                            }
                            .buttonStyle(.settingsPrimary)
                        }

                        Button(appMode.isStremioOnly ? "Disconnect" : "Sign Out") {
                            showLogoutConfirmation = true
                        }
                        .buttonStyle(.settingsDestructive)
                    }
                    .padding(.horizontal, DS.Space.s12)
                    .padding(.vertical, DS.Space.s10)
                } else {
                    HStack(spacing: DS.Space.s12) {
                        Image(systemName: "person.crop.circle.badge.questionmark")
                            .font(.system(size: 24))
                            .foregroundStyle(.secondary)

                        VStack(alignment: .leading, spacing: DS.Space.s2) {
                            Text("Not Connected")
                                .font(.flixor(.callout, weight: .semibold))
                            Text(appMode.isStremioOnly
                                 ? "Optional. Connect Plex to add your own library alongside Stremio."
                                 : "Sign in to access your Plex libraries")
                                .font(.flixor(.caption))
                                .foregroundStyle(.secondary)
                        }

                        Spacer()

                        Button(authViewModel.isAuthenticating ? "Waiting…" : "Connect Plex") {
                            Task { await authViewModel.startAuthentication() }
                        }
                        .buttonStyle(.settingsPrimary)
                        .disabled(authViewModel.isAuthenticating)
                    }
                    .padding(DS.Space.s12)
                }

                if let authError = authViewModel.error, !authError.isEmpty {
                    Divider()
                    Text(authError)
                        .font(.flixor(.caption))
                        .foregroundStyle(SettingsChrome.destructive)
                        .padding(DS.Space.s12)
                }
            }
        }
    }

    // MARK: - Mode Section

    private var modeSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.s16) {
            SettingsSectionHeader(title: "Mode")
            SettingsGroupCard {
                SettingsRow(
                    title: "Use Stremio Only",
                    subtitle: "Disconnect Plex and run Flixor as a Stremio app. Your settings are kept.",
                    showDivider: false
                ) {
                    Button("Switch…") {
                        Task { await switchToStremioOnly() }
                    }
                    .buttonStyle(.settingsSecondary)
                    .disabled(isPerformingAction)
                }
            }
        }
    }

    // MARK: - Servers Section

    private var serversSection: some View {
        VStack(alignment: .leading, spacing: DS.Space.s16) {
            HStack {
                SettingsSectionHeader(title: "Servers")
                Spacer()
                Button(action: { pool.refresh() }) {
                    Label("Refresh", systemImage: "arrow.clockwise")
                        .font(.system(size: 11.5, weight: .medium))
                }
                .buttonStyle(.link)
                .help("Looks for your servers again and reconnects the ones that are offline")
                .disabled(isPerformingAction)
                .padding(.bottom, -DS.Space.s8)
            }

            if pool.servers.isEmpty {
                messageRow(text: String(localized: "No servers found. Use Refresh to try again."), style: .info)
            } else {
                serverList
                if pool.servers.count > 1 {
                    SettingsFootnote("Flixor shows what is on every server that is switched on. A slow server fills in after the others.")
                }
            }
        }
    }

    // MARK: - Server List

    private var serverList: some View {
        SettingsGroupCard {
            ForEach(Array(pool.servers.enumerated()), id: \.element.id) { index, server in
                VStack(spacing: 0) {
                    HStack(spacing: DS.Space.s12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: DS.Radius.r6, style: .continuous)
                                .fill(server.isActive ? Color.blue.gradient : Color.gray.opacity(0.3).gradient)
                                .frame(width: 28, height: 28)
                            Image(systemName: "server.rack")
                                .font(.flixorIcon(DS.Icon.sm, weight: .medium))
                                .foregroundStyle(server.isActive ? .white : .secondary)
                        }

                        VStack(alignment: .leading, spacing: DS.Space.s2) {
                            Text(server.name)
                                .font(.flixor(.callout, weight: .medium))
                            Text(server.localizedStatus)
                                .font(.system(size: 11.5))
                                .foregroundStyle(server.needsAttention ? AnyShapeStyle(Color.orange) : AnyShapeStyle(.secondary))
                                .lineLimit(1)
                                .help(server.address ?? "")
                        }

                        Spacer()

                        HStack(spacing: DS.Space.s8) {
                            if server.isHome, let homeServer {
                                Button(action: { selectedServer = homeServer }) {
                                    Image(systemName: "ellipsis.circle")
                                        .font(.flixorIcon(DS.Icon.md))
                                }
                                .buttonStyle(.plain)
                                .foregroundStyle(.secondary)
                                .help("Choose how Flixor reaches this server")
                                .accessibilityLabel("Connections for \(server.name)")
                                .disabled(isPerformingAction)
                            }
                            if pool.servers.count > 1 {
                                HStack(spacing: DS.Space.s4) {
                                    moveButton(server, by: -1, systemImage: "chevron.up", label: "Move \(server.name) up")
                                        .disabled(index == 0)
                                    moveButton(server, by: 1, systemImage: "chevron.down", label: "Move \(server.name) down")
                                        .disabled(index == pool.servers.count - 1)
                                }
                            }
                            Toggle("", isOn: Binding(
                                get: { server.isEnabled },
                                set: { pool.setEnabled($0, serverId: server.id) }
                            ))
                            .labelsHidden()
                            .accessibilityLabel("Use \(server.name)")
                        }
                    }
                    .padding(.horizontal, DS.Space.s12)
                    .padding(.vertical, DS.Space.s10)

                    if index < pool.servers.count - 1 {
                        Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                            .padding(.leading, 52).padding(.trailing, DS.Space.s12)
                    }
                }
            }
        }
    }

    private func moveButton(_ server: PlexServerStatus, by offset: Int, systemImage: String, label: LocalizedStringKey) -> some View {
        Button {
            var ids = pool.servers.map(\.id)
            guard let from = ids.firstIndex(of: server.id), ids.indices.contains(from + offset) else { return }
            ids.swapAt(from, from + offset)
            withAnimation(DS.Motion.standard) { pool.setOrder(ids) }
        } label: {
            Image(systemName: systemImage).font(.flixorIcon(DS.Icon.xs, weight: .semibold)).frame(width: 22, height: 22)
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }

    // MARK: - The Same Title on Several Servers

    private var sameTitleSection: some View {
        let isBestQuality = copyPreference != PlexCopyPreference.serverOrder.rawValue
        return VStack(alignment: .leading, spacing: DS.Space.s16) {
            SettingsSectionHeader(title: "The Same Title on Several Servers")
            SettingsGroupCard {
                SettingsRow(
                    title: "Preferred Copy",
                    subtitle: isBestQuality ? "The best picture plays; a relayed server comes last" : "The first server in your order that has the title plays"
                ) {
                    Picker("", selection: $copyPreference) {
                        Text("Best Quality").tag(PlexCopyPreference.bestQuality.rawValue)
                        Text("Server Order").tag(PlexCopyPreference.serverOrder.rawValue)
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .fixedSize()
                }
                if pool.hasCustomOrder {
                    SettingsRow(
                        title: "Server Order",
                        subtitle: isBestQuality ? "Decides between copies of the same quality" : "Decides which copy plays"
                    ) {
                        Button("Reset Order") { withAnimation(DS.Motion.standard) { pool.resetOrder() } }
                            .buttonStyle(.settingsSecondary)
                    }
                }
                SettingsRow(
                    title: "Sync Watch State Across Servers",
                    subtitle: "Watched, unwatched and where you stopped are copied to every server that has the title",
                    showDivider: false
                ) {
                    Toggle("", isOn: $syncsWatchState).labelsHidden()
                }
            }
            SettingsFootnote("Move servers up or down in the list above to set their order.")
        }
    }

    // MARK: - Messages

    private enum MessageStyle { case error, success, info }

    private func messageRow(text: String, style: MessageStyle) -> some View {
        HStack(alignment: .center, spacing: DS.Space.s8) {
            Image(systemName: icon(for: style))
            Text(text)
        }
        .font(.footnote)
        .padding(DS.Space.s10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background(for: style))
        .clipShape(RoundedRectangle(cornerRadius: DS.Radius.r8, style: .continuous))
    }

    private func icon(for style: MessageStyle) -> String {
        switch style {
        case .error: return "exclamationmark.triangle.fill"
        case .success: return "checkmark.circle.fill"
        case .info: return "info.circle.fill"
        }
    }

    private func background(for style: MessageStyle) -> Color {
        switch style {
        case .error: return Color.red.opacity(0.12)
        case .success: return Color.green.opacity(0.12)
        case .info: return Color.gray.opacity(0.12)
        }
    }

    // MARK: - Actions

    @MainActor
    private func signOut() async {
        isPerformingAction = true
        statusMessage = appMode.isStremioOnly ? String(localized: "Disconnecting...") : String(localized: "Signing out...")

        if appMode.isStremioOnly {
            // Keep the app usable standalone; don't reset settings or bounce to the chooser.
            await SessionManager.shared.disconnectPlex()
        } else {
            await SessionManager.shared.logout()
        }
        plexUsername = nil
        plexEmail = nil
        plexThumb = nil
        statusMessage = nil

        isPerformingAction = false
    }

    @MainActor
    private func switchToStremioOnly() async {
        isPerformingAction = true
        statusMessage = String(localized: "Switching to Stremio only...")

        await SessionManager.shared.disconnectPlex()
        plexUsername = nil
        plexEmail = nil
        plexThumb = nil
        statusMessage = nil

        isPerformingAction = false
    }

    @MainActor
    private func loadPlexUser() async {
        guard let token = FlixorCore.shared.plexToken else { return }

        do {
            let user = try await FlixorCore.shared.plexAuth.getUser(token: token)
            plexUsername = user.username
            plexEmail = user.email
            plexThumb = user.thumb
        } catch {
            print("⚠️ [Settings] Failed to load Plex user: \(error)")
        }
    }
}

private extension PlexServerStatus {
    var needsAttention: Bool { isEnabled && (state == .offline || state == .needsSignIn) }

    /// Whose server it is, how it is reached and how fast it answers.
    var localizedStatus: String {
        var parts = [owned ? String(localized: "Your server") : String(localized: "Shared with you")]
        switch state {
        case .off: parts.append(String(localized: "Off"))
        case .connecting: parts.append(String(localized: "Connecting…"))
        case .offline: parts.append(String(localized: "Offline, trying again"))
        case .needsSignIn: parts.append(String(localized: "Access refused, sign in to Plex again"))
        case .ready:
            switch route {
            case .local?: parts.append(String(localized: "Local network"))
            case .remote?: parts.append(String(localized: "Remote"))
            case .relay?: parts.append(String(localized: "Plex relay"))
            case nil: break
            }
            if let responseTime { parts.append(String(format: "%.0f ms", responseTime * 1000)) }
            if isSlow { parts.append(String(localized: "Slow")) }
        }
        return parts.joined(separator: " · ")
    }
}
