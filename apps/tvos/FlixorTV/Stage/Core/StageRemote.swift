//
//  StageRemote.swift
//  FlixorTV
//
//  The new screens do not hand focus to the system focus engine. One focusable
//  surface at the root receives the remote and forwards each press to the
//  screen on top, which keeps its own focus state. That is what makes the fixed
//  focus position, the focus-driven stage and "Back returns to the same card"
//  exact rather than best-effort.
//

import SwiftUI

enum RemoteDirection {
    case up, down, left, right

    init?(_ direction: MoveCommandDirection) {
        switch direction {
        case .up: self = .up
        case .down: self = .down
        case .left: self = .left
        case .right: self = .right
        @unknown default: return nil
        }
    }

    var isHorizontal: Bool { self == .left || self == .right }
    /// +1 for right and down, -1 for left and up.
    var step: Int { (self == .right || self == .down) ? 1 : -1 }
}

/// What a screen did with a move.
enum MoveOutcome {
    /// Focus moved, or the screen consumed the press.
    case handled
    /// Focus was already at the top and wants to leave upwards (to the top bar).
    case exitUp
    /// Nothing in that direction: the caller plays the edge nudge.
    case edge
}

/// A screen driven by the remote.
@MainActor
protocol StageScreen: AnyObject {
    func move(_ direction: RemoteDirection) -> MoveOutcome
    func select()
    /// True when the screen used the press (stepped back inside itself).
    func back() -> Bool
    func playPause()
    /// The screen became the one receiving the remote.
    func activate()
    func deactivate()
}

/// A screen that sits under the top bar as one of its tabs.
@MainActor
protocol StageTab: StageScreen {
    /// The bar slides away while focus is deep in the tab's content.
    var hidesBar: Bool { get }
    /// The top bar took or gave back the remote.
    func setHasFocus(_ focused: Bool)
    /// Where focus is, for the UI tests ("home.row.2.3").
    var focusPlace: String { get }
}

extension StageScreen {
    func back() -> Bool { false }
    func playPause() {}
    func activate() {}
    func deactivate() {}
}

/// A short nudge played when focus cannot move further in a direction.
struct EdgeNudge: Equatable {
    var direction: RemoteDirection
    var token: Int

    var offset: CGSize {
        switch direction {
        case .left: return CGSize(width: -10, height: 0)
        case .right: return CGSize(width: 10, height: 0)
        case .up: return CGSize(width: 0, height: -10)
        case .down: return CGSize(width: 0, height: 10)
        }
    }
}

/// Plays the edge nudge on the focused element: out and back.
struct EdgeNudgeModifier: ViewModifier {
    let nudge: EdgeNudge?
    let active: Bool
    @State private var offset: CGSize = .zero

    func body(content: Content) -> some View {
        content
            .offset(offset)
            .onChange(of: nudge) { _, new in
                guard active, let new else { return }
                withAnimation(.easeOut(duration: 0.1)) { offset = new.offset }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    withAnimation(.timingCurve(0.2, 0, 0, 1, duration: 0.2)) { offset = .zero }
                }
            }
    }
}

extension View {
    func edgeNudge(_ nudge: EdgeNudge?, active: Bool) -> some View {
        modifier(EdgeNudgeModifier(nudge: nudge, active: active))
    }
}
