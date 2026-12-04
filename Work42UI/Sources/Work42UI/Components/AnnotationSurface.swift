// AnnotationSurface.swift — the ONE seam that lets any comment surface also
// accept a DICTATED comment (highlight → push-to-talk → comment in the composer,
// no typing).
//
// Lives in Work42UI (the lowest shared layer) so BOTH the shared
// `CommentComposerPopover` here AND the app's `DictationController` can see it —
// Flow42Core depends on Work42UI, not the other way around.
//
// A single shared registry holds the CURRENT live "commentable selection". A
// surface publishes its selection (excerpt + a `makeComment` closure that is the
// EXACT append it already performs on commit) and clears it when the selection /
// dialog goes away. `DictationController` consults the registry on a trigger: if
// work42 is frontmost and a selection is live, the transcript is routed to
// `makeComment(...)` instead of pasted into the focused field.
//
// The surface knows nothing about dictation; dictation knows nothing about the
// surface. The closure carries both the payload and the destination store, so
// multi-window "which composer?" needs no routing — the closure captured it.

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import Foundation

/// A live, commentable selection published by a surface.
public struct CommentableSelection {
    /// e.g. "PR #42 · Widget.swift:88" — shown on the pending-comment card.
    public let sourceLabel: String
    /// The highlighted text (the comment's excerpt/anchor).
    public let excerpt: String
    /// The selection's rect in Cocoa screen coords, so the dictation glow can
    /// hug it. Optional — nil falls back to the normal target resolution.
    public let screenRect: CGRect?
    /// Turns a comment BODY into an appended comment. This is the exact closure
    /// the surface's comment dialog runs on commit — reused verbatim.
    public let makeComment: (String) -> Void
    /// The id of the tile the selection is in (a file tile's `file:<path>`, an item tile's `<kind>:<id>`), which is what a tile
    /// draws its glow and highlights under. Nil when the surface does not know it: the widget's own id stands in.
    public let tile: String?

    public init(
        sourceLabel: String,
        excerpt: String,
        screenRect: CGRect?,
        tile: String? = nil,
        makeComment: @escaping (String) -> Void
    ) {
        self.sourceLabel = sourceLabel
        self.excerpt = excerpt
        self.screenRect = screenRect
        self.tile = tile
        self.makeComment = makeComment
    }
}

/// A whole-widget comment target (comments-on-widgets.3): when dictation
/// starts while a widget is FOCUSED but there is NO text selection, this lets
/// the dictation controller create a comment on the entire widget instead of
/// falling through to the clipboard. The app layer builds it for the currently
/// focused widget (resolving its id/type/title/context) and registers a
/// provider closure with `AnnotationRegistry`; the dictation controller
/// consults the provider after `active`.
public struct WholeWidgetCommentTarget {
    /// The focused widget's human title — shown as the pending-comment card's
    /// label (the card's identity, since there's no selection excerpt).
    public let title: String
    /// The widget's whole-card rect in Cocoa screen coords, so the dictation
    /// glow hugs it. Nil falls back to normal target resolution.
    public let screenRect: CGRect?
    /// Appends the (text-only) whole-widget comment for the dictated `body`.
    /// Built by the app layer, which owns the store and knows how to construct
    /// the comment (its id/type/context were resolved when the target was
    /// built). The screenshot is NOT part of the comment — it ships separately
    /// as a `ChatAttachment` (comments-on-widgets.6).
    public let append: (_ body: String) -> Void
    /// Captures a PNG of the widget's content region and returns its path (nil
    /// on failure / no rect). App-layer-owned (ScreenCaptureKit + the session's
    /// attachments dir). The caller sends the result as a separate attachment;
    /// a nil result just means no screenshot is attached (never blocks the
    /// comment).
    public let captureScreenshot: () async -> String?
    /// Stages the screenshot at `path` into the session's MAIN composer as a
    /// removable `ChatAttachment` (comments-on-widgets.8). Used on the
    /// composer-visible path, where the comment is queued for the user to send
    /// from the main composer rather than the floating accessory — so the image
    /// must ride along there too, like a manual attach.
    public let stageScreenshotAttachment: (_ path: String) -> Void

    public init(
        title: String,
        screenRect: CGRect?,
        append: @escaping (_ body: String) -> Void,
        captureScreenshot: @escaping () async -> String?,
        stageScreenshotAttachment: @escaping (_ path: String) -> Void
    ) {
        self.title = title
        self.screenRect = screenRect
        self.append = append
        self.captureScreenshot = captureScreenshot
        self.stageScreenshotAttachment = stageScreenshotAttachment
    }
}

/// Hears every selection a surface presents to, or clears from, an `AnnotationRegistry` (WOR-936 B). For hosts: a process that is not
/// Work42 (an extension) installs one on `AnnotationRegistry.shared` and sends its live selections to Work42's dictation; Work42 itself
/// never sets one. `owner` is the surface that held the highlight (`present(_:in:owner:)`), nil when it named none.
@MainActor
public protocol AnnotationForwarding: AnyObject {
    func forwardPresent(_ selection: CommentableSelection, window: WindowFocus.ID?, owner: String?)
    func forwardClear(window: WindowFocus.ID?, owner: String?)
}

/// Holds the live commentable selection of each window (a window has one at a time — you can only highlight in one surface of a window
/// at a time). Surfaces publish/clear; dictation reads the focused window's. A surface that does not say its window uses the shared
/// slot, which behaves exactly as the one global selection did.
@MainActor
public final class AnnotationRegistry {
    public static let shared = AnnotationRegistry()

    /// Which window is focused. Tests inject their own.
    public var focus: WindowFocus = .shared {
        didSet { dropSelectionsOfClosedWindows(of: focus) }
    }

    /// A registry of its own: tests and previews use one; the app uses `shared`.
    public init() { dropSelectionsOfClosedWindows(of: focus) }

    /// A window that closes takes its highlight with it, so a window later given the same identifier does not find it.
    private func dropSelectionsOfClosedWindows(of focus: WindowFocus) {
        focus.onUnregister { [weak self] id in self?.windowSelections[id] = nil }
    }

    private var windowSelections: [WindowFocus.ID: CommentableSelection] = [:]
    private var unscopedSelection: CommentableSelection?
    /// Who presented each selection, for the surfaces that say (`present(_:in:owner:)`). Parallel to the slots above.
    private var windowOwners: [WindowFocus.ID: String] = [:]
    private var unscopedOwner: String?

    /// The focused window's selection, else the one that named no window.
    public var active: CommentableSelection? {
        if let window = focus.lastFocused, let selection = windowSelections[window] { return selection }
        return unscopedSelection
    }

    /// The window `active` belongs to: nil when it is the shared slot's (or there is none). What consumed it clears it with this.
    public var activeWindow: WindowFocus.ID? {
        if let window = focus.lastFocused, windowSelections[window] != nil { return window }
        return nil
    }

    /// A surface's selection became live (or a comment dialog opened) in `window` (nil: the shared slot).
    public func present(_ selection: CommentableSelection, in window: WindowFocus.ID?) {
        present(selection, in: window, owner: nil)
    }

    /// A surface's selection cleared (deselect / Esc / dialog dismissed) in `window` (nil: the shared slot). Another window's is kept.
    public func clear(in window: WindowFocus.ID?) {
        let owner = window.map { windowOwners[$0] } ?? unscopedOwner
        if let window { windowSelections[window] = nil; windowOwners[window] = nil } else { unscopedSelection = nil; unscopedOwner = nil }
        forwarder?.forwardClear(window: window, owner: owner)
    }

    /// For hosts (WOR-936 B): hears every `present` and `clear` after the registry has applied it. Set by Work42Extension in an
    /// extension process, so its selections reach Work42's dictation; nil in Work42.
    public var forwarder: (any AnnotationForwarding)?

    /// As `present(_:in:)`, naming the surface that holds the highlight. Two surfaces of one window (an artifact in the gallery and the
    /// same artifact as a tile) each pass their own `owner`; the window still has one highlight, the latest one.
    public func present(_ selection: CommentableSelection, in window: WindowFocus.ID?, owner: String?) {
        if let window {
            windowSelections[window] = selection
            windowOwners[window] = owner
        } else {
            unscopedSelection = selection
            unscopedOwner = owner
        }
        forwarder?.forwardPresent(selection, window: window, owner: owner)
    }

    /// As `clear(in:)`, but only a highlight that `owner` presented goes. A late deselection in one surface therefore never takes away
    /// the highlight another surface of the same window made since.
    public func clear(in window: WindowFocus.ID?, owner: String) {
        let current = window.map { windowOwners[$0] } ?? unscopedOwner
        guard current == owner else { return }
        clear(in: window)
    }

    /// A surface's selection became live (or a comment dialog opened).
    public func present(_ selection: CommentableSelection) { present(selection, in: nil) }
    /// A surface's selection cleared (deselect / Esc / dialog dismissed).
    public func clear() { clear(in: nil) }

    /// The highlight in `window` has done its job (a dictated comment was delivered): its selection goes, and the selectable text and
    /// web views of that window (every window's, when `window` is nil) drop theirs.
    public func highlightUsedUp(in window: WindowFocus.ID?) {
        clear(in: window)
        let info: [AnyHashable: Any]? = window.map { [Notification.Name.work42WindowUserInfoKey: $0] }
        NotificationCenter.default.post(name: .work42ClearTextSelection, object: nil, userInfo: info)
    }

    /// Provider for a WHOLE-WIDGET comment target (comments-on-widgets.3),
    /// registered by the session panel. Returns a target for the currently
    /// focused widget, or nil when no widget is focused. The dictation
    /// controller calls this only when there is no `active` selection, so a
    /// focused widget + dictation becomes a whole-widget comment instead of a
    /// clipboard copy.
    public var wholeWidgetProvider: (() -> WholeWidgetCommentTarget?)?
}
