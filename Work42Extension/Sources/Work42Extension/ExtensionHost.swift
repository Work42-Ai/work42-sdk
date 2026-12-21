// ExtensionHost.swift — Work42's end of the wire to one extension process (SDK 3.2.0, host side).
//
// `ExtensionHostLink` is one connection: it sends Work42's requests (`extension.*`, recorded in the ledger, UI requests
// bounded by a deadline) and answers the extension's calls through `ExtensionHostServer`, which runs each one against the
// services Work42 built for that widget in that session: the same `SessionServices`, `WidgetBackgroundServices` and
// `SessionCreateContext` an in-process plugin is handed. Like the rest of the wire it is plain Swift; the app connects it to
// ExtensionKit's XPC connection, tests to an in-memory transport.

import Foundation
import Work42PluginKit

// MARK: - Server: the extension's calls

@MainActor
public final class ExtensionHostServer {

    /// A widget in a session, as its tile (`agent` false) or as its background agent (`agent` true). They are separate scopes:
    /// what the agent starts (a recording, a command) must outlive the tile leaving the screen.
    /// Internal (3.7.0), with `open(_:scope:recheck:_:)`, `scope(_:)` and `capabilities(_:)`, for the per-service files.
    struct Scope: Hashable { let sessionId: String; let widgetId: String; var agent = false }

    public let ledger: ExtensionRequestLedger
    /// Sends a stream item (or a stream's end) to the extension.
    public var push: (@MainActor (ExtensionStreamEvent) -> Void)?

    private var sessionServices: [Scope: SessionServices] = [:]
    /// What a headless tool call is answered with (3.5.0): the services Work42 attached for a session, and for the widget the
    /// tool belongs to (nil for a session type's tool), while calls run that have no tile. Counted, so two calls at once for
    /// the same session and owner share one lease and the first to finish does not take it from the second.
    private struct LeaseKey: Hashable { let sessionId: String; let widgetId: String? }
    private var toolLeases: [LeaseKey: (services: SessionServices, count: Int)] = [:]
    private var backgroundServices: [Scope: WidgetBackgroundServices] = [:]
    private var createContexts: [String: SessionCreateContext] = [:]
    private var streams: [UUID: Task<Void, Never>] = [:]
    /// Which widget scope opened a stream, for the streams that must end with it (a started command, 3.3.0).
    private var streamScopes: [UUID: Scope] = [:]
    /// The commands the extension started with `shell.start`, by the id of the stream carrying their output.
    private var shellProcesses: [UUID: WidgetShellProcess] = [:]
    /// The recordings the extension started with `audio.startRecording`, by the id of the stream carrying their levels (the
    /// id the extension knows the recording by).
    private var recordings: [UUID: AudioRecording] = [:]
    /// The services that answer `permissions`, `audio`, `speech` and `calendar` calls: Work42 sets it per link, because the
    /// plugin the link belongs to (and so what it declared) is known to Work42, not to the call. Without it those calls
    /// fail with a named error.
    public var capabilityProvider: (@MainActor (ExtensionCall) -> WidgetCapabilities)?
    /// The permission gate (3.6.0): asked, before the call runs, for every call whose `ExtensionCallName.rule(payload:)` is
    /// `requires`, with those requirements. Work42 sets it per link (to its permission broker) and throws, usually a
    /// `PluginPermissionError`, to refuse. Unset, every call that needs a permission is refused (the gate fails closed).
    public var authorizeCall: (@MainActor (ExtensionCall, [ExtensionCallRequirement]) async throws -> Void)?
    /// Asked before each item of a stream a `requires` call opened (recording levels, a live transcript, calendar changes, a
    /// started command's output) is sent (3.6.0): whether the plugin still holds those requirements, from what is stored
    /// and macOS's status, never asking anyone. nil means still allowed; an error (build it with
    /// `PluginPermissionError.deniedServiceError(permission:message:)`, which names any permission) ends the stream with it
    /// and stops the work (the recording, the command). Unset, streams are not re-checked.
    public var stillAllowed: (@MainActor (ExtensionCall, [ExtensionCallRequirement]) -> WidgetServiceError?)?
    /// Asked before `shell.run` and `shell.start` (3.5.0). No longer called: `authorizeCall` gates them (`run-commands`).
    @available(*, deprecated, message: "Work42 3.6.0 gates every call through authorizeCall")
    public var authorizeShell: (@MainActor (ExtensionCall) async throws -> Void)?
    /// Asked before a plugin's `tools.call` (3.5.0). No longer called: `authorizeCall` gates a `work42-terminal` tool
    /// (`run-commands`), and every other tool is open.
    @available(*, deprecated, message: "Work42 3.6.0 gates every call through authorizeCall")
    public var authorizeToolCall: (@MainActor (_ call: ExtensionCall, _ server: String, _ tool: String) async throws -> Void)?
    /// Told when an extension says something about one of its widgets that is not a service call (3.4.0): its live state
    /// (intents, header labels) changed, or a popover asked to close. Work42 sets it per link; unset, those calls are
    /// accepted and dropped.
    public var widgetEvents: (@MainActor (ExtensionWidgetEvent) -> Void)?
    /// Told when a running tool reports progress (3.5.0): the progress and the session it is for. Work42 sets it per link and
    /// passes it on to the agent that called the tool; unset, progress is accepted and dropped.
    public var toolProgress: (@MainActor (_ progress: ExtensionPayload.ToolProgress, _ sessionId: String?) -> Void)?
    /// Told where a scene's `BrowserSurface` is and what it shows (3.8.0, `scene.browserSpot`), so Work42 stacks that widget
    /// instance's browser over the scene at `spot.frame` (hidden when nil). The scene sends it on its own connection; Work42
    /// answers that connection with a server that sets this. Unset, spots are accepted and dropped.
    public var browserSpots: (@MainActor (_ spot: ExtensionPayload.BrowserSpot, _ widgetId: String, _ sessionId: String) -> Void)?
    /// Answers `comments.*` (3.9.0): a scene's document comments, mirrored with the session's store, and its selections for dictation.
    /// Work42 sets it per link, and on each scene's own server (`comments.presentSelection` and `clearSelection` come on the scene's
    /// connection, which says which window they are for). Unset, those calls fail with a named error.
    public var comments: (any ExtensionCommentHost)?
    /// Answers `collab.*` (3.9.0): this person's highlights in the plugin's widgets, and the others'. Work42 sets it per link; unset,
    /// those calls fail with a named error.
    public var collaboration: (any ExtensionCollaborationHost)?
    /// Runs a call the extension made while an intent pressed by someone runs (3.9.0): Work42 sets it per link and runs `body`
    /// as the person who pressed (inside `IntentCallerContext`), so per-person storage, `tools.call` and a nested
    /// `intents.execute` act as them. Called only for a call stamped with a token this server issued (`beginInvocation`) for a
    /// press still running, from that press's widget and session, and not from a background agent; every other call (an
    /// unknown, finished or foreign token) runs unwrapped, as the Mac's person. Unset: every call runs unwrapped.
    public var runAs: (@MainActor (_ invocation: UUID, _ call: ExtensionCall,
                                   _ body: () async -> ExtensionReply) async -> ExtensionReply)?
    /// The presses running now, by their token (3.9.0): the widget and session each was issued for.
    var invocations: [UUID: InvocationOwner] = [:]
    struct InvocationOwner: Equatable { let sessionId: String; let widgetId: String }

    public init(ledger: ExtensionRequestLedger) {
        self.ledger = ledger
    }

    // MARK: Which services answer

    /// The services widget `widgetId` was activated with in `sessionId`: what its scene, intents and link intents use.
    public func attach(_ services: SessionServices, widgetId: String, sessionId: String) {
        sessionServices[Scope(sessionId: sessionId, widgetId: widgetId)] = services
    }

    /// Attaches the services a tool call uses when the owner has no tile shown (3.5.0): an agent calls an MCP tool of a widget
    /// or session type that is not on screen, so the call is answered from these instead of from a tile's services. Call it
    /// before sending `extension.callTool` and `detachToolLease` when the call is over.
    public func attachToolLease(_ services: SessionServices, sessionId: String, widgetId: String?) {
        let key = LeaseKey(sessionId: sessionId, widgetId: widgetId)
        toolLeases[key] = (services, (toolLeases[key]?.count ?? 0) + 1)
    }

    /// Ends one hold on the lease; the last one removes it.
    public func detachToolLease(sessionId: String, widgetId: String?) {
        let key = LeaseKey(sessionId: sessionId, widgetId: widgetId)
        guard let lease = toolLeases[key] else { return }
        if lease.count <= 1 { toolLeases.removeValue(forKey: key) } else { toolLeases[key] = (lease.services, lease.count - 1) }
    }

    /// The number of tool leases held, for tests.
    public var toolLeaseCount: Int { toolLeases.count }

    /// The folder of the session `call` is for (the `worktreePath` its widget was activated with), or nil when the call names
    /// no session or none of its widgets is attached. A capability host resolves a recording's relative folder against it.
    public func sessionFolder(for call: ExtensionCall) -> String? {
        guard let sessionId = call.sessionId else { return nil }
        return sessionServices.first { $0.key.sessionId == sessionId }?.value.worktreePath
            ?? toolLeases.first { $0.key.sessionId == sessionId }?.value.services.worktreePath
    }

    public func detach(widgetId: String, sessionId: String) {
        let scope = Scope(sessionId: sessionId, widgetId: widgetId)
        sessionServices.removeValue(forKey: scope)
        endProcesses(in: scope)
    }

    /// The services widget `widgetId`'s background agent was started with in `sessionId`.
    public func attachBackground(_ services: WidgetBackgroundServices, widgetId: String, sessionId: String) {
        backgroundServices[Scope(sessionId: sessionId, widgetId: widgetId, agent: true)] = services
    }

    public func detachBackground(widgetId: String, sessionId: String) {
        let scope = Scope(sessionId: sessionId, widgetId: widgetId, agent: true)
        backgroundServices.removeValue(forKey: scope)
        endProcesses(in: scope)
    }

    /// The context a session hook runs with, for the length of the hook.
    public func attachCreateContext(_ context: SessionCreateContext) {
        createContexts[context.sessionId] = context
    }

    public func detachCreateContext(sessionId: String) {
        createContexts.removeValue(forKey: sessionId)
    }

    /// The connection is gone: every stream the extension had open stops.
    public func stopStreams() {
        // Cancelling a started command's stream stops the command (its cancellation handler calls `stop`).
        let tasks = Array(streams.values)
        streams.removeAll()
        streamScopes.removeAll()
        shellProcesses.removeAll()
        recordings.removeAll()
        capOrder.removeAll()
        capKeys.removeAll()
        throttles.removeAll()
        connectionEpoch += 1
        let waiting = parked.values.joined()
        parked.removeAll()
        for stream in waiting { stream.continuation.resume(returning: .cancelled) }
        Self.cancel(tasks)
    }

    /// Tasks past this many are cancelled off the main actor, a batch at a time. A plugin that floods subscriptions leaves
    /// hundreds of thousands, and cancelling them in one go on the main actor froze the app for seconds (WOR-1082).
    nonisolated static let inlineCancelLimit = 256

    nonisolated private static func cancel(_ tasks: [Task<Void, Never>]) {
        guard tasks.count > inlineCancelLimit else {
            for task in tasks { task.cancel() }
            return
        }
        Task.detached(priority: .utility) {
            var start = 0
            while start < tasks.count {
                for task in tasks[start..<min(start + inlineCancelLimit, tasks.count)] { task.cancel() }
                start += inlineCancelLimit
                await Task.yield()
            }
        }
    }

    public var openStreamCount: Int { streams.count }

    // MARK: Subscription cap

    /// How many live subscriptions of one kind (`browser.tabs`, `files.watch`, ...) one widget instance may hold. A widget reads a
    /// stream once and keeps it; a plugin that makes hundreds is looping, and the oldest is ended to make room (WOR-1082).
    ///
    /// The cap, its counters and its report are `@_spi(Telemetry)`: Work42 reads them, they are not part of the plugin SDK.
    @_spi(Telemetry) public var subscriptionCap = 16

    /// Subscriptions ended because a widget went over `subscriptionCap`, since this server was made: telemetry reads it.
    @_spi(Telemetry) public private(set) var subscriptionCapHits = 0

    /// Streams open now (all kinds), for telemetry.
    @_spi(Telemetry) public var liveSubscriptionCount: Int { streams.count }

    /// What one widget's subscriptions of one kind have done, to name the call pattern that floods (WOR-1082). Identifiers only: the
    /// widget, the session and the kind of stream (`browser.tabs`, `files.watch`, ...), never anything a stream carried.
    @_spi(Telemetry) public struct SubscriptionReport: Sendable, Equatable {
        public let widgetId: String
        public let sessionId: String
        public let kind: String
        /// Subscriptions opened per second over the last `statsWindow`.
        public let opensPerSecond: Double
        /// Subscriptions opened, ever.
        public let opened: Int
        /// Ended by the extension's `stream.cancel` after they were open (a reader that read, then stopped).
        public let cancelledByConsumer: Int
        /// Cancelled before they were open: the reader stopped before its subscription arrived (the subscription was refused).
        public let cancelledBeforeOpen: Int
        /// Ended by the cap to make room.
        public let evicted: Int
        /// Opens held back by the throttle, and opens it refused (after holding them back too).
        public let delayed: Int
        public let refused: Int
        public let live: Int
    }

    /// The backoff applied to a widget's opens once it is over its cap (or opens in a burst). Each widget and kind gets its own copy.
    @_spi(Telemetry) public var subscriptionThrottle = SubscriptionThrottle()

    /// Told when a widget went over the cap (at most once a minute per widget and kind, to keep a flood out of the log). Work42 sets
    /// it to log (with the plugin's name, which it knows and this does not) and count.
    @_spi(Telemetry) public var subscriptionCapHit: (@MainActor (SubscriptionReport) -> Void)?

    /// The window `SubscriptionReport.opensPerSecond` is measured over.
    static let statsWindow: Duration = .seconds(10)

    private struct CapKey: Hashable { let scope: Scope; let kind: String }
    private struct Stats {
        var opened = 0, cancelledByConsumer = 0, cancelledBeforeOpen = 0, evicted = 0, delayed = 0, refused = 0
        var recent: [ContinuousClock.Instant] = []
    }
    private var throttles: [CapKey: SubscriptionThrottle] = [:]
    /// Bumped when the connection is lost, so an open that was held back by the throttle does not start on a dead one.
    private var connectionEpoch = 0
    private var capOrder: [CapKey: [UUID]] = [:]
    private var capKeys: [UUID: CapKey] = [:]
    private var lastCapReport: [CapKey: ContinuousClock.Instant] = [:]
    private var stats: [CapKey: Stats] = [:]
    /// Streams the extension cancelled before they opened (a `stream.cancel` that overtook its subscription), oldest first.
    private var cancelledEarly: [UUID] = []
    private var cancelledEarlySet: Set<UUID> = []

    private func report(_ key: CapKey) -> SubscriptionReport {
        let now = ContinuousClock.now
        var current = stats[key] ?? Stats()
        current.recent.removeAll { now - $0 > Self.statsWindow }
        stats[key] = current
        let seconds = Double(Self.statsWindow.components.seconds)
        return SubscriptionReport(
            widgetId: key.scope.widgetId, sessionId: key.scope.sessionId, kind: key.kind,
            opensPerSecond: Double(current.recent.count) / seconds, opened: current.opened,
            cancelledByConsumer: current.cancelledByConsumer, cancelledBeforeOpen: current.cancelledBeforeOpen,
            evicted: current.evicted, delayed: current.delayed, refused: current.refused, live: capOrder[key]?.count ?? 0)
    }

    /// The widgets with the most subscriptions opened, busiest first: what telemetry attaches to an incident.
    @_spi(Telemetry) public func subscriptionReports(limit: Int = 5) -> [SubscriptionReport] {
        stats.keys.map(report).sorted { $0.opened > $1.opened }.prefix(limit).map { $0 }
    }

    /// The widgets and kinds the cap or the throttle had to step in for, the most hits first: who floods.
    @_spi(Telemetry) public func floodReports(limit: Int = 8) -> [SubscriptionReport] {
        func hits(_ report: SubscriptionReport) -> Int { report.evicted + report.delayed + report.refused }
        return stats.compactMap { key, value -> SubscriptionReport? in
            value.evicted + value.delayed + value.refused > 0 ? report(key) : nil
        }.sorted { hits($0) > hits($1) }.prefix(limit).map { $0 }
    }

    /// The throttle in front of every stream a widget may open as often as it likes. Call it before building anything for the
    /// stream: past the cap (or in a burst) it holds the reply back, so a plugin that resubscribes the moment a stream finishes
    /// is slowed to the rate of the backoff, and it throws once too many opens already wait. Returns false when the extension
    /// cancelled the stream before it opened (nothing to open).
    func admitStream(_ call: ExtensionCall, _ streamId: UUID) async throws -> Bool {
        if refusedAsCancelled(call, streamId) { return false }
        switch await parkUntilShown(call, streamId) {
        case .shown: break
        case .cancelled: return false
        case .evicted:
            throw WidgetServiceError(
                message: "\(call.name): too many subscriptions are waiting for this widget to be shown (\(max(parkLimit, 1)) at most)",
                suggestion: "open the stream once and keep reading it; its widget is not shown yet")
        }
        if refusedAsCancelled(call, streamId) { return false }
        let widgetScope = scope(call) ?? Scope(sessionId: call.sessionId ?? "-", widgetId: call.widgetId ?? "-")
        let key = CapKey(scope: widgetScope, kind: call.name)
        let now = ContinuousClock.now
        let epoch = connectionEpoch
        let window = subscriptionThrottle.burstWindow
        let recentOpens = stats[key]?.recent.reduce(0) { now - $1 <= window ? $0 + 1 : $0 } ?? 0
        var throttle = throttles[key] ?? subscriptionThrottle
        // Settings follow the server's template, the run state stays with the key.
        throttle.baseDelay = subscriptionThrottle.baseDelay
        throttle.maxDelay = subscriptionThrottle.maxDelay
        throttle.resetAfter = subscriptionThrottle.resetAfter
        throttle.burstLimit = subscriptionThrottle.burstLimit
        throttle.burstWindow = window
        throttle.maxPending = subscriptionThrottle.maxPending
        let verdict = throttle.admit(overCap: (capOrder[key]?.count ?? 0) >= max(subscriptionCap, 1), recentOpens: recentOpens, now: now)
        throttles[key] = throttle
        switch verdict {
        case .open:
            return true
        case .wait(let delay):
            stats[key, default: Stats()].delayed += 1
            defer { throttles[key]?.finish() }
            try await Task.sleep(for: delay)
            return epoch == connectionEpoch && !refusedAsCancelled(call, streamId)
        case .refuse(let delay):
            stats[key, default: Stats()].refused += 1
            try await Task.sleep(for: delay)
            if refusedAsCancelled(call, streamId) { return false }
            throw WidgetServiceError(
                message: "\(call.name): too many subscriptions from this widget (\(max(subscriptionCap, 1)) at most, and opens are being slowed down)",
                suggestion: "open the stream once and keep reading it; do not subscribe again each time it finishes, and wait before retrying")
        }
    }

    // MARK: Parked subscriptions

    /// Whether the tile of `widgetId` is shown in `sessionId` (a view is mounted on it). Work42 sets it per link. A tile's
    /// `browser.tabs` and `browser.events` subscription for a widget that is not shown is not served: its reply is held back, with
    /// no timer and no polling, until `widgetShownChanged` says the widget is shown, the extension cancels the stream, or the
    /// connection ends (WOR-1082: a plugin re-opening them for a widget nobody had open cost the app wake-ups all day). Unset, or for a
    /// background agent's call, every subscription is served at once.
    public var widgetIsShown: (@MainActor (_ sessionId: String, _ widgetId: String) -> Bool)?

    /// How many subscriptions of one kind may wait for one widget to be shown; past it the oldest is refused with an error.
    public var parkLimit = 16

    /// The calls a widget that is not shown is not served for.
    private static let parkedKinds: Set<ExtensionCallName> = [.browserTabs, .browserEvents]

    private enum ParkVerdict { case shown, cancelled, evicted }
    private struct ParkedStream { let streamId: UUID; let continuation: CheckedContinuation<ParkVerdict, Never> }
    private var parked: [Scope: [ParkedStream]] = [:]

    /// Subscriptions waiting for their widget to be shown, for tests and telemetry.
    @_spi(Telemetry) public var parkedStreamCount: Int { parked.values.reduce(0) { $0 + $1.count } }

    /// Widget `widgetId` in `sessionId` was mounted (or unmounted): the subscriptions waiting for it go on if it is shown now.
    public func widgetShownChanged(widgetId: String, sessionId: String) {
        let scope = Scope(sessionId: sessionId, widgetId: widgetId)
        guard let waiting = parked[scope], widgetIsShown?(sessionId, widgetId) ?? true else { return }
        parked[scope] = nil
        for stream in waiting { stream.continuation.resume(returning: .shown) }
    }

    private func parkUntilShown(_ call: ExtensionCall, _ streamId: UUID) async -> ParkVerdict {
        guard call.agent != true, let name = ExtensionCallName(rawValue: call.name), Self.parkedKinds.contains(name),
              let widgetIsShown, let scope = scope(call), !widgetIsShown(scope.sessionId, scope.widgetId) else { return .shown }
        ExtensionLog.host.info("stream-parked stream=\(ExtensionLog.short(streamId), privacy: .public) kind=\(call.name, privacy: .public) widget=\(scope.widgetId, privacy: .public)")
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: .cancelled); return }
                var waiting = parked[scope] ?? []
                while waiting.count >= max(parkLimit, 1) { waiting.removeFirst().continuation.resume(returning: .evicted) }
                waiting.append(ParkedStream(streamId: streamId, continuation: continuation))
                parked[scope] = waiting
            }
        } onCancel: {
            Task { @MainActor in _ = self.unpark(streamId) }
        }
    }

    /// Releases the parked subscription `streamId` as cancelled; false when none waits under that id.
    private func unpark(_ streamId: UUID) -> Bool {
        for (scope, waiting) in parked {
            guard let index = waiting.firstIndex(where: { $0.streamId == streamId }) else { continue }
            var rest = waiting
            let stream = rest.remove(at: index)
            parked[scope] = rest.isEmpty ? nil : rest
            stream.continuation.resume(returning: .cancelled)
            return true
        }
        return false
    }

    /// Whether the extension already cancelled `streamId` (its `stream.cancel` overtook this subscription): then nobody will ever cancel
    /// it again, so it is refused, before anything is built for it, and counted.
    func refusedAsCancelled(_ call: ExtensionCall, _ streamId: UUID) -> Bool {
        guard cancelledEarlySet.remove(streamId) != nil else { return false }
        cancelledEarly.removeAll { $0 == streamId }
        let widgetScope = scope(call) ?? Scope(sessionId: call.sessionId ?? "-", widgetId: call.widgetId ?? "-")
        stats[CapKey(scope: widgetScope, kind: call.name), default: Stats()].cancelledBeforeOpen += 1
        ExtensionLog.host.info("stream-refused stream=\(ExtensionLog.short(streamId), privacy: .public) kind=\(call.name, privacy: .public) reason=cancelled-before-open")
        return true
    }

    /// A `stream.cancel` arrived for `streamId`: counted for its widget if it was open, remembered if it was not (it may be on its way).
    func noteCancel(_ streamId: UUID) {
        if unpark(streamId) { return }
        if let key = capKeys[streamId] {
            stats[key, default: Stats()].cancelledByConsumer += 1
        } else if streams[streamId] == nil, cancelledEarlySet.insert(streamId).inserted {
            cancelledEarly.append(streamId)
            if cancelledEarly.count > 1_024 { cancelledEarlySet.remove(cancelledEarly.removeFirst()) }
        }
    }

    /// `open`, for a stream any widget may open as often as it likes: a stream of `call.name` past `subscriptionCap` for that widget
    /// ends the oldest one (its consumer sees the stream finish) before this one starts.
    func openCapped(_ call: ExtensionCall, _ streamId: UUID,
                    _ body: @escaping @MainActor (_ yield: @MainActor (Data?) -> Void) async throws -> Void) {
        let widgetScope = scope(call) ?? Scope(sessionId: call.sessionId ?? "-", widgetId: call.widgetId ?? "-")
        let key = CapKey(scope: widgetScope, kind: call.name)
        var order = capOrder[key] ?? []
        order.removeAll { $0 == streamId }
        var evicted = 0
        while order.count >= max(subscriptionCap, 1) {
            let oldest = order.removeFirst()
            capKeys.removeValue(forKey: oldest)
            closeStream(oldest, notify: true)
            evicted += 1
        }
        order.append(streamId)
        capOrder[key] = order
        capKeys[streamId] = key
        let now = ContinuousClock.now
        stats[key, default: Stats()].opened += 1
        stats[key, default: Stats()].recent.append(now)
        if (stats[key]?.recent.count ?? 0) > 4_096 { stats[key]?.recent.removeFirst(2_048) }
        if evicted > 0 {
            subscriptionCapHits += evicted
            stats[key, default: Stats()].evicted += evicted
            if lastCapReport[key].map({ now - $0 >= .seconds(60) }) ?? true {
                lastCapReport[key] = now
                let summary = report(key)
                ExtensionLog.host.error("subscription-cap widget=\(widgetScope.widgetId, privacy: .public) session=\(widgetScope.sessionId, privacy: .public) kind=\(call.name, privacy: .public) cap=\(self.subscriptionCap, privacy: .public) opensPerSecond=\(summary.opensPerSecond, privacy: .public) opened=\(summary.opened, privacy: .public) cancelledByConsumer=\(summary.cancelledByConsumer, privacy: .public) cancelledBeforeOpen=\(summary.cancelledBeforeOpen, privacy: .public) evicted=\(summary.evicted, privacy: .public)")
                subscriptionCapHit?(summary)
            }
        }
        open(streamId, body)
    }

    private func forgetCap(_ streamId: UUID) {
        guard let key = capKeys.removeValue(forKey: streamId) else { return }
        capOrder[key]?.removeAll { $0 == streamId }
        if capOrder[key]?.isEmpty == true { capOrder[key] = nil }
    }

    /// The number of commands started by `shell.start` that are still running, for tests.
    public var runningProcessCount: Int { shellProcesses.count }

    /// The number of recordings started by `audio.startRecording` that are still running, for tests.
    public var runningRecordingCount: Int { recordings.count }

    /// A widget's scope ended: every command it started is stopped, and the extension is told their streams are over.
    private func endProcesses(in scope: Scope) {
        for (streamId, owner) in streamScopes where owner == scope { closeStream(streamId, notify: true) }
    }

    /// Cancels stream `streamId` (which stops a command it carries) and forgets it; `notify` also tells the extension.
    private func closeStream(_ streamId: UUID, notify: Bool) {
        ExtensionLog.host.info("stream-cancel stream=\(ExtensionLog.short(streamId), privacy: .public) notify=\(notify, privacy: .public) known=\(self.streams[streamId] != nil, privacy: .public)")
        streams.removeValue(forKey: streamId)?.cancel()
        forgetCap(streamId)
        streamScopes.removeValue(forKey: streamId)
        shellProcesses.removeValue(forKey: streamId)
        recordings.removeValue(forKey: streamId)
        if notify { push?(ExtensionStreamEvent(streamId: streamId, finished: true)) }
    }

    // MARK: Answering

    public func handle(encoded: Data) async -> Data {
        let reply: ExtensionReply
        do {
            reply = await handle(try ExtensionJSON.decode(ExtensionCall.self, from: encoded))
        } catch {
            reply = .failure(error)
        }
        return (try? ExtensionJSON.encode(reply)) ?? Data("{}".utf8)
    }

    public func handle(_ call: ExtensionCall) async -> ExtensionReply {
        // A call made for a press this server is running runs as the person who pressed; any other token is ignored.
        if let token = call.invocation, let runAs, isLiveInvocation(token, for: call) {
            return await runAs(token, call) { await self.answer(call) }
        }
        return await answer(call)
    }

    private func answer(_ call: ExtensionCall) async -> ExtensionReply {
        // A name with no rule never runs: nothing says what it would need.
        guard let name = ExtensionCallName(rawValue: call.name) else {
            ExtensionLog.host.error("call-refused name=\(call.name, privacy: .public) reason=unknown")
            return .failure(WidgetServiceError(
                message: "unknown call \(call.name)",
                suggestion: "update Work42 or rebuild the plugin so both use the same SDK version"))
        }
        let tracked = ExtensionCall.nonIdempotentMethods.contains(call.name)
        if tracked {
            guard call.requestId != nil else {
                return .failure(WidgetServiceError(message: "\(call.name) needs a requestId",
                                                   suggestion: "send it through the SDK's service proxies"))
            }
            // A request id seen before already ran (or was interrupted while running): never run it a second time.
            guard ledger.begin(call) else {
                return .failure(WidgetServiceError(
                    message: "\(call.name) request \(call.requestId?.uuidString ?? "") was already received; it is never run twice",
                    suggestion: "send a new request to run it again"))
            }
        }
        defer { if tracked, let id = call.requestId { ledger.finish(id) } }
        do {
            // The gate: every requirement is checked once, here, before any service sees the call.
            var needs: [ExtensionCallRequirement] = []
            if case .requires(let requirements) = try name.rule(payload: call.payload) {
                needs = requirements
                guard let authorizeCall else {
                    ExtensionLog.host.error("call-refused name=\(call.name, privacy: .public) reason=no-gate")
                    throw WidgetServiceError(
                        message: "\(call.name) needs a permission and this Work42 link has no permission gate",
                        suggestion: "Work42 sets ExtensionHostServer.authorizeCall for every plugin link")
                }
                try await authorizeCall(call, needs)
            }
            return try await dispatch(name, call, needs: needs)
        } catch let error as PluginPermissionError {
            // Crosses the wire as a prefixed `WidgetServiceError`, and the proxy makes it a `PluginPermissionError` again.
            return .failure(error.serviceError)
        } catch {
            return .failure(error)
        }
    }

    // swiftlint:disable:next cyclomatic_complexity function_body_length
    /// Runs `call` against the services Work42 attached. `needs` is what the gate checked; a stream the call opens asks
    /// `stillAllowed` for them again before each item.
    private func dispatch(_ name: ExtensionCallName, _ call: ExtensionCall,
                          needs: [ExtensionCallRequirement]) async throws -> ExtensionReply {
        func args<T: Decodable>(_ type: T.Type) throws -> T { try ExtensionJSON.decode(type, from: call.payload) }
        let empty = try ExtensionReply.success(ExtensionEmpty())
        let recheck = needs.isEmpty ? nil : Recheck(call: call, needs: needs)

        switch name {
        // composer
        case .composerInsert:
            try await session(call).composer.insert(text: try args(ExtensionPayload.Text.self).text)
            return empty
        case .composerAttach:
            let a = try args(ExtensionPayload.Attach.self)
            try await session(call).composer.attach(sourceLabel: a.sourceLabel, excerpt: a.excerpt, body: a.body)
            return empty
        case .composerPresentCommentableSelection:
            let a = try args(ExtensionPayload.Selection.self)
            try await session(call).composer.presentCommentableSelection(sourceLabel: a.sourceLabel, excerpt: a.excerpt)
            return empty
        case .composerClearCommentableSelection:
            try await session(call).composer.clearCommentableSelection()
            return empty

        // shell, intents
        case .shellRun:
            let a = try args(ExtensionPayload.Command.self)
            let service = try shell(call)
            if let seconds = a.timeoutSeconds {
                return try .success(try await service.run(command: a.command, timeout: .seconds(seconds)))
            }
            return try .success(try await service.run(command: a.command))
        case .shellStart:
            // The stream carries the command's lines and ends after `.exited`; a refusal throws here, to the caller.
            let sub = try args(ExtensionSubscription<ExtensionPayload.Command>.self)
            let process = try await shell(call).start(command: sub.arguments.command)
            shellProcesses[sub.streamId] = process
            open(sub.streamId, scope: scope(call), recheck: recheck) { yield in
                await withTaskCancellationHandler {
                    for await line in process.output { yield(try? ExtensionJSON.encode(line)) }
                } onCancel: {
                    Task { await process.stop() }
                }
            }
            return empty
        case .shellStop:
            // Ends the command; its stream still delivers `.exited` and finishes by itself.
            await shellProcesses[try args(ExtensionPayload.StreamRef.self).streamId]?.stop()
            return empty
        case .intentsExecute:
            let a = try args(ExtensionPayload.Intent.self)
            try await session(call).intents.execute(id: a.id, params: a.params)
            return empty

        // storage
        case .storageGet:
            let a = try args(ExtensionPayload.NamespacedKey.self)
            return try .success(ExtensionPayload.OptionalValue(value: try await storage(call).get(namespace: a.namespace, key: a.key)))
        case .storageList:
            return try .success(try await storage(call).list(namespace: try args(ExtensionPayload.Namespace.self).namespace))
        case .storageSet:
            let a = try args(ExtensionPayload.KeyValue.self)
            try await storage(call).set(key: a.key, value: a.value)
            return empty
        case .storageDelete:
            try await storage(call).delete(key: try args(ExtensionPayload.Key.self).key)
            return empty
        case .storagePerson:
            let key = try args(ExtensionPayload.Key.self).key
            return try .success(ExtensionPayload.OptionalValue(value: try await storage(call).person(key: key)))
        case .storageSetPerson:
            let a = try args(ExtensionPayload.KeyValue.self)
            try await storage(call).setPerson(key: a.key, value: a.value)
            return empty
        case .storageDeletePerson:
            try await storage(call).deletePerson(key: try args(ExtensionPayload.Key.self).key)
            return empty
        case .storagePeople:
            return try .success(try await storage(call).people(key: try args(ExtensionPayload.Key.self).key))

        // a widget's live state and popovers (3.4.0)
        case .widgetState:
            let state = try args(ExtensionPayload.WidgetState.self)
            if let sessionId = call.sessionId, let widgetId = call.widgetId {
                widgetEvents?(.state(widgetId: widgetId, sessionId: sessionId, agent: call.agent == true, state))
            }
            return empty
        case .widgetDismissPopover:
            let closed = try args(ExtensionPayload.PopoverClosed.self)
            if let sessionId = call.sessionId, let widgetId = call.widgetId {
                widgetEvents?(.dismissPopover(widgetId: widgetId, sessionId: sessionId, intent: closed.intent))
            }
            return empty
        case .toolProgress:
            toolProgress?(try args(ExtensionPayload.ToolProgress.self), call.sessionId)
            return empty

        // pill
        case .pillPresent:
            let a = try args(ExtensionPayload.Pill.self)
            try await pill(call).present(widgetId: a.widgetId, sessionId: a.sessionId ?? call.sessionId ?? "")
            return empty
        case .pillDismiss:
            try await pill(call).dismiss(widgetId: try args(ExtensionPayload.Pill.self).widgetId)
            return empty
        case .pillIsPresented:
            let a = try args(ExtensionPayload.Pill.self)
            return try .success(ExtensionPayload.Flag(value: try await pill(call).isPresented(widgetId: a.widgetId)))

        // tools
        case .toolsListTools:
            return try .success(try await tools(call).listTools())
        case .toolsCall:
            let a = try args(ExtensionPayload.ToolCall.self)
            return try .success(try await tools(call).call(server: a.server, tool: a.tool, arguments: a.arguments,
                                                           session: a.session))

        // files
        case .filesRead:
            let path = try args(ExtensionPayload.Path.self).path
            try WidgetFilePath.validate(path)
            return try .success(ExtensionPayload.Bytes(data: try await files(call).read(path)))
        case .filesList:
            let path = try args(ExtensionPayload.Path.self).path
            try WidgetFilePath.validate(path)
            return try .success(try await files(call).list(path))
        case .filesWrite:
            let a = try args(ExtensionPayload.FileWrite.self)
            try WidgetFilePath.validate(a.path)
            try await files(call).write(a.path, data: a.data)
            return empty
        case .filesRemove:
            let path = try args(ExtensionPayload.Path.self).path
            try WidgetFilePath.validate(path)
            try await files(call).remove(path)
            return empty
        case .filesWatch:
            let sub = try args(ExtensionSubscription<ExtensionPayload.Path>.self)
            try WidgetFilePath.validate(sub.arguments.path)
            guard try await admitStream(call, sub.streamId) else { return empty }
            let source = try files(call).watch(sub.arguments.path)
            openCapped(call, sub.streamId) { yield in for await _ in source { yield(try? ExtensionJSON.encode(ExtensionEmpty())) } }
            return empty

        // account, collaboration, activity
        case .accountCurrentUser:
            let user = await WidgetAccountRegistry.service?.currentUser()
            return try .success(ExtensionPayload.OptionalAccountUser(user: user.map {
                ExtensionPayload.AccountUser(displayName: $0.displayName, email: $0.email, photoURL: $0.photoURL)
            }))
        case .collaborationMembers:
            return try .success(try await session(call).collaboration.members())
        case .collaborationReport:
            try await session(call).collaboration.report(try args(ExtensionPayload.CursorReport.self).cursor)
            return empty
        case .collaborationCursors:
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            guard try await admitStream(call, sub.streamId) else { return empty }
            let source = try session(call).collaboration.cursors()
            openCapped(call, sub.streamId) { yield in for await cursors in source { yield(try? ExtensionJSON.encode(cursors)) } }
            return empty
        case .activityPing:
            guard let background = background(call) else { throw unavailable(call, "a background agent") }
            await background.activity.ping()
            return empty

        // host streams
        case .streamsSubscribe:
            let sub = try args(ExtensionSubscription<ExtensionPayload.HostStream>.self)
            guard try await admitStream(call, sub.streamId) else { return empty }
            guard let service = WidgetStreamRegistry.service else {
                throw WidgetServiceError(message: "host streams are not available here", suggestion: nil)
            }
            let source = service.subscribe(session: sub.arguments.session, widget: sub.arguments.widget,
                                           stream: sub.arguments.stream)
            openCapped(call, sub.streamId) { yield in
                for await data in source { yield(try? ExtensionJSON.encode(ExtensionPayload.Bytes(data: data))) }
            }
            return empty

        // browser
        case .browserSetTabs:
            try await session(call).browser.setTabs(try args(ExtensionPayload.Tabs.self).tabs)
            return empty
        case .browserSelectTab:
            try await session(call).browser.selectTab(try args(ExtensionPayload.TabId.self).id)
            return empty
        case .browserUpdateTab:
            let a = try args(ExtensionPayload.TabUpdate.self)
            try await session(call).browser.updateTab(a.id, title: a.title, url: a.url, icon: a.icon)
            return empty
        case .browserTabs:
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            guard try await admitStream(call, sub.streamId) else { return empty }
            let source = try session(call).browser.tabs
            openCapped(call, sub.streamId) { yield in for await state in source { yield(try? ExtensionJSON.encode(state)) } }
            return empty
        case .browserEvents:
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            guard try await admitStream(call, sub.streamId) else { return empty }
            let source = try session(call).browser.events
            openCapped(call, sub.streamId) { yield in for await event in source { yield(try? ExtensionJSON.encode(event)) } }
            return empty
        case .sceneBrowserSpot:
            let spot = try args(ExtensionPayload.BrowserSpot.self)
            guard let sessionId = call.sessionId, let widgetId = call.widgetId else {
                throw WidgetServiceError(message: "scene.browserSpot needs a widgetId and a sessionId",
                                         suggestion: "send it on the scene's connection, after scene.attach")
            }
            browserSpots?(spot, widgetId, sessionId)
            return empty

        // comments, dictation and shared highlights across the boundary (3.9.0)
        case .commentsAppend:
            try await commentHost(call).append(try args(ExtensionPayload.CommentAppend.self).comment, for: call)
            return empty
        case .commentsRemove:
            try await commentHost(call).remove(id: try args(ExtensionPayload.CommentId.self).id, for: call)
            return empty
        case .commentsUpdate:
            let a = try args(ExtensionPayload.CommentUpdate.self)
            try await commentHost(call).update(id: a.id, body: a.body, for: call)
            return empty
        case .commentsClear:
            try await commentHost(call).clear(ids: try args(ExtensionPayload.CommentIds.self).ids, for: call)
            return empty
        case .commentsWatch:
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            let source = try commentHost(call).watch(for: call)
            open(sub.streamId) { yield in for await snapshot in source { yield(try? ExtensionJSON.encode(snapshot)) } }
            return empty
        case .commentsPresentSelection:
            try await commentHost(call).presentSelection(try args(ExtensionPayload.SelectionPresent.self), for: call)
            return empty
        case .commentsClearSelection:
            try await commentHost(call).clearSelection(token: try args(ExtensionPayload.SelectionToken.self).token, for: call)
            return empty
        case .collabReport:
            try await collaborationHost(call).report(try args(ExtensionPayload.CollabReport.self), for: call)
            return empty
        case .collabWatch:
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            let source = try collaborationHost(call).watch(for: call)
            open(sub.streamId) { yield in for await selections in source { yield(try? ExtensionJSON.encode(selections)) } }
            return empty

        // permissions, audio, speech, calendar (3.3.0)
        case .permissionsStatus:
            let permission = try args(ExtensionPayload.PermissionArg.self).permission
            return try .success(ExtensionPayload.PermissionState(status: try await capabilities(call).permissions.status(permission)))
        case .permissionsRequest:
            let permission = try args(ExtensionPayload.PermissionArg.self).permission
            return try .success(ExtensionPayload.PermissionState(status: try await capabilities(call).permissions.request(permission)))
        case .audioStartRecording:
            // A refusal (not declared, not granted) throws here, to the caller; the stream then carries the levels.
            let sub = try args(ExtensionSubscription<ExtensionPayload.AudioStart>.self)
            let recording = try await capabilities(call).audio.startRecording(sub.arguments.request)
            recordings[sub.streamId] = recording
            ExtensionLog.host.info("audio-recording-started stream=\(ExtensionLog.short(sub.streamId), privacy: .public) recording=\(ExtensionLog.short(recording.id), privacy: .public)")
            open(sub.streamId, scope: scope(call), recheck: recheck) { yield in
                await withTaskCancellationHandler {
                    for await levels in recording.levels { yield(try? ExtensionJSON.encode(levels)) }
                } onCancel: {
                    // The widget's scope ended, the consumer stopped reading or the connection closed: the files so far stay.
                    Task { _ = try? await recording.stop() }
                }
            }
            return empty
        case .audioStop:
            let id = try args(ExtensionPayload.StreamRef.self).streamId
            guard let recording = recordings.removeValue(forKey: id) else {
                throw WidgetServiceError(message: "no recording \(id.uuidString) is running", suggestion: nil)
            }
            return try .success(ExtensionPayload.AudioStopped(files: try await recording.stop()))
        case .audioInputDevices:
            return try .success(ExtensionPayload.InputDevices(devices: try await capabilities(call).audio.inputDevices()))
        case .audioInputDeviceChanges:
            // Open (3.6.0): macOS does not protect the device list. A throw (host lacks it) ends the stream before its first list.
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            let source = try capabilities(call).audio.inputDeviceChanges()
            open(sub.streamId, scope: scope(call)) { yield in for try await devices in source { yield(try ExtensionJSON.encode(devices)) } }
            return empty
        case .microphoneActivityWatch:
            let sub = try args(ExtensionSubscription<ExtensionPayload.MicrophoneWatch>.self)
            let source = try capabilities(call).microphoneActivity.microphoneActivity(bundleIds: sub.arguments.bundleIds)
            open(sub.streamId, scope: scope(call)) { yield in for try await event in source { yield(try ExtensionJSON.encode(event)) } }
            return empty
        case .speechTranscribe:
            let a = try args(ExtensionPayload.Transcribe.self)
            let locale = a.locale.map { Locale(identifier: $0) }
            return try .success(ExtensionPayload.Segments(segments: try await capabilities(call).speech.transcribe(file: a.file, locale: locale)))
        case .speechLiveTranscript:
            // The extension names the recording by the id it has (the levels stream's id); the host's own id is the recording's.
            let sub = try args(ExtensionSubscription<ExtensionPayload.LiveTranscript>.self)
            guard let recording = recordings[sub.arguments.recording] else {
                throw WidgetServiceError(message: "no recording \(sub.arguments.recording.uuidString) is running", suggestion: nil)
            }
            let speech = try capabilities(call).speech
            ExtensionLog.host.info("speech-live-subscribe stream=\(ExtensionLog.short(sub.streamId), privacy: .public) recording=\(ExtensionLog.short(recording.id), privacy: .public) partial=\(sub.arguments.partialResults == true, privacy: .public)")
            let source = sub.arguments.partialResults == true
                ? speech.liveTranscript(of: recording.id, partialResults: true)
                : speech.liveTranscript(of: recording.id)
            open(sub.streamId, recheck: recheck) { yield in
                // A throw (permission refused, no speech model, analyzer failure) ends the stream with that error.
                for try await segment in source { yield(try ExtensionJSON.encode(segment)) }
            }
            return empty
        case .calendarEvents:
            let a = try args(ExtensionPayload.DateRange.self)
            return try .success(ExtensionPayload.Events(events: try await capabilities(call).calendar.events(from: a.from, to: a.to)))
        case .calendarChanges:
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            let source = try capabilities(call).calendar.changes()
            open(sub.streamId, recheck: recheck) { yield in for await _ in source { yield(try? ExtensionJSON.encode(ExtensionEmpty())) } }
            return empty

        // disk read and automation (3.5.0)
        case .diskReadStat:
            let path = try args(ExtensionPayload.Path.self).path
            return try .success(try await capabilities(call).diskRead.stat(path: path))
        case .diskReadList:
            let a = try args(ExtensionPayload.DiskList.self)
            return try .success(try await capabilities(call).diskRead.list(path: a.path, cursor: a.cursor, limit: a.limit))
        case .diskReadRead:
            let a = try args(ExtensionPayload.DiskRead.self)
            return try .success(try await capabilities(call).diskRead.read(path: a.path, offset: a.offset, length: a.length))
        case .automationSend:
            let request = try args(AppleEventRequest.self)
            return try .success(try await capabilities(call).automation.send(request))

        // native macOS services (3.7.0): each service's calls are answered in its own file (Extension<Name>.swift)
        case .contactsSearch, .contactsGet, .contactsMe, .contactsChanges:
            return try await dispatchContacts(name, call, recheck: recheck)
        case .remindersLists, .remindersList, .remindersAdd, .remindersUpdate, .remindersComplete, .remindersDelete,
             .remindersChanges:
            return try await dispatchReminders(name, call, recheck: recheck)
        case .cameraDevices, .cameraCapturePhoto, .cameraScanCodes:
            return try await dispatchCamera(name, call, recheck: recheck)
        case .photosAccessLevel, .photosAlbums, .photosAssets, .photosThumbnail, .photosExport,
             .pickerPickPhotos, .pickerPickFiles:
            return try await dispatchPhotos(name, call, recheck: recheck)
        case .locationCurrent:
            return try await dispatchLocation(name, call, recheck: recheck)
        case .bluetoothState, .bluetoothScan:
            return try await dispatchBluetooth(name, call, recheck: recheck)
        case .mediaLibraryPlaylists, .mediaLibraryTracks:
            return try await dispatchMediaLibrary(name, call, recheck: recheck)
        case .notificationsPost, .notificationsRemove, .notificationsPending, .notificationsSettings, .notificationsResponses:
            return try await dispatchNotifications(name, call, recheck: recheck)
        case .foldersStat, .foldersList, .foldersRead, .foldersCreate, .foldersWatch:
            return try await dispatchFolders(name, call, recheck: recheck)
        case .screenCaptureWindows, .screenCaptureCapture, .screenCapturePick:
            return try await dispatchScreenCapture(name, call, recheck: recheck)
        case .accessibilityFocused, .accessibilityTree, .accessibilityFocusChanges:
            return try await dispatchAccessibility(name, call, recheck: recheck)
        case .presenceState, .presenceChanges:
            return try await dispatchPresence(name, call, recheck: recheck)

        case .streamCancel:
            // The consumer stopped reading: a command the stream carried is stopped too (nobody is left to read it).
            let cancelled = try args(ExtensionSubscription<ExtensionEmpty>.self).streamId
            noteCancel(cancelled)
            closeStream(cancelled, notify: false)
            return empty
        }
    }

    // MARK: Streams

    /// What a stream opened by a `requires` call is re-checked against before each item: the call and what the gate checked.
    /// Internal (3.7.0) so each native service's `dispatch<Name>` file can open its streams with it.
    struct Recheck {
        let call: ExtensionCall
        let needs: [ExtensionCallRequirement]
    }

    /// Runs `body` as stream `streamId`, pushing what it yields, then the stream's end. A `body` that throws ends the stream
    /// with that error, which the extension's consumer receives. With `recheck`, `stillAllowed` is asked before each item;
    /// a refusal ends the stream with it and closes the stream, which stops the command or recording it carries.
    func open(_ streamId: UUID, scope: Scope? = nil, recheck: Recheck? = nil,
                      _ body: @escaping @MainActor (_ yield: @MainActor (Data?) -> Void) async throws -> Void) {
        if streams[streamId] != nil { ExtensionLog.host.notice("stream-replaced stream=\(ExtensionLog.short(streamId), privacy: .public)") }
        streams[streamId]?.cancel()
        if let scope { streamScopes[streamId] = scope }
        ExtensionLog.host.info("stream-open stream=\(ExtensionLog.short(streamId), privacy: .public) session=\(scope?.sessionId ?? "-", privacy: .public) widget=\(scope?.widgetId ?? "-", privacy: .public) agent=\(scope?.agent ?? false, privacy: .public)")
        streams[streamId] = Task { [weak self] in
            var failure: Error?
            var items = 0
            do {
                try await body { item in
                    guard let item, !Task.isCancelled, let self else { return }
                    if let recheck, let denial = self.stillAllowed?(recheck.call, recheck.needs) {
                        ExtensionLog.host.error("stream-revoked stream=\(ExtensionLog.short(streamId), privacy: .public) call=\(recheck.call.name, privacy: .public) items=\(items, privacy: .public)")
                        self.push?(ExtensionStreamEvent(streamId: streamId, error: denial))
                        // Cancels this task: its cancellation handler stops the command or the recording (files kept).
                        self.closeStream(streamId, notify: false)
                        return
                    }
                    items += 1
                    self.push?(ExtensionStreamEvent(streamId: streamId, item: item))
                }
            } catch {
                failure = error
            }
            guard let self, !Task.isCancelled else {
                ExtensionLog.host.info("stream-close stream=\(ExtensionLog.short(streamId), privacy: .public) reason=cancelled items=\(items, privacy: .public) error=\(failure.map { String(describing: $0) } ?? "-", privacy: .public)")
                return
            }
            if let failure {
                ExtensionLog.host.error("stream-close stream=\(ExtensionLog.short(streamId), privacy: .public) reason=error items=\(items, privacy: .public) error=\(String(describing: failure), privacy: .public)")
            } else {
                ExtensionLog.host.info("stream-close stream=\(ExtensionLog.short(streamId), privacy: .public) reason=finished items=\(items, privacy: .public)")
            }
            self.streams.removeValue(forKey: streamId)
            self.forgetCap(streamId)
            self.streamScopes.removeValue(forKey: streamId)
            self.shellProcesses.removeValue(forKey: streamId)
            self.recordings.removeValue(forKey: streamId)
            if let failure {
                self.push?(ExtensionStreamEvent(streamId: streamId, error: Self.serviceError(failure)))
            } else {
                self.push?(ExtensionStreamEvent(streamId: streamId, finished: true))
            }
        }
    }

    /// An error as it crosses the wire: the refusal's typed form, the service error as it is, any other by its description.
    private static func serviceError(_ error: Error) -> WidgetServiceError {
        if let permission = error as? PluginPermissionError { return permission.serviceError }
        return ExtensionReply.failure(error).error ?? WidgetServiceError(message: error.localizedDescription)
    }

    // MARK: Service lookup

    /// The scope a call belongs to, and so the one that owns what it starts: the agent's when it says so, the tile's otherwise.
    func scope(_ call: ExtensionCall) -> Scope? {
        guard let sessionId = call.sessionId, let widgetId = call.widgetId else { return nil }
        return Scope(sessionId: sessionId, widgetId: widgetId, agent: call.agent == true)
    }

    /// Whether `call` comes from a widget's tile that is attached right now (3.7.0): false for a background agent, a tool
    /// call answered from a lease while no tile is shown, and a call that names no widget. For the "shown widget only" scope
    /// rule of the capture services.
    func hasShownWidget(_ call: ExtensionCall) -> Bool {
        guard call.agent != true, let scope = scope(call) else { return false }
        return sessionServices[scope] != nil
    }

    private func background(_ call: ExtensionCall) -> WidgetBackgroundServices? {
        guard let sessionId = call.sessionId, let widgetId = call.widgetId else { return nil }
        return backgroundServices[Scope(sessionId: sessionId, widgetId: widgetId, agent: true)]
    }

    private func session(_ call: ExtensionCall) throws -> SessionServices {
        if call.agent != true, let scope = scope(call), let services = sessionServices[scope] { return services }
        if call.agent != true, let sessionId = call.sessionId,
           let lease = toolLeases[LeaseKey(sessionId: sessionId, widgetId: call.widgetId)] {
            return lease.services
        }
        throw unavailable(call, "a widget shown in a session")
    }

    /// The service for `call`: an agent's call is answered by its agent's services only; any other call by its tile's services,
    /// or, from an extension that predates `agent`, by the widget's agent's.
    private func lookup<Service>(_ call: ExtensionCall, session: (SessionServices) -> Service,
                                 background: (WidgetBackgroundServices) -> Service) -> Service? {
        if call.agent != true, let scope = scope(call), let services = sessionServices[scope] { return session(services) }
        if call.agent != true, let sessionId = call.sessionId,
           let lease = toolLeases[LeaseKey(sessionId: sessionId, widgetId: call.widgetId)] { return session(lease.services) }
        return self.background(call).map(background)
    }

    /// The services for the plugin on this link, which answer `permissions`, `audio`, `speech` and `calendar`.
    func capabilities(_ call: ExtensionCall) throws -> WidgetCapabilities {
        guard let provider = capabilityProvider else {
            throw unavailable(call, "the permission, audio, speech and calendar services")
        }
        return provider(call)
    }

    private func shell(_ call: ExtensionCall) throws -> any WidgetShellService {
        if let service = lookup(call, session: { $0.shell }, background: { $0.shell }) { return service }
        if let sessionId = call.sessionId, let context = createContexts[sessionId] { return context.shell }
        throw unavailable(call, "a widget, a background agent or a session hook")
    }

    private func storage(_ call: ExtensionCall) throws -> any WidgetStorageService {
        if let service = lookup(call, session: { $0.storage }, background: { $0.storage }) { return service }
        if let sessionId = call.sessionId, let context = createContexts[sessionId] { return context.storage }
        throw unavailable(call, "a widget, a background agent or a session hook")
    }

    private func tools(_ call: ExtensionCall) throws -> any WidgetToolService {
        if let service = lookup(call, session: { $0.tools }, background: { $0.tools }) { return service }
        if let sessionId = call.sessionId, let context = createContexts[sessionId] { return context.tools }
        throw unavailable(call, "a widget, a background agent or a session hook")
    }

    private func pill(_ call: ExtensionCall) throws -> any WidgetPillService {
        if let service = lookup(call, session: { $0.pill }, background: { $0.pill }) { return service }
        throw unavailable(call, "a widget or a background agent")
    }

    private func files(_ call: ExtensionCall) throws -> any WidgetFileService {
        if let service = lookup(call, session: { $0.files }, background: { $0.files }) { return service }
        throw unavailable(call, "a widget or a background agent")
    }

    /// Who answers `comments.*` for a call that names its session (3.9.0).
    private func commentHost(_ call: ExtensionCall) throws -> any ExtensionCommentHost {
        guard let comments, call.sessionId?.isEmpty == false else { throw unavailable(call, "a session's widgets, through Work42's comments") }
        return comments
    }

    /// Who answers `collab.*` for a call that names its session (3.9.0).
    private func collaborationHost(_ call: ExtensionCall) throws -> any ExtensionCollaborationHost {
        guard let collaboration, call.sessionId?.isEmpty == false else {
            throw unavailable(call, "a session's widgets, through Work42's shared highlights")
        }
        return collaboration
    }

    private func unavailable(_ call: ExtensionCall, _ needs: String) -> WidgetServiceError {
        let who = [call.widgetId.map { "widget '\($0)'" }, call.sessionId.map { "session \($0)" }]
            .compactMap { $0 }.joined(separator: " in ")
        return WidgetServiceError(
            message: "\(call.name) is only available to \(needs); \(who.isEmpty ? "this call" : who) has none right now",
            suggestion: "call it from the widget's view, an intent, its background agent or a session hook")
    }
}

// MARK: - Link: one connection

/// What a host request needs: no deadline (hooks, background work), or a reply within `uiDeadline` (what a person is
/// waiting on: a scene, an intent, a link).
nonisolated public enum ExtensionRequestKind: Sendable {
    case ui
    case work
}

@MainActor
public final class ExtensionHostLink {

    /// How long a UI request may go unanswered before the extension counts as hung (WOR-863: 10 s).
    nonisolated public static let uiDeadline: Duration = .seconds(10)

    public let channel: ExtensionChannel
    public let server: ExtensionHostServer
    public var ledger: ExtensionRequestLedger { server.ledger }
    /// The extension did not answer a UI request in time. The owner stops the process, which interrupts the request.
    public var onHang: (@MainActor (ExtensionCall) -> Void)?
    public private(set) var isConnected = true
    private let deadline: Duration

    public init(transport: any ExtensionTransport, ledger: ExtensionRequestLedger = ExtensionRequestLedger(),
                deadline: Duration = ExtensionHostLink.uiDeadline) {
        self.channel = ExtensionChannel(transport: transport, interruption: .extensionInterrupted)
        self.server = ExtensionHostServer(ledger: ledger)
        self.deadline = deadline
    }

    /// Sends `call`, recording it when it must not run twice. A UI request with no reply by the deadline reports a hang;
    /// the caller then gets `extensionInterrupted` once the owner stops the process.
    public func send(_ call: ExtensionCall, kind: ExtensionRequestKind) async throws -> Data {
        let tracked = ledger.begin(call)
        defer { if tracked, let id = call.requestId, ledger.entry(id)?.status == .sent { ledger.finish(id) } }
        guard kind == .ui else { return try await channel.sendRaw(call) }
        let watchdog = Task { [weak self, deadline] in
            try? await Task.sleep(for: deadline)
            guard !Task.isCancelled, let self, self.isConnected else { return }
            self.onHang?(call)
        }
        defer { watchdog.cancel() }
        return try await channel.sendRaw(call)
    }

    public func send<Result: Decodable>(_ call: ExtensionCall, kind: ExtensionRequestKind,
                                        as type: Result.Type) async throws -> Result {
        try ExtensionJSON.decode(type, from: try await send(call, kind: kind))
    }

    /// An encoded call from the extension, answered by the server.
    public func handleIncoming(_ encoded: Data) async -> Data {
        await server.handle(encoded: encoded)
    }

    /// The process stopped or the connection broke: waiting calls throw `extensionInterrupted`, in-flight requests are
    /// marked interrupted (never re-sent), and the extension's streams stop. Returns the interrupted requests.
    @discardableResult
    public func connectionLost() -> [ExtensionRequestLedger.Entry] {
        guard isConnected else { return [] }
        isConnected = false
        channel.close()
        server.stopStreams()
        return ledger.interruptInFlight()
    }
}
