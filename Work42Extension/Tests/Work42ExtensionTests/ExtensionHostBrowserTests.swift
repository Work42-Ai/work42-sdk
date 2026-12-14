// ExtensionHostBrowserTests.swift — Work42 draws an extension widget's browser (SDK 3.8.0, WOR-933).
//
// The static declaration in the description, per-session activation and release, the session-aware start URL, the
// `scene.browserSpot` wire and its replay, `services.browser` per session, and the scene pairing when two scenes activate at once.

import Foundation
import SwiftUI
import Testing
import Work42PluginKit
@testable import Work42Extension

// MARK: - Test widgets

/// A 3.8.0 widget: browser-backed by its type, its page picked from the session it was activated for.
@MainActor
final class SessionPageWidget: Work42HostBrowserWidget {
    static var hostBrowser: HostBrowserDeclaration { HostBrowserDeclaration() }

    let id = "pages"
    let title = "Pages"
    let icon = "doc"
    let linkIntents: [WidgetLinkIntentSpec] = []
    var services: SessionServices?
    var activations = 0
    var deactivations = 0

    func activate(services: SessionServices) { self.services = services; activations += 1 }
    func deactivate() { deactivations += 1 }

    /// Nil until activated: a session-less instance has no page, as a widget reading session storage.
    var browserSurface: BrowserSurfaceDeclaration? {
        guard let session = services?.sessionId else { return nil }
        return BrowserSurfaceDeclaration(
            spec: BrowserSurfaceSpec(url: URL(string: "https://example.com/\(session)")!, dataStoreKey: "browser", title: "Page"),
            cacheKey: "main")
    }

    func makeView(services: SessionServices) -> AnyView {
        AnyView(VStack(spacing: 0) {
            Text("notice")
            if let surface = browserSurface { BrowserSurface(spec: surface.spec, cacheKey: surface.cacheKey, services: services) }
        })
    }
}

/// A 3.7.x-style widget: browser-backed through a session-less surface, no static declaration.
@MainActor
final class LegacyBrowserWidget: Work42BrowserBacked {
    let id = "legacy"
    let title = "Legacy"
    let icon = "globe"
    let linkIntents: [WidgetLinkIntentSpec] = []
    var browserSurface: BrowserSurfaceDeclaration? {
        BrowserSurfaceDeclaration(spec: BrowserSurfaceSpec(url: URL(string: "https://example.com/legacy")!, dataStoreKey: "legacy"),
                                  cacheKey: "legacy")
    }
    func makeView(services: SessionServices) -> AnyView { AnyView(BrowserSurface(browserSurface!)) }
}

@MainActor
private func hostBrowserRuntime(_ host: FakeHost) -> Work42ExtensionRuntime {
    let runtime = Work42ExtensionRuntime(widgets: [ExtensionWidgetFactory("pages") { SessionPageWidget() },
                                                   ExtensionWidgetFactory("legacy") { LegacyBrowserWidget() },
                                                   ExtensionWidgetFactory("counter") { CountingWidget() }],
                                         sessionHooks: nil)
    runtime.connect(host.channel)
    return runtime
}

@MainActor
private func hostCall(_ method: String, sessionId: String?, widgetId: String?,
                      _ payload: some Encodable = ExtensionEmpty()) throws -> ExtensionCall {
    try ExtensionCall.make(service: "extension", method: method, sessionId: sessionId, widgetId: widgetId, payload: payload)
}

@MainActor
private func pages(_ runtime: Work42ExtensionRuntime, _ sessionId: String) throws -> SessionPageWidget {
    try #require(runtime.instance(widgetId: "pages", sessionId: sessionId, worktreePath: nil).widget as? SessionPageWidget)
}

/// Waits (at most 2 s) until `condition` holds.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

// MARK: - The static declaration

@Suite("Host-drawn browser: the static declaration (3.8.0)")
@MainActor
struct HostBrowserDeclarationTests {

    @Test("a Work42HostBrowserWidget's description carries hostBrowser from its type, even with no surface yet")
    func describesHostBrowser() {
        let description = ExtensionWidgetDescription(describing: SessionPageWidget())
        #expect(description.hostBrowser == HostBrowserDeclaration(spotIDs: ["main"], dataStoreKey: "browser"))
        // The session-less instance has no surface: the 3.7.x flag stays false, the declaration still says browser-backed.
        #expect(description.isBrowserBacked == false)
    }

    @Test("a 3.7.x widget keeps isBrowserBacked and has no hostBrowser")
    func legacyKeepsIsBrowserBacked() {
        let legacy = ExtensionWidgetDescription(describing: LegacyBrowserWidget())
        #expect(legacy.isBrowserBacked)
        #expect(legacy.hostBrowser == nil)
        let plain = ExtensionWidgetDescription(describing: CountingWidget())
        #expect(!plain.isBrowserBacked)
        #expect(plain.hostBrowser == nil)
    }

    @Test("the handshake sends hostBrowser on the wire; a widget without it sends no key")
    func handshakeEncoding() async throws {
        let host = FakeHost()
        let runtime = hostBrowserRuntime(host)
        let reply = await runtime.handle(try hostCall("handshake", sessionId: nil, widgetId: nil))
        let payload = try #require(reply.payload)
        let handshake = try ExtensionJSON.decode(ExtensionPayload.Handshake.self, from: payload)
        #expect(handshake.sdkVersion == Work42SDKCompatibility.version)
        #expect(handshake.widgets.first { $0.id == "pages" }?.hostBrowser?.spotIDs == ["main"])
        let object = try #require(try JSONSerialization.jsonObject(with: payload) as? [String: Any])
        let widgets = try #require(object["widgets"] as? [[String: Any]])
        let pages = try #require(widgets.first { $0["id"] as? String == "pages" })
        #expect((pages["hostBrowser"] as? [String: Any])?["dataStoreKey"] as? String == "browser")
        #expect(widgets.first { $0["id"] as? String == "legacy" }?["hostBrowser"] == nil)
    }

    @Test("a 3.7.1 description (no hostBrowser key) still decodes")
    func olderDescriptionDecodes() throws {
        // A 3.8.0 description with the key removed is what a 3.7.1 extension sends.
        let current = try ExtensionJSON.encode(ExtensionWidgetDescription(describing: SessionPageWidget()))
        var object = try #require(try JSONSerialization.jsonObject(with: current) as? [String: Any])
        #expect(object.removeValue(forKey: "hostBrowser") != nil)
        let old = try JSONSerialization.data(withJSONObject: object)
        let decoded = try ExtensionJSON.decode(ExtensionWidgetDescription.self, from: old)
        #expect(decoded.hostBrowser == nil && decoded.id == "pages")
    }
}

// MARK: - Activation per session

@Suite("Host-drawn browser: extension.activate and release per session (3.8.0)", .serialized)
@MainActor
struct HostBrowserActivationTests {

    @Test("extension.activate makes and activates one instance per session, with that session's services; again is a no-op")
    func activatePerSession() async throws {
        let host = FakeHost()
        let runtime = hostBrowserRuntime(host)
        for session in ["s-a", "s-b", "s-a"] {
            let reply = await runtime.handle(try hostCall("activate", sessionId: session, widgetId: "pages",
                                                          ExtensionPayload.SessionContext(worktreePath: "/tmp/\(session)")))
            #expect(reply.error == nil, "\(reply.error?.message ?? "")")
            let payload = try #require(reply.payload)
            #expect(try ExtensionJSON.decode(ExtensionEmpty.self, from: payload) == ExtensionEmpty())
        }
        #expect(runtime.activeInstanceCount == 2)
        let a = try pages(runtime, "s-a"), b = try pages(runtime, "s-b")
        #expect(a !== b)
        #expect(a.activations == 1 && b.activations == 1)
        #expect(a.services?.sessionId == "s-a" && a.services?.worktreePath == "/tmp/s-a")
        #expect(b.services?.sessionId == "s-b")
    }

    @Test("extension.activate with refresh runs an active instance's activation again, on the same instance (WOR-1111)")
    func activateRefresh() async throws {
        let host = FakeHost()
        let runtime = hostBrowserRuntime(host)
        let plain = ExtensionPayload.SessionContext(worktreePath: "/tmp/a")
        var refresh = plain
        refresh.refresh = true
        for context in [plain, refresh, plain, refresh] {
            let reply = await runtime.handle(try hostCall("activate", sessionId: "s-a", widgetId: "pages", context))
            #expect(reply.error == nil, "\(reply.error?.message ?? "")")
        }
        let instance = try pages(runtime, "s-a")
        #expect(runtime.activeInstanceCount == 1)
        // The first call activates; each refresh activates again; a plain repeat is left alone.
        #expect(instance.activations == 3)
    }

    @Test("extension.activate needs a widget and a session, and a widget the extension has")
    func activateRefusals() async throws {
        let host = FakeHost(); defer { withExtendedLifetime(host) {} }
        let runtime = hostBrowserRuntime(host)
        let noSession = await runtime.handle(try hostCall("activate", sessionId: nil, widgetId: "pages",
                                                          ExtensionPayload.SessionContext(worktreePath: nil)))
        #expect(noSession.error?.message.contains("sessionId") == true)
        let unknown = await runtime.handle(try hostCall("activate", sessionId: "s", widgetId: "nope",
                                                        ExtensionPayload.SessionContext(worktreePath: nil)))
        #expect(unknown.error?.message.contains("no widget 'nope'") == true)
        #expect(runtime.activeInstanceCount == 0)
    }

    @Test("extension.releaseSession deactivates that session's instance only")
    func releaseOneSession() async throws {
        let host = FakeHost(); defer { withExtendedLifetime(host) {} }
        let runtime = hostBrowserRuntime(host)
        for session in ["s-a", "s-b"] {
            _ = await runtime.handle(try hostCall("activate", sessionId: session, widgetId: "pages",
                                                  ExtensionPayload.SessionContext(worktreePath: nil)))
        }
        let a = try pages(runtime, "s-a"), b = try pages(runtime, "s-b")
        #expect(await runtime.handle(try hostCall("releaseSession", sessionId: "s-a", widgetId: nil)).error == nil)
        #expect(a.deactivations == 1 && b.deactivations == 0)
        #expect(!runtime.isActive(widgetId: "pages", sessionId: "s-a"))
        #expect(runtime.isActive(widgetId: "pages", sessionId: "s-b"))
        // Shown again later: a fresh instance, activated once.
        _ = await runtime.handle(try hostCall("activate", sessionId: "s-a", widgetId: "pages",
                                              ExtensionPayload.SessionContext(worktreePath: nil)))
        let again = try pages(runtime, "s-a")
        #expect(again !== a && again.activations == 1)
    }

    @Test("resolveStartURL with a session answers from that session's instance; without one, as in 3.7.x")
    func resolveStartURLPerSession() async throws {
        let host = FakeHost(); defer { withExtendedLifetime(host) {} }
        let runtime = hostBrowserRuntime(host)
        func start(_ sessionId: String?, _ widgetId: String) async throws -> ExtensionPayload.BrowserStart? {
            let reply = await runtime.handle(try hostCall("resolveStartURL", sessionId: sessionId, widgetId: widgetId))
            #expect(reply.error == nil, "\(reply.error?.message ?? "")")
            let payload = try #require(reply.payload)
            return try ExtensionJSON.decode(ExtensionPayload.OptionalBrowserStart.self, from: payload).start
        }
        // Session-less: a fresh instance, never activated, so a widget that reads its session has no page.
        #expect(try await start(nil, "pages") == nil)
        #expect(runtime.activeInstanceCount == 0)
        // Per session: each session's page (activating the host-browser widget when activate has not come first).
        #expect(try await start("s-a", "pages")?.url.absoluteString == "https://example.com/s-a")
        _ = await runtime.handle(try hostCall("activate", sessionId: "s-b", widgetId: "pages",
                                              ExtensionPayload.SessionContext(worktreePath: nil)))
        let b = try await start("s-b", "pages")
        #expect(b?.url.absoluteString == "https://example.com/s-b")
        #expect(b?.cacheKey == "main" && b?.dataStoreKey == "browser")
        #expect(try pages(runtime, "s-b").activations == 1)
        // A 3.7.x widget is answered from a fresh instance, with or without a session, and is not activated for it.
        #expect(try await start(nil, "legacy")?.url.absoluteString == "https://example.com/legacy")
        #expect(try await start("s-a", "legacy")?.url.absoluteString == "https://example.com/legacy")
        #expect(!runtime.isActive(widgetId: "legacy", sessionId: "s-a"))
    }

    @Test("services.browser is scoped to the widget and the session its services belong to")
    func browserServicePerSession() async throws {
        let host = FakeHost()
        let runtime = hostBrowserRuntime(host)
        for session in ["s-a", "s-b"] {
            _ = await runtime.handle(try hostCall("activate", sessionId: session, widgetId: "pages",
                                                  ExtensionPayload.SessionContext(worktreePath: nil)))
        }
        let tab = UUID(uuidString: "00000000-0000-0000-0000-000000000042")!
        for session in ["s-a", "s-b"] {
            let services = try #require(try pages(runtime, session).services)
            try await services.browser.selectTab(tab)
        }
        let selects = host.calls.filter { $0.name == "browser.selectTab" }
        #expect(selects.map(\.sessionId) == ["s-a", "s-b"])
        #expect(selects.allSatisfy { $0.widgetId == "pages" })
    }
}

// MARK: - scene.browserSpot

@Suite("Host-drawn browser: scene.browserSpot and replay (3.8.0)", .serialized)
@MainActor
struct HostBrowserSpotTests {

    private let start = ExtensionPayload.BrowserStart(url: URL(string: "https://example.com/s-a")!, selector: "",
                                                      dataStoreKey: "browser", title: "Page", icon: "globe", cacheKey: "main")

    @Test("a BrowserSpot round-trips; a nil frame and a nil spec are absent keys")
    func spotEncoding() throws {
        let spot = ExtensionPayload.BrowserSpot(spotId: "main", surface: nil,
                                                frame: ExtensionPayload.SpotRect(x: 0, y: 44, width: 400, height: 300), spec: start)
        let data = try ExtensionJSON.encode(spot)
        #expect(try ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: data) == spot)
        let object = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect((object["frame"] as? [String: Any])?["y"] as? Double == 44)
        #expect((object["spec"] as? [String: Any])?["cacheKey"] as? String == "main")
        let hidden = try ExtensionJSON.encode(ExtensionPayload.BrowserSpot(spotId: "main", surface: "pill", frame: nil, spec: nil))
        let hiddenObject = try #require(try JSONSerialization.jsonObject(with: hidden) as? [String: Any])
        #expect(hiddenObject["frame"] == nil && hiddenObject["spec"] == nil && hiddenObject["surface"] as? String == "pill")
        #expect(ExtensionPayload.SpotRect(CGRect(x: 1, y: 2, width: 3, height: 4)).cgRect == CGRect(x: 1, y: 2, width: 3, height: 4))
    }

    @Test("the host answers scene.browserSpot with {} and hands the spot over with its widget and session; it needs no permission")
    func hostReceivesSpot() async throws {
        let server = ExtensionHostServer(ledger: ExtensionRequestLedger())
        var received: [(ExtensionPayload.BrowserSpot, String, String)] = []
        server.browserSpots = { spot, widgetId, sessionId in received.append((spot, widgetId, sessionId)) }
        let spot = ExtensionPayload.BrowserSpot(spotId: "main", surface: nil,
                                                frame: ExtensionPayload.SpotRect(x: 0, y: 0, width: 10, height: 10), spec: start)
        #expect(try ExtensionCallName.sceneBrowserSpot.rule(payload: ExtensionJSON.encode(spot)) == .open)
        let call = try ExtensionCall.make(service: "scene", method: "browserSpot", sessionId: "s-a", widgetId: "pages", payload: spot)
        #expect(call.requestId == nil)
        let reply = await server.handle(call)
        #expect(reply.error == nil, "\(reply.error?.message ?? "")")
        #expect(received.count == 1)
        #expect(received.first?.0 == spot && received.first?.1 == "pages" && received.first?.2 == "s-a")
        let anonymous = try ExtensionCall.make(service: "scene", method: "browserSpot", sessionId: nil, widgetId: nil, payload: spot)
        #expect(await server.handle(anonymous).error != nil)
    }

    @Test("a scene sends each changed spot once, in order, and replays the last of each when attached again")
    func spotsReplayOnReattach() async throws {
        let host = FakeHost()
        let spots = ExtensionSceneSpots()
        spots.channel = host.channel
        let spec = HostBrowserSpotSpec(url: start.url, selector: "", dataStoreKey: "browser", title: "Page", icon: "globe")

        spots.report(spotId: "main", spec: spec, frame: CGRect(x: 0, y: 0, width: 10, height: 10))   // before attach: dropped
        spots.attached(widgetId: "pages", sessionId: "s-a", surface: nil)
        spots.report(spotId: "main", spec: spec, frame: CGRect(x: 0, y: 40, width: 400, height: 300))
        spots.report(spotId: "main", spec: spec, frame: CGRect(x: 0, y: 40, width: 400, height: 300))  // unchanged: not resent
        spots.report(spotId: "main", spec: spec, frame: CGRect(x: 0, y: 40, width: 500, height: 300))
        await spots.flush()
        var sent = host.calls.filter { $0.name == "scene.browserSpot" }
        #expect(sent.count == 2)
        #expect(sent.allSatisfy { $0.sessionId == "s-a" && $0.widgetId == "pages" })
        let widths = try sent.map { try ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: $0.payload).frame?.width }
        #expect(widths == [400, 500])
        #expect(try ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: sent[0].payload).spec?.cacheKey == "main")

        // The same scene attached again (the host re-sent scene.attach): the last report is replayed.
        spots.attached(widgetId: "pages", sessionId: "s-a", surface: nil)
        await spots.flush()
        sent = host.calls.filter { $0.name == "scene.browserSpot" }
        #expect(sent.count == 3)
        #expect(try ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: sent[2].payload).frame?.width == 500)

        // Attached for another session: nothing of the old one is replayed.
        spots.attached(widgetId: "pages", sessionId: "s-b", surface: nil)
        await spots.flush()
        #expect(host.calls.filter { $0.name == "scene.browserSpot" }.count == 3)
        #expect(spots.spots.isEmpty)
    }

    @Test("a spot that leaves the view reports a nil frame, and that is what a re-attach replays")
    func leavingSpotReplaysNil() async throws {
        let host = FakeHost()
        let spots = ExtensionSceneSpots()
        spots.channel = host.channel
        spots.attached(widgetId: "pages", sessionId: "s-a", surface: nil)
        spots.report(spotId: "main", spec: nil, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        spots.report(spotId: "main", spec: nil, frame: nil)
        spots.attached(widgetId: "pages", sessionId: "s-a", surface: nil)
        await spots.flush()
        let frames = try host.calls.filter { $0.name == "scene.browserSpot" }
            .map { try ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: $0.payload).frame }
        #expect(frames.count == 3 && frames[1] == nil && frames[2] == nil)
    }

    @Test("scene.attach with hostBrowser puts the reporter in the scene; releaseSession drops its spots")
    func sceneAttachAndRelease() async throws {
        let host = FakeHost()
        let runtime = hostBrowserRuntime(host)
        let model = Work42SceneModel()
        model.spots.channel = host.channel
        model.viewArrived()
        let attach = try ExtensionCall.make(service: "scene", method: "attach", sessionId: "s-a", widgetId: "pages",
                                            payload: ExtensionPayload.SessionContext(worktreePath: "/tmp/s-a", surface: nil,
                                                                                     hostBrowser: true))
        #expect(await model.attach(attach, runtime: runtime).error == nil)
        #expect(model.content != nil && model.failure == nil)
        #expect(model.spots.identity == ExtensionSceneSpots.Identity(widgetId: "pages", sessionId: "s-a", surface: nil))
        model.spots.report(spotId: "main", spec: nil, frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        #expect(!model.spots.spots.isEmpty)

        _ = await runtime.handle(try hostCall("releaseSession", sessionId: "s-a", widgetId: nil))
        #expect(model.spots.identity == nil && model.spots.spots.isEmpty)
        model.spots.report(spotId: "main", spec: nil, frame: CGRect(x: 0, y: 0, width: 2, height: 2))
        await model.spots.flush()
        #expect(host.calls.filter { $0.name == "scene.browserSpot" }.count == 1)

        // Attached by a host that does not draw browsers (no hostBrowser): no spots.
        let plain = try ExtensionCall.make(service: "scene", method: "attach", sessionId: "s-b", widgetId: "pages",
                                           payload: ExtensionPayload.SessionContext(worktreePath: nil))
        #expect(await model.attach(plain, runtime: runtime).error == nil)
        #expect(model.spots.identity == nil)
    }
}

// MARK: - Scene pairing

/// A stand-in for a scene model in the pairing tests.
@MainActor
private final class Slot {
    let index: Int
    init(_ index: Int) { self.index = index }
}

@Suite("Scene pairing: views and connections, one scene at a time (3.8.0)", .serialized)
@MainActor
struct ScenePairingTests {

    private func pairing(overlaps: @escaping (String) -> Void) -> ExtensionScenePairing<Slot> {
        var next = 0
        let pairing = ExtensionScenePairing<Slot> { next += 1; return Slot(next) }
        pairing.onOverlap = overlaps
        return pairing
    }

    @Test("scenes activated one at a time pair their own view and connection, whichever arrives first")
    func serializedScenesPair() {
        var overlaps: [String] = []
        let pairing = pairing { overlaps.append($0) }
        // A: connection first. B: view first.
        let connectionA = pairing.forConnection(), viewA = pairing.forView()
        let viewB = pairing.forView(), connectionB = pairing.forConnection()
        #expect(connectionA === viewA && viewB === connectionB && viewA !== viewB)
        #expect(overlaps.isEmpty)
        #expect(pairing.waitingForView.isEmpty && pairing.waitingForConnection.isEmpty)
    }

    @Test("two scenes activated at once: the overlap is reported, never silently crossed")
    func concurrentScenesAreReported() {
        var overlaps: [String] = []
        let pairing = pairing { overlaps.append($0) }
        // Both views appear before either connection: arrival order cannot tell which connection is whose.
        let viewA = pairing.forView(), viewB = pairing.forView()
        #expect(overlaps.count == 1)
        #expect(overlaps.first?.contains("one scene per extension process at a time") == true)
        let connection1 = pairing.forConnection(), connection2 = pairing.forConnection()
        // Arrival order is all there is: first with first.
        #expect(connection1 === viewA && connection2 === viewB)
        #expect(pairing.waitingForView.isEmpty && pairing.waitingForConnection.isEmpty)
    }

    @Test("two scenes attached concurrently: each scene.attach replies only after its own view took the model")
    func attachWaitsForItsView() async throws {
        let host = FakeHost()
        let runtime = hostBrowserRuntime(host)
        let a = Work42SceneModel(), b = Work42SceneModel()
        func attach(_ model: Work42SceneModel, _ session: String) throws -> ExtensionCall {
            try ExtensionCall.make(service: "scene", method: "attach", sessionId: session, widgetId: "pages",
                                   payload: ExtensionPayload.SessionContext(worktreePath: nil, surface: nil, hostBrowser: true))
        }
        var replied: [String] = []
        let callA = try attach(a, "s-a"), callB = try attach(b, "s-b")
        let taskA = Task { @MainActor in _ = await a.attach(callA, runtime: runtime); replied.append("a") }
        let taskB = Task { @MainActor in _ = await b.attach(callB, runtime: runtime); replied.append("b") }
        try await Task.sleep(for: .milliseconds(100))
        #expect(replied.isEmpty, "a scene.attach replied before its view arrived")
        b.viewArrived()
        #expect(await eventually { replied == ["b"] })
        a.viewArrived()
        #expect(await eventually { replied == ["b", "a"] })
        _ = await (taskA.value, taskB.value)
        // Each scene drives its own session's view.
        #expect(a.spots.identity?.sessionId == "s-a" && b.spots.identity?.sessionId == "s-b")
        #expect(runtime.activeInstanceCount == 2)
    }

    @Test("a scene whose view never comes still replies, after viewWait")
    func attachRepliesWithoutView() async throws {
        let saved = Work42SceneModel.viewWait
        Work42SceneModel.viewWait = .milliseconds(50)
        defer { Work42SceneModel.viewWait = saved }
        let host = FakeHost(); defer { withExtendedLifetime(host) {} }
        let runtime = hostBrowserRuntime(host)
        let model = Work42SceneModel()
        let call = try ExtensionCall.make(service: "scene", method: "attach", sessionId: "s-a", widgetId: "pages",
                                          payload: ExtensionPayload.SessionContext(worktreePath: nil))
        let reply = await model.attach(call, runtime: runtime)
        #expect(reply.error == nil)
        #expect(!model.hasView)
    }
}
