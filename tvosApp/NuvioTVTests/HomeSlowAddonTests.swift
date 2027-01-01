import XCTest
@testable import NuvioTV

/// Home whose only add-on does not answer for its catalogs in time. The rows are asked for once
/// Home counts as loaded: each one that failed left the page, which ended up empty with no
/// error, no Retry and nothing that could take focus.
final class HomeSlowAddonTests: XCTestCase {
    /// An add-on with two catalogs. One in `held` is answered once released, the other times out.
    private final class FixtureURLProtocol: URLProtocol, @unchecked Sendable {
        nonisolated(unsafe) static var held: Set<String> = []
        private static let lock = NSLock()
        nonisolated(unsafe) private static var waiting: [String: FixtureURLProtocol] = [:]

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            let name = request.url!.deletingPathExtension().lastPathComponent
            if name == "manifest" {
                answer(#"{"id":"slow","name":"Slow","types":["movie"],"catalogs":[{"type":"movie","id":"one"},{"type":"movie","id":"two"}]}"#)
            } else if Self.held.contains(name) {
                Self.lock.withLock { Self.waiting[name] = self }
            } else {
                client?.urlProtocol(self, didFailWithError: URLError(.timedOut))
            }
        }

        override func stopLoading() {}

        static func release(_ name: String) {
            held.remove(name)
            lock.withLock { waiting.removeValue(forKey: name) }?
                .answer(#"{"metas":[{"id":"\#(name)-1","type":"movie","name":"\#(name)"}]}"#)
        }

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
        let manifestURL = "https://slow.invalid/manifest.json"
        let settings = ProfileSettings.current
        settings.set(true, forKey: SettingsKey.cinemetaDisabled)
        settings.set("[{\"url\":\"\(manifestURL)\",\"enabled\":true}]", forKey: SettingsKey.streamAddonManifestStates)
        settings.set(manifestURL, forKey: SettingsKey.streamAddonManifestURLs)

        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FixtureURLProtocol.self]
        session = URLSession(configuration: configuration)
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
        FixtureURLProtocol.held = []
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
}
