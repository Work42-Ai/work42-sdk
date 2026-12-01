// ExtensionPerPersonIntents.swift — per-person intents across the process boundary (SDK 3.9.0, WOR-940).
//
// In process, Work42 reads an intent's audience, agent setting and per-viewer closures straight off the spec, refuses a press
// from someone the audience does not allow, runs `onConfirmedTap` for a press on a confirmed button, and runs the intent with
// `services.actor` set to whoever pressed, inside `IntentCallerContext`, so per-person storage lands under them. Out of process:
//
// - the handshake describes `audience`, `agentsAllowed`, `hasConfirmedTap` and `perViewer` (`ExtensionIntentDescription`);
// - Work42 sends the people it draws a session's buttons for (`extension.viewers`), and `widget.state` carries each one's
//   title, enabled and confirmed state (`ExtensionIntentState.viewers`);
// - `extension.performIntent` carries the `actor`, `confirmedTap` and a one-time `invocation` token Work42 issued for the press.
//   The runtime checks `permits(actor)` again, builds the services with that actor, and stamps the token on every call made
//   while the intent runs. Work42 runs a call carrying a token it issued for a press still running (for that widget and
//   session) as the person who pressed (`ExtensionHostServer.runAs`); it never takes the extension's word for who anyone is.

import Foundation
import Observation
import Work42PluginKit

// MARK: - Wire types

/// One viewer's state of a per-viewer intent (`WidgetIntentSpec.perViewer`), read in the extension for a person Work42 sent with
/// `extension.viewers`.
nonisolated public struct ExtensionViewerIntentState: Codable, Sendable, Equatable {
    /// `WidgetCollaborator.id` of the viewer.
    public var viewerId: String
    /// `WidgetCollaborator.isPrimaryDevice`: the same person on a sidekick device may read differently.
    public var primaryDevice: Bool
    /// `permits(viewer) && isEnabled(for: viewer)`, as in process.
    public var enabled: Bool
    /// `isConfirmed(for: viewer)`.
    public var confirmed: Bool
    /// `title(for: viewer)`.
    public var title: String

    public init(viewerId: String, primaryDevice: Bool, enabled: Bool, confirmed: Bool, title: String) {
        self.viewerId = viewerId; self.primaryDevice = primaryDevice; self.enabled = enabled
        self.confirmed = confirmed; self.title = title
    }

    /// Reads `spec`'s closures for `viewer` now.
    @MainActor
    public init(reading spec: WidgetIntentSpec, for viewer: WidgetCollaborator) {
        self.init(viewerId: viewer.id, primaryDevice: viewer.isPrimaryDevice,
                  enabled: spec.permits(viewer) && spec.isEnabled(for: viewer),
                  confirmed: spec.isConfirmed(for: viewer), title: spec.title(for: viewer))
    }
}

extension ExtensionPayload {
    /// `extension.viewers` (host to extension, 3.9.0): the people Work42 draws the session's buttons for (the Mac's person and
    /// each connected device's person). Sent when a session with a per-viewer extension widget is shown, and again when its
    /// members, roles or devices change. Replied to with `ExtensionEmpty`.
    nonisolated public struct Viewers: Codable, Sendable, Equatable {
        public var viewers: [WidgetCollaborator]
        public init(viewers: [WidgetCollaborator]) { self.viewers = viewers }
    }
}

// MARK: - Extension side

/// The token of the press an intent runs for, in scope for everything that intent does (and only while it runs).
/// `ExtensionChannel.sendRaw` stamps it on each call as `ExtensionCall.invocation`.
nonisolated final class ExtensionInvocation: @unchecked Sendable {
    @TaskLocal static var current: ExtensionInvocation?

    let id: UUID
    private let lock = NSLock()
    private var ended = false

    init(id: UUID) { self.id = id }

    /// The token while the press runs; nil once it ended, so a task the intent left behind stamps nothing.
    var liveId: UUID? { lock.withLock { ended ? nil : id } }

    func end() { lock.withLock { ended = true } }
}

/// The viewers Work42 sent for each session, observed so a change re-pushes the widgets' state at once.
@MainActor
@Observable
final class ExtensionSessionViewers {
    private var bySession: [String: [WidgetCollaborator]] = [:]

    func viewers(sessionId: String) -> [WidgetCollaborator]? { bySession[sessionId] }

    func set(_ viewers: [WidgetCollaborator]?, sessionId: String) { bySession[sessionId] = viewers }

    func removeAll() { bySession.removeAll() }
}

// MARK: - Host side

extension ExtensionHostServer {
    /// Starts a press: calls stamped with `id` from `widgetId` in `sessionId` run through `runAs` until `endInvocation`.
    /// `ExtensionHostLink.performIntent` calls both around the send; call them yourself only when you send the call another way.
    public func beginInvocation(_ id: UUID, sessionId: String, widgetId: String) {
        invocations[id] = InvocationOwner(sessionId: sessionId, widgetId: widgetId)
    }

    /// Ends a press: its token is never honoured again.
    public func endInvocation(_ id: UUID) {
        invocations.removeValue(forKey: id)
    }

    /// The number of presses running, for tests.
    public var liveInvocationCount: Int { invocations.count }

    /// Whether `token` is a press this server is running, issued for the widget and session `call` comes from. A background
    /// agent's call never is: it is not part of the press.
    func isLiveInvocation(_ token: UUID, for call: ExtensionCall) -> Bool {
        guard call.agent != true, let owner = invocations[token] else { return false }
        return owner.sessionId == call.sessionId && owner.widgetId == call.widgetId
    }
}

extension ExtensionHostLink {
    /// Sends `extension.performIntent` for a press by `intent.actor` (3.9.0), with a fresh one-time token: while the extension
    /// runs the intent, its calls carrying the token go through `server.runAs`; once this returns or throws, the token is dead.
    /// Pass `invocation` to know the token beforehand (to map it to the person who pressed in `runAs`).
    public func performIntent(_ intent: ExtensionPayload.PerformIntent, widgetId: String, sessionId: String,
                              invocation: UUID = UUID(), kind: ExtensionRequestKind = .ui) async throws {
        var intent = intent
        intent.invocation = invocation
        server.beginInvocation(invocation, sessionId: sessionId, widgetId: widgetId)
        defer { server.endInvocation(invocation) }
        _ = try await send(ExtensionCall.make(service: "extension", method: "performIntent", sessionId: sessionId,
                                              widgetId: widgetId, payload: intent), kind: kind)
    }

    /// Sends `extension.viewers` for `sessionId` (3.9.0). An extension built before 3.9.0 answers "not supported": its buttons
    /// are the same for everyone there, as before.
    public func sendViewers(_ viewers: [WidgetCollaborator], sessionId: String) async throws {
        _ = try await send(ExtensionCall.make(service: "extension", method: "viewers", sessionId: sessionId, widgetId: nil,
                                              payload: ExtensionPayload.Viewers(viewers: viewers)), kind: .work)
    }
}
