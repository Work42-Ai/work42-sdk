// ExtensionAudioDevicesTests.swift — SDK 3.6.0's input device list and microphone activity over the in-memory wire, from the
// extension's proxies (`services.audio.inputDevices()`, `services.microphoneActivity`) to the services Work42 answers with.

import Foundation
import Testing
import Work42Extension
import Work42PluginKit
@testable import Work42Extension

// MARK: - Host-side fake

/// An audio service with the 3.6.0 methods, scripted by the test.
nonisolated final class FakeDevices: WidgetAudioService, WidgetMicrophoneActivityService, @unchecked Sendable {
    private let lock = NSLock()
    private var terminated = 0
    private var watchedIds: [String]??
    private var opened = 0
    var refuse: PluginPermissionError?
    var lists: [[AudioInputDevice]] = [[FakeDevices.builtIn]]
    var events: [MicrophoneActivityEvent] = []
    /// Keeps the streams open after their scripted items, until the consumer stops reading.
    var holdOpen = false

    static let builtIn = AudioInputDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", isDefault: true, transport: "builtIn")
    static let usb = AudioInputDevice(uid: "AppleUSBAudioEngine:Acme:Mic:1", name: "Acme Mic", isDefault: false, transport: "usb")

    var terminations: Int { lock.withLock { terminated } }
    var streamsOpened: Int { lock.withLock { opened } }
    var watched: [String]?? { lock.withLock { watchedIds } }

    var capabilities: WidgetCapabilities { WidgetCapabilities(audio: self) }

    func inputDevices() async throws -> [AudioInputDevice] {
        if let refuse { throw refuse }
        return lists.last ?? []
    }

    func inputDeviceChanges() -> AsyncThrowingStream<[AudioInputDevice], any Error> {
        script(lists)
    }

    func microphoneActivity(bundleIds: [String]?) -> AsyncThrowingStream<MicrophoneActivityEvent, any Error> {
        lock.withLock { watchedIds = .some(bundleIds) }
        return script(events)
    }

    private func script<Item: Sendable>(_ items: [Item]) -> AsyncThrowingStream<Item, any Error> {
        let refuse = self.refuse, hold = holdOpen
        lock.withLock { opened += 1 }
        return AsyncThrowingStream { continuation in
            if let refuse { continuation.finish(throwing: refuse); return }
            for item in items { continuation.yield(item) }
            if !hold { continuation.finish() }
            continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.terminated += 1 } }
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

private let chrome = MicrophoneClient(bundleId: "com.google.Chrome", name: "Google Chrome", pid: 4242)
private let zoom = MicrophoneClient(bundleId: "us.zoom.xos", name: "zoom.us", pid: 99)

// MARK: - Tests

// Part of `ExtensionCapabilityTests`, so these run serialized with the other tests that set the global capability registry.
extension ExtensionCapabilityTests {

    private func connectDevices(_ fake: FakeDevices?) throws -> (pair: Pair, services: SessionServices) {
        let pair = Pair(widgets: [])
        if let fake { pair.link.server.capabilityProvider = { _ in fake.capabilities } }
        let channel = try #require(pair.runtime.channel)
        WidgetCapabilityRegistry.provider = ExtensionCapabilityProvider(channel: channel)
        return (pair, ExtensionServices.session(channel: channel, sessionId: "s1", widgetId: "rec", worktreePath: nil))
    }

    private func deviceCleanUp() { WidgetCapabilityRegistry.provider = nil }

    @Test("inputDevices returns the host's list with every field")
    func inputDevices() async throws {
        defer { deviceCleanUp() }
        let fake = FakeDevices()
        fake.lists = [[FakeDevices.builtIn, FakeDevices.usb]]
        let (pair, services) = try connectDevices(fake); withExtendedLifetime(pair) {}

        let devices = try await services.audio.inputDevices()
        #expect(devices == [FakeDevices.builtIn, FakeDevices.usb])
        #expect(devices[0].isDefault && devices[0].transport == "builtIn" && devices[0].isConnected)
    }

    @Test("inputDeviceChanges yields the current list first, then each change, and ends with the host's stream")
    func deviceChanges() async throws {
        defer { deviceCleanUp() }
        let fake = FakeDevices()
        fake.lists = [[FakeDevices.builtIn], [FakeDevices.builtIn, FakeDevices.usb], []]
        let (pair, services) = try connectDevices(fake); withExtendedLifetime(pair) {}

        var seen: [[AudioInputDevice]] = []
        for try await list in services.audio.inputDeviceChanges() { seen.append(list) }
        #expect(seen == fake.lists)
    }

    @Test("a plugin that did not declare microphone is refused with notDeclared, for the list, the changes and the activity")
    func deviceCallsNotDeclared() async throws {
        defer { deviceCleanUp() }
        let fake = FakeDevices()
        fake.refuse = .notDeclared(.microphone)
        let (pair, services) = try connectDevices(fake); withExtendedLifetime(pair) {}

        await #expect(throws: PluginPermissionError.notDeclared(.microphone)) { _ = try await services.audio.inputDevices() }
        await #expect(throws: PluginPermissionError.notDeclared(.microphone)) {
            for try await _ in services.audio.inputDeviceChanges() {}
        }
        await #expect(throws: PluginPermissionError.notDeclared(.microphone)) {
            for try await _ in services.microphoneActivity.microphoneActivity(bundleIds: nil) {}
        }
    }

    @Test("microphoneActivity delivers the snapshot, then started and stopped, and tells the host which bundle ids to watch")
    func microphoneActivityEvents() async throws {
        defer { deviceCleanUp() }
        let fake = FakeDevices()
        fake.events = [.snapshot([zoom]), .started(chrome), .stopped(zoom), .stopped(chrome)]
        let (pair, services) = try connectDevices(fake); withExtendedLifetime(pair) {}

        var seen: [MicrophoneActivityEvent] = []
        for try await event in services.microphoneActivity.microphoneActivity(bundleIds: ["us.zoom.xos", "com.google.Chrome"]) {
            seen.append(event)
        }
        #expect(seen == fake.events)
        #expect(fake.watched == .some(["us.zoom.xos", "com.google.Chrome"]))

        for try await _ in services.microphoneActivity.microphoneActivity(bundleIds: nil) {}
        #expect(fake.watched == .some(nil), "no filter means every app")
    }

    @Test("a consumer that stops reading closes the host's stream, for devices and for activity")
    func deviceStreamCancellation() async throws {
        defer { deviceCleanUp() }
        let fake = FakeDevices()
        fake.holdOpen = true
        fake.events = [.snapshot([])]
        let (pair, services) = try connectDevices(fake); withExtendedLifetime(pair) {}

        for try await _ in services.audio.inputDeviceChanges() { break }
        for try await _ in services.microphoneActivity.microphoneActivity(bundleIds: nil) { break }
        #expect(await eventually { fake.terminations == 2 }, "both host streams were cancelled")
        #expect(fake.streamsOpened == 2)
    }

    @Test("a task that is cancelled while it waits for the next event ends the host's stream")
    func taskCancellation() async throws {
        defer { deviceCleanUp() }
        let fake = FakeDevices()
        fake.holdOpen = true
        let (pair, services) = try connectDevices(fake); withExtendedLifetime(pair) {}
        let activity = services.microphoneActivity

        let task = Task { for try await _ in activity.microphoneActivity(bundleIds: nil) {} }
        #expect(await eventually { fake.streamsOpened == 1 })
        task.cancel()
        _ = try? await task.value
        #expect(await eventually { fake.terminations == 1 })
    }

    @Test("a widget going away cancels its device and activity streams on the host")
    func detachCancelsStreams() async throws {
        defer { deviceCleanUp() }
        let fake = FakeDevices()
        fake.holdOpen = true
        fake.events = [.snapshot([])]
        let (pair, services) = try connectDevices(fake); withExtendedLifetime(pair) {}

        let reading = [
            Task { for try await _ in services.audio.inputDeviceChanges() {} },
            Task { for try await _ in services.microphoneActivity.microphoneActivity(bundleIds: nil) {} },
        ]
        #expect(await eventually { fake.streamsOpened == 2 })
        pair.link.server.detach(widgetId: "rec", sessionId: "s1")   // the widget is removed
        #expect(await eventually { fake.terminations == 2 }, "removing the widget cancelled both host streams")
        reading.forEach { $0.cancel() }
    }

    @Test("a background agent stopping cancels its device and activity streams on the host")
    func detachBackgroundCancelsStreams() async throws {
        defer { deviceCleanUp() }
        let fake = FakeDevices()
        fake.holdOpen = true
        fake.events = [.snapshot([])]
        let pair = Pair(widgets: [])
        pair.link.server.capabilityProvider = { _ in fake.capabilities }
        let channel = try #require(pair.runtime.channel)
        WidgetCapabilityRegistry.provider = ExtensionCapabilityProvider(channel: channel)
        let agent = ExtensionServices.background(channel: channel, sessionId: "s1", widgetId: "rec", taskId: nil)

        let reading = [
            Task { for try await _ in agent.audio.inputDeviceChanges() {} },
            Task { for try await _ in agent.microphoneActivity.microphoneActivity(bundleIds: nil) {} },
        ]
        #expect(await eventually { fake.streamsOpened == 2 })
        pair.link.server.detachBackground(widgetId: "rec", sessionId: "s1")
        #expect(await eventually { fake.terminations == 2 }, "stopping the agent cancelled both host streams")
        reading.forEach { $0.cancel() }
        withExtendedLifetime(pair) {}
    }

    @Test("an audio service that implements none of the 3.6.0 methods answers 'host lacks'")
    func audioServiceWithoutNewMethods() async throws {
        defer { deviceCleanUp() }
        struct OldAudio: WidgetAudioService {}
        let pair = Pair(widgets: [])
        pair.link.server.capabilityProvider = { _ in WidgetCapabilities(audio: OldAudio()) }
        let channel = try #require(pair.runtime.channel)
        WidgetCapabilityRegistry.provider = ExtensionCapabilityProvider(channel: channel)
        let services = ExtensionServices.session(channel: channel, sessionId: "s1", widgetId: "rec", worktreePath: nil)

        await #expect(throws: WidgetServiceError.self) { _ = try await services.audio.inputDevices() }
        await #expect(throws: WidgetServiceError.self) { for try await _ in services.audio.inputDeviceChanges() {} }
        do {
            for try await _ in services.microphoneActivity.microphoneActivity(bundleIds: nil) {}
            Issue.record("a host without the service delivered events")
        } catch let error as WidgetServiceError {
            #expect(error.message.contains("microphoneActivity(bundleIds:)"))
        }
    }

    @Test("a host that predates the methods answers 'host lacks' too, not its raw 'not supported by this side' error")
    func oldHost() {
        let call = ExtensionCall(service: "audio", method: "inputDevices", sessionId: "s1", widgetId: "rec")
        let old = WidgetServiceError.unsupported(call)
        let mapped = lackingHost(old, call: .audioInputDevices, what: "audio.inputDevices()") as? WidgetServiceError
        #expect(mapped == WidgetServiceError.hostLacks("audio.inputDevices()"))
        // Any other failure, and another method's unsupported answer, pass through unchanged.
        let other = WidgetServiceError(message: "boom")
        #expect(lackingHost(other, call: .audioInputDevices, what: "x") as? WidgetServiceError == other)
        #expect(lackingHost(old, call: .audioInputDeviceChanges, what: "x") as? WidgetServiceError == old)
    }

    @Test("with no provider registered the three calls answer 'host lacks', never a crash")
    func deviceCallsWithNoProvider() async throws {
        WidgetCapabilityRegistry.provider = nil
        let (pair, services) = try connectDevices(nil); withExtendedLifetime(pair) {}
        WidgetCapabilityRegistry.provider = nil
        defer { deviceCleanUp() }
        await #expect(throws: WidgetServiceError.self) { _ = try await services.audio.inputDevices() }
        await #expect(throws: WidgetServiceError.self) { for try await _ in services.audio.inputDeviceChanges() {} }
        await #expect(throws: WidgetServiceError.self) {
            for try await _ in services.microphoneActivity.microphoneActivity(bundleIds: nil) {}
        }
    }
}

// MARK: - Types

@Suite("SDK 3.6.0 audio types")
struct AudioDeviceTypeTests {

    @Test("every microphone event survives the wire")
    func eventRoundTrip() throws {
        let work42 = MicrophoneClient(bundleId: "com.work42.app", name: "Work42", pid: 1, isWork42: true)
        let anonymous = MicrophoneClient(bundleId: nil, name: nil, pid: 7)
        for event in [MicrophoneActivityEvent.snapshot([]), .snapshot([chrome, zoom]), .started(chrome), .stopped(anonymous), .started(work42)] {
            #expect(try ExtensionJSON.decode(MicrophoneActivityEvent.self, from: ExtensionJSON.encode(event)) == event)
        }
    }

    @Test("an event of a kind this SDK does not know fails to decode instead of becoming another event")
    func unknownEventKind() {
        let wire = Data(#"{"kind":"paused","client":{"pid":1,"isWork42":false}}"#.utf8)
        // The wire decoder reports it as the service error the plugin's stream then ends with.
        #expect(throws: WidgetServiceError.self) { try ExtensionJSON.decode(MicrophoneActivityEvent.self, from: wire) }
        #expect(throws: DecodingError.self) { try JSONDecoder().decode(MicrophoneActivityEvent.self, from: wire) }
    }

    @Test("a device list entry decodes from the documented keys, and extra keys from a later host are ignored")
    func deviceWire() throws {
        let wire = Data(#"{"uid":"u1","name":"Mic","isDefault":false,"transport":"usb","isConnected":true,"sampleRate":48000}"#.utf8)
        #expect(try ExtensionJSON.decode(AudioInputDevice.self, from: wire) == AudioInputDevice(uid: "u1", name: "Mic", isDefault: false, transport: "usb"))
    }

    @Test("the audio service of an unsupported host and the default of every new method answer with a named error")
    func defaults() async {
        let unsupported = UnsupportedWidgetCapability()
        await #expect(throws: WidgetServiceError.self) { _ = try await unsupported.inputDevices() }
        await #expect(throws: WidgetServiceError.self) { for try await _ in unsupported.inputDeviceChanges() {} }
        await #expect(throws: WidgetServiceError.self) { for try await _ in unsupported.microphoneActivity(bundleIds: nil) {} }
        let capabilities = WidgetCapabilities()
        await #expect(throws: WidgetServiceError.self) { for try await _ in capabilities.microphoneActivity.microphoneActivity(bundleIds: ["x"]) {} }
    }

    @Test("the request still encodes the microphone device by its UID, so a listed device can be recorded from")
    func deviceFeedsRecordingRequest() throws {
        let request = AudioRecordingRequest(sources: [.microphone], directory: "a", microphoneDevice: FakeDevices.usb.uid)
        #expect(try ExtensionJSON.decode(AudioRecordingRequest.self, from: ExtensionJSON.encode(request)).microphoneDevice == FakeDevices.usb.uid)
    }
}
