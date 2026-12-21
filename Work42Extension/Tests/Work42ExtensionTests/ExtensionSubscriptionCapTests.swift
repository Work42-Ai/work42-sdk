// ExtensionSubscriptionCapTests.swift — the host's backstop against a plugin that floods subscriptions (WOR-1082).
//
// Whatever a plugin does, one widget may hold only `subscriptionCap` live subscriptions of one kind: the oldest is finished to make
// room, the cap hit is counted and reported, and losing the connection cancels what is left without one long pass on the main actor.

import Foundation
import Testing
import Work42PluginKit
@_spi(Telemetry) @testable import Work42Extension

/// How many readers' loops have ended.
private actor Ended {
    private(set) var count = 0
    func note() { count += 1 }
}

// Part of `ExtensionHostTests` (see ExtensionStreamLeakTests.swift): the registry the fake browser is installed in is process-global.
extension ExtensionHostTests {

    @Test("past the cap the oldest subscription is finished, counted and reported once")
    func capEndsTheOldest() async {
        let wire = Wire()
        wire.link.server.subscriptionCap = 4
        wire.link.server.subscriptionThrottle = .disabled
        wire.channel.subscribeThrottle = .disabled
        var reports: [ExtensionHostServer.SubscriptionReport] = []
        wire.link.server.subscriptionCapHit = { reports.append($0) }
        let ended = Ended()
        let proxy = wire.proxy
        var readers: [Task<Void, Never>] = []
        for _ in 0..<10 {
            readers.append(Task { for await _ in proxy.tabs {}; await ended.note() })
            // One at a time, so "oldest" is the first created.
            await wire.settle { wire.link.server.liveSubscriptionCount >= 1 }
            try? await Task.sleep(for: .milliseconds(15))
        }
        await wire.settle { wire.browser.live.tabs == 4 && wire.link.server.subscriptionCapHits == 6 }
        #expect(wire.link.server.liveSubscriptionCount == 4, "live: \(wire.link.server.liveSubscriptionCount)")
        #expect(wire.browser.live.tabs == 4, "host subscriptions alive: \(wire.browser.live.tabs)")
        #expect(wire.link.server.subscriptionCapHits == 6)
        for _ in 0..<60 where await ended.count != 6 { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(await ended.count == 6, "the six oldest readers see their stream finish")
        #expect(reports.count == 1 && reports.first?.widgetId == "w" && reports.first?.kind == "browser.tabs", "one report a minute: \(reports)")
        #expect((reports.first?.opensPerSecond ?? 0) > 0 && (reports.first?.opened ?? 0) >= 5, "the report carries the rate: \(reports)")
        let top = wire.link.server.subscriptionReports(limit: 1).first
        #expect(top?.kind == "browser.tabs" && top?.opened == 10 && top?.evicted == 6, "stats: \(String(describing: top))")

        // The kinds are counted apart: events are not squeezed by tabs.
        let eventReaders = (0..<4).map { _ in Task { for await _ in proxy.events {} } }
        await wire.settle { wire.browser.live.events == 4 }
        #expect(wire.browser.live.events == 4 && wire.browser.live.tabs == 4)

        for reader in readers + eventReaders { reader.cancel() }
        await wire.settle { wire.alive == (0, 0, 0, 0) }
        #expect(wire.alive == (0, 0, 0, 0), "left alive: \(wire.alive)")
    }

    @Test("a second widget has a cap of its own")
    func capIsPerWidget() async {
        let wire = Wire()
        wire.link.server.subscriptionCap = 2
        wire.attach(widget: "other")
        let first = wire.proxy, second = wire.proxy(widget: "other")
        let readers = (0..<2).map { _ in Task { for await _ in first.tabs {} } } + (0..<2).map { _ in Task { for await _ in second.tabs {} } }
        await wire.settle { wire.browser.live.tabs == 4 }
        #expect(wire.browser.live.tabs == 4 && wire.link.server.subscriptionCapHits == 0)
        for reader in readers { reader.cancel() }
        await wire.settle { wire.alive == (0, 0, 0, 0) }
    }

    @Test("a flood of subscriptions is bounded, and losing the connection cancels what is left")
    func floodThenConnectionLost() async {
        let wire = Wire()
        wire.link.server.subscriptionThrottle = .disabled
        wire.channel.subscribeThrottle = .disabled
        let proxies = (0..<30).map { index -> ExtensionBrowserTabsProxy in
            wire.attach(widget: "w\(index)")
            return wire.proxy(widget: "w\(index)")
        }
        // 30 widgets x 2 kinds x 40 readers each: 2,400 asked for, 960 allowed by the cap of 16.
        var readers: [Task<Void, Never>] = []
        for proxy in proxies {
            for _ in 0..<40 {
                readers.append(Task { for await _ in proxy.tabs {} })
                readers.append(Task { for await _ in proxy.events {} })
            }
        }
        await wire.settle { wire.link.server.subscriptionCapHits >= 1_440 && wire.link.server.liveSubscriptionCount == 960 }
        #expect(wire.link.server.liveSubscriptionCount <= 960, "the flood is bounded: \(wire.link.server.liveSubscriptionCount)")
        #expect(wire.link.server.subscriptionCapHits == 1_440)

        wire.link.connectionLost()
        #expect(wire.link.server.openStreamCount == 0, "the server forgets every stream at once")
        await wire.settle { wire.browser.live.tabs == 0 && wire.browser.live.events == 0 }
        #expect(wire.browser.live.tabs == 0 && wire.browser.live.events == 0, "alive after the loss: \(wire.browser.live)")
        for reader in readers { reader.cancel() }
    }
}
