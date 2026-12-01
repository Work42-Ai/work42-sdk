// ExtensionPerPersonIntentsTests.swift — per-person intents across the process boundary (SDK 3.9.0, WOR-940).
//
// task42's and linear42's Approve Plan, out of process: the handshake describes the audience, agent access, per-viewer state and
// confirmed tap; `widget.state` carries each viewer's button; a press runs as the person who pressed, is refused for anyone the
// intent is not for, and stamps Work42's one-time token on the calls it makes; Work42 runs only calls carrying a token it issued
// for a press still running as that person, so per-person storage lands under them and an extension cannot impersonate anyone.

import Foundation
import Observation
import SwiftUI
import Testing
import Work42PluginKit
@testable import Work42Extension

// MARK: - People

private let owner = WidgetCollaborator(id: "p-owner", displayName: "Owner", role: .owner)
private let reviewer = WidgetCollaborator(id: "p-reviewer", displayName: "Reviewer", role: .member, workflowRoles: ["reviewer"])
private let member = WidgetCollaborator(id: "p-member", displayName: "Member", role: .member)
private let agent = WidgetCollaborator(id: "agent:claude", displayName: "Claude", kind: .agent)
private let approvers = WidgetAudience([.owners, .role("reviewer")])

// MARK: - Sample widgets

/// task42's Spec widget (`task42/widgets/spec/Sources/Widget.swift`): one Approve Plan button for owners and reviewers that reads
/// and confirms differently for each, writes the presser's own per-person entry, and revokes it on a confirmed tap.
@Observable
@MainActor
final class TaskSpecLikeWidget: Work42Widget {
    let id = "spec"
    let title = "Spec"
    let icon = "doc.text"
    var storageNamespace: String? { "plan" }
    let linkIntents: [WidgetLinkIntentSpec] = []
    var scopes: [WidgetScopeSpec] { [.use, WidgetScopeSpec(id: "approve", title: "Approve the plan")] }

    var approvers: Set<String> = []
    var reviewers: Set<String> = []
    /// With a quiet tick the state pusher re-reads only every 30 s, so a push sooner than that comes from observation.
    @ObservationIgnored var quietTick = false
    @ObservationIgnored var performedAs: [WidgetCollaborator] = []
    @ObservationIgnored var revokedAs: [WidgetCollaborator] = []
    @ObservationIgnored var pressServices: SessionServices?
    @ObservationIgnored var activationServices: SessionServices?

    var intents: [WidgetIntentSpec] {
        var specs = [
            WidgetIntentSpec(
                name: "approvePlan", title: "Approve Plan", icon: "checkmark.seal.fill",
                placement: [.palette, .actionArea], actionAreaStyle: .labeled, isEnabled: nil, isConfirmed: nil,
                onConfirmedTap: { [weak self] services in await self?.revoke(services) },
                performWithServices: { [weak self] services in await self?.approve(services) })
            .forAudience(WidgetAudience([.owners, .role("reviewer")]))
            .requiring("approve")
            .perViewer(
                title: { [weak self] who in self?.title(for: who) ?? "Approve Plan" },
                isEnabled: { [weak self] who in !(self?.hasApproved(who) ?? true) },
                isConfirmed: { [weak self] who in self?.hasApproved(who) ?? false }),
        ]
        if quietTick {
            specs.append(WidgetIntentSpec(name: "tick", title: "Tick", icon: "clock", isEnabled: nil, livePeriodicTick: 30) {})
        }
        return specs
    }

    private func key(for who: WidgetCollaborator) -> String { who.isOwner ? "approved" : "reviewed" }
    func hasApproved(_ who: WidgetCollaborator) -> Bool { who.isOwner ? approvers.contains(who.id) : reviewers.contains(who.id) }

    func title(for who: WidgetCollaborator) -> String {
        switch (who.isOwner, hasApproved(who)) {
        case (true, true): "Plan approved"
        case (true, false): "Approve Plan"
        case (false, true): "Approved as reviewer"
        case (false, false): "Approve as reviewer"
        }
    }

    func activate(services: SessionServices) { activationServices = services }
    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }

    private func approve(_ services: SessionServices) async {
        let who = services.actor
        performedAs.append(who)
        pressServices = services
        try? await services.storage.setPerson(key: key(for: who), value: .string("2026-12-01T00:00:00Z"))
        if who.isOwner {
            try? await services.storage.set(key: "approved_by", value: .string(who.displayName))
            approvers.insert(who.id)
        } else {
            reviewers.insert(who.id)
        }
        // A read through the services the widget was activated with: part of the press too.
        _ = try? await activationServices?.storage.get(namespace: "plan", key: "spec")
    }

    private func revoke(_ services: SessionServices) async {
        let who = services.actor
        revokedAs.append(who)
        try? await services.storage.deletePerson(key: key(for: who))
        if who.isOwner { approvers.remove(who.id) } else { reviewers.remove(who.id) }
    }
}

/// linear42's Spec widget (work42-plugins #51, `linear42/extension/Sources/LinearSpecWidget.swift`): the same Approve Plan, writing
/// through the `work42-session` tools, and a refresh an agent may press.
@Observable
@MainActor
final class LinearSpecLikeWidget: Work42Widget {
    let id = "linear-spec"
    let title = "Linear Spec"
    let icon = "doc.richtext"
    let linkIntents: [WidgetLinkIntentSpec] = []
    var scopes: [WidgetScopeSpec] { [.use, WidgetScopeSpec(id: "approve", title: "Approve the plan")] }
    var approved: Set<String> = []
    @ObservationIgnored var refreshedBy: [WidgetCollaborator] = []

    var intents: [WidgetIntentSpec] {
        [
            WidgetIntentSpec(
                name: "approvePlan", title: "Approve Plan", icon: "checkmark.seal.fill",
                placement: [.palette, .actionArea], actionAreaStyle: .labeled, isEnabled: nil, isConfirmed: nil,
                onConfirmedTap: { [weak self] services in
                    _ = try await services.tools.call(server: "work42-session", tool: "storage_delete",
                                                      arguments: ["key": .string("plan/approved_by")], session: nil)
                    self?.approved.remove(services.actor.id)
                },
                performWithServices: { [weak self] services in
                    _ = try await services.tools.call(server: "work42-session", tool: "storage_set",
                                                      arguments: ["key": .string("plan/approved_by"),
                                                                  "value": .string(services.actor.displayName)],
                                                      session: nil)
                    self?.approved.insert(services.actor.id)
                })
            .forAudience(WidgetAudience([.owners, .role("reviewer")]))
            .requiring("approve")
            .perViewer(
                title: { [weak self] who in self?.approved.contains(who.id) == true ? "Plan approved" : "Approve Plan" },
                isConfirmed: { [weak self] who in self?.approved.contains(who.id) == true }),
            WidgetIntentSpec(name: "refresh", title: "Refresh", icon: "arrow.clockwise", isConfirmed: nil) { [weak self] services in
                self?.refreshedBy.append(services.actor)
            }
            .allowingAgents(),
        ]
    }

    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }
}

// MARK: - Helpers

private let token = UUID(uuidString: "00000000-0000-0000-0000-000000000940")!

private func press(_ name: String, widget: String = "spec", session: String = "s1", actor: WidgetCollaborator?,
                   confirmedTap: Bool? = nil, invocation: UUID? = token) throws -> ExtensionCall {
    try ExtensionCall.make(service: "extension", method: "performIntent", sessionId: session, widgetId: widget,
                           payload: ExtensionPayload.PerformIntent(name: name, params: [:], worktreePath: "/tmp/\(session)",
                                                                   actor: actor, confirmedTap: confirmedTap,
                                                                   invocation: invocation))
}

private func viewersCall(_ people: [WidgetCollaborator], session: String = "s1") throws -> ExtensionCall {
    try ExtensionCall.make(service: "extension", method: "viewers", sessionId: session, widgetId: nil,
                           payload: ExtensionPayload.Viewers(viewers: people))
}

@MainActor
private func eventually(_ timeout: Duration = .seconds(3), _ condition: @MainActor () -> Bool) async -> Bool {
    let clock = ContinuousClock()
    let end = clock.now + timeout
    while clock.now < end {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

/// Every `widget.state` the extension sent, decoded.
private func states(_ host: FakeHost) -> [ExtensionPayload.WidgetState] {
    host.calls.filter { $0.name == "widget.state" }
        .compactMap { try? ExtensionJSON.decode(ExtensionPayload.WidgetState.self, from: $0.payload) }
}

/// The viewers of intent `name` in the latest state that has them.
private func viewerStates(_ host: FakeHost, _ name: String = "approvePlan") -> [String: ExtensionViewerIntentState]? {
    guard let latest = states(host).last(where: { $0.intents.contains { $0.name == name && $0.viewers != nil } }),
          let intent = latest.intents.first(where: { $0.name == name }), let viewers = intent.viewers else { return nil }
    return Dictionary(uniqueKeysWithValues: viewers.map { ($0.viewerId, $0) })
}

/// Who Work42 runs a call as: set by `runAs` around the call, read by the host's per-person storage. Nil: the Mac's person.
nonisolated enum PressingPerson {
    @TaskLocal static var id: String?
}

/// The host's session storage: per-person rows are written for whoever the call runs as.
nonisolated final class PersonStore: WidgetStorageService, @unchecked Sendable {
    private let lock = NSLock()
    private var rows: [String: WidgetJSONValue] = [:]
    private var who: String { PressingPerson.id ?? "mac-owner" }

    var all: [String: WidgetJSONValue] { lock.withLock { rows } }

    func get(namespace: String, key: String) async throws -> WidgetJSONValue? { lock.withLock { rows["\(namespace)/\(key)"] } }
    func list(namespace: String) async throws -> [String: WidgetJSONValue] { lock.withLock { rows } }
    func set(key: String, value: WidgetJSONValue) async throws { lock.withLock { rows[key] = value } }
    func delete(key: String) async throws { _ = lock.withLock { rows.removeValue(forKey: key) } }
    func person(key: String) async throws -> WidgetJSONValue? { let who = who; return lock.withLock { rows["\(who)/\(key)"] } }
    func setPerson(key: String, value: WidgetJSONValue) async throws { let who = who; lock.withLock { rows["\(who)/\(key)"] = value } }
    func deletePerson(key: String) async throws { let who = who; _ = lock.withLock { rows.removeValue(forKey: "\(who)/\(key)") } }
    func people(key: String) async throws -> [String: WidgetJSONValue] {
        lock.withLock {
            Dictionary(uniqueKeysWithValues: rows.compactMap { entry in
                entry.key.hasSuffix("/\(key)") ? (String(entry.key.dropLast(key.count + 1)), entry.value) : nil
            })
        }
    }
}

// MARK: - Extension side

@Suite("Per-person intents out of process (WOR-940)", .serialized)
@MainActor
struct ExtensionPerPersonIntentsTests {

    private func runtime(_ host: FakeHost, spec: TaskSpecLikeWidget = TaskSpecLikeWidget(),
                         linear: LinearSpecLikeWidget = LinearSpecLikeWidget()) -> Work42ExtensionRuntime {
        let runtime = Work42ExtensionRuntime(widgets: [ExtensionWidgetFactory("spec") { spec },
                                                       ExtensionWidgetFactory("linear-spec") { linear },
                                                       ExtensionWidgetFactory("counter") { CountingWidget() }],
                                             sessionHooks: nil)
        runtime.connect(host.channel)
        return runtime
    }

    // MARK: Handshake

    @Test("task42-like and linear42-like widgets describe their audience, confirmed tap and per-viewer state")
    func handshakeDescribesPerPersonIntents() async throws {
        let runtime = runtime(FakeHost())
        let reply = await runtime.handle(ExtensionCall(service: "extension", method: "handshake"))
        let handshake = try ExtensionJSON.decode(ExtensionPayload.Handshake.self, from: try #require(reply.payload))
        for widgetId in ["spec", "linear-spec"] {
            let widget = try #require(handshake.widgets.first { $0.id == widgetId })
            let approve = try #require(widget.intents.first { $0.name == "approvePlan" })
            #expect(approve.audience == approvers, "\(widgetId)")
            #expect(approve.hasConfirmedTap == true, "\(widgetId)")
            #expect(approve.perViewer == true, "\(widgetId)")
            #expect(approve.agentsAllowed == nil, "\(widgetId)")
            #expect(approve.requires == "approve", "\(widgetId)")
        }
        let refresh = try #require(handshake.widgets.first { $0.id == "linear-spec" }?.intents.first { $0.name == "refresh" })
        #expect(refresh.agentsAllowed == true)
        #expect(refresh.audience == nil && refresh.hasConfirmedTap == nil && refresh.perViewer == nil)
    }

    @Test("a plain intent is described exactly as before, and a 3.8.0 description still decodes")
    func plainIntentUnchanged() async throws {
        let runtime = runtime(FakeHost())
        let reply = await runtime.handle(ExtensionCall(service: "extension", method: "handshake"))
        let handshake = try ExtensionJSON.decode(ExtensionPayload.Handshake.self, from: try #require(reply.payload))
        let counter = try #require(handshake.widgets.first { $0.id == "counter" })
        let encoded = String(decoding: try ExtensionJSON.encode(counter), as: UTF8.self)
        for key in ["audience", "agentsAllowed", "hasConfirmedTap", "perViewer"] {
            #expect(!encoded.contains("\"\(key)\""), "\(key) is on the wire for a plain intent")
        }
        let old = #"{"name":"run","title":"Run","icon":"play","keywords":[],"placement":["palette"],"actionAreaStyle":"labeled"}"#
        let decoded = try ExtensionJSON.decode(ExtensionIntentDescription.self, from: Data(old.utf8))
        #expect(decoded.audience == nil && decoded.agentsAllowed == nil && decoded.hasConfirmedTap == nil && decoded.perViewer == nil)
    }

    @Test("hasPerViewerState is true when any per-viewer closure is set")
    func hasPerViewerState() {
        let plain = WidgetIntentSpec(name: "a", title: "A", icon: "a") {}
        #expect(!plain.hasPerViewerState)
        #expect(plain.perViewer(isConfirmed: { _ in true }).hasPerViewerState)
        #expect(plain.perViewer(isEnabled: { _ in true }).hasPerViewerState)
        #expect(plain.perViewer(title: { _ in "x" }).hasPerViewerState)
        #expect(!plain.perViewer(isConfirmed: { _ in true }).hasPerViewerTitle)
    }

    // MARK: Per-viewer state

    @Test("each viewer gets their own title, enabled and confirmed state, and a change re-pushes at once")
    func viewerState() async throws {
        let host = FakeHost()
        let widget = TaskSpecLikeWidget()
        widget.quietTick = true
        let runtime = runtime(host, spec: widget)
        #expect(await runtime.handle(try viewersCall([owner, reviewer, member])).error == nil)
        let activate = try ExtensionCall.make(service: "extension", method: "activate", sessionId: "s1", widgetId: "spec",
                                              payload: ExtensionPayload.SessionContext(worktreePath: "/tmp/s1"))
        #expect(await runtime.handle(activate).error == nil)

        #expect(await eventually { viewerStates(host)?.count == 3 })
        let first = try #require(viewerStates(host))
        #expect(first["p-owner"]?.title == "Approve Plan")
        #expect(first["p-reviewer"]?.title == "Approve as reviewer")
        #expect(first["p-owner"]?.enabled == true && first["p-reviewer"]?.enabled == true)
        // A member without the reviewer role is outside the audience: their button is disabled, as in process.
        #expect(first["p-member"]?.enabled == false)
        #expect(first.values.allSatisfy { !$0.confirmed })
        #expect(first["p-reviewer"]?.primaryDevice == true)
        // The intent that is the same for everyone carries no viewers.
        #expect(states(host).last?.intents.first { $0.name == "tick" }?.viewers == nil)

        // The reviewer approves: storage is written and the widget's observed state changes. The pusher re-reads only every
        // 30 s here, so the new state arriving within a few seconds comes from observation.
        #expect(await runtime.handle(try press("approvePlan", actor: reviewer)).error == nil)
        #expect(await eventually { viewerStates(host)?["p-reviewer"]?.confirmed == true })
        let after = try #require(viewerStates(host))
        #expect(after["p-reviewer"]?.title == "Approved as reviewer")
        #expect(after["p-reviewer"]?.enabled == false)
        #expect(after["p-owner"]?.confirmed == false && after["p-owner"]?.title == "Approve Plan")
        #expect(host.calls.contains { $0.name == "storage.setPerson" })

        // New viewers push at once too.
        #expect(await runtime.handle(try viewersCall([owner])).error == nil)
        #expect(await eventually { viewerStates(host)?.count == 1 })
    }

    @Test("without viewers a per-viewer intent sends the viewer-independent state, as before")
    func noViewers() async throws {
        let host = FakeHost()
        let runtime = runtime(host)
        _ = try runtime.instance(widgetId: "spec", sessionId: "s1", worktreePath: nil)
        #expect(await eventually { !states(host).isEmpty })
        #expect(states(host).allSatisfy { $0.intents.allSatisfy { $0.viewers == nil } })
    }

    // MARK: Perform

    @Test("a press runs with services.actor set to who pressed, and every call it makes carries the token; later calls do not")
    func performRunsAsActor() async throws {
        let host = FakeHost()
        let widget = TaskSpecLikeWidget()
        let runtime = runtime(host, spec: widget)
        // Activated first, so what activation starts is not part of the press.
        _ = try runtime.instance(widgetId: "spec", sessionId: "s1", worktreePath: "/tmp/s1")
        let before = host.calls.count

        #expect(await runtime.handle(try press("approvePlan", actor: reviewer)).error == nil)
        #expect(widget.performedAs == [reviewer])
        #expect(widget.pressServices?.actor == reviewer)

        let during = host.calls.dropFirst(before).filter { $0.name != "widget.state" }
        #expect(Set(during.map(\.name)) == ["storage.setPerson", "storage.get"])
        #expect(during.allSatisfy { $0.invocation == token }, "\(during.map { "\($0.name) \(String(describing: $0.invocation))" })")
        // The state pusher runs on its own, outside the press.
        #expect(host.calls.filter { $0.name == "widget.state" }.allSatisfy { $0.invocation == nil })

        // After the press, the same services (kept by the widget) and the activation's services stamp nothing.
        let afterIndex = host.calls.count
        try await widget.pressServices?.storage.set(key: "late", value: .bool(true))
        _ = try await widget.activationServices?.storage.get(namespace: "plan", key: "spec")
        let late = host.calls.dropFirst(afterIndex).filter { $0.name != "widget.state" }
        #expect(late.count == 2)
        #expect(late.allSatisfy { $0.invocation == nil })
    }

    @Test("a press on the confirmed button runs onConfirmedTap (the revoke), not the perform")
    func confirmedTapRunsRevoke() async throws {
        let host = FakeHost()
        let widget = TaskSpecLikeWidget()
        let runtime = runtime(host, spec: widget)
        #expect(await runtime.handle(try press("approvePlan", actor: owner)).error == nil)
        #expect(widget.approvers == ["p-owner"])

        let revokeToken = UUID()
        #expect(await runtime.handle(try press("approvePlan", actor: owner, confirmedTap: true, invocation: revokeToken)).error == nil)
        #expect(widget.revokedAs == [owner])
        #expect(widget.performedAs == [owner])
        #expect(widget.approvers.isEmpty)
        let delete = try #require(host.calls.last { $0.name == "storage.deletePerson" })
        #expect(delete.invocation == revokeToken)
    }

    @Test("a confirmed tap on an intent without onConfirmedTap is refused")
    func confirmedTapWithoutHandler() async throws {
        let runtime = runtime(FakeHost())
        let reply = await runtime.handle(try press("run", widget: "counter", actor: owner, confirmedTap: true))
        #expect(reply.error?.message.contains("nothing to do when it is confirmed") == true)
    }

    @Test("a press by someone outside the audience, or by an agent the intent does not allow, is refused and runs nothing")
    func refusedPresses() async throws {
        let host = FakeHost()
        let widget = TaskSpecLikeWidget()
        let runtime = runtime(host, spec: widget)
        _ = try runtime.instance(widgetId: "spec", sessionId: "s1", worktreePath: nil)
        let before = host.calls.filter { $0.name != "widget.state" }.count

        for who in [member, agent] {
            for confirmed in [nil, true] as [Bool?] {
                let reply = await runtime.handle(try press("approvePlan", actor: who, confirmedTap: confirmed))
                #expect(reply.error?.message == "'Approve Plan' is not available to you", "\(who.id)")
                #expect(reply.error?.suggestion == "ask a person it is for, or the session's owner")
            }
        }
        #expect(widget.performedAs.isEmpty && widget.revokedAs.isEmpty)
        #expect(host.calls.filter { $0.name != "widget.state" }.count == before, "a refused press sent calls")
    }

    @Test("an agent may press an intent that allows agents, as itself")
    func agentAllowed() async throws {
        let linear = LinearSpecLikeWidget()
        let runtime = runtime(FakeHost(), linear: linear)
        #expect(await runtime.handle(try press("refresh", widget: "linear-spec", actor: agent)).error == nil)
        #expect(linear.refreshedBy == [agent])
        let refused = await runtime.handle(try press("approvePlan", widget: "linear-spec", actor: agent))
        #expect(refused.error?.message == "'Approve Plan' is not available to you")
    }

    @Test("linear42's tool calls during a press carry the token, and its revoke runs on a confirmed tap")
    func linearToolsCarryToken() async throws {
        let host = FakeHost()
        let linear = LinearSpecLikeWidget()
        let runtime = runtime(host, linear: linear)
        #expect(await runtime.handle(try press("approvePlan", widget: "linear-spec", actor: reviewer)).error == nil)
        #expect(linear.approved == ["p-reviewer"])
        let set = try #require(host.calls.last { $0.name == "tools.call" })
        #expect(set.invocation == token)
        #expect(String(decoding: set.payload, as: UTF8.self).contains("Reviewer"))
        #expect(await runtime.handle(try press("approvePlan", widget: "linear-spec", actor: reviewer, confirmedTap: true)).error == nil)
        #expect(linear.approved.isEmpty)
    }

    @Test("a press from an older host (no actor, no token) runs as before: .solo, nothing stamped, no audience check")
    func olderHostUnchanged() async throws {
        let host = FakeHost()
        let widget = TaskSpecLikeWidget()
        let runtime = runtime(host, spec: widget)
        let old = try ExtensionCall.make(service: "extension", method: "performIntent", sessionId: "s1", widgetId: "spec",
                                         payload: ExtensionPayload.PerformIntent(name: "approvePlan", params: [:], worktreePath: nil))
        #expect(!String(decoding: old.payload, as: UTF8.self).contains("actor"))
        #expect(await runtime.handle(old).error == nil)
        #expect(widget.performedAs == [.solo])
        #expect(host.calls.filter { $0.name != "widget.state" }.allSatisfy { $0.invocation == nil })
    }

    @Test("the token is sent only while the press runs: a task the intent leaves behind stamps nothing")
    func tokenEndsWithThePress() async throws {
        let invocation = ExtensionInvocation(id: token)
        #expect(invocation.liveId == token)
        invocation.end()
        #expect(invocation.liveId == nil)
        let host = FakeHost()
        let services = ExtensionServices.session(channel: host.channel, sessionId: "s1", widgetId: "spec", worktreePath: nil)
        try await ExtensionInvocation.$current.withValue(invocation) {
            try await services.storage.set(key: "k", value: .bool(true))
        }
        #expect(host.calls.first?.invocation == nil)
    }
}

// MARK: - Host side

@Suite("Per-person intents: Work42's end (WOR-940)", .serialized)
@MainActor
struct ExtensionPerPersonHostTests {

    /// A server answering session `s1`'s `spec` widget from `store`, whose `runAs` runs a call as the person mapped to its token.
    private func server(_ store: PersonStore, people: [UUID: String], wrapped: @escaping @MainActor (UUID) -> Void)
        -> ExtensionHostServer {
        let server = ExtensionHostServer(ledger: ExtensionRequestLedger())
        server.authorizeCall = { _, _ in }
        server.attach(SessionServices(composer: NullComposer(), shell: CountingShell(), intents: NullIntents(), storage: store,
                                      pill: NullPill(), sessionId: "s1", worktreePath: "/tmp/s1"),
                      widgetId: "spec", sessionId: "s1")
        server.attach(SessionServices(composer: NullComposer(), shell: CountingShell(), intents: NullIntents(), storage: store,
                                      pill: NullPill(), sessionId: "s1", worktreePath: "/tmp/s1"),
                      widgetId: "other", sessionId: "s1")
        server.runAs = { token, _, body in
            wrapped(token)
            return await PressingPerson.$id.withValue(people[token]) { await body() }
        }
        return server
    }

    private func setPerson(_ key: String, widget: String = "spec", session: String = "s1", invocation: UUID?,
                           agent: Bool? = nil) throws -> ExtensionCall {
        var call = try ExtensionCall.make(service: "storage", method: "setPerson", sessionId: session, widgetId: widget,
                                          agent: agent, payload: ExtensionPayload.KeyValue(key: key, value: .bool(true)))
        call.invocation = invocation
        return call
    }

    @Test("runAs wraps a call carrying a token issued for a running press, and passes unknown, finished and foreign ones through")
    func runAsWrapsOnlyLiveTokens() async throws {
        let store = PersonStore()
        var wrapped: [UUID] = []
        let live = UUID()
        let server = server(store, people: [live: "p-reviewer"], wrapped: { wrapped.append($0) })
        server.beginInvocation(live, sessionId: "s1", widgetId: "spec")
        #expect(server.liveInvocationCount == 1)

        // Known token, from the press's widget and session: runs as the reviewer.
        #expect(await server.handle(try setPerson("known", invocation: live)).error == nil)
        #expect(wrapped == [live])
        #expect(store.all["p-reviewer/known"] == .bool(true))

        // An unknown token, a token for another widget or session, and a background agent's call: unwrapped, as the Mac's person.
        #expect(await server.handle(try setPerson("unknown", invocation: UUID())).error == nil)
        #expect(await server.handle(try setPerson("foreign-widget", widget: "other", invocation: live)).error == nil)
        #expect(await server.handle(try setPerson("no-token", invocation: nil)).error == nil)
        #expect(wrapped == [live])
        #expect(store.all["mac-owner/unknown"] == .bool(true))
        #expect(store.all["mac-owner/foreign-widget"] == .bool(true))
        #expect(store.all["mac-owner/no-token"] == .bool(true))
        let foreignSession = await server.handle(try setPerson("foreign-session", session: "s2", invocation: live))
        #expect(foreignSession.error != nil)  // no services for s2: refused, and never as the reviewer
        #expect(wrapped == [live])

        // The press ends: the same token, replayed, is never honoured again.
        server.endInvocation(live)
        #expect(server.liveInvocationCount == 0)
        #expect(await server.handle(try setPerson("replayed", invocation: live)).error == nil)
        #expect(wrapped == [live])
        #expect(store.all["mac-owner/replayed"] == .bool(true))
        #expect(store.all["p-reviewer/replayed"] == nil)
    }

    @Test("an extension cannot claim an actor: an `actor` it puts on a call is ignored and the call runs as the Mac's person")
    func extensionClaimedActorIgnored() async throws {
        let store = PersonStore()
        var wrapped: [UUID] = []
        let server = server(store, people: [:], wrapped: { wrapped.append($0) })
        let call = try setPerson("claimed", invocation: UUID())
        var object = try #require(try JSONSerialization.jsonObject(with: try ExtensionJSON.encode(call)) as? [String: Any])
        object["actor"] = ["id": "p-owner", "displayName": "Owner", "kind": "person", "role": "owner", "workflowRoles": [],
                           "isPrimaryDevice": true, "colorKey": "p-owner"]
        let forged = try JSONSerialization.data(withJSONObject: object)
        let encodedReply = await server.handle(encoded: forged)
        let reply = try ExtensionJSON.decode(ExtensionReply.self, from: encodedReply)
        #expect(reply.error == nil)
        #expect(wrapped.isEmpty)
        #expect(store.all["mac-owner/claimed"] == .bool(true))
        #expect(store.all["p-owner/claimed"] == nil)
    }

    @Test("a reviewer's press from another device writes their per-person row under them, not the Mac's owner")
    func perPersonStorageLandsUnderPresser() async throws {
        let widget = TaskSpecLikeWidget()
        let pair = Pair(widgets: [ExtensionWidgetFactory("spec") { widget }])
        let store = PersonStore()
        pair.link.server.attach(SessionServices(composer: NullComposer(), shell: CountingShell(), intents: NullIntents(),
                                                storage: store, pill: NullPill(), sessionId: "s1", worktreePath: "/tmp/s1"),
                                widgetId: "spec", sessionId: "s1")
        var people: [UUID: String] = [:]
        var wrappedCalls: [String] = []
        pair.link.server.runAs = { token, call, body in
            wrappedCalls.append(call.name)
            return await PressingPerson.$id.withValue(people[token]) { await body() }
        }
        let remoteReviewer = WidgetCollaborator(id: "p-reviewer", displayName: "Reviewer", role: .member,
                                                workflowRoles: ["reviewer"], isPrimaryDevice: true)

        let press = UUID()
        people[press] = remoteReviewer.id
        try await pair.link.performIntent(
            ExtensionPayload.PerformIntent(name: "approvePlan", params: [:], worktreePath: "/tmp/s1", actor: remoteReviewer),
            widgetId: "spec", sessionId: "s1", invocation: press)

        #expect(widget.performedAs == [remoteReviewer])
        #expect(store.all["p-reviewer/reviewed"] != nil)
        #expect(store.all["mac-owner/reviewed"] == nil, "the reviewer's sign-off was recorded as the Mac owner's")
        #expect(wrappedCalls.contains("storage.setPerson"))
        #expect(pair.link.server.liveInvocationCount == 0)

        // The press is over: a later call through the press's services runs as the Mac's person.
        try await widget.pressServices?.storage.setPerson(key: "late", value: .bool(true))
        #expect(store.all["mac-owner/late"] == .bool(true))
        #expect(store.all["p-reviewer/late"] == nil)

        // The reviewer revokes from the confirmed button: their row goes, nobody else's.
        let revoke = UUID()
        people[revoke] = remoteReviewer.id
        try await pair.link.performIntent(
            ExtensionPayload.PerformIntent(name: "approvePlan", params: [:], worktreePath: "/tmp/s1", actor: remoteReviewer,
                                           confirmedTap: true),
            widgetId: "spec", sessionId: "s1", invocation: revoke)
        #expect(widget.revokedAs == [remoteReviewer])
        #expect(store.all["p-reviewer/reviewed"] == nil)
    }

    @Test("a refused press reaches Work42 as the in-process message, and its token is dead afterwards")
    func refusedPressOverTheLink() async throws {
        let widget = TaskSpecLikeWidget()
        let pair = Pair(widgets: [ExtensionWidgetFactory("spec") { widget }])
        let error = await #expect(throws: WidgetServiceError.self) {
            try await pair.link.performIntent(
                ExtensionPayload.PerformIntent(name: "approvePlan", params: [:], worktreePath: nil, actor: member),
                widgetId: "spec", sessionId: "s1")
        }
        #expect(error?.message == "'Approve Plan' is not available to you")
        #expect(widget.performedAs.isEmpty)
        #expect(pair.link.server.liveInvocationCount == 0)
    }

    @Test("viewers sent by Work42 come back as per-viewer state in the widget's events")
    func viewersOverTheLink() async throws {
        let widget = TaskSpecLikeWidget()
        let pair = Pair(widgets: [ExtensionWidgetFactory("spec") { widget }])
        var events: [ExtensionWidgetEvent] = []
        pair.link.server.widgetEvents = { events.append($0) }
        try await pair.link.sendViewers([owner, reviewer], sessionId: "s1")
        _ = try await pair.link.send(try ExtensionCall.make(service: "extension", method: "activate", sessionId: "s1",
                                                            widgetId: "spec",
                                                            payload: ExtensionPayload.SessionContext(worktreePath: nil)),
                                     kind: .ui)
        #expect(await eventually {
            events.contains { event in
                guard case .state(_, _, _, let state) = event else { return false }
                return state.intents.first { $0.name == "approvePlan" }?.viewers?.map(\.viewerId) == ["p-owner", "p-reviewer"]
            }
        })
    }
}
