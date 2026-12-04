//
//  StageStremioSpeech.swift
//  FlixorTV
//
//  What VoiceOver says for the Stremio screens (StageSpeaking): "Choose a
//  Source", an alternate platform source, configuring an addon, the first
//  screen without Plex and "Finding a source". Name first, then value or
//  state, then position. Links, hosts and tokens are never read out: a code
//  to scan is "the code on screen".
//

import Foundation

/// Removes any web address from text that is about to be spoken.
private func withoutLinks(_ text: String) -> String {
    text.replacingOccurrences(of: #"\s*(from\s+)?https?://\S+"#, with: "", options: [.regularExpression, .caseInsensitive])
}

private func joined(_ parts: [String?]) -> String {
    parts.compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: ", ")
}

// MARK: - Choose a Source

extension StageSourcesController: StageSpeaking {
    var spokenFocus: String? {
        guard !isStarting else { return "Starting" }
        guard let focusID, let line = lines.first(where: { $0.id == focusID }) else { return nil }
        switch line {
        case .chips:
            guard chips.indices.contains(chipIndex) else { return nil }
            let chip = chips[chipIndex]
            return joined([spokenChip(chip), chip.selected ? "selected" : nil, "\(chipIndex + 1) of \(chips.count)"])
        case .cached(let cached):
            return joined(["Resume cached source", cached.playbackItem.addonName, "Resume"])
        case .recommended(let entry, let usesRules):
            return joined([usesRules ? "Recommended, matches your source rules" : "Recommended", spokenSource(entry), "Play"])
        case .hiddenNote(let count, let showing):
            return joined(["\(count) hidden for a different title or year", showing ? "Hide" : "Show"])
        case .categoryHeader(let category, let count, _, let collapsed):
            return joined([category.label, sources(count), collapsed ? "collapsed" : "expanded",
                           category == .preRelease ? "recorded in a cinema or from a screener" : nil])
        case .showAll(let category, let total):
            return "Show all \(total) \(category.label) sources"
        case .entry(let entry, let dimmed):
            let entries = lines.filter { if case .entry = $0 { return true } else { return false } }
            let index = (entries.firstIndex { $0.id == focusID } ?? 0) + 1
            return joined([spokenSource(entry), dimmed ? "for a different title or year" : nil,
                           entry.streams.count > 1 ? "\(entry.streams.count) servers, select to choose one" : nil,
                           "\(index) of \(entries.count)"])
        case .unsupported(let stream, let addonName):
            let platforms = lines.filter { if case .unsupported = $0 { return true } else { return false } }
            let index = (platforms.firstIndex { $0.id == focusID } ?? 0) + 1
            return joined(["Alternate platform", StageSourceDetail.spokenTitle(of: stream), addonName, stream.disabledReason,
                           "\(index) of \(platforms.count)"])
        default:
            return nil
        }
    }

    private func sources(_ count: Int) -> String { count == 0 ? "no sources" : (count == 1 ? "1 source" : "\(count) sources") }

    /// "4K, 5 sources", "Stand-in Streams, 12 sources", "Sort, Best match".
    private func spokenChip(_ chip: ChipModel) -> String {
        let words = chip.title.split(separator: " ")
        let count = words.last.flatMap { Int($0) }
        let name = count == nil ? chip.title : words.dropLast().joined(separator: " ")
        switch chip.chip {
        case .sort: return joined(["Sort", sort.label])
        case .allQualities: return joined(["All qualities", count.map(sources)])
        case .allAddons: return "All addons"
        case .quality, .addon: return joined([name, count.map(sources)])
        }
    }

    /// "4K, Dolby Vision, 58.4 GB, Remux, Stand-in via TorBox, cached".
    private func spokenSource(_ entry: Entry) -> String {
        let facts = entry.facts
        // "DV · HDR10+" is read as "Dolby Vision and HDR10+".
        let hdr = facts.hdr.map { $0.replacingOccurrences(of: "DV", with: "Dolby Vision").replacingOccurrences(of: " · ", with: " and ") }
        return joined([facts.resolution, hdr, facts.sizeText, facts.category.label, entry.providerName,
                       facts.cached ? "cached" : nil])
    }
}

// MARK: - Alternate platform source

extension StageSourceDetail {
    /// The title's first line (the rest is often seeders and sizes as emoji).
    static func spokenTitle(of stream: StremioPlayableStream) -> String {
        withoutLinks(title(of: stream).components(separatedBy: "\n").first ?? "")
    }
}

extension StageSourceDetailController: StageSpeaking {
    var spokenFocus: String? {
        joined(["Alternate platform", StageSourceDetail.spokenTitle(of: stream), addonName, StageSourceDetail.kind(of: stream),
                stream.disabledReason,
                link != nil ? "Scan the code on screen to open it on your phone" : "Can't be played on Apple TV",
                "Select to go back"])
    }
}

// MARK: - Configuring an addon

extension StageStremioConfigureController: StageSpeaking {
    var spokenFocus: String? {
        let steps = "Scan the first code on screen to open the configure page on your phone, then send the new install link with the second code"
        let state: String
        switch receiver.state {
        case .waiting: state = "Waiting for the link"
        case .installing: state = "Installing"
        case .done, .failed: state = withoutLinks(receiver.received.first?.text ?? "")
        }
        return joined(["Configure \(addon.name)", state, receiver.state == .waiting ? steps : nil])
    }
}

// MARK: - First screen without Plex

extension StageWelcomeController {
    var spokenFocus: String? {
        switch step {
        case .choose:
            return choice == .plex
                ? "Sign in with Plex, stream your Plex library, 1 of 2"
                : "Continue without Plex, use Flixor as a standalone Stremio app, 2 of 2"
        case .addon:
            let installed = streamAddonCount == 1 ? "1 stream addon installed" : "\(streamAddonCount) stream addons installed"
            return joined(["Add a stream provider, required", "Scan the code on screen to send an addon link from your phone",
                           installed, streamAddonCount > 0 ? "Continue" : "Continue without an addon"])
        }
    }
}

// MARK: - Finding a source

extension StageFindingSourceController: StageSpeaking {
    var spokenFocus: String? {
        joined(["Finding a source for \(title)", index == 0 ? "Choose Source, 1 of 2" : "Cancel, 2 of 2"])
    }
}
