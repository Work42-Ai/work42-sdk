// ExtensionPeopleServicesTests.swift — SDK 3.7.0's `services.contacts`, `services.reminders` and `services.mediaLibrary` over
// the in-memory wire (WOR-903 WP-A): what the extension's proxy sends reaches the host's service and its answer comes back,
// a refusal arrives typed, an old host reads as 'host lacks', a consumer that stops reading ends the host's stream, and a
// permission revoked mid-stream ends it with the refusal and tears the source down.

import Foundation
import Testing
import Work42PluginKit

@testable import Work42Extension

// MARK: - Host-side fake

nonisolated final class FakePeopleServices: WidgetContactsService, WidgetRemindersService, WidgetMediaLibraryService,
                                            @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var contactQueries: [ContactQuery] = []
    private var drafts: [ReminderDraft] = []
    private var edits: [(String, ReminderUpdate)] = []
    private var completions: [(String, Bool)] = []
    private var contactsSink: AsyncThrowingStream<Void, any Error>.Continuation?
    private var remindersSink: AsyncThrowingStream<Void, any Error>.Continuation?
    private var contactsEnded = 0
    private var remindersEnded = 0
    var refuse: (any Error)?
    var me: Contact?

    var calls: [String] { lock.withLock { log } }
    var queries: [ContactQuery] { lock.withLock { contactQueries } }
    var added: [ReminderDraft] { lock.withLock { drafts } }
    var updated: [(String, ReminderUpdate)] { lock.withLock { edits } }
    var completed: [(String, Bool)] { lock.withLock { completions } }
    var contactsWatching: Bool { lock.withLock { contactsSink != nil } }
    var remindersWatching: Bool { lock.withLock { remindersSink != nil } }
    var contactsTornDown: Int { lock.withLock { contactsEnded } }
    var remindersTornDown: Int { lock.withLock { remindersEnded } }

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

    func emitContactsChange() { lock.withLock { contactsSink }?.yield() }
    func emitRemindersChange() { lock.withLock { remindersSink }?.yield() }

    // contacts
    func search(_ query: ContactQuery) async throws -> ContactPage {
        try note("search")
        lock.withLock { contactQueries.append(query) }
        return ContactPage(contacts: [Contact(id: "c1", givenName: "Ada", familyName: "Lovelace",
                                              emails: [ContactLabeledValue(label: "work", value: "ada@example.com")])],
                           nextCursor: "next", limited: true)
    }

    func contacts(ids: [String], fields: Set<ContactField>) async throws -> [Contact] {
        try note("get:" + ids.joined(separator: ",") + ":" + fields.map(\.rawValue).sorted().joined(separator: ","))
        return ids.map { Contact(id: $0, givenName: "N\($0)") }
    }

    func me(fields: Set<ContactField>) async throws -> Contact? {
        try note("me")
        return me
    }

    func contactChanges() -> AsyncThrowingStream<Void, any Error> {
        AsyncThrowingStream { continuation in
            lock.withLock { contactsSink = continuation }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { self.contactsEnded += 1; self.contactsSink = nil }
            }
        }
    }

    // reminders
    func lists() async throws -> [ReminderList] {
        try note("lists")
        return [ReminderList(id: "l1", title: "Inbox", color: "#FF0000", source: "iCloud")]
    }

    func reminders(_ query: ReminderQuery) async throws -> ReminderPage {
        try note("list:" + (query.listIds ?? []).joined(separator: ",") + ":\(query.completed.map(String.init) ?? "nil")")
        return ReminderPage(reminders: [Reminder(id: "r1", listId: "l1", title: "Call Ada")], nextCursor: nil)
    }

    func add(_ draft: ReminderDraft) async throws -> Reminder {
        try note("add")
        lock.withLock { drafts.append(draft) }
        return Reminder(id: "r2", listId: draft.listId ?? "l1", title: draft.title, notes: draft.notes, due: draft.due,
                        priority: draft.priority ?? 0)
    }

    func update(id: String, _ changes: ReminderUpdate) async throws -> Reminder {
        try note("update")
        lock.withLock { edits.append((id, changes)) }
        return Reminder(id: id, listId: changes.listId ?? "l1", title: changes.title ?? "Call Ada")
    }

    func complete(id: String, completed: Bool) async throws -> Reminder {
        try note("complete")
        lock.withLock { completions.append((id, completed)) }
        return Reminder(id: id, listId: "l1", title: "Call Ada", isCompleted: completed,
                        completedAt: completed ? Date(timeIntervalSince1970: 1_000) : nil)
    }

    func delete(id: String) async throws -> ReminderDeletion {
        try note("delete:" + id)
        return ReminderDeletion(id: id, listId: "l1", title: "Call Ada")
    }

    func reminderChanges() -> AsyncThrowingStream<Void, any Error> {
        AsyncThrowingStream { continuation in
            lock.withLock { remindersSink = continuation }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.lock.withLock { self.remindersEnded += 1; self.remindersSink = nil }
            }
        }
    }

    // media library
    func playlists() async throws -> [MediaPlaylist] {
        try note("playlists")
        return [MediaPlaylist(id: "p1", name: "Focus", trackCount: 12, isSmart: false)]
    }

    func tracks(_ query: MediaTrackQuery) async throws -> MediaTrackPage {
        try note("tracks:\(query.text ?? ""):\(query.playlistId ?? ""):\(query.limit ?? 0)")
        return MediaTrackPage(tracks: [MediaTrack(id: "t1", title: "Clair de lune", artist: "Debussy", durationSeconds: 300)],
                              nextCursor: "2")
    }
}

@MainActor
private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
    for _ in 0..<120 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(25))
    }
    return condition()
}

// MARK: - Over the wire

// In the suite of the 3.3.0 capability services: both set the one global capability provider.
extension ExtensionCapabilityTests {

    private func connectPeople(_ fake: FakePeopleServices?) throws -> SessionServices {
        let pair = Pair(widgets: [])
        if let fake { pair.link.server.capabilityProvider = { _ in fake.capabilities } }
        let channel = try #require(pair.runtime.channel)
        WidgetCapabilityRegistry.provider = ExtensionCapabilityProvider(channel: channel)
        return ExtensionServices.session(channel: channel, sessionId: "s1", widgetId: "people", worktreePath: nil)
    }

    private func resetPeopleProvider() { WidgetCapabilityRegistry.provider = nil }

    @Test("contacts: search, get and me reach the host's service and their answers come back")
    func contactsRoundTrip() async throws {
        defer { resetPeopleProvider() }
        let fake = FakePeopleServices()
        fake.me = Contact(id: "me", givenName: "Yan", isMe: true)
        let services = try connectPeople(fake)

        let query = ContactQuery(text: "Ada", fields: [.name, .emails, .birthday], cursor: "c", limit: 10)
        let page = try await services.contacts.search(query)
        #expect(page.contacts.first?.emails == [ContactLabeledValue(label: "work", value: "ada@example.com")])
        #expect(page.nextCursor == "next" && page.limited)
        #expect(fake.queries == [query])

        let got = try await services.contacts.contacts(ids: ["a", "b"], fields: [.name])
        #expect(got.map(\.id) == ["a", "b"])
        #expect(try await services.contacts.me(fields: [.name]) == Contact(id: "me", givenName: "Yan", isMe: true))
        fake.me = nil
        #expect(try await services.contacts.me(fields: [.name]) == nil)
        #expect(fake.calls == ["search", "get:a,b:name", "me", "me"])
    }

    @Test("reminders: lists, list, add, update and complete reach the host's service and their answers come back")
    func remindersRoundTrip() async throws {
        defer { resetPeopleProvider() }
        let fake = FakePeopleServices()
        let services = try connectPeople(fake)

        #expect(try await services.reminders.lists() == [ReminderList(id: "l1", title: "Inbox", color: "#FF0000", source: "iCloud")])
        let page = try await services.reminders.reminders(ReminderQuery(listIds: ["l1"], completed: false))
        #expect(page.reminders.map(\.title) == ["Call Ada"])
        let due = DateComponents(year: 2026, month: 12, day: 1, hour: 9)
        let added = try await services.reminders.add(ReminderDraft(listId: "l1", title: "Send notes", notes: "From the call",
                                                                   due: due, priority: 1))
        #expect(added.title == "Send notes" && added.due == due && added.priority == 1)
        let updated = try await services.reminders.update(id: "r2", ReminderUpdate(title: "Send the notes", clearDue: true))
        #expect(updated.title == "Send the notes")
        let done = try await services.reminders.complete(id: "r2", completed: true)
        #expect(done.isCompleted && done.completedAt == Date(timeIntervalSince1970: 1_000))
        let gone = try await services.reminders.delete(id: "r2")
        #expect(gone == ReminderDeletion(id: "r2", listId: "l1", title: "Call Ada"))
        #expect(fake.calls == ["lists", "list:l1:false", "add", "update", "complete", "delete:r2"])
        #expect(fake.updated.first?.1 == ReminderUpdate(title: "Send the notes", clearDue: true))
        #expect(fake.completed.first?.0 == "r2" && fake.completed.first?.1 == true)
    }

    @Test("a reminder change is never run twice: add, update, complete and delete carry a request id, and a replay is refused")
    func reminderChangesAreTracked() async throws {
        for name in ["reminders.add", "reminders.update", "reminders.complete", "reminders.delete"] {
            #expect(ExtensionCall.nonIdempotentMethods.contains(name))
        }
        for name in ["reminders.lists", "reminders.list", "contacts.search", "mediaLibrary.tracks"] {
            #expect(!ExtensionCall.nonIdempotentMethods.contains(name))
        }
        let fake = FakePeopleServices()
        let server = ExtensionHostServer(ledger: ExtensionRequestLedger())
        server.capabilityProvider = { _ in fake.capabilities }
        server.authorizeCall = { _, _ in }
        let call = ExtensionCall(service: "reminders", method: "add", sessionId: "s1", widgetId: "people", requestId: UUID(),
                                 payload: try ExtensionJSON.encode(ReminderDraft(title: "Once")))
        #expect(await server.handle(call).error == nil)
        let replay = await server.handle(call)
        #expect(replay.error?.message.contains("is never run twice") == true)
        #expect(fake.added.map(\.title) == ["Once"])

        // A delete without a request id is refused before anything runs; a replayed one is refused and deletes nothing more.
        var delete = ExtensionCall(service: "reminders", method: "delete", sessionId: "s1", widgetId: "people", requestId: nil,
                                   payload: try ExtensionJSON.encode(ExtensionPayload.ReminderRef(id: "r1")))
        #expect(await server.handle(delete).error?.message == "reminders.delete needs a requestId")
        delete.requestId = UUID()
        #expect(await server.handle(delete).error == nil)
        #expect(await server.handle(delete).error?.message.contains("is never run twice") == true)
        #expect(fake.calls.filter { $0.hasPrefix("delete:") } == ["delete:r1"])
    }

    @Test("media library: playlists and tracks reach the host's service and their answers come back")
    func mediaLibraryRoundTrip() async throws {
        defer { resetPeopleProvider() }
        let fake = FakePeopleServices()
        let services = try connectPeople(fake)

        #expect(try await services.mediaLibrary.playlists() == [MediaPlaylist(id: "p1", name: "Focus", trackCount: 12, isSmart: false)])
        let page = try await services.mediaLibrary.tracks(MediaTrackQuery(text: "lune", playlistId: "p1", limit: 50))
        #expect(page.tracks.first?.artist == "Debussy" && page.nextCursor == "2")
        #expect(fake.calls == ["playlists", "tracks:lune:p1:50"])
    }

    @Test("a refusal of contacts, reminders or the media library arrives as a typed refusal naming its id")
    func refusalsArriveTyped() async throws {
        defer { resetPeopleProvider() }
        let fake = FakePeopleServices()
        let services = try connectPeople(fake)

        fake.refuse = PluginPermissionError.deniedServiceError(permission: .contacts, message: "Don't allow is set for Contacts")
        do {
            _ = try await services.contacts.search(ContactQuery(text: "Ada"))
            Issue.record("a refused search went through")
        } catch {
            #expect(PluginPermissionRefusal(error) == PluginPermissionRefusal(id: .contacts, kind: .denied,
                                                                              message: "Don't allow is set for Contacts"))
        }
        fake.refuse = WidgetServiceError(message: PluginPermissionError.notDeclaredPrefix + "reminders")
        do {
            _ = try await services.reminders.add(ReminderDraft(title: "x"))
            Issue.record("an undeclared add went through")
        } catch {
            #expect(PluginPermissionRefusal(error) == PluginPermissionRefusal(id: .reminders, kind: .notDeclared, message: ""))
        }
        fake.refuse = PluginPermissionError.deniedServiceError(permission: .mediaLibrary, message: "no")
        do {
            _ = try await services.mediaLibrary.playlists()
            Issue.record("a refused playlists call went through")
        } catch {
            #expect(PluginPermissionRefusal(error)?.id == .mediaLibrary)
        }
        #expect(fake.calls.isEmpty)
    }

    @Test("a host with no native services answers every people call with 'host lacks', before reading its payload")
    func noNativeServices() async throws {
        defer { resetPeopleProvider() }
        let services = try connectPeople(nil)
        await #expect(throws: WidgetServiceError.self) { _ = try await services.contacts.search(ContactQuery()) }
        let pair = Pair(widgets: [])
        pair.link.server.capabilityProvider = { _ in WidgetCapabilities() }
        let call = ExtensionCall(service: "contacts", method: "get", sessionId: "s1", widgetId: "people",
                                 payload: Data("{}".utf8))
        #expect(await pair.link.server.handle(call).error == WidgetServiceError.hostLacks("contacts.get"))
    }

    @Test("a 3.6.0 host answers 'unknown call': every people method reads as 'host lacks' with its own name")
    func oldHostIsHostLacks() async throws {
        let channel = ExtensionChannel(transport: ClosureExtensionTransport { data, reply in
            let call = try? ExtensionJSON.decode(ExtensionCall.self, from: data)
            reply(try? ExtensionJSON.encode(ExtensionReply.failure(WidgetServiceError(
                message: "unknown call \(call?.name ?? "")",
                suggestion: "update Work42 or rebuild the plugin so both use the same SDK version"))))
        })
        let proxy = ExtensionNativeProxy(scope: ExtensionServiceScope(channel: channel, sessionId: "s1", widgetId: "people"))
        await #expect(throws: WidgetServiceError.hostLacks("contacts.search(_:)")) { _ = try await proxy.search(ContactQuery()) }
        await #expect(throws: WidgetServiceError.hostLacks("contacts.contacts(ids:fields:)")) { _ = try await proxy.contacts(ids: ["1"], fields: [.name]) }
        await #expect(throws: WidgetServiceError.hostLacks("contacts.me(fields:)")) { _ = try await proxy.me(fields: [.name]) }
        await #expect(throws: WidgetServiceError.hostLacks("reminders.lists()")) { _ = try await proxy.lists() }
        await #expect(throws: WidgetServiceError.hostLacks("reminders.reminders(_:)")) { _ = try await proxy.reminders(ReminderQuery()) }
        await #expect(throws: WidgetServiceError.hostLacks("reminders.add(_:)")) { _ = try await proxy.add(ReminderDraft(title: "x")) }
        await #expect(throws: WidgetServiceError.hostLacks("reminders.update(id:_:)")) { _ = try await proxy.update(id: "r", ReminderUpdate()) }
        await #expect(throws: WidgetServiceError.hostLacks("reminders.complete(id:completed:)")) { _ = try await proxy.complete(id: "r", completed: true) }
        await #expect(throws: WidgetServiceError.hostLacks("reminders.delete(id:)")) { _ = try await proxy.delete(id: "r") }
        await #expect(throws: WidgetServiceError.hostLacks("mediaLibrary.playlists()")) { _ = try await proxy.playlists() }
        await #expect(throws: WidgetServiceError.hostLacks("mediaLibrary.tracks(_:)")) { _ = try await proxy.tracks(MediaTrackQuery()) }
        for stream in [proxy.contactChanges(), proxy.reminderChanges()] {
            await #expect(throws: WidgetServiceError.self) { for try await _ in stream {} }
        }
    }

    @Test("contact and reminder changes arrive as items, and a consumer that stops reading ends the host's source")
    func changeStreams() async throws {
        defer { resetPeopleProvider() }
        let fake = FakePeopleServices()
        let services = try connectPeople(fake)

        for (watching, emit, tornDown, stream) in [
            ({ fake.contactsWatching }, { fake.emitContactsChange() }, { fake.contactsTornDown }, services.contacts.contactChanges()),
            ({ fake.remindersWatching }, { fake.emitRemindersChange() }, { fake.remindersTornDown }, services.reminders.reminderChanges()),
        ] {
            let received = Counter()
            let reader = Task { for try await _ in stream { await received.add() } }
            #expect(await eventually { watching() })
            emit()
            #expect(await eventually { received.value == 1 })
            reader.cancel()
            // The channel sends `stream.cancel`; the host closes the stream, which ends the service's source.
            #expect(await eventually { tornDown() == 1 })
        }
    }

    @Test("revoking contacts or reminders mid-stream ends the stream with the refusal and tears the source down")
    func revocationEndsChangeStreams() async throws {
        for (id, method, emit, tornDown) in [
            (PluginPermissionID.contacts, "contacts", { (f: FakePeopleServices) in f.emitContactsChange() }, { (f: FakePeopleServices) in f.contactsTornDown }),
            (PluginPermissionID.reminders, "reminders", { (f: FakePeopleServices) in f.emitRemindersChange() }, { (f: FakePeopleServices) in f.remindersTornDown }),
        ] {
            let fake = FakePeopleServices()
            let server = ExtensionHostServer(ledger: ExtensionRequestLedger())
            server.capabilityProvider = { _ in fake.capabilities }
            let log = StreamLog()
            server.push = { [log] event in log.events.append(event) }
            server.authorizeCall = { [log] _, needs in log.asked.append(needs) }
            server.stillAllowed = { [log] _, _ in
                log.checks += 1
                return log.revoked ? PluginPermissionError.deniedServiceError(permission: id, message: "Don't allow was chosen in Settings") : nil
            }
            let streamId = UUID()
            let call = ExtensionCall(service: method, method: "changes", sessionId: "s1", widgetId: "people",
                                     payload: try ExtensionJSON.encode(ExtensionSubscription(streamId: streamId, arguments: ExtensionEmpty())))
            #expect(await server.handle(call).error == nil)
            #expect(log.asked == [[.permission(id)]])
            #expect(await eventually { id == .contacts ? fake.contactsWatching : fake.remindersWatching })

            emit(fake)
            #expect(await eventually { log.events.contains { $0.streamId == streamId && $0.item != nil } })
            log.revoked = true
            emit(fake)
            #expect(await eventually { log.events.contains { $0.error != nil } })
            let end = try #require(log.events.last { $0.error != nil })
            #expect(PluginPermissionRefusal(try #require(end.error)) == PluginPermissionRefusal(
                id: id, kind: .denied, message: "Don't allow was chosen in Settings"))
            #expect(log.events.filter { $0.item != nil }.count == 1)
            #expect(log.checks == 2)
            #expect(await eventually { tornDown(fake) == 1 })
            #expect(server.openStreamCount == 0)
        }
    }
}

/// What a test host's gate and stream pushes saw.
@MainActor
private final class StreamLog {
    var events: [ExtensionStreamEvent] = []
    var asked: [[ExtensionCallRequirement]] = []
    var revoked = false
    var checks = 0
}

@MainActor
private final class Counter {
    var value = 0
    func add() { value += 1 }
}
