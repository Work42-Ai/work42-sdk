// TextCommentSeam.swift — the one way a text surface reaches comments, dictation, shared highlights and its widget (WOR-936 G).
//
// A text surface (a document, prose, code, a page) offers four things on a selection: the 42 capsule and its composer, the comment
// it makes in the session's store, the same selection for dictation (`AnnotationRegistry`), and the person's highlight for the others
// (`SharedSelectionHub`). Each of them used to be reached on its own, through three process-wide objects and the environment, and
// every new surface had to remember all of them. Now a surface reaches them only through its seam, made from the environment:
//
//   - the store (`\.pendingComments`), the window (`\.windowFocusID`), the place (`\.sharedSelectionPlace`) and the widget
//     (`\.widgetCommentContext`) are read here and nowhere else;
//   - `selectionChanged` publishes ONE `makeComment` for the selection: dictation and the capsule's composer both run it;
//   - `share(text:)` / `share(web:)` give the surface its part in the shared highlights, or nothing for a seam that does not share
//     (every browser, and a personal widget);
//   - the capsule of one surface goes when the person selects in another surface of the same window.
//
// In Work42 those objects are the app's own. In an extension (WOR-939) Work42Extension wires them once per scene: a mirrored store, the
// registry's `forwarder`, the hub's connection, and these environment values. Every surface that goes through the seam then works in
// an extension with no code of its own. `TextSeamRuleTests` fails when a source file outside this seam (and the three objects' own
// files) reaches any of them directly.

import SwiftUI
import WebKit
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// MARK: - The widget a surface is in

/// Which widget a text surface is in, for the comments made in it: what a line-anchored comment names (`.widgetDocument`) and what an
/// unanchored one names (`.widget`). For hosts: Work42 sets it around each plugin widget's tile, Work42Extension in each scene. Without
/// it, a selection in `CodePanel` or `Work42MarkdownText` is selectable and shared but makes no comment. Codable: Work42 sends it with
/// a scene's `scene.attach` (WOR-939); an absent `sharesHighlights` reads as true, as `init` defaults it.
nonisolated public struct WidgetCommentContext: Sendable, Equatable, Codable {
    /// The widget's slug (its kind id without `widget:`).
    public var slug: String
    /// The widget's title, shown on the comment card.
    public var title: String
    /// The widget's SF Symbol, shown on the comment card.
    public var icon: String?
    /// The session the widget is in: a comment key is scoped to it (`"<sessionId>/<commentKey>"`).
    public var sessionId: String?
    /// False for a personal widget: what each person sees in it is their own, so its text surfaces share no highlights with the
    /// others (comments and dictation still work).
    public var sharesHighlights: Bool

    public init(slug: String, title: String, icon: String? = nil, sessionId: String? = nil, sharesHighlights: Bool = true) {
        self.slug = slug
        self.title = title
        self.icon = icon
        self.sessionId = sessionId
        self.sharesHighlights = sharesHighlights
    }

    private enum CodingKeys: String, CodingKey { case slug, title, icon, sessionId, sharesHighlights }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            slug: try container.decode(String.self, forKey: .slug), title: try container.decode(String.self, forKey: .title),
            icon: try container.decodeIfPresent(String.self, forKey: .icon),
            sessionId: try container.decodeIfPresent(String.self, forKey: .sessionId),
            sharesHighlights: try container.decodeIfPresent(Bool.self, forKey: .sharesHighlights) ?? true)
    }
}

extension EnvironmentValues {
    /// The widget the text surfaces below are in (see `WidgetCommentContext`). For hosts, like `hostBrowserSpotReporter`.
    @Entry public var widgetCommentContext: WidgetCommentContext? = nil
    /// "Dictate a comment on this highlight", asked of the host that owns the microphone (the iPad's `DictationModel`): the seam's
    /// selection menu has "Dictate Work42" only where this is set. A host with no dictation (the Mac) leaves it nil.
    @Entry public var dictateComment: (@MainActor (CommentableSelection) -> Void)? = nil
    /// The document a `Work42MarkdownDocument` gives its page: what the page's comments anchor to.
    @Entry var textCommentTarget: TextCommentTarget? = nil
}

public extension View {
    /// Names the file the text surfaces below comment on (an iPad's Files tile with a Markdown preview): a selection there with source
    /// lines is a comment on those lines of `absolutePath`, published for dictation and voice by the surface's seam.
    func textCommentsOnFile(_ absolutePath: String) -> some View {
        environment(\.textCommentTarget, TextCommentTarget(.file(absolutePath: absolutePath)))
    }
}

/// A comment target carried through the environment.
struct TextCommentTarget: Equatable, Sendable {
    let kind: Kind
    enum Kind: Equatable, Sendable {
        case file(absolutePath: String)
        case spec(path: String)
        case widgetDocument(slug: String, documentKey: String, title: String, icon: String?)
    }

    init(_ target: MarkdownPreviewCommentPresenter.Target) {
        switch target {
        case .widgetDocument(let slug, let key, let title, let icon): kind = .widgetDocument(slug: slug, documentKey: key, title: title, icon: icon)
        case .spec(let path): kind = .spec(path: path)
        case .file(let path): kind = .file(absolutePath: path)
        }
    }

    var target: MarkdownPreviewCommentPresenter.Target {
        switch kind {
        case .file(let path): .file(absolutePath: path)
        case .spec(let path): .spec(path: path)
        case .widgetDocument(let slug, let key, let title, let icon): .widgetDocument(slug: slug, documentKey: key, title: title, icon: icon)
        }
    }
}

// MARK: - A selection

/// What a person selected in a text surface.
@_spi(Work42Host)
public struct TextCommentSelection: Equatable {
    /// The selected text.
    public var excerpt: String
    /// The 1-based source lines it covers, when the surface has lines (a document, `CodePanel`, `Work42MarkdownText`).
    public var lines: ClosedRange<Int>?
    /// Where it is, in the surface view's coordinates: the capsule sits at it.
    public var rect: CGRect

    public init(excerpt: String, lines: ClosedRange<Int>? = nil, rect: CGRect) {
        self.excerpt = excerpt
        self.lines = lines
        self.rect = rect
    }
}

/// The comment a surface makes for a selection when it is not the seam's own (a file's lines by its path, a chat reply's message):
/// the card's label and what a body becomes. Handed to the seam with `makeCommentOverride`, so the one comment serves the capsule,
/// the iPad's menu, dictation and voice.
@_spi(Work42Host)
public struct TextCommentOverride {
    public var label: String
    public var commit: (String) -> Void

    public init(label: String, commit: @escaping (String) -> Void) {
        self.label = label
        self.commit = commit
    }
}

// MARK: - The seam

/// One text surface's way to the comment store, dictation, the shared highlights and its widget. Made from the environment and kept
/// by the surface (its coordinator); `update(environment:)` on every update.
@_spi(Work42Host)
@MainActor
public final class TextCommentSeam {
    /// The session's comment store (the throwaway default outside a session).
    public private(set) var store: PendingCommentsStore
    /// The window the surface is in: its selection belongs to that window (WOR-752).
    public private(set) var windowID: WindowFocus.ID?
    /// The widget the surface is in.
    public private(set) var context: WidgetCommentContext?
    /// False for every browser: its highlights are never shared (Yan, 2026-12-01).
    public let shares: Bool
    /// A key the surface's comments are kept under (`"<sessionId>/<commentKey>"`): with one, a comment is anchored to the selected lines
    /// and drawn as a mark; without, it is a comment on the widget.
    public var commentKey: String?
    /// A selection with no document to anchor to makes a comment on the widget. A plugin's own `MarkdownPreview` says no: it comments
    /// through its own callbacks.
    public var allowsWidgetComments = true
    /// Draw the 42 capsule over a selection (a surface that draws its own, the browser, says no).
    public var drawsCapsule = true
    /// What the capsule does. Nil: the seam's own composer, committing with the selection's `makeComment`.
    public var onCapsule: ((PlatformView, CGRect, TextCommentSelection) -> Void)?
    /// Who holds this surface's highlight in the registry: only it can clear it. Nil: the window's highlight, whoever made it.
    public var owner: String? = "text:" + UUID().uuidString
    /// A surface with a comment of its own (a file's lines, a chat reply) says it here; it is given the seam's current store. Nil, or
    /// nil answered: the document's comment, else the widget's.
    public var makeCommentOverride: ((TextCommentSelection, PendingCommentsStore) -> TextCommentOverride?)?
    /// The host's microphone, from the environment (`\.dictateComment`): the iPad's "Dictate Work42" and the Pencil squeeze use it.
    public private(set) var dictate: (@MainActor (CommentableSelection) -> Void)?

    private var rawPlace: SharedSelectionPlace?
    private var documentTarget: MarkdownPreviewCommentPresenter.Target?
    private(set) var selection: TextCommentSelection?
    private weak var selectionView: PlatformView?
    private var textSurfaces: [SharedSelectionTextSurface] = []
    private var webSurface: SharedSelectionWebSurface?
    private let presenter = MarkdownPreviewCommentPresenter()

    /// The process's registry and hub: Work42's own, or, in an extension, the ones Work42Extension forwards and connects.
    static var registry: AnnotationRegistry { .shared }
    static var hub: SharedSelectionHub { .shared }

    /// A seam for the surface whose environment this is. `shares` is false for a browser.
    public convenience init(environment: EnvironmentValues, shares: Bool = true) {
        self.init(
            store: environment.pendingComments, windowID: environment.windowFocusID, place: environment.sharedSelectionPlace,
            context: environment.widgetCommentContext, documentTarget: environment.textCommentTarget?.target, shares: shares,
            dictate: environment.dictateComment)
    }

    init(
        store: PendingCommentsStore, windowID: WindowFocus.ID?, place: SharedSelectionPlace?, context: WidgetCommentContext?,
        documentTarget: MarkdownPreviewCommentPresenter.Target?, shares: Bool,
        dictate: (@MainActor (CommentableSelection) -> Void)? = nil
    ) {
        self.store = store
        self.windowID = windowID
        self.rawPlace = place
        self.context = context
        self.documentTarget = documentTarget
        self.shares = shares
        self.dictate = dictate
    }

    /// The surface's environment changed (or it updated): the seam reads it again, and moves its shared highlights to the new place.
    /// A live selection is published again when its store changed (voice mode swaps the session's store for the turn's): the comment
    /// dictation and voice make goes where the environment says now.
    public func update(environment: EnvironmentValues) {
        let oldStore = store
        store = environment.pendingComments
        windowID = environment.windowFocusID
        context = environment.widgetCommentContext
        documentTarget = environment.textCommentTarget?.target
        dictate = environment.dictateComment
        rawPlace = environment.sharedSelectionPlace
        let place = self.place
        for surface in textSurfaces where surface.place != place { surface.place = place }
        if let webSurface, webSurface.place != place { webSurface.place = place }
        if oldStore !== store, let selection, let published = commentableSelection(for: selection) { publish(published) }
    }

    /// Where the surface's highlights are shared: nil when the seam does not share, the widget is personal, or there is no place.
    public var place: SharedSelectionPlace? {
        guard shares, context?.sharesHighlights != false else { return nil }
        return rawPlace
    }

    /// What a comment from this surface anchors to: the document the host named, else the widget's document under `commentKey`.
    public var target: MarkdownPreviewCommentPresenter.Target? {
        documentTarget ?? Self.target(commentKey: commentKey, context: context)
    }

    /// The widget's document `commentKey` names, in `context`'s session.
    static func target(commentKey: String?, context: WidgetCommentContext?) -> MarkdownPreviewCommentPresenter.Target? {
        guard let commentKey, let context else { return nil }
        return .widgetDocument(
            slug: context.slug, documentKey: "\(context.sessionId ?? "no-session")/\(commentKey)", title: context.title, icon: context.icon)
    }

    /// The comment marks to draw: the store's comments on this surface's document.
    public func ranges() -> [MarkdownCommentRange] {
        target.map { MarkdownPreviewCommentPresenter.ranges(for: $0, in: store) } ?? []
    }

    /// The same, for a surface that has no seam yet (a SwiftUI view working out what its text views draw).
    static func ranges(commentKey: String?, environment: TextCommentEnvironment) -> [MarkdownCommentRange] {
        Self.target(commentKey: commentKey, context: environment.context)
            .map { MarkdownPreviewCommentPresenter.ranges(for: $0, in: environment.store) } ?? []
    }

    // MARK: Selection

    /// The person's selection in `view` changed; nil (or nothing but spaces) when it was cleared. A commentable selection is published
    /// for dictation with the one `makeComment` the capsule's composer runs too, and the capsule shows at it.
    public func selectionChanged(_ selection: TextCommentSelection?, in view: PlatformView?) {
        guard let selection, !selection.excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            let had = self.selection != nil
            self.selection = nil
            selectionView = nil
            hideCapsule()
            if had { withdraw() }
            return
        }
        self.selection = selection
        selectionView = view
        if let published = commentableSelection(for: selection) {
            publish(published)
            noteSelectionForSqueeze()
        }
        if drawsCapsule, let view, onCapsule != nil || makeComment(for: selection) != nil {
            showCapsule(at: selection.rect, in: view)
        }
    }

    /// What dictation and voice are given for `selection`: its label, excerpt and the one `makeComment`. Nil when the surface knows
    /// no comment for it.
    func commentableSelection(for selection: TextCommentSelection) -> CommentableSelection? {
        guard let makeComment = makeComment(for: selection) else { return nil }
        return CommentableSelection(
            sourceLabel: label(for: selection), excerpt: selection.excerpt, screenRect: selectionView.flatMap(Self.screenRect(of:)),
            tile: rawPlace?.widget, makeComment: makeComment)
    }

    /// Adds the comment `body` on `selection`: the same comment dictation would make.
    public func commit(body: String, for selection: TextCommentSelection) {
        makeComment(for: selection)?(body)
    }

    /// The one comment a selection makes: the surface's own (`makeCommentOverride`), else on its lines of the document, else on the
    /// widget; nil when the surface knows none.
    func makeComment(for selection: TextCommentSelection) -> ((String) -> Void)? {
        if let own = makeCommentOverride?(selection, store) { return own.commit }
        let store = store
        let excerpt = selection.excerpt
        if let target, let lines = selection.lines {
            let source = target.commentSource
            return { body in
                store.append(PendingComment(source: source, startLine: lines.lowerBound, endLine: lines.upperBound, excerpt: excerpt, body: body))
            }
        }
        guard allowsWidgetComments, let context else { return nil }
        return { body in
            store.append(PendingComment(
                source: .widget(slug: context.slug, sourceLabel: context.title, icon: context.icon), startLine: 0, endLine: 0,
                excerpt: excerpt, body: body))
        }
    }

    /// What the composer and dictation call the selection: `spec.md:3–5`, or the widget's title.
    func label(for selection: TextCommentSelection) -> String {
        if let own = makeCommentOverride?(selection, store) { return own.label }
        if let target, let lines = selection.lines {
            return MarkdownPreviewCommentPresenter.label(for: target, startLine: lines.lowerBound, endLine: lines.upperBound)
        }
        return context?.title ?? "Selection"
    }

    /// Publishes a selection this surface made with its own comment sink (a browser's `composer.attach`) for dictation.
    public func publish(_ selection: CommentableSelection) {
        Self.registry.present(selection, in: windowID, owner: owner)
    }

    /// Takes this surface's selection back from dictation.
    public func withdraw() {
        if let owner { Self.registry.clear(in: windowID, owner: owner) } else { Self.registry.clear(in: windowID) }
    }

    // MARK: A comment dialog

    /// A comment dialog (`CommentComposerPopover`) opened in `window`: while it is open, dictation commits into it, and the others see
    /// this person writing on their highlight.
    static func composerOpened(_ selection: CommentableSelection, in window: WindowFocus.ID?) {
        registry.present(selection, in: window)
        hub.setActivity(.typing)
    }

    static func composerClosed(in window: WindowFocus.ID?) {
        registry.clear(in: window)
        hub.endActivity(.typing)
    }

    // MARK: Shared highlights

    /// The text's part in the shared highlights, bound to this seam's place; nil when the seam does not share.
    public func share(text host: any SharedSelectionTextHost) -> SharedSelectionTextSurface? {
        share(text: host, polls: false)
    }

    /// As `share(text:)`; `polls`: the host does not say when its selection changes (an editor that keeps its own delegate): it is
    /// read on a short beat.
    public func share(text host: any SharedSelectionTextHost, polls: Bool) -> SharedSelectionTextSurface? {
        guard shares else { return nil }
        let surface = SharedSelectionTextSurface(host: host, place: place, polls: polls, hub: Self.hub)
        textSurfaces.append(surface)
        return surface
    }

    /// The page's part in the shared highlights; nil when the seam does not share. The page reports its own selection: it is never
    /// read on a beat (`evaluateJavaScript` in quick succession can take down an extension's web content, WOR-937).
    public func share(web: WKWebView) -> SharedSelectionWebSurface? {
        guard shares else { return nil }
        webSurface?.detach()
        let surface = SharedSelectionWebSurface(webView: web, place: place, hub: Self.hub, polls: false)
        webSurface = surface
        return surface
    }

    /// The surface went away: its highlight goes for everyone, its capsule and its selection for dictation.
    public func detach() {
        for surface in textSurfaces { surface.detach() }
        textSurfaces = []
        webSurface?.detach()
        webSurface = nil
        hideCapsule(animated: false)
        if selection != nil { withdraw() }
        selection = nil
        forgetSqueeze()
    }

    // MARK: The capsule

    /// One capsule per window: a surface showing its capsule takes it from any other in the same window (WOR-937).
    private static var capsuleHolders: [WindowFocus.ID?: WeakSeam] = [:]

    private final class WeakSeam {
        weak var seam: TextCommentSeam?
        init(_ seam: TextCommentSeam) { self.seam = seam }
    }

    private func takeCapsule() {
        if let holder = Self.capsuleHolders[windowID]?.seam, holder !== self { holder.hideCapsule() }
        Self.capsuleHolders[windowID] = WeakSeam(self)
    }

    #if canImport(AppKit)
    private(set) var capsuleHost: NSHostingView<Work42CommentCapsule>?

    /// Shows (or moves) the capsule at `rect`, a selection in `view`'s coordinates.
    func showCapsule(at rect: CGRect, in view: NSView) {
        takeCapsule()
        let flipped = view.isFlipped ? rect : CGRect(x: rect.minX, y: view.bounds.height - rect.maxY, width: rect.width, height: rect.height)
        var frame = MarkdownCommentCapsulePlacement.frame(selection: flipped, container: view.bounds.size)
        if !view.isFlipped { frame.origin.y = view.bounds.height - frame.maxY }
        if let host = capsuleHost, host.superview === view {
            host.frame = frame
            return
        }
        hideCapsule(animated: false)
        let host = NSHostingView(rootView: Work42CommentCapsule(label: "Comment") { [weak self] in self?.capsuleClicked() })
        host.frame = frame
        view.addSubview(host)
        capsuleHost = host
    }

    /// Takes the capsule away (a short fade); the selection stays.
    public func hideCapsule(animated: Bool = true) {
        guard let host = capsuleHost else { return }
        capsuleHost = nil
        if Self.capsuleHolders[windowID]?.seam === self { Self.capsuleHolders[windowID] = nil }
        guard animated else { host.removeFromSuperview(); return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.14
            host.animator().alphaValue = 0
        }, completionHandler: { host.removeFromSuperview() })
    }

    var isShowingCapsule: Bool { capsuleHost != nil }

    /// The capsule was clicked: the surface's own action, else the composer next to the capsule.
    func capsuleClicked() {
        guard let host = capsuleHost, let view = host.superview, let selection else { return }
        let anchor = host.frame
        hideCapsule()
        if let onCapsule {
            onCapsule(view, anchor, selection)
            return
        }
        guard let makeComment = makeComment(for: selection) else { return }
        presenter.presentComposer(
            anchorView: view, anchorRect: anchor, sourceLabel: label(for: selection),
            excerpt: MarkdownPreviewCommentPresenter.firstLines(selection.excerpt, 3), windowID: windowID
        ) { [weak view] body in
            makeComment(body)
            // The highlight has done its job: the text lets go of it (which takes it back from dictation).
            if let text = view as? NSTextView { text.setSelectedRange(NSRange(location: text.selectedRange().location, length: 0)) }
        }
    }

    /// The composer the capsule opened, while it is on screen (tests).
    var composerPopover: NSPopover? { presenter.shownPopover }

    private static func screenRect(of view: NSView) -> CGRect? {
        guard let window = view.window else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }

    // The Pencil squeeze is an iPad thing.
    private func noteSelectionForSqueeze() {}
    private func forgetSqueeze() {}
    #else
    // The capsule is a Mac affordance: on iPadOS the selection menu's "Comment" and "Dictate" are the seam's (`editMenuActions`).
    func showCapsule(at rect: CGRect, in view: UIView) { takeCapsule() }
    public func hideCapsule(animated: Bool = true) {
        if Self.capsuleHolders[windowID]?.seam === self { Self.capsuleHolders[windowID] = nil }
    }
    var isShowingCapsule: Bool { false }
    func capsuleClicked() {}

    private static func screenRect(of view: UIView) -> CGRect? {
        guard let window = view.window else { return nil }
        return window.screen.coordinateSpace.convert(view.bounds, from: view)
    }

    // MARK: The iPad's selection menu and squeeze

    /// "Dictate Work42" (where the host has a microphone) and "Comment Work42" for the surface's live selection, to go first in its
    /// edit menu: both act on `selection` and its one `makeComment`, the very comment the registry holds. Empty when there is no
    /// commentable selection, so a caret's menu gets nothing.
    public func editMenuActions() -> [UIMenuElement] {
        guard let selection, makeComment(for: selection) != nil else { return [] }
        var actions: [UIMenuElement] = []
        if dictate != nil {
            actions.append(Work42CommentMenu.dictateAction { [weak self] in _ = self?.dictateSelection() })
        }
        actions.append(Work42CommentMenu.action { [weak self] in self?.presentNoteBox() })
        return actions
    }

    /// Dictates a comment on the live selection (the menu's microphone and the Pencil squeeze). False when there is none.
    @discardableResult
    public func dictateSelection() -> Bool {
        guard let selection, let dictate, let published = commentableSelection(for: selection) else { return false }
        dictate(published)
        return true
    }

    /// "Comment": the note box, a popover pointing at the selection, committing the selection's `makeComment`.
    func presentNoteBox() {
        guard let selection, let view = selectionView, let makeComment = makeComment(for: selection),
              let presenter = Self.presenter(above: view), presenter.presentedViewController == nil else { return }
        let label = label(for: selection)
        let window = windowID
        var box: UIHostingController<AnyView>?
        let isPresented = Binding<Bool>(
            get: { true }, set: { presented in if !presented { box?.dismiss(animated: true) } })
        let composer = CommentComposerPopover(
            sourceLabel: label, excerpt: MarkdownPreviewCommentPresenter.firstLines(selection.excerpt, 3),
            onCommit: { [weak self, weak view] body in
                makeComment(body)
                self?.letGoOfSelection(in: view)
            },
            isPresented: isPresented)
        let host = UIHostingController(rootView: AnyView(composer.environment(\.windowFocusID, window)))
        box = host
        host.modalPresentationStyle = .popover
        host.preferredContentSize = CGSize(width: 340, height: 220)
        if let popover = host.popoverPresentationController {
            popover.sourceView = view
            popover.sourceRect = selection.rect.isNull || selection.rect.isEmpty
                ? CGRect(x: view.bounds.midX, y: view.bounds.minY, width: 1, height: 1) : selection.rect
            popover.permittedArrowDirections = [.up, .down]
        }
        presenter.present(host, animated: true)
    }

    /// The highlight has done its job: the text (or the page) lets go of it, which takes it back from dictation.
    private func letGoOfSelection(in view: UIView?) {
        if let text = view as? UITextView {
            text.selectedTextRange = nil
        } else if let web = view as? WKWebView {
            web.evaluateJavaScript("(function(){var s=window.getSelection(); if(s){ s.removeAllRanges(); }})()", completionHandler: nil)
        }
    }

    /// The view controller to present over `view`: the top of what is presented from the one that holds it.
    private static func presenter(above view: UIView) -> UIViewController? {
        var responder: UIResponder? = view
        while let next = responder?.next {
            if let controller = next as? UIViewController {
                var top = controller
                while let presented = top.presentedViewController { top = presented }
                return top
            }
            responder = next
        }
        return nil
    }

    /// The Pencil squeeze runs the same "Dictate Work42" while this surface holds the selection last made in the window (AC166).
    private func noteSelectionForSqueeze() {
        Work42SelectionDictation.register(self, window: { [weak self] in self?.windowID }) { [weak self] in
            self?.dictateSelection() ?? false
        }
        Work42SelectionDictation.noteSelectionChanged(self)
    }

    private func forgetSqueeze() { Work42SelectionDictation.unregister(self) }
    #endif
}

// MARK: - The catalog

/// Every public SDK text component, by type name: each reaches comments, dictation and shared highlights only through
/// `TextCommentSeam`. `TextSurfaceCatalogTests` fails when a public view type that shows selectable text (`.textSelection(`, a text
/// view, a web view) is in neither list; Work42Extension's scene test (WOR-939) drives a selection in each of `all`.
@_spi(Work42Host)
public enum TextSurfaceCatalog {
    public static let all: [String] = [
        "Work42MarkdownDocument",
        "MarkdownPreview",
        "Work42MarkdownText",
        "CodePanel",
        "CodePanelCode",
        "Work42SelectableProse",
        "CommentComposerPopover",
        // Work42PluginKit: its seam never shares (browsers share no highlights between people).
        "BrowserSurface",
    ]

    /// Public view types that show text or a page but are not text a person comments on, and why.
    public static let exclusions: [String: String] = [
        "WebSectionView": "A raw web section with no comment layer: plugins show pages with BrowserSurface (AuthoringPlugins.md; the CLI lint warns).",
        "PolicyWebView": "The web view class every SDK page is built on; the surfaces that show it (MarkdownPreview, BrowserSurface) are catalogued.",
        "AutoHeightWebView": "An artifact embed; Work42 comments on artifacts with its own layer. Joins the seam with the artifact URL bridge (WOR-936 G, not 1a).",
        "BrowserChromeRow": "The browser's address bar: an input, not text a person comments on.",
        "CommentViewerPopover": "Shows a pending comment's own note; deleting one goes through the store, which the seam's host mirrors.",
    ]
}

// MARK: - Reading it in a view

/// The environment a seam is made from, for a SwiftUI view or modifier (a representable reads `context.environment` instead).
@_spi(Work42Host)
@MainActor
@propertyWrapper
public struct TextCommentEnvironment: DynamicProperty {
    @Environment(\.pendingComments) private var pendingComments
    @Environment(\.windowFocusID) private var window
    @Environment(\.sharedSelectionPlace) private var sharedPlace
    @Environment(\.widgetCommentContext) private var commentContext
    @Environment(\.textCommentTarget) private var commentTarget

    public init() {}

    public var wrappedValue: TextCommentEnvironment { self }

    public var store: PendingCommentsStore { pendingComments }
    public var windowID: WindowFocus.ID? { window }
    public var context: WidgetCommentContext? { commentContext }

    /// A seam for this environment.
    public func seam(shares: Bool = true) -> TextCommentSeam {
        TextCommentSeam(
            store: pendingComments, windowID: window, place: sharedPlace, context: commentContext,
            documentTarget: commentTarget?.target, shares: shares)
    }
}

/// Builds `content` with the comment environment, again whenever the session's comments change (so its marks follow the strip).
struct TextCommentsReader<Content: View>: View {
    @TextCommentEnvironment private var comments
    let content: (TextCommentEnvironment) -> Content

    init(@ViewBuilder content: @escaping (TextCommentEnvironment) -> Content) {
        self.content = content
    }

    var body: some View {
        Observing(store: comments.store) { content(comments) }
    }

    private struct Observing<Inner: View>: View {
        @ObservedObject var store: PendingCommentsStore
        let inner: () -> Inner

        init(store: PendingCommentsStore, @ViewBuilder inner: @escaping () -> Inner) {
            self.store = store
            self.inner = inner
        }

        var body: some View { inner() }
    }
}
