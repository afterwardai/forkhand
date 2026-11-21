import Foundation

/// Turns a burst of "please save" requests into at most one save per `interval`.
///
/// The first request starts a timer; requests that arrive while it runs are folded into it, so a stream of changes saves once a second
/// (never later than that, however long the stream lasts) and a single change still saves soon. `flush()` saves at once when a save is
/// waiting, for the moments the app is about to stop (quit, background). Use it from one thread; the app uses the main thread.
public final class SaveCoalescer: @unchecked Sendable {
    /// Runs `work` after `delay` seconds. Replaceable so tests can drive time by hand.
    public typealias Scheduler = (_ delay: TimeInterval, _ work: @escaping @Sendable () -> Void) -> Void

    public let interval: TimeInterval
    private let perform: () -> Void
    private let schedule: Scheduler
    private let lock = NSLock()
    private var waiting = false
    private var epoch = 0
    /// How many times `perform` has run.
    public private(set) var saves = 0

    public init(interval: TimeInterval = 1, schedule: Scheduler? = nil, perform: @escaping () -> Void) {
        self.interval = interval; self.perform = perform
        self.schedule = schedule ?? { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work) }
    }

    /// True while a save has been asked for and not yet done.
    public var hasPending: Bool { lock.lock(); defer { lock.unlock() }; return waiting }

    /// Asks for a save. Cheap to call as often as you like.
    public func request() {
        lock.lock()
        if waiting { lock.unlock(); return }
        waiting = true; epoch += 1
        let mine = epoch
        lock.unlock()
        schedule(interval) { [weak self] in self?.fire(mine) }
    }

    /// Saves now if one is waiting. The timer that was running does nothing when it comes up.
    public func flush() {
        lock.lock()
        guard waiting else { lock.unlock(); return }
        waiting = false; epoch += 1; saves += 1
        lock.unlock()
        perform()
    }

    private func fire(_ mine: Int) {
        lock.lock()
        guard waiting, epoch == mine else { lock.unlock(); return }   // flushed in the meantime
        waiting = false; saves += 1
        lock.unlock()
        perform()
    }
}
