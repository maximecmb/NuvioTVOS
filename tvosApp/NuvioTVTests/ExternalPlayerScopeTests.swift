import XCTest
@testable import NuvioTV

/// Use External Player For: which titles the default external player takes.
final class ExternalPlayerScopeTests: XCTestCase {
    private func resolved(_ player: String?, _ scope: String?, isSeries: Bool) -> ExternalPlayer {
        ExternalPlayer.resolvedDefault(playerRawValue: player, scopeRawValue: scope, isSeries: isSeries)
    }

    func testAllContentSendsMoviesAndSeriesToTheExternalPlayer() {
        XCTAssertEqual(resolved("Infuse", "All Content", isSeries: false), .infuse)
        XCTAssertEqual(resolved("Infuse", "All Content", isSeries: true), .infuse)
    }

    func testMoviesOnlyKeepsSeriesInTheBuiltInPlayer() {
        XCTAssertEqual(resolved("Infuse", "Movies Only", isSeries: false), .infuse)
        XCTAssertEqual(resolved("Infuse", "Movies Only", isSeries: true), .builtIn)
    }

    func testSeriesOnlyKeepsMoviesInTheBuiltInPlayer() {
        XCTAssertEqual(resolved("Infuse", "Series Only", isSeries: false), .builtIn)
        XCTAssertEqual(resolved("Infuse", "Series Only", isSeries: true), .infuse)
    }

    func testAnUnsetOrUnknownScopeMeansAllContent() {
        for scope in [nil, "", "Anime Only", "movies only"] {
            XCTAssertEqual(resolved("VLC", scope, isSeries: false), .vlc)
            XCTAssertEqual(resolved("VLC", scope, isSeries: true), .vlc)
        }
    }

    func testWithoutAnExternalPlayerEveryScopePlaysInTheBuiltInPlayer() {
        for player in [nil, ExternalPlayer.builtIn.rawValue, "Unknown"] {
            for scope in ExternalPlayerScope.settingsOptions + [nil] {
                XCTAssertEqual(resolved(player, scope, isSeries: false), .builtIn)
                XCTAssertEqual(resolved(player, scope, isSeries: true), .builtIn)
            }
        }
    }

    func testStoredValuesStayEnglishAndAllContentIsTheDefault() {
        XCTAssertEqual(ExternalPlayerScope.settingsOptions, ["All Content", "Movies Only", "Series Only"])
        XCTAssertEqual(ExternalPlayerScope.allCases.first, .all)
    }

    func testSettingSyncsWithTheExternalPlayerSetting() {
        XCTAssertEqual(SettingsKey.externalPlayerScope, "nuvio.tv.settings.playback.externalPlayerScope")
        XCTAssertTrue(SettingsKey.all.contains(SettingsKey.externalPlayerScope))
        XCTAssertEqual(
            SettingsKey.deviceLocal.contains(SettingsKey.externalPlayerScope),
            SettingsKey.deviceLocal.contains(SettingsKey.externalPlayer)
        )
    }

    func testAProfilesStoredChoiceIsApplied() throws {
        let suiteName = "ExternalPlayerScopeTests.profile"
        let store = try XCTUnwrap(UserDefaults(suiteName: suiteName))
        store.removePersistentDomain(forName: suiteName)
        defer { store.removePersistentDomain(forName: suiteName) }
        store.set(ExternalPlayer.nativePlayer.rawValue, forKey: SettingsKey.externalPlayer)
        store.set(ExternalPlayerScope.movies.rawValue, forKey: SettingsKey.externalPlayerScope)

        let player = store.string(forKey: SettingsKey.externalPlayer)
        let scope = store.string(forKey: SettingsKey.externalPlayerScope)
        XCTAssertEqual(resolved(player, scope, isSeries: false), .nativePlayer)
        XCTAssertEqual(resolved(player, scope, isSeries: true), .builtIn)
    }
}
