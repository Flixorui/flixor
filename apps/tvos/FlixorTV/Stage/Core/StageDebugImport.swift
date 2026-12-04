//
//  StageDebugImport.swift
//  FlixorTV
//
//  Debug builds only: takes values handed to a simulator launch through the
//  environment (scripts/mac-setup-to-simulator.sh) and saves them the way the
//  Settings panes would, so a simulator can be tested with the same keys as
//  the Mac app without typing them on the TV. Nothing here is compiled into
//  Release builds, and the values are never logged.
//

#if DEBUG
import Foundation

enum StageDebugImport {
    static func run() {
        let environment = ProcessInfo.processInfo.environment
        func value(_ name: String) -> String? {
            guard let value = environment["FLIXOR_DEBUG_\(name)"]?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
            return value
        }
        let defaults = UserDefaults.standard
        // The same Keychain accounts the Mac's stores read.
        if let key = value("MYBLURAY_KEY") { defaults.myblurayApiKey = key }
        if let keys = value("STREAMING_KEYS") { SecretStore.set(keys, for: "streamingAvailability.apiKeys") }
        if let sources = value("FLIXPATROL_SOURCES") { SecretStore.set(sources, for: "flixPatrol.sources") }
        if let key = value("AI_OPENAI_KEY") { SecretStore.set(key, for: defaults.profileKey("aiOpenAIKey")) }
        if let key = value("AI_ANTHROPIC_KEY") { SecretStore.set(key, for: defaults.profileKey("aiAnthropicKey")) }
    }
}
#endif
