import SwiftUI
import XCTest
@testable import NuvioTV

/// Add-ons answer one by one: a better match that comes late must not move the card that has the focus.
@MainActor
final class SearchFocusedCardTests: XCTestCase {
    private let suite = "search-focused-card-\(UUID().uuidString)"
    private let repository = StepwiseSearchRepository()
    private let films = titles("movie", ["Bholaa Shankar", "The Sword of Shannara", "Shankara"])
    private let shows = titles("series", ["Shankar's Fairies", "The Shannara Chronicles"])

    func testClassicSearch() async throws {
        let model = SearchViewModel(repository: repository)
        try await assertTheFocusedCardKeepsItsPlace(SearchView(viewModel: model, showDiscover: false, onContentClick: { _, _ in }), model)
    }

    func testNativeSearch() async throws {
        let model = SearchViewModel(repository: repository)
        try await assertTheFocusedCardKeepsItsPlace(NativeSearchView(viewModel: model, showDiscover: false, onContentClick: { _, _ in }), model)
    }

    func testDefaultSearch() async throws {
        let model = NetflixSearchViewModel(repository: repository)
        try await assertTheFocusedCardKeepsItsPlace(NetflixSearchView(viewModel: model, showDiscover: false, onContentClick: { _, _ in }), model)
    }

    private func assertTheFocusedCardKeepsItsPlace(_ view: some View, _ model: any OrderedSearchModel) async throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let window = UIWindow(windowScene: scene)
        let settings = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { settings.removePersistentDomain(forName: suite) }
        let host = CardFocusHost(rootView: AnyView(
            view.transaction { $0.animation = nil }.environment(\.cardAppearance, CardAppearance()).defaultAppStorage(settings)
        ))
        window.rootViewController = host
        window.makeKeyAndVisible()
        defer { window.isHidden = true }
        func focused() -> UIFocusItem? { UIFocusSystem.focusSystem(for: window)?.focusedItem }

        try await search("shannara", in: model)
        repository.answer([films[2]])
        try await waitUntil { host.cards.count == 1 }
        host.preferredItem = host.cards[0]
        host.setNeedsFocusUpdate()
        try await waitUntil { model.order.isHeld }
        let card = try XCTUnwrap(focused()), place = card.frame

        repository.answer(films + shows)
        try await waitUntil { host.cards.count == 5 }
        XCTAssertEqual(model.results, [films[2], shows[1], films[1], films[0], shows[0]])
        XCTAssertTrue(focused() === card)
        XCTAssertEqual(focused()?.frame, place)

        // Typing on keeps the list on screen, and ranks it again.
        try await search("shannara chr", in: model)
        repository.answer(films + shows)
        try await waitUntil { model.results == [self.shows[1]] + self.films + [self.shows[0]] }
        model.searchText = ""
    }

    private func search(_ query: String, in model: any OrderedSearchModel) async throws {
        repository.search = nil
        model.searchText = query
        try await waitUntil { self.repository.search != nil }
    }

    private func waitUntil(_ condition: () -> Bool, line: UInt = #line) async throws {
        for _ in 0..<500 where !condition() { try await Task.sleep(for: .milliseconds(10)) }
        guard condition() else {
            XCTFail("timed out", line: line)
            throw CancellationError()
        }
    }
}

private final class CardFocusHost: UIHostingController<AnyView> {
    var preferredItem: UIFocusEnvironment?
    override var preferredFocusEnvironments: [UIFocusEnvironment] {
        preferredItem.map { [$0] } ?? super.preferredFocusEnvironments
    }

    /// The posters on screen, in reading order.
    var cards: [UIFocusItem] {
        func scrollViews(in view: UIView) -> [UIScrollView] {
            (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
        }
        func items(in container: UIFocusItemContainer) -> [UIFocusItem] {
            container.focusItems(in: CGRect(x: 0, y: 0, width: 2000, height: 2000)).flatMap { item in
                (item.canBecomeFocused && item.frame.height > 200 ? [item] : []) + (item.focusItemContainer.map(items) ?? [])
            }
        }
        return scrollViews(in: view).flatMap(items).sorted { ($0.frame.minY, $0.frame.minX) < ($1.frame.minY, $1.frame.minX) }
    }
}
