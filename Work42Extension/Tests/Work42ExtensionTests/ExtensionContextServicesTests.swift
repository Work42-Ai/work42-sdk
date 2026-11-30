// ExtensionContextServicesTests.swift — SDK 3.7.0 location, Bluetooth, accessibility and presence over the in-memory wire
// (WOR-903 WP-C): from the extension's proxies (`services.location`, …) to the native object Work42 answers with, a
// refusal read back as `PluginPermissionRefusal`, a 3.6.0 host read as 'host lacks', a consumer that stops reading closing
// the host's stream, and a revoked permission ending the focus stream.

import Foundation
import Testing
import Work42PluginKit
@testable import Work42Extension

// MARK: - Host-side fake

/// The four context services, scripted by the test.
nonisolated final class FakeContext: WidgetLocationService, WidgetBluetoothService, WidgetAccessibilityService,
                                     WidgetPresenceService, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var terminated = 0
    private var focus: AsyncThrowingStream<AXSnapshot, any Error>.Continuation?
    var fail: (any Error)?
    var lastLocation: LocationRequest?
    var lastScan: BluetoothScanRequest?
    var lastTree: AXTreeRequest?
    var lastThreshold: Int?

    static let fix = LocationFix(latitude: 40.4, longitude: -3.7, accuracyMeters: 5000, timestamp: Date(timeIntervalSince1970: 1_800_000_000),
                                 place: LocationPlace(locality: "Madrid", country: "Spain", isoCountryCode: "ES", timeZone: "Europe/Madrid"))
    static let strap = BluetoothPeripheral(id: "p-1", name: "HRM", rssi: -52, serviceUUIDs: ["180D"])
    static let mail = AXSnapshot(appBundleId: "com.apple.mail", appName: "Mail", windowTitle: "Inbox", focusedRole: "AXTextArea",
                                 selectedText: "Hello")
    static let state = PresenceState(idleSeconds: 120, isScreenLocked: false, isDisplayAsleep: false, isSessionActive: true)

    var invoked: [String] { lock.withLock { log } }
    var terminations: Int { lock.withLock { terminated } }
    var capabilities: WidgetCapabilities {
        WidgetCapabilities(permissions: UnsupportedWidgetCapability(), audio: UnsupportedWidgetCapability(),
                           speech: UnsupportedWidgetCapability(), calendar: UnsupportedWidgetCapability(),
                           diskRead: UnsupportedWidgetCapability(), automation: UnsupportedWidgetCapability(),
                           pluginTools: UnsupportedWidgetCapability(), native: self)
    }

    private func note(_ name: String) throws {
        lock.withLock { log.append(name) }
        if let fail { throw fail }
    }

    func emitFocus(_ snapshot: AXSnapshot) { lock.withLock { focus }?.yield(snapshot) }

    func current(_ request: LocationRequest) async throws -> LocationFix {
        try note("location.current"); lastLocation = request; return Self.fix
    }

    func state() async throws -> String { try note("bluetooth.state"); return "poweredOn" }

    func scan(_ request: BluetoothScanRequest) async throws -> [BluetoothPeripheral] {
        try note("bluetooth.scan"); lastScan = request; return [Self.strap]
    }

    func focused() async throws -> AXSnapshot { try note("accessibility.focused"); return Self.mail }

    func focusedWindowTree(_ request: AXTreeRequest) async throws -> AXNode {
        try note("accessibility.tree"); lastTree = request
        return AXNode(role: "AXWindow", title: "Inbox", children: [AXNode(role: "AXButton", title: "Send")])
    }

    func focusChanges() -> AsyncThrowingStream<AXSnapshot, any Error> {
        let fail = self.fail
        lock.withLock { log.append("accessibility.focusChanges") }
        return AsyncThrowingStream { continuation in
            if let fail { continuation.finish(throwing: fail); return }
            continuation.yield(AXSnapshot(appBundleId: "com.apple.mail", appName: "Mail"))
            lock.withLock { focus = continuation }
            continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.terminated += 1 } }
        }
    }

    func state() async throws -> PresenceState { try note("presence.state"); return Self.state }

    func changes(idleThresholdSeconds: Int) -> AsyncThrowingStream<PresenceEvent, any Error> {
        lock.withLock { log.append("presence.changes"); lastThreshold = idleThresholdSeconds }
        let at = Date(timeIntervalSince1970: 1_800_000_000)
        return AsyncThrowingStream { continuation in
            continuation.yield(PresenceEvent(kind: PresenceEvent.snapshot, state: Self.state, at: at))
            continuation.yield(PresenceEvent(kind: PresenceEvent.locked, at: at))
            continuation.finish()
        }
    }
}

@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<80 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return condition()
}

/// A channel whose other side is a 3.6.0 host: it has no name for any native call.
nonisolated private func oldHostChannel() -> ExtensionChannel {
    ExtensionChannel(transport: ClosureExtensionTransport { data, reply in
        let name = (try? ExtensionJSON.decode(ExtensionCall.self, from: data))?.name ?? "?"
        reply(try? ExtensionJSON.encode(ExtensionReply.failure(WidgetServiceError(
            message: "unknown call \(name)", suggestion: "update Work42 or rebuild the plugin so both use the same SDK version"))))
    })
}

// MARK: - Over the wire

// Part of `ExtensionCapabilityTests`, like the audio, disk, people, capture and output tests, so these run serialized with
// every other test that sets the global `WidgetCapabilityRegistry.provider`. As a suite of their own they ran in parallel
// with those: a test there that cleared or replaced the provider while one of these waited on the wire made `services.*`
// resolve to no provider and answer 'host lacks'.
extension ExtensionCapabilityTests {

    private func connectContext(_ fake: FakeContext, gate: (@MainActor (ExtensionCall, [ExtensionCallRequirement]) async throws -> Void)? = nil)
        throws -> (pair: Pair, services: SessionServices) {
        let pair = Pair(widgets: [])
        pair.link.server.capabilityProvider = { _ in fake.capabilities }
        pair.link.server.authorizeCall = gate ?? { _, _ in }
        let channel = try #require(pair.runtime.channel)
        WidgetCapabilityRegistry.provider = ExtensionCapabilityProvider(channel: channel)
        return (pair, ExtensionServices.session(channel: channel, sessionId: "s1", widgetId: "rec", worktreePath: nil))
    }

    private func contextCleanUp() { WidgetCapabilityRegistry.provider = nil }

    @Test("location.current carries the request and returns the host's fix with its place")
    func contextLocation() async throws {
        defer { contextCleanUp() }
        let fake = FakeContext()
        let (pair, services) = try connectContext(fake); withExtendedLifetime(pair) {}
        let fix = try await services.location.current(LocationRequest(precision: .neighbourhood, maxAgeSeconds: 60, includePlace: true))
        #expect(fix == FakeContext.fix)
        #expect(fake.lastLocation == LocationRequest(precision: .neighbourhood, maxAgeSeconds: 60, includePlace: true))
    }

    @Test("bluetooth.state and bluetooth.scan return what the host found, and the scan carries its filter")
    func contextBluetooth() async throws {
        defer { contextCleanUp() }
        let fake = FakeContext()
        let (pair, services) = try connectContext(fake); withExtendedLifetime(pair) {}
        #expect(try await services.bluetooth.state() == "poweredOn")
        #expect(try await services.bluetooth.scan(BluetoothScanRequest(serviceUUIDs: ["180D"], durationSeconds: 3)) == [FakeContext.strap])
        #expect(fake.lastScan == BluetoothScanRequest(serviceUUIDs: ["180D"], durationSeconds: 3))
    }

    @Test("accessibility.focused and the tree return the host's snapshot and nodes; the tree carries its bounds")
    func contextAccessibility() async throws {
        defer { contextCleanUp() }
        let fake = FakeContext()
        let (pair, services) = try connectContext(fake); withExtendedLifetime(pair) {}
        #expect(try await services.accessibility.focused() == FakeContext.mail)
        let tree = try await services.accessibility.focusedWindowTree(AXTreeRequest(maxDepth: 2, maxNodes: 10, includeValues: true))
        #expect(tree.children.map(\.title) == ["Send"])
        #expect(fake.lastTree == AXTreeRequest(maxDepth: 2, maxNodes: 10, includeValues: true))
    }

    @Test("focusChanges yields the current snapshot, then each change; a consumer that stops reading closes the host's stream")
    func contextFocusChanges() async throws {
        defer { contextCleanUp() }
        let fake = FakeContext()
        let (pair, services) = try connectContext(fake); withExtendedLifetime(pair) {}
        var seen: [AXSnapshot] = []
        for try await snapshot in services.accessibility.focusChanges() {
            seen.append(snapshot)
            if seen.count == 1 { fake.emitFocus(AXSnapshot(appBundleId: "com.apple.Safari", appName: "Safari")) }
            if seen.count == 2 { break }
        }
        #expect(seen.map(\.appName) == ["Mail", "Safari"])
        #expect(await eventually { fake.terminations == 1 }, "the host's stream was cancelled")
    }

    @Test("presence.state and presence.changes need no gate: the snapshot comes first, and the threshold reaches the host")
    func contextPresence() async throws {
        defer { contextCleanUp() }
        let fake = FakeContext()
        var asked = 0
        let (pair, services) = try connectContext(fake, gate: { _, _ in asked += 1 }); withExtendedLifetime(pair) {}
        #expect(try await services.presence.state() == FakeContext.state)
        var kinds: [String] = []
        for try await event in services.presence.changes(idleThresholdSeconds: 300) { kinds.append(event.kind) }
        #expect(kinds == [PresenceEvent.snapshot, PresenceEvent.locked])
        #expect(fake.lastThreshold == 300)
        #expect(asked == 0, "presence is open")
    }

    @Test("a refusal by the gate reaches the plugin as a PluginPermissionRefusal of the call's id, and nothing runs")
    func contextRefusalIsTyped() async throws {
        defer { contextCleanUp() }
        let fake = FakeContext()
        let (pair, services) = try connectContext(fake, gate: { _, needs in
            guard case .permission(let id)? = needs.first else { return }
            throw PluginPermissionError.deniedServiceError(permission: id, message: "Don't allow is set")
        }); withExtendedLifetime(pair) {}
        func refusal(_ body: () async throws -> Void) async -> PluginPermissionRefusal? {
            do { try await body(); return nil } catch { return PluginPermissionRefusal(error) }
        }
        #expect(await refusal { _ = try await services.location.current(LocationRequest()) }
                == PluginPermissionRefusal(id: .location, kind: .denied, message: "Don't allow is set"))
        #expect(await refusal { _ = try await services.bluetooth.scan(BluetoothScanRequest(serviceUUIDs: ["180D"])) }?.id == .bluetooth)
        #expect(await refusal { _ = try await services.accessibility.focused() }?.id == .accessibility)
        #expect(await refusal { for try await _ in services.accessibility.focusChanges() {} }?.id == .accessibility)
        #expect(fake.invoked.isEmpty)
    }

    @Test("a stream whose service fails before its first item fails the call itself, so the plugin gets the error at once")
    func contextStreamFailsBeforeFirstItem() async throws {
        defer { contextCleanUp() }
        let fake = FakeContext()
        fake.fail = WidgetServiceError(message: "the focused app did not answer in time")
        let (pair, services) = try connectContext(fake); withExtendedLifetime(pair) {}
        await #expect(throws: WidgetServiceError(message: "the focused app did not answer in time")) {
            for try await _ in services.accessibility.focusChanges() {}
        }
        #expect(pair.link.server.openStreamCount == 0)
    }

    @Test("a 3.6.0 host answers every context call with 'host lacks', named by the method")
    func contextOldHost() async throws {
        let native = ExtensionNativeProxy(scope: ExtensionServiceScope(channel: oldHostChannel(), sessionId: "s1", widgetId: "rec"))
        await #expect(throws: WidgetServiceError.hostLacks("location.current(_:)")) { _ = try await native.current(LocationRequest()) }
        await #expect(throws: WidgetServiceError.hostLacks("bluetooth.state()")) { _ = try await (native as any WidgetBluetoothService).state() }
        await #expect(throws: WidgetServiceError.hostLacks("bluetooth.scan(_:)")) {
            _ = try await native.scan(BluetoothScanRequest(serviceUUIDs: ["180D"]))
        }
        await #expect(throws: WidgetServiceError.hostLacks("accessibility.focused()")) { _ = try await native.focused() }
        await #expect(throws: WidgetServiceError.hostLacks("accessibility.focusedWindowTree(_:)")) {
            _ = try await native.focusedWindowTree(AXTreeRequest())
        }
        await #expect(throws: WidgetServiceError.hostLacks("accessibility.focusChanges()")) { for try await _ in native.focusChanges() {} }
        await #expect(throws: WidgetServiceError.hostLacks("presence.state()")) { _ = try await (native as any WidgetPresenceService).state() }
        await #expect(throws: WidgetServiceError.hostLacks("presence.changes(idleThresholdSeconds:)")) {
            for try await _ in native.changes(idleThresholdSeconds: 60) {}
        }
    }

    @Test("a focus stream whose accessibility permission is revoked ends with the refusal and stops the host's observer")
    func contextFocusChangesRevoked() async throws {
        let fake = FakeContext()
        let server = ExtensionHostServer(ledger: ExtensionRequestLedger())
        var events: [ExtensionStreamEvent] = []
        var revoked = false
        server.capabilityProvider = { _ in fake.capabilities }
        server.authorizeCall = { _, _ in }
        server.push = { events.append($0) }
        server.stillAllowed = { _, needs in
            guard revoked, case .permission(let id)? = needs.first else { return nil }
            return PluginPermissionError.deniedServiceError(permission: id, message: "Don't allow was chosen in Settings")
        }
        let stream = UUID()
        let call = try ExtensionCall.make(service: "accessibility", method: "focusChanges", sessionId: "s1", widgetId: "rec",
                                          payload: ExtensionSubscription(streamId: stream, arguments: ExtensionEmpty()))
        #expect(await server.handle(call).error == nil)
        #expect(await eventually { events.contains { $0.item != nil } })
        revoked = true
        fake.emitFocus(AXSnapshot(appName: "Safari"))
        #expect(await eventually { events.contains { $0.error != nil } })
        let end = try #require(events.last { $0.error != nil })
        #expect(end.streamId == stream)
        #expect(end.error.flatMap(PluginPermissionRefusal.init) == PluginPermissionRefusal(
            id: .accessibility, kind: .denied, message: "Don't allow was chosen in Settings"))
        #expect(events.filter { $0.item != nil }.count == 1, "the snapshot after the revoke was not sent")
        #expect(await eventually { fake.terminations == 1 }, "the host's observer was torn down")
        #expect(server.openStreamCount == 0)
    }
}

// MARK: - Types

@Suite("SDK 3.7.0 context types (WP-C)")
struct ContextTypeTests {

    @Test("a request missing optional fields decodes to the documented defaults")
    func lenientRequests() throws {
        let empty = Data("{}".utf8)
        #expect(try ExtensionJSON.decode(LocationRequest.self, from: empty) == LocationRequest())
        #expect(try ExtensionJSON.decode(LocationRequest.self, from: empty).precision == .city)
        #expect(try ExtensionJSON.decode(BluetoothScanRequest.self, from: empty)
                == BluetoothScanRequest(serviceUUIDs: [], durationSeconds: BluetoothLimits.defaultScanSeconds))
        #expect(try ExtensionJSON.decode(AXTreeRequest.self, from: empty) == AXTreeRequest())
        #expect(try ExtensionJSON.decode(ExtensionPayload.PresenceWatch.self, from: empty).idleThresholdSeconds == nil)
    }

    @Test("every value round-trips through the wire")
    func roundTrips() throws {
        func trip<T: Codable & Equatable>(_ value: T) throws -> Bool { try ExtensionJSON.decode(T.self, from: ExtensionJSON.encode(value)) == value }
        #expect(try trip(LocationRequest(precision: .neighbourhood, maxAgeSeconds: 30, timeoutSeconds: 5, includePlace: true)))
        #expect(try trip(FakeContext.fix))
        #expect(try trip(BluetoothScanRequest(serviceUUIDs: ["180D", "0000FEAA-0000-1000-8000-00805F9B34FB"], durationSeconds: 10)))
        #expect(try trip(FakeContext.strap))
        #expect(try trip(AXSnapshot(appBundleId: "com.1password.1password", redacted: true)))
        #expect(try trip(AXNode(role: "AXWindow", frame: NativeRect(x: 1, y: 2, width: 3, height: 4), children: [AXNode(role: "AXButton")])))
        #expect(try trip(PresenceEvent(kind: PresenceEvent.becameIdle, thresholdSeconds: 300, at: Date(timeIntervalSince1970: 1))))
    }
}
