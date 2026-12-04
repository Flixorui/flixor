//
//  StageShellView.swift
//  FlixorTV
//
//  The single focusable surface for the new UI, the floating glass top bar,
//  and the covers for screens that still use the old views.
//

import FlixorKit
import SwiftUI

struct StageShellView: View {
    @StateObject private var shell: StageShell

    init(homeViewModel: TVHomeViewModel, libraryViewModel: TVLibraryViewModel, myListViewModel: TVMyListViewModel, searchViewModel: TVSearchViewModel) {
        _shell = StateObject(wrappedValue: StageShell(homeViewModel: homeViewModel, libraryViewModel: libraryViewModel, myListViewModel: myListViewModel, searchViewModel: searchViewModel))
    }

    var body: some View {
        StageShellContent(shell: shell, navigator: shell.navigator)
            .flixorAppearance()
    }
}

private struct StageShellContent: View {
    @ObservedObject var shell: StageShell
    @ObservedObject var navigator: StageNavigator
    @EnvironmentObject private var profileSettings: TVProfileSettings
    @EnvironmentObject private var watchlistController: TVWatchlistController
    @EnvironmentObject private var appState: AppState
    @EnvironmentObject private var session: SessionManager

    var body: some View {
        Button(action: { shell.select() }) {
            ZStack(alignment: .top) {
                // Home stays alive under the other tabs so it comes back as it was left.
                StageHomeView(controller: shell.home)
                    .opacity(shell.selected == .home ? 1 : 0)
                if shell.selected == .library {
                    StageLibraryView(controller: shell.library)
                        .transition(.opacity)
                }
                if shell.selected == .search {
                    StageSearchView(controller: shell.search)
                        .transition(.opacity)
                }
                if shell.selected == .newPopular {
                    StageHomeView(controller: shell.newPopular)
                        .transition(.opacity)
                }
                if shell.selected == .myList {
                    StageMyListView(controller: shell.myList)
                        .transition(.opacity)
                }
                StageTopBar(shell: shell)
                ForEach(navigator.stack) { pushed in
                    pushed.view
                        .transition(.opacity.combined(with: .scale(scale: 1.03)))
                }
                if let overlay = navigator.overlay {
                    overlay.view.transition(.opacity)
                }
                toast
            }
            .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
        }
        .buttonStyle(StageSurfaceStyle())
        .accessibilityIdentifier("stage.surface")
        .accessibilityValue(shell.focusDescription)
        .onMoveCommand { direction in
            if let direction = RemoteDirection(direction) { shell.move(direction) }
        }
        .onPlayPauseCommand { shell.playPause() }
        .onExitCommand(perform: shell.canGoBack ? { shell.back() } : nil)
        .ignoresSafeArea()
        .onAppear {
            shell.configureBar(showsNewPopular: showsNewPopular, showsProfiles: session.hasMultipleProfiles)
            shell.settings.startLinking = { [weak appState] in appState?.startLinking() }
            shell.home.activate()
            // My List loads up front so every title knows whether it is on the list.
            Task { await shell.myList.viewModel.load() }
            #if DEBUG
            // For checking the profile picker on an account with a single profile.
            if ProcessInfo.processInfo.arguments.contains("-stageProfiles") { shell.openProfiles() }
            // For going straight to Live TV in the UI tests.
            if ProcessInfo.processInfo.arguments.contains("-stageLiveTV") { shell.openLiveTV() }
            // For opening the player on a stand-in source in the UI tests (Stage/Player).
            shell.navigator.openPlayerForUITestsIfAsked()
            // Straight to the Upcoming page and the physical collection (worker details).
            if ProcessInfo.processInfo.arguments.contains("-stageUpcoming") { shell.navigator.openUpcoming() }
            if ProcessInfo.processInfo.arguments.contains("-stagePhysical") { shell.navigator.openPhysicalCollection() }
            #endif
            shell.openLiveTVOnLaunchIfWanted()
            // Top Shelf deep links (Stage/TopShelf/StageTopShelfLinks.swift).
            StageTopShelfLinks.shared.attach(shell)
        }
        .onChange(of: showsNewPopular) { _, shows in shell.configureBar(showsNewPopular: shows, showsProfiles: session.hasMultipleProfiles) }
        .onChange(of: session.hasMultipleProfiles) { _, shows in shell.configureBar(showsNewPopular: showsNewPopular, showsProfiles: shows) }
        .onChange(of: navigator.isCovered) { _, covered in shell.coverChanged(isCovered: covered) }
        .onChange(of: navigator.hasCover) { _, covered in shell.coverChanged(hasCover: covered) }
        .fullScreenCover(item: $navigator.legacyDetails) { item in
            TVDetailsView(item: item)
        }
        .fullScreenCover(item: $navigator.trailer) { trailer in
            StageTrailerScreen(trailer: trailer, onClose: { navigator.trailer = nil })
                .flixorAppearance()
        }
        .fullScreenCover(item: $navigator.textEntry) { request in
            StageTextEntryView(request: request, onClose: { navigator.textEntry = nil })
                .flixorAppearance()
        }
    }

    private var showsNewPopular: Bool {
        profileSettings.showNewPopularTab && !profileSettings.discoveryDisabled
    }

    @ViewBuilder private var toast: some View {
        if let message = navigator.toast {
            Text(message)
                .font(.stage(24, .semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 30)
                .frame(height: 60)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay(Capsule().strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
                .padding(.top, 130)
                .transition(.opacity.combined(with: .offset(y: -30)))
        }
    }
}

/// The root surface draws nothing of its own: no system focus halo, no press state.
private struct StageSurfaceStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

// MARK: - Top bar

/// The Mac's floating bar at TV scale: a glass capsule of tabs, the selected
/// tab on a soft accent pill with a glow, focus as a white pill that slides
/// between tabs.
struct StageTopBar: View {
    @ObservedObject var shell: StageShell
    @Environment(\.flixorTheme) private var theme
    @Namespace private var pills
    /// Settings > Navigation > Bar Style and Glass Glow.
    @ObservedObject private var barStyle = StageBarStyle.shared

    var body: some View {
        ZStack(alignment: .top) {
            HStack {
                Text("FLIXOR")
                    .font(.stage(40, .black))
                    .tracking(-1.5)
                    .foregroundStyle(theme.brand)
                    .shadow(color: .black.opacity(0.5), radius: 20, x: 0, y: 2)
                Spacer()
                HStack(spacing: 16) {
                    ForEach(shell.items.filter { !$0.isTab }) { item in
                        roundButton(item)
                    }
                }
            }
            .frame(height: 76)
            .padding(.horizontal, StageMetrics.gutter)

            capsule
        }
        .padding(.top, 36)
        .offset(y: shell.barHidden ? -130 : 0)
        .opacity(shell.barHidden ? 0 : 1)
        .animation(StageMotion.settle, value: shell.barHidden)
    }

    private var capsule: some View {
        HStack(spacing: 4) {
            ForEach(shell.items.filter(\.isTab)) { item in
                tab(item)
            }
        }
        .padding(8)
        .frame(height: 76)
        .background { glass }
        .shadow(color: .black.opacity(0.35), radius: 20, x: 0, y: 18)
    }

    @ViewBuilder private var glass: some View {
        if #available(tvOS 26.0, *) {
            Color.clear.glassEffect(.regular, in: Capsule())
        } else {
            Capsule()
                .fill(.ultraThinMaterial)
                .overlay(Capsule().fill(Color(hex: 0x1C1C1E).opacity(0.30)))
                .overlay(
                    Capsule().strokeBorder(
                        LinearGradient(colors: [Color.white.opacity(0.16), Color.white.opacity(0.04)], startPoint: .top, endPoint: .bottom),
                        lineWidth: 1
                    )
                )
        }
    }

    private func tab(_ item: StageShell.BarItem) -> some View {
        let focused = shell.focusedBarItem == item
        let selected = shell.selected == item
        return HStack(spacing: 12) {
            Image(systemName: item.systemImage).font(.stage(24, .semibold))
            if item.showsTitle, barStyle.showsLabels(barFocused: shell.barFocused) {
                Text(item.title).font(focused || selected ? StageType.tabSelected : StageType.tab)
            }
        }
        .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (selected ? theme.textPrimary : theme.textSecondary))
        .padding(.horizontal, 28)
        .frame(height: 60)
        .background {
            ZStack {
                if selected {
                    Capsule()
                        .fill(theme.accent.opacity(0.24))
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                        .shadow(color: theme.accent.opacity(barStyle.glowEnabled ? 0.55 : 0), radius: 13)
                        .matchedGeometryEffect(id: "selected", in: pills)
                }
                if focused {
                    Capsule()
                        .fill(Color.white.opacity(0.96))
                        .shadow(color: .black.opacity(0.4), radius: 15, x: 0, y: 10)
                        .scaleEffect(1.05)
                        .matchedGeometryEffect(id: "focus", in: pills)
                }
            }
        }
        .edgeNudge(shell.nudge, active: focused)
        .animation(.easeInOut(duration: 0.22), value: focused)
    }

    private func roundButton(_ item: StageShell.BarItem) -> some View {
        let focused = shell.focusedBarItem == item
        return Image(systemName: item.systemImage)
            .font(.stage(26, .semibold))
            .foregroundStyle(focused ? Color(hex: 0x0A0A0A) : (item == .ask ? stageAskTint : theme.textSecondary))
            .frame(width: 60, height: 60)
            .background {
                if focused {
                    Circle().fill(item == .ask ? stageAskTint : Color.white)
                } else if #available(tvOS 26.0, *) {
                    Color.clear.glassEffect(.regular, in: Circle())
                } else {
                    Circle().fill(.ultraThinMaterial)
                }
            }
            .scaleEffect(focused ? 1.14 : 1)
            .overlay(alignment: .topTrailing) { if item == .ask { StageAskBadge() } }
            .edgeNudge(shell.nudge, active: focused)
            .animation(StageMotion.focusSpring, value: focused)
    }
}
