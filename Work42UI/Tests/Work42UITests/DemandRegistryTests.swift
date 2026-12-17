import Foundation
import Testing

@testable import Work42UI

// WOR-1133: the demand registry, on a clock the tests move by hand.

/// Holds a handler at a point until the test opens it.
private final class Gate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        if isOpen { return }
        await withCheckedContinuation { waiters.append($0) }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters = []
        for waiter in pending { waiter.resume() }
    }
}

private struct WakeFailure: Error {}

private let mac = Consumer(id: "mac", kind: .view, label: "This Mac")
private let ipad = Consumer(id: "ipad", kind: .remote, label: "iPad")
private let agent = Consumer(id: "agent", kind: .agentTool, label: "browser_navigate")

private final class Rig {
    let clock = ManualDemandClock()
    let registry: DemandRegistry
    let key = ResourceKey(namespace: "page", scope: "session", id: "tab-1")
    var log: [String] = []
    var overlapped = false
    var sleptWithHolder = false
    var wakeGate: Gate?
    var sleepGate: Gate?
    var wakeError: Error?
    var canSleepAnswer = true
    var canSleepGate: Gate?
    var asked = 0
    private var running = 0

    init() {
        registry = DemandRegistry(clock: clock, observesSystemWake: false)
    }

    @discardableResult
    func register(grace: Duration = .seconds(300), awake: Bool = true) -> Registration {
        registry.register(
            key, grace: grace, awake: awake,
            canSleep: { [self] in
                asked += 1
                if let canSleepGate { await canSleepGate.wait() }
                return canSleepAnswer
            },
            wake: { [self] in
                begin("wake")
                defer { running -= 1 }
                if let wakeGate { await wakeGate.wait() }
                if let wakeError { throw wakeError }
            },
            sleep: { [self] in
                begin("sleep")
                defer { running -= 1 }
                if registry.isInUse(key) { sleptWithHolder = true }
                if let sleepGate { await sleepGate.wait() }
            }
        )
    }

    private func begin(_ name: String) {
        if running > 0 { overlapped = true }
        running += 1
        log.append(name)
    }

    /// Moves time, lets the registry notice, and waits for it to finish what that started.
    func advance(_ amount: Duration) async {
        clock.advance(by: amount)
        registry.sweep()
        await registry.settle()
    }

    /// Lets queued tasks run until `condition` holds.
    func yield(until condition: () -> Bool) async {
        for _ in 0..<200 where !condition() { await Task.yield() }
    }

    func state() -> ResourceState? { registry.state(of: key) }
}

@Suite("DemandRegistry")
struct DemandRegistryTests {

    @Test("a resource nobody holds goes to grace, then sleeps when the grace ends")
    func unusedResourceSleeps() async {
        let rig = Rig()
        rig.register()
        #expect(rig.state() == .grace)
        await rig.advance(.seconds(299))
        #expect(rig.state() == .grace)
        #expect(rig.log.isEmpty)
        await rig.advance(.seconds(2))
        #expect(rig.state() == .asleep)
        #expect(rig.log == ["sleep"])
    }

    @Test("it stays awake while any holder remains, and grace starts only when the last one lets go")
    func mixedHolders() async {
        let rig = Rig()
        rig.register()
        let first = rig.registry.acquire(rig.key, by: mac)
        let second = rig.registry.acquire(rig.key, by: ipad)
        #expect(rig.state() == .awake)
        first.release()
        await rig.advance(.seconds(1_000))
        #expect(rig.state() == .awake)
        #expect(rig.log.isEmpty)
        second.release()
        #expect(rig.state() == .grace)
        await rig.advance(.seconds(301))
        #expect(rig.state() == .asleep)
    }

    @Test("a holder that returns during grace cancels the sleep")
    func reacquireDuringGrace() async {
        let rig = Rig()
        rig.register()
        let first = rig.registry.acquire(rig.key, by: mac)
        first.release()
        await rig.advance(.seconds(200))
        let second = rig.registry.acquire(rig.key, by: agent)
        #expect(rig.state() == .awake)
        await rig.advance(.seconds(1_000))
        #expect(rig.log.isEmpty)
        #expect(second.isActive)
    }

    @Test("asking for a sleeping resource wakes it, and ready() returns only once it is awake")
    func wakeOnAcquire() async throws {
        let rig = Rig()
        rig.register()
        await rig.advance(.seconds(301))
        #expect(rig.state() == .asleep)
        let demand = rig.registry.acquire(rig.key, by: mac)
        try await demand.ready()
        #expect(rig.state() == .awake)
        #expect(rig.log == ["sleep", "wake"])
    }

    @Test("a holder that arrives during a sleep waits for it to finish, then the resource wakes")
    func acquireDuringSleep() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.sleepGate = gate
        rig.register()
        rig.clock.advance(by: .seconds(301))
        rig.registry.sweep()
        await rig.yield { rig.state() == .sleeping }
        #expect(rig.state() == .sleeping)

        let demand = rig.registry.acquire(rig.key, by: ipad)
        let ready = Task { try await demand.ready() }
        await rig.yield { false }
        #expect(rig.log == ["sleep"])   // no wake on top of the running sleep

        gate.open()
        try await ready.value
        #expect(rig.log == ["sleep", "wake"])
        #expect(rig.state() == .awake)
        #expect(!rig.overlapped)
    }

    @Test("a wake that throws fails ready(), keeps the holder, and the next ask tries again")
    func failedWake() async throws {
        let rig = Rig()
        rig.register(awake: false)
        rig.wakeError = WakeFailure()
        let demand = rig.registry.acquire(rig.key, by: mac)
        await #expect(throws: DemandError.self) { try await demand.ready() }
        #expect(rig.state() == .asleep)
        #expect(demand.isActive)

        rig.wakeError = nil
        try await demand.ready()
        #expect(rig.state() == .awake)
    }

    @Test("releasing twice, or dropping the Demand, releases once")
    func releaseIsIdempotent() async {
        let rig = Rig()
        rig.register()
        let first = rig.registry.acquire(rig.key, by: mac)
        let second = rig.registry.acquire(rig.key, by: ipad)
        first.release()
        first.release()
        #expect(rig.state() == .awake)   // the iPad still holds it
        #expect(second.isActive)

        var dropped: Demand? = rig.registry.acquire(rig.key, by: agent)
        second.release()
        #expect(rig.state() == .awake)
        dropped = nil
        #expect(dropped == nil)
        #expect(rig.state() == .grace)
    }

    @Test("a resource that says it cannot sleep stays awake, is asked again after another grace, and sleeps once it can")
    func veto() async {
        let rig = Rig()
        rig.canSleepAnswer = false
        rig.register()
        await rig.advance(.seconds(301))
        #expect(rig.state() == .grace)
        #expect(rig.asked == 1)
        #expect(rig.log.isEmpty)

        await rig.advance(.seconds(100))   // the next ask is a grace after the refusal, not sooner
        #expect(rig.asked == 1)
        await rig.advance(.seconds(201))
        #expect(rig.asked == 2)
        #expect(rig.state() == .grace)

        rig.canSleepAnswer = true
        await rig.advance(.seconds(301))
        #expect(rig.state() == .asleep)
        #expect(rig.log == ["sleep"])
    }

    @Test("a holder that arrives while the resource is being asked whether it can sleep keeps it awake")
    func holderDuringVeto() async {
        let rig = Rig()
        let gate = Gate()
        rig.canSleepGate = gate
        rig.register()
        rig.clock.advance(by: .seconds(301))
        rig.registry.sweep()
        await rig.yield { rig.asked == 1 }
        #expect(rig.asked == 1)

        let demand = rig.registry.acquire(rig.key, by: ipad)
        gate.open()
        await rig.registry.settle()
        #expect(rig.state() == .awake)
        #expect(rig.log.isEmpty)
        #expect(demand.isActive)
    }

    @Test("a lease runs out unless renewed")
    func leases() async throws {
        let rig = Rig()
        rig.register()
        let demand = rig.registry.acquire(rig.key, by: ipad, ttl: .seconds(20))
        await rig.advance(.seconds(15))
        #expect(demand.isActive)
        demand.renew(for: .seconds(20))
        await rig.advance(.seconds(15))
        #expect(demand.isActive)   // renewed at 15, runs to 35, now 30
        await rig.advance(.seconds(10))
        #expect(!demand.isActive)
        #expect(!rig.registry.isInUse(rig.key))
        #expect(rig.state() == .grace)
        await #expect(throws: DemandError.released) { try await demand.ready() }
    }

    @Test("revoking a connection releases everything it held and nothing else")
    func revokeConnection() async {
        let rig = Rig()
        rig.register()
        let connection = UUID()
        let device = Consumer(id: "ipad", kind: .remote, label: "iPad", connection: connection)
        let remoteA = rig.registry.acquire(rig.key, by: device)
        let remoteB = rig.registry.acquire(ResourceKey(namespace: "files", scope: "s", id: "root"), by: device)
        let local = rig.registry.acquire(rig.key, by: mac)
        rig.registry.revoke(connection: connection)
        #expect(!remoteA.isActive && !remoteB.isActive)
        #expect(local.isActive)
        #expect(rig.state() == .awake)
        local.release()
        #expect(rig.state() == .grace)
    }

    @Test("a hold taken before the resource exists counts from the moment it is registered")
    func acquireBeforeRegister() async throws {
        let rig = Rig()
        let early = rig.registry.acquire(rig.key, by: ipad)
        try await early.ready()   // nothing to wake yet
        #expect(rig.registry.isInUse(rig.key))
        rig.register()
        #expect(rig.state() == .awake)
        early.release()
        #expect(rig.state() == .grace)
    }

    @Test("a resource registered asleep with a holder already waiting wakes at once")
    func registerAsleepWithHolder() async {
        let rig = Rig()
        let demand = rig.registry.acquire(rig.key, by: mac)   // dropping it would release the hold
        rig.register(awake: false)
        await rig.registry.settle()
        #expect(rig.log == ["wake"])
        #expect(rig.state() == .awake)
        #expect(demand.isActive)
    }

    @Test("unregistering fails anyone still waiting, and a stale registration cannot undo a newer one")
    func unregister() async throws {
        let rig = Rig()
        let gate = Gate()
        rig.wakeGate = gate
        let old = rig.register(awake: false)
        let demand = rig.registry.acquire(rig.key, by: mac)
        let ready = Task { try await demand.ready() }
        await rig.yield { rig.state() == .waking }
        old.unregister()
        await #expect(throws: DemandError.unregistered) { try await ready.value }
        gate.open()

        let replacement = rig.register()
        old.unregister()   // already gone; must not touch the new registration
        #expect(rig.state() != nil)
        replacement.unregister()
        #expect(rig.state() == nil)
    }

    @Test("the snapshot names each resource, its state and who holds it")
    func snapshot() async {
        let rig = Rig()
        rig.register()
        let lease = rig.registry.acquire(rig.key, by: ipad, ttl: .seconds(30))
        let local = rig.registry.acquire(rig.key, by: mac)
        await rig.advance(.seconds(10))
        let status = rig.registry.snapshot()
        #expect(local.isActive)
        #expect(status.count == 1)
        #expect(status.first?.state == .awake)
        #expect(status.first?.holders.map(\.kind) == [.remote, .view])
        #expect(status.first?.holders.first?.leaseRemainingSeconds == 20)
        #expect(status.first?.holders.first?.ageSeconds == 10)
        #expect(lease.isActive)
        #expect(rig.registry.liveCounts.awakeByNamespace() == ["page": 1])
    }

    @Test("random acquire, release, ready and time keep wake and sleep alternating, never overlapping, never with a holder")
    func randomModel() async throws {
        let rig = Rig()
        rig.register()
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return Int((seed >> 33) % UInt64(bound))
        }
        var held: [Demand] = []
        for _ in 0..<400 {
            switch next(4) {
            case 0:
                held.append(rig.registry.acquire(rig.key, by: [mac, ipad, agent][next(3)], ttl: next(3) == 0 ? .seconds(60) : nil))
            case 1 where !held.isEmpty:
                held.remove(at: next(held.count)).release()
            case 2:
                await rig.advance(.seconds(next(200) + 1))
            default:
                if let demand = held.randomElementDeterministic(next) { try? await demand.ready() }
            }
            await rig.registry.settle()
            if rig.registry.isInUse(rig.key) {
                try await held.first(where: { $0.isActive })?.ready()
                #expect(rig.state() == .awake)
            }
            #expect(!rig.overlapped)
            #expect(!rig.sleptWithHolder)
        }
        for demand in held { demand.release() }
        await rig.advance(.seconds(301))
        #expect(rig.state() == .asleep)
        // Starting awake, the log can only alternate sleep, wake, sleep, ...
        for (index, entry) in rig.log.enumerated() {
            #expect(entry == (index % 2 == 0 ? "sleep" : "wake"))
        }
    }
}

private extension Array {
    func randomElementDeterministic(_ next: (Int) -> Int) -> Element? {
        isEmpty ? nil : self[next(count)]
    }
}
