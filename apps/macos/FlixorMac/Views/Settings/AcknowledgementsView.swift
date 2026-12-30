//
//  AcknowledgementsView.swift
//  FlixorMac
//
//  Settings > About > Acknowledgements: the open-source components in the app,
//  their licences, and the full text of each. The players' texts ship in the app:
//  AetherEngine-Licences.txt (shared with the Apple TV app) and MPVKit's bundle.
//

import AppKit
import SwiftUI

struct AcknowledgementsSheet: View {
    @Binding var isPresented: Bool
    @State private var opened: Licence?
    @State private var text = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.s8) {
                if opened != nil {
                    Button { opened = nil } label: { Image(systemName: "chevron.left") }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Text("Back"))
                }
                (opened.map { Text(verbatim: $0.name) } ?? Text("Acknowledgements"))
                    .font(.system(size: 15, weight: .semibold))
                Spacer()
                Button("Done") { isPresented = false }
                    .keyboardShortcut(.defaultAction)
            }
            .padding(DS.Space.s16)
            Divider()
            if let opened {
                LicenceText(text: text)
                    .task(id: opened.id) {
                        text = ""
                        text = await Task.detached(priority: .userInitiated) { opened.text() }.value
                    }
            } else {
                list
            }
        }
        .frame(width: 600, height: 520)
        .pureBlackSheetBackground()
    }

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.s16) {
                ForEach(Licence.groups) { group in
                    SettingsSectionHeader(title: group.title)
                    SettingsGroupCard {
                        ForEach(group.licences) { licence in
                            row(licence, isLast: licence.id == group.licences.last?.id)
                        }
                    }
                    if let note = group.note { SettingsFootnote(note) }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(DS.Space.s16)
        }
    }

    private func row(_ licence: Licence, isLast: Bool) -> some View {
        Button { opened = licence } label: {
            SettingsRow(title: .verbatim(licence.name), subtitle: .verbatim(licence.notice), showChevron: true, showDivider: !isLast) {
                Text(verbatim: licence.licence)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Some texts are far too long for a SwiftUI Text; this only lays out what is on screen.
private struct LicenceText: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        scroll.drawsBackground = false
        guard let view = scroll.documentView as? NSTextView else { return scroll }
        view.isEditable = false
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
        view.textColor = .secondaryLabelColor
        view.textContainerInset = NSSize(width: 12, height: 12)
        view.layoutManager?.allowsNonContiguousLayout = true
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView, view.string != text else { return }
        view.string = text
        view.scroll(.zero)
    }
}

// MARK: - Components

struct Licence: Identifiable {
    /// Where the full text is.
    enum Source {
        /// Sections of AetherEngine-Licences.txt whose heading starts with one of these; all of it when empty.
        case aether([String])
        /// A folder of MPVKit's licences.
        case mpv(String)
        case mit(copyright: String)
    }

    struct Group: Identifiable {
        let id: String
        let title: LocalizedStringKey
        var note: LocalizedStringKey?
        let licences: [Licence]
    }

    let name: String
    let notice: String
    let licence: String
    let source: Source

    var id: String { "\(source)\(name)" }

    init(_ name: String, _ notice: String, _ licence: String, _ source: Source) {
        (self.name, self.notice, self.licence, self.source) = (name, notice, licence, source)
    }

    /// Reads files: not for the main thread.
    func text() -> String {
        switch source {
        case .aether(let headings): Self.aetherText(headings)
        case .mpv(let folder): Self.mpvText(folder)
        case .mit(let copyright): "MIT License\n\n\(copyright)\n\n\(Self.mitTerms)"
        }
    }

    static let groups = [
        Group(
            id: "aether", title: "AetherEngine Player",
            note: "AetherEngine © Vincent Herbst, LGPL-3.0 with an App Store exception. This build includes AetherEngine's optional components (TrueHD Atmos and DTS:X height rendering, Dolby Vision Profile 5 stills, and Dolby Vision Profile 7 curve fold and dual-layer composition), which may be subject to third-party patent licensing.",
            licences: [
                Licence("AetherEngine 7.87.0", "github.com/superuser404notfound/AetherEngine", "LGPL-3.0", .aether(["AetherEngine/LICENSE"])),
                Licence("FFmpeg 9.1 (FFmpegBuild 4.4.0)", "github.com/superuser404notfound/FFmpegBuild", "LGPL-2.1+", .aether(["LICENSES/README", "LICENSES/LGPL-2.1"])),
                Licence("dav1d", "© 2018-2019 VideoLAN and dav1d authors", "BSD-2-Clause", .aether(["LICENSES/dav1d"])),
                Licence("zimg", "Sekrit-Twc and contributors", "WTFPL", .aether(["LICENSES/zimg"])),
                Licence("libzvbi", "Teletext decoding · ure.c under MIT", "LGPL-2.0+", .aether(["LICENSES/README", "LICENSES/libzvbi", "LICENSES/LGPL-2.1"])),
                Licence("libdovi (dovi_tool) 2.3.0", "© quietvoid and contributors", "MIT", .aether(["LibDovi/"])),
                Licence("LibTrueHD 3.3.0", "© Quick104, Vincent Herbst · truehd and oamd crates © Rainbaby and the truehdd contributors", "MIT, Apache-2.0", .aether(["LibTrueHD/"])),
                Licence("Anime4K", "© 2019-2021 bloc97", "MIT", .aether(["Anime4K"])),
                Licence("All AetherEngine licences", "The complete notices file", "", .aether([])),
            ]
        ),
        Group(
            id: "mpv", title: "MPV Player",
            note: "Built by github.com/edde746/mpv-build, where its source and build scripts are. As built, mpv and FFmpeg are under the GPL.",
            licences: [
                Licence("mpv 0.41.0", "github.com/mpv-player/mpv", "GPL-2.0+", .mpv("mpv")),
                Licence("FFmpeg 8.0.1", "github.com/FFmpeg/FFmpeg", "GPL-3.0+", .mpv("ffmpeg")),
                Licence("libplacebo", "Video rendering", "LGPL-2.1+", .mpv("libplacebo")),
                Licence("MoltenVK 1.4.1", "Vulkan on Metal", "Apache-2.0", .mpv("vulkan")),
                Licence("Shaderc", "© The Shaderc Authors", "Apache-2.0", .mpv("libshaderc")),
                Licence("libass 0.17.5", "© 2006-2016 libass contributors", "ISC", .mpv("libass")),
                Licence("FreeType", "© The FreeType Project", "FTL", .mpv("libfreetype")),
                Licence("HarfBuzz", "© Google, Inc. and others", "MIT", .mpv("libharfbuzz")),
                Licence("FriBidi", "Right-to-left text", "LGPL-2.1+", .mpv("libfribidi")),
                Licence("libunibreak", "© Wu Yongwei, Tom Hacohen and others", "Zlib", .mpv("libunibreak")),
                Licence("uchardet", "Text encoding detection", "MPL-1.1", .mpv("libuchardet")),
                Licence("dav1d 1.5.3", "© 2018-2025 VideoLAN and dav1d authors", "BSD-2-Clause", .mpv("libdav1d")),
                Licence("uavs3d", "© Peking University Shenzhen Graduate School and others", "BSD", .mpv("libuavs3d")),
                Licence("libdovi (dovi_tool) 3.3.2", "© 2025 quietvoid", "MIT", .mpv("libdovi")),
                Licence("libbluray 1.4.0", "Blu-ray disc playback", "LGPL-2.1+", .mpv("libbluray")),
                Licence("Little CMS 2.17", "© 2023 Marti Maria Saguer", "MIT", .mpv("lcms2")),
                Licence("LuaJIT 2.1", "© 2005-2025 Mike Pall", "MIT", .mpv("libluajit")),
                Licence("OpenSSL 3.3.5", "Secure connections", "Apache-2.0", .mpv("openssl")),
                Licence("spatialaudiobridge 2.0.0", "Spatial audio", "Apache-2.0", .mpv("spatialaudiobridge")),
                Licence("Rust Standard Library", "Used by libdovi", "MIT, Apache-2.0", .mpv("rust-std")),
            ]
        ),
        Group(
            id: "app", title: "App",
            licences: [
                Licence("Phosphor Icons", "© 2023 Phosphor Icons · navigation icons", "MIT", .mit(copyright: "Copyright (c) 2023 Phosphor Icons")),
                Licence("Heroicons", "© Tailwind Labs, Inc. · navigation icons", "MIT", .mit(copyright: "Copyright (c) Tailwind Labs, Inc.")),
                Licence("YouTubePlayerKit 2.0.5", "© 2025 Sven Tiigi · trailers", "MIT", .mit(copyright: "Copyright (c) 2025 Sven Tiigi")),
            ]
        ),
    ]

    // MARK: Full texts

    private static func aetherText(_ headings: [String]) -> String {
        guard let url = Bundle.main.url(forResource: "AetherEngine-Licences", withExtension: "txt"),
              let whole = try? String(contentsOf: url, encoding: .utf8) else { return "" }
        guard !headings.isEmpty else { return whole }
        // Sections start with "----- name -----".
        return whole.components(separatedBy: "\n----- ").dropFirst()
            .filter { section in headings.contains { section.hasPrefix($0) } }
            .map { "----- " + $0 }
            .joined(separator: "\n")
    }

    private static func mpvText(_ folder: String) -> String {
        guard let kit = Bundle.main.url(forResource: "MPVKit__MPVKit", withExtension: "bundle"),
              let root = Bundle(url: kit)?.resourceURL?.appendingPathComponent("licenses/\(folder)"),
              let names = try? FileManager.default.subpathsOfDirectory(atPath: root.path) else { return "" }
        return names.sorted().compactMap { name in
            // Folders don't read as text.
            guard var text = try? String(contentsOf: root.appendingPathComponent(name), encoding: .utf8) else { return nil }
            if name.hasSuffix(".html") {
                text = text.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                for (entity, character) in [("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"), ("&amp;", "&")] {
                    text = text.replacingOccurrences(of: entity, with: character)
                }
            }
            return "----- \(name) -----\n\n\(text)"
        }
        .joined(separator: "\n\n")
    }

    private static let mitTerms = """
    Permission is hereby granted, free of charge, to any person obtaining a copy
    of this software and associated documentation files (the "Software"), to deal
    in the Software without restriction, including without limitation the rights
    to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
    copies of the Software, and to permit persons to whom the Software is
    furnished to do so, subject to the following conditions:

    The above copyright notice and this permission notice shall be included in all
    copies or substantial portions of the Software.

    THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
    IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
    FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
    AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
    LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
    OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
    SOFTWARE.
    """
}
