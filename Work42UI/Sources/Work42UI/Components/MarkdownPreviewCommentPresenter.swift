// MarkdownPreviewCommentPresenter.swift - Presents the comment composer/viewer
// for the Markdown *Preview* comment layer.
//
// Promoted into the SDK (task42-plugin-conversion, s5) so a hot-loaded
// plugin markdown widget joins the SAME shared pending-comment store +
// composer strip + dictation as the built-in spec/file widgets, via public
// SDK API — instead of maintaining its own disconnected comment UI.
//
// The WebView-based preview (`MarkdownWebView`) can't reach a HOST app's
// comment popovers across a module boundary, so it fires callbacks with the
// anchor view + rect. This presenter receives those callbacks and opens the
// SAME `CommentComposerPopover` / `CommentViewerPopover`, anchored via an
// NSPopover, then appends / removes a `PendingComment` against the shared
// `PendingCommentsStore`. Because it commits against the same source-line
// span (mapped from the block's `data-sourcepos`), a comment left in Preview
// is identical to one left in Source — they share one queue.
//
// It is stateless across surfaces: every call carries its `Target` (a File
// preview commits `.file`, a Spec / Testing-Plan preview — built-in OR a
// plugin's own — commits `.spec`), so a single instance serves all
// commentable markdown previews.

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import SwiftUI

@MainActor
public final class MarkdownPreviewCommentPresenter {

    /// What a preview comment anchors to. Determines the committed
    /// `PendingComment.Source` and which existing comments the viewer shows.
    public enum Target: Equatable {
        /// A `.md` file open in the File widget.
        case file(absolutePath: String)
        /// The Spec or Testing-Plan markdown in the Plan view (both commit
        /// `.spec(path:)`, keyed by their own path).
        case spec(path: String)
        /// A Markdown document rendered by a custom widget. The stable key
        /// keeps marks isolated between documents while the widget identity
        /// remains agent-drivable in the serialized comment.
        case widgetDocument(slug: String, documentKey: String, title: String, icon: String?)

        var commentSource: PendingComment.Source {
            switch self {
            case .file(let p): return .file(absolutePath: p)
            case .spec(let p): return .spec(path: p)
            case .widgetDocument(let slug, let key, let title, let icon):
                return .widgetDocument(slug: slug, documentKey: key, title: title, icon: icon)
            }
        }

        var displayName: String {
            switch self {
            case .file(let p), .spec(let p): return (p as NSString).lastPathComponent
            case .widgetDocument(_, _, let title, _): return title
            }
        }

        func matches(_ comment: PendingComment) -> Bool {
            switch self {
            case .file(let p):
                if case .file(let cp) = comment.source { return cp == p }
                return false
            case .spec(let p):
                if case .spec(let cp) = comment.source { return cp == p }
                return false
            case .widgetDocument(let slug, let key, _, _):
                if case .widgetDocument(let commentSlug, let commentKey, _, _) = comment.source {
                    return commentSlug == slug && commentKey == key
                }
                return false
            }
        }
    }

    #if canImport(AppKit)
    private var activePopover: NSPopover?
    #endif

    public init() {}

    /// The comment ranges currently on `target`, projected for the preview marks.
    public static func ranges(for target: Target, in store: PendingCommentsStore) -> [MarkdownCommentRange] {
        store.comments.compactMap { comment in
            guard target.matches(comment) else { return nil }
            return MarkdownCommentRange(startLine: comment.startLine, endLine: comment.endLine)
        }
    }

    /// The label a comment on `start…end` of `target` shows in the composer: `spec.md:3–5`.
    static func label(for target: Target, startLine start: Int, endLine end: Int) -> String {
        target.displayName + ":" + (start == end ? "\(start)" : "\(start)–\(end)")
    }

    #if canImport(AppKit)
    /// The floating "add comment" button was clicked over a selection spanning
    /// `start…end` (1-based source lines). Open the composer next to it.
    public func presentComposer(
        anchorView: NSView,
        anchorRect: NSRect,
        target: Target,
        store: PendingCommentsStore,
        startLine: Int,
        endLine: Int,
        excerpt rawExcerpt: String
    ) {
        presentComposer(
            anchorView: anchorView, anchorRect: anchorRect, target: target, store: store, startLine: startLine, endLine: endLine,
            excerpt: rawExcerpt, windowID: nil)
    }

    /// As `presentComposer(anchorView:anchorRect:target:store:startLine:endLine:excerpt:)`, in the window `windowID`. The popover is
    /// hosted outside the caller's views, so it does not inherit their environment: without the window, the composer's own
    /// dictation selection lands in the shared slot instead of the caller's window (WOR-752), and an extension cannot tell which of
    /// its scenes it came from (WOR-937).
    public func presentComposer(
        anchorView: NSView,
        anchorRect: NSRect,
        target: Target,
        store: PendingCommentsStore,
        startLine: Int,
        endLine: Int,
        excerpt rawExcerpt: String,
        windowID: WindowFocus.ID?
    ) {
        let start = max(1, startLine)
        let end = max(start, endLine)
        let excerpt = Self.firstLines(rawExcerpt, 3)
        let source = target.commentSource
        presentComposer(
            anchorView: anchorView, anchorRect: anchorRect, sourceLabel: Self.label(for: target, startLine: start, endLine: end),
            excerpt: excerpt, windowID: windowID
        ) { body in
            store.append(PendingComment(source: source, startLine: start, endLine: end, excerpt: excerpt, body: body))
        }
    }

    /// The composer itself, for any comment: what `onCommit` makes of the body is the caller's (the text seam's one `makeComment`).
    func presentComposer(
        anchorView: NSView, anchorRect: NSRect, sourceLabel: String, excerpt: String, windowID: WindowFocus.ID?,
        onCommit: @escaping (String) -> Void
    ) {
        let popover = NSPopover()
        popover.behavior = .transient
        let binding = Binding<Bool>(
            get: { true },
            set: { presented in if !presented { popover.performClose(nil) } }
        )
        let composer = CommentComposerPopover(
            sourceLabel: sourceLabel,
            excerpt: excerpt,
            onCommit: onCommit,
            isPresented: binding
        )
        popover.contentViewController = NSHostingController(rootView: composer.environment(\.windowFocusID, windowID))
        popover.contentSize = NSSize(width: 340, height: 220)
        popover.show(relativeTo: anchorRect, of: anchorView, preferredEdge: .maxX)
        activePopover = popover
    }

    /// A comment mark was clicked — show the existing comment(s) on `line`.
    public func presentViewer(
        anchorView: NSView,
        anchorRect: NSRect,
        target: Target,
        store: PendingCommentsStore,
        line: Int
    ) {
        presentViewer(anchorView: anchorView, anchorRect: anchorRect, target: target, store: store, line: line, windowID: nil)
    }

    /// As `presentViewer(anchorView:anchorRect:target:store:line:)`, in the window `windowID`.
    public func presentViewer(
        anchorView: NSView,
        anchorRect: NSRect,
        target: Target,
        store: PendingCommentsStore,
        line: Int,
        windowID: WindowFocus.ID?
    ) {
        let matching = store.comments.filter { comment in
            target.matches(comment) && line >= comment.startLine && line <= comment.endLine
        }
        guard !matching.isEmpty else { return }

        let popover = NSPopover()
        popover.behavior = .transient
        let binding = Binding<Bool>(
            get: { true },
            set: { presented in if !presented { popover.performClose(nil) } }
        )
        let viewer = CommentViewerPopover(
            comments: matching,
            onDelete: { id in store.remove(id: id) },
            isPresented: binding
        )
        popover.contentViewController = NSHostingController(rootView: viewer.environment(\.windowFocusID, windowID))
        popover.contentSize = NSSize(width: 340, height: 200)
        popover.show(relativeTo: anchorRect, of: anchorView, preferredEdge: .maxX)
        activePopover = popover
    }

    /// The popover on screen now, if any (tests).
    var shownPopover: NSPopover? { activePopover?.isShown == true ? activePopover : nil }
    #else
    // The AppKit popovers have no iPadOS equivalent; the iPad host presents its own comment UI.
    public func presentComposer(
        anchorView: PlatformView, anchorRect: CGRect, target: Target, store: PendingCommentsStore,
        startLine: Int, endLine: Int, excerpt rawExcerpt: String
    ) {}

    public func presentComposer(
        anchorView: PlatformView, anchorRect: CGRect, target: Target, store: PendingCommentsStore,
        startLine: Int, endLine: Int, excerpt rawExcerpt: String, windowID: WindowFocus.ID?
    ) {}

    func presentComposer(
        anchorView: PlatformView, anchorRect: CGRect, sourceLabel: String, excerpt: String, windowID: WindowFocus.ID?,
        onCommit: @escaping (String) -> Void
    ) {}

    public func presentViewer(
        anchorView: PlatformView, anchorRect: CGRect, target: Target, store: PendingCommentsStore, line: Int
    ) {}

    public func presentViewer(
        anchorView: PlatformView, anchorRect: CGRect, target: Target, store: PendingCommentsStore, line: Int,
        windowID: WindowFocus.ID?
    ) {}
    #endif

    static func firstLines(_ text: String, _ n: Int) -> String {
        text.components(separatedBy: "\n").prefix(n).joined(separator: "\n")
    }
}
