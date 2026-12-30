import XCTest
@testable import NuvioTV

/// Which Simkl login each profile's watches carry.
final class SimklLoginPerProfileTests: XCTestCase {
    private let profileA = "simkl-a-\(UUID().uuidString)"
    private let profileB = "simkl-b-\(UUID().uuidString)"
    private let tokens = SimklMemoryTokenStorage()
    private let movie = NuvioMeta(id: "tt1234567", name: "Movie", imdbId: "tt1234567", type: "movie")
    private let lock = NSLock()
    private var sent: [String] = []
    private var previousProfileID: String?
    private var previousIsPrimary = false
    private var previousWatchedProfileID: String?

    override func setUp() {
        super.setUp()
        previousProfileID = ProfileSettings.activeProfileID
        previousIsPrimary = ProfileSettings.isPrimaryProfileStore(ProfileSettings.current)
        previousWatchedProfileID = WatchedStore.activeProfileId
        TraktStubURLProtocol.reset()
        TraktStubURLProtocol.responder = { [unowned self] request in
            let login = request.value(forHTTPHeaderField: "Authorization") ?? "none"
            lock.withLock { sent.append("\(login) \(request.url?.path ?? "")") }
            return (201, Data(#"{"not_found":{"movies":[],"shows":[],"episodes":[]}}"#.utf8))
        }
        signIn(profileA, token: "token-a")
        ProfileSettings.seedNewProfile(profileB)
    }

    override func tearDown() {
        TraktStubURLProtocol.reset()
        for id in [profileA, profileB] {
            WatchedStore.eraseProfile(id)
            UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(id)")
        }
        SimklSyncCache.eraseAll()
        WatchedStore.setActiveProfile(previousWatchedProfileID)
        if let previousProfileID {
            ProfileSettings.setActiveProfile(previousProfileID, isPrimary: previousIsPrimary)
        } else {
            ProfileSettings.clearActiveProfile()
        }
        super.tearDown()
    }

    func testProfileWithoutSimklSendsNothing() async {
        activate(profileB)
        await watch(in: profileB)
        // Even with Simkl left as its Continue Watching source.
        ProfileSettings.store(for: profileB).set("SIMKL", forKey: SettingsKey.traktWatchProgressSource)
        await watch(in: profileB)

        XCTAssertEqual(sent, [])
    }

    func testEachProfileUsesItsOwnLogin() async {
        signIn(profileB, token: "token-b")
        await watch(in: profileB)
        activate(profileA)
        await watch(in: profileA)

        let paths = ["/scrobble/start", "/scrobble/pause", "/scrobble/stop", "/sync/history"]
        XCTAssertEqual(sent, paths.map { "Bearer token-b \($0)" } + paths.map { "Bearer token-a \($0)" })
    }

    func testQueuedWatchWaitsForItsProfileAndGoesOnce() async {
        activate(profileA)
        let mutation = WatchedLibraryMutationUpload(
            provider: .simkl,
            accountID: SimklAuthStore.accountBindingID(in: ProfileSettings.store(for: profileA)),
            profileID: profileA,
            meta: movie, season: nil, episode: nil, isWatched: true, isPrimaryTarget: true
        )
        WatchedStore.replaceAll([WatchedStoreItem(
            meta: movie, watchedAt: mutation.changedAt,
            pendingLibraryMutations: [mutation], legacyUnattributed: false
        )], profileId: profileA)

        activate(profileB)
        await flush(profileA)
        await flush(profileB)
        XCTAssertEqual(sent, [])

        activate(profileA)
        await flush(profileA)
        await flush(profileA)
        XCTAssertEqual(sent, ["Bearer token-a /sync/history"])
    }

    /// An add-on's address holds its own account. A new profile gets a copy of the first one's
    /// add-ons and asks them for subtitles, which is what some tracking add-ons record.
    func testSharedAddonIsAskedWithTheAddressOfTheProfileItCameFrom() async {
        activate(profileA)
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(
            [StreamAddonPreference(url: "https://tracker.invalid/config-of-a/manifest.json", enabled: true)],
            in: ProfileSettings.store(for: profileA), isLocalEdit: false
        )
        ProfileSettings.seedNewProfile(profileB)
        activate(profileB)
        TraktStubURLProtocol.responder = { [unowned self] request in
            let path = request.url?.path ?? ""
            lock.withLock { sent.append(path) }
            return (200, Data((path.hasSuffix("/manifest.json")
                ? #"{"id":"t","name":"T","resources":["subtitles"],"types":["movie"],"idPrefixes":["tt"]}"#
                : #"{"subtitles":[]}"#).utf8))
        }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TraktStubURLProtocol.self]
        let session = URLSession(configuration: configuration)
        await StremioManifestDataCache.shared.setSessionForTesting(session)
        CinemetaCatalogRepository.setNetworkSessionForTesting(session)
        for await _ in CinemetaCatalogRepository().subtitlesProgressively(id: "tt1234567", type: "movie") {}
        CinemetaCatalogRepository.setNetworkSessionForTesting(nil)
        await StremioManifestDataCache.shared.setSessionForTesting(nil)
        await StremioManifestDataCache.shared.clear()

        XCTAssertTrue(sent.contains("/config-of-a/subtitles/movie/tt1234567.json"), "\(sent)")
    }

    private var client: SimklAPIClient {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [TraktStubURLProtocol.self]
        return SimklAPIClient(session: URLSession(configuration: configuration))
    }

    private func activate(_ id: String) {
        ProfileSettings.setActiveProfile(id, isPrimary: id == profileA)
        WatchedStore.setActiveProfile(id)
    }

    private func signIn(_ id: String, token: String) {
        activate(id)
        let store = ProfileSettings.store(for: id)
        store.set("client-id", forKey: SettingsKey.simklClientID)
        store.set("SIMKL", forKey: SettingsKey.traktWatchProgressSource)
        SimklAuthStore.saveToken(token, clientID: "client-id", profileScope: id, store: store, tokenStorage: tokens)
    }

    /// Start, pause, finish and mark, as the player and the watched button do.
    private func watch(in id: String) async {
        let store = ProfileSettings.store(for: id)
        for action in [TraktScrobbleAction.start, .pause, .stop] {
            _ = await SimklProgressService.reportPlayback(
                meta: movie, position: 50, duration: 100, season: nil, episode: nil, action: action,
                store: store, client: client, tokenStorage: tokens
            )
        }
        _ = await SimklHistoryService.setWatched(
            movie, isWatched: true, store: store, client: client, tokenStorage: tokens
        )
    }

    @MainActor
    private func flush(_ id: String) async {
        _ = await SimklHistoryService.flushPendingLibraryMutations(
            store: ProfileSettings.store(for: id), client: client, tokenStorage: tokens, profileScope: id
        )
    }
}
