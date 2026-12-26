import XCTest
@testable import NuvioTV

/// Real-Debrid's cache checks leave one interval apart. A check that arrived while another one
/// slept read the same stamp and left at the same instant as that one.
final class RealDebridPacerTests: XCTestCase {
    func testThreeChecksArrivingTogetherLeaveOneIntervalApart() async {
        let leaving = await leavingTimes(ofChecks: 3)

        XCTAssertEqual(leaving.intervals, [0, 1, 2], "when each check left, in intervals")
    }

    func testACheckAtAQuietPacerLeavesAtOnce() async {
        let leaving = await leavingTimes(ofChecks: 1)

        XCTAssertEqual(leaving.intervals, [0], "when the check left, in intervals")
        XCTAssertEqual(leaving.sleeps, 0, "times the pacer slept")
    }

    /// Starts the checks together, then lets time pass only once each has left or sleeps.
    private func leavingTimes(ofChecks count: Int) async -> (intervals: [TimeInterval], sleeps: Int) {
        let clock = PacerClock()
        let pacer = RealDebridAvailabilityCache(now: { clock.now }, sleep: { await clock.sleep($0) })
        let checks = (0..<count).map { _ in
            Task {
                await pacer.waitPacer()
                clock.markLeft()
            }
        }
        while clock.left.count < count {
            while clock.left.count + clock.sleeping < count { await Task.yield() }
            clock.wakeNext()
        }
        for check in checks { await check.value }
        let interval = await pacer.minimumRequestInterval
        return (clock.left.map { $0 / interval }, clock.sleeps)
    }
}

/// A clock that only the test moves: a sleep ends when the test wakes it, at the time it asked for.
private final class PacerClock: @unchecked Sendable {
    private let lock = NSLock()
    private let start = Date()
    private var elapsed: TimeInterval = 0
    private var sleepers: [(wakesAt: TimeInterval, wake: CheckedContinuation<Void, Never>)] = []
    private var leftAt: [TimeInterval] = []
    private var sleepCount = 0

    var now: Date { lock.withLock { start.addingTimeInterval(elapsed) } }
    var left: [TimeInterval] { lock.withLock { leftAt } }
    var sleeping: Int { lock.withLock { sleepers.count } }
    var sleeps: Int { lock.withLock { sleepCount } }

    func markLeft() {
        lock.withLock { leftAt.append(elapsed) }
    }

    func sleep(_ duration: TimeInterval) async {
        await withCheckedContinuation { wake in
            lock.withLock {
                sleepCount += 1
                sleepers.append((elapsed + duration, wake))
            }
        }
    }

    /// Moves the time to the earliest waking and ends every sleep due by then.
    func wakeNext() {
        let due: [CheckedContinuation<Void, Never>] = lock.withLock {
            guard let next = sleepers.map(\.wakesAt).min() else { return [] }
            elapsed = next
            let woken = sleepers.filter { $0.wakesAt <= next }.map(\.wake)
            sleepers.removeAll { $0.wakesAt <= next }
            return woken
        }
        due.forEach { $0.resume() }
    }
}
