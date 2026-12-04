//
//  StageAIShims.swift
//  FlixorTV
//
//  What the Mac's AI files (compiled in from Stage/Shared/AI) name from the
//  rest of the Mac app, on tvOS.
//

import Foundation

/// The Mac's sidebar tabs (App/RootView.swift), which `AskContext` keys its
/// "Looking at" titles by.
enum NavItem: String, CaseIterable, Identifiable {
    case home = "Home"
    case library = "Library"
    case myList = "My List"
    case newPopular = "New & Popular"
    case downloads = "Downloads"
    case search = "Search"

    var id: String { rawValue }
}

/// The Mac's friendly model names (Views/Upcoming/AskFlixorPanel.swift).
enum AskModelNames {
    /// "gpt-6.1-sol" → "GPT-6.1 Sol", "claude-opus-5-5" → "Claude Opus 5.5".
    static func friendly(_ id: String) -> String {
        guard !id.isEmpty else { return String(localized: "Choose a model") }
        let parts = id.split(separator: "-").map(String.init)
        var words: [String] = []
        var i = 0
        while i < parts.count {
            let part = parts[i]
            if part.lowercased() == "gpt" { words.append("GPT"); i += 1; continue }
            // Version numbers written with dashes: 5-5 → 5.5
            if Int(part) != nil, i + 1 < parts.count, Int(parts[i + 1]) != nil, parts[i + 1].count <= 2 {
                words.append("\(part).\(parts[i + 1])"); i += 2; continue
            }
            words.append(part.prefix(1).uppercased() + part.dropFirst())
            i += 1
        }
        return words.joined(separator: " ").replacingOccurrences(of: "GPT ", with: "GPT-")
    }
}
