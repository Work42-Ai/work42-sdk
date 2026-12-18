// DemandRegistry.swift — "is anyone using this?", answered once for every resource (WOR-1133).
//
// An owner registers a resource with a grace period and two handlers: `wake` builds it, `sleep` releases it.
// Anyone who needs it holds a `Demand`:
//
//     awake   — while at least one Demand is held
//     grace   — when the last one is released; it stays alive until the grace ends
//     asleep  — when the grace ends with no holder (the sleep handler ran)
//     awake   — again when a Demand is acquired (the wake handler ran)
//
// Rules the implementation keeps:
//   * Wake and sleep never overlap for one resource and never run on a stale decision: each resource has one
//     "pump" that looks at the holders again after every await, so a sleep never STARTS while a holder exists, and a
//     holder that arrives during a sleep gets a wake as soon as the sleep finishes.
//   * A Demand can carry a lease (`ttl`). A lease the holder does not renew runs out, so a client that vanished
//     cannot keep a resource awake. All deadlines (grace, lease) read one `DemandClock` and are swept when the
//     Mac wakes.
//   * A Demand may be acquired before its resource is registered (a remote device focuses a page that does not
//     exist yet); the holder waits for the registration and counts from then on.
//   * The registry stores records, never the owner's tokens: a `Demand` that is dropped releases itself.
//
// The registry is main-actor, like the UI state it guards.

#if canImport(AppKit)
import AppKit
#endif
import Foundation

@MainActor
public final class DemandRegistry {

    public typealias Wake = @MainActor () async throws -> Void
    public typealias Sleep = @MainActor () async -> Void
    /// Asked once a resource's grace has ended, just before it would sleep: false means "not now" (it holds live state
    /// that cannot be rebuilt, such as a form being typed in), and it stays awake for another grace.
    public typealias CanSleep = @MainActor () async -> Bool

    /// How many registered resources are not asleep, by namespace. Safe to read from any thread.
    public nonisolated let liveCounts: DemandCounts

    // MARK: Records

    private struct Holder {
        let consumer: Consumer
        let since: Duration
        var expiresAt: Duration?
    }

    private struct Registered {
        let serial: Int
        let grace: Duration
        let canSleep: CanSleep?
        let wake: Wake
        let sleep: Sleep
    }

    private final class Record {
        let key: ResourceKey
        var registered: Registered?
        var holders: [UUID: Holder] = [:]
        var state: ResourceState = .asleep
        var graceDeadline: Duration?
        var pump: Task<Void, Never>?
        var waiters: [UUID: CheckedContinuation<Void, Error>] = [:]
        var lastWakeFailure: DemandError?

        init(key: ResourceKey) { self.key = key }
    }

    private var records: [ResourceKey: Record] = [:]
    private var nextSerial = 0
    private let clock: DemandClock
    private var timer: Task<Void, Never>?
    private var timerDeadline: Duration?
    private var wakeObserver: NSObjectProtocol?

    /// `counts` lets the host hand in an object it can read from any thread before the registry exists.
    public init(
        clock: DemandClock = SystemDemandClock(),
        counts: DemandCounts = DemandCounts(),
        observesSystemWake: Bool = true
    ) {
        self.clock = clock
        self.liveCounts = counts
        #if canImport(AppKit)
        if observesSystemWake {
            wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.sweep() }
            }
        }
        #endif
    }

    isolated deinit {
        timer?.cancel()
        #if canImport(AppKit)
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        #endif
    }

    // MARK: Registering

    /// Registers a resource. It starts awake (`awake: true`: the owner just built it) or asleep. With no holder an
    /// awake resource enters its grace period at once, so something nobody asked for still goes away.
    /// Registering a key that is already registered replaces the earlier registration.
    @discardableResult
    public func register(
        _ key: ResourceKey,
        grace: Duration,
        awake: Bool = true,
        canSleep: CanSleep? = nil,
        wake: @escaping Wake,
        sleep: @escaping Sleep
    ) -> Registration {
        let record = records[key] ?? Record(key: key)
        if record.registered != nil { retire(record, error: .unregistered) }
        nextSerial += 1
        let serial = nextSerial
        record.registered = Registered(serial: serial, grace: grace, canSleep: canSleep, wake: wake, sleep: sleep)
        record.state = awake ? .awake : .asleep
        record.graceDeadline = nil
        record.lastWakeFailure = nil
        records[key] = record
        reconcile(record)
        publish()
        return Registration(registry: self, key: key, serial: serial)
    }

    fileprivate func unregister(_ key: ResourceKey, serial: Int) {
        guard let record = records[key], record.registered?.serial == serial else { return }
        retire(record, error: .unregistered)
        if record.holders.isEmpty { records[key] = nil }
        rescheduleTimer()
        publish()
    }

    /// Drops the registration, fails its waiters and lets the pump see it is gone. Holders stay: they may apply to a
    /// resource registered later under the same key.
    private func retire(_ record: Record, error: DemandError) {
        record.registered = nil
        record.state = .asleep
        record.graceDeadline = nil
        record.pump?.cancel()
        record.pump = nil
        finishWaiters(record, error: error)
    }

    // MARK: Acquiring

    /// Holds `key` for `consumer`. The resource wakes if it is asleep; `Demand.ready()` waits for that. `ttl` makes
    /// the hold a lease the holder must `renew`.
    public func acquire(_ key: ResourceKey, by consumer: Consumer, ttl: Duration? = nil) -> Demand {
        let record = records[key] ?? Record(key: key)
        records[key] = record
        let id = UUID()
        let now = clock.now()
        record.holders[id] = Holder(consumer: consumer, since: now, expiresAt: ttl.map { now + $0 })
        reconcile(record)
        rescheduleTimer()
        publish()
        return Demand(registry: self, key: key, holderID: id, consumer: consumer)
    }

    /// Holds `key` for as long as `body` runs, after waiting for it to be awake.
    public func withDemand<T>(
        _ key: ResourceKey,
        by consumer: Consumer,
        ttl: Duration? = nil,
        _ body: () async throws -> T
    ) async throws -> T {
        let demand = acquire(key, by: consumer, ttl: ttl)
        defer { demand.release() }
        try await demand.ready()
        return try await body()
    }

    /// Releases every hold that belongs to `connection` (a remote device that disconnected).
    public func revoke(connection: UUID) {
        for record in Array(records.values) {
            let before = record.holders.count
            record.holders = record.holders.filter { $0.value.consumer.connection != connection }
            if record.holders.count != before { reconcile(record) }
        }
        dropEmptyRecords()
        rescheduleTimer()
        publish()
    }

    // MARK: Asking

    public func isInUse(_ key: ResourceKey) -> Bool {
        !(records[key]?.holders.isEmpty ?? true)
    }

    public func state(of key: ResourceKey) -> ResourceState? {
        guard let record = records[key], record.registered != nil else { return nil }
        return record.state
    }

    public func snapshot() -> [DemandStatus] {
        let now = clock.now()
        return records.values
            .filter { $0.registered != nil || !$0.holders.isEmpty }
            .sorted { $0.key.description < $1.key.description }
            .map { record in
                DemandStatus(
                    key: record.key,
                    state: record.registered == nil ? .asleep : record.state,
                    holders: record.holders.values
                        .sorted { ($0.since, $0.consumer.id) < ($1.since, $1.consumer.id) }
                        .map { holder in
                            HolderStatus(
                                kind: holder.consumer.kind,
                                label: holder.consumer.label,
                                ageSeconds: Self.seconds(now - holder.since),
                                leaseRemainingSeconds: holder.expiresAt.map { max(0, Self.seconds($0 - now)) }
                            )
                        },
                    graceRemainingSeconds: record.graceDeadline.map { max(0, Self.seconds($0 - now)) }
                )
            }
    }

    /// Waits until no resource is changing state. For tests.
    public func settle() async {
        while let pump = records.values.compactMap(\.pump).first {
            await pump.value
        }
    }

    // MARK: Demand's side

    fileprivate func holds(_ key: ResourceKey, _ holderID: UUID) -> Bool {
        records[key]?.holders[holderID] != nil
    }

    fileprivate func ensureAwake(_ key: ResourceKey, holder holderID: UUID) async throws {
        guard let record = records[key], record.holders[holderID] != nil else { throw DemandError.released }
        guard record.registered != nil else { return }   // nothing built yet; the owner builds it awake
        if record.state == .awake { return }
        let waiterID = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                record.waiters[waiterID] = continuation
                startPump(record)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancelWaiter(key, waiterID) }
        }
    }

    private func cancelWaiter(_ key: ResourceKey, _ waiterID: UUID) {
        records[key]?.waiters.removeValue(forKey: waiterID)?.resume(throwing: CancellationError())
    }

    fileprivate func renew(_ key: ResourceKey, holder holderID: UUID, ttl: Duration) {
        guard let record = records[key], var holder = record.holders[holderID] else { return }
        holder.expiresAt = clock.now() + ttl
        record.holders[holderID] = holder
        rescheduleTimer()
    }

    fileprivate func release(_ key: ResourceKey, holder holderID: UUID) {
        guard let record = records[key], record.holders.removeValue(forKey: holderID) != nil else { return }
        reconcile(record)
        dropEmptyRecords()
        rescheduleTimer()
        publish()
    }

    // MARK: State machine

    /// Brings `record`'s state in line with its holders. The only code that starts grace or a pump.
    private func reconcile(_ record: Record) {
        guard let registered = record.registered else { return }
        if record.holders.isEmpty {
            if record.state == .awake {
                record.state = .grace
                record.graceDeadline = clock.now() + registered.grace
                if registered.grace <= .zero { startPump(record) }
            }
        } else {
            switch record.state {
            case .grace:
                record.state = .awake
                record.graceDeadline = nil
            case .asleep, .sleeping:
                startPump(record)
            case .awake, .waking:
                break
            }
        }
    }

    private func startPump(_ record: Record) {
        guard record.pump == nil, let serial = record.registered?.serial else { return }
        record.pump = Task { @MainActor [weak self] in
            await self?.runPump(record, serial: serial)
        }
    }

    private func isCurrent(_ record: Record, _ serial: Int) -> Bool {
        record.registered?.serial == serial
    }

    /// The one place wake and sleep run. Every decision is made synchronously right before it is acted on, and
    /// re-made after each await.
    private func runPump(_ record: Record, serial: Int) async {
        defer {
            if isCurrent(record, serial) {
                record.pump = nil
                finishWaiters(record, error: record.state == .awake ? nil : (record.lastWakeFailure ?? .released))
                rescheduleTimer()
                publish()
            }
        }
        while isCurrent(record, serial), let registered = record.registered {
            if !record.holders.isEmpty {
                guard record.state == .asleep else { return }
                record.state = .waking
                publish()
                do {
                    try await registered.wake()
                } catch {
                    guard isCurrent(record, serial) else { return }
                    record.state = .asleep
                    record.lastWakeFailure = .wakeFailed(String(describing: error))
                    return
                }
                guard isCurrent(record, serial) else { return }
                record.lastWakeFailure = nil
                record.state = .awake
                publish()
                reconcile(record)   // a holder may have gone while we woke
                if record.state == .awake { return }
            } else if record.state == .grace, let deadline = record.graceDeadline, clock.now() >= deadline {
                if let canSleep = registered.canSleep {
                    let allowed = await canSleep()
                    guard isCurrent(record, serial) else { return }
                    // Asked, then looked again: a holder may have come, or the grace been restarted, while it answered.
                    guard record.state == .grace, record.holders.isEmpty else { continue }
                    if !allowed {
                        record.graceDeadline = clock.now() + max(registered.grace, .seconds(5))
                        return
                    }
                }
                record.state = .sleeping
                record.graceDeadline = nil
                publish()
                await registered.sleep()
                guard isCurrent(record, serial) else { return }
                record.state = .asleep
                publish()
            } else {
                return
            }
        }
    }

    /// Resumes everyone waiting for `record` to be ready: success when `error` is nil.
    private func finishWaiters(_ record: Record, error: DemandError?) {
        let waiters = record.waiters
        record.waiters = [:]
        for (_, continuation) in waiters {
            if let error { continuation.resume(throwing: error) } else { continuation.resume() }
        }
    }

    // MARK: Deadlines

    /// Ends expired leases and starts sleeping what has been in grace long enough. The timer and the Mac's wake call it;
    /// a host or a test with its own clock may call it after moving that clock.
    public func sweep() {
        let now = clock.now()
        for record in Array(records.values) {
            let expired = record.holders.filter { $0.value.expiresAt.map { $0 <= now } ?? false }.keys
            if !expired.isEmpty {
                for id in expired { record.holders.removeValue(forKey: id) }
                reconcile(record)
            }
            if record.state == .grace, let deadline = record.graceDeadline, deadline <= now {
                startPump(record)
            }
        }
        dropEmptyRecords()
        rescheduleTimer()
        publish()
    }

    /// One timer, set for the nearest grace or lease deadline.
    private func rescheduleTimer() {
        var next: Duration?
        for record in records.values {
            if record.state == .grace, let deadline = record.graceDeadline {
                next = min(next ?? deadline, deadline)
            }
            for holder in record.holders.values {
                if let expiresAt = holder.expiresAt { next = min(next ?? expiresAt, expiresAt) }
            }
        }
        guard next != timerDeadline || (next != nil && timer == nil) else { return }
        timer?.cancel()
        timer = nil
        timerDeadline = next
        guard let next else { return }
        let clock = clock
        timer = Task { @MainActor [weak self] in
            do { try await clock.sleep(until: next) } catch { return }
            self?.timerDeadline = nil
            self?.timer = nil
            self?.sweep()
        }
    }

    private func dropEmptyRecords() {
        for (key, record) in records where record.registered == nil && record.holders.isEmpty {
            records[key] = nil
        }
    }

    private func publish() {
        var counts: [String: Int] = [:]
        for record in records.values where record.registered != nil && record.state != .asleep {
            counts[record.key.namespace, default: 0] += 1
        }
        liveCounts.set(counts)
    }

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
    }
}

// MARK: - Registration

/// The owner's handle on a registered resource. Call `unregister()` when the resource is gone for good (a closed
/// tab); the registry itself never holds this object.
@MainActor
public final class Registration {
    private weak var registry: DemandRegistry?
    public let key: ResourceKey
    private let serial: Int

    fileprivate init(registry: DemandRegistry, key: ResourceKey, serial: Int) {
        self.registry = registry
        self.key = key
        self.serial = serial
    }

    /// Idempotent. Does nothing when a newer registration replaced this one.
    public func unregister() {
        registry?.unregister(key, serial: serial)
    }
}

// MARK: - Demand

/// One consumer's hold on one resource. Releasing it (or dropping it) lets the resource go to grace once nobody
/// else holds it.
@MainActor
public final class Demand {
    public let key: ResourceKey
    public let consumer: Consumer
    private weak var registry: DemandRegistry?
    private let holderID: UUID
    public private(set) var isReleased = false

    fileprivate init(registry: DemandRegistry, key: ResourceKey, holderID: UUID, consumer: Consumer) {
        self.registry = registry
        self.key = key
        self.holderID = holderID
        self.consumer = consumer
    }

    isolated deinit {
        release()
    }

    /// Suspends until the resource is awake. Throws if this demand was released, revoked or its lease ran out, or
    /// if the resource failed to wake. Returns at once for a resource that is not registered (nothing to wake).
    public func ready() async throws {
        guard !isReleased, let registry else { throw DemandError.released }
        try await registry.ensureAwake(key, holder: holderID)
    }

    /// Extends a lease: it now runs out `ttl` from now.
    public func renew(for ttl: Duration) {
        guard !isReleased else { return }
        registry?.renew(key, holder: holderID, ttl: ttl)
    }

    /// Whether the registry still counts this demand (it may have been revoked or its lease may have run out).
    public var isActive: Bool {
        !isReleased && (registry?.holds(key, holderID) ?? false)
    }

    /// Idempotent.
    public func release() {
        guard !isReleased else { return }
        isReleased = true
        registry?.release(key, holder: holderID)
    }
}
