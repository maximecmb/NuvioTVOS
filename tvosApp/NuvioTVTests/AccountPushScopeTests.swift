import XCTest
@testable import NuvioTV

/// What waits to be pushed to the account once an account pull ends.
final class AccountPushScopeTests: XCTestCase {
    private var profileID = ""
    private var marks: [String] = []
    private var observers: [NSObjectProtocol] = []

    override func setUp() {
        super.setUp()
        profileID = "push-scope-\(UUID().uuidString)"
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        LibraryStore.setActiveProfile(profileID)
        WatchedStore.setActiveProfile(profileID)
        WatchProgressLedger.setActiveProfile(profileID)
        ContinueWatchingStore.setActiveProfile(profileID)
        ContinueWatchingDismissStore.setActiveProfile(profileID)
        waitForQueuedNotifications()
        // The notifications the sync manager turns into a push. The watched list has its own test:
        // the manager reads its generation, not its notification.
        let announced: [(String, Notification.Name)] = [
            ("settings: badges", StreamBadgeSettingsStore.changedNotification),
            ("settings: profile settings", ProfileSettings.settingsChangedNotification),
            ("settings: dismissals", ContinueWatchingDismissStore.changedNotification),
            ("library", LibraryStore.changedNotification),
            ("progress", ContinueWatchingStore.changedNotification)
        ]
        observers = announced.map { label, name in
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: nil) { [weak self] _ in
                self?.marks.append(label)
            }
        }
    }

    override func tearDown() {
        observers.forEach(NotificationCenter.default.removeObserver)
        SettingsPullStub.document = [:]
        StreamBadgeSettingsStore.removeRules(for: profileID)
        LibraryStore.eraseProfile(profileID)
        WatchedStore.eraseProfile(profileID)
        WatchProgressLedger.eraseProfile(profileID)
        LibraryStore.setActiveProfile(nil)
        WatchedStore.setActiveProfile(nil)
        WatchProgressLedger.setActiveProfile(nil)
        ContinueWatchingStore.setActiveProfile(nil)
        ContinueWatchingDismissStore.setActiveProfile(nil)
        ProfileSettings.store(for: profileID)
            .removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        ProfileSettings.clearActiveProfile()
        waitForQueuedNotifications()
        super.tearDown()
    }

    // MARK: - Proof 1: applying a pull that changed nothing leaves nothing waiting

    func testProof1SettingsPulledUnchangedMarkNothing() async throws {
        SettingsPullStub.document = ["version": 1, "features": [
            "tvos_settings": [SettingsKey.trailerSound: ["type": "boolean", "value": true]],
            "stream_badge_settings": ["show_addon_logo": ["type": "boolean", "value": true]]
        ]]
        try await pullSettings()
        await queuedNotificationsDelivered()
        marks = []

        try await pullSettings()
        await queuedNotificationsDelivered()
        XCTAssertEqual(marks, [])
    }

    func testProof1LibraryPulledUnchangedMarksNothing() {
        let rows = [
            LibraryStoreItem(meta: NuvioMeta(id: "tt1", name: "One", type: "movie"), addedAt: Date(timeIntervalSince1970: 1_700_000_000)),
            LibraryStoreItem(meta: NuvioMeta(id: "tt2", name: "Two", type: "movie"), addedAt: Date(timeIntervalSince1970: 1_700_000_000))
        ]
        LibraryStore.reconcileRemote(rows, context: LibraryStore.capturePullContext(profileId: profileID))
        waitForQueuedNotifications()
        XCTAssertEqual(marks, ["library"], "the first pull brings the rows")
        marks = []

        LibraryStore.reconcileRemote(rows, context: LibraryStore.capturePullContext(profileId: profileID))
        waitForQueuedNotifications()
        XCTAssertEqual(marks, [])
    }

    func testProof1WatchedListPulledUnchangedMarksNothing() {
        let rows = [WatchedStoreItem(
            meta: NuvioMeta(id: "tt1", name: "One", type: "movie"),
            watchedAt: Date(timeIntervalSince1970: 1_700_000_000),
            season: nil,
            episode: nil
        )]
        let before = WatchedStore.nuvioSyncChangeGeneration
        WatchedStore.reconcileNuvioSnapshot(rows, syncStartedAt: Date(), profileId: profileID, currentAccountID: "account:1")
        let afterFirst = WatchedStore.nuvioSyncChangeGeneration
        XCTAssertNotEqual(afterFirst, before, "the first pull brings the row")

        WatchedStore.reconcileNuvioSnapshot(rows, syncStartedAt: Date(), profileId: profileID, currentAccountID: "account:1")
        XCTAssertEqual(WatchedStore.nuvioSyncChangeGeneration, afterFirst)
    }

    func testProof1ProgressPulledUnchangedMarksNothing() {
        let rows = [WatchProgressRecord(
            progressKey: "tt1", contentId: "tt1", contentType: "movie", videoId: "tt1", season: nil, episode: nil,
            position: 600, duration: 6_000, lastWatchedAt: Date(timeIntervalSince1970: 1_700_000_000)
        )]
        XCTAssertTrue(WatchProgressLedger.reconcileRemote(rows, syncStartedAt: Date(), profileId: profileID).didChange)
        marks = []

        XCTAssertFalse(WatchProgressLedger.reconcileRemote(rows, syncStartedAt: Date(), profileId: profileID).didChange)
        waitForQueuedNotifications()
        XCTAssertEqual(marks, [])
        XCTAssertFalse(WatchProgressLedger.records(profileId: profileID).contains(where: \.isPendingPush))
    }

    // MARK: - Proof 2: a push that did not reach the account leaves what it carried waiting

    @MainActor
    func testProof2APushThatDidNotCompleteLeavesItsScopesWaiting() async {
        let manager = NuvioSyncManager()
        manager.pendingPushScopes = [.library]
        // No account under the test runner: the push returns without sending anything.
        await manager.executePendingPushes()
        XCTAssertEqual(manager.pendingPushScopes, [.library])
    }

    // MARK: - Helpers

    private func pullSettings() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [SettingsPullStub.self]
        let applied = try await NuvioAPIClient(session: URLSession(configuration: configuration)).pullProfileSettings(
            session: AuthSession(accessToken: "token", refreshToken: "unused", userId: "account", email: nil, expiresAt: nil),
            remoteProfileId: 1,
            localProfileId: profileID
        )
        XCTAssertTrue(applied)
    }

    private func queuedNotificationsDelivered() async {
        for _ in 0..<2 {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }
    }

    private func waitForQueuedNotifications() {
        let drained = expectation(description: "main queue drained")
        DispatchQueue.main.async { DispatchQueue.main.async { drained.fulfill() } }
        wait(for: [drained], timeout: 5)
    }
}

private final class SettingsPullStub: URLProtocol {
    static var document: [String: Any] = [:]

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        let body = try! JSONSerialization.data(withJSONObject: [["settings_json": Self.document]])
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }
}
