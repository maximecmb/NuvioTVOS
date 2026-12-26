import XCTest
@testable import NuvioTV

/// As `RowChangeIntervalTests`: a hosted test cannot read signposts back, so these count
/// what the functions the app calls say they emitted.
@MainActor
final class MomentIntervalTests: XCTestCase {
    private func endEveryMoment() {
        let names: [StaticString] = [
            "Launch", "DetailsOpen", "ProfileSwitch", "Return", "TimeToFirstFrame", "SourceSwitch", "RowChange",
        ]
        for name in names { TVHomeDebugTrace.end(name) }
    }

    override func setUp() {
        super.setUp()
        // The app that hosts the tests began `Launch` and never reaches Home.
        endEveryMoment()
    }

    override func tearDown() {
        endEveryMoment()
        super.tearDown()
    }

    private let stream = NuvioStream(url: "https://example.com/film.mkv", name: "film", description: nil, addonName: "Test")

    func testAMomentIsOneBeginAndOneEnd() {
        XCTAssertEqual(TVHomeDebugTrace.begin("DetailsOpen"), 1)
        XCTAssertEqual(TVHomeDebugTrace.end("DetailsOpen"), 1)
        XCTAssertEqual(TVHomeDebugTrace.end("DetailsOpen"), 0)
    }

    func testAMomentBegunAgainBeforeItsEndEndsTheOneBeforeIt() {
        XCTAssertEqual(TVHomeDebugTrace.begin("DetailsOpen"), 1)
        XCTAssertEqual(TVHomeDebugTrace.begin("DetailsOpen"), 2)
        XCTAssertEqual(TVHomeDebugTrace.end("DetailsOpen", finished: false), 1)
        XCTAssertEqual(TVHomeDebugTrace.end("DetailsOpen"), 0)
    }

    func testTheCoverOfALaunchEndsLaunchAndIsNoProfileSwitch() {
        XCTAssertEqual(TVHomeDebugTrace.begin("Launch"), 1)
        XCTAssertEqual(TVHomeDebugTrace.profileGateBegan(), 0)
        XCTAssertEqual(TVHomeDebugTrace.profileGateLifted(), 1)
        XCTAssertEqual(TVHomeDebugTrace.profileGateLifted(), 0)
    }

    func testACoverAfterTheLaunchIsOneProfileSwitch() {
        XCTAssertEqual(TVHomeDebugTrace.profileGateBegan(), 1)
        XCTAssertEqual(TVHomeDebugTrace.profileGateLifted(), 1)
        XCTAssertEqual(TVHomeDebugTrace.end("ProfileSwitch"), 0)
    }

    func testAReturnThatStartsNoAccountPullEndsAtOnce() {
        XCTAssertEqual(TVHomeDebugTrace.appReturned(pullInFlight: false), 2)
        XCTAssertEqual(TVHomeDebugTrace.end("Return"), 0)
    }

    func testAReturnLastsUntilItsAccountPullEnds() {
        XCTAssertEqual(TVHomeDebugTrace.appReturned(pullInFlight: true), 1)
        XCTAssertEqual(TVHomeDebugTrace.end("Return"), 1)
    }

    func testASourcePickedForAFilmIsOneTimeToFirstFrameUntilTheFirstPicture() {
        let timer = PlaybackStartupBenchmark()
        let token = timer.start(title: "film")
        XCTAssertEqual(TVHomeDebugTrace.end("TimeToFirstFrame"), 0, "Play alone, still searching, begins nothing")

        timer.markSourcePicked(stream: stream, token: token)
        XCTAssertEqual(TVHomeDebugTrace.sourcePicked(), 2, "one was open: ended, and begun again")

        timer.markPlaybackStarted(token: token)
        XCTAssertEqual(TVHomeDebugTrace.end("TimeToFirstFrame"), 0, "the first picture ended it")
    }

    func testASourceChosenInThePlayerIsOneSourceSwitchAndNoTimeToFirstFrame() {
        let timer = PlaybackStartupBenchmark()
        let token = timer.start(title: "film")
        XCTAssertEqual(TVHomeDebugTrace.begin("SourceSwitch"), 1)

        timer.markSourcePicked(stream: stream, token: token)
        XCTAssertEqual(TVHomeDebugTrace.end("TimeToFirstFrame"), 0)

        timer.markPlaybackStarted(token: token)
        XCTAssertEqual(TVHomeDebugTrace.end("SourceSwitch"), 0, "the first picture ended it")
    }

    func testAStartGivenUpOrReplacedLeavesNoIntervalOpen() {
        let timer = PlaybackStartupBenchmark()
        let token = timer.start(title: "film")
        timer.markSourcePicked(stream: stream, token: token)
        timer.cancel(token: token)
        XCTAssertEqual(TVHomeDebugTrace.end("TimeToFirstFrame"), 0)

        let replaced = timer.start(title: "film")
        timer.markSourcePicked(stream: stream, token: replaced)
        _ = timer.start(title: "another film")
        XCTAssertEqual(TVHomeDebugTrace.end("TimeToFirstFrame"), 0)
    }

    func testTheFirstPictureEndsWhicheverStartIsOpen() {
        XCTAssertEqual(TVHomeDebugTrace.sourcePicked(), 1)
        XCTAssertEqual(TVHomeDebugTrace.playbackStartEnded(), 1)
        XCTAssertEqual(TVHomeDebugTrace.playbackStartEnded(), 0)

        XCTAssertEqual(TVHomeDebugTrace.begin("SourceSwitch"), 1)
        XCTAssertEqual(TVHomeDebugTrace.sourcePicked(), 0)
        XCTAssertEqual(TVHomeDebugTrace.playbackStartEnded(finished: false), 1)
    }

    func testATimedSectionNamedAsAnIntervalRunsItsBlockOnceWithTheTraceOff() {
        XCTAssertFalse(TVHomeDebugTrace.enabled)
        var runs = 0
        let value = TVHomeDebugTrace.measure("section", interval: "TestSection") { () -> Int in
            runs += 1
            return 7
        }
        XCTAssertEqual(value, 7)
        XCTAssertEqual(runs, 1)
    }
}
