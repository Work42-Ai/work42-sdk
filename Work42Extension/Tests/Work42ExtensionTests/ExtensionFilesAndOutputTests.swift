// ExtensionFilesAndOutputTests.swift — SDK 3.7.0's `services.folders`, `services.notifications` and the refused Apple Event
// targets over the in-memory wire (WOR-903 WP-D).

import Foundation
import Testing
import Work42PluginKit

@testable import Work42Extension

// MARK: - Host-side fake

nonisolated final class FakeFilesAndOutput: WidgetFolderService, WidgetNotificationService, @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var created: [FolderCreateRequest] = []
    private var posted: [PluginNotificationRequest] = []
    private var removedIds: [[String]] = []
    private var watchers: [AsyncThrowingStream<[String], any Error>.Continuation] = []
    private var tapListeners: [AsyncThrowingStream<PluginNotificationResponse, any Error>.Continuation] = []
    private var ended = 0
    var refuse: WidgetServiceError?

    var calls: [String] { lock.withLock { log } }
    var creates: [FolderCreateRequest] { lock.withLock { created } }
    var posts: [PluginNotificationRequest] { lock.withLock { posted } }
    var removes: [[String]] { lock.withLock { removedIds } }
    var terminations: Int { lock.withLock { ended } }
    var openStreams: Int { lock.withLock { watchers.count + tapListeners.count } }

    var capabilities: WidgetCapabilities {
        WidgetCapabilities(permissions: UnsupportedWidgetCapability(), audio: UnsupportedWidgetCapability(),
                           speech: UnsupportedWidgetCapability(), calendar: UnsupportedWidgetCapability(),
                           diskRead: UnsupportedWidgetCapability(), automation: UnsupportedWidgetCapability(),
                           pluginTools: UnsupportedWidgetCapability(), native: self)
    }

    private func note(_ name: String) throws {
        if let refuse { throw refuse }
        lock.withLock { log.append(name) }
    }

    func emitNames(_ names: [String]) { lock.withLock { watchers }.forEach { $0.yield(names) } }
    func emitTap(_ response: PluginNotificationResponse) { lock.withLock { tapListeners }.forEach { $0.yield(response) } }

    // folders
    func item(at path: String) async throws -> DiskEntry {
        try note("folders.stat \(path)")
        return DiskEntry(name: "Notes", kind: .directory, modifiedAt: Date(timeIntervalSince1970: 1_000))
    }

    func list(folder path: String, cursor: String?, limit: Int?) async throws -> DiskListing {
        try note("folders.list \(path) \(cursor ?? "-") \(limit ?? -1)")
        return DiskListing(entries: [DiskEntry(name: "a.md", kind: .file, size: 3)], nextCursor: cursor == nil ? "1" : nil)
    }

    func read(file path: String, offset: Int64, length: Int) async throws -> DiskChunk {
        try note("folders.read \(path) \(offset) \(length)")
        return DiskChunk(data: Data("abc".utf8), offset: offset, size: 3, isEnd: true)
    }

    func create(_ request: FolderCreateRequest) async throws -> URL {
        try note("folders.create")
        lock.withLock { created.append(request) }
        return URL(fileURLWithPath: "/Users/ada/Downloads/\(request.name)")
    }

    func watch(folder path: String) -> AsyncThrowingStream<[String], any Error> {
        lock.withLock { log.append("folders.watch \(path)") }
        return AsyncThrowingStream { continuation in
            lock.withLock { watchers.append(continuation) }
            continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.ended += 1 } }
        }
    }

    // notifications
    func post(_ request: PluginNotificationRequest) async throws -> String {
        try note("notifications.post")
        lock.withLock { posted.append(request) }
        return request.id ?? "generated"
    }

    func remove(ids: [String]) async throws {
        try note("notifications.remove")
        lock.withLock { removedIds.append(ids) }
    }

    func pending() async throws -> [String] { try note("notifications.pending"); return ["later"] }

    func settings() async throws -> PluginNotificationSettings {
        try note("notifications.settings")
        return PluginNotificationSettings(allowed: true, alertStyle: "banner", sound: true, badge: false)
    }

    func responses() -> AsyncThrowingStream<PluginNotificationResponse, any Error> {
        lock.withLock { log.append("notifications.responses") }
        return AsyncThrowingStream { continuation in
            lock.withLock { tapListeners.append(continuation) }
            continuation.onTermination = { [weak self] _ in self?.lock.withLock { self?.ended += 1 } }
        }
    }
}

/// A native proxy whose host answers every call as a 3.6.0 host does: "unknown call <name>".
@MainActor
private func oldHostProxy() -> ExtensionNativeProxy {
    let channel = ExtensionChannel(transport: ClosureExtensionTransport { data, reply in
        let name = (try? ExtensionJSON.decode(ExtensionCall.self, from: data))?.name ?? "?"
        reply(try? ExtensionJSON.encode(ExtensionReply.failure(WidgetServiceError(
            message: "unknown call \(name)", suggestion: "update Work42 or rebuild the plugin so both use the same SDK version"))))
    })
    return ExtensionNativeProxy(scope: ExtensionServiceScope(channel: channel, sessionId: "s1", widgetId: "notes"))
}

private func eventually(_ condition: @escaping @MainActor () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if await condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return await condition()
}

// MARK: - Over the wire

// In the suite of the capability services: both set the one global capability provider.
extension ExtensionCapabilityTests {

    private func connectNative(_ fake: FakeFilesAndOutput) throws -> (Pair, SessionServices) {
        let pair = Pair(widgets: [])
        pair.link.server.capabilityProvider = { _ in fake.capabilities }
        let channel = try #require(pair.runtime.channel)
        WidgetCapabilityRegistry.provider = ExtensionCapabilityProvider(channel: channel)
        return (pair, ExtensionServices.session(channel: channel, sessionId: "s1", widgetId: "notes", worktreePath: nil))
    }

    @Test("folders: stat, list, read and create reach the host's service with their arguments and decode its answers")
    func foldersRoundTrip() async throws {
        defer { WidgetCapabilityRegistry.provider = nil }
        let fake = FakeFilesAndOutput()
        let (pair, services) = try connectNative(fake)
        defer { withExtendedLifetime(pair) {} }

        #expect(try await services.folders.item(at: "~/Documents/Notes").kind == .directory)
        let page = try await services.folders.list(folder: "~/Documents/Notes", cursor: nil, limit: 5)
        #expect(page.entries.map(\.name) == ["a.md"] && page.nextCursor == "1")
        let chunk = try await services.folders.read(file: "~/Documents/Notes/a.md", offset: 2, length: 10)
        #expect(chunk == DiskChunk(data: Data("abc".utf8), offset: 2, size: 3, isEnd: true))
        let request = FolderCreateRequest(folder: "~/Downloads", name: "Invoice.pdf",
                                          source: .copy(path: "~/.work42/mail42/attachments/Invoice.pdf"), reveal: true)
        let url = try await services.folders.create(request)
        #expect(url.path == "/Users/ada/Downloads/Invoice.pdf")
        #expect(fake.creates == [request])
        #expect(fake.calls == ["folders.stat ~/Documents/Notes", "folders.list ~/Documents/Notes - 5",
                               "folders.read ~/Documents/Notes/a.md 2 10", "folders.create"])
    }

    @Test("folders.create carries a request id, so a retried send never creates a second file")
    func folderCreateIsTracked() throws {
        let call = try ExtensionCall.make(service: "folders", method: "create", sessionId: "s1", widgetId: "notes",
                                          payload: FolderCreateRequest(folder: "~/Downloads", name: "a", source: .data(Data())))
        #expect(call.requestId != nil)
    }

    @Test("folders.watch streams the host's batches of names, and the consumer's cancel closes the host's stream")
    func foldersWatch() async throws {
        defer { WidgetCapabilityRegistry.provider = nil }
        let fake = FakeFilesAndOutput()
        let (pair, services) = try connectNative(fake)
        defer { withExtendedLifetime(pair) {} }

        let received = Task { () -> [String]? in
            for try await names in services.folders.watch(folder: "~/Downloads") { return names }
            return nil
        }
        #expect(await eventually { fake.openStreams == 1 })
        fake.emitNames(["Invoice.pdf"])
        #expect(try await received.value == ["Invoice.pdf"])
        #expect(await eventually { fake.terminations == 1 }, "the consumer stopping closed the host stream")
    }

    @Test("a refusal of files-and-folders reaches the plugin as a refusal it can read the id of")
    func folderRefusalIsTyped() async throws {
        defer { WidgetCapabilityRegistry.provider = nil }
        let fake = FakeFilesAndOutput()
        fake.refuse = WidgetServiceError(message: PluginPermissionError.notDeclaredPrefix + "files-and-folders",
                                         suggestion: "declare a files-and-folders target that contains ~/Desktop/x")
        let (pair, services) = try connectNative(fake)
        defer { withExtendedLifetime(pair) {} }
        do {
            _ = try await services.folders.item(at: "~/Desktop/x")
            Issue.record("a refused stat went through")
        } catch {
            let refusal = try #require(PluginPermissionRefusal(error))
            #expect(refusal.id == .filesAndFolders && refusal.kind == .notDeclared)
        }
    }

    @Test("notifications: post, remove, pending and settings round-trip")
    func notificationsRoundTrip() async throws {
        defer { WidgetCapabilityRegistry.provider = nil }
        let fake = FakeFilesAndOutput()
        let (pair, services) = try connectNative(fake)
        defer { withExtendedLifetime(pair) {} }

        let request = PluginNotificationRequest(id: "standup", title: "Meeting in 2 min", body: "Standup", sound: true,
                                                actions: [PluginNotificationAction(id: "join", title: "Join")])
        #expect(try await services.notifications.post(request) == "standup")
        #expect(fake.posts == [request])
        try await services.notifications.remove(ids: ["standup"])
        #expect(fake.removes == [["standup"]])
        #expect(try await services.notifications.pending() == ["later"])
        #expect(try await services.notifications.settings() == PluginNotificationSettings(allowed: true, alertStyle: "banner",
                                                                                          sound: true, badge: false))
    }

    @Test("notifications.responses streams the host's taps")
    func notificationResponses() async throws {
        defer { WidgetCapabilityRegistry.provider = nil }
        let fake = FakeFilesAndOutput()
        let (pair, services) = try connectNative(fake)
        defer { withExtendedLifetime(pair) {} }

        let received = Task { () -> PluginNotificationResponse? in
            for try await response in services.notifications.responses() { return response }
            return nil
        }
        #expect(await eventually { fake.openStreams == 1 })
        let tap = PluginNotificationResponse(notificationId: "standup", actionId: "join", at: Date(timeIntervalSince1970: 5))
        fake.emitTap(tap)
        #expect(try await received.value == tap)
        #expect(await eventually { fake.terminations == 1 })
    }

    @Test("a denied notification arrives as a refusal of notifications")
    func notificationRefusalIsTyped() async throws {
        defer { WidgetCapabilityRegistry.provider = nil }
        let fake = FakeFilesAndOutput()
        fake.refuse = PluginPermissionError.deniedServiceError(permission: .notifications, message: "Don't allow is set")
        let (pair, services) = try connectNative(fake)
        defer { withExtendedLifetime(pair) {} }
        do {
            _ = try await services.notifications.post(PluginNotificationRequest(title: "x"))
            Issue.record("a refused post went through")
        } catch {
            #expect(PluginPermissionRefusal(error)?.id == .notifications)
            #expect(PluginPermissionRefusal(error)?.kind == .denied)
        }
    }
}

// MARK: - Old host, rules

@Suite("SDK 3.7.0 files and output (WP-D)", .serialized)
@MainActor
struct ExtensionFilesAndOutputTests {

    @Test("a 3.6.0 host answers every folder and notification call with 'host lacks', named by the method")
    func oldHostLacks() async throws {
        let proxy = oldHostProxy()
        await #expect(throws: WidgetServiceError.hostLacks("folders.item(at:)")) { _ = try await proxy.item(at: "~/Downloads") }
        await #expect(throws: WidgetServiceError.hostLacks("folders.list(folder:cursor:limit:)")) {
            _ = try await proxy.list(folder: "~/Downloads", cursor: nil, limit: nil)
        }
        await #expect(throws: WidgetServiceError.hostLacks("folders.read(file:offset:length:)")) {
            _ = try await proxy.read(file: "~/Downloads/a", offset: 0, length: 1)
        }
        await #expect(throws: WidgetServiceError.hostLacks("folders.create(_:)")) {
            _ = try await proxy.create(FolderCreateRequest(folder: "~/Downloads", name: "a.pdf", source: .data(Data())))
        }
        await #expect(throws: WidgetServiceError.hostLacks("notifications.post(_:)")) {
            _ = try await proxy.post(PluginNotificationRequest(title: "x"))
        }
        await #expect(throws: WidgetServiceError.hostLacks("notifications.remove(ids:)")) { try await proxy.remove(ids: ["a"]) }
        await #expect(throws: WidgetServiceError.hostLacks("notifications.pending()")) { _ = try await proxy.pending() }
        await #expect(throws: WidgetServiceError.hostLacks("notifications.settings()")) { _ = try await proxy.settings() }
        var watchEnd: (any Error)?
        do { for try await _ in proxy.watch(folder: "~/Downloads") {} } catch { watchEnd = error }
        #expect(watchEnd as? WidgetServiceError == WidgetServiceError.hostLacks("folders.watch(folder:)"))
        var tapEnd: (any Error)?
        do { for try await _ in proxy.responses() {} } catch { tapEnd = error }
        #expect(tapEnd as? WidgetServiceError == WidgetServiceError.hostLacks("notifications.responses()"))
    }

    @Test("automation.send to a refused target throws from the rule, case-insensitively, and the gate is never asked",
          arguments: Array(AppleEventLimits.refusedTargets).sorted())
    func refusedTarget(_ target: String) async throws {
        for spelled in [target, target.uppercased()] {
            let payload = try ExtensionJSON.encode(AppleEventRequest(target: spelled, eventClass: "core", eventID: "getd"))
            #expect(throws: WidgetServiceError.self) { try ExtensionCallName.automationSend.rule(payload: payload) }
            do { _ = try ExtensionCallName.automationSend.rule(payload: payload) } catch let error as WidgetServiceError {
                #expect(error.isNotPermitted && error.message.contains(spelled))
            }
        }
        let host = ExtensionCallPolicyTests.Host()
        host.gate()
        let call = try ExtensionCall.make(service: "automation", method: "send", sessionId: "s1", widgetId: "rec",
                                          payload: AppleEventRequest(target: target, eventClass: "core", eventID: "getd"))
        let reply = await host.server.handle(call)
        #expect(reply.error?.isNotPermitted == true)
        #expect(host.asked.isEmpty, "the broker was asked about a refused target")
    }

    @Test("automation.send of a refused event throws to any target, and allowed Mail events still need the target's permission")
    func refusedEvents() throws {
        for (eventClass, eventID) in [("syso", "exec"), ("syso", "dlog"), ("ascr", "gdut"), ("misc", "dosc"), ("core", "dosc")] {
            let payload = try ExtensionJSON.encode(AppleEventRequest(target: "com.apple.mail", eventClass: AppleEventCode(eventClass),
                                                                     eventID: AppleEventCode(eventID)))
            #expect(throws: WidgetServiceError.self, "\(eventClass)/\(eventID)") { try ExtensionCallName.automationSend.rule(payload: payload) }
        }
        for (eventClass, eventID) in [("core", "getd"), ("core", "setd"), ("core", "crel"), ("core", "move"), ("core", "delo")] {
            let payload = try ExtensionJSON.encode(AppleEventRequest(target: "com.apple.mail", eventClass: AppleEventCode(eventClass),
                                                                     eventID: AppleEventCode(eventID)))
            #expect(try ExtensionCallName.automationSend.rule(payload: payload)
                    == .requires([.permissionForTarget(.automation, target: "com.apple.mail")]))
        }
    }

    @Test("an event with the new 3.7.0 values crosses the wire unchanged")
    func appleEventValuesOnTheWire() throws {
        let message = AppleEventValue.object(AppleEventObjectSpecifier(desiredClass: "bcke", form: "indx", data: .int(1)))
        let request = AppleEventRequest(target: "com.apple.mail", eventClass: "core", eventID: "crel", parameters: [
            AppleEventField("kocl", .type("trcp")),
            AppleEventField("insh", .insertionLocation(AppleEventInsertionLocation(object: .every("trcp", of: message),
                                                                                    position: AppleEventInsertionLocation.end))),
            AppleEventField("----", .object(.whose("mssg", in: .null, .logical(AppleEventLogical(op: AppleEventLogical.and, terms: [
                .comparison(AppleEventComparison(op: AppleEventComparison.equals, lhs: .property("meid", of: .examined), rhs: .string("<a@b>"))),
                .comparison(AppleEventComparison(op: AppleEventComparison.contains, lhs: .property("subj", of: .examined), rhs: .string("Hi"))),
            ]))))),
        ])
        let payload = try ExtensionJSON.encode(request)
        #expect(try ExtensionJSON.decode(AppleEventRequest.self, from: payload) == request)
        #expect(try ExtensionCallName.automationSend.rule(payload: payload) == .requires([.permissionForTarget(.automation, target: "com.apple.mail")]))
    }
}
