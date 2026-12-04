//
//  StageAetherLicences.swift
//  FlixorTV
//
//  Settings > About > Open-Source Licences: what AetherEngine's
//  docs/licensing.md asks an app to show for the engine and the libraries it
//  brings (the version and source of the engine and of FFmpeg, and the
//  copyright notices of the MIT/BSD parts, LibTrueHD's NOTICE) and the
//  patent note its docs attach to the optional components. The full licence texts ship in the
//  app as AetherEngine-Licences.txt.
//

import Foundation

extension StageSettingsController {
    var openSourceLicencesSection: StageSettingSection {
        func row(_ id: String, _ title: String, _ notice: String, _ licence: String) -> StageSetting {
            StageSetting(id: "about.licence.\(id)", title: title, subtitle: notice, kind: .info(licence))
        }
        return StageSettingSection(
            title: "Open-Source Licences",
            note: "The AetherEngine player uses these components. AetherEngine © Vincent Herbst, LGPL-3.0 with an App Store exception. The full licence texts are included in the app. This build includes AetherEngine's optional components (TrueHD Atmos and DTS:X height rendering, Dolby Vision Profile 5 stills, and Dolby Vision Profile 7 curve fold and dual-layer composition), which may be subject to third-party patent licensing.",
            items: [
                row("aether", "AetherEngine 7.78.0", "github.com/superuser404notfound/AetherEngine", "LGPL-3.0"),
                row("ffmpeg", "FFmpeg 8.1.3 (FFmpegBuild 3.19.3)", "github.com/superuser404notfound/FFmpegBuild", "LGPL-2.1+"),
                row("dav1d", "dav1d", "© 2018-2019 VideoLAN and dav1d authors", "BSD-2-Clause"),
                row("zimg", "zimg", "Sekrit-Twc and contributors", "WTFPL"),
                row("zvbi", "libzvbi", "Teletext decoding · ure.c under MIT", "LGPL-2.0+"),
                row("dovi", "libdovi (dovi_tool)", "© quietvoid and contributors", "MIT"),
                row("truehd", "LibTrueHD 3.2.0", "© Quick104, Vincent Herbst · truehd and oamd crates © Rainbaby and the truehdd contributors", "MIT, Apache-2.0"),
                row("anime4k", "Anime4K", "© 2019-2021 bloc97", "MIT"),
            ]
        )
    }
}
