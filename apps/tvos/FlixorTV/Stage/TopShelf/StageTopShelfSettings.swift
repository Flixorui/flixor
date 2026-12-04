//
//  StageTopShelfSettings.swift
//  FlixorTV
//
//  Settings > Home > Top Shelf: what the Apple TV Home Screen shows above
//  Flixor when it sits in the top row (Apple TV only; the Mac has no Top Shelf).
//

import Foundation

extension StageSettingsController {
    func topShelfSection() -> StageSettingSection {
        StageSettingSection(
            title: "Top Shelf",
            note: "Shown above Flixor on the Apple TV Home Screen when Flixor is in the top row. Rows: Continue Watching, On Deck, Recently Added and My List.",
            items: [
                stageSettingChoice(
                    "home.topShelf", "Top Shelf", "What you are watching, or Home's featured titles",
                    options: [(TopShelfSnapshot.Style.off, "Off"), (.sections, "Continue Watching Rows"), (.carousel, "Featured Carousel")],
                    current: StageTopShelf.style
                ) { [weak self] in
                    StageTopShelf.style = $0
                    self?.refresh()
                },
            ]
        )
    }
}
