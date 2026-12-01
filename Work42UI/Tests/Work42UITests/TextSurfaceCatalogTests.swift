// TextSurfaceCatalogTests.swift — every SDK text surface is catalogued, and each catalogued one comments through the seam (WOR-936 G).
//
// The scan: a public view type whose body uses `.textSelection(`, a text view or a web view must be in `TextSurfaceCatalog.all` or
// its documented exclusions. The surfaces: each is mounted in a window with a session's environment (store, window, place, widget),
// a selection is driven in it, and four things hold: the capsule shows, the registry hears the selection (with its window), a commit
// appends to the environment's store, and the hub gets a report with the place. `BrowserSurface` is checked in Work42PluginKit.

#if canImport(AppKit)
import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@_spi(Work42Host) @testable import Work42UI

// MARK: - The scan

enum TextSurfaceScan {
    static let tokens = [".textSelection(", "NSTextView", "UITextView", "WKWebView", "WebSectionView"]
    static let viewKinds = ["View", "ViewModifier", "Representable", "NSView", "UIView", "NSTextView", "UITextView", "WKWebView"]

    /// The public view types declared in `text` whose body shows selectable text, by name.
    static func textViewTypes(in text: String) -> [String] {
        let code = SDKSources.code(text).joined(separator: "\n")
        let pattern = #"public\s+(?:final\s+)?(?:struct|class|enum)\s+(\w+)(?:<[^>{]*>)?\s*:\s*([^{]+)\{"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }
        let ns = code as NSString
        var out: [String] = []
        for match in regex.matches(in: code, range: NSRange(location: 0, length: ns.length)) {
            let name = ns.substring(with: match.range(at: 1))
            let inherits = ns.substring(with: match.range(at: 2))
            let kinds = inherits.split(separator: ",").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            guard kinds.contains(where: { kind in viewKinds.contains(kind) || kind.hasSuffix("Representable") }) else { continue }
            let body = Self.body(in: ns, openingAt: NSMaxRange(match.range) - 1)
            if tokens.contains(where: { body.contains($0) }) { out.append(name) }
        }
        return out
    }

    /// The text between the brace at `open` and its match.
    private static func body(in text: NSString, openingAt open: Int) -> String {
        var depth = 0
        var index = open
        while index < text.length {
            let c = text.character(at: index)
            if c == 123 { depth += 1 } else if c == 125 {
                depth -= 1
                if depth == 0 { return text.substring(with: NSRange(location: open, length: index - open + 1)) }
            }
            index += 1
        }
        return text.substring(from: open)
    }
}

@Suite("Every SDK text surface is catalogued (WOR-936 G)")
struct TextSurfaceCatalogScanTests {

    @Test("a public view type that shows selectable text is in the catalog or its documented exclusions")
    func everyTextViewIsCatalogued() throws {
        var missing: [String] = []
        for file in try SDKSources.files() {
            for name in TextSurfaceScan.textViewTypes(in: file.text)
            where !TextSurfaceCatalog.all.contains(name) && TextSurfaceCatalog.exclusions[name] == nil {
                missing.append("\(file.path): \(name)")
            }
        }
        #expect(missing.isEmpty, "catalogue these in TextSurfaceCatalog.all (through the seam) or exclude them with a reason:\n\(missing.joined(separator: "\n"))")
        for (name, reason) in TextSurfaceCatalog.exclusions { #expect(!reason.isEmpty, "\(name) needs a reason") }
        // Every catalogued name is a real public type (a rename cannot leave the catalog stale).
        let all = try SDKSources.files().map(\.text).joined(separator: "\n")
        for name in TextSurfaceCatalog.all + Array(TextSurfaceCatalog.exclusions.keys) {
            #expect(all.range(of: #"public\s+(final\s+)?(struct|class)\s+\#(name)\b"#, options: .regularExpression) != nil, "\(name) is declared")
        }
    }

    @Test("the scan finds a new surface")
    func theScanBites() {
        let source = "public struct NewPanel: View {\n    var body: some View { Text(\"x\").textSelection(.enabled) }\n}\n"
            + "public struct Plain: View { var body: some View { Text(\"y\") } }\n"
        #expect(TextSurfaceScan.textViewTypes(in: source) == ["NewPanel"])
    }
}

// MARK: - Mounting a surface

/// Records what dictation is told (the registry's forwarder: the same hook an extension uses).
@MainActor
final class RecordingForwarder: AnnotationForwarding {
    struct Present { let selection: CommentableSelection; let window: WindowFocus.ID?; let owner: String? }
    var presents: [Present] = []
    var clears: [(window: WindowFocus.ID?, owner: String?)] = []

    func forwardPresent(_ selection: CommentableSelection, window: WindowFocus.ID?, owner: String?) {
        presents.append(Present(selection: selection, window: window, owner: owner))
    }

    func forwardClear(window: WindowFocus.ID?, owner: String?) { clears.append((window, owner)) }
}

/// A surface in a real window, with a session's environment.
@MainActor
final class MountedSurface {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
    let store = PendingCommentsStore()
    let place = SharedSelectionPlace(session: "S1", widget: "layout-1")
    var windowID: WindowFocus.ID { ObjectIdentifier(window) }
    private(set) var host: NSHostingView<AnyView>?

    init() { _ = NSApplication.shared }

    func mount(_ view: some View, context: WidgetCommentContext? = .init(slug: "notes", title: "Notes", icon: "doc", sessionId: "S1")) {
        let host = NSHostingView(rootView: AnyView(
            view
                .environment(\.pendingComments, store)
                .environment(\.windowFocusID, windowID)
                .environment(\.sharedSelectionPlace, place)
                .environment(\.widgetCommentContext, context)
                .frame(width: 600, height: 440)))
        host.frame = NSRect(x: 0, y: 0, width: 640, height: 480)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        self.host = host
    }

    func unmount() {
        window.contentView = NSView()
        host = nil
    }

    func all<T: NSView>(_ type: T.Type, in view: NSView? = nil) -> [T] {
        guard let root = view ?? host else { return [] }
        return root.subviews.flatMap { ($0 as? T).map { [$0] } ?? [] + all(type, in: $0) }
    }

    func textViews() -> [SelectableProseTextView] { all(SelectableProseTextView.self) }

    func wait(_ seconds: Double = 10, _ condition: () -> Bool) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: seconds)
        while Date() < deadline {
            if condition() { return true }
            host?.layoutSubtreeIfNeeded()
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }
}

extension SelectableProseTextView {
    var proseCoordinator: Work42SelectableProse.Coordinator? { delegate as? Work42SelectableProse.Coordinator }

    /// Selects the first `text` in the view, as a drag would.
    func select(_ text: String) {
        let range = (content.string as NSString).range(of: text)
        precondition(range.location != NSNotFound, "\(text) is not in the view")
        setSelectedRange(range)
    }
}

// MARK: - The surfaces

/// One suite, serialized: the registry and the hub are the process's.
@Suite("Each catalogued surface comments through the seam (WOR-936 G)", .serialized)
@MainActor
struct TextSurfaceBehaviourTests {
    let forwarder = RecordingForwarder()

    init() {
        AnnotationRegistry.shared.forwarder = forwarder
        AnnotationRegistry.shared.clear()
    }

    /// The four things every catalogued surface does with a selection.
    private func expectCommentable(
        _ mounted: MountedSurface, view: SelectableProseTextView, selecting text: String, lines: ClosedRange<Int>?,
        source expected: PendingComment.Source, sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let before = forwarder.presents.count
        view.select(text)
        let seam = try #require(view.proseCoordinator?.seam, sourceLocation: sourceLocation)
        // The capsule shows.
        #expect(seam.isShowingCapsule, sourceLocation: sourceLocation)
        // The registry hears it, in the surface's window, with the surface as its owner.
        let present = try #require(forwarder.presents.dropFirst(before).last, sourceLocation: sourceLocation)
        #expect(present.window == mounted.windowID, sourceLocation: sourceLocation)
        #expect(present.owner == seam.owner, sourceLocation: sourceLocation)
        #expect(present.selection.excerpt == text, sourceLocation: sourceLocation)
        // The hub gets this person's highlight, at the place.
        #expect(SharedSelectionHub.shared.local?.place == mounted.place, sourceLocation: sourceLocation)
        #expect(SharedSelectionHub.shared.local?.start.quote == text, sourceLocation: sourceLocation)
        // Dictation's commit and the composer's are one: it appends to the environment's store.
        present.selection.makeComment("dictated")
        seam.commit(body: "typed", for: try #require(seam.selection, sourceLocation: sourceLocation))
        #expect(mounted.store.comments.map(\.body) == ["dictated", "typed"], sourceLocation: sourceLocation)
        for comment in mounted.store.comments {
            #expect(comment.source == expected, sourceLocation: sourceLocation)
            #expect(comment.excerpt == text, sourceLocation: sourceLocation)
            #expect((comment.startLine...comment.endLine) == (lines ?? 0...0), sourceLocation: sourceLocation)
        }
    }

    @Test("CodePanel(code:commentKey:): line-anchored comments, the capsule, dictation and the place")
    func codePanel() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        mounted.mount(CodePanel(title: "swift", code: "let a = 1\nlet b = 2\nlet c = 3", commentKey: "code/main.swift"))
        let view = try #require(await mounted.wait { mounted.textViews().count == 1 } ? mounted.textViews().first : nil)
        try await expectCommentable(
            mounted, view: view, selecting: "let b = 2", lines: 2...2,
            source: .widgetDocument(slug: "notes", documentKey: "S1/code/main.swift", title: "Notes", icon: "doc"))
        // The commented line is marked.
        #expect(await mounted.wait { !(view.proseCoordinator?.markedRanges.isEmpty ?? true) })
        #expect(view.proseCoordinator?.markedRanges == [NSRange(location: 10, length: 9)])
    }

    @Test("Work42MarkdownText(commentKey:): prose anchored to its source lines; links still open")
    func markdownText() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        var opened: [URL] = []
        let markdown = "# Report\n\nThe first finding.\n\nThe second [finding](https://example.com/f) here.\n"
        mounted.mount(
            Work42MarkdownText(markdown, commentKey: "qa/report")
                .environment(\.openURL, OpenURLAction { url in opened.append(url); return .handled }))
        let view = try #require(await mounted.wait { !mounted.textViews().isEmpty } ? mounted.textViews().first : nil)
        try await expectCommentable(
            mounted, view: view, selecting: "The second", lines: 5...5,
            source: .widgetDocument(slug: "notes", documentKey: "S1/qa/report", title: "Notes", icon: "doc"))
        // A link in the prose opens, through the environment's openURL as MarkdownUI opened it.
        let url = URL(string: "https://example.com/f")!
        let handled = view.proseCoordinator?.textView(view, clickedOnLink: url, at: 0)
        #expect(handled == true)
        #expect(opened == [url])
    }

    @Test("Work42MarkdownText without a key: a comment on the widget")
    func markdownTextWithoutKey() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        mounted.mount(Work42MarkdownText("Plain words to select."))
        let view = try #require(await mounted.wait { !mounted.textViews().isEmpty } ? mounted.textViews().first : nil)
        try await expectCommentable(
            mounted, view: view, selecting: "words to", lines: nil, source: .widget(slug: "notes", sourceLabel: "Notes", icon: "doc"))
    }

    @Test("CodePanelCode used on its own")
    func codePanelCode() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        mounted.mount(CodePanelCode("one\ntwo\nthree", commentKey: "k"))
        let view = try #require(await mounted.wait { !mounted.textViews().isEmpty } ? mounted.textViews().first : nil)
        try await expectCommentable(
            mounted, view: view, selecting: "three", lines: 3...3,
            source: .widgetDocument(slug: "notes", documentKey: "S1/k", title: "Notes", icon: "doc"))
    }

    @Test("Work42MarkdownText's code block is anchored to its lines in the markdown")
    func markdownCodeBlock() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        mounted.mount(Work42MarkdownText("Intro.\n\n```swift\nlet x = 1\nlet y = 2\n```\n", commentKey: "doc"))
        #expect(await mounted.wait { mounted.textViews().count == 2 })
        let code = try #require(mounted.textViews().first { $0.content.string.contains("let y") })
        try await expectCommentable(
            mounted, view: code, selecting: "let y = 2", lines: 5...5,
            source: .widgetDocument(slug: "notes", documentKey: "S1/doc", title: "Notes", icon: "doc"))
    }

    @Test("a selection in another surface of the window takes the first one's capsule away (WOR-937)")
    func oneCapsulePerWindow() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        mounted.mount(VStack {
            CodePanel(title: "a", code: "alpha beta", commentKey: "a")
            CodePanel(title: "b", code: "gamma delta", commentKey: "b")
        })
        #expect(await mounted.wait { mounted.textViews().count == 2 })
        let views = mounted.textViews()
        let a = try #require(views.first { $0.content.string.hasPrefix("alpha") })
        let b = try #require(views.first { $0.content.string.hasPrefix("gamma") })
        a.select("beta")
        #expect(a.proseCoordinator?.seam?.isShowingCapsule == true)
        b.select("delta")
        #expect(b.proseCoordinator?.seam?.isShowingCapsule == true)
        #expect(a.proseCoordinator?.seam?.isShowingCapsule == false)
    }

    @Test("CodePanel takes the panel's width, never a width of its own (WOR-937: 600 pt in a 340 pt panel)")
    func realWidth() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        let long = String(repeating: "a long line of code that does not fit ", count: 6)
        mounted.mount(HStack { CodePanel(title: "swift", code: long); Spacer(minLength: 0) }.frame(width: 340))
        let view = try #require(await mounted.wait { !mounted.textViews().isEmpty } ? mounted.textViews().first : nil)
        #expect(await mounted.wait { view.frame.width > 0 })
        #expect(view.frame.width <= 340 - 2 * ChatMetrics.codePanelPadding + 0.5, "the text view is \(view.frame.width) wide")
        #expect(view.naturalWidth() > 340, "the text is wider than the panel, so it wraps")
    }

    @Test("a personal widget's text shares no highlight; comments and dictation still work")
    func personalSharesNothing() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        mounted.mount(
            CodePanel(title: "x", code: "mine alone", commentKey: "k"),
            context: .init(slug: "notes", title: "Notes", sessionId: "S1", sharesHighlights: false))
        let view = try #require(await mounted.wait { !mounted.textViews().isEmpty } ? mounted.textViews().first : nil)
        let before = forwarder.presents.count
        view.select("alone")
        #expect(forwarder.presents.count == before + 1)
        #expect(view.proseCoordinator?.seam?.isShowingCapsule == true)
        #expect(view.proseCoordinator?.seam?.place == nil)
        #expect(view.proseCoordinator?.shared?.place == nil)
        #expect(SharedSelectionHub.shared.local?.start.quote != "alone")
    }

    @Test("the host's own prose (the chat) is shared but does not comment through the seam")
    func hostProseUnchanged() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        mounted.mount(Work42SelectableProse(NSAttributedString(string: "chat reply text")))
        let view = try #require(await mounted.wait { !mounted.textViews().isEmpty } ? mounted.textViews().first : nil)
        let before = forwarder.presents.count
        view.select("reply")
        #expect(forwarder.presents.count == before)
        #expect(view.proseCoordinator?.seam?.isShowingCapsule == false)
        #expect(SharedSelectionHub.shared.local?.place == mounted.place)
    }

    @Test("Work42MarkdownDocument: the page's selection is published with the document's comment, the capsule opens the composer, the hub hears the place")
    func markdownDocument() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        mounted.mount(Work42MarkdownDocument(
            text: "# Spec\n\nAlpha bravo charlie.\n\nDelta echo foxtrot.\n", sessionId: "S1", commentKey: "plan/spec", artifactsEnabled: false))
        #expect(await mounted.wait { !mounted.all(WKWebView.self).isEmpty })
        let web = try #require(mounted.all(WKWebView.self).first)
        let coordinator = try #require(web.navigationDelegate as? MarkdownWebView.Coordinator)
        #expect(coordinator.shared?.polls == false, "the page is never read on a beat")
        #expect(await mounted.wait(20) { !web.isLoading && web.url != nil })
        // Select a phrase in the page as a person would: the selection, then the mouse coming up.
        let before = forwarder.presents.count
        _ = try? await web.evaluateJavaScript("""
            (function(){ var p = document.querySelectorAll('p')[1]; var r = document.createRange(); r.selectNodeContents(p);
            var s = window.getSelection(); s.removeAllRanges(); s.addRange(r); document.dispatchEvent(new MouseEvent('mouseup')); return 1; })()
            """)
        #expect(await mounted.wait(10) { forwarder.presents.count > before })
        let present = try #require(forwarder.presents.last)
        #expect(present.window == mounted.windowID)
        #expect(present.selection.excerpt.contains("Delta echo foxtrot"))
        #expect(coordinator.seam?.isShowingCapsule == true)
        present.selection.makeComment("dictated")
        let comment = try #require(mounted.store.comments.first)
        #expect(comment.source == .spec(path: "S1/plan/spec"))
        #expect(comment.startLine == 5 && comment.endLine == 5)
        // The page reports its own selection to the hub, with the place.
        #expect(await mounted.wait(10) { SharedSelectionHub.shared.local?.place == mounted.place })
    }

    // MARK: The composer names its window (WOR-937: the popover's dictation present came with window nil)

    @Test("CommentComposerPopover presents for dictation in its environment's window and sets the typing activity")
    func composerWindow() async throws {
        let mounted = MountedSurface()
        mounted.mount(CommentComposerPopover(sourceLabel: "doc:1", excerpt: "x", onCommit: { _ in }, isPresented: .constant(true)))
        #expect(await mounted.wait { forwarder.presents.last?.window == mounted.windowID })
        #expect(SharedSelectionHub.shared.activity == .typing)
        mounted.unmount()
        #expect(await mounted.wait { SharedSelectionHub.shared.activity == nil })
        #expect(forwarder.clears.last?.window == mounted.windowID)
    }

    @Test("presentComposer(…, windowID:) gives the popover's composer that window")
    func presenterWindow() async throws {
        let mounted = MountedSurface()
        defer { mounted.unmount() }
        mounted.mount(Color.clear)
        mounted.window.orderFrontRegardless()
        defer { mounted.window.orderOut(nil) }
        let presenter = MarkdownPreviewCommentPresenter()
        let anchor = try #require(mounted.host)
        let before = forwarder.presents.count
        presenter.presentComposer(
            anchorView: anchor, anchorRect: NSRect(x: 10, y: 10, width: 20, height: 20), target: .spec(path: "S1/plan/spec"),
            store: mounted.store, startLine: 2, endLine: 2, excerpt: "x", windowID: mounted.windowID)
        #expect(await mounted.wait { forwarder.presents.count > before })
        #expect(forwarder.presents.last?.window == mounted.windowID)
        presenter.shownPopover?.close()
    }
}

// MARK: - The host hooks

@Suite("Host hooks: the comment mirror and the dictation forwarder (WOR-936 B)")
@MainActor
struct TextSeamHostHookTests {

    @MainActor
    final class RecordingMirror: PendingCommentsMirroring {
        var events: [String] = []
        var appended: [PendingComment] = []
        func mirrorAppended(_ comment: PendingComment) { events.append("append"); appended.append(comment) }
        func mirrorRemoved(id: UUID) { events.append("remove \(id)") }
        func mirrorUpdated(id: UUID, body: String) { events.append("update \(id) \(body)") }
        func mirrorCleared(ids: [UUID]) { events.append("clear \(ids.count)") }
    }

    @MainActor
    final class RecordingPersistence: PendingCommentsPersisting {
        var events: [String] = []
        func commentAdded(id: UUID, serializedText: String) { events.append("add") }
        func commentRemoved(id: UUID) { events.append("remove") }
        func commentsCleared() { events.append("clear") }
    }

    @Test("append, remove, update and clear call the mirror with the full comment; applyMirror calls neither the mirror nor persistence")
    func mirror() {
        let store = PendingCommentsStore()
        let mirror = RecordingMirror(), persistence = RecordingPersistence()
        store.mirror = mirror
        store.persistence = persistence
        let a = PendingComment(
            source: .widgetDocument(slug: "s", documentKey: "S1/k", title: "T", icon: nil), startLine: 2, endLine: 3, excerpt: "x", body: "b")
        let b = PendingComment(source: .spec(path: "S1/plan/spec"), startLine: 1, endLine: 1, excerpt: "y", body: "c")
        store.append(a)
        store.append(b)
        #expect(mirror.appended == [a, b], "the full comment, as appended")
        store.update(id: a.id, body: "edited")
        store.remove(id: b.id)
        store.clear()
        #expect(mirror.events == ["append", "append", "update \(a.id) edited", "remove \(b.id)", "clear 1"])
        #expect(persistence.events == ["add", "add", "remove", "clear"])

        mirror.events = []
        persistence.events = []
        store.applyMirror([a, b])
        #expect(store.comments == [a, b])
        store.applyMirror([b])
        #expect(store.comments == [b])
        #expect(mirror.events.isEmpty && persistence.events.isEmpty)
    }

    @Test("present and clear reach the forwarder with the window and the owner")
    func forwarder() {
        let registry = AnnotationRegistry()
        let forwarder = RecordingForwarder()
        registry.forwarder = forwarder
        let window = ObjectIdentifier(NSObject())
        let selection = CommentableSelection(sourceLabel: "doc:3", excerpt: "x", screenRect: nil, makeComment: { _ in })
        registry.present(selection, in: window, owner: "ext:a")
        registry.present(selection, in: nil)
        #expect(forwarder.presents.map(\.window) == [window, nil])
        #expect(forwarder.presents.map(\.owner) == ["ext:a", nil])
        // Another owner's clear leaves the highlight (and tells nobody); the owner's own clear forwards its owner.
        registry.clear(in: window, owner: "ext:b")
        #expect(forwarder.clears.isEmpty)
        registry.clear(in: window, owner: "ext:a")
        registry.clear(in: nil)
        #expect(forwarder.clears.map(\.window) == [window, nil])
        #expect(forwarder.clears.map(\.owner) == ["ext:a", nil])
        registry.highlightUsedUp(in: window)
        #expect(forwarder.clears.count == 3)
    }
}
#endif
