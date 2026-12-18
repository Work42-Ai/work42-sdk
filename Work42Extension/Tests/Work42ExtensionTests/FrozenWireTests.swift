// FrozenWireTests.swift — the extension half of the compat fixture (SDK 3.2.0, WOR-862).
//
// The in-process half of `Fixtures/compat/<version>/` is native code a host loads. The extension half is the wire: an
// extension built against an older SDK keeps sending the calls it sent then, and keeps receiving the calls its host sent
// then. `Fixtures/compat/<version>/extension/` freezes both, as that release's code encoded them:
//
//   extension-calls.json    every call the proxies send to the host (one per `SessionServices` member method and stream, and
//                           from 3.7.0 every capability and native service call too, audio included: WOR-909)
//   extension-replies.json  from 3.7.1, what the host answers each of those calls with, and the items each stream pushes
//                           (WOR-909, WOR-916)
//   host-calls.json         every call a host sends an extension, each with the reply that release's runtime gave (from 3.7.1
//                           every `ExtensionHostCallName`: `extension.callTool`, `cancelTool` and `selectMenuOption` too)
//   scene-calls.json        the call a host sends on a widget scene's connection (answered by the scene, so no reply)
//
// Freeze a release once, right after the version bump (never regenerate a frozen directory); scripts/freeze-compat-fixture.sh
// runs it after it freezes the native half:
//
//   WORK42_FREEZE_WIRE=1 swift test --no-parallel --filter FrozenWire
//
// The replay tests below run every frozen version against this SDK. A request or a reply whose encoding changed fails them:
// what this SDK sends must still say everything the frozen one said (`covers`), and what the frozen side sent must still be read.
// WOR-863 replays extension-calls.json against the host.

import Foundation
import SwiftUI
import Testing
import Work42PluginKit
@testable import Work42Extension

private let compatRoot = URL(fileURLWithPath: #filePath)
    .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    .appendingPathComponent("Fixtures/compat")

/// One host request and the reply the runtime of the frozen release gave it.
nonisolated struct FrozenExchange: Codable {
    var call: ExtensionCall
    var reply: ExtensionReply
}

/// What the host answered call `name` with in the frozen release, and the items it pushed on the stream the call opened.
nonisolated struct FrozenReply: Codable, Sendable {
    var name: String
    var reply: ExtensionReply
    var items: [Data]?
}

/// The id of the stream a call opens (`ExtensionSubscription.streamId`).
nonisolated private struct StreamHead: Decodable {
    var streamId: UUID
}

/// A fake host that answers the service calls a host request triggers the way Work42 does, so the replies the
/// runtime gives are the ones it gives in production (`counter.run` runs `shell.run`, which returns a shell result).
private func answeringHost() -> FakeHost {
    let host = FakeHost()
    host.answer = { call in
        if call.name == "shell.run" {
            return (try? .success(WidgetShellResult(stdout: "hi\n", stderr: "", exitCode: 0)))
                ?? ExtensionReply(error: WidgetServiceError(message: "encode", suggestion: nil))
        }
        return ExtensionReply(payload: Data("{}".utf8))
    }
    return host
}

/// A fake Work42 that answers each call with `replies[call.name]`, first pushing that reply's items on the stream the call
/// opens. It never ends a stream: the consumer stops reading, which sends `stream.cancel`.
private func replyingHost(_ replies: [String: FrozenReply]) -> FakeHost {
    let host = FakeHost()
    host.answer = { [unowned host] call in
        guard let frozen = replies[call.name] else {
            return ExtensionReply(error: WidgetServiceError(message: "no reply for \(call.name)", suggestion: nil))
        }
        if let items = frozen.items, let head = try? ExtensionJSON.decode(StreamHead.self, from: call.payload) {
            for item in items { host.channel.deliver(ExtensionStreamEvent(streamId: head.streamId, item: item)) }
        }
        return frozen.reply
    }
    return host
}

/// The scene's first call. The scene endpoint answers it, not the runtime, so it is frozen without a reply. From 3.8.0 also the
/// attach of a scene whose host draws its browsers (`hostBrowser`).
private func sceneCalls() throws -> [ExtensionCall] {
    let context = try ExtensionJSON.encode(ExtensionPayload.SessionContext(worktreePath: "/tmp/frozen"))
    let hostBrowser = try ExtensionJSON.encode(ExtensionPayload.SessionContext(worktreePath: "/tmp/frozen", surface: nil,
                                                                               hostBrowser: true))
    // 3.9.0 (WOR-939): the scene's place for shared highlights and the widget its comments name.
    let shared = try ExtensionJSON.encode(ExtensionPayload.SessionContext(
        worktreePath: "/tmp/frozen", surface: nil, hostBrowser: nil,
        place: ExtensionSharedPlace(session: "s-frozen", widget: "layout-counter"),
        commentContext: WidgetCommentContext(slug: "counter", title: "Counter", icon: "number", sessionId: "s-frozen")))
    return [ExtensionCall(service: "scene", method: "attach", sessionId: "s-frozen", widgetId: "counter", payload: context),
            ExtensionCall(service: "scene", method: "attach", sessionId: "s-frozen", widgetId: "browser", payload: hostBrowser),
            ExtensionCall(service: "scene", method: "attach", sessionId: "s-frozen", widgetId: "counter", payload: shared)]
}

/// The selection the frozen `extension.commitSelection` commits (3.9.0, WOR-939): as if the counter's scene had presented it.
nonisolated private let frozenSelectionToken = UUID(uuidString: "00000000-0000-0000-0000-000000000939")!

/// A document comment and a remote highlight, as the frozen replies carry them (3.9.0, WOR-939).
nonisolated private let frozenDocumentComment = ExtensionDocumentComment(
    id: UUID(uuidString: "00000000-0000-0000-0000-000000000391")!, kind: ExtensionDocumentComment.widgetDocumentKind,
    path: "s-frozen/plan/spec", slug: "counter", title: "Counter", icon: "number", startLine: 3, endLine: 5,
    excerpt: "Alpha bravo", body: "Why?")
nonisolated private let frozenRemoteSelection = ExtensionRemoteSelection(
    id: "p-frozen", name: "Reviewer", red: 0.2, green: 0.4, blue: 0.8,
    place: ExtensionSharedPlace(session: "s-frozen", widget: "layout-counter"),
    start: ExtensionQuote(quote: "Alpha", prefix: "", suffix: " bravo"), end: nil, backward: false, followed: true, activity: "typing")

/// The widget the host's 3.8.0 calls reach (WOR-933): browser-backed by its type, its page picked from its session.
@MainActor
private final class FrozenBrowserWidget: Work42HostBrowserWidget {
    static var hostBrowser: HostBrowserDeclaration { HostBrowserDeclaration() }
    let id = "browser"
    let title = "Browser"
    let icon = "globe"
    let linkIntents: [WidgetLinkIntentSpec] = []
    private var sessionId: String?

    func activate(services: SessionServices) { sessionId = services.sessionId }

    var browserSurface: BrowserSurfaceDeclaration? {
        guard let sessionId else { return nil }
        return BrowserSurfaceDeclaration(spec: BrowserSurfaceSpec(url: URL(string: "https://example.com/\(sessionId)")!,
                                                                  dataStoreKey: "browser", title: "Page"),
                                         cacheKey: "main")
    }

    /// 3.9.0 (WOR-941): a link under the session's page stays in the tab.
    func isSamePage(_ url: URL, as pageURL: URL) -> Bool {
        url.host == pageURL.host && url.path.hasPrefix(pageURL.path)
    }

    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }
}

/// The browser widget's scene (3.9.0, WOR-941): its surface at spot "main" was built with a selection resolver, so
/// `extension.resolveSelection` answers with a label. Held here: the runtime tracks scenes weakly.
@MainActor
private let frozenScene = ExtensionSceneSpots()

/// The widget the host's tool and menu calls reach (3.7.1, WOR-916): one MCP tool and one action-area menu.
@MainActor
private final class FrozenToolsWidget: Work42Widget, Work42WidgetMCPs {
    let id = "tools"
    let title = "Tools"
    let icon = "wrench"
    let linkIntents: [WidgetLinkIntentSpec] = []

    var intents: [WidgetIntentSpec] {
        [WidgetIntentSpec(name: "mic", title: "Microphone", icon: "mic", placement: [.actionArea],
                          actionAreaStyle: .menu(options: { [WidgetIntentMenuOption(id: "usb", title: "USB")] },
                                                 onSelect: { _ in }),
                          perform: {})]
    }

    var mcpTools: [PluginMCPTools] {
        [PluginMCPTools(id: "notes") {
            PluginTool(id: "search", description: "Searches the notes.",
                       input: .object(["query": .string("What to search for")])) { args, _ in
                // One key: the result's text is the structured value as JSON, and a dictionary's keys come in no fixed order.
                try .structured(["query": try args.string("query")])
            }
        }]
    }

    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }
}

/// The widget the host's 3.9.0 per-person calls reach (WOR-940), like task42's and linear42's Spec: an Approve Plan button for
/// owners and reviewers that reads per viewer and revokes on a confirmed tap, and a refresh an agent may press. Its handshake
/// description carries `audience`, `agentsAllowed`, `hasConfirmedTap` and `perViewer`.
@MainActor
private final class FrozenApprovalWidget: Work42Widget {
    let id = "approve"
    let title = "Approve"
    let icon = "checkmark.seal"
    let linkIntents: [WidgetLinkIntentSpec] = []
    private var approved: Set<String> = []

    var intents: [WidgetIntentSpec] {
        [WidgetIntentSpec(name: "approvePlan", title: "Approve Plan", icon: "checkmark.seal.fill",
                          placement: [.palette, .actionArea], actionAreaStyle: .labeled, isEnabled: nil, isConfirmed: nil,
                          onConfirmedTap: { [weak self] services in self?.approved.remove(services.actor.id) },
                          performWithServices: { [weak self] services in self?.approved.insert(services.actor.id) })
            .forAudience(WidgetAudience([.owners, .role("reviewer")]))
            .perViewer(title: { [weak self] who in self?.approved.contains(who.id) == true ? "Plan approved" : "Approve Plan" },
                       isConfirmed: { [weak self] who in self?.approved.contains(who.id) == true }),
         WidgetIntentSpec(name: "refresh", title: "Refresh", icon: "arrow.clockwise", isConfirmed: nil) { _ in }
            .allowingAgents()]
    }

    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }
}

/// The one-time token of the frozen press (3.9.0, WOR-940).
nonisolated private let frozenInvocation = UUID(uuidString: "00000000-0000-0000-0000-000000000940")!

/// The runtime the host calls are sent to: a `counter` widget, the `tools` widget, the `browser` widget (3.8.0), the `approve`
/// widget (3.9.0) and session hooks.
@MainActor
private func frozenRuntime(_ host: FakeHost) -> Work42ExtensionRuntime {
    let runtime = Work42ExtensionRuntime(widgets: [ExtensionWidgetFactory("counter") { CountingWidget() },
                                                   ExtensionWidgetFactory("tools") { FrozenToolsWidget() },
                                                   ExtensionWidgetFactory("browser") { FrozenBrowserWidget() },
                                                   ExtensionWidgetFactory("approve") { FrozenApprovalWidget() }],
                                         sessionHooks: RecordingHooks())
    runtime.connect(host.channel)
    frozenScene.attached(widgetId: "browser", sessionId: "s-frozen", surface: nil)
    frozenScene.setSelectionResolver({ selection in
        ResolvedAnnotation(sourceLabel: "Page · \(selection.domContext["path"] ?? "?"):L12–L18", excerpt: selection.text)
    }, spotId: "main")
    runtime.track(frozenScene)
    // 3.9.0 (WOR-939): a selection the counter's scene presented, for dictation to commit.
    runtime.annotations.hold(frozenSelectionToken, ExtensionAnnotationForwarder.Held(
        selection: CommentableSelection(sourceLabel: "Counter", excerpt: "Alpha bravo", screenRect: nil, makeComment: { _ in }),
        window: nil, sessionId: "s-frozen", widgetId: "counter"))
    return runtime
}

/// A person on another device who holds the reviewer role (3.9.0).
nonisolated private let frozenReviewer = WidgetCollaborator(id: "p-frozen", displayName: "Reviewer", role: .member,
                                                            workflowRoles: ["reviewer"], isPrimaryDevice: false)

/// The host calls a release sends, against `frozenRuntime`.
@MainActor
private func hostCalls() throws -> [ExtensionCall] {
    let session = "s-frozen", widget = "counter"
    func call(_ service: String, _ method: String, sessionId: String? = session, widgetId: String? = widget,
              _ payload: some Encodable) throws -> ExtensionCall {
        try ExtensionCall.make(service: service, method: method, sessionId: sessionId, widgetId: widgetId, payload: payload)
    }
    return [
        try call("extension", "handshake", sessionId: nil, widgetId: nil, ExtensionEmpty()),
        try call("extension", "performIntent",
                 ExtensionPayload.PerformIntent(name: "run", params: ["n": .number(1)], worktreePath: "/tmp/frozen")),
        try call("extension", "openLink",
                 ExtensionPayload.OpenLink(index: 0, url: URL(string: "https://example.com/a")!, worktreePath: "/tmp/frozen")),
        // 3.7.1 (WOR-916): a tool call as Work42's tool bridge sends it, its cancellation (which names no session), and a menu choice.
        try ExtensionCall.callTool(
            ExtensionPayload.CallTool(owner: ExtensionPayload.CallTool.widgetOwner, ownerId: "tools", mcp: "notes", tool: "search",
                                      arguments: ["query": .string("standup")], invocationId: "i-frozen", chatId: "chat-frozen",
                                      worktreePath: "/tmp/frozen"),
            sessionId: session, widgetId: "tools", changesData: false),
        try call("extension", "cancelTool", sessionId: nil, widgetId: nil, ExtensionPayload.CancelTool(invocationId: "i-frozen")),
        try call("extension", "selectMenuOption", widgetId: "tools", ExtensionPayload.MenuSelect(name: "mic", optionId: "usb")),
        try call("extension", "resolveStartURL", sessionId: nil, ExtensionEmpty()),
        // 3.8.0 (WOR-933): a host-browser widget activated for a session, then its start URL for that session.
        try call("extension", "activate", widgetId: "browser", ExtensionPayload.SessionContext(worktreePath: "/tmp/frozen")),
        try call("extension", "resolveStartURL", widgetId: "browser", ExtensionEmpty()),
        // 3.9.0 (WOR-941): a selection's label from the browser widget's spot resolver, and whether a link stays in its tab.
        try call("extension", "resolveSelection", widgetId: "browser",
                 ExtensionPayload.ResolveSelection(spotId: "main", surface: nil, text: "let x = 1",
                                                   viewRect: ExtensionPayload.SpotRect(x: 10, y: 20, width: 120, height: 16),
                                                   pageURL: URL(string: "https://example.com/s-frozen"), pageTitle: "Page",
                                                   domContext: ["path": "Sources/A.swift"])),
        try call("extension", "isSamePage", widgetId: "browser",
                 ExtensionPayload.SamePageQuery(url: URL(string: "https://example.com/s-frozen/files")!,
                                                pageURL: URL(string: "https://example.com/s-frozen")!)),
        // 3.9.0 (WOR-940): the people a session's buttons are drawn for, and a press by one of them with Work42's one-time token.
        try call("extension", "viewers", widgetId: nil, ExtensionPayload.Viewers(viewers: [.solo, frozenReviewer])),
        try call("extension", "performIntent",
                 ExtensionPayload.PerformIntent(name: "run", params: [:], worktreePath: "/tmp/frozen", actor: frozenReviewer,
                                                confirmedTap: false, invocation: frozenInvocation)),
        // ... and the reviewer approving a per-viewer, audience-limited intent, then revoking it with a confirmed tap.
        try call("extension", "performIntent", widgetId: "approve",
                 ExtensionPayload.PerformIntent(name: "approvePlan", params: [:], worktreePath: "/tmp/frozen",
                                                actor: frozenReviewer, confirmedTap: false, invocation: frozenInvocation)),
        try call("extension", "performIntent", widgetId: "approve",
                 ExtensionPayload.PerformIntent(name: "approvePlan", params: [:], worktreePath: "/tmp/frozen",
                                                actor: frozenReviewer, confirmedTap: true, invocation: frozenInvocation)),
        // 3.9.0 (WOR-939): dictation commits a comment on a selection the counter's scene presented.
        try call("extension", "commitSelection",
                 ExtensionPayload.SelectionCommit(token: frozenSelectionToken, body: "dictated")),
        try call("extension", "backgroundStart", ExtensionPayload.BackgroundStart(taskId: "t-frozen")),
        try call("extension", "backgroundStop", ExtensionEmpty()),
        try call("extension", "hook", widgetId: nil,
                 ExtensionPayload.Hook(event: "onCreate", name: "frozen", worktreePath: "/tmp/frozen", params: [:])),
        try call("extension", "releaseSession", widgetId: nil, ExtensionEmpty()),
        // 4.3.0 (WOR-1137): the heavy resources are released while nothing uses them, and brought back.
        try call("extension", "trim", sessionId: nil, widgetId: nil, ExtensionPayload.ResourceDemand(epoch: 1)),
        try call("extension", "restore", sessionId: nil, widgetId: nil, ExtensionPayload.ResourceDemand(epoch: 2)),
    ]
}

/// Reads `payload` as this SDK's host reads the reply to host call `name`: what an extension of the frozen release answered.
private func readHostReply(_ name: ExtensionHostCallName, _ payload: Data) throws {
    switch name {
    case .handshake:
        _ = try ExtensionJSON.decode(ExtensionPayload.Handshake.self, from: payload)
    case .callTool:
        _ = try ExtensionJSON.decode(ExtensionPayload.ToolOutcome.self, from: payload)
    case .resolveStartURL:
        _ = try ExtensionJSON.decode(ExtensionPayload.OptionalBrowserStart.self, from: payload)
    case .resolveSelection:
        _ = try ExtensionJSON.decode(ExtensionPayload.OptionalResolvedAnnotation.self, from: payload)
    case .isSamePage:
        _ = try ExtensionJSON.decode(ExtensionPayload.SamePageAnswer.self, from: payload)
    case .cancelTool, .performIntent, .selectMenuOption, .openLink, .backgroundStart, .backgroundStop, .hook, .releaseSession,
         .activate, .viewers, .commitSelection, .trim, .restore:
        _ = try ExtensionJSON.decode(ExtensionEmpty.self, from: payload)
    }
}

// MARK: - Representative replies

/// What Work42 answers call `name` with, in this release's encoding: the reply's payload, as `ExtensionHostServer` wraps it,
/// and the items a call that opens a stream pushes. No `default`: a new call does not compile until it has a reply here, so a
/// freeze records one for every call (WOR-909, WOR-916). Fixed values only (no fresh UUID or date), so encodings compare.
@MainActor
// swiftlint:disable:next cyclomatic_complexity function_body_length
private func representativeReply(_ name: ExtensionCallName) throws -> FrozenReply {
    func reply(_ value: some Encodable, items: [any Encodable]? = nil) throws -> FrozenReply {
        FrozenReply(name: name.rawValue, reply: try .success(value), items: try items?.map { try ExtensionJSON.encode($0) })
    }
    let empty = ExtensionEmpty()
    let at = Date(timeIntervalSince1970: 1_800_000_000)
    let tab = UUID(uuidString: "00000000-0000-0000-0000-000000000042")!
    let builtIn = AudioInputDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", isDefault: true, transport: "builtIn")
    let usb = AudioInputDevice(uid: "AppleUSBAudioEngine:Acme:Mic:1", name: "Acme Mic", isDefault: false, transport: "usb")
    let zoom = MicrophoneClient(bundleId: "us.zoom.xos", name: "zoom.us", pid: 99)
    let reminder = Reminder(id: "r-1", listId: "l1", title: "Send the notes")
    let image = CapturedImage(file: URL(fileURLWithPath: "/tmp/frozen/shot.jpg"), width: 1280, height: 960, capturedAt: at)
    let presence = PresenceState(idleSeconds: 120, isScreenLocked: false, isDisplayAsleep: false, isSessionActive: true)

    switch name {
    // calls that answer nothing
    case .composerInsert, .composerAttach, .composerPresentCommentableSelection, .composerClearCommentableSelection,
         .shellStop, .intentsExecute, .storageSet, .storageDelete, .storageSetPerson, .storageDeletePerson,
         .widgetState, .widgetDismissPopover, .toolProgress, .pillPresent, .pillDismiss,
         .filesWrite, .filesRemove, .collaborationReport, .activityPing,
         .browserSetTabs, .browserSelectTab, .browserUpdateTab, .sceneBrowserSpot, .notificationsRemove, .streamCancel,
         .commentsAppend, .commentsRemove, .commentsUpdate, .commentsClear, .commentsPresentSelection, .commentsClearSelection,
         .collabReport:
        return try reply(empty)

    // comments and shared highlights (3.9.0)
    case .commentsWatch:
        return try reply(empty, items: [ExtensionPayload.CommentSnapshot(comments: [frozenDocumentComment])])
    case .collabWatch:
        return try reply(empty, items: [ExtensionRemoteSelections(selections: [frozenRemoteSelection])])

    // shell, storage, pill, tools, files
    case .shellRun:
        return try reply(WidgetShellResult(stdout: "hi\n", stderr: "", exitCode: 0))
    case .shellStart:
        return try reply(empty, items: [WidgetShellOutput.stdout("frozen\n"), WidgetShellOutput.stderr("warn\n"), WidgetShellOutput.exited(0)])
    case .storageGet:
        return try reply(ExtensionPayload.OptionalValue(value: .array([.string("a")])))
    case .storageList:
        return try reply(["items": WidgetJSONValue.array([.string("a")])])
    case .storagePerson:
        return try reply(ExtensionPayload.OptionalValue(value: .bool(true)))
    case .storagePeople:
        return try reply(["yan": WidgetJSONValue.bool(true)])
    case .pillIsPresented:
        return try reply(ExtensionPayload.Flag(value: true))
    case .toolsListTools:
        return try reply([WidgetToolInfo(server: "work42-session", name: "storage_get", description: "Reads a key.",
                                         inputSchema: .object(["key": .string("string")]))])
    case .toolsCall:
        return try reply(WidgetJSONValue.object(["value": .string("plan"), "count": .number(2)]))
    case .filesRead:
        return try reply(ExtensionPayload.Bytes(data: Data("hi".utf8)))
    case .filesList:
        return try reply([WidgetFileEntry(name: "a.md", isDirectory: false, size: 12, modifiedAt: Date(timeIntervalSince1970: 100))])
    case .filesWatch, .calendarChanges, .contactsChanges, .remindersChanges:
        return try reply(empty, items: [empty])

    // account, collaboration, host streams, browser
    case .accountCurrentUser:
        return try reply(ExtensionPayload.OptionalAccountUser(user: ExtensionPayload.AccountUser(
            displayName: "Ada", email: "ada@example.com", photoURL: URL(string: "https://example.com/ada.png"))))
    case .collaborationMembers:
        return try reply([WidgetCollaborator.solo])
    case .collaborationCursors:
        return try reply(empty, items: [[WidgetCursor(who: .solo, report: WidgetCursorReport(
            anchor: .text(path: "a.md", version: 1, line: 2, column: 3), isClick: true))]])
    case .streamsSubscribe:
        return try reply(empty, items: [ExtensionPayload.Bytes(data: Data("frame".utf8))])
    case .browserTabs:
        let state = BrowserTabsState(tabs: [BrowserTab(id: tab, url: URL(string: "https://example.com"), title: "Docs", icon: "globe")],
                                     activeTabId: tab, address: "https://example.com")
        return try reply(empty, items: [state])
    case .browserEvents:
        return try reply(empty, items: [BrowserEvent.newTabRequested, BrowserEvent.tabClosed(tab)])

    // permissions, audio, speech, calendar (3.3.0); input devices and microphone activity (3.6.0)
    case .permissionsStatus, .permissionsRequest:
        return try reply(ExtensionPayload.PermissionState(status: .granted))
    case .audioStartRecording:
        return try reply(empty, items: [AudioLevels(source: .microphone, level: 0.5)])
    case .audioStop:
        return try reply(ExtensionPayload.AudioStopped(files: [URL(fileURLWithPath: "/tmp/frozen/recordings/microphone.m4a")]))
    case .audioInputDevices:
        return try reply(ExtensionPayload.InputDevices(devices: [builtIn, usb]))
    case .audioInputDeviceChanges:
        return try reply(empty, items: [[builtIn], [builtIn, usb]])
    case .microphoneActivityWatch:
        return try reply(empty, items: [MicrophoneActivityEvent.snapshot([zoom]), MicrophoneActivityEvent.started(zoom),
                                        MicrophoneActivityEvent.stopped(zoom)])
    case .speechTranscribe:
        return try reply(ExtensionPayload.Segments(segments: [TranscriptSegment(start: 0, end: 1.5, text: "hello")]))
    case .speechLiveTranscript:
        return try reply(empty, items: [TranscriptSegment(start: 0, end: 1, text: "live", source: .microphone, isPartial: true),
                                        TranscriptSegment(start: 0, end: 1, text: "live words", source: .microphone)])
    case .calendarEvents:
        return try reply(ExtensionPayload.Events(events: [CalendarEvent(
            id: "e1", title: "Standup", start: at, end: at.addingTimeInterval(900), attendees: ["ada@example.com"], calendar: "Work")]))

    // disk read and automation (3.5.0)
    case .diskReadStat:
        return try reply(DiskEntry(name: "notes.txt", kind: .file, size: 42, modifiedAt: Date(timeIntervalSince1970: 1_000)))
    case .diskReadList:
        return try reply(DiskListing(entries: [DiskEntry(name: "a", kind: .directory), DiskEntry(name: "b", kind: .symlink, linkTarget: "/x")],
                                     nextCursor: "2"))
    case .diskReadRead:
        return try reply(DiskChunk(data: Data([1, 2, 3]), offset: 0, size: 3, isEnd: true))
    case .automationSend:
        return try reply(AppleEventReply(value: .list([.string("INBOX"), .int(3)])))

    // native services (3.7.0)
    case .contactsSearch:
        return try reply(ContactPage(contacts: [Contact(id: "c1", givenName: "Ada", familyName: "Lovelace",
                                                        emails: [ContactLabeledValue(label: "work", value: "ada@example.com")])],
                                     nextCursor: "next", limited: true))
    case .contactsGet:
        return try reply(ExtensionPayload.ContactList(contacts: [Contact(id: "c-1", givenName: "Ada")]))
    case .contactsMe:
        return try reply(ExtensionPayload.OptionalContact(contact: Contact(id: "me", givenName: "Yan")))
    case .remindersLists:
        return try reply(ExtensionPayload.ReminderLists(lists: [ReminderList(id: "l1", title: "Inbox", color: "#FF0000", source: "iCloud")]))
    case .remindersList:
        return try reply(ReminderPage(reminders: [reminder], nextCursor: "c"))
    case .remindersAdd, .remindersUpdate, .remindersComplete:
        return try reply(reminder)
    case .remindersDelete:
        return try reply(ReminderDeletion(id: "r-1", listId: "l1", title: "Send the notes"))
    case .cameraDevices:
        return try reply(ExtensionPayload.CameraDevices(devices: [CameraDevice(id: "c-1", name: "FaceTime HD Camera",
                                                                               position: "front", isDefault: true)]))
    case .cameraCapturePhoto:
        return try reply(CameraPhoto(data: Data([0xFF, 0xD8, 0xFF]), width: 640, height: 480, capturedAt: at))
    case .cameraScanCodes:
        return try reply(ExtensionPayload.CameraCodes(results: [CodeScanResult(symbology: "qr", payload: "https://work42.ai")]))
    case .photosAccessLevel:
        return try reply(ExtensionPayload.PhotoAccess(level: .limited))
    case .photosAlbums:
        return try reply(ExtensionPayload.PhotoAlbums(albums: [PhotoAlbum(id: "al-1", title: "Trip", count: 3)]))
    case .photosAssets:
        return try reply(PhotoPage(assets: [PhotoAsset(id: "a-1", mediaType: "image", createdAt: at, pixelWidth: 4032,
                                                       pixelHeight: 3024, isFavorite: true)], nextCursor: "50"))
    case .photosThumbnail:
        return try reply(ExtensionPayload.Bytes(data: Data([1, 2])))
    case .photosExport:
        return try reply(ExtensionPayload.PhotoExported(file: URL(fileURLWithPath: "/tmp/frozen/out/a-1.jpg")))
    case .pickerPickPhotos:
        return try reply(ExtensionPayload.Picked(files: [URL(fileURLWithPath: "/tmp/frozen/picked/IMG_1.jpg")]))
    case .pickerPickFiles:
        return try reply(ExtensionPayload.Picked(files: [URL(fileURLWithPath: "/tmp/frozen/picked/a.pdf")]))
    case .locationCurrent:
        return try reply(LocationFix(latitude: 40.4, longitude: -3.7, accuracyMeters: 5000, timestamp: at,
                                     place: LocationPlace(locality: "Madrid", country: "Spain", isoCountryCode: "ES",
                                                          timeZone: "Europe/Madrid")))
    case .bluetoothState:
        return try reply(ExtensionPayload.BluetoothState(state: "poweredOn"))
    case .bluetoothScan:
        return try reply(ExtensionPayload.BluetoothPeripherals(peripherals: [BluetoothPeripheral(id: "p-1", name: "HRM", rssi: -52,
                                                                                                 serviceUUIDs: ["180D"])]))
    case .mediaLibraryPlaylists:
        return try reply(ExtensionPayload.MediaPlaylists(playlists: [MediaPlaylist(id: "p1", name: "Focus", trackCount: 12, isSmart: false)]))
    case .mediaLibraryTracks:
        return try reply(MediaTrackPage(tracks: [MediaTrack(id: "t1", title: "Clair de lune", artist: "Debussy", durationSeconds: 300)],
                                        nextCursor: "50"))
    case .notificationsPost:
        return try reply(ExtensionPayload.NotificationId(id: "n-1"))
    case .notificationsPending:
        return try reply(ExtensionPayload.NotificationIds(ids: ["n-1"]))
    case .notificationsSettings:
        return try reply(PluginNotificationSettings(allowed: true, alertStyle: "banner", sound: true, badge: false))
    case .notificationsResponses:
        return try reply(empty, items: [PluginNotificationResponse(notificationId: "standup", actionId: "join", at: at)])
    case .foldersStat:
        return try reply(DiskEntry(name: "a.pdf", kind: .file, size: 3, modifiedAt: Date(timeIntervalSince1970: 1_000)))
    case .foldersList:
        return try reply(DiskListing(entries: [DiskEntry(name: "a.pdf", kind: .file, size: 3)], nextCursor: "1"))
    case .foldersRead:
        return try reply(DiskChunk(data: Data("abc".utf8), offset: 0, size: 3, isEnd: true))
    case .foldersCreate:
        return try reply(ExtensionPayload.FolderCreated(path: "/Users/ada/Downloads/a.pdf"))
    case .foldersWatch:
        return try reply(empty, items: [["a.pdf"]])
    case .screenCaptureWindows:
        return try reply(ExtensionPayload.ScreenWindows(windows: [ScreenWindow(
            id: 42, appBundleId: "com.apple.Safari", appName: "Safari", title: "Docs",
            frame: NativeRect(x: 0, y: 0, width: 800, height: 600), displayId: 1)]))
    case .screenCaptureCapture, .screenCapturePick:
        return try reply(image)
    case .accessibilityFocused:
        return try reply(AXSnapshot(appBundleId: "com.apple.mail", appName: "Mail", windowTitle: "Inbox", focusedRole: "AXTextArea",
                                    selectedText: "Hello"))
    case .accessibilityTree:
        return try reply(AXNode(role: "AXWindow", title: "Inbox", children: [AXNode(role: "AXButton", title: "Send")]))
    case .accessibilityFocusChanges:
        return try reply(empty, items: [AXSnapshot(appBundleId: "com.apple.mail", appName: "Mail")])
    case .presenceState:
        return try reply(presence)
    case .presenceChanges:
        return try reply(empty, items: [PresenceEvent(kind: PresenceEvent.snapshot, state: presence, at: at),
                                        PresenceEvent(kind: PresenceEvent.locked, at: at)])
    }
}

/// `representativeReply` for every call, by wire name.
@MainActor
private func representativeReplies() throws -> [String: FrozenReply] {
    Dictionary(uniqueKeysWithValues: try ExtensionCallName.allCases.map { ($0.rawValue, try representativeReply($0)) })
}

// MARK: - Driving the proxies

/// Drives every proxy once against `host`, so it records each call shape the release sends. Each typed result must decode
/// from the host's reply, and each stream must deliver, typed, every item `replies` pushes for it; what does not is returned,
/// one line per call.
@MainActor
// swiftlint:disable:next function_body_length
private func driveEveryProxy(_ host: FakeHost, replies: [String: FrozenReply]) async -> [String] {
    var failures: [String] = []
    func call<T>(_ name: ExtensionCallName, _ body: () async throws -> T) async -> T? {
        do { return try await body() } catch {
            failures.append("\(name.rawValue): \(error)")
            return nil
        }
    }
    // Reads the stream's items (at most 2 s), then drops it, which sends `stream.cancel`.
    func read<S: AsyncSequence & Sendable>(_ name: ExtensionCallName, _ stream: S) async {
        let expected = replies[name.rawValue]?.items?.count ?? 0
        guard expected > 0 else {
            try? await Task.sleep(for: .milliseconds(50))
            return
        }
        let reader = Task { () -> Result<Int, any Error> in
            var count = 0
            do {
                for try await _ in stream {
                    count += 1
                    if count == expected { break }
                }
                return .success(count)
            } catch {
                return .failure(error)
            }
        }
        let deadline = Task {
            try? await Task.sleep(for: .seconds(2))
            reader.cancel()
        }
        let outcome = await reader.value
        deadline.cancel()
        switch outcome {
        case .success(let count) where count == expected: break
        case .success(let count): failures.append("\(name.rawValue): \(count) of \(expected) items")
        case .failure(let error): failures.append("\(name.rawValue): \(error)")
        }
    }

    let services = ExtensionServices.session(channel: host.channel, sessionId: "s-frozen", widgetId: "counter",
                                             worktreePath: "/tmp/frozen")
    let scope = ExtensionServiceScope(channel: host.channel, sessionId: "s-frozen", widgetId: "counter")
    let background = ExtensionServices.background(channel: host.channel, sessionId: "s-frozen", widgetId: "counter",
                                                  taskId: "t-frozen")
    await call(.composerInsert) { try await services.composer.insert(text: "hi") }
    await call(.composerAttach) { try await services.composer.attach(sourceLabel: "a.swift", excerpt: "let a", body: "let a = 1") }
    await call(.composerPresentCommentableSelection) {
        try await services.composer.presentCommentableSelection(sourceLabel: "a.swift", excerpt: "let a")
    }
    await call(.composerClearCommentableSelection) { try await services.composer.clearCommentableSelection() }
    _ = await call(.shellRun) { try await services.shell.run(command: "echo frozen") }
    // 3.3.0: a timed run, a started command (opened as a host stream, read, then stopped) and writable session files.
    _ = await call(.shellRun) { try await services.shell.run(command: "echo frozen", timeout: .seconds(30)) }
    if let process = await call(.shellStart, { try await services.shell.start(command: "echo frozen") }) {
        await read(.shellStart, process.output)
        await process.stop()
    }
    await call(.filesWrite) { try await services.files.write("notes/a.md", data: Data("hi".utf8)) }
    await call(.filesRemove) { try await services.files.remove("notes/a.md") }
    await call(.intentsExecute) { try await services.intents.execute(id: "counter.run", params: ["n": .number(1)]) }
    _ = await call(.storageGet) { try await services.storage.get(namespace: "todos", key: "items") }
    _ = await call(.storageList) { try await services.storage.list(namespace: "todos") }
    await call(.storageSet) { try await services.storage.set(key: "todos/items", value: .array([.string("a")])) }
    await call(.storageDelete) { try await services.storage.delete(key: "todos/items") }
    _ = await call(.storagePerson) { try await services.storage.person(key: "todos/seen") }
    await call(.storageSetPerson) { try await services.storage.setPerson(key: "todos/seen", value: .bool(true)) }
    await call(.storageDeletePerson) { try await services.storage.deletePerson(key: "todos/seen") }
    _ = await call(.storagePeople) { try await services.storage.people(key: "todos/seen") }
    await call(.pillPresent) { try await services.pill.present(widgetId: "counter", sessionId: "s-frozen") }
    await call(.pillDismiss) { try await services.pill.dismiss(widgetId: "counter") }
    _ = await call(.pillIsPresented) { try await services.pill.isPresented(widgetId: "counter") }
    _ = await call(.toolsListTools) { try await services.tools.listTools() }
    _ = await call(.toolsCall) {
        try await services.tools.call(server: "work42-session", tool: "storage_get", arguments: ["key": .string("a/b")], session: nil)
    }
    _ = await call(.filesRead) { try await services.files.read("README.md") }
    _ = await call(.filesList) { try await services.files.list("docs") }
    if await ExtensionAccountProxy(scope: scope).currentUser() == nil { failures.append("account.currentUser: no user") }
    _ = await call(.collaborationMembers) { try await services.collaboration.members() }
    await call(.collaborationReport) { try await services.collaboration.report(nil) }
    await background.activity.ping()
    let browser = ExtensionBrowserTabsProxy(scope: scope)
    let tab = UUID(uuidString: "00000000-0000-0000-0000-000000000042")!
    await call(.browserSelectTab) { try await browser.selectTab(tab) }
    await call(.browserUpdateTab) { try await browser.updateTab(tab, title: "Docs", url: URL(string: "https://example.com"), icon: "globe") }
    await call(.browserSetTabs) { try await browser.setTabs([]) }
    // 3.8.0 (WOR-933): a scene's BrowserSurface reports its spot, as the scene sends it on its own connection; then the spot
    // leaves the view. Sent by the SDK, not a proxy: the scene's spots report through `channel`.
    let spots = ExtensionSceneSpots()
    spots.channel = host.channel
    spots.attached(widgetId: "counter", sessionId: "s-frozen", surface: nil)
    let page = HostBrowserSpotSpec(url: URL(string: "https://example.com/s-frozen")!, selector: "", dataStoreKey: "browser",
                                   title: "Page", icon: "globe")
    spots.report(spotId: "main", spec: page, frame: CGRect(x: 0, y: 44, width: 640, height: 400))
    // 3.9.0 (WOR-941): the surface was built with a selection resolver, so the spot is sent again with `hasSelectionResolver`.
    spots.setSelectionResolver({ ResolvedAnnotation(sourceLabel: "Page", excerpt: $0.text) }, spotId: "main")
    spots.report(spotId: "main", spec: page, frame: nil)
    await spots.flush()
    for sent in host.calls where sent.name == ExtensionCallName.sceneBrowserSpot.rawValue {
        _ = await call(.sceneBrowserSpot) { try ExtensionJSON.decode(ExtensionEmpty.self, from: replies[sent.name]?.reply.payload ?? Data()) }
    }
    // 3.3.0–3.6.0 capability services (frozen from 3.7.0 on, WOR-909): permissions, audio, speech, calendar, disk, automation.
    let permissions = ExtensionPermissionProxy(scope: scope)
    _ = await call(.permissionsStatus) { try await permissions.status(.microphone) }
    _ = await call(.permissionsRequest) { try await permissions.request(.calendars) }
    let audio = ExtensionAudioProxy(scope: scope)
    _ = await call(.audioInputDevices) { try await audio.inputDevices() }
    let requests = [AudioRecordingRequest(sources: [.microphone], directory: "recordings"),
                    AudioRecordingRequest(sources: [.microphone, .systemAudio], directory: "recordings",
                                          microphoneDevice: "BuiltInMicrophoneDevice")]
    for request in requests {
        if let recording = await call(.audioStartRecording, { try await audio.startRecording(request) }) {
            await read(.audioStartRecording, recording.levels)
            _ = await call(.audioStop) { try await recording.stop() }
        }
    }
    let speech = ExtensionSpeechProxy(scope: scope)
    _ = await call(.speechTranscribe) {
        try await speech.transcribe(file: URL(fileURLWithPath: "/tmp/frozen/recordings/mic.m4a"), locale: Locale(identifier: "en_US"))
    }
    let calendar = ExtensionCalendarProxy(scope: scope)
    _ = await call(.calendarEvents) {
        try await calendar.events(from: Date(timeIntervalSince1970: 1_800_000_000), to: Date(timeIntervalSince1970: 1_800_086_400))
    }
    let disk = ExtensionDiskReadProxy(scope: scope)
    _ = await call(.diskReadStat) { try await disk.stat(path: "~/Documents/notes.txt") }
    _ = await call(.diskReadList) { try await disk.list(path: "~/Documents", cursor: "c", limit: 10) }
    _ = await call(.diskReadRead) { try await disk.read(path: "~/Documents/notes.txt", offset: 0, length: 16) }
    _ = await call(.automationSend) {
        try await ExtensionAutomationProxy(scope: scope).send(AppleEventRequest(target: "com.apple.mail", eventClass: "core", eventID: "getd"))
    }
    // 3.7.0 native services (WOR-903), one object behind `WidgetCapabilities.native`.
    let native = ExtensionNativeProxy(scope: scope)
    _ = await call(.contactsSearch) { try await native.search(ContactQuery(text: "Ada", fields: [.name, .emails], cursor: "c", limit: 10)) }
    _ = await call(.contactsGet) { try await native.contacts(ids: ["c-1"], fields: [.name]) }
    _ = await call(.contactsMe) { try await native.me(fields: [.name, .emails]) }
    _ = await call(.remindersLists) { try await native.lists() }
    _ = await call(.remindersList) { try await native.reminders(ReminderQuery(listIds: ["l1"], completed: false)) }
    _ = await call(.remindersAdd) { try await native.add(ReminderDraft(title: "Send the notes")) }
    _ = await call(.remindersUpdate) { try await native.update(id: "r-1", ReminderUpdate(title: "Send the notes", clearDue: true)) }
    _ = await call(.remindersComplete) { try await native.complete(id: "r-1", completed: true) }
    _ = await call(.remindersDelete) { try await native.delete(id: "r-1") }
    _ = await call(.cameraDevices) { try await native.devices() }
    _ = await call(.cameraCapturePhoto) { try await native.capturePhoto(CameraPhotoRequest(device: "c-1", maxDimension: 800)) }
    _ = await call(.cameraScanCodes) { try await native.scanCodes(device: "c-1", timeoutSeconds: 5) }
    _ = await call(.photosAccessLevel) { try await native.accessLevel() }
    _ = await call(.photosAlbums) { try await native.albums() }
    _ = await call(.photosAssets) { try await native.assets(PhotoQuery(limit: 20)) }
    _ = await call(.photosThumbnail) { try await native.thumbnail(id: "a-1", maxDimension: 200) }
    _ = await call(.photosExport) { try await native.export(PhotoExportRequest(id: "a-1", directory: "out")) }
    _ = await call(.pickerPickPhotos) { try await native.pickPhotos(limit: 2, directory: "picked") }
    _ = await call(.pickerPickFiles) { try await native.pickFiles(types: ["public.pdf"], limit: 1, directory: "picked") }
    _ = await call(.locationCurrent) {
        try await native.current(LocationRequest(precision: .neighbourhood, maxAgeSeconds: 60, includePlace: true))
    }
    let bluetoothState: String? = await call(.bluetoothState) { try await native.state() }
    _ = bluetoothState
    _ = await call(.bluetoothScan) { try await native.scan(BluetoothScanRequest(serviceUUIDs: ["180D"], durationSeconds: 3)) }
    _ = await call(.mediaLibraryPlaylists) { try await native.playlists() }
    _ = await call(.mediaLibraryTracks) { try await native.tracks(MediaTrackQuery(text: "lune", playlistId: "p1", limit: 50)) }
    _ = await call(.notificationsPost) { try await native.post(PluginNotificationRequest(title: "Meeting in 2 min")) }
    await call(.notificationsRemove) { try await native.remove(ids: ["n-1"]) }
    _ = await call(.notificationsPending) { try await native.pending() }
    _ = await call(.notificationsSettings) { try await native.settings() }
    _ = await call(.foldersStat) { try await native.item(at: "~/Downloads/a.pdf") }
    _ = await call(.foldersList) { try await native.list(folder: "~/Downloads", cursor: "c", limit: 10) }
    _ = await call(.foldersRead) { try await native.read(file: "~/Downloads/a.pdf", offset: 0, length: 16) }
    _ = await call(.foldersCreate) {
        try await native.create(FolderCreateRequest(folder: "~/Downloads", name: "a.pdf", source: .data(Data("x".utf8))))
    }
    _ = await call(.screenCaptureWindows) { try await native.windows() }
    _ = await call(.screenCaptureCapture) { try await native.capture(ScreenCaptureRequest(target: .window(42), maxDimension: 1000)) }
    _ = await call(.screenCapturePick) { try await native.capture(ScreenCaptureRequest(target: .picker)) }
    _ = await call(.accessibilityFocused) { try await native.focused() }
    _ = await call(.accessibilityTree) { try await native.focusedWindowTree(AXTreeRequest(maxDepth: 2, maxNodes: 10, includeValues: true)) }
    let presenceState: PresenceState? = await call(.presenceState) { try await native.state() }
    _ = presenceState
    // 3.9.0 (WOR-939): a scene's document comments, its selection for dictation and this person's highlight, as the SDK sends them.
    let comments = ExtensionCommentsProxy(scope: scope)
    let documentId = frozenDocumentComment.id
    await call(.commentsAppend) { try await comments.append(frozenDocumentComment) }
    await call(.commentsUpdate) { try await comments.update(id: documentId, body: "Why not?") }
    await call(.commentsRemove) { try await comments.remove(id: documentId) }
    await call(.commentsClear) { try await comments.clear(ids: [documentId]) }
    await call(.commentsPresentSelection) {
        try await comments.presentSelection(ExtensionPayload.SelectionPresent(token: frozenSelectionToken, sourceLabel: "spec:3–5",
                                                                              excerpt: "Alpha bravo", surface: nil))
    }
    await call(.commentsClearSelection) { try await comments.clearSelection(token: frozenSelectionToken) }
    let collab = ExtensionCollabProxy(scope: scope)
    await call(.collabReport) {
        try await collab.report(ExtensionPayload.CollabReport(
            selection: ExtensionSharedSelection(place: ExtensionSharedPlace(session: "s-frozen", widget: "layout-counter"),
                                                start: ExtensionQuote(quote: "Alpha", prefix: "", suffix: " bravo")),
            activity: "typing"))
    }
    await call(.collabReport) { try await collab.report(ExtensionPayload.CollabReport(selection: nil, activity: nil)) }
    // 3.9.0 (WOR-940): a call made while a press runs carries Work42's one-time token, and the state of a per-viewer intent
    // carries each viewer's title, enabled and confirmed state (read as the state pusher reads it).
    let press = ExtensionInvocation(id: frozenInvocation)
    await ExtensionInvocation.$current.withValue(press) {
        await call(.storageSetPerson) { try await services.storage.setPerson(key: "plan/reviewed", value: .bool(true)) }
    }
    press.end()
    let approval = FrozenApprovalWidget()
    let viewerState = ExtensionPayload.WidgetState(intents: approval.intents.map {
        ExtensionIntentState(reading: $0, viewers: [.solo, frozenReviewer])
    })
    await call(.widgetState) {
        try await host.channel.call("widget", "state", sessionId: "s-frozen", widgetId: "approve", payload: viewerState)
    }
    // Streams: subscribing sends the call; each is read, then dropped, which sends `stream.cancel`.
    await read(.commentsWatch, comments.watch())
    await read(.collabWatch, collab.watch())
    let recordingId = UUID(uuidString: "00000000-0000-0000-0000-000000000043")!
    await read(.filesWatch, services.files.watch("docs"))
    await read(.collaborationCursors, services.collaboration.cursors())
    await read(.streamsSubscribe, ExtensionStreamProxy(scope: scope).subscribe(session: "s-frozen", widget: "counter", stream: "events"))
    await read(.browserTabs, browser.tabs)
    await read(.browserEvents, browser.events)
    await read(.audioInputDeviceChanges, audio.inputDeviceChanges())
    await read(.microphoneActivityWatch, audio.microphoneActivity(bundleIds: nil))
    await read(.microphoneActivityWatch, audio.microphoneActivity(bundleIds: ["us.zoom.xos"]))
    await read(.speechLiveTranscript, speech.liveTranscript(of: recordingId))
    await read(.speechLiveTranscript, speech.liveTranscript(of: recordingId, partialResults: true))
    await read(.calendarChanges, calendar.changes())
    await read(.contactsChanges, native.contactChanges())
    await read(.remindersChanges, native.reminderChanges())
    await read(.notificationsResponses, native.responses())
    await read(.foldersWatch, native.watch(folder: "~/Downloads"))
    await read(.accessibilityFocusChanges, native.focusChanges())
    await read(.presenceChanges, native.changes(idleThresholdSeconds: 60))
    try? await Task.sleep(for: .milliseconds(200))
    return failures
}

// MARK: - Comparing encodings

/// Keys whose value is new on every call or release (a stream's fresh id, the sender's SDK version): only their presence counts.
nonisolated private let volatileKeys: Set<String> = ["streamId", "sdkVersion"]

nonisolated private func json(_ data: Data?) -> Any? {
    data.flatMap { try? JSONSerialization.jsonObject(with: $0, options: [.fragmentsAllowed]) }
}

nonisolated private func isBool(_ number: NSNumber) -> Bool { CFGetTypeID(number) == CFBooleanGetTypeID() }

/// Whether `current` still says everything `frozen` said: each frozen key, with a value it covers, and each frozen array
/// element, covered by its own element of the current array, in any order (a `Set` encodes in no fixed order). What `current`
/// adds (a key, a longer list) is what a decoder of the frozen release ignores or reads as more data; a renamed or removed
/// key, a changed value or a changed type fails.
nonisolated private func covers(_ current: Any?, _ frozen: Any?) -> Bool {
    switch (current, frozen) {
    case (_, nil):
        return true
    case let (current as [String: Any], frozen as [String: Any]):
        return frozen.allSatisfy { key, value in
            guard let mine = current[key] else { return false }
            return volatileKeys.contains(key) || covers(mine, value)
        }
    case let (current as [Any], frozen as [Any]):
        var unused = Array(current.indices)
        for element in frozen {
            guard let match = unused.firstIndex(where: { covers(current[$0], element) }) else { return false }
            unused.remove(at: match)
        }
        return true
    case let (current as NSNumber, frozen as NSNumber):
        return isBool(current) == isBool(frozen) && current == frozen
    case let (current as String, frozen as String):
        return current == frozen
    case (is NSNull, is NSNull):
        return true
    default:
        return false
    }
}

/// Whether `current` is the call `frozen` was: the same name, session and widget, the same scope when the frozen call named one
/// (`agent` is 3.6.0; a call without it is a tile's, or an older extension's, which the host still answers), the same press
/// token when the frozen call carried one (`invocation` is 3.9.0), a request id when it had one, and a payload that covers the
/// frozen one.
nonisolated private func sameCall(_ current: ExtensionCall, _ frozen: ExtensionCall) -> Bool {
    current.name == frozen.name && current.sessionId == frozen.sessionId && current.widgetId == frozen.widgetId
        && (frozen.agent == nil || current.agent == frozen.agent)
        && (frozen.invocation == nil || current.invocation == frozen.invocation)
        && (current.requestId != nil) == (frozen.requestId != nil)
        && covers(json(current.payload), json(frozen.payload))
}

/// The release a frozen `extension` directory belongs to (`3.7.1`).
nonisolated private func release(_ dir: URL) -> String { dir.deletingLastPathComponent().lastPathComponent }

/// The release as numbers, for ordering releases.
nonisolated private func versionNumbers(_ dir: URL) -> [Int] {
    release(dir).split(separator: ".").compactMap { Int($0) }
}

// MARK: - Tests

@Suite("Frozen wire (compat fixture)", .serialized)
@MainActor
struct FrozenWireTests {

    @Test("freeze this release's wire (only with WORK42_FREEZE_WIRE=1)",
          .enabled(if: ProcessInfo.processInfo.environment["WORK42_FREEZE_WIRE"] == "1"))
    func freeze() async throws {
        let out = compatRoot.appendingPathComponent("\(Work42SDKCompatibility.version)/extension")
        #expect(!FileManager.default.fileExists(atPath: out.path), "a frozen fixture is never rebuilt")
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

        let replies = try representativeReplies()
        let proxyHost = replyingHost(replies)
        let failures = await driveEveryProxy(proxyHost, replies: replies)
        try #require(failures.isEmpty, "a proxy cannot read its reply: \(failures)")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(proxyHost.calls).write(to: out.appendingPathComponent("extension-calls.json"))
        try encoder.encode(replies.values.sorted { $0.name < $1.name }).write(to: out.appendingPathComponent("extension-replies.json"))

        let host = answeringHost()
        let runtime = frozenRuntime(host)
        var exchanges: [FrozenExchange] = []
        for call in try hostCalls() {
            exchanges.append(FrozenExchange(call: call, reply: await runtime.handle(call)))
        }
        try encoder.encode(exchanges).write(to: out.appendingPathComponent("host-calls.json"))
        try encoder.encode(try sceneCalls()).write(to: out.appendingPathComponent("scene-calls.json"))
    }

    /// Every compatible frozen release with an extension half, oldest first.
    private static var frozenVersions: [URL] {
        let versions = (try? FileManager.default.contentsOfDirectory(at: compatRoot, includingPropertiesForKeys: nil)) ?? []
        return versions
            .filter { Work42SDKCompatibility.accepts(pluginSDK: $0.lastPathComponent) }
            .map { $0.appendingPathComponent("extension") }
            .filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("host-calls.json").path) }
            .sorted { versionNumbers($0).lexicographicallyPrecedes(versionNumbers($1)) }
    }

    /// The frozen releases that also froze the host's replies (3.7.1 and later).
    private static var versionsWithReplies: [URL] {
        frozenVersions.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("extension-replies.json").path) }
    }

    private static func replies(in dir: URL) throws -> [FrozenReply] {
        try JSONDecoder().decode([FrozenReply].self, from: Data(contentsOf: dir.appendingPathComponent("extension-replies.json")))
    }

    /// Calls the runtime sends on its own (a widget surface's state, a popover's dismissal, a tool's progress), not through a
    /// service a plugin calls; the frozen host calls and the surfaces tests cover them.
    private static let runtimeOnlyCalls: Set<ExtensionCallName> = [.widgetState, .widgetDismissPopover, .toolProgress]

    // MARK: Coverage: a new call or reply cannot be left out of the next freeze

    @Test("driving every proxy sends every call a plugin can make, so a freeze records them all (WOR-909)")
    func everyPluginCallIsDriven() async throws {
        let replies = try representativeReplies()
        let host = replyingHost(replies)
        _ = await driveEveryProxy(host, replies: replies)
        let sent = Set(host.calls.compactMap { ExtensionCallName(rawValue: $0.name) })
        let missing = ExtensionCallName.allCases.filter { !sent.contains($0) && !Self.runtimeOnlyCalls.contains($0) }
        #expect(missing.isEmpty, "add these to driveEveryProxy: \(missing.map(\.rawValue))")
    }

    @Test("every proxy reads the reply this release's host gives it, and every stream its items (WOR-909)")
    func everyRepresentativeReplyIsRead() async throws {
        let replies = try representativeReplies()
        let failures = await driveEveryProxy(replyingHost(replies), replies: replies)
        #expect(failures.isEmpty, "\(failures)")
    }

    @Test("the frozen host calls send every call the runtime answers (WOR-916)")
    func everyHostCallIsFrozen() throws {
        let sent = Set(try hostCalls().map(\.name))
        let missing = ExtensionHostCallName.allCases.filter { !sent.contains($0.rawValue) }
        #expect(missing.isEmpty, "add these to hostCalls: \(missing.map(\.rawValue))")
    }

    @Test("the freeze records the 3.9.0 changed payloads: a spot with a resolver, the intents' audience, agents, confirmed tap and per-viewer flags, a call stamped with a press's token, and per-viewer state (WOR-940, WOR-941)")
    func changedPayloadsAreFrozen() async throws {
        let replies = try representativeReplies()
        let host = replyingHost(replies)
        _ = await driveEveryProxy(host, replies: replies)
        #expect(host.calls.contains { $0.invocation == frozenInvocation }, "no call carries the press's invocation")
        #expect(host.calls.contains {
            $0.name == ExtensionCallName.sceneBrowserSpot.rawValue
                && (try? ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: $0.payload))?.hasSelectionResolver == true
        }, "no scene.browserSpot with hasSelectionResolver")
        let state = try #require(host.calls.first { $0.name == ExtensionCallName.widgetState.rawValue })
        let intents = try ExtensionJSON.decode(ExtensionPayload.WidgetState.self, from: state.payload).intents
        #expect(intents.contains { $0.viewers?.count == 2 }, "no per-viewer widget.state")

        let reply = await frozenRuntime(answeringHost()).handle(try #require(try hostCalls().first))
        let described = try ExtensionJSON.decode(ExtensionPayload.Handshake.self, from: reply.payload ?? Data()).widgets
            .flatMap(\.intents)
        #expect(described.contains { $0.audience != nil && $0.hasConfirmedTap == true && $0.perViewer == true })
        #expect(described.contains { $0.agentsAllowed == true })
    }

    @Test("every host call the freeze sends reaches its handler: a tool runs, a menu choice is made (WOR-916)")
    func everyHostCallSucceeds() async throws {
        // `counter` has no link intent and no background agent: those two are frozen as errors since 3.2.0, and kept as errors.
        let frozenAsErrors: Set<String> = [ExtensionHostCallName.openLink.rawValue, ExtensionHostCallName.backgroundStart.rawValue]
        let host = answeringHost()
        let runtime = frozenRuntime(host)
        for call in try hostCalls() {
            let reply = await runtime.handle(call)
            #expect((reply.error != nil) == frozenAsErrors.contains(call.name), "\(call.name) → \(reply.error?.message ?? "")")
            if call.name == ExtensionHostCallName.callTool.rawValue {
                let outcome = try ExtensionJSON.decode(ExtensionPayload.ToolOutcome.self, from: reply.payload ?? Data())
                #expect(outcome.result != nil && outcome.failure == nil, "\(String(describing: outcome.failure))")
            }
        }
    }

    @Test("at least one release has a frozen extension wire")
    func fixturesExist() {
        #expect(!Self.frozenVersions.isEmpty, "expected Fixtures/compat/<version>/extension/ next to this package")
    }

    @Test("once replies are frozen, every later release freezes them, with one for each call it froze (WOR-916)")
    func frozenRepliesAreComplete() throws {
        guard let first = Self.versionsWithReplies.first else { return }
        for dir in Self.frozenVersions where !versionNumbers(dir).lexicographicallyPrecedes(versionNumbers(first)) {
            let file = dir.appendingPathComponent("extension-replies.json")
            #expect(FileManager.default.fileExists(atPath: file.path), "\(dir.path) has no extension-replies.json")
        }
        for dir in Self.versionsWithReplies {
            let answered = Set(try Self.replies(in: dir).map(\.name))
            let calls = try JSONDecoder().decode([ExtensionCall].self,
                                                 from: Data(contentsOf: dir.appendingPathComponent("extension-calls.json")))
            let missing = Set(calls.map(\.name)).subtracting(answered)
            #expect(missing.isEmpty, "\(dir.path): no frozen reply for \(missing.sorted())")
        }
    }

    // MARK: Replay: the frozen wire against this SDK

    @Test("every frozen host call is still understood: none is unsupported or unreadable, and its encoding holds (WOR-916)")
    func frozenHostCallsReplay() async throws {
        let current = try hostCalls()
        for dir in Self.frozenVersions {
            let exchanges = try JSONDecoder().decode([FrozenExchange].self,
                                                     from: Data(contentsOf: dir.appendingPathComponent("host-calls.json")))
            let host = answeringHost()
            let runtime = frozenRuntime(host)
            for exchange in exchanges {
                let name = try #require(ExtensionHostCallName(rawValue: exchange.call.name), "\(dir.path): \(exchange.call.name)")
                let reply = await runtime.handle(exchange.call)
                let message = reply.error?.message ?? ""
                #expect(!message.contains("not supported") && !message.contains("could not be read"),
                        "\(dir.path): \(exchange.call.name) → \(message)")
                // A call the frozen runtime answered must still succeed, and vice versa.
                #expect((reply.error == nil) == (exchange.reply.error == nil), "\(dir.path): \(exchange.call.name)")
                // This SDK's host still sends what the frozen extension reads ...
                #expect(current.contains { sameCall($0, exchange.call) }, "\(dir.path): \(exchange.call.name) request changed")
                guard exchange.reply.error == nil else { continue }
                // ... reads what the frozen extension answered, and this runtime still answers it that way.
                #expect(throws: Never.self, "\(dir.path): \(exchange.call.name) reply unreadable") {
                    try readHostReply(name, exchange.reply.payload ?? Data("{}".utf8))
                }
                #expect(covers(json(reply.payload), json(exchange.reply.payload)), "\(dir.path): \(exchange.call.name) reply changed")
            }
        }
    }

    @Test("every frozen extension call still decodes, and each non-idempotent one carries a request id")
    func frozenExtensionCallsDecode() throws {
        for dir in Self.frozenVersions {
            let calls = try JSONDecoder().decode([ExtensionCall].self,
                                                 from: Data(contentsOf: dir.appendingPathComponent("extension-calls.json")))
            #expect(!calls.isEmpty)
            for call in calls {
                #expect((call.requestId != nil) == ExtensionCall.nonIdempotentMethods.contains(call.name),
                        "\(dir.path): \(call.name)")
            }
            let scene = try JSONDecoder().decode([ExtensionCall].self,
                                                 from: Data(contentsOf: dir.appendingPathComponent("scene-calls.json")))
            for call in scene {
                _ = try ExtensionJSON.decode(ExtensionPayload.SessionContext.self, from: call.payload)
            }
        }
    }

    @Test("this SDK's proxies still send everything each frozen extension call said (WOR-909)")
    func frozenExtensionCallsKeepTheirEncoding() async throws {
        let replies = try representativeReplies()
        let host = replyingHost(replies)
        _ = await driveEveryProxy(host, replies: replies)
        let current = host.calls
        for dir in Self.frozenVersions {
            let calls = try JSONDecoder().decode([ExtensionCall].self,
                                                 from: Data(contentsOf: dir.appendingPathComponent("extension-calls.json")))
            for frozen in calls {
                #expect(current.contains { sameCall($0, frozen) }, "\(release(dir)): \(frozen.name) request changed")
            }
        }
    }

    @Test("this SDK's proxies read every frozen reply and every frozen stream item (WOR-909, WOR-916)")
    func frozenRepliesAreRead() async throws {
        for dir in Self.versionsWithReplies {
            let frozen = try Self.replies(in: dir)
            // A call newer than the release gets this release's reply, so the drive gets through; only frozen ones count.
            var replies = try representativeReplies()
            for reply in frozen { replies[reply.name] = reply }
            let names = Set(frozen.map(\.name))
            let failures = await driveEveryProxy(replyingHost(replies), replies: replies)
                .filter { line in names.contains { line.hasPrefix("\($0):") } }
            #expect(failures.isEmpty, "\(release(dir)): \(failures)")
        }
    }

    @Test("this SDK's host still answers everything each frozen reply said (WOR-909, WOR-916)")
    func frozenRepliesKeepTheirEncoding() throws {
        let current = try representativeReplies()
        for dir in Self.versionsWithReplies {
            for frozen in try Self.replies(in: dir) {
                let label = "\(release(dir)): \(frozen.name)"
                guard let mine = current[frozen.name] else {
                    Issue.record("\(label) has no reply any more")
                    continue
                }
                #expect((mine.reply.error == nil) == (frozen.reply.error == nil), "\(label)")
                #expect(covers(json(mine.reply.payload), json(frozen.reply.payload)), "\(label) reply changed")
                let items = mine.items ?? [], frozenItems = frozen.items ?? []
                #expect(items.count >= frozenItems.count, "\(label) pushes fewer items")
                for (index, pair) in zip(items, frozenItems).enumerated() {
                    #expect(covers(json(pair.0), json(pair.1)), "\(label) item \(index) changed")
                }
            }
        }
    }

    // MARK: Version skew: this release against the one before it

    /// The newest frozen release in this major before this SDK: what an older compatible extension or host knows.
    private static var previousRelease: URL? {
        let current = Work42SDKCompatibility.version.split(separator: ".").compactMap { Int($0) }
        return frozenVersions.last { versionNumbers($0).lexicographicallyPrecedes(current) }
    }

    @Test("an extension built with the previous release answers each newer host call 'not supported', and the host link falls back (WOR-942)",
          .enabled { await previousRelease != nil })
    func olderExtensionAgainstThisHost() async throws {
        let previous = try #require(Self.previousRelease)
        let exchanges = try JSONDecoder().decode([FrozenExchange].self,
                                                 from: Data(contentsOf: previous.appendingPathComponent("host-calls.json")))
        let known = Set(exchanges.map(\.call.name))
        let added = ExtensionHostCallName.allCases.filter { !known.contains($0.rawValue) }
        // The older runtime: the calls it froze reach a real runtime; anything newer gets the reply an older runtime gives.
        let runtime = frozenRuntime(answeringHost())
        let older = ClosureExtensionTransport { data, reply in
            guard let call = try? ExtensionJSON.decode(ExtensionCall.self, from: data) else { reply(nil); return }
            guard known.contains(call.name) else {
                reply(try? ExtensionJSON.encode(ExtensionReply(error: .unsupported(call))))
                return
            }
            Task { @MainActor in reply(try? ExtensionJSON.encode(await runtime.handle(call))) }
        }
        let link = ExtensionHostLink(transport: older)
        let page = URL(string: "https://example.com/s-frozen")!
        for name in added {
            switch name {
            case .resolveSelection:
                let selection = WebSelection(text: "let x = 1", viewRect: CGRect(x: 0, y: 0, width: 10, height: 10), pageURL: page,
                                             pageTitle: "Page", domContext: [:])
                #expect(await link.resolveSelection(selection, spotId: "main", surface: nil, widgetId: "browser",
                                                    sessionId: "s-frozen") == nil, "the page title labels it")
            case .isSamePage:
                #expect(await !link.isSamePage(page.appendingPathComponent("files"), as: page, widgetId: "browser",
                                               sessionId: "s-frozen"), "the link opens a new tab")
            case .commitSelection:
                #expect(await !link.commitSelection(token: frozenSelectionToken, body: "dictated", widgetId: "counter",
                                                    sessionId: "s-frozen"), "Work42 appends the widget comment itself")
            case .viewers:
                // Work42 ignores this error: the older extension's buttons read the same for everyone, as before.
                await #expect(throws: WidgetServiceError.self) {
                    try await link.sendViewers([.solo, frozenReviewer], sessionId: "s-frozen")
                }
            case .trim, .restore:
                // Work42 never sends these to an extension whose handshake lacks `resourceDemandV1` (an older one's does); were one
                // sent, the answer is an error and the extension keeps everything, as before.
                let call = try ExtensionCall.make(service: "extension", method: name == .trim ? "trim" : "restore", sessionId: nil,
                                                  widgetId: nil, payload: ExtensionPayload.ResourceDemand(epoch: 1))
                await #expect(throws: WidgetServiceError.self) {
                    _ = try await link.send(call, kind: .ui, as: ExtensionEmpty.self)
                }
            default:
                Issue.record("\(name.rawValue) is new since \(release(previous)): test how the host falls back when an older extension does not know it")
            }
        }
    }

    @Test("against a host of the previous release, every newer call fails at once with its 'not supported' answer, and nothing older does (WOR-942)",
          .enabled { await previousRelease != nil })
    func thisExtensionAgainstOlderHost() async throws {
        let previous = try #require(Self.previousRelease)
        // Never in practice: such a host does not load this release's plugins. The wire still fails fast and names the call.
        #expect(!Work42SDKCompatibility.accepts(pluginSDK: Work42SDKCompatibility.version, hostSDK: release(previous)))
        let known = Set(try Self.replies(in: previous).map(\.name)).union(Self.runtimeOnlyCalls.map(\.rawValue))
        let replies = try representativeReplies()
        let added = Set(replies.keys).subtracting(known)
        let host = replyingHost(replies)
        let answer = host.answer
        host.answer = { call in known.contains(call.name) ? answer(call) : ExtensionReply(error: .unsupported(call)) }
        let failures = await driveEveryProxy(host, replies: replies)
        let failed = Set(failures.compactMap { $0.split(separator: ":").first.map(String.init) })
        #expect(failed == added, "failed: \(failed.sorted()), new: \(added.sorted())")
        for line in failures {
            let name = String(line.prefix { $0 != ":" })
            // A stream's subscription failing ends it with no items; any other call throws the host's answer.
            if replies[name]?.items?.isEmpty == false { continue }
            #expect(line.contains("not supported"), "\(line)")
        }
    }

    @Test("covers: added keys and longer lists pass; a renamed key, a changed value or type fails")
    func coversRules() throws {
        func object(_ text: String) -> Any? { json(Data(text.utf8)) }
        #expect(covers(object(#"{"a":1,"b":[1,2],"c":"x"}"#), object(#"{"a":1,"b":[1]}"#)))
        #expect(covers(object(#"{"streamId":"B","sdkVersion":"3.8.0"}"#), object(#"{"streamId":"A","sdkVersion":"3.7.1"}"#)))
        #expect(!covers(object(#"{"b":1}"#), object(#"{"a":1}"#)))
        #expect(!covers(object(#"{"a":2}"#), object(#"{"a":1}"#)))
        #expect(!covers(object(#"{"a":true}"#), object(#"{"a":1}"#)))
        #expect(!covers(object(#"{"a":"1"}"#), object(#"{"a":1}"#)))
        #expect(covers(object(#"{"a":["name","emails"]}"#), object(#"{"a":["emails","name"]}"#)))
        #expect(!covers(object(#"{"a":[1]}"#), object(#"{"a":[1,2]}"#)))
        #expect(!covers(object(#"{"a":[1,1]}"#), object(#"{"a":[1,2]}"#)))
        #expect(!covers(object(#"{"a":{"x":1}}"#), object(#"{"a":{"y":1}}"#)))
    }
}
