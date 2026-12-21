// ExtensionStreamLeakTests.swift — a stream a plugin creates and drops, or stops reading, must leave nothing alive (WOR-1082).
//
// Telemetry from a 0.0.47 Mac showed a plugin extension host leaking one bundle (a BrowserEvent stream, a BrowserTabsState
// stream, two `AsyncStream<Data>`, a dozen task stacks) about 234 times a second with no widget open. `services.browser.tabs`
// and `.events` are computed properties: each access subscribed on the host at once, and the proxy's task kept the stream alive
// whether or not anyone ever iterated it. These tests drive the real proxies against a real host server and count what stays.

import Foundation
import Testing
import Work42PluginKit
@_spi(Telemetry) @testable import Work42Extension

/// The host's browser: counts the subscriptions it was asked for and how many are still alive.
nonisolated final class CountingBrowser: BrowserTabsService, @unchecked Sendable {
    private let lock = NSLock()
    private var tabsOpened = 0, tabsLive = 0, eventsOpened = 0, eventsLive = 0
    /// Items each new subscription yields at once, so a consumer has something to take before it stops.
    var emitOnSubscribe = false

    var opened: (tabs: Int, events: Int) { lock.withLock { (tabsOpened, eventsOpened) } }
    var live: (tabs: Int, events: Int) { lock.withLock { (tabsLive, eventsLive) } }

    func setTabs(_ tabs: [BrowserTab]) async throws {}
    func selectTab(_ id: UUID) async throws {}
    func updateTab(_ id: UUID, title: String?, url: URL?, icon: String?) async throws {}

    var tabs: AsyncStream<BrowserTabsState> {
        lock.withLock { tabsOpened += 1; tabsLive += 1 }
        let emit = emitOnSubscribe
        return AsyncStream { continuation in
            // The host reads `services.browser.tabs` on the main actor; `BrowserTabsState`'s initializer is main-actor isolated.
            if emit { continuation.yield(MainActor.assumeIsolated { BrowserTabsState(tabs: [], activeTabId: nil, address: "") }) }
            continuation.onTermination = { [self] _ in lock.withLock { tabsLive -= 1 } }
        }
    }

    var events: AsyncStream<BrowserEvent> {
        lock.withLock { eventsOpened += 1; eventsLive += 1 }
        let emit = emitOnSubscribe
        return AsyncStream { continuation in
            if emit { continuation.yield(.newTabRequested) }
            continuation.onTermination = { [self] _ in lock.withLock { eventsLive -= 1 } }
        }
    }
}

/// The host's files service: counts the `watch` streams still alive.
nonisolated final class WatchingFiles: WidgetFileService, @unchecked Sendable {
    private let lock = NSLock()
    private var alive = 0
    var live: Int { lock.withLock { alive } }
    func read(_ relativePath: String) async throws -> Data { Data() }
    func list(_ relativeDir: String) async throws -> [WidgetFileEntry] { [] }
    func write(_ relativePath: String, data: Data) async throws {}
    func remove(_ relativePath: String) async throws {}
    func watch(_ relativePath: String) -> AsyncStream<Void> {
        lock.withLock { alive += 1 }
        return AsyncStream { continuation in
            continuation.onTermination = { [self] _ in lock.withLock { alive -= 1 } }
        }
    }
}

nonisolated final class SubscribeRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func add() { lock.withLock { count += 1 } }
    var total: Int { lock.withLock { count } }
}

/// One extension channel wired to a real host server whose widget `w` in session `s` has `browser` for `services.browser`.
@MainActor
final class Wire {
    let link: ExtensionHostLink
    let channel: ExtensionChannel
    let scope: ExtensionServiceScope
    let browser: CountingBrowser
    /// How many `browser.tabs` / `browser.events` subscribe requests reached the host: its wake-ups from the plugin.
    let requests: SubscribeRequestCounter
    private let previous = BrowserTabsRegistry.resolve

    /// - Parameter delaySubscribe: holds each `browser.*` subscription call on its way to the host for this long, so a
    ///   `stream.cancel` sent after it can overtake it, as two XPC requests can.
    init(delaySubscribe: Duration? = nil) {
        let browser = CountingBrowser()
        self.browser = browser
        // Every `Pair` in the other suites installs its own `BrowserTabsRegistry.resolve` when it connects, and they run beside
        // this one, so the fake is put back just before each call reaches the host and again when the gate is asked.
        let claim: @MainActor () -> Void = { BrowserTabsRegistry.resolve = { _ in browser } }
        let link = ExtensionHostLink(transport: ClosureExtensionTransport { _, reply in reply(nil) })
        link.server.authorizeCall = { _, _ in claim() }
        let requests = SubscribeRequestCounter()
        self.requests = requests
        let channel = ExtensionChannel(transport: ClosureExtensionTransport { data, reply in
            let subscribing = ["browser.tabs", "browser.events"].contains((try? ExtensionJSON.decode(ExtensionCall.self, from: data))?.name)
            if subscribing { requests.add() }
            Task { @MainActor in
                if let delaySubscribe, subscribing { try? await Task.sleep(for: delaySubscribe) }
                claim()
                reply(await link.handleIncoming(data))
            }
        })
        link.server.push = { channel.deliver($0) }
        self.link = link
        self.channel = channel
        scope = ExtensionServiceScope(channel: channel, sessionId: "s", widgetId: "w")
        claim()
        attach(widget: "w")
    }

    deinit { MainActor.assumeIsolated { BrowserTabsRegistry.resolve = previous } }

    func attach(widget: String) {
        link.server.attach(hostServices(shell: CountingShell(), storage: MemoryStore(), sessionId: "s"), widgetId: widget, sessionId: "s")
    }

    var proxy: ExtensionBrowserTabsProxy { ExtensionBrowserTabsProxy(scope: scope) }

    func proxy(widget: String) -> ExtensionBrowserTabsProxy {
        ExtensionBrowserTabsProxy(scope: ExtensionServiceScope(channel: channel, sessionId: "s", widgetId: widget))
    }

    /// What is still alive on each side: the extension's open streams, the host's, and the host's browser subscriptions.
    var alive: (channel: Int, host: Int, tabs: Int, events: Int) {
        (channel.openStreamCount, link.server.openStreamCount, browser.live.tabs, browser.live.events)
    }

    func settle(until done: @MainActor () -> Bool = { false }) async {
        for _ in 0..<60 {
            if done() { return }
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}

// Part of `ExtensionHostTests`: these swap the process-global `BrowserTabsRegistry.resolve` for a counting fake, and every `Pair`
// there installs its own, so they run one after the other with those, not beside them.
extension ExtensionHostTests {
    static let rounds = 200

    @Test("tabs and events read over and over and dropped without iterating subscribe to nothing")
    func droppedWithoutIterating() async {
        let wire = Wire()
        for _ in 0..<Self.rounds {
            _ = wire.proxy.tabs
            _ = wire.proxy.events
        }
        await wire.settle { wire.alive == (0, 0, 0, 0) }
        let alive = wire.alive
        #expect(alive.channel == 0, "extension streams still open: \(alive.channel)")
        #expect(alive.host == 0, "host stream tasks still open: \(alive.host)")
        #expect(alive.tabs == 0 && alive.events == 0, "host browser subscriptions alive: tabs \(alive.tabs), events \(alive.events)")
    }

    @Test("a consumer that takes one item and breaks leaves nothing behind")
    func iteratedThenBroke() async {
        let wire = Wire()
        wire.browser.emitOnSubscribe = true
        for _ in 0..<50 {
            for await _ in wire.proxy.tabs { break }
            for await _ in wire.proxy.events { break }
        }
        await wire.settle { wire.alive == (0, 0, 0, 0) }
        let alive = wire.alive
        #expect(alive.channel == 0, "extension streams still open: \(alive.channel)")
        #expect(alive.host == 0, "host stream tasks still open: \(alive.host)")
        #expect(alive.tabs == 0 && alive.events == 0, "host browser subscriptions alive: tabs \(alive.tabs), events \(alive.events)")
    }

    @Test("a consumer parked on a quiet stream, then cancelled, tears the host subscription down")
    func cancelledWhileParked() async {
        let wire = Wire()
        let proxy = wire.proxy
        let readers = (0..<10).map { _ in
            Task { for await _ in proxy.tabs {} }
        } + (0..<10).map { _ in
            Task { for await _ in proxy.events {} }
        }
        await wire.settle { wire.browser.live.tabs == 10 && wire.browser.live.events == 10 }
        #expect(wire.browser.live.tabs == 10 && wire.browser.live.events == 10, "a reading consumer does subscribe: \(wire.browser.live)")
        for reader in readers { reader.cancel() }
        await wire.settle { wire.alive == (0, 0, 0, 0) }
        let alive = wire.alive
        #expect(alive.channel == 0 && alive.host == 0 && alive.tabs == 0 && alive.events == 0, "left alive after cancel: \(alive)")
    }

    @Test("a consumer that stops before its subscription reaches the host does not leave one open there")
    func cancelOvertakesSubscribe() async {
        let wire = Wire(delaySubscribe: .milliseconds(150))
        let proxy = wire.proxy
        let readers = (0..<10).map { _ in Task { for await _ in proxy.tabs {} } } + (0..<10).map { _ in Task { for await _ in proxy.events {} } }
        try? await Task.sleep(for: .milliseconds(30))
        for reader in readers { reader.cancel() }
        // The delayed subscriptions land after the cancels did.
        try? await Task.sleep(for: .milliseconds(500))
        await wire.settle { wire.alive == (0, 0, 0, 0) }
        let alive = wire.alive
        #expect(alive.host == 0 && alive.tabs == 0 && alive.events == 0, "the host kept subscriptions nobody reads: \(alive)")
    }

    @Test("the host counts a reader that read then stopped (files.watch, which needs no global registry)")
    func hostCountsAReaderThatStopped() async {
        let wire = Wire()
        let files = WatchingFiles()
        wire.link.server.attach(
            SessionServices(composer: NullComposer(), shell: CountingShell(), intents: NullIntents(), storage: MemoryStore(),
                            pill: NullPill(), files: files, sessionId: "s"),
            widgetId: "fw", sessionId: "s")
        let proxy = ExtensionFileProxy(scope: ExtensionServiceScope(channel: wire.channel, sessionId: "s", widgetId: "fw"))
        let reader = Task { for await _ in proxy.watch("docs") {} }
        for _ in 0..<80 where files.live != 1 { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(files.live == 1)
        reader.cancel()
        for _ in 0..<80 where files.live != 0 || wire.link.server.openStreamCount != 0 { try? await Task.sleep(for: .milliseconds(25)) }
        #expect(files.live == 0 && wire.link.server.openStreamCount == 0, "left: \(files.live)")
        let report = wire.link.server.subscriptionReports().first { $0.kind == "files.watch" }
        #expect(report?.opened == 1 && report?.cancelledByConsumer == 1 && report?.cancelledBeforeOpen == 0, "\(String(describing: report))")
    }

    @Test("a stream.cancel that overtakes its subscription refuses the subscription (an extension that subscribes eagerly)")
    func hostRefusesCancelledBeforeOpen() async throws {
        let wire = Wire()
        let streamId = UUID()
        func send(_ name: ExtensionCallName, empty: Bool) async throws {
            let call = try ExtensionCall.make(service: name.service, method: name.method, sessionId: "s", widgetId: "w",
                                              payload: ExtensionSubscription(streamId: streamId, arguments: ExtensionEmpty()))
            _ = await wire.link.handleIncoming(try ExtensionJSON.encode(call))
        }
        try await send(.streamCancel, empty: true)      // arrives first
        try await send(.browserTabs, empty: true)       // then the subscription
        try? await Task.sleep(for: .milliseconds(50))
        #expect(wire.browser.opened.tabs == 0 && wire.link.server.openStreamCount == 0, "the late subscription was opened")
        let report = wire.link.server.subscriptionReports().first { $0.kind == "browser.tabs" }
        #expect(report?.cancelledBeforeOpen == 1, "counted: \(String(describing: report))")
    }

    @Test("a stream is subscribed when it is first read, not when it is created")
    func subscribesLazily() async {
        let wire = Wire()
        let tabs = wire.proxy.tabs
        try? await Task.sleep(for: .milliseconds(100))
        #expect(wire.browser.opened.tabs == 0, "creating the stream subscribed on the host")
        let reader = Task { for await _ in tabs {} }
        await wire.settle { wire.browser.live.tabs == 1 }
        #expect(wire.browser.live.tabs == 1)
        let before = LazyHostStream.counts(for: "browser.events")
        for _ in 0..<5 { _ = wire.proxy.events }
        let after = LazyHostStream.counts(for: "browser.events")
        #expect(after.created - before.created == 5 && after.neverRead - before.neverRead == 5, "dropped unread are counted by kind: \(before) \(after)")
        reader.cancel()
        await wire.settle { wire.alive == (0, 0, 0, 0) }
        #expect(wire.alive == (0, 0, 0, 0))
    }
}
