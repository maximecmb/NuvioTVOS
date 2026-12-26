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

    /// A press that moves the focus from one row to another, each row its own section.
    private func move(from row: Int, to newRow: Int) -> Int {
        TVHomeDebugTrace.beginRowChange(from: row, to: newRow, fromSection: "row-\(row)", toSection: "row-\(newRow)")
    }

    func testOneRowChangeIsOneBeginAndOneEnd() {
        XCTAssertEqual(move(from: 0, to: 1), 1)
        XCTAssertEqual(TVHomeDebugTrace.endRowChange(), 1)
        XCTAssertEqual(TVHomeDebugTrace.endRowChange(), 0)
    }

    func testAMoveBeforeTheRestEndsTheOneBeforeIt() {
        XCTAssertEqual(move(from: 0, to: 1), 1)
        XCTAssertEqual(move(from: 1, to: 2), 2)
        XCTAssertEqual(TVHomeDebugTrace.endRowChange(), 1)
    }

    func testThirtyTwoRowChangesEmitTwoSignpostsEach() {
        var emitted = 0
        // Sixteen moves that each come to rest, then a run of sixteen that rests once.
        for row in 0..<16 {
            emitted += move(from: row, to: row + 1)
            emitted += TVHomeDebugTrace.endRowChange()
        }
        for row in 16..<32 {
            emitted += move(from: row, to: row + 1)
        }
        emitted += TVHomeDebugTrace.endRowChange()

        XCTAssertEqual(emitted, 64)
    }

    func testAMoveAlongARowAndARestWithoutARowChangeEmitNothing() {
        XCTAssertEqual(move(from: 3, to: 3), 0)
        XCTAssertEqual(TVHomeDebugTrace.endRowChange(), 0)
    }

    func testARowArrivingAboveTheFocusedRowEmitsNothing() {
        // The same section pushed from index 0 to 1: no press moved the focus.
        XCTAssertEqual(TVHomeDebugTrace.beginRowChange(from: 0, to: 1, fromSection: "films", toSection: "films"), 0)
        XCTAssertEqual(TVHomeDebugTrace.endRowChange(), 0)
    }

    func testANewSectionAtANewIndexIsOneBegin() {
        XCTAssertEqual(TVHomeDebugTrace.beginRowChange(from: 0, to: 1, fromSection: "films", toSection: "series"), 1)
    }

    func testTheFirstFocusOfHomeEmitsNothing() {
        XCTAssertEqual(TVHomeDebugTrace.beginRowChange(from: 0, to: 0, fromSection: nil, toSection: "films"), 0)
        XCTAssertEqual(TVHomeDebugTrace.beginRowChange(from: 0, to: 2, fromSection: nil, toSection: "films"), 0)
    }
}
