//
//  StageSourceDetail.swift
//  FlixorTV
//
//  A source from "Alternate Platforms" (one the app cannot play), shown whole:
//  the Mac's StremioStreamRow details (title, addon, badges, the reason) and,
//  when it is a link, a QR code to open it on a phone, since an Apple TV has no
//  browser. Only the link's host is written out: addresses can carry account keys.
//
//  Focus place: `sources.detail` (with `.link` when a QR code is shown).
//

import CoreImage.CIFilterBuiltins
import SwiftUI

enum StageSourceDetail {
    static func title(of stream: StremioPlayableStream) -> String {
        stream.title ?? stream.name ?? stream.description ?? "Unnamed Stream"
    }

    /// The address a phone can open for this source, when it is a web link.
    static func link(of stream: StremioPlayableStream) -> URL? {
        switch stream.sourceType {
        case .externalUrl:
            guard let raw = stream.externalUrl, let url = URL(string: raw),
                  let scheme = url.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return nil }
            return url
        case .ytId:
            guard let id = stream.ytId, !id.isEmpty,
                  let encoded = id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else { return nil }
            return URL(string: "https://www.youtube.com/watch?v=\(encoded)")
        default:
            return nil
        }
    }

    /// "Link", "YouTube video", "Torrent"…: what the source is.
    static func kind(of stream: StremioPlayableStream) -> String {
        switch stream.sourceType {
        case .externalUrl: return "Web link"
        case .ytId: return "YouTube video"
        case .infoHash: return "Torrent"
        case .nzbUrl: return "NZB"
        case .archive: return "Archive"
        case .url: return "Stream"
        case .unknown: return "Unknown source type"
        }
    }
}

/// QR codes for the screens that hand something to a phone.
enum StageQRCode {
    static func image(for text: String) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 16, y: 16)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: image)
    }
}

/// The Mac's StremioStreamRow badges: quality, size, Cached, Debrid, subtitles.
struct StageSourceDetailBadges: View {
    let stream: StremioPlayableStream

    var body: some View {
        HStack(spacing: 8) {
            if let quality = stream.quality, !quality.isEmpty {
                badge(quality.uppercased(), color: Color(red: 0.45, green: 0.66, blue: 1))
            }
            if let size = stream.size, size > 0 {
                badge(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file), color: .white.opacity(0.75), background: Color.white.opacity(0.08))
            }
            if stream.behaviorHints?.cached == true { badge("Cached", color: Color(red: 0.4, green: 0.86, blue: 0.5)) }
            if stream.isDebrid == true { badge("Debrid", color: Color(red: 0.4, green: 0.9, blue: 0.85)) }
            let subtitleCount = stream.subtitles?.count ?? 0
            if subtitleCount > 0 { badge("\(subtitleCount) Subs", color: Color(red: 0.8, green: 0.6, blue: 1)) }
        }
        .fixedSize()
    }

    private func badge(_ title: String, color: Color, background: Color? = nil) -> some View {
        Text(title)
            .font(.stage(16, .semibold))
            .foregroundStyle(color)
            .padding(.horizontal, 12)
            .frame(height: 30)
            .background(Capsule().fill(background ?? color.opacity(0.16)))
    }
}

@MainActor
final class StageSourceDetailController: ObservableObject, StageScreen, StageDescribing {
    weak var navigator: StageNavigator?
    let stream: StremioPlayableStream
    let addonName: String
    let link: URL?
    let qrCode: UIImage?

    init(stream: StremioPlayableStream, addonName: String) {
        self.stream = stream
        self.addonName = addonName
        link = StageSourceDetail.link(of: stream)
        qrCode = link.flatMap { StageQRCode.image(for: $0.absoluteString) }
    }

    var focusPlace: String { qrCode == nil ? "sources.detail" : "sources.detail.link" }

    func move(_ direction: RemoteDirection) -> MoveOutcome { .edge }
    func select() { navigator?.pop() }
}

struct StageSourceDetailView: View {
    @ObservedObject var controller: StageSourceDetailController
    @Environment(\.flixorTheme) private var theme

    var body: some View {
        ZStack {
            theme.background
            LinearGradient(colors: [theme.surface, theme.background], startPoint: .top, endPoint: .center)

            HStack(alignment: .center, spacing: 100) {
                if let image = controller.qrCode {
                    ZStack {
                        RoundedRectangle(cornerRadius: 36, style: .continuous).fill(Color.white)
                        Image(uiImage: image).interpolation(.none).resizable().scaledToFit().padding(34)
                    }
                    .frame(width: 480, height: 480)
                    .shadow(color: .black.opacity(0.5), radius: 40, x: 0, y: 26)
                }
                details
                    .frame(width: controller.qrCode == nil ? 1100 : 880, alignment: .leading)
            }
        }
        .frame(width: StageMetrics.screen.width, height: StageMetrics.screen.height)
    }

    private var details: some View {
        let stream = controller.stream
        return VStack(alignment: .leading, spacing: 0) {
            Text("Alternate Platforms")
                .font(.stage(22, .semibold))
                .tracking(1)
                .textCase(.uppercase)
                .foregroundStyle(theme.textTertiary)
            Text(StageSourceDetail.title(of: stream))
                .font(.stage(40, .bold))
                .foregroundStyle(theme.textPrimary)
                .lineSpacing(4)
                .lineLimit(5)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 14)
            Text("\(controller.addonName) · \(StageSourceDetail.kind(of: stream))")
                .font(.stage(24, .medium))
                .foregroundStyle(theme.textSecondary)
                .padding(.top, 14)
            StageSourceDetailBadges(stream: stream)
                .padding(.top, 18)
            if let reason = stream.disabledReason {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .font(.stage(24, .semibold))
                    .foregroundStyle(theme.warning)
                    .padding(.top, 22)
            }
            if let link = controller.link {
                Text("Scan the code to open it on your phone. Apple TV has no web browser.")
                    .font(.stage(26, .medium))
                    .lineSpacing(5)
                    .foregroundStyle(theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 34)
                Label(link.host ?? "Link", systemImage: "link")
                    .font(.stage(22, .medium))
                    .foregroundStyle(theme.textTertiary)
                    .padding(.top, 12)
            } else {
                Text("Flixor can't play this source on Apple TV. Choose another source from the list.")
                    .font(.stage(24, .medium))
                    .lineSpacing(5)
                    .foregroundStyle(theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 34)
            }
            Text("Press Select or Back to return to the sources.")
                .font(.stage(20, .medium))
                .foregroundStyle(theme.textTertiary)
                .padding(.top, 40)
        }
    }
}

extension StageNavigator {
    /// Opens an "Alternate Platforms" source from the sources page.
    func showSourceDetail(_ stream: StremioPlayableStream, addonName: String) {
        let controller = StageSourceDetailController(stream: stream, addonName: addonName)
        controller.navigator = self
        push(pushed(controller, view: AnyView(StageSourceDetailView(controller: controller))))
    }
}
