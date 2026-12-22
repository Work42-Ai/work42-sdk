// ExtensionParkedStreamTests.swift — a widget that is not shown is not served its browser streams (WOR-1082).
//
// A plugin that subscribed to `browser.tabs` / `browser.events` of a widget nobody had open cost 0.0.49 about 13 opens a second and
// the app's wake-ups behind them. The host now holds such a subscription's reply, without a timer, until the widget is shown.

import Foundation
import Testing
import Work42PluginKit
@_spi(Telemetry) @testable import Work42Extension

/// Counts what a reader took off a stream.
nonisolated final class StateCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var total: Int { lock.withLock { count } }
}

extension ExtensionHostTests {

    /// Waits for `condition` itself, not for a fixed number of 25 ms turns (`Wire.settle` gives up after 1.5 s, which a loaded machine
    /// running other suites does not always meet). Returns at once when it holds; a real failure still ends at the deadline.
    @MainActor
    private func waitFor(_ condition: @MainActor () -> Bool, seconds: Double = 20) async {
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !condition(), ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    @Test("subscriptions for a widget that is not shown wait with no wake-ups, and all go on when it is shown")
    func parkedUntilShown() async {
        let wire = Wire()
        let server = wire.link.server
        var shown = false
        server.widgetIsShown = { _, _ in shown }
        let proxy = wire.proxy
        let readers = (0..<8).map { _ in Task { for await _ in proxy.tabs {} } } + (0..<8).map { _ in Task { for await _ in proxy.events {} } }
        await waitFor { server.parkedStreamCount == 16 }
        #expect(server.parkedStreamCount == 16, "parked: \(server.parkedStreamCount)")
        #expect(wire.browser.opened.tabs == 0 && wire.browser.opened.events == 0, "nothing was opened for a widget that is not shown")

        // Parked is quiet: no request reaches the host, nothing is opened, however long it waits.
        let requests = wire.requests.total
        try? await Task.sleep(for: .seconds(2))
        #expect(wire.requests.total == requests, "wake-ups while parked: \(wire.requests.total - requests)")
        #expect(wire.browser.opened.tabs == 0 && server.parkedStreamCount == 16)

        shown = true
        server.widgetShownChanged(widgetId: "w", sessionId: "s")
        await waitFor { wire.browser.live.tabs == 8 && wire.browser.live.events == 8 }
        #expect(wire.browser.live.tabs == 8 && wire.browser.live.events == 8, "served once shown: \(wire.browser.live)")
        #expect(server.parkedStreamCount == 0)
        for reader in readers { reader.cancel() }
        await waitFor { wire.alive == (0, 0, 0, 0) }
    }

    /// What the plugin's tab strip depends on: parking holds the subscription, never the state. The first thing a subscription yields is
    /// the widget's current tabs, and a reader that waited for its tile gets it the moment the tile mounts, with no navigation.
    @Test("a reader parked until its tile mounts is handed the current state at once, with nothing else happening")
    func parkedReaderGetsTheCurrentStateWhenShown() async {
        let wire = Wire()
        wire.browser.emitOnSubscribe = true
        let server = wire.link.server
        var shown = false
        server.widgetIsShown = { _, _ in shown }
        let proxy = wire.proxy
        let states = StateCounter()
        let reader = Task { for await _ in proxy.tabs { states.add() } }
        await waitFor { server.parkedStreamCount == 1 }
        try? await Task.sleep(for: .milliseconds(300))
        #expect(states.total == 0, "nothing is served while the tile is not mounted")

        shown = true
        server.widgetShownChanged(widgetId: "w", sessionId: "s")
        await waitFor { states.total >= 1 }
        #expect(states.total >= 1, "the current state reaches the reader on mount: \(states.total)")
        reader.cancel()
        await waitFor { wire.alive == (0, 0, 0, 0) }
    }

    @Test("a tile that unmounts and mounts again releases the subscriptions that waited in between, each time")
    func remountReleasesAgain() async {
        let wire = Wire()
        wire.browser.emitOnSubscribe = true
        let server = wire.link.server
        var shown = true
        server.widgetIsShown = { _, _ in shown }
        let proxy = wire.proxy

        for round in 1...3 {
            shown = false
            let states = StateCounter()
            let reader = Task { for await _ in proxy.tabs { states.add() } }
            await waitFor { server.parkedStreamCount == 1 }
            #expect(server.parkedStreamCount == 1, "round \(round): waiting while hidden")
            // A notification while the widget is still not shown (an unmount) changes nothing.
            server.widgetShownChanged(widgetId: "w", sessionId: "s")
            #expect(server.parkedStreamCount == 1, "round \(round): still waiting")
            shown = true
            server.widgetShownChanged(widgetId: "w", sessionId: "s")
            await waitFor { states.total >= 1 }
            #expect(states.total >= 1, "round \(round): served on the mount")
            reader.cancel()
            await waitFor { wire.alive == (0, 0, 0, 0) }
        }
    }

    @Test("a notification that arrives before any subscription is harmless, and the subscription after it is served at once")
    func shownBeforeSubscribing() async {
        let wire = Wire()
        wire.browser.emitOnSubscribe = true
        let server = wire.link.server
        server.widgetIsShown = { _, _ in true }
        server.widgetShownChanged(widgetId: "w", sessionId: "s")
        let states = StateCounter()
        let proxy = wire.proxy
        let reader = Task { for await _ in proxy.tabs { states.add() } }
        await waitFor { states.total >= 1 }
        #expect(states.total >= 1 && server.parkedStreamCount == 0)
        reader.cancel()
        await waitFor { wire.alive == (0, 0, 0, 0) }
    }

    @Test("a parked subscription whose reader stops is released at once")
    func parkedCancelIsPrompt() async {
        let wire = Wire()
        let server = wire.link.server
        server.widgetIsShown = { _, _ in false }
        let proxy = wire.proxy
        let readers = (0..<6).map { _ in Task { for await _ in proxy.tabs {} } }
        await wire.settle { server.parkedStreamCount == 6 }
        for reader in readers { reader.cancel() }
        await wire.settle { server.parkedStreamCount == 0 && wire.alive == (0, 0, 0, 0) }
        #expect(server.parkedStreamCount == 0, "still parked: \(server.parkedStreamCount)")
        #expect(wire.alive == (0, 0, 0, 0), "left alive: \(wire.alive)")
    }

    @Test("a background agent's subscription is never parked, and a lost connection releases the parked ones")
    func agentIsServedAndConnectionLossReleases() async throws {
        let wire = Wire()
        let server = wire.link.server
        server.widgetIsShown = { _, _ in false }
        let agentCall = ExtensionCall(service: "browser", method: "tabs", sessionId: "s", widgetId: "w", agent: true)
        let waiting = Task { try await server.admitStream(ExtensionCall(service: "browser", method: "tabs", sessionId: "s", widgetId: "w"), UUID()) }
        await wire.settle { server.parkedStreamCount == 1 }
        #expect(server.parkedStreamCount == 1)
        let served = try await server.admitStream(agentCall, UUID())
        #expect(served, "an agent's call is served at once")
        server.stopStreams()
        let released = try await waiting.value
        #expect(released == false, "the parked open is released as cancelled")
        #expect(server.parkedStreamCount == 0)
    }

    @Test("more waiting subscriptions than the limit refuse the oldest with an error")
    func parkLimitRefusesOldest() async {
        let wire = Wire()
        let server = wire.link.server
        server.widgetIsShown = { _, _ in false }
        server.parkLimit = 2
        let call = ExtensionCall(service: "browser", method: "events", sessionId: "s", widgetId: "w")
        let first = Task { try await server.admitStream(call, UUID()) }
        await wire.settle { server.parkedStreamCount == 1 }
        let second = Task { try await server.admitStream(call, UUID()) }
        await wire.settle { server.parkedStreamCount == 2 }
        let third = Task { try await server.admitStream(call, UUID()) }
        await wire.settle { server.parkedStreamCount == 2 && first.isCancelled == false }
        do {
            _ = try await first.value
            Issue.record("the oldest waiting open should be refused")
        } catch let error as WidgetServiceError {
            #expect(error.message.contains("waiting for this widget to be shown"), "message: \(error.message)")
        } catch {
            Issue.record("unexpected \(error)")
        }
        server.stopStreams()
        _ = try? await second.value
        _ = try? await third.value
    }
}
