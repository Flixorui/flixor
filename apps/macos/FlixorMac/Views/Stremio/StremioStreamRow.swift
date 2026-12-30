//
//  StremioStreamRow.swift
//  FlixorMac
//

import SwiftUI

/// A source Flixor can't play itself: what it is, and Open in Browser when it's a web or YouTube link.
struct StremioStreamRow: View {
    let stream: StremioPlayableStream
    let addonName: String
    @State private var hovering = false

    /// The page to open in the browser; http and https only.
    static func link(of stream: StremioPlayableStream) -> URL? {
        switch stream.sourceType {
        case .externalUrl:
            guard let url = stream.externalUrl.flatMap(URL.init(string:)), url.host != nil,
                  ["http", "https"].contains(url.scheme?.lowercased()) else { return nil }
            return url
        case .ytId:
            guard let id = stream.ytId, !id.isEmpty else { return nil }
            var page = URLComponents(string: "https://www.youtube.com/watch")
            page?.queryItems = [URLQueryItem(name: "v", value: id)]
            return page?.url
        default:
            return nil
        }
    }

    private var rowTitle: String {
        stream.title ?? stream.name ?? stream.description ?? String(localized: "Unnamed Stream")
    }

    var body: some View {
        let link = Self.link(of: stream)
        Button {
            if let link { NSWorkspace.shared.open(link) }
        } label: {
            VStack(alignment: .leading, spacing: DS.Space.s10) {
                HStack(alignment: .top, spacing: DS.Space.s12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(rowTitle)
                            .font(.flixor(.body, weight: .semibold))
                            .foregroundStyle(link != nil ? .white : .secondary)
                            .multilineTextAlignment(.leading)

                        Text(addonName)
                            .font(.flixor(.caption))
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if link != nil {
                        Label("Open in Browser", systemImage: "arrow.up.right.square")
                            .font(.flixor(.caption, weight: .semibold))
                            .foregroundStyle(hovering ? .white : .secondary)
                    }
                }

                HStack(spacing: DS.Space.s8) {
                    if let quality = stream.quality, !quality.isEmpty {
                        badge(quality.uppercased(), color: .blue)
                    }
                    if let size = stream.size, size > 0 {
                        badge(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file), color: .white.opacity(0.7), background: Color.white.opacity(0.06))
                    }
                    if stream.behaviorHints?.cached == true {
                        badge(String(localized: "Cached"), color: .green)
                    }
                    if stream.isDebrid == true {
                        badge(String(localized: "Debrid"), color: .mint)
                    }
                    let subtitleCount = stream.subtitles?.count ?? 0
                    if subtitleCount > 0 {
                        badge(String(localized: "\(subtitleCount) Subs"), color: .purple)
                    }
                }

                if link == nil, let disabledReason = stream.disabledReason {
                    Text(disabledReason)
                        .font(.flixor(.caption))
                        .foregroundStyle(.orange)
                }
            }
            .padding(DS.Space.s14)
            .background(
                RoundedRectangle(cornerRadius: DS.Radius.r14, style: .continuous)
                    .fill(Color.white.opacity(link == nil ? 0.03 : hovering ? 0.08 : 0.05))
            )
            .overlay(
                RoundedRectangle(cornerRadius: DS.Radius.r14, style: .continuous)
                    .stroke(link != nil ? Color.white.opacity(0.08) : Color.orange.opacity(0.14), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(link == nil)
        .onHover { hovering = $0 }
        .help(link?.host.map { String(localized: "Open \($0) in your browser") } ?? "")
    }

    private func badge(_ title: String, color: Color, background: Color? = nil) -> some View {
        Text(title)
            .font(.flixor(.micro, weight: .semibold))
            .padding(.horizontal, DS.Space.s8)
            .padding(.vertical, DS.Space.s4)
            .foregroundStyle(color)
            .background(
                Capsule()
                    .fill(background ?? color.opacity(0.14))
            )
    }
}
