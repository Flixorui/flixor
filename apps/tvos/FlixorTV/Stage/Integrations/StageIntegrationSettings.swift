//
//  StageIntegrationSettings.swift
//  FlixorTV
//
//  Settings > MyBluray and Settings > Top 10 Lists, after the Mac's
//  MyBluraySettingsView and StreamingAvailabilitySettingsView: the same
//  stores, keys, options, wording and defaults. Keys are typed with the
//  keyboard or sent from Phone Setup; secrets go to the Keychain through the
//  shared stores, exactly as on the Mac.
//

import Combine
import SwiftUI

/// State the two panes keep between redraws (key checks and their results).
@MainActor
final class StageIntegrationSettingsModel: ObservableObject {
    static let shared = StageIntegrationSettingsModel()

    @Published var myblurayMessage: String?
    @Published var myblurayBusy = false
    @Published var top10Message: String?
    @Published var top10Busy = false
    /// A FlixPatrol URL typed before its key.
    @Published var flixPatrolURLDraft = ""

    /// Phone Setup field keys.
    enum PhoneKeys {
        static let mybluray = "myblurayKey"
        static let flixPatrolURL = "flixPatrolURL"
        static let flixPatrolKey = "flixPatrolKey"
        static let streamingAvailability = "streamingAvailabilityKey"
    }

    func saveMyBlurayKey(_ draft: String, then done: @escaping () -> Void) {
        myblurayBusy = true
        myblurayMessage = "Checking your key…"
        done()
        Task {
            let error = await MyBluraySettingsStore.shared.saveKey(draft)
            myblurayBusy = false
            myblurayMessage = error ?? "Key saved"
            if error == nil { StagePhysicalCollectionStore.shared.reset() }
            done()
        }
    }

    func addStreamingAvailabilityKey(_ draft: String, then done: @escaping () -> Void) {
        top10Busy = true
        top10Message = "Checking…"
        done()
        Task {
            let error = await StreamingAvailabilityStore.shared.addKey(draft)
            top10Busy = false
            top10Message = error ?? "Key added"
            done()
            StageTop10Rows.changed()
        }
    }

    func addFlixPatrol(key: String, then done: @escaping () -> Void) {
        let url = flixPatrolURLDraft
        top10Busy = true
        top10Message = "Checking…"
        done()
        Task {
            let error = await StreamingAvailabilityStore.shared.addFlixPatrolSource(url: url, key: key)
            top10Busy = false
            top10Message = error ?? "FlixPatrol API added"
            if error == nil { flixPatrolURLDraft = "" }
            done()
            StageTop10Rows.changed()
        }
    }

    // MARK: Phone Setup

    var phoneFields: [StagePhoneSetupServer.Field] {
        let mybluray = MyBluraySettingsStore.shared
        let top10 = StreamingAvailabilityStore.shared
        return [
            .init(key: PhoneKeys.mybluray, label: "MyBluray API key", hint: "From the MyBluray portal (mybluray.devhomelab.app). Starts with mbr_.", placeholder: "mbr_…", secret: true, isSet: mybluray.hasKey),
            .init(key: PhoneKeys.flixPatrolURL, label: "FlixPatrol API URL", hint: "The base URL of a FlixPatrol JSON API (v2), for Top 10 rows. Send it with its key.", placeholder: "https://…/v2", secret: false, isSet: top10.hasFlixPatrol),
            .init(key: PhoneKeys.flixPatrolKey, label: "FlixPatrol API key", hint: "The key for the FlixPatrol URL above.", placeholder: "API key", secret: true, isSet: top10.hasFlixPatrol),
            .init(key: PhoneKeys.streamingAvailability, label: "Streaming Availability API key", hint: "A Movie of the Night key, free at developers.movieofthenight.com. Adds New This Week rows. Send one at a time to add several.", placeholder: "API key", secret: true, isSet: top10.hasKey),
        ]
    }

    /// Saves what the phone sent; the keys are checked on the way in, as on the Mac.
    func applyFromPhone(_ value: (String) -> String?) -> [String] {
        var saved: [String] = []
        if let key = value(PhoneKeys.mybluray) {
            saved.append("MyBluray API key")
            saveMyBlurayKey(key) {}
        }
        if let url = value(PhoneKeys.flixPatrolURL) {
            flixPatrolURLDraft = url
            if let key = value(PhoneKeys.flixPatrolKey) {
                saved.append("FlixPatrol API")
                addFlixPatrol(key: key) {}
            } else {
                saved.append("FlixPatrol URL (send its key too)")
            }
        }
        if let key = value(PhoneKeys.streamingAvailability) {
            saved.append("Streaming Availability key")
            addStreamingAvailabilityKey(key) {}
        }
        return saved
    }
}

extension StageSettingsController {
    // MARK: MyBluray

    var myblurayPane: [StageSettingSection] {
        let store = MyBluraySettingsStore.shared
        let model = StageIntegrationSettingsModel.shared
        let refresh: () -> Void = { [weak self] in self?.refresh() }
        let active = store.isActive

        var account: [StageSetting] = [statusRow(store)]
        account.append(StageSetting(
            id: "mybluray.key", title: "API Key", subtitle: store.hasKey ? store.maskedKey : "Create a key at mybluray.devhomelab.app",
            kind: .text(value: "", placeholder: "mbr_…", secure: true) { draft in
                guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
                model.saveMyBlurayKey(draft, then: refresh)
            },
            enabled: !model.myblurayBusy
        ))
        account.append(StageSetting(id: "mybluray.phone", title: "Enter from Your Phone", subtitle: "Scan a code and paste it there instead",
                                    kind: .action { [weak self] in self?.openPhoneSetup?() }))
        if store.hasKey {
            account.append(StageSetting(id: "mybluray.check", title: store.keyStatus == .checking ? "Checking…" : "Check Again",
                                        subtitle: "After changing what the key can reach in the portal", kind: .action {
                Task { await store.checkKey(); refresh() }
            }, enabled: store.keyStatus != .checking))
            account.append(StageSetting(id: "mybluray.remove", title: "Remove Key", subtitle: nil, kind: .action {
                Task {
                    await store.removeKey()
                    model.myblurayMessage = "Key removed"
                    StagePhysicalCollectionStore.shared.reset()
                    refresh()
                }
            }, destructive: true))
        }
        account.append(StageSetting(id: "mybluray.enabled", title: "Use MyBluray",
                                    subtitle: store.hasKey ? "Turn off to hide everything below without removing your key" : "Add a key first",
                                    kind: .toggle(store.hasKey && store.enabled) { store.enabled = $0 }, enabled: store.hasKey))

        var sections = [StageSettingSection(title: "Account", note: model.myblurayMessage ?? "Each person uses their own key. Keys are kept in the Keychain, per profile.", items: account)]

        if case .valid(let access) = store.keyStatus {
            func reach(_ id: String, _ title: String, _ subtitle: String) -> StageSetting {
                let state: String
                switch access.state(id) {
                case .yes: state = "Included"
                case .no: state = "Not included"
                case .unknown: state = "Unknown"
                }
                return StageSetting(id: "mybluray.access.\(id)", title: title, subtitle: subtitle, kind: .info(state))
            }
            sections.append(StageSettingSection(title: "What Your Key Can Reach", note: "Change what a key can reach in the portal.", items: [
                reach(MyBlurayAccess.appleTV, "Apple TV", "Trailers in up to 4K HDR, ratings and age guidance"),
                reach(MyBlurayAccess.imdb, "IMDb", "Parents guide"),
                reach(MyBlurayAccess.letterboxd, "Letterboxd", "Ratings"),
                reach(MyBlurayAccess.justWatch, "JustWatch", "Ratings, age ratings and clips"),
                reach(MyBlurayAccess.bluray, "Blu-ray.com", "Disc releases, specs, reviews and screenshots"),
                reach(MyBlurayAccess.collection, "Your Collection", access.state(MyBlurayAccess.collection) == .no
                      ? "Attach your Blu-ray.com login to this key in the portal" : "Your Blu-ray.com collection and wishlist"),
            ]))
        }

        func option(_ option: MyBlurayOption, _ title: String, _ subtitle: String?) -> StageSetting {
            StageSetting(id: "mybluray.\(option.rawValue)", title: title, subtitle: subtitle,
                         kind: .toggle(store.isChosen(option)) { value in store.binding(option).wrappedValue = value },
                         enabled: active && !store.isBlocked(option))
        }
        let collectionNote: (String) -> String = { text in
            if case .valid(let access) = store.keyStatus, access.state(MyBlurayAccess.collection) == .no {
                return text + ". Needs your Blu-ray.com login on the key."
            }
            return text
        }
        let countries: [(String, String)] = [("auto", "Automatic (\(MyBluraySettingsStore.localRegion))"), ("all", "All countries")]
            + MyBluraySettingsStore.discCountries.map { ($0.code, $0.name) }

        sections += [
            StageSettingSection(title: "Trailers", items: [
                option(.appleTrailers, "Apple TV trailers first", "YouTube trailers are used when Apple TV has none"),
                option(.highQualityTrailers, "Best quality", "The Apple TV trailer also plays behind the title on Details"),
                option(.bonusVideos, "Bonus videos", "Featurettes and clips on Details. Each title takes a larger request."),
            ]),
            StageSettingSection(title: "Digital Releases", items: [
                option(.whereToWatch, "Digital Releases on Details", "Stores to stream, rent or buy the title, with prices. Store links from Apple TV, JustWatch and Blu-ray.com (US)."),
            ]),
            StageSettingSection(title: "Parents Guide", items: [
                option(.ageRatings, "Age ratings", "Certificates and the reasons given for them"),
                option(.commonSense, "Common Sense Media", "Recommended age, and scores for violence, language and more"),
                option(.imdbGuide, "IMDb parents guide", "How strong each category is, voted by IMDb users"),
                option(.guideDescriptions, "Written descriptions", "What happens, listed under each category"),
                option(.revealSpoilers, "Show spoilers", "Otherwise descriptions marked as spoilers stay hidden until you select them"),
            ]),
            StageSettingSection(title: "Physical Releases", note: store.discCountry == "all" ? "Popular films can have hundreds of editions worldwide, so the first look takes longer." : nil, items: [
                option(.physicalReleases, "Show on Details", "Blu-ray and 4K editions of the film you're viewing"),
                StageSetting(id: "mybluray.country", title: "Country", subtitle: "Editions released in this market",
                             kind: .choice(options: countries.map(\.1), selected: countries.firstIndex { $0.0 == store.discCountry }) { store.discCountry = countries[$0].0 },
                             enabled: active && store.isChosen(.physicalReleases)),
                option(.blurayFormat, "Blu-ray", nil),
                option(.uhdFormat, "4K Ultra HD", nil),
                option(.boxSets, "Box sets", "Editions that bundle several films"),
                option(.quickAdd, "Quick add to collection", collectionNote("A button on each edition to add it to your collection or wishlist")),
            ]),
            StageSettingSection(title: "Edition Page", note: "Opens when you select an edition on Details.", items: [
                option(.editionSpecs, "Specs", "Video, audio, subtitles, discs and packaging"),
                option(.editionScores, "Review scores", "Blu-ray.com scores for picture, sound and extras"),
                option(.editionScreenshots, "Screenshots", "Frames taken from the disc"),
                option(.editionArtwork, "Artwork", "Covers, slipcovers and packaging"),
                option(.editionDigitalCopy, "Digital copy", "Whether a code is included, and where it redeems"),
                option(.editionPrice, "Price", "Current price"),
            ]),
            StageSettingSection(title: "Library", items: [
                option(.librarySection, "Physical collection", collectionNote("Your owned discs and wishlist, opened from the Library")),
                StageSetting(id: "mybluray.openCollection", title: "Open Physical Collection", subtitle: nil, kind: .action { [weak self] in
                    self?.navigator?.openPhysicalCollection()
                }, enabled: store.isOn(.librarySection)),
            ]),
        ]

        let size = MyBlurayService.shared.cacheSizeOnDisk
        sections.append(StageSettingSection(title: "Storage", items: [
            StageSetting(id: "mybluray.clear", title: "Saved Results",
                         subtitle: size == 0 ? "Nothing saved yet" : ByteCountFormatter.string(fromByteCount: size, countStyle: .file) + " · kept so titles you open again load at once",
                         kind: .action { Task { await MyBlurayService.shared.clearCache(); refresh() } }, enabled: size > 0),
            StageSetting(id: "mybluray.reset", title: "Reset Display Choices", subtitle: "Turns every option above back to its default. Keeps your key.",
                         kind: .action { store.resetDisplaySettings() }, destructive: true),
        ]))
        return sections
    }

    private func statusRow(_ store: MyBluraySettingsStore) -> StageSetting {
        let title: String
        let subtitle: String
        switch store.keyStatus {
        case .none: (title, subtitle) = ("Not set up", "Add your key from the MyBluray portal")
        case .checking: (title, subtitle) = ("Checking your key…", "")
        case .unchecked, .valid:
            (title, subtitle) = store.enabled
                ? ("Connected", "Trailers, ratings, parents guides and disc releases are on")
                : ("Off", "Your key is saved. Turn on MyBluray below.")
        case .invalid(let message): (title, subtitle) = ("Key not accepted", message)
        case .unreachable(let message): (title, subtitle) = ("Couldn't check your key", message)
        }
        return StageSetting(id: "mybluray.status", title: "Status", subtitle: subtitle.isEmpty ? nil : subtitle, kind: .info(title))
    }

    // MARK: Top 10 Lists

    var top10Pane: [StageSettingSection] {
        let store = StreamingAvailabilityStore.shared
        let budget = StreamingAvailabilityBudget.shared
        let model = StageIntegrationSettingsModel.shared
        let refresh: () -> Void = { [weak self] in self?.refresh() }
        let changed: () -> Void = { StageTop10Rows.changed() }

        // FlixPatrol
        var flixPatrol: [StageSetting] = [flixPatrolStatus(store)]
        for (index, source) in store.flixPatrolSources.enumerated() {
            flixPatrol.append(StageSetting(id: "top10.fp.\(source.id)", title: source.host, subtitle: (index == 0 ? "Tried first · " : "") + source.maskedKey + " · select to remove",
                                           kind: .action { store.removeFlixPatrolSource(source.id); changed(); refresh() }))
        }
        flixPatrol.append(StageSetting(id: "top10.fp.url", title: "API URL", subtitle: model.flixPatrolURLDraft.isEmpty ? "The base URL of a FlixPatrol JSON API (v2)" : model.flixPatrolURLDraft,
                                       kind: .text(value: model.flixPatrolURLDraft, placeholder: "https://…/v2", secure: false) { model.flixPatrolURLDraft = $0 }))
        flixPatrol.append(StageSetting(id: "top10.fp.key", title: model.top10Busy ? "Checking…" : "API Key", subtitle: model.flixPatrolURLDraft.isEmpty ? "Enter the URL first" : "Checked with one call, then added",
                                       kind: .text(value: "", placeholder: "FlixPatrol API key", secure: true) { key in
            guard !key.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            model.addFlixPatrol(key: key, then: refresh)
        }, enabled: !model.flixPatrolURLDraft.isEmpty && !model.top10Busy))

        // Streaming Availability
        var keys: [StageSetting] = [streamingAvailabilityStatus(store, budget)]
        for key in store.keys {
            keys.append(StageSetting(id: "top10.sa.\(key.id)", title: key.masked, subtitle: "Select to remove",
                                     kind: .action { store.removeKey(key.id); changed(); refresh() }))
        }
        keys.append(StageSetting(id: "top10.sa.add", title: store.keys.isEmpty ? "API Key" : "Add Another Key",
                                 subtitle: store.keys.isEmpty ? "Free key at developers.movieofthenight.com" : "Each key adds its own 1,000 calls a month",
                                 kind: .text(value: "", placeholder: "Paste a Movie of the Night API key", secure: true) { draft in
            guard !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            model.addStreamingAvailabilityKey(draft, then: refresh)
        }, enabled: !model.top10Busy))
        keys.append(StageSetting(id: "top10.phone", title: "Enter from Your Phone", subtitle: "Scan a code and paste URLs and keys there instead",
                                 kind: .action { [weak self] in self?.openPhoneSetup?() }))

        var sections = [
            StageSettingSection(title: "FlixPatrol", note: "Used first for Top 10 rows, with no call limit. Add more than one and the next is used when one fails.", items: flixPatrol),
            StageSettingSection(title: "Streaming Availability", note: model.top10Message ?? "Used for New This Week rows, and for Top 10 lists FlixPatrol doesn't have.", items: keys),
        ]
        guard store.hasAnySource else { return sections }

        let regions = StreamingAvailabilityStore.regions
        var rows: [StageSetting] = [
            StageSetting(id: "top10.enabled", title: "Show on Home", subtitle: "Top 10 rows on Home and in New & Popular",
                         kind: .toggle(store.enabled) { store.enabled = $0; changed() }),
            StageSetting(id: "top10.region", title: "Region", subtitle: "Charts and availability for this country",
                         kind: .choice(options: regions.map(\.name), selected: regions.firstIndex { $0.code == store.region }) { store.region = regions[$0].code; changed() }),
            StageSetting(id: "top10.split", title: "Movies and Shows", subtitle: store.splitByType ? "Two rows per service" : "One mixed row per service",
                         kind: .choice(options: ["Separate", "Mixed"], selected: store.splitByType ? 0 : 1) { store.splitByType = $0 == 0; changed() }),
        ]
        for service in store.availableServices {
            rows.append(StageSetting(id: "top10.service.\(service.rawValue)", title: service.displayName, subtitle: nil,
                                     kind: .toggle(store.topServices.contains(service.rawValue)) { on in
                var list = store.topServices.filter { $0 != service.rawValue }
                if on { list.append(service.rawValue) }
                store.topServices = list
                changed()
            }))
        }
        sections.append(StageSettingSection(title: "Top 10 Rows", note: "Services available in your region are checked on the first refresh.", items: rows))

        if !store.newRowServices.isEmpty {
            sections.append(StageSettingSection(title: "New This Week", note: "Titles added in the last 7 days, from Streaming Availability. Each row costs 1 call every 2 days.",
                                                items: store.newRowServices.map { service in
                StageSetting(id: "top10.new.\(service.rawValue)", title: "New on \(service.displayName)", subtitle: nil,
                             kind: .toggle(store.newServices.contains(service.rawValue)) { on in
                    var list = store.newServices.filter { $0 != service.rawValue }
                    if on { list.append(service.rawValue) }
                    store.newServices = list
                    changed()
                })
            }))
        }

        var usage: [StageSetting] = [
            StageSetting(id: "top10.refresh", title: "Refresh Lists", subtitle: "Lists are kept on this Apple TV between refreshes",
                         kind: .choice(options: ["Every 12 hours", "Every day", "Every 2 days"], selected: [12, 24, 48].firstIndex(of: store.refreshHours)) { store.refreshHours = [12, 24, 48][$0] }),
        ]
        if store.hasKey {
            let perDay = Double(store.callsPerRefresh) * 24 / Double(store.refreshHours)
            usage.append(StageSetting(id: "top10.limit", title: "Daily Limit per Key", subtitle: "Each Streaming Availability key stops for the day at this many calls",
                                      kind: .choice(options: [10, 15, 20, 25, 30].map { "\($0) calls" }, selected: [10, 15, 20, 25, 30].firstIndex(of: budget.dailyLimit)) { budget.dailyLimit = [10, 15, 20, 25, 30][$0] }))
            usage.append(StageSetting(id: "top10.today", title: "Today", subtitle: "About \(Int(perDay.rounded())) calls a day, \(Int((perDay * 30).rounded())) a month",
                                      kind: .info("\(budget.totalCallsToday(store.keyFingerprints)) of \(budget.dailyLimit * max(store.keys.count, 1))")))
        }
        usage.append(StageSetting(id: "top10.refreshNow", title: model.top10Busy ? "Refreshing…" : "Refresh Now",
                                  subtitle: store.lastRefresh.map { "Last checked \($0.formatted(.relative(presentation: .named)))" }, kind: .action {
            model.top10Busy = true
            refresh()
            Task {
                await store.refreshNow()
                model.top10Busy = false
                changed()
                refresh()
            }
        }, enabled: !model.top10Busy))
        usage.append(StageSetting(id: "top10.clear", title: "Clear Saved Lists", subtitle: nil, kind: .action { store.clearCache(); changed(); refresh() }, destructive: true))
        sections.append(StageSettingSection(title: "Usage", note: store.hasKey
            ? "Each Streaming Availability key allows 1,000 calls a month. With these settings refetching everything costs \(store.callsPerRefresh) calls; FlixPatrol lists are free."
            : "FlixPatrol lists are checked every 6 hours at most, or at the refresh setting if that's sooner.", items: usage))

        let saved = store.savedLists
        if !saved.isEmpty {
            sections.append(StageSettingSection(title: "Saved Lists", note: "Lists refresh on their own when they're older than the refresh setting. Select one to refetch it now.",
                                                items: saved.map { list in
                let subtitle: String
                if let date = list.fetchedAt {
                    let age = date.formatted(.relative(presentation: .named))
                    subtitle = list.count > 0 ? "\(list.count) titles · \(list.source) · updated \(age)" : "\(list.source) · updated \(age)"
                } else {
                    subtitle = "Not fetched yet"
                }
                return StageSetting(id: "top10.list.\(list.id)", title: list.title, subtitle: subtitle, kind: .action {
                    Task { await store.refetch(list.id); changed(); refresh() }
                })
            }))
        }
        return sections
    }

    private func flixPatrolStatus(_ store: StreamingAvailabilityStore) -> StageSetting {
        let count = store.flixPatrolSources.count
        let title: String
        let subtitle: String
        if count == 0 {
            (title, subtitle) = ("Not set up", "Add a FlixPatrol API URL and key for Top 10 rows, including Paramount+, Hulu, Starz and JioHotstar")
        } else if let error = store.flixPatrolError {
            (title, subtitle) = ("Couldn't reach FlixPatrol", error)
        } else {
            let services = store.flixPatrolServices.map { set in
                StreamingService.allCases.filter { set.contains($0.rawValue) }.map(\.displayName).joined(separator: ", ")
            }
            title = "Connected · " + (count == 1 ? "1 API" : "\(count) APIs")
            if let services, services.isEmpty { subtitle = "No charts for this region" } else { subtitle = services.map { "Charts here: \($0)" } ?? "Used first for Top 10 rows" }
        }
        return StageSetting(id: "top10.fp.status", title: "Status", subtitle: subtitle, kind: .info(title))
    }

    private func streamingAvailabilityStatus(_ store: StreamingAvailabilityStore, _ budget: StreamingAvailabilityBudget) -> StageSetting {
        let keys = store.keys
        let title: String
        let subtitle: String
        if keys.isEmpty {
            (title, subtitle) = ("Not set up", "Add your own Movie of the Night key for New This Week rows and Top 10 fallback")
        } else if let error = store.lastError, error.contains("key") {
            (title, subtitle) = ("A key was not accepted", error)
        } else {
            let known = keys.compactMap { budget.quotas[$0.id] }
            title = "Connected · " + (keys.count == 1 ? "1 key" : "\(keys.count) keys")
            subtitle = known.isEmpty ? "Usage shows after the first request" : "\(known.reduce(0) { $0 + $1.remaining }) of \(known.reduce(0) { $0 + $1.granted }) calls left this month"
        }
        return StageSetting(id: "top10.sa.status", title: "Status", subtitle: subtitle, kind: .info(title))
    }
}
