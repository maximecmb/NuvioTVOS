import SwiftUI
import XCTest
@testable import NuvioTV

/// The list of sources that the phone gets, beside the one the television shows.
@MainActor
final class PhoneSourceListTests: XCTestCase {
    private let profileID = "phone-source-list-\(UUID().uuidString)"
    private var previousProfile: (id: String?, isPrimary: Bool) = (nil, false)
    private var store: UserDefaults { ProfileSettings.store(for: profileID) }

    override func setUp() {
        super.setUp()
        previousProfile = (ProfileSettings.activeProfileID, ProfileSettings.isPrimaryProfileStore(ProfileSettings.current))
        ProfileSettings.setActiveProfile(profileID, isPrimary: false)
        URLProtocol.registerClass(SourcesStub.self)
    }

    override func tearDown() {
        URLProtocol.unregisterClass(SourcesStub.self)
        LastManualSourceStore.eraseAll()
        PhoneRemote.shared.video.choice = nil
        ProfileSettings.clearActiveProfile()
        if let id = previousProfile.id { ProfileSettings.setActiveProfile(id, isPrimary: previousProfile.isPrimary) }
        UserDefaults.standard.removePersistentDomain(forName: "nuvio.tv.profile.settings.\(profileID)")
        super.tearDown()
    }

    func testLastPlayedSourceKeepsItsPlaceOnThePhoneWhenItIsNotMovedToTop() async throws {
        store.set(false, forKey: SettingsKey.promoteLastPlayedSource)
        let sources = try await sourcesOnThePhone()
        XCTAssertEqual(sources.sorted(), ["A 2160p", "B 1080p", "C 720p"], "each source once")
        XCTAssertNotEqual(sources.first, "C 720p")
    }

    func testLastPlayedSourceIsFirstOnThePhoneByDefault() async throws {
        let sources = try await sourcesOnThePhone()
        XCTAssertEqual(sources.count, 3)
        XCTAssertEqual(sources.first, "C 720p")
    }

    func testLastPlayedSourceStaysOnThePhoneWhileTheTelevisionHoldsNewSourcesBack() async throws {
        store.set(false, forKey: SettingsKey.promoteLastPlayedSource)
        store.set(true, forKey: SettingsKey.rememberLastSourceFocus)
        let sources = try await sourcesOnThePhone(heldBack: true)
        XCTAssertEqual(sources.sorted(), ["A 2160p", "B 1080p", "C 720p", "D 2160p"], "each source once")
        XCTAssertNotEqual(sources.first, "C 720p")
    }

    /// - Parameter heldBack: another add-on answers once the list is up. The television keeps its source out, as it
    ///   would push down the card that has the focus; the phone shows it at once.
    private func sourcesOnThePhone(heldBack: Bool = false) async throws -> [String] {
        store.set(true, forKey: SettingsKey.recommendedStreamSort)
        store.set(false, forKey: SettingsKey.backgroundStreamPreFetch)
        let addons = ([""] + (heldBack ? ["late."] : [])).map { URL(string: "https://\($0)\(profileID.lowercased()).sources.test/manifest.json")! }
        CinemetaCatalogRepository.setConfiguredStreamAddonPreferences(addons.map { .init(url: $0.absoluteString, enabled: true) }, in: store)
        let manifest = Data(#"{"id":"test.sources","types":["movie"],"resources":["stream"]}"#.utf8)
        for addon in addons {
            await StreamsRepository.storeManifest(try JSONDecoder().decode(StreamAddonManifest.self, from: manifest), for: addon)
        }
        let lastPlayed = NuvioStream(url: "https://files.test/c.mkv", name: "C 720p", description: nil, addonName: "test")
        for id in ["tt0000062", "1"] {
            LastManualSourceStore.remember(sourceID: lastPlayed.id, profileID: profileID, metaID: id, type: "movie", season: nil, episode: nil)
        }
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: DetailsScreen(
            id: "tt0000062", type: "movie", repository: MockCatalogRepository(), isBehindVideo: !heldBack, initiallyPresentStreamPicker: true,
            onPlayClick: { _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _ in }, onBack: {}
        ).defaultAppStorage(store))
        let previousKeyWindow = scene.keyWindow
        if heldBack { window.makeKeyAndVisible() } else { window.isHidden = false }
        defer {
            previousKeyWindow?.makeKey()
            window.isHidden = true
            window.rootViewController = nil
        }
        for _ in 0..<100 {
            try await Task.sleep(for: .milliseconds(100))
            guard let choice = PhoneRemote.shared.video.choice, let list = choice.list(), list.cards.count >= 3,
                  list.cards.contains(where: { $0.lastPlayedAt != nil }) else { continue }
            if !choice.isLoading { return list.cards.map { $0.stream.name ?? "" } }
            // Time for the focus to reach the card.
            try await Task.sleep(for: .seconds(2))
            SourcesStub.answerLate()
        }
        let list = PhoneRemote.shared.video.choice?.list()
        XCTFail("no list with a last played source: \(list?.cards.map { ($0.stream.name ?? "", $0.lastPlayedAt) } ?? [])")
        return []
    }
}

private final class SourcesStub: URLProtocol {
    /// The request to the add-on that answers late.
    private static var late: SourcesStub?
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host?.hasSuffix(".sources.test") == true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.host?.hasPrefix("late.") == true {
            Self.late = self
        } else {
            answer(#"{"streams":[{"name":"A 2160p","url":"https://files.test/a.mkv"},{"name":"B 1080p","url":"https://files.test/b.mkv"},{"name":"C 720p","url":"https://files.test/c.mkv"}]}"#)
        }
    }
    override func stopLoading() {}

    static func answerLate() {
        late?.answer(#"{"streams":[{"name":"D 2160p","url":"https://files.test/d.mkv"}]}"#)
        late = nil
    }

    private func answer(_ body: String) {
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}
