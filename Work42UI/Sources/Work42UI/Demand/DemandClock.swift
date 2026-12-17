// DemandClock.swift — the one clock every grace period and lease deadline uses (WOR-1133).
//
// Time is a `Duration` since an arbitrary origin. The system clock is a `ContinuousClock`, which keeps counting
// while the Mac sleeps, so a deadline that passes during sleep is already due when the Mac wakes. Tests use
// `ManualDemandClock` and move time by hand.

import Foundation

public nonisolated protocol DemandClock: Sendable {
    /// Time since the clock's origin.
    func now() -> Duration
    /// Suspends until `now()` reaches `deadline`. Throws `CancellationError` when cancelled.
    func sleep(until deadline: Duration) async throws
}

public nonisolated struct SystemDemandClock: DemandClock {
    private let clock = ContinuousClock()
    private let origin: ContinuousClock.Instant

    public init() { origin = clock.now }

    public func now() -> Duration { origin.duration(to: clock.now) }

    public func sleep(until deadline: Duration) async throws {
        try await clock.sleep(until: origin.advanced(by: deadline))
    }
}

/// A clock that moves only when told to. Sleepers wake when `advance` reaches their deadline.
public nonisolated final class ManualDemandClock: DemandClock, @unchecked Sendable {
    private struct Sleeper {
        let id: UUID
        let deadline: Duration
        let continuation: CheckedContinuation<Void, Error>
    }

    private let lock = NSLock()
    private var current: Duration = .zero
    private var sleepers: [Sleeper] = []

    public init() {}

    public func now() -> Duration {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    public func advance(by amount: Duration) {
        lock.lock()
        current += amount
        let due = sleepers.filter { $0.deadline <= current }
        sleepers.removeAll { $0.deadline <= current }
        lock.unlock()
        for sleeper in due { sleeper.continuation.resume() }
    }

    public func sleep(until deadline: Duration) async throws {
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if current >= deadline {
                    lock.unlock()
                    continuation.resume()
                    return
                }
                sleepers.append(Sleeper(id: id, deadline: deadline, continuation: continuation))
                lock.unlock()
            }
        } onCancel: {
            lock.lock()
            let cancelled = sleepers.first { $0.id == id }
            sleepers.removeAll { $0.id == id }
            lock.unlock()
            cancelled?.continuation.resume(throwing: CancellationError())
        }
    }
}
