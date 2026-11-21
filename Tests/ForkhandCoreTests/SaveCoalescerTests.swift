import XCTest
@testable import ForkhandCore

final class SaveCoalescerTests: XCTestCase {
    /// A clock that only moves when the test says so.
    private final class Clock: @unchecked Sendable {
        var now = 0.0
        var timers: [(at: Double, work: @Sendable () -> Void)] = []
        func schedule(_ d: TimeInterval, _ w: @escaping @Sendable () -> Void) { timers.append((now + d, w)) }
        func advance(to t: Double) {
            while let i = timers.indices.filter({ timers[$0].at <= t }).min(by: { timers[$0].at < timers[$1].at }) {
                let timer = timers.remove(at: i); now = timer.at; timer.work()
            }
            now = t
        }
    }

    func testAStreamOfRequestsSavesOncePerInterval() {
        let clock = Clock(); var done = 0
        let c = SaveCoalescer(interval: 1, schedule: clock.schedule) { done += 1 }
        for i in 0..<500 { clock.advance(to: Double(i) * 0.02); c.request() }   // 500 changes over ten seconds
        clock.advance(to: 12)
        XCTAssertEqual(done, 10)
        XCTAssertFalse(c.hasPending)
    }

    func testOneRequestSavesAfterTheInterval() {
        let clock = Clock(); var done = 0
        let c = SaveCoalescer(interval: 1, schedule: clock.schedule) { done += 1 }
        c.request(); clock.advance(to: 0.5); XCTAssertEqual(done, 0); XCTAssertTrue(c.hasPending)
        clock.advance(to: 1); XCTAssertEqual(done, 1)
    }

    func testFlushSavesAtOnceAndTheTimerThenDoesNothing() {
        let clock = Clock(); var done = 0
        let c = SaveCoalescer(interval: 1, schedule: clock.schedule) { done += 1 }
        c.request(); c.flush()
        XCTAssertEqual(done, 1)
        clock.advance(to: 5); XCTAssertEqual(done, 1)
        c.flush(); XCTAssertEqual(done, 1)           // nothing waiting
    }

    func testARequestAfterAFlushStartsAFreshTimer() {
        let clock = Clock(); var done = 0
        let c = SaveCoalescer(interval: 1, schedule: clock.schedule) { done += 1 }
        c.request(); c.flush(); c.request(); clock.advance(to: 1)
        XCTAssertEqual(done, 2)
    }
}
