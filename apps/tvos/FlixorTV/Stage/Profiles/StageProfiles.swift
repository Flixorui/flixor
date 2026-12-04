//
//  StageProfiles.swift
//  FlixorTV
//
//  "Who's Watching?": the Plex Home profiles, as on the Mac. A protected
//  profile asks for its PIN on a row of digits.
//

import Combine
import FlixorKit
import SwiftUI

@MainActor
final class StageProfilesController: ObservableObject, StageScreen, StageDescribing {
    static let pinKeys: [String] = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "0", "delete"]

    weak var navigator: StageNavigator?
    /// Reloads everything that depends on who is watching (set by the shell).
    var onSwitched: (() async -> Void)?

    @Published private(set) var users: [PlexHomeUser] = []
    @Published private(set) var index = 0
    @Published private(set) var isLoading = true
    @Published private(set) var isSwitching = false
    @Published private(set) var message: String?
    /// The profile whose PIN is being entered.
    @Published private(set) var pinUser: PlexHomeUser?
    @Published private(set) var pin = ""
    @Published private(set) var pinKeyIndex = 0
    @Published private(set) var nudge: EdgeNudge?
    private var nudgeToken = 0

    var focusPlace: String {
        pinUser != nil ? "profiles.pin.\(pinKeyIndex)" : "profiles.\(index)"
    }

    func isActive(_ user: PlexHomeUser) -> Bool {
        if let active = FlixorCore.shared.currentProfile { return active.uuid == user.uuid }
        return user.admin
    }

    func avatarURL(_ user: PlexHomeUser) -> URL? {
        user.thumb.flatMap(URL.init(string:))
    }

    // MARK: StageScreen

    func activate() {
        Task {
            do {
                users = try await FlixorCore.shared.getHomeUsers()
                index = users.firstIndex(where: isActive) ?? 0
                message = users.isEmpty ? "No profiles found" : nil
            } catch {
                message = "Couldn't load profiles: \(error.localizedDescription)"
            }
            isLoading = false
        }
    }

    func move(_ direction: RemoteDirection) -> MoveOutcome {
        guard direction.isHorizontal, !isSwitching else { return edge(direction) }
        if pinUser != nil {
            let next = pinKeyIndex + direction.step
            guard Self.pinKeys.indices.contains(next) else { return edge(direction) }
            withAnimation(StageMotion.focusSpring) { pinKeyIndex = next }
            return .handled
        }
        let next = index + direction.step
        guard users.indices.contains(next) else { return edge(direction) }
        withAnimation(StageMotion.focusSpring) { index = next }
        return .handled
    }

    func select() {
        guard !isSwitching else { return }
        if let user = pinUser {
            let key = Self.pinKeys[pinKeyIndex]
            if key == "delete" {
                if !pin.isEmpty { pin.removeLast() }
            } else if pin.count < 4 {
                pin.append(key)
                if pin.count == 4 { switchTo(user, pin: pin) }
            }
            return
        }
        guard users.indices.contains(index) else { return }
        let user = users[index]
        if isActive(user) {
            navigator?.pop()
        } else if user.protected {
            message = nil
            pin = ""
            pinKeyIndex = 0
            withAnimation(StageMotion.settle) { pinUser = user }
        } else {
            switchTo(user, pin: nil)
        }
    }

    func back() -> Bool {
        guard pinUser != nil else { return false }
        withAnimation(StageMotion.settle) { pinUser = nil }
        pin = ""
        return true
    }

    private func switchTo(_ user: PlexHomeUser, pin: String?) {
        isSwitching = true
        message = "Switching to \(user.title)…"
        Task {
            do {
                if user.admin, FlixorCore.shared.currentProfile != nil {
                    try await FlixorCore.shared.switchToMainAccount()
                } else {
                    try await FlixorCore.shared.switchToProfile(user, pin: pin)
                }
                SessionManager.shared.updateFromFlixorCore()
                await onSwitched?()
                isSwitching = false
                navigator?.showToast("Watching as \(user.title)")
                navigator?.pop()
            } catch {
                isSwitching = false
                self.pin = ""
                if error.localizedDescription.contains("Invalid PIN") {
                    message = "Invalid PIN. Please try again."
                } else {
                    message = error.localizedDescription
                    withAnimation(StageMotion.settle) { pinUser = nil }
                }
            }
        }
    }

    @discardableResult
    private func edge(_ direction: RemoteDirection) -> MoveOutcome {
        nudgeToken += 1
        nudge = EdgeNudge(direction: direction, token: nudgeToken)
        return .edge
    }
}

struct StageProfilesView: View {
    @ObservedObject var controller: StageProfilesController
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        ZStack {
            theme.background
            RadialGradient(colors: [theme.accent.opacity(0.16), .clear], center: .top, startRadius: 0, endRadius: 900)

            VStack(spacing: 0) {
                Text(controller.pinUser == nil ? "Who's Watching?" : "Enter PIN for \(controller.pinUser?.title ?? "")")
                    .font(.stage(64, .heavy))
                    .tracking(-1.5)
                    .foregroundStyle(theme.textPrimary)
                Text(controller.message ?? (controller.pinUser == nil ? "Select a profile to continue" : "This profile is protected"))
                    .font(.stage(26, .medium))
                    .foregroundStyle(controller.message?.contains("Invalid") == true ? theme.accentBright : theme.textSecondary)
                    .padding(.top, 14)
                    .padding(.bottom, 70)

                if controller.pinUser != nil {
                    pinEntry
                } else if controller.isLoading {
                    ProgressView().scaleEffect(1.6).frame(height: 300)
                } else {
                    profiles
                }
            }
            .padding(.bottom, 40)
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
    }

    private var profiles: some View {
        // Up to seven fit at full size; more than that tighten up.
        let count = controller.users.count
        let size: CGFloat = count > 7 ? 150 : 200
        return HStack(alignment: .top, spacing: count > 7 ? 30 : 48) {
            ForEach(Array(controller.users.enumerated()), id: \.element.uuid) { index, user in
                let focused = controller.index == index
                VStack(spacing: 0) {
                    CachedAsyncImage(url: controller.avatarURL(user), contentMode: .fill, showsErrorView: false) {
                        ZStack {
                            LinearGradient(colors: [theme.accent, theme.accent.opacity(0.5)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            Text(String(user.title.prefix(1)).uppercased()).font(.stage(size * 0.42, .heavy)).foregroundStyle(.white)
                        }
                    }
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.2, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: size * 0.2, style: .continuous)
                            .strokeBorder(Color.white.opacity(focused ? 0.95 : 0.12), lineWidth: focused ? 5 : 1.5)
                    )
                    .overlay(alignment: .bottomTrailing) {
                        if user.protected {
                            Image(systemName: "lock.fill")
                                .font(.stage(20, .bold))
                                .foregroundStyle(.white)
                                .frame(width: 44, height: 44)
                                .background(Circle().fill(Color.black.opacity(0.7)))
                                .padding(10)
                        }
                    }
                    .overlay(alignment: .topLeading) {
                        if user.restricted {
                            Text("KIDS")
                                .font(.stage(16, .heavy))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 10)
                                .frame(height: 28)
                                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(Color(hex: 0x30A14E)))
                                .padding(10)
                        }
                    }
                    .scaleEffect(focused ? 1.1 : 1)
                    .shadow(color: .black.opacity(focused ? 0.6 : 0), radius: 30, x: 0, y: 22)

                    Text(user.title)
                        .font(.stage(26, focused ? .bold : .medium))
                        .foregroundStyle(focused ? theme.textPrimary : theme.textSecondary)
                        .lineLimit(1)
                        .padding(.top, 32)
                    if controller.isActive(user) {
                        Text("Watching now").font(.stage(18, .semibold)).foregroundStyle(theme.accentBright).padding(.top, 4)
                    }
                }
                .frame(width: size)
                .opacity(controller.isSwitching && !focused ? 0.35 : 1)
                .edgeNudge(controller.nudge, active: focused)
                .animation(StageMotion.focusSpring, value: focused)
            }
        }
        .frame(height: 320, alignment: .top)
    }

    private var pinEntry: some View {
        VStack(spacing: 60) {
            HStack(spacing: 26) {
                ForEach(0..<4, id: \.self) { index in
                    Circle()
                        .fill(index < controller.pin.count ? Color.white : Color.white.opacity(0.14))
                        .frame(width: 30, height: 30)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.3), lineWidth: 1.5))
                }
            }
            HStack(spacing: 16) {
                ForEach(Array(StageProfilesController.pinKeys.enumerated()), id: \.offset) { index, key in
                    let focused = controller.pinKeyIndex == index
                    Group {
                        if key == "delete" {
                            Image(systemName: "delete.left").font(.stage(30, .semibold))
                        } else {
                            Text(key).font(.stage(38, .bold))
                        }
                    }
                    .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : theme.textPrimary)
                    .frame(width: 96, height: 96)
                    .background(Circle().fill(focused ? Color.white : Color.white.opacity(0.1)))
                    .scaleEffect(focused ? 1.14 : 1)
                    .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 20, x: 0, y: 14)
                    .edgeNudge(controller.nudge, active: focused)
                    .animation(StageMotion.focusSpring, value: focused)
                }
            }
        }
        .frame(height: 320, alignment: .top)
        .opacity(controller.isSwitching ? 0.5 : 1)
    }
}
