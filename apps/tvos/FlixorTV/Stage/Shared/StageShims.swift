//
//  StageShims.swift
//  FlixorTV
//
//  Small tvOS stand-ins for Mac types that the shared source files reference
//  and that have not been brought across yet. Each one keeps the Mac API so the
//  real file can replace it without touching callers.
//

import Combine
import FlixorKit
import OSLog
import Security
import SwiftUI

/// Stand-in for the Mac `AppLogger` (Services/AppLogger.swift).
final class AppLogger {
    static let shared = AppLogger()
    private let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "xyz.flixor.tv", category: "App")

    func debug(_ message: String, data: Any? = nil) { log(.debug, message, data) }
    func info(_ message: String, data: Any? = nil) { log(.info, message, data) }
    func warn(_ message: String, data: Any? = nil) { log(.default, message, data) }
    func error(_ message: String, data: Any? = nil) { log(.error, message, data) }

    /// Values that must never reach a log (account passwords, session cookies).
    private let sensitiveLock = NSLock()
    private var sensitiveValues: [String] = []

    /// The Mac API: anything registered here is replaced before a line is logged.
    func registerSensitiveValue(_ value: String) {
        guard value.count >= 3 else { return }
        sensitiveLock.lock(); defer { sensitiveLock.unlock() }
        guard !sensitiveValues.contains(value) else { return }
        sensitiveValues.append(value)
        sensitiveValues.sort { $0.count > $1.count }
    }

    /// Addon and stream addresses often carry an account key in their path or
    /// query, so only the host of any address is ever logged.
    private static let address = try! NSRegularExpression(pattern: #"(https?://[^/\s"',\]\)]+)[^\s"',\]\)]*"#, options: [.caseInsensitive])

    private func redact(_ text: String) -> String {
        sensitiveLock.lock()
        let values = sensitiveValues
        sensitiveLock.unlock()
        let hostsOnly = Self.address.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: "$1/…")
        return values.reduce(hostsOnly) { $0.replacingOccurrences(of: $1, with: "‹redacted›") }
    }

    private func log(_ level: OSLogType, _ message: String, _ data: Any?) {
        let line = redact(data.map { "\(message) \($0)" } ?? message)
        logger.log(level: level, "\(line, privacy: .public)")
        #if DEBUG
        print(line)
        #endif
    }
}

/// Stand-in for the Mac `SecretStore` (Extensions/UserDefaults+Extensions.swift):
/// synchronous Keychain storage for secrets the user enters, cached in memory.
enum SecretStore {
    private static let service = "xyz.flixor.tv.secrets"
    private static let lock = NSLock()
    private static var cache: [String: String] = [:]

    static func string(_ account: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let cached = cache[account] { return cached.isEmpty ? nil : cached }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        let value = (status == errSecSuccess ? (result as? Data).flatMap { String(data: $0, encoding: .utf8) } : nil) ?? ""
        cache[account] = value
        return value.isEmpty ? nil : value
    }

    /// Stores `value`, or deletes the item when `value` is empty.
    static func set(_ value: String, for account: String) {
        lock.lock(); defer { lock.unlock() }
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        if !value.isEmpty, let data = value.data(using: .utf8) {
            var add = base
            add[kSecValueData as String] = data
            add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
            let status = SecItemAdd(add as CFDictionary, nil)
            if status != errSecSuccess { print("[SecretStore] Failed to save \(account): status \(status)") }
        }
        cache[account] = value
    }
}

extension UserDefaults {
    /// The Mac helper: a key scoped to the Plex Home profile that is watching.
    func profileKey(_ baseKey: String) -> String {
        ProfileStorage.shared.getProfileKey(baseKey)
    }
}

// The Mac's global logging functions (Services/AppLogger.swift).
func logDebug(_ message: String, data: Any? = nil) { AppLogger.shared.debug(message, data: data) }
func logInfo(_ message: String, data: Any? = nil) { AppLogger.shared.info(message, data: data) }
func logWarn(_ message: String, data: Any? = nil) { AppLogger.shared.warn(message, data: data) }
func logError(_ message: String, data: Any? = nil) { AppLogger.shared.error(message, data: data) }

/// The Mac's TMDB image URL helper (Views/Browse/TMDBBrowseMapping.swift).
/// `TMDBImageSize` is the tvOS one in Services/API/ImageService.swift.
enum TMDBImageURL {
    static func url(_ pathOrURL: String?, size: TMDBImageSize) -> URL? {
        guard let raw = pathOrURL?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return nil }
        if raw.hasPrefix("http://") || raw.hasPrefix("https://") { return URL(string: raw) }
        let path = raw.hasPrefix("/") ? raw : "/" + raw
        return URL(string: "https://image.tmdb.org/t/p/\(size.rawValue)\(path)")
    }
}

/// Stand-in for the Mac `AppearanceStore` (Services/AppearanceStore.swift):
/// accent palette and pure black, read by `.flixorAppearance()`.
@MainActor
final class AppearanceStore: ObservableObject {
    static let shared = AppearanceStore()

    private enum Keys {
        static let accentPalette = "appearanceAccentPalette"
        static let pureBlack = "appearancePureBlack"
    }

    private let defaults = UserDefaults.standard
    private var profileObserver: AnyCancellable?
    private var isLoading = false

    // Per profile, as on the Mac (UserDefaults+Appearance.swift). Values saved
    // before that under the plain key are still read as the fallback.
    @Published var palette: AccentPalette {
        didSet { if !isLoading, palette != oldValue { defaults.set(palette.rawValue, forKey: defaults.profileKey(Keys.accentPalette)) } }
    }

    @Published var pureBlack: Bool {
        didSet { if !isLoading, pureBlack != oldValue { defaults.set(pureBlack, forKey: defaults.profileKey(Keys.pureBlack)) } }
    }

    var theme: FlixorTheme { FlixorTheme(palette: palette, pureBlack: pureBlack) }

    private init() {
        palette = Self.storedPalette()
        pureBlack = Self.storedPureBlack()
        // A profile switch shows that profile's accent and background.
        profileObserver = ProfileSettings.shared.objectWillChange
            .debounce(for: .milliseconds(50), scheduler: RunLoop.main)
            .sink { [weak self] _ in Task { @MainActor [weak self] in self?.reload() } }
    }

    private static func storedPalette() -> AccentPalette {
        let defaults = UserDefaults.standard
        let raw = defaults.string(forKey: defaults.profileKey(Keys.accentPalette)) ?? defaults.string(forKey: Keys.accentPalette)
        return raw.flatMap(AccentPalette.init(rawValue:)) ?? .default
    }

    private static func storedPureBlack() -> Bool {
        let defaults = UserDefaults.standard
        return defaults.object(forKey: defaults.profileKey(Keys.pureBlack)) as? Bool ?? defaults.bool(forKey: Keys.pureBlack)
    }

    func reload() {
        isLoading = true
        defer { isLoading = false }
        let newPalette = Self.storedPalette()
        if newPalette != palette { palette = newPalette }
        let newPureBlack = Self.storedPureBlack()
        if newPureBlack != pureBlack { pureBlack = newPureBlack }
    }

    func resetToDefaults() {
        palette = .default
        pureBlack = false
    }
}
