import XCTest
@testable import NuvioTV

/// The source picker's empty panel offers the add-on settings only when no source add-on is configured.
final class StreamPickerAddonSettingsButtonTests: XCTestCase {
    private func offers(_ reason: StreamsEmptyStateReason?, loading: Bool = false) -> Bool {
        StreamPickerListBuilder.offersAddonSettings(emptyReason: reason, isLoading: loading)
    }

    func testOffersTheAddonSettingsWhenNoSourceAddonIsConfigured() {
        XCTAssertTrue(offers(.noAddonsConfigured))
    }

    func testKeepsTheSamePanelWhenConfiguredAddonsFoundNothing() {
        XCTAssertFalse(offers(.noCompatibleAddons))
        XCTAssertFalse(offers(.noStreamsFound))
        XCTAssertFalse(offers(nil))
    }

    func testDoesNotOfferThemWhileSourcesAreLoading() {
        XCTAssertFalse(offers(.noAddonsConfigured, loading: true))
    }
}
