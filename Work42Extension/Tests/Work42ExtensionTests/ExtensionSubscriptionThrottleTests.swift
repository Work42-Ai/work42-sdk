// ExtensionSubscriptionThrottleTests.swift — a plugin that resubscribes the moment a stream finishes is slowed, not just capped (WOR-1082).
//
// The cap alone held memory flat on 0.0.48 while ~700 opens a second still ran behind it. The throttle holds back the reply of every
// open that finds the cap full (100 ms, 200, 400 ... 5 s, reset after 30 s without a hit), so such a loop runs at the backoff's rate.

import Foundation
import Testing
import Work42PluginKit
@_spi(Telemetry) @testable import Work42Extension

@Suite("SubscriptionThrottle")
struct SubscriptionThrottleTests {
    private let t0 = ContinuousClock.now

    @Test("opens under the cap are never slowed")
    func underCapOpens() {
        var throttle = SubscriptionThrottle()
        for _ in 0..<100 { #expect(throttle.admit(overCap: false, recentOpens: 3, now: t0) == .open) }
        #expect(throttle.hits == 0 && throttle.pending == 0)
    }

    @Test("the delay doubles from 100 ms and stops at 5 s")
    func escalation() {
        let throttle = SubscriptionThrottle()
        let delays = (1...9).map { throttle.delay(forHit: $0) }
        #expect(delays == [.milliseconds(100), .milliseconds(200), .milliseconds(400), .milliseconds(800), .milliseconds(1_600),
                           .milliseconds(3_200), .seconds(5), .seconds(5), .seconds(5)])
    }

    @Test("a hit after 30 quiet seconds starts again from the base delay")
    func resets() {
        var throttle = SubscriptionThrottle()
        throttle.maxPending = 100
        for index in 0..<5 { _ = throttle.admit(overCap: true, recentOpens: 0, now: t0 + .seconds(index)) }
        #expect(throttle.hits == 5)
        // 29 s after the last hit: still the same run.
        #expect(throttle.admit(overCap: true, recentOpens: 0, now: t0 + .seconds(4 + 29)) == .wait(.milliseconds(3_200)))
        // 31 s after it: a new run.
        #expect(throttle.admit(overCap: true, recentOpens: 0, now: t0 + .seconds(33 + 31)) == .wait(.milliseconds(100)))
        #expect(throttle.hits == 1)
    }

    @Test("a burst of opens under the cap counts as a flood too")
    func burst() {
        var throttle = SubscriptionThrottle()
        #expect(throttle.admit(overCap: false, recentOpens: throttle.burstLimit - 1, now: t0) == .open)
        #expect(throttle.admit(overCap: false, recentOpens: throttle.burstLimit, now: t0) == .wait(.milliseconds(100)))
    }

    @Test("opens that ask at once are spaced a delay apart, and too many waiting are refused")
    func spacingAndRefusal() {
        var throttle = SubscriptionThrottle()
        throttle.maxPending = 3
        // hit 1: 100 ms from now; hit 2: its 200 ms starts when slot 1 ends (at 100 ms) so it waits 300 ms; hit 3: 400 ms after that.
        #expect(throttle.admit(overCap: true, recentOpens: 0, now: t0) == .wait(.milliseconds(100)))
        #expect(throttle.admit(overCap: true, recentOpens: 0, now: t0) == .wait(.milliseconds(300)))
        #expect(throttle.admit(overCap: true, recentOpens: 0, now: t0) == .wait(.milliseconds(700)))
        #expect(throttle.admit(overCap: true, recentOpens: 0, now: t0) == .refuse(after: .milliseconds(800)))
        #expect(throttle.pending == 3, "a refusal holds no slot")
        throttle.finish()
        #expect(throttle.pending == 2)
    }

    @Test("a disabled throttle opens everything")
    func disabled() {
        var throttle = SubscriptionThrottle.disabled
        #expect(throttle.isDisabled)
        #expect(throttle.admit(overCap: true, recentOpens: 10_000, now: t0) == .open)
    }
}

/// CPU time of the calling thread: the test and the host run on the main actor, so this is the main thread's own work, which
/// other suites running beside this one on other threads do not add to.
@MainActor private func processCPUSeconds() -> Double {
    var ts = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &ts)
    return Double(ts.tv_sec) + Double(ts.tv_nsec) / 1e9
}

private let tabsCall = ExtensionCall(service: "browser", method: "tabs", sessionId: "s", widgetId: "w")

extension ExtensionHostTests {

    /// A plugin that reads a stream until it finishes and then subscribes again at once, `loops` of them in parallel.
    private func retryLoops(_ wire: Wire, loops: Int) -> [Task<Void, Never>] {
        let proxy = wire.proxy
        return (0..<loops).map { _ in
            Task { while !Task.isCancelled { for await _ in proxy.tabs {}; await Task.yield() } }
        }
    }

    private func stop(_ loops: [Task<Void, Never>], _ wire: Wire) async {
        for loop in loops { loop.cancel() }
        await wire.settle { wire.alive == (0, 0, 0, 0) }
    }

    struct LoopMeasure {
        var opensPerSecond = 0.0, wakeUpsPerSecond = 0.0, evictionsPerSecond = 0.0, mainThreadCPU = 0.0
        var live = 0
        var flood: ExtensionHostServer.SubscriptionReport?
    }

    /// Runs `loops` retry-on-finish loops against a wire whose host and extension-side backoff are switched as asked, lets the delays
    /// escalate for `warmup` seconds and measures `window` seconds. `wakeUps` are the subscribe requests that reach the host.
    private func measureLoop(host: Bool, local: Bool, loops count: Int = 20, warmup: Double, window: Double) async -> LoopMeasure {
        let wire = Wire()
        wire.link.server.subscriptionCap = 4
        if !host { wire.link.server.subscriptionThrottle = .disabled }
        if !local { wire.channel.subscribeThrottle = .disabled }
        let loops = retryLoops(wire, loops: count)
        try? await Task.sleep(for: .seconds(warmup))
        let opened = wire.browser.opened.tabs, requests = wire.requests.total, hits = wire.link.server.subscriptionCapHits
        let cpu = processCPUSeconds()
        try? await Task.sleep(for: .seconds(window))
        var result = LoopMeasure()
        result.opensPerSecond = Double(wire.browser.opened.tabs - opened) / window
        result.wakeUpsPerSecond = Double(wire.requests.total - requests) / window
        result.evictionsPerSecond = Double(wire.link.server.subscriptionCapHits - hits) / window
        result.mainThreadCPU = (processCPUSeconds() - cpu) / window
        result.live = wire.browser.live.tabs
        result.flood = wire.link.server.floodReports().first
        await stop(loops, wire)
        return result
    }

    @Test("a retry-on-finish loop is slowed by the host from thousands of opens a second to about one, and its wake-ups with it")
    func retryLoopIsThrottledByTheHost() async {
        // 0.0.48: the cap alone.
        let before = await measureLoop(host: false, local: false, warmup: 0.5, window: 1)
        print("THROTTLE-MEASURE cap-only opens/s=\(before.opensPerSecond) wakeups/s=\(before.wakeUpsPerSecond) evictions/s=\(before.evictionsPerSecond) mainCPU=\(before.mainThreadCPU)")
        #expect(before.opensPerSecond >= 200, "the cap alone lets the loop spin: \(before)")
        #expect(before.wakeUpsPerSecond >= 200)

        // The host's hold alone (a plugin built before the extension-side backoff).
        let after = await measureLoop(host: true, local: false, warmup: 3, window: 4)
        print("THROTTLE-MEASURE host-throttle opens/s=\(after.opensPerSecond) wakeups/s=\(after.wakeUpsPerSecond) evictions/s=\(after.evictionsPerSecond) mainCPU=\(after.mainThreadCPU)")
        #expect(after.opensPerSecond <= 2, "opens a second once throttled: \(after.opensPerSecond) (was \(before.opensPerSecond))")
        #expect(after.wakeUpsPerSecond <= 3, "subscribe requests reaching the host a second: \(after.wakeUpsPerSecond) (was \(before.wakeUpsPerSecond))")
        #expect(after.evictionsPerSecond <= 2, "evictions a second once throttled: \(after.evictionsPerSecond)")
        #expect(after.live <= 4, "the cap still holds: \(after.live)")
        // Main-thread CPU is a stable assertion only when nothing else shares the main thread: `W42_STRICT_CPU=1 swift test --filter ...`.
        if ProcessInfo.processInfo.environment["W42_STRICT_CPU"] != nil {
            #expect(after.mainThreadCPU < 0.1, "host main-thread CPU: \(after.mainThreadCPU) of a core (was \(before.mainThreadCPU))")
        }
        #expect(after.flood?.kind == "browser.tabs" && after.flood?.widgetId == "w" && (after.flood?.delayed ?? 0) > 0, "who floods: \(String(describing: after.flood))")
        #expect((after.flood?.refused ?? 0) > 0, "once 8 opens wait the next are refused with an error")
    }

    @Test("the extension-side backoff slows the loop before it sends anything")
    func retryLoopIsThrottledAtTheSource() async {
        // The host does nothing here: only the channel's own gate stands between the loop and the wire.
        let source = await measureLoop(host: false, local: true, warmup: 3, window: 4)
        print("THROTTLE-MEASURE extension-gate opens/s=\(source.opensPerSecond) wakeups/s=\(source.wakeUpsPerSecond) evictions/s=\(source.evictionsPerSecond) mainCPU=\(source.mainThreadCPU)")
        #expect(source.wakeUpsPerSecond <= 3, "subscribe requests sent a second: \(source.wakeUpsPerSecond)")
        #expect(source.opensPerSecond <= 3, "opens a second: \(source.opensPerSecond)")
        #expect(source.evictionsPerSecond <= 3, "evictions a second: \(source.evictionsPerSecond)")
    }

    @Test("a reader that stops while its open is held back sends no subscribe at all")
    func abandonedOpenSendsNothing() async {
        let wire = Wire()
        wire.link.server.subscriptionThrottle = .disabled
        wire.channel.subscribeThrottle.burstLimit = 2
        wire.channel.subscribeThrottle.baseDelay = .milliseconds(300)
        wire.channel.subscribeThrottle.maxDelay = .milliseconds(300)
        let proxy = wire.proxy
        // The third open inside a second is held back 300 ms; stop reading it meanwhile.
        let readers = (0..<4).map { _ in Task { for await _ in proxy.tabs {} } }
        await wire.settle { wire.requests.total >= 2 }
        try? await Task.sleep(for: .milliseconds(100))
        for reader in readers { reader.cancel() }
        try? await Task.sleep(for: .milliseconds(900))
        #expect(wire.requests.total == 2, "only the opens that were not held back were sent: \(wire.requests.total)")
        await wire.settle { wire.alive == (0, 0, 0, 0) }
        #expect(wire.alive == (0, 0, 0, 0), "left alive: \(wire.alive)")
    }

    @Test("a widget that needs several streams is not slowed")
    func legitimateUseIsNotSlowed() async {
        let wire = Wire()
        let proxy = wire.proxy
        let started = ContinuousClock.now
        let readers = (0..<10).map { _ in Task { for await _ in proxy.tabs {} } } + (0..<10).map { _ in Task { for await _ in proxy.events {} } }
        await wire.settle { wire.browser.live.tabs == 10 && wire.browser.live.events == 10 }
        #expect(wire.browser.live.tabs == 10 && wire.browser.live.events == 10)
        #expect(ContinuousClock.now - started < .seconds(1), "all twenty opened without a hold-back")
        #expect(wire.link.server.floodReports().isEmpty, "nothing was throttled: \(wire.link.server.floodReports())")
        for reader in readers { reader.cancel() }
        await wire.settle { wire.alive == (0, 0, 0, 0) }
    }

    @Test("a throttled subscribe that is refused answers with a clear error")
    func refusedOpenSaysWhy() async throws {
        let wire = Wire()
        wire.link.server.subscriptionCap = 1
        wire.link.server.subscriptionThrottle.baseDelay = .milliseconds(10)
        wire.link.server.subscriptionThrottle.maxPending = 1
        let keeper = Task { for await _ in wire.proxy.tabs {} }
        await wire.settle { wire.browser.live.tabs == 1 }
        let server = wire.link.server
        let waiting = Task { try await server.admitStream(tabsCall, UUID()) }
        try? await Task.sleep(for: .milliseconds(1))
        do {
            _ = try await server.admitStream(tabsCall, UUID())
            Issue.record("a second open while one waits should be refused")
        } catch let error as WidgetServiceError {
            #expect(error.message.contains("too many subscriptions"), "message: \(error.message)")
            #expect(error.suggestion?.contains("open the stream once") == true)
        }
        #expect(try await waiting.value, "the open that was held back goes on")
        keeper.cancel()
        await wire.settle { wire.alive == (0, 0, 0, 0) }
    }

    @Test("after the connection is lost the new connection's opens are not slowed, and held-back opens do not start")
    func reopenAfterConnectionLoss() async {
        let wire = Wire()
        wire.link.server.subscriptionCap = 2
        wire.link.server.subscriptionThrottle.baseDelay = .milliseconds(300)
        wire.link.server.subscriptionThrottle.maxDelay = .milliseconds(300)
        let loops = retryLoops(wire, loops: 6)
        try? await Task.sleep(for: .milliseconds(150))
        #expect(wire.browser.live.tabs == 2)
        _ = wire.link.connectionLost()
        for loop in loops { loop.cancel() }
        // The opens held back when the link dropped come due and find a dead connection: nothing starts.
        try? await Task.sleep(for: .milliseconds(1_200))
        #expect(wire.browser.live.tabs == 0, "a held-back open started on a dead connection: \(wire.browser.live)")

        // A new connection's first opens are not delayed by what the old one did: the run state went with the connection.
        let reopened = ContinuousClock.now
        let admitted = try? await wire.link.server.admitStream(tabsCall, UUID())
        #expect(admitted == true && ContinuousClock.now - reopened < .milliseconds(100), "reopen after loss is immediate")
    }
}
