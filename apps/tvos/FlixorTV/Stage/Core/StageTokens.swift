//
//  StageTokens.swift
//  FlixorTV
//
//  The TV scale layer over the tokens shared with the Mac app (DS, FlixorTheme,
//  FlixorType): sizes for a 1920 x 1080 point canvas viewed from across a room,
//  and the motion tokens settled in the mockups.
//

import SwiftUI

enum StageMetrics {
    static let screen = CGSize(width: 1920, height: 1080)
    /// Left and right page inset.
    static let gutter: CGFloat = 80
    static let cardGap: CGFloat = 28

    /// While a trailer plays behind them, the title logo and the facts row
    /// (rating, year, length, genres) shrink to these fractions of their size.
    static let quietTitleScale: CGFloat = 0.62
    static let quietFactsScale: CGFloat = 0.84

    /// Medium cards; Settings > Home > Cards scales them (StageCardStyle.swift).
    static var posterSize: CGSize { StageCardMetrics.scaled(CGSize(width: 240, height: 360)) }
    static var landscapeSize: CGSize { StageCardMetrics.scaled(CGSize(width: 420, height: 236)) }
    /// DS.Radius.poster (12) and DS.Radius.card (14) at TV scale, following
    /// the Corner Style setting.
    static var posterRadius: CGFloat { StageCardMetrics.posterRadius }
    static var landscapeRadius: CGFloat { StageCardMetrics.landscapeRadius }

    /// Row title line plus the gap under it.
    static let rowHeaderHeight: CGFloat = 60
    static let rowSpacing: CGFloat = 54
    /// Two caption lines under a landscape card.
    static let captionHeight: CGFloat = 76

    /// Top of the first row while the hero has focus.
    static let heroRowsTop: CGFloat = 800
    /// Top of the focused row once focus is in the rows.
    static let focusRowsTop: CGFloat = 560
    /// How much the backdrop shrinks into the top right corner in rows mode.
    static let compactBackdropScale: CGFloat = 0.74
}

enum StageMotion {
    static let focusScalePoster: CGFloat = 1.08
    static let focusScaleLandscape: CGFloat = 1.06
    static let focusScaleControl: CGFloat = 1.07

    /// Focus scale and anything that lands on an element.
    static let focusSpring: Animation = .spring(response: 0.36, dampingFraction: 0.78)
    /// A row sliding under the fixed focus position.
    static let rowSlide: Animation = .timingCurve(0.2, 0, 0, 1, duration: 0.32)
    /// Moving from one row to the next, and the stage changing size.
    static let rowTravel: Animation = .timingCurve(0.5, 0, 0.1, 1, duration: 0.45)
    /// Large pieces settling into place (hero, panels, bars).
    static let settle: Animation = .timingCurve(0.5, 0, 0.1, 1, duration: 0.55)
    /// Symmetric state swaps.
    static let swap: Animation = .timingCurve(0.8, 0, 0.2, 1, duration: 0.3)
    /// Backdrop crossfades.
    static let stageFade: Animation = .easeInOut(duration: 0.55)
    static let infoOut: Animation = .easeOut(duration: 0.12)
    static let infoIn: Animation = .timingCurve(0.5, 0, 0.1, 1, duration: 0.4)

    /// How long focus rests on a title before its trailer starts.
    static let trailerDwell: TimeInterval = 2.0
    /// How long focus rests on a tab before it switches.
    static let tabDwell: TimeInterval = 0.32
    /// Debounce before the stage follows focus, so fast scrolling does not thrash.
    static let stageFollowDelay: TimeInterval = 0.15
    static let heroRotation: TimeInterval = 9
}

extension Font {
    /// System font at a TV point size.
    static func stage(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        .system(size: size, weight: weight)
    }
}

/// Named TV type sizes (the Mac scale times roughly 1.8).
enum StageType {
    static let rowHeader = Font.stage(32, .bold)
    static let body = Font.stage(26)
    static let meta = Font.stage(25, .semibold)
    static let metaDim = Font.stage(25, .medium)
    static let button = Font.stage(28, .semibold)
    static let tab = Font.stage(25, .medium)
    static let tabSelected = Font.stage(25, .semibold)
    static let caption = Font.stage(23, .semibold)
    static let captionSub = Font.stage(20, .medium)
    static let chip = Font.stage(21, .semibold)
}
