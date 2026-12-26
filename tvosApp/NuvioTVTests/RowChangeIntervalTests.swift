import XCTest
@testable import NuvioTV

/// A hosted test cannot read signposts back (the process's log store returns log lines
/// only), so these count what the two functions Home calls say they emitted.
final class RowChangeIntervalTests: XCTestCase {
    override func setUp() {
        super.setUp()
        TVHomeDebugTrace.endRowChange()
    }

    override func tearDown() {
        TVHomeDebugTrace.endRowChange()
        super.tearDown()
    }

    func testOneRowChangeIsOneBeginAndOneEnd() {
        XCTAssertEqual(TVHomeDebugTrace.beginRowChange(from: 0, to: 1), 1)
        XCTAssertEqual(TVHomeDebugTrace.endRowChange(), 1)
        XCTAssertEqual(TVHomeDebugTrace.endRowChange(), 0)
    }

    func testAMoveBeforeTheRestEndsTheOneBeforeIt() {
        XCTAssertEqual(TVHomeDebugTrace.beginRowChange(from: 0, to: 1), 1)
        XCTAssertEqual(TVHomeDebugTrace.beginRowChange(from: 1, to: 2), 2)
        XCTAssertEqual(TVHomeDebugTrace.endRowChange(), 1)
    }

    func testThirtyTwoRowChangesEmitTwoSignpostsEach() {
        var emitted = 0
        // Sixteen moves that each come to rest, then a run of sixteen that rests once.
        for row in 0..<16 {
            emitted += TVHomeDebugTrace.beginRowChange(from: row, to: row + 1)
            emitted += TVHomeDebugTrace.endRowChange()
        }
        for row in 16..<32 {
            emitted += TVHomeDebugTrace.beginRowChange(from: row, to: row + 1)
        }
        emitted += TVHomeDebugTrace.endRowChange()

        XCTAssertEqual(emitted, 64)
    }

    func testAMoveAlongARowAndARestWithoutARowChangeEmitNothing() {
        XCTAssertEqual(TVHomeDebugTrace.beginRowChange(from: 3, to: 3), 0)
        XCTAssertEqual(TVHomeDebugTrace.endRowChange(), 0)
    }
}
