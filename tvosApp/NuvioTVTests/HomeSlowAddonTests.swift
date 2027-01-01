import SwiftUI
import XCTest
@testable import NuvioTV

/// Home whose only add-on does not answer for its catalogs in time. The rows are asked for once
/// Home counts as loaded: each one that failed left the page, which ended up empty with no
/// error, no Retry and nothing that could take focus.
final class HomeSlowAddonTests: XCTestCase {
    /// A catalog in `answers` has one title, one in `held` is answered once released, any other
    /// fails with `failure`.
    private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var catalogsByHost: [String: [String]] = [:]
        nonisolated(unsafe) static var answers: Set<String> = []
        nonisolated(unsafe) static var held: Set<String> = []
        nonisolated(unsafe) static var failure = URLError.Code.timedOut
        private static let lock = NSLock()
        nonisolated(unsafe) private static var waiting: [String: FixtureURLProtocol] = [:]

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let name = request.url!.deletingPathExtension().lastPathComponent
            let host = request.url!.host!
            if name == "manifest" && !Self.held.contains(host) {
                let catalogs = (Self.catalogsByHost[host] ?? []).map { #"{"type":"movie","id":"\#($0)"}"# }.joined(separator: ",")
                answer(#"{"id":"\#(host)","name":"Slow","types":["movie"],"catalogs":[\#(catalogs)]}"#)
            } else if name == "manifest" || Self.held.contains(name) {
                Self.lock.withLock { Self.waiting[name == "manifest" ? host : name] = self }
            } else if Self.answers.contains(name) {
                answer(#"{"metas":[{"id":"\#(name)-1","type":"movie","name":"\#(name)"}]}"#)
            } else {
                client?.urlProtocol(self, didFailWithError: URLError(Self.failure))
            }
        }

        override func stopLoading() {}

        static func release(_ name: String, empty: Bool = false) {
            held.remove(name)
            lock.withLock { waiting.removeValue(forKey: name) }?
                .answer(empty ? #"{"metas":[]}"# : #"{"metas":[{"id":"\#(name)-1","type":"movie","name":"\#(name)"}]}"#)
        }

        /// The add-on's manifest, held under its host.
        static func releaseManifest(_ host: String) {
            held.remove(host)
            lock.withLock { waiting.removeValue(forKey: host) }?.startLoading()
        }

        static func fail(_ name: String) {
            guard let request = lock.withLock({ waiting.removeValue(forKey: name) }) else { return }
            request.client?.urlProtocol(request, didFailWithError: URLError(failure))
        }

        static func isWaiting(_ name: String) -> Bool { lock.withLock { waiting[name] != nil } }

        private func answer(_ body: String) {
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(body.utf8))
            client?.urlProtocolDidFinishLoading(self)
        }
    }

    private var profileID = ""
    private var session: URLSession!

    override func setUp() async throws {
        try await super.setUp()
        profileID = "home-slow-addon-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        ProfileSettings.current.set(true, forKey: SettingsKey.cinemetaDisabled)
        install(["slow.invalid": ["one", "two"]])

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        session = URLSession(configuration: configuration)
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
        FixtureURLProtocol.answers = []
        FixtureURLProtocol.held = []
        FixtureURLProtocol.failure = .timedOut
    }

    override func tearDown() async throws {
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
        session.invalidateAndCancel()
        let settings = ProfileSettings.current
        TVHomeCatalogOrder.clearOrder()
        HomeCatalogPayloadStore.removeAll(in: settings, profileID: profileID)
        ProfileSettings.clearActiveProfile()
        settings.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        try await super.tearDown()
    }

    private func install(_ addons: KeyValuePairs<String, [String]>) {
        FixtureURLProtocol.catalogsByHost = Dictionary(uniqueKeysWithValues: addons.map { ($0.key, $0.value) })
        let urls = addons.map { "https://\($0.key)/manifest.json" }
        let settings = ProfileSettings.current
        settings.set("[" + urls.map { #"{"url":"\#($0)","enabled":true}"# }.joined(separator: ",") + "]",
                     forKey: SettingsKey.streamAddonManifestStates)
        settings.set(urls.joined(separator: "\n"), forKey: SettingsKey.streamAddonManifestURLs)
        settings.set(urls[0], forKey: SettingsKey.streamAddonManifestURL)
    }

    private func key(grid: Bool) -> TVHomeMainCatalogLoadKey {
        TVHomeMainCatalogLoadKey(
            identity: TVHomeContentIdentity(profileId: profileID, catalogRevision: 0),
            catalogInputSignature: "", tmdbSettingsKey: "", isGridLayout: grid
        )
    }

    @MainActor
    private func wait(for store: TVHomeStore, _ what: String, until done: (TVHomeStore) -> Bool) async throws {
        for _ in 0..<600 where !done(store) { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(done(store), what)
    }

    private func titles(_ store: TVHomeStore) -> [String] { store.sections.flatMap(\.items).map(\.name) }

    /// In the row layouts as in the grid ones, which load all their rows before they are done.
    @MainActor
    func testTheErrorShowsBehindASlowRowAndLeavesWhenItComes() async throws {
        for grid in [false, true] {
            FixtureURLProtocol.held = ["two"]
            let store = TVHomeStore()
            let load = Task { await store.loadMainCatalog(for: key(grid: grid), forceReload: true, automaticallyRetry: true) }
            try await wait(for: store, "no error, grid: \(grid)") { $0.mainCatalogErrorMessage != nil }
            XCTAssertEqual(titles(store), [])
            // A Home with Continue Watching does not move its rows for an error that may leave.
            XCTAssertTrue(store.isMainCatalogLoadRunning || store.isAskingForOtherRows)

            FixtureURLProtocol.release("two")
            try await wait(for: store, "no row, grid: \(grid)") { self.titles($0) == ["two"] }
            XCTAssertNil(store.mainCatalogErrorMessage)
            store.reset()
            await load.value
        }
    }

    /// A row that fails at once says nothing of the next one: no error before that one answers.
    @MainActor
    func testTheErrorWaitsForTheRowsAfterAFastFailure() async throws {
        FixtureURLProtocol.failure = .badServerResponse
        FixtureURLProtocol.held = ["two"]
        let store = TVHomeStore()
        await store.loadMainCatalog(for: key(grid: false), forceReload: true, automaticallyRetry: true)
        try await Task.sleep(for: .seconds(3))
        XCTAssertNil(store.mainCatalogErrorMessage)

        FixtureURLProtocol.release("two", empty: true)
        try await wait(for: store, "no error") { $0.mainCatalogErrorMessage != nil }
        XCTAssertFalse(store.isAskingForOtherRows)
    }

    /// Only the first four rows are asked for at launch.
    @MainActor
    func testHomeAsksForTheNextRowsWhenTheFirstOnesFail() async throws {
        install(["slow.invalid": ["one", "two", "three", "four", "five", "six"]])
        FixtureURLProtocol.answers = ["six"]
        FixtureURLProtocol.failure = .badServerResponse
        let store = TVHomeStore()
        await store.loadMainCatalog(for: key(grid: false), forceReload: true, automaticallyRetry: true)
        try await wait(for: store, "no row") { self.titles($0) == ["six"] }
        XCTAssertNil(store.mainCatalogErrorMessage)
    }

    /// An add-on that hangs, listed first: the next one is asked as soon as it had its time.
    @MainActor
    func testAnotherAddonIsAskedBeforeTheOtherRowsOfASlowOne() async throws {
        install(["slow.invalid": ["one", "two", "three", "four", "five", "six"], "fast.invalid": ["seven"]])
        FixtureURLProtocol.answers = ["seven"]
        FixtureURLProtocol.held = ["one", "two", "three", "four", "five", "six", "fast.invalid"]
        let store = TVHomeStore()
        let load = Task { await store.loadMainCatalog(for: key(grid: false), forceReload: true, automaticallyRetry: true) }
        try await wait(for: store, "the slow add-on is not asked") { _ in FixtureURLProtocol.isWaiting("one") }
        // Read second, so that its row is past the four asked for at launch.
        FixtureURLProtocol.releaseManifest("fast.invalid")
        await load.value
        FixtureURLProtocol.fail("one")
        try await wait(for: store, "neither") { !self.titles($0).isEmpty || $0.mainCatalogErrorMessage != nil }
        XCTAssertEqual(titles(store), ["seven"])
    }

    /// Rows that failed at once, while another add-on's list of catalogs is on its way.
    @MainActor
    func testTheErrorWaitsForAnAddonStillBeingRead() async throws {
        install(["slow.invalid": ["one"], "late.invalid": ["two"]])
        FixtureURLProtocol.failure = .badServerResponse
        FixtureURLProtocol.held = ["late.invalid"]
        let store = TVHomeStore()
        let load = Task { await store.loadMainCatalog(for: key(grid: false), forceReload: true, automaticallyRetry: true) }
        try await wait(for: store, "no failure") { $0.emptyHomeFailure != nil }
        try await Task.sleep(for: .seconds(3))
        XCTAssertNil(store.mainCatalogErrorMessage)
        FixtureURLProtocol.releaseManifest("late.invalid")
        try await wait(for: store, "no error") { $0.mainCatalogErrorMessage != nil }
        await load.value
    }

    @MainActor
    func testASlowAddonBesideOneThatAnsweredIsNoError() async throws {
        install(["slow.invalid": ["one"], "fast.invalid": ["two"]])
        FixtureURLProtocol.answers = ["two"]
        FixtureURLProtocol.held = ["one"]
        for grid in [false, true] {
            let store = TVHomeStore()
            let load = Task { await store.loadMainCatalog(for: key(grid: grid), forceReload: true, automaticallyRetry: true) }
            try await wait(for: store, "no row, grid: \(grid)") { self.titles($0) == ["two"] }
            FixtureURLProtocol.fail("one")
            try await Task.sleep(for: .seconds(3))
            XCTAssertNil(store.mainCatalogErrorMessage, "grid: \(grid)")
            store.reset()
            await load.value
        }
    }

    /// Retry while the other rows are still asked for. Anything else that loads Home then (back
    /// from Settings) joins that load, and its error stays.
    @MainActor
    func testOnlyRetryStartsALoadThatShowsItsErrorOver() async throws {
        for grid in [false, true] {
            FixtureURLProtocol.held = ["two"]
            FixtureURLProtocol.answers = []
            let store = TVHomeStore()
            let first = Task { await store.loadMainCatalog(for: key(grid: grid), forceReload: true, automaticallyRetry: true) }
            try await wait(for: store, "no error, grid: \(grid)") { $0.mainCatalogErrorMessage != nil }
            if grid {
                let joined = Task { await store.loadMainCatalog(for: key(grid: grid), forceReload: true, automaticallyRetry: true) }
                try await Task.sleep(for: .milliseconds(300))
                XCTAssertNotNil(store.mainCatalogErrorMessage)
                joined.cancel()
            }

            FixtureURLProtocol.held = ["one"]
            FixtureURLProtocol.answers = ["two"]
            store.stopMainCatalogLoad()
            let retry = Task { await store.loadMainCatalog(for: key(grid: grid), forceReload: true, automaticallyRetry: true) }
            try await wait(for: store, "the error stays, grid: \(grid)") { $0.mainCatalogErrorMessage == nil }
            XCTAssertEqual(titles(store), [], "Retry waited for the first load")
            try await wait(for: store, "not asked again, grid: \(grid)") { _ in FixtureURLProtocol.isWaiting("one") }
            FixtureURLProtocol.release("one")
            try await wait(for: store, "no row, grid: \(grid)") { self.titles($0) == ["one", "two"] }
            XCTAssertNil(store.mainCatalogErrorMessage)
            await first.value
            await retry.value
        }
    }

    /// The page: Retry is there and has focus, in both kinds of layout.
    @MainActor
    func testRetryHasFocusOnTheEmptyHome() async throws {
        for layout in ["Modern", "TV App"] {
            ProfileSettings.current.set(layout, forKey: SettingsKey.homeLayout)
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let window = UIWindow(windowScene: try XCTUnwrap(scene))
            let store = TVHomeStore()
            window.rootViewController = UIHostingController(rootView: TVHomeView(
                store: store, repository: MockCatalogRepository(), isActive: true,
                isFullScreenOverlayPresented: false, isDetailsOrPlayerOverlayPresented: false,
                isVisibleCardMenuPresented: false, detailsDidDisappearGeneration: 0,
                contentIdentity: TVHomeContentIdentity(profileId: profileID, catalogRevision: 0),
                collectionsRevision: 0, sessionNeedsReauthentication: false,
                onNavigateToDetails: { _, _ in }, onPlayTitle: { _, _ in },
                onOpenCollectionFolder: { _, _ in }, onResumePlayback: { _ in }
            ).defaultAppStorage(ProfileSettings.current))
            window.makeKeyAndVisible()
            defer { window.isHidden = true }

            try await wait(for: store, "no error, \(layout)") { $0.mainCatalogErrorMessage != nil && !$0.isMainCatalogLoadRunning }
            try await wait(for: store, "no focus, \(layout)") { _ in
                UIFocusSystem.focusSystem(for: window)?.focusedItem != nil
            }
            store.reset()
        }
    }
}
