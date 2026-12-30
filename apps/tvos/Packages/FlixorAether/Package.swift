// swift-tools-version: 6.1
//
// FlixorAether: AetherEngine for the Apple TV and Mac apps, built as a dynamic framework.
//
// The apps also link MPVKit, whose FFmpeg is a set of static libraries inside
// the app executable. AetherEngine linked statically into the same executable
// would bind its FFmpeg calls to mpv's copy (AetherEngine docs/installation.md,
// "Holding a second player beside the engine"). Linked into this dynamic
// framework instead, its calls resolve to its own AetherLib* frameworks.
//
// The engine is pinned to an exact release. All five optional components are
// on (installation.md "Optional components"): TrueHD Atmos and DTS:X height
// rendering, Dolby Vision Profile 5 stills, the Profile 7 FEL curve fold, and
// the Profile 7 dual-layer composer (chosen by the user knowing the docs advise
// against it for distributed apps). The docs say these components may be
// subject to third-party patent licensing; Settings > About > Open-Source
// Licences carries that notice. TrueHDObjectAudio links LibTrueHD (MIT and
// Apache-2.0, texts in AetherEngine-Licences.txt).

import PackageDescription

let package = Package(
    name: "FlixorAether",
    platforms: [.tvOS(.v18), .iOS(.v18), .macOS("14.4")],
    products: [
        .library(name: "FlixorAether", type: .dynamic, targets: ["FlixorAether"]),
    ],
    dependencies: [
        .package(
            url: "https://github.com/superuser404notfound/AetherEngine", exact: "7.87.0",
            traits: ["TrueHDObjectAudio", "DTSXObjectAudio", "DolbyVisionStillReshaping", "DolbyVisionFelCurves", "DualLayerDolbyVision"]
        ),
        // The engine's own FFmpeg, for ForwardFrameReader (Mac). The same requirement as the engine's.
        .package(url: "https://github.com/superuser404notfound/FFmpegBuild", .upToNextMinor(from: "4.4.0")),
    ],
    targets: [
        .target(
            name: "FlixorAether",
            dependencies: [
                .product(name: "AetherEngine", package: "AetherEngine"),
                .product(name: "AetherFFmpegBuild", package: "FFmpegBuild", condition: .when(platforms: [.macOS])),
            ]
        ),
    ]
)
