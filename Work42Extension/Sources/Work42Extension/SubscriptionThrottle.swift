// SubscriptionThrottle.swift — escalating backoff for a widget that keeps opening streams past its cap (WOR-1082).
//
// A cap alone contains the memory but not the loop: a plugin that does `for await _ in stream {}; resubscribe` sees the oldest
// stream finish each time the cap makes room, and resubscribes at once (0.0.48: ~700 cap hits a second behind a cap of 16). So an
// open that finds the cap full (or that comes in a burst) is slowed instead: its reply is held back by a delay that doubles with
// every hit (100 ms, 200, 400 ... 5 s) and resets after 30 s without one. The reply is what the plugin waits on, and a failed
// subscribe finishes the plugin's stream (so an error would feed the loop), hence the hold comes before any answer, refusal included.
//
// Pure value logic with an injected clock reading, so tests run it without sleeping. Work42 reads it, it is not plugin SDK:
// `@_spi(Telemetry)`.

import Foundation

@_spi(Telemetry) nonisolated public struct SubscriptionThrottle: Sendable, Equatable {
    /// The delay of the first hit; each hit after it doubles it.
    public var baseDelay: Duration = .milliseconds(100)
    public var maxDelay: Duration = .seconds(5)
    /// Without a hit for this long, the next one starts again from `baseDelay`.
    public var resetAfter: Duration = .seconds(30)
    /// Opens inside `burstWindow` that count as a flood even under the cap (a plugin that opens and closes at once never fills it).
    public var burstLimit = 32
    public var burstWindow: Duration = .seconds(1)
    /// Opens that may wait for a slot at once. The next ones wait one delay and are refused, so the queue (and the time a
    /// reader is parked) stays bounded however many loops the plugin runs.
    public var maxPending = 8

    /// Hits in the current run (since the last reset).
    public private(set) var hits = 0
    public private(set) var lastHit: ContinuousClock.Instant?
    public private(set) var pending = 0
    private var slotEnd: ContinuousClock.Instant?

    public init() {}

    /// A throttle that never slows anything: what a test compares against.
    public static var disabled: SubscriptionThrottle {
        var throttle = SubscriptionThrottle()
        throttle.baseDelay = .zero
        throttle.maxDelay = .zero
        return throttle
    }

    public enum Verdict: Sendable, Equatable {
        /// Open now.
        case open
        /// Open after this long.
        case wait(Duration)
        /// Wait this long, then answer with an error: too many opens are already waiting.
        case refuse(after: Duration)
    }

    public var isDisabled: Bool { maxDelay <= .zero }

    /// The delay of hit number `hit` (1 for the first of a run).
    public func delay(forHit hit: Int) -> Duration {
        var delay = baseDelay
        var step = 1
        while step < hit, delay < maxDelay {
            delay += delay
            step += 1
        }
        return min(delay, maxDelay)
    }

    /// Decides one open. `overCap`: the widget already holds its cap of this kind. `recentOpens`: opens of it inside `burstWindow`.
    /// A `.wait` verdict must be followed by `finish()` once the wait is over (it frees the slot); `.refuse` holds none.
    public mutating func admit(overCap: Bool, recentOpens: Int, now: ContinuousClock.Instant) -> Verdict {
        guard !isDisabled, overCap || recentOpens >= burstLimit else { return .open }
        if let lastHit, now - lastHit > resetAfter {
            hits = 0
            slotEnd = nil
        }
        hits += 1
        lastHit = now
        let delay = delay(forHit: hits)
        guard pending < maxPending else { return .refuse(after: delay) }
        pending += 1
        // Opens are spaced `delay` apart, whatever number are asking at once: the rate is at most one per delay.
        let start = max(now, slotEnd ?? now)
        let end = start + delay
        slotEnd = end
        return .wait(end - now)
    }

    /// The wait of a `.wait` verdict is over (or was abandoned).
    public mutating func finish() { pending = max(pending - 1, 0) }
}
