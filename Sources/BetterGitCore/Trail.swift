import Foundation

/// The path you took to where you are: a page, something opened from it, something opened from that. Going back to an earlier step keeps the
/// steps after it, dimmed, until you open something new from there, which replaces them. It is a depth-first walk with a memory of one branch.
public struct Trail<Step: Hashable & Sendable>: Sendable, Equatable {
    public private(set) var steps: [Step]
    public private(set) var index: Int

    public init(_ start: Step? = nil) { steps = start.map { [$0] } ?? []; index = 0 }

    public var current: Step? { steps.indices.contains(index) ? steps[index] : nil }
    public var canGoBack: Bool { index > 0 }
    public var canGoForward: Bool { index < steps.count - 1 }

    /// Records arriving at `step`. A step already on the path moves you there; a new one is added after where you are, dropping what was ahead.
    public mutating func visit(_ step: Step) {
        if current == step { return }
        if let i = steps.firstIndex(of: step) { index = i; return }
        if !steps.isEmpty { steps.removeSubrange((index + 1)...) }
        steps.append(step); index = steps.count - 1
    }

    /// Starts a new path at `step`, unless that is already where this one starts, in which case you are simply back at the start.
    public mutating func restart(at step: Step) {
        if steps.first == step { index = 0 } else { steps = [step]; index = 0 }
    }

    /// The step before or after, without moving.
    public func neighbour(_ offset: Int) -> Step? { steps.indices.contains(index + offset) ? steps[index + offset] : nil }

    /// Takes a step off the path (its page was closed). Returns where to go if it was the current one: the step before it, or failing that the one after.
    @discardableResult
    public mutating func remove(_ step: Step) -> Step? {
        guard let i = steps.firstIndex(of: step) else { return nil }
        let wasCurrent = i == index
        steps.remove(at: i)
        if i < index || (wasCurrent && i > 0) { index -= 1 }
        index = min(max(index, 0), max(steps.count - 1, 0))
        return wasCurrent ? current : nil
    }

    /// Which steps to show when there are too many: the first, then the ones around where you are. A nil is a gap.
    public func shown(limit: Int = 6) -> [Int?] {
        guard steps.count > limit, limit >= 3 else { return Array(steps.indices) }
        let tail = limit - 1
        var lo = max(1, min(index - tail / 2, steps.count - tail)), hi = lo + tail - 1
        if hi >= steps.count { hi = steps.count - 1; lo = hi - tail + 1 }
        var out: [Int?] = [0]
        if lo > 1 { out.append(nil) }
        out += Array(lo...hi).map(Optional.some)
        if hi < steps.count - 1 { out.append(nil) }
        return out
    }
}
