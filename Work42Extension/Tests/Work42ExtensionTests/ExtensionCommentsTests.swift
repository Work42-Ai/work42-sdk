// ExtensionCommentsTests.swift — comments, dictation and shared highlights across the process boundary (SDK 3.9.0, WOR-939).
//
// A fake Work42 (`FakeHost`) on an in-memory channel, and real scenes: `Work42SceneModel.attach` runs as ExtensionKit runs it, and
// the scene's content is drawn in a real window, so the SDK text surfaces in it select, comment and share exactly as in an extension.
// The registry and the hub are the process's, so every suite here runs inside one serialized suite.

import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
import Work42PluginKit
@_spi(Work42Host) import Work42UI
@testable import Work42Extension

// MARK: - Fixtures

/// A widget whose tile is what the test gives it.
@MainActor
private final class SceneTextWidget: Work42Widget {
    let id: String
    let title: String
    let icon = "doc.text"
    let linkIntents: [WidgetLinkIntentSpec] = []
    let collaboration: WidgetCollaboration
    private let content: @MainActor () -> AnyView

    init(id: String, collaboration: WidgetCollaboration, content: @escaping @MainActor () -> AnyView) {
        self.id = id
        self.title = id.capitalized
        self.collaboration = collaboration
        self.content = content
    }

    func makeView(services: SessionServices) -> AnyView { content() }
}

/// What each widget of the test runtime shows, by widget id; read when its scene attaches.
@MainActor
private enum SceneContent {
    static var views: [String: @MainActor () -> AnyView] = [:]
}

/// The runtime every test uses: `notes` and `outline` (shared), `mine` (personal), `sim` (hosted), `pages` (a browser).
@MainActor
private func makeRuntime(_ host: FakeHost) -> Work42ExtensionRuntime {
    func widget(_ id: String, _ collaboration: WidgetCollaboration = .default) -> ExtensionWidgetFactory {
        ExtensionWidgetFactory(id) {
            SceneTextWidget(id: id, collaboration: collaboration) { SceneContent.views[id]?() ?? AnyView(Color.clear) }
        }
    }
    let runtime = Work42ExtensionRuntime(
        widgets: [widget("notes"), widget("outline"), widget("mine", .personal(agentControl: .never)),
                  widget("sim", .hosted(input: .viewOnly)), widget("pages")],
        sessionHooks: nil)
    runtime.connect(host.channel)
    return runtime
}

/// Attaches `model` as Work42 does: `scene.attach` with the session context, after the scene's view took the model.
@MainActor
@discardableResult
private func attach(_ model: Work42SceneModel, _ runtime: Work42ExtensionRuntime, widget: String, session: String,
                    place: ExtensionSharedPlace? = nil, context: WidgetCommentContext? = nil,
                    hostBrowser: Bool? = nil) async throws -> ExtensionReply {
    model.viewArrived()
    let call = try ExtensionCall.make(
        service: "scene", method: "attach", sessionId: session, widgetId: widget,
        payload: ExtensionPayload.SessionContext(worktreePath: "/tmp/\(session)", surface: nil, hostBrowser: hostBrowser,
                                                 place: place, commentContext: context))
    return await model.attach(call, runtime: runtime)
}

/// A scene's content, drawn in a window.
@MainActor
private final class SceneWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
    private(set) var host: NSHostingView<AnyView>?

    init(_ model: Work42SceneModel) {
        _ = NSApplication.shared
        let host = NSHostingView(rootView: AnyView((model.content ?? AnyView(Color.clear)).frame(width: 600, height: 440)))
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        self.host = host
    }

    func close() {
        window.contentView = NSView()
        host = nil
    }

    func all<T: NSView>(_ type: T.Type, in view: NSView? = nil) -> [T] {
        guard let root = view ?? host else { return [] }
        return root.subviews.flatMap { ($0 as? T).map { [$0] } ?? [] + all(type, in: $0) }
    }

    /// The selectable text view showing `text`.
    func textView(showing text: String) async -> SelectableProseTextView? {
        guard await waitFor({ self.layout(); return self.all(SelectableProseTextView.self).contains { $0.string.contains(text) } })
        else { return nil }
        return all(SelectableProseTextView.self).first { $0.string.contains(text) }
    }

    /// The page, once it has loaded.
    func loadedWebView() async -> WKWebView? {
        guard await waitFor(seconds: 20, { self.layout(); return self.all(WKWebView.self).contains { !$0.isLoading && $0.url != nil } })
        else { return nil }
        return all(WKWebView.self).first { !$0.isLoading && $0.url != nil }
    }

    func layout() { host?.layoutSubtreeIfNeeded() }
}

extension SelectableProseTextView {
    /// Selects the first `text`, as a drag would.
    fileprivate func select(_ text: String) {
        let range = (string as NSString).range(of: text)
        precondition(range.location != NSNotFound, "\(text) is not in the view")
        setSelectedRange(range)
    }
}

/// Selects the `index`th paragraph of the page and lets the mouse up, as a person would.
@MainActor
private func selectParagraph(_ index: Int, in web: WKWebView) async {
    _ = try? await web.evaluateJavaScript("""
        (function(){ var p = document.querySelectorAll('p')[\(index)]; var r = document.createRange(); r.selectNodeContents(p);
        var s = window.getSelection(); s.removeAllRanges(); s.addRange(r); document.dispatchEvent(new MouseEvent('mouseup')); return 1; })()
        """)
}

@MainActor
private func waitFor(seconds: Double = 10, _ condition: @MainActor () -> Bool) async -> Bool {
    let deadline = Date(timeIntervalSinceNow: seconds)
    while Date() < deadline {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return condition()
}

/// What the scene's content found in its environment.
@MainActor
private final class EnvironmentRecord {
    var store: PendingCommentsStore?
    var objectStore: PendingCommentsStore?
    var services: SessionServices?
    var window: WindowFocus.ID?
    var place: SharedSelectionPlace?
    var context: WidgetCommentContext?
}

private struct EnvironmentProbe: View {
    let record: EnvironmentRecord
    @Environment(\.pendingComments) private var store
    @EnvironmentObject private var objectStore: PendingCommentsStore
    @Environment(\.widgetSessionServices) private var services
    @Environment(\.windowFocusID) private var window
    @Environment(\.sharedSelectionPlace) private var place
    @Environment(\.widgetCommentContext) private var context

    var body: some View {
        Color.clear.onAppear {
            record.store = store
            record.objectStore = objectStore
            record.services = services
            record.window = window
            record.place = place
            record.context = context
        }
    }
}

extension FakeHost {
    /// The calls named `name` for `session`, in the order they came.
    fileprivate func sent(_ name: String, session: String? = nil) -> [ExtensionCall] {
        calls.filter { $0.name == name && (session == nil || $0.sessionId == session) }
    }

    /// The id of the stream the latest `name` call for `session` opened.
    fileprivate func stream(_ name: String, session: String) throws -> UUID {
        let call = try #require(sent(name, session: session).last, "no \(name) for \(session)")
        return try ExtensionJSON.decode(ExtensionSubscription<ExtensionEmpty>.self, from: call.payload).streamId
    }

    fileprivate func push(_ item: some Encodable, on stream: UUID) throws {
        channel.deliver(ExtensionStreamEvent(streamId: stream, item: try ExtensionJSON.encode(item)))
    }

    fileprivate func end(_ stream: UUID) { channel.deliver(ExtensionStreamEvent(streamId: stream, finished: true)) }
}

private func decode<T: Decodable>(_ type: T.Type, _ call: ExtensionCall?) throws -> T {
    try ExtensionJSON.decode(type, from: try #require(call).payload)
}

private func document(_ session: String, _ body: String, id: UUID = UUID(), line: Int = 1) -> ExtensionDocumentComment {
    ExtensionDocumentComment(id: id, kind: ExtensionDocumentComment.specKind, path: "\(session)/plan/spec", startLine: line,
                             endLine: line, excerpt: "x", body: body)
}

private func remote(_ name: String, at place: ExtensionSharedPlace, quote: String) -> ExtensionRemoteSelection {
    ExtensionRemoteSelection(id: "p-\(name)", name: name, red: 0.9, green: 0.2, blue: 0.4, place: place,
                             start: ExtensionQuote(quote: quote, prefix: "", suffix: ""))
}

private let commentNames: Set<String> = ["comments.append", "comments.remove", "comments.update", "comments.clear", "composer.attach"]

// MARK: - Suites

/// Every suite of this file, one at a time: the registry, the hub and the forwarder are the process's.
@Suite("Comments, dictation and shared highlights across the boundary (WOR-939)", .serialized)
@MainActor
struct ExtensionTextBoundaryTests {

    // MARK: Comments

    @Suite("ExtensionCommentsTests: the scene's store, mirrored, and dictation by token")
    @MainActor
    struct ExtensionCommentsTests {

        @Test("a scene's environment has the session's mirrored store, its services, its window, its place and its widget")
        func sceneEnvironment() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let record = EnvironmentRecord()
            SceneContent.views["notes"] = { AnyView(EnvironmentProbe(record: record)) }
            let model = Work42SceneModel()
            let place = ExtensionSharedPlace(session: "c-env", widget: "layout-notes")
            let context = WidgetCommentContext(slug: "notes", title: "Notes", icon: "doc", sessionId: "c-env")
            #expect(try await attach(model, runtime, widget: "notes", session: "c-env", place: place, context: context).error == nil)
            let window = SceneWindow(model)
            defer { window.close() }
            #expect(await waitFor { record.store != nil })

            let store = try #require(record.store)
            #expect(store !== PendingCommentsKey.defaultValue, "the throwaway store")
            #expect(store === runtime.comments.sessions["c-env"]?.store)
            #expect(record.objectStore === store)
            #expect(store.mirror != nil)
            #expect(record.services?.sessionId == "c-env")
            #expect(record.window == model.windowID)
            #expect(record.place == place.place)
            #expect(record.context == context)
            // The registry forwards to Work42, and the session's comments and highlights are watched.
            #expect(AnnotationRegistry.shared.forwarder === ExtensionAnnotationForwarder.shared)
            #expect(await waitFor { !host.sent("comments.watch", session: "c-env").isEmpty })
            #expect(await waitFor { !host.sent("collab.watch", session: "c-env").isEmpty })
        }

        @Test("every scene gets them, a browser's too; an older host's scene names the widget itself and shares nothing")
        func everySceneGetsThem() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let browser = Work42SceneModel(), plain = Work42SceneModel()
            #expect(try await attach(browser, runtime, widget: "pages", session: "c-every",
                                     place: ExtensionSharedPlace(session: "c-every", widget: "layout-pages"), hostBrowser: true).error == nil)
            #expect(try await attach(plain, runtime, widget: "notes", session: "c-every").error == nil)
            let wiredBrowser = try #require(browser.attachment), wiredPlain = try #require(plain.attachment)
            #expect(wiredBrowser.store === wiredPlain.store, "one store per session, as in process")
            #expect(wiredBrowser.services.sessionId == "c-every")
            // No place and no context from the host (3.8.0): nothing shared, and comments name the widget.
            #expect(wiredPlain.place == nil)
            #expect(wiredPlain.commentContext == WidgetCommentContext(slug: "notes", title: "Notes", icon: "doc.text", sessionId: "c-every"))
            #expect(browser.windowID != plain.windowID)
        }

        @Test("a store append sends comments.append with the same id; remove, update, clear and a widget comment follow in order")
        func appendSendsTheSameId() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let model = Work42SceneModel()
            try await attach(model, runtime, widget: "notes", session: "c-append")
            let store = try #require(model.attachment?.store)
            let comment = PendingComment(
                source: .widgetDocument(slug: "notes", documentKey: "c-append/plan/spec", title: "Notes", icon: "doc"),
                startLine: 2, endLine: 4, excerpt: "Alpha", body: "Why?")
            store.append(comment)
            #expect(store.comments.map(\.id) == [comment.id], "applied at once: the mark needs no round trip")
            await runtime.comments.flush()
            let append = host.sent("comments.append", session: "c-append").first
            #expect(append?.widgetId == "notes")
            let sent = try decode(ExtensionPayload.CommentAppend.self, append).comment
            #expect(sent == ExtensionDocumentComment(id: comment.id, kind: "widgetDocument", path: "c-append/plan/spec", slug: "notes",
                                                     title: "Notes", icon: "doc", startLine: 2, endLine: 4, excerpt: "Alpha", body: "Why?"))

            store.update(id: comment.id, body: "Why not?")
            store.remove(id: comment.id)
            let spec = PendingComment(source: .spec(path: "c-append/plan/spec"), startLine: 1, endLine: 1, excerpt: "y", body: "b")
            store.append(spec)
            store.clear()
            store.append(PendingComment(source: .widget(slug: "notes", sourceLabel: "Notes", icon: "doc"), startLine: 0, endLine: 0,
                                        excerpt: "loose words", body: "on the widget"))
            await runtime.comments.flush()
            #expect(host.calls.filter { commentNames.contains($0.name) }.map(\.name)
                    == ["comments.append", "comments.update", "comments.remove", "comments.append", "comments.clear", "composer.attach"])
            #expect(try decode(ExtensionPayload.CommentUpdate.self, host.sent("comments.update").first).body == "Why not?")
            #expect(try decode(ExtensionPayload.CommentId.self, host.sent("comments.remove").first).id == comment.id)
            #expect(try decode(ExtensionPayload.CommentIds.self, host.sent("comments.clear").first).ids == [spec.id])
            // A comment on the whole widget (a seam with no document) is what composer.attach has always made, under the widget's id.
            let attach = host.sent("composer.attach").first
            #expect(attach?.widgetId == "notes" && attach?.sessionId == "c-append")
            #expect(try decode(ExtensionPayload.Attach.self, attach).body == "on the widget")
        }

        @Test("a pushed snapshot replaces the store without echo; a change still on its way is kept over an older snapshot")
        func snapshotReplacesWithoutEcho() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let model = Work42SceneModel()
            try await attach(model, runtime, widget: "notes", session: "c-snap")
            let store = try #require(model.attachment?.store)
            #expect(await waitFor { !host.sent("comments.watch", session: "c-snap").isEmpty })
            let watch = try host.stream("comments.watch", session: "c-snap")

            let one = document("c-snap", "one"), two = document("c-snap", "two", line: 3)
            try host.push(ExtensionPayload.CommentSnapshot(comments: [one, two]), on: watch)
            #expect(await waitFor { store.comments.map(\.id) == [one.id, two.id] })
            #expect(store.comments.first?.source == .spec(path: "c-snap/plan/spec"))
            try host.push(ExtensionPayload.CommentSnapshot(comments: [two]), on: watch)
            #expect(await waitFor { store.comments.map(\.id) == [two.id] })
            #expect(host.calls.filter { commentNames.contains($0.name) }.isEmpty, "a snapshot is never sent back")

            // Appended here, then a snapshot Work42 made before it arrived: the comment stays until a snapshot has it.
            let local = PendingComment(source: .spec(path: "c-snap/plan/spec"), startLine: 5, endLine: 5, excerpt: "z", body: "mine")
            store.append(local)
            try host.push(ExtensionPayload.CommentSnapshot(comments: [two]), on: watch)
            try await Task.sleep(for: .milliseconds(120))
            #expect(store.comments.map(\.id) == [two.id, local.id])
            try host.push(ExtensionPayload.CommentSnapshot(comments: [two, document("c-snap", "mine", id: local.id, line: 5)]), on: watch)
            #expect(await waitFor { store.comments.map(\.id) == [two.id, local.id] })
            #expect(runtime.comments.sessions["c-snap"]?.isWatching == true)
        }

        @Test("a comment Work42 refuses (a path outside the session) goes from the store again")
        func refusedAppendRollsBack() async throws {
            let host = FakeHost()
            host.answer = { call in
                if call.name == "comments.append",
                   let append = try? ExtensionJSON.decode(ExtensionPayload.CommentAppend.self, from: call.payload),
                   !append.comment.path.hasPrefix("\(call.sessionId ?? "")/") {
                    return ExtensionReply(error: WidgetServiceError(message: "not this session's document", suggestion: nil))
                }
                return ExtensionReply(payload: Data("{}".utf8))
            }
            let runtime = makeRuntime(host)
            let model = Work42SceneModel()
            try await attach(model, runtime, widget: "notes", session: "c-refused")
            let store = try #require(model.attachment?.store)
            let mine = PendingComment(source: .spec(path: "c-refused/plan/spec"), startLine: 1, endLine: 1, excerpt: "a", body: "ok")
            let foreign = PendingComment(source: .spec(path: "other/plan/spec"), startLine: 1, endLine: 1, excerpt: "b", body: "no")
            store.append(mine)
            store.append(foreign)
            await runtime.comments.flush()
            #expect(store.comments.map(\.id) == [mine.id])
        }

        @Test("a forwarded present goes on the scene's connection; extension.commitSelection runs its makeComment once")
        func presentThenCommit() async throws {
            let host = FakeHost(), sceneHost = FakeHost()
            let runtime = makeRuntime(host)
            let model = Work42SceneModel()
            model.spots.channel = sceneHost.channel
            try await attach(model, runtime, widget: "notes", session: "c-commit")
            var made: [String] = []
            let selection = CommentableSelection(sourceLabel: "spec.md:2", excerpt: "Alpha", screenRect: nil) { made.append($0) }
            AnnotationRegistry.shared.present(selection, in: model.windowID, owner: "text:test")
            await runtime.annotations.flush()

            let present = sceneHost.sent("comments.presentSelection").last
            #expect(host.sent("comments.presentSelection").isEmpty, "the scene's own connection names its window")
            #expect(present?.sessionId == "c-commit" && present?.widgetId == "notes")
            let payload = try decode(ExtensionPayload.SelectionPresent.self, present)
            #expect(payload.sourceLabel == "spec.md:2" && payload.excerpt == "Alpha" && payload.surface == nil)

            let commit = try ExtensionCall.make(service: "extension", method: "commitSelection", sessionId: "c-commit", widgetId: "notes",
                                                payload: ExtensionPayload.SelectionCommit(token: payload.token, body: "dictated"))
            #expect(await runtime.handle(commit).error == nil)
            #expect(made == ["dictated"])
            // Once: the token is used up, and a second commit is refused (Work42 then adds it on the widget, never twice here).
            #expect(await runtime.handle(commit).error != nil)
            #expect(made == ["dictated"])
            // The highlight did its job: it goes here, and Work42 is told.
            #expect(AnnotationRegistry.shared.active?.excerpt != "Alpha")
            await runtime.annotations.flush()
            #expect(try decode(ExtensionPayload.SelectionToken.self, sceneHost.sent("comments.clearSelection").last).token == payload.token)
            // A commit for another session never runs this one's selection.
            AnnotationRegistry.shared.present(selection, in: model.windowID, owner: "text:test")
            await runtime.annotations.flush()
            let again = try decode(ExtensionPayload.SelectionPresent.self, sceneHost.sent("comments.presentSelection").last).token
            let foreign = try ExtensionCall.make(service: "extension", method: "commitSelection", sessionId: "other", widgetId: "notes",
                                                 payload: ExtensionPayload.SelectionCommit(token: again, body: "x"))
            #expect(await runtime.handle(foreign).error != nil)
            #expect(made == ["dictated"])
        }

        @Test("two scenes route to their own widgetId; a present with no window goes to the scene that presented last")
        func twoScenesRouteToTheirOwnWidget() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let a = Work42SceneModel(), b = Work42SceneModel()
            try await attach(a, runtime, widget: "notes", session: "c-two")
            try await attach(b, runtime, widget: "outline", session: "c-two")
            var madeA = 0, madeB = 0
            AnnotationRegistry.shared.present(CommentableSelection(sourceLabel: "a", excerpt: "in a", screenRect: nil) { _ in madeA += 1 },
                                              in: a.windowID, owner: "a")
            AnnotationRegistry.shared.present(CommentableSelection(sourceLabel: "b", excerpt: "in b", screenRect: nil) { _ in madeB += 1 },
                                              in: b.windowID, owner: "b")
            // Sent before the next one: a later present for the same scene's window replaces one not sent yet (one per window).
            await runtime.annotations.flush()
            // The popover composer before its window was known: it names none (WOR-937), so it goes to the last presenting scene.
            AnnotationRegistry.shared.present(CommentableSelection(sourceLabel: "c", excerpt: "composer", screenRect: nil) { _ in },
                                              in: nil)
            await runtime.annotations.flush()
            let presents = host.sent("comments.presentSelection", session: "c-two")
            let byExcerpt = try Dictionary(uniqueKeysWithValues: presents.map {
                (try ExtensionJSON.decode(ExtensionPayload.SelectionPresent.self, from: $0.payload).excerpt, $0)
            })
            #expect(byExcerpt["in a"]?.widgetId == "notes")
            #expect(byExcerpt["in b"]?.widgetId == "outline")
            #expect(byExcerpt["composer"]?.widgetId == "outline")
            // Each token runs its own scene's comment.
            let tokenA = try decode(ExtensionPayload.SelectionPresent.self, byExcerpt["in a"]).token
            _ = await runtime.handle(try ExtensionCall.make(service: "extension", method: "commitSelection", sessionId: "c-two",
                                                            widgetId: "notes",
                                                            payload: ExtensionPayload.SelectionCommit(token: tokenA, body: "x")))
            #expect(madeA == 1 && madeB == 0)
            AnnotationRegistry.shared.clear()
        }

        @Test("releaseSession drops the session's store, its watches, its hub connection and its selections")
        func releaseDropsEverything() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let model = Work42SceneModel()
            let place = ExtensionSharedPlace(session: "c-release", widget: "layout-notes")
            try await attach(model, runtime, widget: "notes", session: "c-release", place: place)
            #expect(await waitFor { !host.sent("comments.watch", session: "c-release").isEmpty && !host.sent("collab.watch", session: "c-release").isEmpty })
            let streams = [try host.stream("comments.watch", session: "c-release"), try host.stream("collab.watch", session: "c-release")]
            let owner = NSObject()
            SharedSelectionHub.shared.report(SharedSelectionLocal(place: place.place, start: PageQuote(quote: "q", prefix: "", suffix: "")),
                                             from: owner)
            AnnotationRegistry.shared.present(CommentableSelection(sourceLabel: "a", excerpt: "e", screenRect: nil) { _ in },
                                              in: model.windowID, owner: "a")
            await runtime.annotations.flush()
            let token = try decode(ExtensionPayload.SelectionPresent.self, host.sent("comments.presentSelection", session: "c-release").last).token
            let store = try #require(model.attachment?.store)

            _ = await runtime.handle(try ExtensionCall.make(service: "extension", method: "releaseSession", sessionId: "c-release",
                                                            widgetId: nil, payload: ExtensionEmpty()))
            #expect(runtime.comments.sessions["c-release"] == nil && runtime.collab.sessions["c-release"] == nil)
            #expect(store.mirror == nil)
            #expect(!runtime.annotations.isHolding(token))
            // Both watches told Work42 to stop, and the highlight went for the others.
            #expect(await waitFor {
                let cancelled = Set(host.sent("stream.cancel").compactMap {
                    try? ExtensionJSON.decode(ExtensionSubscription<ExtensionEmpty>.self, from: $0.payload).streamId
                })
                return streams.allSatisfy(cancelled.contains)
            })
            await runtime.collab.flush()
            #expect(try decode(ExtensionPayload.CollabReport.self, host.sent("collab.report", session: "c-release").last).selection == nil)
            SharedSelectionHub.shared.report(nil, from: owner)
        }
    }

    // MARK: Shared highlights

    @Suite("ExtensionCollabTests: this person's highlight out, the others' in")
    @MainActor
    struct ExtensionCollabTests {

        @Test("a local report goes out as collab.report, with the activity, and its end as a nil selection")
        func localReportGoesOut() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let model = Work42SceneModel()
            let place = ExtensionSharedPlace(session: "h-report", widget: "layout-notes")
            try await attach(model, runtime, widget: "notes", session: "h-report", place: place)
            #expect(host.sent("collab.report", session: "h-report").isEmpty, "nothing to say yet")
            let owner = NSObject()
            let hub = SharedSelectionHub.shared
            hub.report(SharedSelectionLocal(place: place.place, start: PageQuote(quote: "alpha", prefix: "", suffix: " beta")), from: owner)
            await runtime.collab.flush()
            let first = host.sent("collab.report", session: "h-report").last
            #expect(first?.widgetId == "notes")
            let report = try decode(ExtensionPayload.CollabReport.self, first)
            #expect(report.selection?.place == place && report.selection?.start.quote == "alpha" && report.activity == nil)

            hub.setActivity(.typing)
            await runtime.collab.flush()
            #expect(try decode(ExtensionPayload.CollabReport.self, host.sent("collab.report", session: "h-report").last).activity == "typing")
            hub.endActivity(.typing)
            hub.report(nil, from: owner)
            await runtime.collab.flush()
            let last = try decode(ExtensionPayload.CollabReport.self, host.sent("collab.report", session: "h-report").last)
            #expect(last.selection == nil && last.activity == nil)
        }

        @Test("a remote update reaches the hub, and is cleared when the stream ends")
        func remoteUpdateThenStreamEnd() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let model = Work42SceneModel()
            let place = ExtensionSharedPlace(session: "h-remote", widget: "layout-notes")
            try await attach(model, runtime, widget: "notes", session: "h-remote", place: place)
            #expect(await waitFor { !host.sent("collab.watch", session: "h-remote").isEmpty })
            let watch = try host.stream("collab.watch", session: "h-remote")
            try host.push(ExtensionRemoteSelections(selections: [remote("Bea", at: place, quote: "orchid")]), on: watch)
            #expect(await waitFor { SharedSelectionHub.shared.remote(in: place.place).map(\.name) == ["Bea"] })
            #expect(SharedSelectionHub.shared.remote(in: place.place).first?.start.quote == "orchid")
            host.end(watch)
            #expect(await waitFor { SharedSelectionHub.shared.remote(in: place.place).isEmpty }, "no stale dart")
        }

        @Test("a browser spot scene sends no collab.report")
        func browserSpotSendsNothing() async throws {
            let host = FakeHost(), sceneHost = FakeHost()
            let runtime = makeRuntime(host)
            SceneContent.views["pages"] = {
                AnyView(BrowserSurface(spec: BrowserSurfaceSpec(url: URL(string: "https://example.com/pr/1")!, dataStoreKey: "browser",
                                                                title: "PR"), cacheKey: "main"))
            }
            let model = Work42SceneModel()
            model.spots.channel = sceneHost.channel
            try await attach(model, runtime, widget: "pages", session: "h-browser",
                             place: ExtensionSharedPlace(session: "h-browser", widget: "layout-pages"), hostBrowser: true)
            let window = SceneWindow(model)
            defer { window.close() }
            #expect(await waitFor { !sceneHost.sent("scene.browserSpot").isEmpty }, "the spot is drawn by Work42")
            #expect(window.all(WKWebView.self).isEmpty)
            try await Task.sleep(for: .milliseconds(200))
            await runtime.collab.flush()
            #expect(host.sent("collab.report").filter { $0.sessionId == "h-browser" }.isEmpty)
            #expect(sceneHost.sent("collab.report").isEmpty)
        }

        @Test("a personal or hosted widget shares nothing, even with a place; its comments and dictation still work")
        func personalAndHostedShareNothing() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            SceneContent.views["mine"] = { AnyView(CodePanel(title: "swift", code: "let mine = 1\nlet alone = 2", commentKey: "code/mine")) }
            let personal = Work42SceneModel(), hosted = Work42SceneModel()
            try await attach(personal, runtime, widget: "mine", session: "h-personal",
                             place: ExtensionSharedPlace(session: "h-personal", widget: "layout-mine"),
                             context: WidgetCommentContext(slug: "mine", title: "Mine", sessionId: "h-personal"))
            try await attach(hosted, runtime, widget: "sim", session: "h-personal",
                             place: ExtensionSharedPlace(session: "h-personal", widget: "layout-sim"))
            #expect(personal.attachment?.place == nil && hosted.attachment?.place == nil)
            #expect(personal.attachment?.commentContext?.sharesHighlights == false)
            #expect(runtime.collab.sessions["h-personal"] == nil)

            let window = SceneWindow(personal)
            defer { window.close() }
            let text = try #require(await window.textView(showing: "let alone"))
            text.select("let alone = 2")
            await runtime.annotations.flush()
            #expect(await waitFor { !host.sent("comments.presentSelection", session: "h-personal").isEmpty }, "dictation hears it")
            try await Task.sleep(for: .milliseconds(150))
            await runtime.collab.flush()
            #expect(host.sent("collab.report", session: "h-personal").isEmpty, "nobody else sees a personal widget's text")
            #expect(SharedSelectionHub.shared.local?.start.quote != "let alone = 2")
        }
    }

    // MARK: Every catalogued surface, in a scene

    @Suite("Catalog on the extension: every SDK text surface in a scene reaches Work42")
    @MainActor
    struct ExtensionTextCatalogTests {

        /// What a selection in each catalogued surface must send from a scene of a shared widget: `comments.presentSelection` for
        /// dictation (a surface with no comment of its own sends none), and `collab.report` when the surface shares (browsers never do).
        struct Expected { let presents: Bool; let reports: Bool }

        static let expected: [String: Expected] = [
            "Work42MarkdownDocument": Expected(presents: true, reports: true),
            // A plugin's own preview comments through its own callbacks, so it publishes nothing for dictation; its page still shares.
            "MarkdownPreview": Expected(presents: false, reports: true),
            "Work42MarkdownText": Expected(presents: true, reports: true),
            "CodePanel": Expected(presents: true, reports: true),
            "CodePanelCode": Expected(presents: true, reports: true),
            // The host's own prose engine: shared, but its comments are the host's (the chat).
            "Work42SelectableProse": Expected(presents: false, reports: true),
            // The composer presents when it opens; the person's highlight shows them typing.
            "CommentComposerPopover": Expected(presents: true, reports: true),
            // Work42 draws the browser over a spot and comments on it there: the scene sends neither.
            "BrowserSurface": Expected(presents: false, reports: false),
        ]

        @Test("every catalogued surface has an expectation here, so a new one is covered the day it is added")
        func catalogIsCovered() {
            #expect(Set(Self.expected.keys) == Set(TextSurfaceCatalog.all))
        }

        @Test("a selection in each catalogued surface sends comments.presentSelection, and collab.report for the sharing ones")
        func everySurfaceInAScene() async throws {
            for name in TextSurfaceCatalog.all {
                try await surfaceInScene(name)
            }
        }

        private func surfaceInScene(_ name: String) async throws {
            let expected = try #require(Self.expected[name], "no expectation for \(name)")
            let host = FakeHost(), sceneHost = FakeHost()
            let runtime = makeRuntime(host)
            let session = "cat-\(name)"
            let widget = name == "BrowserSurface" ? "pages" : "notes"
            let place = ExtensionSharedPlace(session: session, widget: "layout-\(widget)")
            SceneContent.views[widget] = { Self.content(name) }
            let model = Work42SceneModel()
            model.spots.channel = sceneHost.channel
            try await attach(model, runtime, widget: widget, session: session, place: place,
                             context: WidgetCommentContext(slug: widget, title: "Notes", icon: "doc", sessionId: session),
                             hostBrowser: name == "BrowserSurface" ? true : nil)
            let window = SceneWindow(model)
            defer { window.close() }
            let presentsBefore = sceneHost.sent("comments.presentSelection").count

            try await Self.select(name, in: window, sceneHost: sceneHost)

            let presented = await waitFor(seconds: expected.presents ? 10 : 0.4) {
                sceneHost.sent("comments.presentSelection").count > presentsBefore
            }
            await runtime.collab.flush()
            let reported = await waitFor(seconds: expected.reports ? 10 : 0.4) {
                host.sent("collab.report", session: session).contains {
                    (try? ExtensionJSON.decode(ExtensionPayload.CollabReport.self, from: $0.payload))?.selection?.place == place
                }
            }
            #expect(presented == expected.presents, "\(name): comments.presentSelection")
            #expect(reported == expected.reports, "\(name): collab.report")
            if expected.presents {
                #expect(sceneHost.sent("comments.presentSelection").last?.widgetId == widget)
            }
            SharedSelectionHub.shared.endActivity(.typing)
            AnnotationRegistry.shared.clear(in: model.windowID)
        }

        static func content(_ name: String) -> AnyView {
            switch name {
            case "Work42MarkdownDocument":
                AnyView(Work42MarkdownDocument(text: "# Spec\n\nAlpha bravo charlie.\n\nDelta echo foxtrot.\n", sessionId: "cat",
                                               commentKey: "plan/spec", artifactsEnabled: false))
            case "MarkdownPreview":
                AnyView(MarkdownPreview(text: "# Notes\n\nAlpha bravo charlie.\n\nDelta echo foxtrot.\n", commentsEnabled: true))
            case "Work42MarkdownText":
                AnyView(Work42MarkdownText("Plain words to select.\n\nThe second paragraph.\n", commentKey: "notes/text"))
            case "CodePanel":
                AnyView(CodePanel(title: "swift", code: "let a = 1\nlet b = 2\nlet c = 3", commentKey: "code/main.swift"))
            case "CodePanelCode":
                AnyView(CodePanelCode("one\ntwo\nthree", commentKey: "code/k"))
            case "Work42SelectableProse":
                AnyView(Work42SelectableProse(NSAttributedString(string: "the host's own prose words")))
            case "CommentComposerPopover":
                AnyView(VStack {
                    CodePanel(title: "swift", code: "let typed = 1", commentKey: "code/typed")
                    CommentComposerPopover(sourceLabel: "code:1", excerpt: "let typed", onCommit: { _ in }, isPresented: .constant(true))
                })
            case "BrowserSurface":
                AnyView(BrowserSurface(spec: BrowserSurfaceSpec(url: URL(string: "https://example.com/page")!, dataStoreKey: "browser",
                                                                title: "Page"), cacheKey: "main"))
            default:
                AnyView(Text("no content for \(name)"))
            }
        }

        fileprivate static func select(_ name: String, in window: SceneWindow, sceneHost: FakeHost) async throws {
            switch name {
            case "Work42MarkdownDocument", "MarkdownPreview":
                let web = try #require(await window.loadedWebView(), "\(name): the page did not load")
                await selectParagraph(1, in: web)
            case "Work42MarkdownText":
                try #require(await window.textView(showing: "words to")).select("words to")
            case "CodePanel":
                try #require(await window.textView(showing: "let b")).select("let b = 2")
            case "CodePanelCode":
                try #require(await window.textView(showing: "three")).select("three")
            case "Work42SelectableProse":
                try #require(await window.textView(showing: "prose")).select("prose words")
            case "CommentComposerPopover":
                try #require(await window.textView(showing: "let typed")).select("typed")
            case "BrowserSurface":
                #expect(await waitFor { !sceneHost.sent("scene.browserSpot").isEmpty })
            default:
                Issue.record("no way to select in \(name)")
            }
        }
    }

    // MARK: Soak: what Work42 pushes reaches the views at most every 50 ms, and nothing polls

    @Suite("Soak: pushes are coalesced to 50 ms and nothing polls (WOR-937)")
    @MainActor
    struct ExtensionPushSoakTests {

        /// When the others' highlights at `place` changed in the hub: what a page would redraw for.
        @MainActor
        final class Changes {
            let place: SharedSelectionPlace
            var times: [ContinuousClock.Instant] = []
            var last: [SharedSelectionRemote] = []
            init(place: SharedSelectionPlace) {
                self.place = place
                SharedSelectionHub.shared.observe(self) { [weak self] in
                    guard let self else { return }
                    let now = SharedSelectionHub.shared.remote(in: self.place)
                    guard now != self.last else { return }
                    self.last = now
                    self.times.append(.now)
                }
            }

            var smallestGap: Duration? {
                zip(times, times.dropFirst()).map { $1 - $0 }.min()
            }
        }

        private func connect(_ session: String) async throws -> (FakeHost, Work42ExtensionRuntime, ExtensionSharedPlace, UUID) {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let place = ExtensionSharedPlace(session: session, widget: "layout-notes")
            try await attach(Work42SceneModel(), runtime, widget: "notes", session: session, place: place)
            #expect(await waitFor { !host.sent("collab.watch", session: session).isEmpty })
            return (host, runtime, place, try host.stream("collab.watch", session: session))
        }

        @Test("600 highlight pushes 2 ms apart (the burst that crashed WebKit) reach the hub at most every 50 ms, the last one wins")
        func burst() async throws {
            let (host, runtime, place, watch) = try await connect("soak-burst")
            let changes = Changes(place: place.place)
            let start = ContinuousClock.now
            for index in 0..<600 {
                try host.push(ExtensionRemoteSelections(selections: [remote("Bea", at: place, quote: "q\(index)")]), on: watch)
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(await waitFor { changes.last.first?.start.quote == "q599" }, "the last push wins")
            let elapsed = ContinuousClock.now - start
            let applied = runtime.collab.sessions["soak-burst"]?.appliedUpdates ?? 0
            #expect(applied <= Int(elapsed / .milliseconds(50)) + 2, "\(applied) updates in \(elapsed)")
            #expect(applied < 600 / 4)
            #expect((changes.smallestGap ?? .seconds(1)) >= .milliseconds(45), "\(String(describing: changes.smallestGap))")
            // Idle: nothing is read or redrawn on a beat.
            let settled = changes.times.count
            try await Task.sleep(for: .seconds(1))
            #expect(changes.times.count == settled)
            #expect(runtime.collab.sessions["soak-burst"]?.appliedUpdates == applied)
        }

        @Test("600 highlight pushes at 50 ms, then idle: every one is applied, none closer than 50 ms, nothing after (about 31 s)")
        func paced() async throws {
            let (host, runtime, place, watch) = try await connect("soak-paced")
            let changes = Changes(place: place.place)
            for index in 0..<600 {
                try host.push(ExtensionRemoteSelections(selections: [remote("Cy", at: place, quote: "p\(index)")]), on: watch)
                try await Task.sleep(for: .milliseconds(50))
            }
            #expect(await waitFor { changes.last.first?.start.quote == "p599" })
            let applied = runtime.collab.sessions["soak-paced"]?.appliedUpdates ?? 0
            #expect(applied >= 300, "a push every 50 ms is mostly applied as it comes (\(applied))")
            #expect((changes.smallestGap ?? .seconds(1)) >= .milliseconds(45), "\(String(describing: changes.smallestGap))")
            let settled = changes.times.count
            try await Task.sleep(for: .seconds(2))
            #expect(changes.times.count == settled, "idle: nothing polls")
            #expect(runtime.collab.sessions["soak-paced"]?.appliedUpdates == applied)
        }

        @Test("600 comment snapshots 2 ms apart reach the store at most every 50 ms, the last one wins")
        func snapshotBurst() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let model = Work42SceneModel()
            try await attach(model, runtime, widget: "notes", session: "soak-comments")
            #expect(await waitFor { !host.sent("comments.watch", session: "soak-comments").isEmpty })
            let watch = try host.stream("comments.watch", session: "soak-comments")
            let store = try #require(model.attachment?.store)
            let start = ContinuousClock.now
            for index in 0..<600 {
                try host.push(ExtensionPayload.CommentSnapshot(comments: [document("soak-comments", "b\(index)")]), on: watch)
                try await Task.sleep(for: .milliseconds(2))
            }
            #expect(await waitFor { store.comments.first?.body == "b599" })
            let elapsed = ContinuousClock.now - start
            let applied = runtime.comments.sessions["soak-comments"]?.appliedSnapshots ?? 0
            #expect(applied <= Int(elapsed / .milliseconds(50)) + 2, "\(applied) snapshots in \(elapsed)")
            try await Task.sleep(for: .seconds(1))
            #expect(runtime.comments.sessions["soak-comments"]?.appliedSnapshots == applied)
        }

        @Test("the coalescer: the first push at once, a burst's last after the interval, nothing while nothing is pushed")
        func coalescer() async throws {
            var applied: [Int] = []
            let coalescer = ExtensionPushCoalescer<Int>(interval: .milliseconds(80)) { applied.append($0) }
            coalescer.push(1)
            #expect(applied == [1])
            coalescer.push(2)
            coalescer.push(3)
            #expect(applied == [1])
            #expect(await waitFor { applied == [1, 3] })
            try await Task.sleep(for: .milliseconds(200))
            #expect(applied == [1, 3])
            coalescer.push(4)
            #expect(applied == [1, 3, 4], "after a quiet interval, at once again")
            coalescer.push(5)
            coalescer.cancel()
            try await Task.sleep(for: .milliseconds(150))
            #expect(applied == [1, 3, 4])
        }
    }

    // MARK: The extension dies, or Work42's connection goes

    @Suite("When the extension or the connection dies, no comment is lost")
    @MainActor
    struct ExtensionDyingTests {

        @Test("Work42's end: a commit the extension cannot run says so, so Work42 adds the comment on the widget")
        func commitFallsBack() async throws {
            let host = FakeHost()
            let runtime = makeRuntime(host)
            let model = Work42SceneModel()
            try await attach(model, runtime, widget: "notes", session: "d-commit")
            var made: [String] = []
            AnnotationRegistry.shared.present(CommentableSelection(sourceLabel: "a", excerpt: "e", screenRect: nil) { made.append($0) },
                                              in: model.windowID, owner: "a")
            await runtime.annotations.flush()
            let token = try decode(ExtensionPayload.SelectionPresent.self, host.sent("comments.presentSelection", session: "d-commit").last).token

            let live = ExtensionHostLink(transport: ClosureExtensionTransport { data, reply in
                Task { @MainActor in reply(await runtime.handle(encoded: data)) }
            })
            #expect(await live.commitSelection(token: token, body: "spoken", widgetId: "notes", sessionId: "d-commit"))
            #expect(made == ["spoken"])
            #expect(!(await live.commitSelection(token: token, body: "again", widgetId: "notes", sessionId: "d-commit")),
                    "a used token: Work42 falls back")
            let dead = ExtensionHostLink(transport: ClosureExtensionTransport { _, reply in reply(nil) })
            #expect(!(await dead.commitSelection(token: UUID(), body: "x", widgetId: "notes", sessionId: "d-commit")))
            let hung = ExtensionHostLink(transport: ClosureExtensionTransport { _, _ in })
            #expect(!(await hung.commitSelection(token: UUID(), body: "x", widgetId: "notes", sessionId: "d-commit",
                                                 timeout: .milliseconds(100))))
            #expect(made == ["spoken"])
        }

        @Test("a lost connection: the marks stay, a change made meanwhile is sent on the new connection, the watches start over")
        func reconnect() async throws {
            let first = FakeHost()
            let runtime = makeRuntime(first)
            let model = Work42SceneModel()
            let place = ExtensionSharedPlace(session: "d-lost", widget: "layout-notes")
            try await attach(model, runtime, widget: "notes", session: "d-lost", place: place)
            let store = try #require(model.attachment?.store)
            #expect(await waitFor { !first.sent("comments.watch", session: "d-lost").isEmpty && !first.sent("collab.watch", session: "d-lost").isEmpty })
            let kept = document("d-lost", "kept")
            try first.push(ExtensionPayload.CommentSnapshot(comments: [kept]), on: try first.stream("comments.watch", session: "d-lost"))
            try first.push(ExtensionRemoteSelections(selections: [remote("Dee", at: place, quote: "x")]),
                           on: try first.stream("collab.watch", session: "d-lost"))
            #expect(await waitFor { store.comments.map(\.id) == [kept.id] && !SharedSelectionHub.shared.remote(in: place.place).isEmpty })
            let owner = NSObject()
            SharedSelectionHub.shared.report(SharedSelectionLocal(place: place.place, start: PageQuote(quote: "mine", prefix: "", suffix: "")),
                                             from: owner)
            defer { SharedSelectionHub.shared.report(nil, from: owner) }

            // The connection goes (Work42 restarted the link, or the process is about to be replaced).
            runtime.disconnect()
            #expect(await waitFor { SharedSelectionHub.shared.remote(in: place.place).isEmpty }, "no stale dart")
            #expect(store.comments.map(\.id) == [kept.id], "the marks stay")
            let meanwhile = PendingComment(source: .spec(path: "d-lost/plan/spec"), startLine: 2, endLine: 2, excerpt: "m", body: "meanwhile")
            store.append(meanwhile)
            await runtime.comments.flush()

            let second = FakeHost()
            runtime.connect(second.channel)
            await runtime.comments.flush()
            await runtime.collab.flush()
            #expect(try decode(ExtensionPayload.CommentAppend.self, second.sent("comments.append", session: "d-lost").first).comment.id == meanwhile.id)
            #expect(await waitFor { !second.sent("comments.watch", session: "d-lost").isEmpty && !second.sent("collab.watch", session: "d-lost").isEmpty })
            #expect(try decode(ExtensionPayload.CollabReport.self, second.sent("collab.report", session: "d-lost").last).selection?.start.quote == "mine",
                    "the current highlight is sent again")
            // The first snapshot on the new connection is the truth.
            try second.push(ExtensionPayload.CommentSnapshot(comments: [kept, document("d-lost", "meanwhile", id: meanwhile.id, line: 2)]),
                            on: try second.stream("comments.watch", session: "d-lost"))
            #expect(await waitFor { store.comments.map(\.id) == [kept.id, meanwhile.id] })
        }
    }
}
