// ExtensionStatePusherLoopTests.swift — the state pusher must read only because something changed or a tick is due (WOR-1082).
//
// HomeServices' hsoa42 extension ran at 230-260% CPU with ConfluenceSpecWidget.intents read 74k-155k times per 2 s and no writes.
// In 4.5.1 the pusher's wake stream was hoisted out of the loop; its per-pass timer task still called `wake.yield()` after being
// cancelled (`try? Task.sleep` returns at once when cancelled), so after the first change the buffered wake of the previous pass's
// cancelled timer woke the next pass, which cancelled its own timer in turn: one read per task hop, forever, with no change.

import Foundation
import Observation
import SwiftUI
import Testing
@_spi(Telemetry) @testable import Work42Extension
import Work42PluginKit

/// A widget whose `intents` read observed state and return freshly built values (closures, new arrays of non-Equatable specs) on
/// every read, shaped like hsoa42's ConfluenceSpecWidget. `intentReads` counts the reads and is not observed.
@MainActor
@Observable
private final class SpinProbeWidget: Work42Widget, Work42WidgetHeaderLabels {
    let id = "probe"
    let title = "Probe"
    let icon = "circle"
    let linkIntents: [WidgetLinkIntentSpec] = []

    var version = 0
    var headerLabels: [WidgetHeaderLabel] = []
    /// A read that writes observed state: the shape of a plugin whose getter has a side effect.
    var churnsOnRead = false
    var churn = 0
    @ObservationIgnored var intentReads = 0

    var intents: [WidgetIntentSpec] {
        intentReads += 1
        if churnsOnRead { churn &+= 1 }
        return [WidgetIntentSpec(name: "go", title: "Go", icon: "circle", placement: [.palette, .actionArea],
                                 actionAreaStyle: .labeled, isEnabled: { [self] in version >= 0 },
                                 actionAreaTitle: { [self] in "v\(version)" }, perform: {})]
    }

    func makeView(services: SessionServices) -> AnyView { AnyView(Text("probe")) }
}

/// A background agent with `@Observable` header labels and other stored state that is not ignored (hsoa42's agents); `reads`
/// counts the pusher's reads of `headerLabels`.
@MainActor
@Observable
private final class CountingAgent: WidgetBackgroundAgent {
    var shown: [WidgetHeaderLabel] = []
    var polls = 0
    @ObservationIgnored var reads = 0
    var headerLabels: [WidgetHeaderLabel] { reads += 1; return shown }
    func start(services: WidgetBackgroundServices) {}
    func stop() {}
}

@MainActor
private final class Sent {
    var states: [(at: ContinuousClock.Instant, state: ExtensionPayload.WidgetState)] = []
    func record(_ state: ExtensionPayload.WidgetState) { states.append((.now, state)) }
}

@MainActor
private func sleep(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

@Suite("State pusher reads only for a change or a tick", .serialized)
@MainActor
struct ExtensionStatePusherLoopTests {

    // MARK: the bug, through the real runtime (runs unchanged on 4.5.1 / 4.5.2, where it counts hundreds of thousands)

    @Test("a widget that changed once and then never again is not read in a loop")
    func noWritesNoSpinThroughTheRuntime() async {
        let widget = SpinProbeWidget()
        let pair = Pair(widgets: [ExtensionWidgetFactory("probe") { widget }])
        pair.link.server.widgetEvents = { _ in }
        pair.link.server.attach(hostServices(shell: CountingShell(), storage: MemoryStore(), sessionId: "s1"),
                                widgetId: "probe", sessionId: "s1")
        // The runtime makes the instance, and its pusher, on first use.
        #expect((try? pair.runtime.instance(widgetId: "probe", sessionId: "s1", worktreePath: nil)) != nil)
        await sleep(150)
        widget.version = 1           // a real change inside the first tick: this is what arms the spin
        await sleep(300)
        let before = widget.intentReads
        await sleep(2000)            // no writes
        let reads = widget.intentReads - before
        // Two reads a pass (the observed read and the tick) and a pass a second: a handful. 4.5.1 reads ~100k times here.
        #expect(reads >= 1, "the pusher is not running, the test proves nothing")
        #expect(reads <= 20, "read \(reads) times in 2 s with no writes")
        pair.crash()
    }

    // MARK: the fix, on the pusher itself

    @Test("widget: no writes, reads follow the tick")
    func widgetIdle() async {
        let widget = SpinProbeWidget()
        let sent = Sent()
        let pusher = ExtensionStatePusher.widget(widget, label: "test", send: { sent.record($0) })
        await sleep(150)
        widget.version = 1
        await sleep(300)
        let before = widget.intentReads
        await sleep(2000)
        let reads = widget.intentReads - before
        #expect(reads <= 12, "read \(reads) times in 2 s with no writes")
        #expect(sent.states.last?.state.intents.first?.title == "v1")
        pusher.cancel()
    }

    @Test("agent: no writes, reads follow the tick")
    func agentIdle() async {
        let agent = CountingAgent()
        let sent = Sent()
        let pusher = ExtensionStatePusher.agent(agent, label: "test", send: { sent.record($0) })
        await sleep(150)
        agent.shown = [WidgetHeaderLabel(text: "1 PR")]
        await sleep(300)
        agent.polls += 1             // a stored property the labels do not read
        let before = agent.reads
        await sleep(2000)
        let reads = agent.reads - before
        #expect(reads <= 6, "read \(reads) times in 2 s with no writes")
        #expect(sent.states.last?.state.headerLabels.first?.text == "1 PR")
        pusher.cancel()
    }

    @Test("a read that writes what it reads is capped at 20 reads a second")
    func selfTriggeringRead() async {
        let widget = SpinProbeWidget()
        widget.churnsOnRead = true
        let pusher = ExtensionStatePusher.widget(widget, label: "test", send: { _ in })
        await sleep(200)
        let before = widget.intentReads
        await sleep(1000)
        let reads = widget.intentReads - before
        // 20 passes a second, two reads each, plus slack for the scheduler.
        #expect(reads <= 60, "read \(reads) times in 1 s")
        pusher.cancel()
    }

    @Test("a change reaches the host promptly")
    func latency() async {
        let widget = SpinProbeWidget()
        let sent = Sent()
        let pusher = ExtensionStatePusher.widget(widget, label: "test", send: { sent.record($0) })
        await sleep(300)
        var worst = Duration.zero
        for version in 1...5 {
            await sleep(120)
            let wrote = ContinuousClock.now
            widget.version = version
            while sent.states.last?.state.intents.first?.title != "v\(version)", ContinuousClock.now - wrote < .seconds(2) {
                await sleep(5)
            }
            let arrived = sent.states.last(where: { $0.state.intents.first?.title == "v\(version)" })?.at
            #expect(arrived != nil, "v\(version) never arrived")
            if let arrived { worst = max(worst, arrived - wrote) }
        }
        #expect(worst < .milliseconds(250), "slowest change took \(worst)")
        pusher.cancel()
    }

    @Test("a burst of writes is one read and one push, and the last value wins")
    func burstCoalesces() async {
        let widget = SpinProbeWidget()
        let sent = Sent()
        let pusher = ExtensionStatePusher.widget(widget, label: "test", send: { sent.record($0) })
        await sleep(300)
        let pushes = sent.states.count
        for version in 1...500 { widget.version = version }   // one synchronous burst
        await sleep(400)
        #expect(sent.states.count - pushes <= 2, "\(sent.states.count - pushes) pushes for one burst")
        #expect(sent.states.last?.state.intents.first?.title == "v500")
        pusher.cancel()
    }

    @Test("an unchanged state is still resent on the heartbeat")
    func heartbeatStillSends() async {
        let widget = SpinProbeWidget()
        let sent = Sent()
        let pusher = ExtensionStatePusher.widget(widget, label: "test", send: { sent.record($0) })
        await sleep(Int(ExtensionStatePusher.heartbeat * 1000) + 1500)
        #expect(sent.states.count >= 2)
        pusher.cancel()
    }

    // MARK: the governor

    @Test("the governor trips after back-to-back unchanged reads, once, and a change releases it")
    func governorTrips() {
        var governor = PushGovernor()
        var now = ContinuousClock.now
        let trips = ExtensionPusherTelemetry.counters.trips
        _ = governor.record(changed: true, now: now)
        var logged = 0
        for _ in 0..<(PushGovernor.tripAfter + 50) {
            now += .milliseconds(50)
            if governor.record(changed: false, now: now) { logged += 1 }
        }
        #expect(governor.tripped)
        #expect(governor.gap == PushGovernor.trippedGap)
        #expect(logged == 1)
        #expect(ExtensionPusherTelemetry.counters.trips == trips + 1)
        now += .seconds(1)
        _ = governor.record(changed: true, now: now)
        #expect(!governor.tripped)
        #expect(governor.gap == PushGovernor.minGap)
    }

    @Test("ticks a quarter second apart never trip the governor")
    func governorIgnoresTicks() {
        var governor = PushGovernor()
        var now = ContinuousClock.now
        for _ in 0..<1000 {
            now += .milliseconds(250)
            _ = governor.record(changed: false, now: now)
        }
        #expect(!governor.tripped)
    }

    @Test("a tripped governor logs again only after a minute")
    func governorLogsOncePerMinute() {
        var governor = PushGovernor()
        var now = ContinuousClock.now
        var logged = 0
        for _ in 0..<3 {
            _ = governor.record(changed: true, now: now)
            for _ in 0..<(PushGovernor.tripAfter + 1) {
                now += .milliseconds(50)
                if governor.record(changed: false, now: now) { logged += 1 }
            }
            now += .seconds(5)
        }
        #expect(logged == 1, "three trips inside a minute logged \(logged) times")
        _ = governor.record(changed: true, now: now)
        now += .seconds(61)
        for _ in 0..<(PushGovernor.tripAfter + 1) {
            now += .milliseconds(50)
            if governor.record(changed: false, now: now) { logged += 1 }
        }
        #expect(logged == 2)
    }
}
