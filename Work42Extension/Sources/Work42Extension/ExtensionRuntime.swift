// ExtensionRuntime.swift — what an extension does with the host's requests (SDK 3.2.0).
//
// One runtime per extension process. It keeps one widget instance per (widget, session), activated with proxy services the
// first time the host needs it, and answers the `extension.*` and `scene.*` calls. It is plain Swift on the main actor, so
// it is tested without ExtensionKit; `Work42PluginExtension` connects it to the real XPC connection.

import Foundation
import SwiftUI
import Work42PluginKit

/// How an extension makes one of its widgets. The runtime makes a fresh instance per session, as the in-process loader does.
nonisolated public struct ExtensionWidgetFactory: Sendable {
    public let id: String
    public let make: @MainActor @Sendable () -> any Work42Widget

    public init(_ id: String, make: @escaping @MainActor @Sendable () -> any Work42Widget) {
        self.id = id
        self.make = make
    }
}

extension ExtensionPayload {
    /// `extension.handshake` reply: who this extension is, and every widget's metadata (the host registers the widgets
    /// from it before any session uses them).
    nonisolated public struct Handshake: Codable, Sendable, Equatable {
        public var sdkVersion: String, widgets: [ExtensionWidgetDescription], hasSessionHooks: Bool
        /// The MCP tools each session type declares (3.5.0). Nil: none.
        public var sessionTypes: [ExtensionSessionTypeDescription]?
        /// True: this runtime answers `extension.trim` and `extension.restore`, so Work42 may ask the extension to release its
        /// heavy resources while nothing uses them. Absent (every older extension): Work42 never sends them.
        public var resourceDemandV1: Bool?
        public init(sdkVersion: String, widgets: [ExtensionWidgetDescription], hasSessionHooks: Bool) {
            self.sdkVersion = sdkVersion; self.widgets = widgets; self.hasSessionHooks = hasSessionHooks
        }
        public init(sdkVersion: String, widgets: [ExtensionWidgetDescription], hasSessionHooks: Bool,
                    sessionTypes: [ExtensionSessionTypeDescription]?) {
            self.init(sdkVersion: sdkVersion, widgets: widgets, hasSessionHooks: hasSessionHooks)
            self.sessionTypes = sessionTypes
        }
    }
    /// The session context the host sends with any call that may activate a widget.
    nonisolated public struct SessionContext: Codable, Sendable {
        public var worktreePath: String?
        /// Which of the widget's views the scene draws (`ExtensionSurface`, 3.4.0). Absent: the tile.
        public var surface: String?
        /// `scene.attach` only (3.8.0): Work42 draws this scene's browsers itself, stacked over the spots its `BrowserSurface`s
        /// report (`scene.browserSpot`). Absent or false (every older host): a surface builds its own web view, as before.
        public var hostBrowser: Bool?
        /// `scene.attach` only (3.9.0): where the scene's text surfaces share highlights (`SharedSelectionPlace`), the value Work42's
        /// tile would set. Absent: the scene shares none. A widget that is not `.shared` shares none whatever this says.
        public var place: ExtensionSharedPlace?
        /// `scene.attach` only (3.9.0): the widget the scene's comments name (`\.widgetCommentContext`). Absent (older hosts): the
        /// widget's own id, title and icon.
        public var commentContext: WidgetCommentContext?
        /// `extension.activate` only: the widget is already activated for this session and has no page yet. The runtime runs its
        /// `activate(services:)` again, so a widget that reads the session's data while it activates reads it again (the data may
        /// have been attached or written after the first read). Absent or false (older hosts): an activated instance is left alone.
        public var refresh: Bool?
        public init(worktreePath: String?) { self.worktreePath = worktreePath }
        public init(worktreePath: String?, surface: String?) { self.worktreePath = worktreePath; self.surface = surface }
        public init(worktreePath: String?, surface: String?, hostBrowser: Bool?) {
            self.worktreePath = worktreePath; self.surface = surface; self.hostBrowser = hostBrowser
        }
        public init(worktreePath: String?, surface: String?, hostBrowser: Bool?, place: ExtensionSharedPlace?,
                    commentContext: WidgetCommentContext?) {
            self.init(worktreePath: worktreePath, surface: surface, hostBrowser: hostBrowser)
            self.place = place; self.commentContext = commentContext
        }
    }
    /// `extension.performIntent` arguments: the intent's last name component and its parameters.
    nonisolated public struct PerformIntent: Codable, Sendable {
        public var name: String, params: [String: WidgetJSONValue], worktreePath: String?
        /// Who pressed (3.9.0): a person on this Mac or another device, or an agent. The intent runs with `services.actor` set to
        /// them, and is refused when its audience or agent setting does not permit them. Absent (older hosts): `.solo`, unchecked.
        public var actor: WidgetCollaborator?
        /// True (3.9.0): the press was on the confirmed button, so the intent's `onConfirmedTap` runs instead of its perform.
        public var confirmedTap: Bool?
        /// The host's one-time token for this press (3.9.0): stamped on every call the extension makes while it runs
        /// (`ExtensionCall.invocation`). `ExtensionHostLink.performIntent` issues it.
        public var invocation: UUID?
        public init(name: String, params: [String: WidgetJSONValue], worktreePath: String?) {
            self.name = name; self.params = params; self.worktreePath = worktreePath
        }
        public init(name: String, params: [String: WidgetJSONValue], worktreePath: String?, actor: WidgetCollaborator?,
                    confirmedTap: Bool? = nil, invocation: UUID? = nil) {
            self.init(name: name, params: params, worktreePath: worktreePath)
            self.actor = actor; self.confirmedTap = confirmedTap; self.invocation = invocation
        }
    }
    /// `extension.resolveStartURL` reply: what the host needs to draw a browser-backed widget's browser itself.
    nonisolated public struct BrowserStart: Codable, Sendable, Equatable {
        public var url: URL, selector: String, dataStoreKey: String, title: String?, icon: String, cacheKey: String
        public init(url: URL, selector: String, dataStoreKey: String, title: String?, icon: String, cacheKey: String) {
            self.url = url; self.selector = selector; self.dataStoreKey = dataStoreKey; self.title = title
            self.icon = icon; self.cacheKey = cacheKey
        }
    }
    nonisolated public struct OptionalBrowserStart: Codable, Sendable, Equatable {
        public var start: BrowserStart?
        public init(start: BrowserStart?) { self.start = start }
    }
    /// `extension.trim` and `extension.restore` arguments: Work42 numbers its requests, so a late one never undoes a newer one.
    nonisolated public struct ResourceDemand: Codable, Sendable, Equatable {
        public var epoch: Int
        public init(epoch: Int) { self.epoch = epoch }
    }
    /// `extension.backgroundStart` arguments.
    nonisolated public struct BackgroundStart: Codable, Sendable {
        public var taskId: String?
        public init(taskId: String?) { self.taskId = taskId }
    }
    /// `extension.hook` arguments. `event` is `onCreate` today.
    nonisolated public struct Hook: Codable, Sendable {
        public var event: String, name: String, worktreePath: String, params: [String: WidgetJSONValue]
        public init(event: String, name: String, worktreePath: String, params: [String: WidgetJSONValue]) {
            self.event = event; self.name = name; self.worktreePath = worktreePath; self.params = params
        }
    }
}

/// A call Work42 sends an extension, by its wire name (`extension.<method>`). The runtime answers them in one exhaustive
/// switch, so a new one does not compile without a handler, and the frozen-wire test fails until a freeze sends it (WOR-916).
/// Internal: the names are the wire's, not API.
nonisolated enum ExtensionHostCallName: String, CaseIterable, Sendable {
    case handshake = "extension.handshake"
    case callTool = "extension.callTool"
    case cancelTool = "extension.cancelTool"
    case performIntent = "extension.performIntent"
    case selectMenuOption = "extension.selectMenuOption"
    case openLink = "extension.openLink"
    case resolveStartURL = "extension.resolveStartURL"
    case backgroundStart = "extension.backgroundStart"
    case backgroundStop = "extension.backgroundStop"
    case hook = "extension.hook"
    case releaseSession = "extension.releaseSession"
    /// 3.8.0: makes and activates a widget's instance for a session that shows it, before its scene or start URL is asked for.
    case activate = "extension.activate"
    /// 3.9.0: the label of a selection in the browser Work42 draws over a spot, from the spot's `selectionResolver`.
    case resolveSelection = "extension.resolveSelection"
    /// 3.9.0: whether a link the widget claims stays in the tab showing `pageURL` (`Work42Widget.isSamePage`).
    case isSamePage = "extension.isSamePage"
    /// 3.9.0: the people a session's per-viewer buttons are drawn for (`ExtensionPayload.Viewers`).
    case viewers = "extension.viewers"
    /// 3.9.0: dictation made a comment on a selection a scene presented (`comments.presentSelection`): run its `makeComment`.
    case commitSelection = "extension.commitSelection"
    /// 4.3.0: nothing uses the extension's heavy resources (caches, servers, connections): release them (`Work42WidgetResourceDemand`).
    /// Sent only to an extension whose handshake says `resourceDemandV1`. Processes, agents and routines are not stopped.
    case trim = "extension.trim"
    /// 4.3.0: something uses them again: bring them back.
    case restore = "extension.restore"
}

/// A widget that holds something heavy it can give back and get again (a cache, a language server, a connection). Work42 asks
/// for `trimResources()` when nobody has used the plugin for a while and `restoreResources()` when someone does again; a widget that
/// does not conform is never asked, and the extension itself is never stopped for idleness (WOR-1137).
@MainActor
public protocol Work42WidgetResourceDemand: Work42Widget {
    func trimResources() async
    func restoreResources() async
}

@MainActor
public final class Work42ExtensionRuntime {

    private struct InstanceKey: Hashable { let widgetId: String; let sessionId: String }

    public let factories: [ExtensionWidgetFactory]
    public let sessionHooks: (any Work42SessionHooks)?
    /// How the plugin makes the objects that declare its session types' tools (3.5.0).
    public let sessionTypeFactories: [ExtensionSessionTypeFactory]
    public private(set) var channel: ExtensionChannel?

    private struct SessionTypeKey: Hashable { let typeId: String; let sessionId: String }
    private var sessionTypeInstances: [SessionTypeKey: any Work42SessionTypeMCPs] = [:]
    /// The tool calls in flight, by invocation id, so `extension.cancelTool` can stop one.
    private var runningTools: [String: Task<PluginToolResult, any Error>] = [:]
    private var instances: [InstanceKey: (widget: any Work42Widget, services: SessionServices)] = [:]
    private var agents: [InstanceKey: any WidgetBackgroundAgent] = [:]
    /// What sends each widget's and agent's live state to Work42 (see `ExtensionStatePusher`).
    private var widgetPushers: [InstanceKey: ExtensionStatePusher] = [:]
    private var agentPushers: [InstanceKey: ExtensionStatePusher] = [:]
    /// The people each session's per-viewer buttons are drawn for (3.9.0, `extension.viewers`); observed by the widget pushers.
    let viewers = ExtensionSessionViewers()
    /// The spots of every scene whose host draws its browsers (3.8.0), so releasing a session drops that session's spots.
    private var sceneSpots: [WeakSceneSpots] = []
    private struct WeakSceneSpots { weak var spots: ExtensionSceneSpots? }
    /// Each session's comment store, mirrored with Work42's (3.9.0): what every scene of the session gets as `\.pendingComments`.
    let comments = ExtensionSessionComments()
    /// The shared highlights of each session a sharing scene shows (3.9.0).
    let collab = ExtensionSessionCollab()
    /// Where the scenes' selections go for dictation (3.9.0): one per process, like the registry it forwards.
    var annotations: ExtensionAnnotationForwarder { .shared }

    public init(widgets: [ExtensionWidgetFactory], sessionHooks: (any Work42SessionHooks)?) {
        self.factories = widgets
        self.sessionHooks = sessionHooks
        self.sessionTypeFactories = []
    }

    public init(widgets: [ExtensionWidgetFactory], sessionHooks: (any Work42SessionHooks)?,
                sessionTypes: [ExtensionSessionTypeFactory]) {
        self.factories = widgets
        self.sessionHooks = sessionHooks
        self.sessionTypeFactories = sessionTypes
    }

    /// Attaches the runtime to its connection to Work42 and points the SDK registries at it.
    public func connect(_ channel: ExtensionChannel) {
        self.channel = channel
        ExtensionServices.installRegistries(channel: channel)
        // 3.9.0: the scenes' selections go to Work42's dictation, and their comments and highlights to Work42's session (again,
        // after a lost connection: changes lost on the way are sent, and every watch starts over).
        AnnotationRegistry.shared.forwarder = annotations
        comments.connect(channel)
        collab.connect(channel)
    }

    /// The connection to Work42 is gone: background agents stop and widgets deactivate. Work42 restarts the extension and
    /// starts over; nothing here is resent, except the comment changes the connection was lost under (`comments`).
    public func disconnect() {
        channel?.close()
        for pusher in widgetPushers.values { pusher.cancel() }
        for pusher in agentPushers.values { pusher.cancel() }
        widgetPushers.removeAll()
        agentPushers.removeAll()
        for agent in agents.values { agent.stop() }
        agents.removeAll()
        for instance in instances.values { instance.widget.deactivate() }
        instances.removeAll()
        for task in runningTools.values { task.cancel() }
        runningTools.removeAll()
        sessionTypeInstances.removeAll()
        viewers.removeAll()
    }

    /// Answers one encoded call from the host with one encoded reply.
    public func handle(encoded: Data) async -> Data {
        let reply: ExtensionReply
        do {
            reply = await handle(try ExtensionJSON.decode(ExtensionCall.self, from: encoded))
        } catch {
            reply = .failure(error)
        }
        return (try? ExtensionJSON.encode(reply)) ?? Data("{}".utf8)
    }

    /// Answers one call from the host.
    public func handle(_ call: ExtensionCall) async -> ExtensionReply {
        guard let name = ExtensionHostCallName(rawValue: call.name) else {
            return .failure(WidgetServiceError.unsupported(call))
        }
        do {
            switch name {
            case .handshake:
                // A template instance per widget, only read for its metadata (never activated), as the in-process
                // loader reads its template.
                var handshake = ExtensionPayload.Handshake(
                    sdkVersion: Work42SDKCompatibility.version,
                    widgets: factories.map { ExtensionWidgetDescription(describing: $0.make()) },
                    hasSessionHooks: sessionHooks != nil,
                    sessionTypes: sessionTypeFactories.isEmpty ? nil : sessionTypeFactories.map { factory in
                        ExtensionSessionTypeDescription(id: factory.id,
                                                        mcps: factory.make().mcpTools.map(PluginMCPDescription.init(describing:)))
                    })
                handshake.resourceDemandV1 = true
                return try .success(handshake)
            case .callTool:
                let args = try ExtensionJSON.decode(ExtensionPayload.CallTool.self, from: call.payload)
                return try .success(await callTool(call, args))
            case .cancelTool:
                let args = try ExtensionJSON.decode(ExtensionPayload.CancelTool.self, from: call.payload)
                runningTools[args.invocationId]?.cancel()
                return try .success(ExtensionEmpty())
            case .performIntent:
                let args = try ExtensionJSON.decode(ExtensionPayload.PerformIntent.self, from: call.payload)
                try await performIntent(call, args)
                return try .success(ExtensionEmpty())
            case .selectMenuOption:
                let args = try ExtensionJSON.decode(ExtensionPayload.MenuSelect.self, from: call.payload)
                try await selectMenuOption(call, args)
                return try .success(ExtensionEmpty())
            case .openLink:
                let args = try ExtensionJSON.decode(ExtensionPayload.OpenLink.self, from: call.payload)
                try await openLink(call, args)
                return try .success(ExtensionEmpty())
            case .resolveStartURL:
                return try .success(ExtensionPayload.OptionalBrowserStart(start: try await resolveStartURL(call)))
            case .backgroundStart:
                let args = try ExtensionJSON.decode(ExtensionPayload.BackgroundStart.self, from: call.payload)
                try backgroundStart(call, taskId: args.taskId)
                return try .success(ExtensionEmpty())
            case .backgroundStop:
                let key = try instanceKey(call)
                agentPushers.removeValue(forKey: key)?.cancel()
                agents.removeValue(forKey: key)?.stop()
                return try .success(ExtensionEmpty())
            case .hook:
                let args = try ExtensionJSON.decode(ExtensionPayload.Hook.self, from: call.payload)
                try await runHook(call, args)
                return try .success(ExtensionEmpty())
            case .releaseSession:
                releaseSession(try required(call.sessionId, "sessionId", call))
                return try .success(ExtensionEmpty())
            case .activate:
                let key = try instanceKey(call)
                let context = try ExtensionJSON.decode(ExtensionPayload.SessionContext.self, from: call.payload)
                let existing = instances[InstanceKey(widgetId: key.widgetId, sessionId: key.sessionId)]
                let (widget, services) = try instance(widgetId: key.widgetId, sessionId: key.sessionId,
                                                      worktreePath: context.worktreePath)
                // An instance that was already active and is asked to refresh reads the session's data again.
                if existing != nil, context.refresh == true { widget.activate(services: services) }
                return try .success(ExtensionEmpty())
            case .resolveSelection:
                let args = try ExtensionJSON.decode(ExtensionPayload.ResolveSelection.self, from: call.payload)
                return try .success(ExtensionPayload.OptionalResolvedAnnotation(try await resolveSelection(call, args)))
            case .isSamePage:
                let args = try ExtensionJSON.decode(ExtensionPayload.SamePageQuery.self, from: call.payload)
                return try .success(ExtensionPayload.SamePageAnswer(same: try isSamePage(call, args)))
            case .viewers:
                let args = try ExtensionJSON.decode(ExtensionPayload.Viewers.self, from: call.payload)
                viewers.set(args.viewers, sessionId: try required(call.sessionId, "sessionId", call))
                return try .success(ExtensionEmpty())
            case .commitSelection:
                let args = try ExtensionJSON.decode(ExtensionPayload.SelectionCommit.self, from: call.payload)
                try annotations.commit(token: args.token, body: args.body, sessionId: call.sessionId)
                return try .success(ExtensionEmpty())
            case .trim, .restore:
                let args = try ExtensionJSON.decode(ExtensionPayload.ResourceDemand.self, from: call.payload)
                await setTrimmed(name == .trim, epoch: args.epoch)
                return try .success(ExtensionEmpty())
            }
        } catch {
            return .failure(error)
        }
    }

    /// Whether the heavy resources are released now, and the newest request answered: an older one that arrives late is ignored.
    private var trimmed = false
    private var demandEpoch = 0

    private func setTrimmed(_ wantTrimmed: Bool, epoch: Int) async {
        guard epoch >= demandEpoch else { return }
        demandEpoch = epoch
        guard wantTrimmed != trimmed else { return }
        trimmed = wantTrimmed
        for (_, entry) in instances {
            guard let widget = entry.widget as? any Work42WidgetResourceDemand else { continue }
            if wantTrimmed { await widget.trimResources() } else { await widget.restoreResources() }
        }
    }

    /// The widget instance for `widgetId` in `sessionId` with its services, made and activated on first use.
    public func instance(widgetId: String, sessionId: String,
                         worktreePath: String?) throws -> (widget: any Work42Widget, services: SessionServices) {
        let key = InstanceKey(widgetId: widgetId, sessionId: sessionId)
        if let existing = instances[key] { return existing }
        guard let channel else {
            throw WidgetServiceError(message: "the extension is not connected to Work42", suggestion: "retry the action")
        }
        guard let factory = factories.first(where: { $0.id == widgetId }) else {
            throw WidgetServiceError(
                message: "this extension has no widget '\(widgetId)'",
                suggestion: "check the widget ids the extension returns from `widgets` against plugin.yaml")
        }
        let widget = factory.make()
        let services = ExtensionServices.session(channel: channel, sessionId: sessionId, widgetId: widgetId,
                                                 worktreePath: worktreePath)
        widget.activate(services: services)
        instances[key] = (widget, services)
        let viewers = self.viewers
        widgetPushers[key] = ExtensionStatePusher.widget(widget, channel: channel, sessionId: sessionId, widgetId: widgetId,
                                                         viewers: { viewers.viewers(sessionId: sessionId) })
        return (widget, services)
    }

    /// The view `surface` asks for (`ExtensionSurface`, tile by default) of `widgetId` in `sessionId`: the tile, the pill, the
    /// custom header, or the popover of one action-area intent. Throws when the widget has no such surface.
    public func view(widgetId: String, sessionId: String, worktreePath: String?, surface: String?) throws -> AnyView {
        let (widget, services) = try instance(widgetId: widgetId, sessionId: sessionId, worktreePath: worktreePath)
        let name = surface ?? ExtensionSurface.tile
        func missing(_ what: String) -> WidgetServiceError {
            WidgetServiceError(message: "widget '\(widgetId)' has no \(what)",
                               suggestion: "the host asks only for the surfaces the widget's description lists")
        }
        switch name {
        case ExtensionSurface.tile:
            return widget.makeView(services: services)
        case ExtensionSurface.pill:
            guard let view = (widget as? any Work42WidgetPill)?.makePillView(services: services) else { throw missing("pill") }
            return view
        case ExtensionSurface.header:
            guard let header = widget as? any Work42WidgetCustomHeader else { throw missing("custom header") }
            return header.makeHeaderView()
        case let popover where popover.hasPrefix(ExtensionSurface.popoverPrefix):
            let intent = String(popover.dropFirst(ExtensionSurface.popoverPrefix.count))
            let channel = self.channel
            // The popover closes itself by telling Work42, which owns the popover.
            let dismiss: @MainActor () -> Void = {
                guard let channel else { return }
                Task {
                    try? await channel.call("widget", "dismissPopover", sessionId: sessionId, widgetId: widgetId,
                                            payload: ExtensionPayload.PopoverClosed(intent: intent))
                }
            }
            guard let view = (widget as? any Work42WidgetActionPopovers)?.actionAreaPopover(for: intent, dismiss: dismiss) else {
                throw missing("popover for '\(intent)'")
            }
            return view
        default:
            throw missing("surface '\(name)'")
        }
    }

    /// Deactivates every widget of `sessionId` and stops its background agents.
    public func releaseSession(_ sessionId: String) {
        for key in widgetPushers.keys where key.sessionId == sessionId {
            widgetPushers.removeValue(forKey: key)?.cancel()
        }
        for key in agentPushers.keys where key.sessionId == sessionId {
            agentPushers.removeValue(forKey: key)?.cancel()
        }
        for key in instances.keys where key.sessionId == sessionId {
            instances.removeValue(forKey: key)?.widget.deactivate()
        }
        for key in agents.keys where key.sessionId == sessionId {
            agents.removeValue(forKey: key)?.stop()
        }
        for key in sessionTypeInstances.keys where key.sessionId == sessionId {
            sessionTypeInstances.removeValue(forKey: key)
        }
        viewers.set(nil, sessionId: sessionId)
        sceneSpots.removeAll { $0.spots == nil }
        for entry in sceneSpots { entry.spots?.releaseSession(sessionId) }
        comments.release(sessionId)
        collab.release(sessionId)
        annotations.release(sessionId)
    }

    /// What a scene of `widgetId` in `sessionId` is wired to (3.9.0): the session's mirrored store, the widget's services, where it
    /// shares highlights and the widget its comments name. Only a `.shared` widget shares: a `.personal` one is each person's own
    /// (nobody else sees its text), and a `.hosted` one shows no text surface of its own.
    func sceneWiring(widgetId: String, sessionId: String, context: ExtensionPayload.SessionContext) throws -> Work42SceneModel.Attachment {
        let (widget, services) = try instance(widgetId: widgetId, sessionId: sessionId, worktreePath: context.worktreePath)
        let shares: Bool
        if case .shared = widget.collaboration { shares = true } else { shares = false }
        let place = shares ? context.place.map(\.place) : nil
        var commentContext = context.commentContext
            ?? WidgetCommentContext(slug: widgetId, title: widget.title, icon: widget.icon, sessionId: sessionId)
        if !shares { commentContext.sharesHighlights = false }
        let store = comments.store(sessionId: sessionId, widgetId: widgetId)
        if let place { collab.retain(place: place, widgetId: widgetId) }
        return Work42SceneModel.Attachment(widgetId: widgetId, sessionId: sessionId, surface: context.surface, store: store,
                                           services: services, place: place, commentContext: commentContext)
    }

    /// Keeps track of a scene's spots, so `releaseSession` drops them (3.8.0).
    func track(_ spots: ExtensionSceneSpots) {
        sceneSpots.removeAll { $0.spots == nil }
        guard !sceneSpots.contains(where: { $0.spots === spots }) else { return }
        sceneSpots.append(WeakSceneSpots(spots: spots))
    }

    /// Whether `widgetId` in `sessionId` has an activated instance.
    public func isActive(widgetId: String, sessionId: String) -> Bool {
        instances[InstanceKey(widgetId: widgetId, sessionId: sessionId)] != nil
    }

    public var activeInstanceCount: Int { instances.count }
    public var runningAgentCount: Int { agents.count }

    // MARK: Requests

    /// Runs an intent as in process (`WidgetIntentMapper` in Work42): refused when its audience or agent setting does not permit
    /// the person who pressed, with `services.actor` set to them, and `onConfirmedTap` for a press on the confirmed button. The
    /// instance is made before the press's token is in scope, so what its activation starts never carries the token.
    private func performIntent(_ call: ExtensionCall, _ args: ExtensionPayload.PerformIntent) async throws {
        let key = try instanceKey(call)
        let (widget, instanceServices) = try instance(widgetId: key.widgetId, sessionId: key.sessionId,
                                                      worktreePath: args.worktreePath)
        guard let spec = widget.intents.first(where: { $0.name == args.name }) else {
            throw WidgetServiceError(
                message: "widget '\(key.widgetId)' has no intent '\(args.name)'",
                suggestion: "use one of: \(widget.intents.map(\.name).joined(separator: ", "))")
        }
        var services = instanceServices
        if let actor = args.actor {
            // The host checked already; the extension checks again, as in process, so an intent never runs for someone it is not for.
            guard spec.permits(actor) else {
                throw WidgetServiceError(message: "'\(spec.title)' is not available to you",
                                         suggestion: "ask a person it is for, or the session's owner")
            }
            guard let channel else {
                throw WidgetServiceError(message: "the extension is not connected to Work42", suggestion: "retry the action")
            }
            services = ExtensionServices.session(channel: channel, sessionId: key.sessionId, widgetId: key.widgetId,
                                                 worktreePath: args.worktreePath ?? instanceServices.worktreePath, actor: actor)
        }
        let run: @MainActor (SessionServices) async throws -> Void
        if args.confirmedTap == true {
            guard let onConfirmedTap = spec.onConfirmedTap else {
                throw WidgetServiceError(message: "'\(spec.title)' has nothing to do when it is confirmed",
                                         suggestion: "send confirmedTap only for an intent whose description has hasConfirmedTap")
            }
            run = onConfirmedTap
        } else if let withServices = spec.performWithServices {
            run = withServices
        } else {
            run = { _ in try await spec.perform() }
        }
        let invocation = args.invocation.map(ExtensionInvocation.init(id:))
        defer { invocation?.end() }
        try await ExtensionInvocation.$current.withValue(invocation) {
            try await run(services)
        }
    }

    private func selectMenuOption(_ call: ExtensionCall, _ args: ExtensionPayload.MenuSelect) async throws {
        let key = try instanceKey(call)
        let (widget, _) = try instance(widgetId: key.widgetId, sessionId: key.sessionId, worktreePath: nil)
        guard let spec = widget.intents.first(where: { $0.name == args.name }),
              case .menu(_, let onSelect) = spec.actionAreaStyle else {
            throw WidgetServiceError(message: "widget '\(key.widgetId)' has no menu intent '\(args.name)'",
                                     suggestion: "use the name of an intent declared with the .menu style")
        }
        try await onSelect(args.optionId)
    }

    /// Runs one MCP tool for the widget or session type that owns it. A tool's own failure, an argument that does not fit its
    /// schema and an unknown tool come back as `ToolOutcome.failure`; only a call that cannot be routed at all throws.
    private func callTool(_ call: ExtensionCall, _ args: ExtensionPayload.CallTool) async throws -> ExtensionPayload.ToolOutcome {
        guard let channel else {
            throw WidgetServiceError(message: "the extension is not connected to Work42", suggestion: "retry the action")
        }
        let sessionId = try required(call.sessionId, "sessionId", call)
        let declared: [PluginMCPTools]
        let services: SessionServices
        let widgetId: String?
        switch args.owner {
        case ExtensionPayload.CallTool.widgetOwner:
            let (widget, widgetServices) = try instance(widgetId: args.ownerId, sessionId: sessionId, worktreePath: args.worktreePath)
            declared = (widget as? any Work42WidgetMCPs)?.mcpTools ?? []
            services = widgetServices
            widgetId = args.ownerId
        case ExtensionPayload.CallTool.sessionTypeOwner:
            let key = SessionTypeKey(typeId: args.ownerId, sessionId: sessionId)
            if sessionTypeInstances[key] == nil {
                guard let factory = sessionTypeFactories.first(where: { $0.id == args.ownerId }) else {
                    throw WidgetServiceError(message: "this extension has no session type '\(args.ownerId)'",
                                             suggestion: "list it in `sessionTypes` in the extension, under the id in session-types/*.json")
                }
                sessionTypeInstances[key] = factory.make()
            }
            declared = sessionTypeInstances[key]?.mcpTools ?? []
            services = ExtensionServices.session(channel: channel, sessionId: sessionId, widgetId: nil, worktreePath: args.worktreePath)
            widgetId = nil
        default:
            throw WidgetServiceError(message: "extension.callTool names an owner '\(args.owner)'",
                                     suggestion: "the owner is `widget` or `session-type`")
        }
        guard let tool = declared.first(where: { $0.id == args.mcp })?.tools.first(where: { $0.id == args.tool }) else {
            return ExtensionPayload.ToolOutcome(failure: PluginToolFailure(
                code: "no_such_tool", message: "'\(args.owner)' '\(args.ownerId)' has no tool '\(args.mcp)/\(args.tool)'",
                suggestion: "list the tools of the MCP and call one of them"))
        }
        if let problem = tool.input.problem(with: args.arguments) {
            return ExtensionPayload.ToolOutcome(failure: PluginToolFailure(
                code: "invalid_arguments", message: problem, suggestion: "pass the arguments the tool's input schema lists"))
        }

        let invocationId = args.invocationId
        let context = PluginToolContext(sessionId: sessionId, widgetId: widgetId, invocationId: invocationId, services: services,
                                        progress: { message, fraction in
            _ = try? await channel.call("tool", "progress", sessionId: sessionId, widgetId: widgetId,
                                        payload: ExtensionPayload.ToolProgress(invocationId: invocationId, message: message, fraction: fraction))
        })
        let arguments = PluginToolArguments(args.arguments)
        let task = Task { @MainActor in try await tool.run(arguments, context) }
        runningTools[invocationId] = task
        defer { runningTools[invocationId] = nil }
        do {
            return ExtensionPayload.ToolOutcome(result: try await task.value)
        } catch {
            return ExtensionPayload.ToolOutcome(failure: Self.failure(for: error))
        }
    }

    /// A thrown error as the failure a tool answers with: the tool's own, a permission refusal, a service error, or cancelled.
    private static func failure(for error: any Error) -> PluginToolFailure {
        if let failure = error as? PluginToolFailure { return failure }
        if error is CancellationError { return .cancelled }
        let typed = (error as? WidgetServiceError).flatMap(PluginPermissionError.init) ?? (error as? PluginPermissionError)
        switch typed {
        case .notDeclared?:
            return PluginToolFailure(code: "permission_not_declared", message: typed?.errorDescription ?? "permission not declared",
                                     suggestion: "declare the permission under permissions in plugin.yaml")
        case .denied(_, let message)?:
            return PluginToolFailure(code: "permission_denied", message: message,
                                     suggestion: "change it in Settings → Plugins → this plugin → Permissions")
        case nil:
            break
        @unknown default:
            break
        }
        if let service = error as? WidgetServiceError {
            return PluginToolFailure(code: "service_error", message: service.message, suggestion: service.suggestion)
        }
        return PluginToolFailure(code: "tool_error", message: error.localizedDescription)
    }

    private func openLink(_ call: ExtensionCall, _ args: ExtensionPayload.OpenLink) async throws {
        let key = try instanceKey(call)
        let (widget, _) = try instance(widgetId: key.widgetId, sessionId: key.sessionId, worktreePath: args.worktreePath)
        guard widget.linkIntents.indices.contains(args.index) else {
            throw WidgetServiceError(
                message: "widget '\(key.widgetId)' has no link intent \(args.index)",
                suggestion: "the host must use an index from the widget's description")
        }
        try await widget.linkIntents[args.index].perform(args.url)
    }

    /// Runs the resolver of the spot the selection was made in (3.9.0), on the main actor with the services the surface was built
    /// with, as in process. The spot is looked up in the scenes attached for the call's widget and session, the call's surface
    /// first. An unknown spot, or one without a resolver, answers nil: Work42 uses the page-title label.
    private func resolveSelection(_ call: ExtensionCall,
                                  _ args: ExtensionPayload.ResolveSelection) async throws -> ResolvedAnnotation? {
        let key = try instanceKey(call)
        sceneSpots.removeAll { $0.spots == nil }
        let scenes = sceneSpots.compactMap(\.spots).filter {
            $0.identity?.widgetId == key.widgetId && $0.identity?.sessionId == key.sessionId
                && $0.selectionResolver(spotId: args.spotId) != nil
        }
        guard let scene = scenes.first(where: { $0.identity?.surface == args.surface }) ?? scenes.first,
              let resolver = scene.selectionResolver(spotId: args.spotId) else { return nil }
        return await resolver(args.selection)
    }

    /// The widget's `isSamePage` (3.9.0): the session's instance answers when it has one; otherwise a fresh instance, never
    /// activated (as `resolveStartURL` without a session).
    private func isSamePage(_ call: ExtensionCall, _ args: ExtensionPayload.SamePageQuery) throws -> Bool {
        let widgetId = try required(call.widgetId, "widgetId", call)
        if let sessionId = call.sessionId, let existing = instances[InstanceKey(widgetId: widgetId, sessionId: sessionId)] {
            return existing.widget.isSamePage(args.url, as: args.pageURL)
        }
        guard let factory = factories.first(where: { $0.id == widgetId }) else {
            throw WidgetServiceError(message: "this extension has no widget '\(widgetId)'", suggestion: nil)
        }
        return factory.make().isSamePage(args.url, as: args.pageURL)
    }

    private func resolveStartURL(_ call: ExtensionCall) async throws -> ExtensionPayload.BrowserStart? {
        let widgetId = try required(call.widgetId, "widgetId", call)
        guard let factory = factories.first(where: { $0.id == widgetId }) else {
            throw WidgetServiceError(message: "this extension has no widget '\(widgetId)'", suggestion: nil)
        }
        // Session-less (every host before 3.8.0, and 3.7.x widgets): a fresh instance, which must not activate one. With a
        // session (3.8.0), the session's activated instance answers, so the widget picks its page from that session's data; a
        // `Work42HostBrowserWidget` is activated for it if `extension.activate` has not done so yet.
        let fresh = factory.make()
        var widget = fresh
        if let sessionId = call.sessionId, !sessionId.isEmpty {
            if let existing = instances[InstanceKey(widgetId: widgetId, sessionId: sessionId)] {
                widget = existing.widget
            } else if type(of: fresh) is any Work42HostBrowserWidget.Type {
                let context = try? ExtensionJSON.decode(ExtensionPayload.SessionContext.self, from: call.payload)
                widget = try instance(widgetId: widgetId, sessionId: sessionId, worktreePath: context?.worktreePath).widget
            }
        }
        guard let backed = widget as? any Work42BrowserBacked, let surface = backed.browserSurface else { return nil }
        let url: URL
        switch surface.spec.source {
        case .url(let value): url = value
        case .provider(let produce): url = try await produce()
        @unknown default:
            throw WidgetServiceError(message: "widget '\(widgetId)' declares a browser source this SDK does not know",
                                     suggestion: "rebuild the plugin with the SDK Work42 reports (`work42 sdk`)")
        }
        return ExtensionPayload.BrowserStart(
            url: url, selector: surface.spec.selector, dataStoreKey: surface.spec.dataStoreKey,
            title: surface.spec.title, icon: surface.spec.icon, cacheKey: surface.cacheKey)
    }

    private func backgroundStart(_ call: ExtensionCall, taskId: String?) throws {
        let key = try instanceKey(call)
        guard agents[key] == nil else { return }
        guard let channel else {
            throw WidgetServiceError(message: "the extension is not connected to Work42", suggestion: "retry the action")
        }
        guard let factory = factories.first(where: { $0.id == key.widgetId }),
              let backgrounded = factory.make() as? any Work42WidgetBackground else {
            throw WidgetServiceError(
                message: "widget '\(key.widgetId)' has no background agent",
                suggestion: "conform the widget to Work42WidgetBackground, or stop asking for one")
        }
        let agent = backgrounded.makeBackgroundAgent()
        agents[key] = agent
        agentPushers[key] = ExtensionStatePusher.agent(agent, channel: channel, sessionId: key.sessionId, widgetId: key.widgetId)
        agent.start(services: ExtensionServices.background(channel: channel, sessionId: key.sessionId,
                                                           widgetId: key.widgetId, taskId: taskId))
    }

    private func runHook(_ call: ExtensionCall, _ args: ExtensionPayload.Hook) async throws {
        guard args.event == "onCreate" else { throw WidgetServiceError.unsupported(call) }
        guard let sessionHooks else {
            throw WidgetServiceError(message: "this extension has no session hooks",
                                     suggestion: "return them from `sessionHooks` in the extension")
        }
        guard let channel else {
            throw WidgetServiceError(message: "the extension is not connected to Work42", suggestion: "retry the action")
        }
        let sessionId = try required(call.sessionId, "sessionId", call)
        try await sessionHooks.onCreate(ExtensionServices.createContext(
            channel: channel, sessionId: sessionId, name: args.name, worktreePath: args.worktreePath, params: args.params))
    }

    // MARK: Helpers

    private func instanceKey(_ call: ExtensionCall) throws -> InstanceKey {
        InstanceKey(widgetId: try required(call.widgetId, "widgetId", call),
                    sessionId: try required(call.sessionId, "sessionId", call))
    }

    private func required(_ value: String?, _ field: String, _ call: ExtensionCall) throws -> String {
        guard let value, !value.isEmpty else {
            throw WidgetServiceError(message: "\(call.name) needs a \(field)",
                                     suggestion: "the host must set \(field) on this call")
        }
        return value
    }
}
