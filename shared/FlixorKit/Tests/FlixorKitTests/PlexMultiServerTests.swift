import XCTest
@testable import FlixorKit

private func item(_ json: String) -> PlexMediaItem {
    try! JSONDecoder().decode(PlexMediaItem.self, from: Data(json.utf8))
}

final class PlexRefTests: XCTestCase {
    override func setUp() { PlexRef.homeServerId = "home" }
    override func tearDown() { PlexRef.homeServerId = nil }

    func testShortFormIsTheHomeServer() {
        let ref = PlexRef("plex:123")
        XCTAssertEqual(ref?.ratingKey, "123")
        XCTAssertNil(ref?.serverId)
        XCTAssertEqual(ref?.resolvedServerId, "home")
        XCTAssertEqual(ref?.id, "plex:123")
    }

    func testLongFormNamesAnotherServer() {
        let ref = PlexRef("plex:abc123:456")
        XCTAssertEqual(ref?.serverId, "abc123")
        XCTAssertEqual(ref?.ratingKey, "456")
        XCTAssertEqual(ref?.id, "plex:abc123:456")
    }

    func testTheHomeServerAlwaysGetsTheShortForm() {
        XCTAssertEqual(PlexRef.id(ratingKey: "9", serverId: "home"), "plex:9")
        XCTAssertEqual(PlexRef("plex:home:9")?.id, "plex:9")
        XCTAssertEqual(PlexRef.id(ratingKey: "9", serverId: "other"), "plex:other:9")
    }

    func testOtherIdsAreNotPlex() {
        XCTAssertNil(PlexRef("tmdb:movie:603"))
        XCTAssertNil(PlexRef("plex:"))
        XCTAssertNil(PlexRef("plex:server:"))
        XCTAssertFalse(PlexRef.isPlex("123"))
    }

    func testShorthands() {
        XCTAssertEqual(PlexRef.prefixed("77"), "plex:77")
        XCTAssertEqual(PlexRef.prefixed("plex:other:77"), "plex:other:77")
        XCTAssertEqual(PlexRef.ratingKey(of: "plex:other:77"), "77")
        XCTAssertEqual(PlexRef("plex:other:1")?.sibling("2").id, "plex:other:2")
    }
}

final class PlexScopeTests: XCTestCase {
    override func setUp() { PlexRef.homeServerId = "home" }
    override func tearDown() { PlexRef.homeServerId = nil }

    func testScopedKeys() {
        XCTAssertEqual(PlexRef.scopedKey("12", serverId: "home"), "12")
        XCTAssertEqual(PlexRef.scopedKey("12", serverId: nil), "12")
        XCTAssertEqual(PlexRef.scopedKey("12", serverId: "other"), "other:12")
        XCTAssertEqual(PlexRef.scopedKey("other:12", serverId: "third"), "other:12", "Already scoped")
        XCTAssertEqual(PlexRef.scopedKey("plex:other:12"), "other:12")
        XCTAssertEqual(PlexRef.scopedKey("plex:12"), "12")
        XCTAssertEqual(PlexRef.scopedKey("12"), "12")
        XCTAssertEqual(PlexRef.id(ratingKey: "other:12"), "plex:other:12")
        XCTAssertEqual(PlexRef.prefixed("other:12"), "plex:other:12")
    }

    func testSplit() {
        XCTAssertEqual(PlexRef.split("other:12").serverId, "other")
        XCTAssertEqual(PlexRef.split("other:12").ratingKey, "12")
        XCTAssertNil(PlexRef.split("12").serverId)
        XCTAssertEqual(PlexRef.split("plex:other:12").ratingKey, "12")
        XCTAssertNil(PlexRef.split("home:12").serverId, "The home server has no scope")
    }

    func testIsKey() {
        XCTAssertTrue(PlexRef.isKey("12"))
        XCTAssertTrue(PlexRef.isKey("abc123:12"))
        XCTAssertFalse(PlexRef.isKey("plex:12"))
        XCTAssertFalse(PlexRef.isKey("tmdb:movie:603x"))
        // Another id that ends in a number is not a key on a server called "tmdb:movie".
        XCTAssertFalse(PlexRef.isKey("tmdb:movie:603"))
        XCTAssertFalse(PlexRef.isKey("tmdb:603"))
        XCTAssertFalse(PlexRef.isKey("tvdb:12"))
        XCTAssertFalse(PlexRef.isKey(":12"))
        XCTAssertFalse(PlexRef.isKey(""))
    }

    func testItemsFromAnotherServerCarryIt() {
        let service = PlexServerService(baseUrl: "http://other.example:32400/", token: "t", clientId: "c", cache: CacheManager())
        let episode = item(#"{"ratingKey":"30","type":"episode","parentRatingKey":"20","grandparentRatingKey":"10","thumb":"/library/metadata/30/thumb/1","grandparentThumb":"/library/metadata/10/thumb/1"}"#)
        let home = episode.scoped(to: "home", service: service)
        XCTAssertEqual(home.ratingKey, "30")
        XCTAssertEqual(home.thumb, "/library/metadata/30/thumb/1", "The home server's items are unchanged")
        let other = episode.scoped(to: "other", service: service)
        XCTAssertEqual(other.ratingKey, "other:30")
        XCTAssertEqual(other.parentRatingKey, "other:20")
        XCTAssertEqual(other.grandparentRatingKey, "other:10")
        XCTAssertTrue(other.thumb?.hasPrefix("http://other.example:32400/photo/:/transcode?width=800&height=450") == true, other.thumb ?? "")
        XCTAssertTrue(other.grandparentThumb?.contains("width=600&height=900") == true)
        XCTAssertNil(other.art)
    }
}

final class PlexFanOutTests: XCTestCase {
    private struct Refused: Error {}
    private let timing = PlexFanOut.Timing(gather: 0.05, soft: 0.3, hard: 1.0)

    private func run(_ delays: [(String, Double?)]) async -> [PlexPartial<String>] {
        var seen: [PlexPartial<String>] = []
        let sources = delays.map { (id: $0.0, source: $0.1) }
        for await partial in PlexFanOut.stream(sources, timing: timing, fetch: { id, delay in
            guard let delay else { throw PlexServerError.httpError(statusCode: 500) }
            try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            return ["\(id)-item"]
        }) { seen.append(partial) }
        return seen
    }

    func testFastServersArriveTogether() async {
        let seen = await run([("a", 0.01), ("b", 0.02)])
        XCTAssertEqual(seen.count, 1, "Two quick answers are one snapshot")
        XCTAssertEqual(seen.last?.items.map(\.item), ["a-item", "b-item"])
        XCTAssertEqual(seen.last?.succeeded, ["a", "b"])
    }

    func testASlowServerFillsInLater() async {
        let seen = await run([("slow", 0.6), ("fast", 0.01)])
        XCTAssertEqual(seen.first?.items.map(\.item), ["fast-item"], "The fast server shows first")
        XCTAssertEqual(seen.first?.pending, ["slow"])
        XCTAssertEqual(seen.last?.items.map(\.item), ["slow-item", "fast-item"], "Server order, not arrival order")
        XCTAssertTrue(seen.last?.isComplete == true)
    }

    func testAFailedServerIsNotAnEmptyAnswer() async {
        let seen = await run([("down", nil), ("up", 0.01)])
        XCTAssertEqual(seen.last?.failed, ["down"])
        XCTAssertEqual(seen.last?.succeeded, ["up"])
        XCTAssertNil(seen.last?.lists["down"], "Nothing is recorded for a server that failed")
    }

    func testTheHardDeadlineGivesUp() async {
        let started = Date()
        let seen = await run([("stuck", 30), ("up", 0.01)])
        XCTAssertLessThan(Date().timeIntervalSince(started), 3)
        XCTAssertEqual(seen.last?.failed, ["stuck"])
        XCTAssertTrue(seen.last?.isComplete == true)
    }

    func testSlowAndRefusedAreReported() async {
        let reports = Reports()
        let sources: [(id: String, source: Int)] = [("slow", 1), ("refused", 2), ("fast", 3)]
        _ = await PlexFanOut.all(sources, timing: timing, report: { id, report in reports.add(id, report) }, fetch: { id, _ in
            if id == "refused" { throw PlexServerError.httpError(statusCode: 401) }
            if id == "slow" { try await Task.sleep(nanoseconds: 500_000_000) }
            return [id]
        })
        XCTAssertEqual(reports.kinds["slow"], ["slow", "answered"])
        XCTAssertEqual(reports.kinds["refused"], ["refused"])
        XCTAssertEqual(reports.kinds["fast"], ["answered"])
    }

    func testNoServers() async {
        let seen = await run([])
        XCTAssertEqual(seen.count, 1)
        XCTAssertTrue(seen[0].isComplete)
    }

    private final class Reports: @unchecked Sendable {
        private let lock = NSLock()
        private(set) var kinds: [String: [String]] = [:]
        func add(_ id: String, _ report: PlexFanOut.Report) {
            lock.lock(); defer { lock.unlock() }
            switch report {
            case .answered: kinds[id, default: []].append("answered")
            case .slow: kinds[id, default: []].append("slow")
            case let .failed(refused): kinds[id, default: []].append(refused ? "refused" : "failed")
            }
        }
    }
}

final class PlexTitleIdentityTests: XCTestCase {
    private let matrixA = item(#"{"ratingKey":"1","type":"movie","title":"The Matrix","guid":"plex://movie/5d776825880197001ec9038c","Guid":[{"id":"imdb://tt0133093"},{"id":"tmdb://603"}]}"#)
    private let matrixB = item(#"{"ratingKey":"900","type":"movie","title":"Matrix","guid":"plex://movie/5d776825880197001ec9038c","Guid":[{"id":"tmdb://603"}]}"#)
    private let matrixLegacy = item(#"{"ratingKey":"42","type":"movie","title":"The Matrix (1999)","guid":"com.plexapp.agents.imdb://tt0133093?lang=en"}"#)
    private let extended = item(#"{"ratingKey":"7","type":"movie","title":"The Matrix","editionTitle":"Extended","guid":"plex://movie/5d776825880197001ec9038c","Guid":[{"id":"tmdb://603"}]}"#)
    private let homeVideo = item(#"{"ratingKey":"8","type":"movie","title":"The Matrix","guid":"local://8"}"#)
    private let showWithSameNumber = item(#"{"ratingKey":"9","type":"show","title":"Other","Guid":[{"id":"tmdb://603"}]}"#)

    func testSameFilmOnTwoServers() {
        XCTAssertFalse(PlexTitleIdentity.keys(for: matrixA).isDisjoint(with: PlexTitleIdentity.keys(for: matrixB)))
    }

    func testLegacyAgentMatchesByItsExternalId() {
        XCTAssertFalse(PlexTitleIdentity.keys(for: matrixA).isDisjoint(with: PlexTitleIdentity.keys(for: matrixLegacy)))
    }

    func testEditionsStayApart() {
        XCTAssertTrue(PlexTitleIdentity.keys(for: matrixA).isDisjoint(with: PlexTitleIdentity.keys(for: extended)))
    }

    func testANameNeverMatches() {
        XCTAssertTrue(PlexTitleIdentity.keys(for: homeVideo).isEmpty)
    }

    func testAFilmAndAShowWithTheSameNumberAreDifferent() {
        XCTAssertTrue(PlexTitleIdentity.keys(for: matrixA).isDisjoint(with: PlexTitleIdentity.keys(for: showWithSameNumber)))
    }

    func testEpisodeByShowAndNumbers() {
        let a = item(#"{"ratingKey":"10","type":"episode","title":"Pilot","parentIndex":1,"index":1,"guid":"plex://episode/aaa","grandparentGuid":"plex://show/5d9c086c02391c001f588d1f"}"#)
        let b = item(#"{"ratingKey":"20","type":"episode","title":"Episode 1","parentIndex":1,"index":1,"guid":"local://20","grandparentGuid":"plex://show/5d9c086c02391c001f588d1f"}"#)
        let other = item(#"{"ratingKey":"21","type":"episode","title":"Episode 2","parentIndex":1,"index":2,"guid":"local://21","grandparentGuid":"plex://show/5d9c086c02391c001f588d1f"}"#)
        XCTAssertFalse(PlexTitleIdentity.keys(for: a).isDisjoint(with: PlexTitleIdentity.keys(for: b)))
        XCTAssertTrue(PlexTitleIdentity.keys(for: a).isDisjoint(with: PlexTitleIdentity.keys(for: other)))
    }

    func testGroupingKeepsOrderAndFollowsChains() {
        // A and legacy share imdb; A and B share tmdb: all three are one title.
        let items = [homeVideo, matrixLegacy, extended, matrixB, matrixA]
        let groups = PlexTitleIdentity.group(items) { PlexTitleIdentity.keys(for: $0) }
        XCTAssertEqual(groups.map { $0.map(\.ratingKey) }, [["8"], ["42", "900", "1"], ["7"]])
    }
}

final class PlexCopyRankerTests: XCTestCase {
    private func copy(_ name: String, _ height: Int, _ range: PlexCopyQuality.Range? = nil, bitrate: Int = 0, rank: Int = 0, relay: Bool = false) -> PlexCopyCandidate<String> {
        PlexCopyCandidate(payload: name, quality: PlexCopyQuality(height: height, range: range, bitrate: bitrate), serverRank: rank, viaRelay: relay)
    }

    func testBestQualityPrefersResolutionThenRangeThenBitrate() {
        let copies = [
            copy("1080", 1080, .sdr, bitrate: 30000),
            copy("4k-hdr", 2160, .hdr, bitrate: 60000),
            copy("4k-dv-small", 2160, .dolbyVision, bitrate: 20000),
            copy("4k-dv-big", 2160, .dolbyVision, bitrate: 70000),
        ]
        XCTAssertEqual(PlexCopyRanker.ranked(copies, preference: .bestQuality).map(\.payload), ["4k-dv-big", "4k-dv-small", "4k-hdr", "1080"])
    }

    func testADirectServerBeatsARelay() {
        let copies = [copy("relay-4k", 2160, .dolbyVision, relay: true), copy("direct-1080", 1080, .sdr, rank: 1)]
        XCTAssertEqual(PlexCopyRanker.best(copies, preference: .bestQuality), "direct-1080")
    }

    func testServerOrderIgnoresQuality() {
        let copies = [copy("second-4k", 2160, .dolbyVision, rank: 1), copy("first-1080", 1080, .sdr, rank: 0)]
        XCTAssertEqual(PlexCopyRanker.best(copies, preference: .serverOrder), "first-1080")
        XCTAssertEqual(PlexCopyRanker.best(copies, preference: .bestQuality), "second-4k")
    }

    func testEqualCopiesGoToTheViewersFirstServer() {
        let copies = [copy("b", 1080, rank: 2), copy("a", 1080, rank: 1)]
        XCTAssertEqual(PlexCopyRanker.best(copies, preference: .bestQuality), "a")
    }

    func testUnknownRangeDoesNotDecide() {
        // A list response without streams must not lose to a known-SDR copy of the same size.
        XCTAssertFalse(PlexCopyQuality(height: 2160, range: .sdr, bitrate: 10).isBetter(than: PlexCopyQuality(height: 2160, range: nil, bitrate: 20)))
    }

    func testQualityFromAPlexItem() {
        let film = item(#"{"ratingKey":"1","type":"movie","Media":[{"id":1,"width":1920,"height":800,"bitrate":9000,"Part":[{"id":1,"size":100}]},{"id":2,"width":3840,"height":1608,"bitrate":54000,"Part":[{"id":2,"size":900,"Stream":[{"id":5,"streamType":1,"displayTitle":"4K DoVi/HDR10 (HEVC Main 10)"}]}]}]}"#)
        let quality = PlexCopyQuality(film)
        XCTAssertEqual(quality.height, 2160)
        XCTAssertEqual(quality.range, .dolbyVision)
        XCTAssertEqual(quality.label, "4K · Dolby Vision · 54 Mbps")
        XCTAssertEqual(PlexCopyQuality.range(displayTitle: "4K HDR10+ (HEVC Main 10)"), .hdr10Plus)
        XCTAssertEqual(PlexCopyQuality.range(displayTitle: "1080p (H.264)"), .sdr)
    }

    @MainActor
    func testTheBestFileOfAnEntryPlaysUnlessAnotherIsPicked() {
        let film = item(#"{"ratingKey":"7","type":"movie","Media":[{"id":1,"width":1920,"height":800,"bitrate":9000},{"id":2,"width":3840,"height":1608,"bitrate":54000},{"id":3,"width":3840,"height":1608,"bitrate":54000}]}"#)
        XCTAssertEqual(PlexVersions.best(in: film), 1, "the first of two equal files")
        XCTAssertEqual(PlexVersions.index(for: "plex:7", in: film), 1)
        PlexVersions.pick(0, for: "plex:7")
        XCTAssertEqual(PlexVersions.index(for: "7", in: film), 0)
        PlexVersions.pick(9, for: "7")
        XCTAssertEqual(PlexVersions.index(for: "plex:7", in: film), 1, "a pick the entry no longer has")
        PlexVersions.pick(nil, for: "plex:7")
        XCTAssertNil(PlexVersions.picked(for: "7"))
        let single = item(#"{"ratingKey":"8","type":"movie","Media":[{"id":1,"width":1920,"height":800}]}"#)
        XCTAssertEqual(PlexVersions.best(in: single), 0)
        XCTAssertEqual(PlexVersions.best(in: item(#"{"ratingKey":"9","type":"show"}"#)), 0)
    }
}

final class PlexMergeTests: XCTestCase {
    override func setUp() { PlexRef.homeServerId = "home" }
    override func tearDown() { PlexRef.homeServerId = nil }

    private func facts(_ serverId: String?) -> PlexMerge.ServerFacts {
        PlexMerge.ServerFacts(rank: serverId == nil ? 0 : 1, viaRelay: false)
    }

    private let homeMatrix = item(#"{"ratingKey":"1","type":"movie","title":"The Matrix","duration":8160000,"viewOffset":100,"lastViewedAt":10,"addedAt":5,"Guid":[{"id":"tmdb://603"}],"Media":[{"id":1,"width":1920,"height":800,"bitrate":9000}]}"#)
    private let otherMatrix = item(#"{"ratingKey":"other:9","type":"movie","title":"The Matrix","duration":8160500,"viewOffset":4000,"lastViewedAt":50,"addedAt":90,"Guid":[{"id":"tmdb://603"}],"Media":[{"id":2,"width":3840,"height":1600,"bitrate":50000}]}"#)
    private let homeOnly = item(#"{"ratingKey":"2","type":"movie","title":"Heat","lastViewedAt":30,"addedAt":40,"Guid":[{"id":"tmdb://949"}]}"#)

    func testTheSameTitleIsOneEntryWithItsCopies() {
        let merged = PlexMerge.merge([homeMatrix, homeOnly, otherMatrix], preference: .bestQuality, facts: facts)
        XCTAssertEqual(merged.map(\.item.title), ["The Matrix", "Heat"])
        XCTAssertEqual(merged[0].item.ratingKey, "other:9", "The 4K copy plays")
        XCTAssertEqual(merged[0].copies.map(\.ratingKey), ["other:9", "1"])
        XCTAssertEqual(merged[1].copies.count, 1)
    }

    func testServerOrderPicksTheHomeCopy() {
        let merged = PlexMerge.merge([homeMatrix, otherMatrix], preference: .serverOrder, facts: facts)
        XCTAssertEqual(merged[0].item.ratingKey, "1")
        XCTAssertEqual(merged[0].item.viewOffset, 4000, "It resumes where the other copy was left")
    }

    func testAnotherCutKeepsItsOwnPosition() {
        let longer = item(#"{"ratingKey":"other:9","type":"movie","duration":9000000,"viewOffset":4000,"lastViewedAt":50,"Guid":[{"id":"tmdb://603"}]}"#)
        let merged = PlexMerge.merge([homeMatrix, longer], preference: .serverOrder, facts: facts)
        XCTAssertEqual(merged[0].item.viewOffset, 100)
    }

    func testOrders() {
        let items = [homeMatrix, homeOnly, otherMatrix]
        XCTAssertEqual(PlexMerge.merge(items, order: .lastViewed, preference: .bestQuality, facts: facts).map(\.item.title), ["The Matrix", "Heat"])
        XCTAssertEqual(PlexMerge.merge([homeMatrix, homeOnly], order: .lastViewed, preference: .bestQuality, facts: facts).map(\.item.title), ["Heat", "The Matrix"])
        XCTAssertEqual(PlexMerge.merge(items, order: .added, preference: .bestQuality, facts: facts).map(\.item.title), ["The Matrix", "Heat"])
    }
}

final class PlexLibraryFilterTests: XCTestCase {
    override func setUp() { PlexRef.homeServerId = "home" }
    override func tearDown() { PlexRef.homeServerId = nil }

    func testAnEmptyListShowsEverything() {
        let filter = PlexLibraryFilter(enabledKeys: [])
        XCTAssertTrue(filter.shows("1"))
        XCTAssertTrue(filter.shows("other:1"))
    }

    func testAnOldListNamesTheHomeServerOnly() {
        // Written before several servers: library 1 on, library 2 off.
        let filter = PlexLibraryFilter(enabledKeys: ["1"])
        XCTAssertTrue(filter.shows("1"))
        XCTAssertFalse(filter.shows("2"))
        // A server that joined later was never edited: all on.
        XCTAssertTrue(filter.shows("other:1"))
        XCTAssertTrue(filter.shows("other:2"))
    }

    func testSwitchingOneOffStoresTheRestOfEveryServer() {
        let all = ["1", "2", "other:1", "other:2"]
        let stored = PlexLibraryFilter(enabledKeys: []).storing("other:2", on: false, all: all)
        XCTAssertEqual(stored, ["1", "2", "other:1"])
        let filter = PlexLibraryFilter(enabledKeys: stored)
        XCTAssertFalse(filter.shows("other:2"))
        XCTAssertTrue(filter.shows("other:1"))
        // Back on: no restriction again.
        XCTAssertEqual(filter.storing("other:2", on: true, all: all), [])
    }

    func testAServerWithEveryLibraryOffStaysOff() {
        let all = ["1", "other:1", "other:2"]
        var stored = PlexLibraryFilter(enabledKeys: []).storing("other:1", on: false, all: all)
        stored = PlexLibraryFilter(enabledKeys: stored).storing("other:2", on: false, all: all)
        let filter = PlexLibraryFilter(enabledKeys: stored)
        XCTAssertTrue(filter.shows("1"))
        XCTAssertFalse(filter.shows("other:1"))
        XCTAssertFalse(filter.shows("other:2"))
        // The same for the home server.
        let home = PlexLibraryFilter(enabledKeys: PlexLibraryFilter(enabledKeys: []).storing("1", on: false, all: all))
        XCTAssertFalse(home.shows("1"))
        XCTAssertTrue(home.shows("other:1"))
    }

    func testAnOfflineServersChoicesAreKept() {
        // "gone" had library 2 hidden; it is offline while the viewer edits the others.
        let before = PlexLibraryFilter(enabledKeys: ["1", "2", "gone:1"])
        let stored = before.storing("2", on: false, all: ["1", "2"])
        let after = PlexLibraryFilter(enabledKeys: stored)
        XCTAssertFalse(after.shows("2"))
        XCTAssertTrue(after.shows("gone:1"))
        XCTAssertFalse(after.shows("gone:2"))
    }
}

final class PlexMergedCollectionTests: XCTestCase {
    private func collection(_ key: String, _ title: String, count: Int) throws -> PlexCollection {
        try JSONDecoder().decode(PlexCollection.self, from: Data(#"{"ratingKey":"\#(key)","title":"\#(title)","childCount":\#(count)}"#.utf8))
    }

    func testTheSameNameOnTwoServersIsOneEntry() throws {
        let merged = PlexMerge.collections([
            (serverId: "a", item: try collection("501", "Favorites", count: 2)),
            (serverId: "a", item: try collection("502", "Alpha Picks", count: 1)),
            (serverId: "b", item: try collection("b:501", "favorites ", count: 5)),
        ])
        XCTAssertEqual(merged.map(\.title), ["Favorites", "Alpha Picks"])
        XCTAssertEqual(merged[0].keys, ["501", "b:501"])
        XCTAssertEqual(merged[0].childCount, 5)
        XCTAssertEqual(merged[0].id, "501")
    }

    func testTheSameNameTwiceOnOneServerStaysTwo() throws {
        let merged = PlexMerge.collections([
            (serverId: "a", item: try collection("1", "Marvel", count: 2)),
            (serverId: "a", item: try collection("2", "Marvel", count: 3)),
            (serverId: "b", item: try collection("b:9", "Marvel", count: 4)),
        ])
        XCTAssertEqual(merged.map(\.keys), [["1", "b:9"], ["2"]])
    }
}

// MARK: - Copies of one title

final class PlexCopiesTests: XCTestCase {
    override func setUp() { PlexRef.homeServerId = "home" }
    override func tearDown() { PlexRef.homeServerId = nil }

    private func copy(_ json: String, server: String, route: PlexEndpointPicker.Route = .local, file: Int = 0) -> PlexCopy {
        let media = item(json)
        let quality = media.media.count > 1 ? PlexCopyQuality(media.media[file]) : PlexCopyQuality(media)
        return PlexCopy(item: media, serverId: server, serverName: server.capitalized, route: route, quality: quality,
                        mediaIndex: file, versions: media.media.count)
    }

    func testEachFileOfAnEntryIsItsOwnCopyOfTheSameEntry() {
        let json = #"{"ratingKey":"other:7","type":"movie","Media":[{"id":1,"width":1920,"height":800,"bitrate":9000,"Part":[{"id":1,"size":8000000000}]},{"id":2,"width":3840,"height":1608,"bitrate":54000,"editionTitle":"Extended","Part":[{"id":2,"size":65712000000}]}]}"#
        let small = copy(json, server: "other", file: 0)
        let large = copy(json, server: "other", file: 1)
        XCTAssertNotEqual(small.id, large.id)
        XCTAssertEqual(small.playId, "plex:other:7")
        XCTAssertEqual(large.playId, small.playId)
        XCTAssertEqual(large.key, small.key)
        XCTAssertEqual(small.qualityLine, "1080p · 9 Mbps · 7.5 GB")
        XCTAssertEqual(large.qualityLine, "Extended · 4K · 54 Mbps · 61.2 GB")
    }

    func testACopySaysItsPictureSizeAndRoute() {
        let far = copy(#"{"ratingKey":"other:7","type":"movie","Media":[{"id":1,"width":3840,"height":1608,"bitrate":54000,"Part":[{"id":1,"size":65712000000,"Stream":[{"id":1,"streamType":1,"displayTitle":"4K DoVi/HDR10 (HEVC Main 10)"}]}]}]}"#, server: "other", route: .relay)
        XCTAssertEqual(far.id, "plex:other:7")
        XCTAssertEqual(far.qualityLine, "4K · Dolby Vision · 54 Mbps · 61.2 GB")
        XCTAssertEqual(far.detailLine, "4K · Dolby Vision · 54 Mbps · 61.2 GB · Plex relay")
        let near = copy(#"{"ratingKey":"7","type":"movie","Media":[{"id":1,"width":1920,"height":1080,"bitrate":8000,"Part":[{"id":1,"size":150000000}]}]}"#, server: "home")
        XCTAssertEqual(near.id, "plex:7")
        XCTAssertEqual(near.detailLine, "1080p · 8 Mbps · 143 MB")
    }

    func testTheLatestPositionComesFromACopyOfTheSameLength() {
        let best = copy(#"{"ratingKey":"other:7","type":"movie","duration":6000000,"viewOffset":100000,"lastViewedAt":100}"#, server: "other")
        let newer = copy(#"{"ratingKey":"7","type":"movie","duration":6010000,"viewOffset":900000,"lastViewedAt":200}"#, server: "home")
        XCTAssertEqual([best, newer].latestProgress(for: best)?.viewOffset, 900000)
        XCTAssertNil([best, newer].latestProgress(for: newer), "the most recent copy keeps its own position")
        let otherCut = copy(#"{"ratingKey":"7","type":"movie","duration":7200000,"viewOffset":900000,"lastViewedAt":200}"#, server: "home")
        XCTAssertNil([best, otherCut].latestProgress(for: best), "another cut's position does not apply")
    }

    func testEpisodesOfOneSeasonFoldByNumber() {
        // The same episode on two servers: the better picture plays, the watched state comes from where it was watched.
        let home = item(#"{"ratingKey":"222","type":"episode","index":2,"duration":1500000,"viewCount":1,"lastViewedAt":300,"Media":[{"id":1,"width":1920,"height":1080,"bitrate":5000}]}"#)
        let other = item(#"{"ratingKey":"other:322","type":"episode","index":2,"duration":1500000,"Media":[{"id":1,"width":3840,"height":2160,"bitrate":20000}]}"#)
        let folded = PlexMerge.fold([[home, other]], preference: .bestQuality) { $0 == nil ? .init(rank: 0, viaRelay: false) : .init(rank: 1, viaRelay: false) }
        XCTAssertEqual(folded.count, 1)
        XCTAssertEqual(folded[0].item.ratingKey, "other:322")
        XCTAssertEqual(folded[0].item.viewCount, 1)
        XCTAssertEqual(folded[0].copies.count, 2)
        let byOrder = PlexMerge.fold([[home, other]], preference: .serverOrder) { $0 == nil ? .init(rank: 0, viaRelay: false) : .init(rank: 1, viaRelay: false) }
        XCTAssertEqual(byOrder[0].item.ratingKey, "222")
    }
}

// MARK: - Watch state kept for a server that is away

@MainActor
final class PlexWatchSyncTests: XCTestCase {
    func testATitleCanBeFoundAgainFromWhatIsKept() throws {
        let episode = item(#"{"ratingKey":"other:322","type":"episode","title":"Second","index":2,"parentIndex":1,"duration":1500000,"guid":"plex://episode/abc","grandparentGuid":"plex://show/xyz","grandparentTitle":"Shared Show","Guid":[{"id":"tvdb://9000102"}]}"#)
        let identity = PlexWatchSync.Identity(episode, showKeys: ["show:tmdb:900010"])
        let data = try JSONEncoder().encode(PlexWatchSync.Pending(account: "main", serverId: "home", identity: identity, change: .position(61000), date: Date()))
        let back = try JSONDecoder().decode(PlexWatchSync.Pending.self, from: data)
        XCTAssertEqual(back.change, .position(61000))
        XCTAssertLessThan(data.count, 700, "200 of these must fit in the app's defaults")
        let rebuilt = try XCTUnwrap(back.identity.item)
        XCTAssertNil(rebuilt.ratingKey, "the key of another server is not kept")
        XCTAssertEqual(rebuilt.type, "episode")
        XCTAssertEqual(rebuilt.grandparentGuid, "plex://show/xyz")
        XCTAssertEqual(rebuilt.grandparentTitle, "Shared Show")
        XCTAssertEqual(rebuilt.parentIndex, 1)
        XCTAssertEqual(rebuilt.index, 2)
        XCTAssertEqual(PlexTitleIdentity.keys(for: rebuilt), PlexTitleIdentity.keys(for: episode))
        XCTAssertTrue(identity.isSame(as: back.identity))
    }

    func testNothingIsKeptWithoutAnotherServer() async {
        let defaults = UserDefaults(suiteName: "PlexWatchSyncTests")!
        defaults.removePersistentDomain(forName: "PlexWatchSyncTests")
        let sync = PlexWatchSync(pool: PlexServerPool(), defaults: defaults)
        XCTAssertEqual(sync.pendingCount, 0)
        // No other server: nothing to copy, nothing kept.
        sync.marked(.watched, key: "plex:7")
        await sync.settle()
        XCTAssertEqual(sync.pendingCount, 0)
        sync.forget()
        XCTAssertEqual(sync.pendingCount, 0)
    }
}
