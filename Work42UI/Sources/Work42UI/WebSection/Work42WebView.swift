// Work42WebView.swift — the one constructor for every web view, and the link policy it installs (linear42 s24).
//
// Every `WKWebView` Work42 shows is built by `Work42WebView.make`. An interactive one is a `PolicyWebView`:
// it hands every clicked link, every route change a click causes, and every popup to the host's single
// `WebLinkHost.handler` (the Open Link intent), so no surface can exist without link routing. An offscreen one
// (snapshot renderers, diagram canvases) is a plain `WKWebView` that never shows a link to anyone.
//
// What the policy sees:
//   * click        — a click on an `<a href>` (caught in the page, capture phase, before the app's handlers) or a
//                    `.linkActivated` navigation the page script missed (the context menu's Open Link).
//   * routeChange  — a single-page app's `pushState`/`replaceState` to a new path within a second of a click or
//                    Enter. A safety net for apps like Linear that navigate from non-link elements. The host can
//                    take it (the page is reverted) or leave it in place.
//   * popup        — `window.open` / `target=_blank`. Owned elsewhere: routed. Unowned: a real popup attached to
//                    the opener, so sign-in windows keep their `window.opener`.
// Everything else (redirects, form posts, reloads, back/forward, subframes) is left alone.

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import Foundation
import OSLog
import SwiftUI
import WebKit

// MARK: - Public types

public enum WebLinkKind: Sendable {
    case click
    case routeChange
    case popup
}

/// A link the web view offers the host.
public struct WebLinkRequest {
    public let url: URL
    /// The widget the web view belongs to (`PolicyWebView.linkSource`), nil for surfaces that are no widget.
    public let source: String?
    /// The page the link was found on.
    public let pageURL: URL?
    public let kind: WebLinkKind
    public weak var window: PlatformWindow?

    public init(url: URL, source: String?, pageURL: URL?, kind: WebLinkKind, window: PlatformWindow?) {
        self.url = url
        self.source = source
        self.pageURL = pageURL
        self.kind = kind
        self.window = window
    }
}

public enum WebLinkOutcome: Sendable {
    /// The host opened the link somewhere else.
    case taken
    /// The host declined: the web view carries on in place.
    case keptInPlace
}

/// How the host decides links. Registered once, at launch (`WebLinkHost.handler`).
public struct WebLinkHandler {
    /// Decide a link. Call `completion` exactly once, possibly later (the host may ask the user to pick).
    public var open: (WebLinkRequest, @escaping @MainActor (WebLinkOutcome) -> Void) -> Void
    /// Whether a widget other than `source` owns `url` (decides whether a popup is routed or stays attached).
    public var ownsElsewhere: (_ url: URL, _ source: String?) -> Bool
    /// Whether the widget `source` itself owns `url`: a link right-clicked in it that it handles by opening a tab
    /// of its own. Nil (the default) means the right-click menu is never customized.
    public var ownsHere: ((_ url: URL, _ source: String?) -> Bool)?
    /// The display name of the widget `source` ("GitHub"), for the right-click item "Open in New Tab in <name>".
    public var title: ((_ source: String) -> String?)?

    public init(
        open: @escaping (WebLinkRequest, @escaping @MainActor (WebLinkOutcome) -> Void) -> Void,
        ownsElsewhere: @escaping (_ url: URL, _ source: String?) -> Bool
    ) {
        self.open = open
        self.ownsElsewhere = ownsElsewhere
    }

    /// Adds the right-click item "Open in New Tab in <widget>" for links the source widget owns.
    public init(
        open: @escaping (WebLinkRequest, @escaping @MainActor (WebLinkOutcome) -> Void) -> Void,
        ownsElsewhere: @escaping (_ url: URL, _ source: String?) -> Bool,
        ownsHere: @escaping (_ url: URL, _ source: String?) -> Bool,
        title: @escaping (_ source: String) -> String?
    ) {
        self.open = open
        self.ownsElsewhere = ownsElsewhere
        self.ownsHere = ownsHere
        self.title = title
    }
}

public enum WebLinkHost {
    /// Nil until the host registers one; a web view with no handler leaves every link in place.
    public static var handler: WebLinkHandler?
}

public enum WebViewRole: Sendable {
    case interactive(source: String?)
    case offscreen
}

public enum Work42WebView {
    /// How many web views made by `make` are still alive. Readable from any thread (perf telemetry reads it
    /// off the main actor); only the number leaves the process, never a view or its address.
    public nonisolated static var liveCount: Int { WebViewCensus.shared.count }

    /// The only way to create a web view in Work42. `configuration` carries the caller's scripts and handlers.
    public static func make(
        configuration: WKWebViewConfiguration = WKWebViewConfiguration(),
        role: WebViewRole,
        frame: CGRect = .zero
    ) -> WKWebView {
        switch role {
        case .offscreen:
            let view = WKWebView(frame: frame, configuration: configuration)
            WebViewCensus.shared.add(view)
            return view
        case .interactive:
            return make(PolicyWebView.self, configuration: configuration, role: role, frame: frame)
        }
    }

    /// Builds one of the SDK's own `PolicyWebView` subclasses (overscroll passthrough, the markdown renderer's
    /// scroll forwarding). An `.offscreen` role leaves the subclass without a link policy.
    static func make<T: PolicyWebView>(
        _ type: T.Type,
        configuration: WKWebViewConfiguration = WKWebViewConfiguration(),
        role: WebViewRole,
        frame: CGRect = .zero
    ) -> T {
        let view = type.init(frame: frame, configuration: configuration)
        view.install(role)
        WebViewCensus.shared.add(view)
        return view
    }
}

/// What memory telemetry may know about one live web page: the site's host and nothing else of its address, the process
/// that renders it, and whether it is on screen.
public nonisolated struct WebPageInfo: Sendable, Equatable {
    /// The site's host (`github.com`), `private` for a page with no persistent data store, `local` for a page with no host
    /// (a file or an `about:` page). Never a path, a query, a port, credentials or a title.
    public let host: String
    /// The WebKit content process that renders the page; nil when the system does not say.
    public let processID: Int32?
    /// The page's web view is in a window that is on screen.
    public let isShown: Bool
    /// The widget that owns the page (`PolicyWebView.linkSource`), when it has one.
    public let linkSource: String?
    /// A number that tells this page from the others for as long as it lives (a hash of the web view's identity, never its
    /// address): telemetry follows a page's age and hidden time with it. 0 when unknown.
    public let pageId: UInt32
    /// Why the idle reaper keeps this page, as a short code (`driven`, `held`, `unsaved_input`, `call`); nil when it says nothing.
    public let holdReason: String?

    /// The initializer before `pageId` and `holdReason` existed, kept so the public API only grows.
    public init(host: String, processID: Int32?, isShown: Bool, linkSource: String?) {
        self.init(host: host, processID: processID, isShown: isShown, linkSource: linkSource, pageId: 0, holdReason: nil)
    }

    public init(host: String, processID: Int32?, isShown: Bool, linkSource: String?, pageId: UInt32, holdReason: String? = nil) {
        self.host = host
        self.processID = processID
        self.isShown = isShown
        self.linkSource = linkSource
        self.pageId = pageId
        self.holdReason = holdReason
    }

    /// The host of `url`, lowercased, or `local` when it has none.
    public static func host(of url: URL?) -> String {
        guard let host = url?.host(percentEncoded: false)?.lowercased(), !host.isEmpty else { return "local" }
        return host
    }
}

extension Work42WebView {
    /// The live pages, for memory telemetry (detailed diagnostics only). Reads each view's address, window and process, so it runs on the
    /// main actor; it keeps nothing and hands out only `WebPageInfo`.
    @MainActor
    public static func livePages() -> [WebPageInfo] {
        WebViewCensus.shared.liveViews().map { view in
            let persistent = view.configuration.websiteDataStore.isPersistent
            var pid: Int32?
            // `_webProcessIdentifier` is WebKit's own read-only property; asked only when the view answers to it.
            let selector = NSSelectorFromString("_webProcessIdentifier")
            if view.responds(to: selector), let value = view.value(forKey: "_webProcessIdentifier") as? Int32, value > 0 {
                pid = value
            }
            #if canImport(AppKit)
            let shown = view.window != nil && !view.isHiddenOrHasHiddenAncestor
            #else
            let shown = view.window != nil && !view.isHidden
            #endif
            return WebPageInfo(
                host: persistent ? WebPageInfo.host(of: view.url) : "private",
                processID: pid,
                isShown: shown,
                linkSource: (view as? PolicyWebView)?.linkSource,
                pageId: UInt32(truncatingIfNeeded: ObjectIdentifier(view).hashValue),
                // A page that is not shown always says why it lives. The reaper says nothing for a page it thinks a window shows, so
                // a hidden page it calls attached is named for that disagreement, never left without a reason (WOR-1082).
                holdReason: shown ? nil : (holdReasonProvider.map { $0(view) ?? "attached_hidden" } ?? "not_registered"))
        }
    }

    /// Set by whatever decides when a page is given up (the idle reaper): answers why that page is kept right now, as a short
    /// code, or nil. Read on the main actor while telemetry lists pages.
    @MainActor public static var holdReasonProvider: ((WKWebView) -> String?)?
}

/// Weak references to the web views `Work42WebView.make` built, so the live ones can be counted.
nonisolated final class WebViewCensus: @unchecked Sendable {
    static let shared = WebViewCensus()

    private struct Entry { weak var view: WKWebView? }

    private let lock = NSLock()
    private var entries: [Entry] = []

    func add(_ view: WKWebView) {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.view == nil }
        entries.append(Entry(view: view))
    }

    /// The live views, oldest first. Main actor only: a view is touched from the main actor.
    @MainActor
    func liveViews() -> [WKWebView] {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.view == nil }
        return entries.compactMap(\.view)
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        entries.removeAll { $0.view == nil }
        return entries.count
    }
}

extension EnvironmentValues {
    /// The widget id the surrounding view belongs to; an embedded web view passes it as its link source.
    @Entry public var work42LinkSource: String?
}

// MARK: - PolicyWebView

/// An interactive web view whose navigation and UI delegates are fronted by the link policy. Subclass it for
/// a view that needs its own behaviour and build it with `Work42WebView.make(_:configuration:role:)`.
public class PolicyWebView: WKWebView {
    public var linkSource: String?

    /// Hosts that can show a popup as a tab adopt the popup web view here and return true. Returning false (or
    /// leaving this nil) makes the policy offer an http(s) popup to Open Link instead.
    public var popupHandler: ((_ popup: PolicyWebView) -> Bool)?

    /// Called when the page closes its own window (`window.close()`), which is how a popup tab goes away.
    public var onClose: (() -> Void)?

    #if !canImport(AppKit)
    /// What the "Comment" item of the selection menu does. Nil leaves the menu as the system draws it. Set by the layer that turns
    /// a highlight into a comment (WOR-604).
    public var commentMenuHandler: (() -> Void)?
    /// What the microphone item of the selection menu does: dictate the comment on the highlighted text (WOR-605). Nil: no item.
    public var dictateMenuHandler: (() -> Void)?

    private var clearingSelection: NSObjectProtocol?

    /// While on screen, drops the page's text selection when a highlight has been used up (`.work42ClearTextSelection`).
    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            if let clearingSelection { NotificationCenter.default.removeObserver(clearingSelection) }
            clearingSelection = nil
        } else if clearingSelection == nil {
            clearingSelection = NotificationCenter.default.addObserver(
                forName: .work42ClearTextSelection, object: nil, queue: .main
            ) { [weak self] note in
                // Only the window the highlight was in (WOR-752): another window's page keeps its selection.
                let named = note.namedWindow
                MainActor.assumeIsolated {
                    guard let self else { return }
                    if let named, named != WindowFocus.id(of: self) { return }
                    self.evaluateJavaScript("(function(){var s=window.getSelection(); if(s){ s.removeAllRanges(); }})()", completionHandler: nil)
                }
            }
        }
    }

    /// Puts "Comment", with the 42 mark, first in the edit menu shown over a selection: the first of the very group that holds
    /// Copy, not a group of its own after it, so it is on the menu's first row and not behind its "more" arrow.
    public override func buildMenu(with builder: any UIMenuBuilder) {
        super.buildMenu(with: builder)
        guard let handler = commentMenuHandler else { return }
        // The microphone first, the 42 comment second.
        var added: [UIMenuElement] = []
        if let dictate = dictateMenuHandler { added.append(Work42CommentMenu.dictateAction(dictate)) }
        added.append(Work42CommentMenu.action(handler))
        if builder.menu(for: .standardEdit) != nil {
            builder.replaceChildren(ofMenu: .standardEdit) { added + $0 }
        } else {
            builder.insertChild(UIMenu(options: .displayInline, children: added), atStartOfMenu: .root)
        }
    }
    #endif

    /// Internal so the link-policy tests can drive the proxy directly.
    let policy = LinkPolicyProxy()
    private var policyActive = false
    private weak var callerNavigation: (any WKNavigationDelegate)?
    private weak var callerUI: (any WKUIDelegate)?

    public required override init(frame: CGRect, configuration: WKWebViewConfiguration) {
        super.init(frame: frame, configuration: configuration)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("PolicyWebView is built by Work42WebView.make") }

    /// Offers a link the page could not route itself (a `path:line` reference, a relative href in a page with no
    /// base URL) to the host's Open Link. A view with no policy ignores it.
    func offerLink(_ url: URL) {
        guard policyActive else { return }
        policy.offer(url, kind: .click) { _ in }
    }

    /// Turns the link policy on for an interactive role. Offscreen leaves the view as a plain web view.
    func install(_ role: WebViewRole) {
        guard case .interactive(let source) = role, !policyActive else { return }
        linkSource = source
        policy.webView = self
        let controller = configuration.userContentController
        controller.addUserScript(WKUserScript(
            source: WebSectionScript.linkPolicy(handlerName: LinkPolicyProxy.handlerName),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        controller.add(LinkMessageRelay(policy), name: LinkPolicyProxy.handlerName)
        policyActive = true
        callerNavigation = super.navigationDelegate
        callerUI = super.uiDelegate
        policy.callerNavigation = callerNavigation
        policy.callerUI = callerUI
        super.navigationDelegate = policy
        super.uiDelegate = policy
    }

    /// A link the source widget owns gets "Open in New Tab in <widget>" first in its context menu (see
    /// `LinkPolicyProxy.customizeMenu`). Everything else about the menu is WebKit's.
    #if canImport(AppKit)
    public override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        guard policyActive else { return }
        policy.customizeMenu(menu, source: linkSource)
    }
    #endif

    public override var navigationDelegate: (any WKNavigationDelegate)? {
        get { policyActive ? callerNavigation : super.navigationDelegate }
        set {
            guard policyActive else { super.navigationDelegate = newValue; return }
            callerNavigation = newValue
            policy.callerNavigation = newValue
            super.navigationDelegate = policy
        }
    }

    public override var uiDelegate: (any WKUIDelegate)? {
        get { policyActive ? callerUI : super.uiDelegate }
        set {
            guard policyActive else { super.uiDelegate = newValue; return }
            callerUI = newValue
            policy.callerUI = newValue
            super.uiDelegate = policy
        }
    }
}

/// Keeps the script message handler from retaining the policy (and through it the web view).
private final class LinkMessageRelay: NSObject, WKScriptMessageHandler {
    private weak var policy: LinkPolicyProxy?
    init(_ policy: LinkPolicyProxy) { self.policy = policy }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        policy?.handle(message.body)
    }
}

// MARK: - The policy

final class LinkPolicyProxy: NSObject, WKNavigationDelegate, WKUIDelegate {
    static let handlerName = "w42Link"
    private static let schemes: Set<String> = ["http", "https", "work42", "file"]

    weak var webView: PolicyWebView?
    // Read by the Objective-C forwarding hooks below, which the runtime calls on the thread WebKit uses (main).
    nonisolated(unsafe) weak var callerNavigation: (any WKNavigationDelegate)?
    nonisolated(unsafe) weak var callerUI: (any WKUIDelegate)?

    /// The link under the last right-click in the page, if any (reported by the page script).
    var lastContextLink: URL?
    /// Set when the context menu was customized: the link a following new-window request is the user choosing
    /// "Open in New Tab in <widget>" for. One-shot.
    var openSeparatelyLink: URL?

    #if canImport(AppKit)
    private static let openLinkInNewWindowItem = NSUserInterfaceItemIdentifier("WKMenuItemIdentifierOpenLinkInNewWindow")

    /// Retitles WebKit's "Open Link in New Window" item to "Open in New Tab in <widget>", moves it first and arms
    /// the next new-window request for that link to be offered to the host as a popup (the owning widget opens
    /// it as a tab of its own). Leaves the menu untouched unless the source widget owns the right-clicked link.
    func customizeMenu(_ menu: NSMenu, source: String?) {
        openSeparatelyLink = nil
        guard let source, let link = lastContextLink,
              let handler = WebLinkHost.handler,
              handler.ownsHere?(link, source) == true,
              let name = handler.title?(source),
              let item = menu.items.first(where: { $0.identifier == Self.openLinkInNewWindowItem }) else { return }
        item.title = "Open in New Tab in \(name)"
        menu.removeItem(item)
        menu.insertItem(item, at: 0)
        menu.insertItem(.separator(), at: 1)
        openSeparatelyLink = link
    }
    #endif

    /// A link the host kept in place is let through once: its replayed click (or load) must not be asked again.
    private var allowedOnce: [String: Date] = [:]

    // MARK: Forwarding
    //
    // WebKit asks `respondsToSelector:` once, when a delegate is assigned, and caches the answers. The callers are
    // held weakly, so answering for them dynamically promised methods that a released caller could no longer take
    // and WebKit aborted with `doesNotRecognizeSelector`. Every method a caller can implement is therefore a real
    // method below: it forwards while the caller is alive and responds, and otherwise applies WebKit's own default.

    // MARK: Navigation lifecycle

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        guard let caller = callerNavigation,
              caller.responds(to: #selector(WKNavigationDelegate.webView(_:didStartProvisionalNavigation:))) else { return }
        caller.webView?(webView, didStartProvisionalNavigation: navigation)
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        guard let caller = callerNavigation,
              caller.responds(to: #selector(WKNavigationDelegate.webView(_:didCommit:))) else { return }
        caller.webView?(webView, didCommit: navigation)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard let caller = callerNavigation,
              caller.responds(to: #selector(WKNavigationDelegate.webView(_:didFinish:))) else { return }
        caller.webView?(webView, didFinish: navigation)
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        guard let caller = callerNavigation,
              caller.responds(to: #selector(WKNavigationDelegate.webView(_:didFail:withError:))) else { return }
        caller.webView?(webView, didFail: navigation, withError: error)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard let caller = callerNavigation,
              caller.responds(to: #selector(WKNavigationDelegate.webView(_:didFailProvisionalNavigation:withError:))) else { return }
        caller.webView?(webView, didFailProvisionalNavigation: navigation, withError: error)
    }

    func webView(_ webView: WKWebView, didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!) {
        guard let caller = callerNavigation,
              caller.responds(to: #selector(WKNavigationDelegate.webView(_:didReceiveServerRedirectForProvisionalNavigation:))) else { return }
        caller.webView?(webView, didReceiveServerRedirectForProvisionalNavigation: navigation)
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard let caller = callerNavigation,
              caller.responds(to: #selector(WKNavigationDelegate.webViewWebContentProcessDidTerminate(_:))) else { return }
        caller.webViewWebContentProcessDidTerminate?(webView)
    }

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationResponse: WKNavigationResponse,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationResponsePolicy) -> Void
    ) {
        guard let caller = callerNavigation,
              caller.responds(to: Selector(("webView:decidePolicyForNavigationResponse:decisionHandler:"))) else {
            decisionHandler(.allow)
            return
        }
        caller.webView?(webView, decidePolicyFor: navigationResponse, decisionHandler: decisionHandler)
    }

    /// Authentication: a released caller (or one with no opinion) gets WebKit's default handling, exactly as if no
    /// delegate method existed.
    func webView(
        _ webView: WKWebView,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard let caller = callerNavigation,
              caller.responds(to: Selector(("webView:didReceiveAuthenticationChallenge:completionHandler:"))) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        caller.webView?(webView, didReceive: challenge, completionHandler: completionHandler)
    }

    // MARK: JavaScript panels and file picker

    func webView(
        _ webView: WKWebView,
        runJavaScriptAlertPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable () -> Void
    ) {
        guard let caller = callerUI,
              caller.responds(to: #selector(WKUIDelegate.webView(_:runJavaScriptAlertPanelWithMessage:initiatedByFrame:completionHandler:))) else {
            completionHandler()
            return
        }
        caller.webView?(webView, runJavaScriptAlertPanelWithMessage: message, initiatedByFrame: frame, completionHandler: completionHandler)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptConfirmPanelWithMessage message: String,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
    ) {
        guard let caller = callerUI,
              caller.responds(to: #selector(WKUIDelegate.webView(_:runJavaScriptConfirmPanelWithMessage:initiatedByFrame:completionHandler:))) else {
            completionHandler(false)
            return
        }
        caller.webView?(webView, runJavaScriptConfirmPanelWithMessage: message, initiatedByFrame: frame, completionHandler: completionHandler)
    }

    func webView(
        _ webView: WKWebView,
        runJavaScriptTextInputPanelWithPrompt prompt: String,
        defaultText: String?,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable (String?) -> Void
    ) {
        guard let caller = callerUI,
              caller.responds(to: #selector(WKUIDelegate.webView(_:runJavaScriptTextInputPanelWithPrompt:defaultText:initiatedByFrame:completionHandler:))) else {
            completionHandler(nil)
            return
        }
        caller.webView?(webView, runJavaScriptTextInputPanelWithPrompt: prompt, defaultText: defaultText, initiatedByFrame: frame, completionHandler: completionHandler)
    }

    func webView(
        _ webView: WKWebView,
        runOpenPanelWith parameters: WKOpenPanelParameters,
        initiatedByFrame frame: WKFrameInfo,
        completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
    ) {
        guard let caller = callerUI,
              caller.responds(to: #selector(WKUIDelegate.webView(_:runOpenPanelWith:initiatedByFrame:completionHandler:))) else {
            completionHandler(nil)
            return
        }
        caller.webView?(webView, runOpenPanelWith: parameters, initiatedByFrame: frame, completionHandler: completionHandler)
    }

    func webViewDidClose(_ webView: WKWebView) {
        (webView as? PolicyWebView)?.onClose?()
        if let caller = callerUI, caller.responds(to: #selector(WKUIDelegate.webViewDidClose(_:))) {
            caller.webViewDidClose?(webView)
        }
    }

    // MARK: Messages from the page

    func handle(_ body: Any) {
        guard let webView,
              let dict = body as? [String: Any],
              let kindName = dict["kind"] as? String,
              let urlString = dict["url"] as? String,
              let url = URL(string: urlString)
        else { return }

        switch kindName {
        case "click":
            offer(url, kind: .click) { [weak self, weak webView] outcome in
                guard outcome == .keptInPlace, let self, let webView else { return }
                self.allowOnce(url)
                webView.evaluateJavaScript("window.__w42Links && window.__w42Links.replay()", completionHandler: nil)
            }
        case "contextLink":
            lastContextLink = url
        case "contextClear":
            lastContextLink = nil
            openSeparatelyLink = nil
        case "routeChange":
            let replaced = dict["replaced"] as? Bool ?? false
            let previous = dict["previous"] as? String ?? ""
            offer(url, kind: .routeChange) { [weak webView] outcome in
                guard outcome == .taken, let webView else { return }
                let js = "window.__w42Links && window.__w42Links.revert(\(replaced), \(WebSectionScript.jsStringLiteral(previous)))"
                webView.evaluateJavaScript(js, completionHandler: nil)
            }
        default:
            break
        }
    }

    /// Ask the host; no handler means the link stays where it is.
    func offer(_ url: URL, kind: WebLinkKind, completion: @escaping @MainActor (WebLinkOutcome) -> Void) {
        guard let webView, let handler = WebLinkHost.handler else {
            completion(.keptInPlace)
            return
        }
        handler.open(
            WebLinkRequest(url: url, source: webView.linkSource, pageURL: webView.url, kind: kind, window: webView.window),
            completion
        )
    }

    private func allowOnce(_ url: URL) {
        allowedOnce = allowedOnce.filter { $0.value > Date() }
        allowedOnce[url.absoluteString] = Date().addingTimeInterval(3)
    }

    private func consumeAllowance(_ url: URL) -> Bool {
        guard let until = allowedOnce.removeValue(forKey: url.absoluteString) else { return false }
        return until > Date()
    }

    // MARK: Navigation

    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        preferences: WKWebpagePreferences,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
    ) {
        if navigationAction.navigationType == .linkActivated,
           navigationAction.targetFrame?.isMainFrame == true,
           let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(), Self.schemes.contains(scheme),
           !isSameDocumentFragment(url, of: webView.url),
           !consumeAllowance(url) {
            decisionHandler(.cancel, preferences)
            offer(url, kind: .click) { [weak webView] outcome in
                guard outcome == .keptInPlace, let webView else { return }
                webView.load(URLRequest(url: url))
            }
            return
        }
        if let caller = callerNavigation,
           caller.responds(to: Selector(("webView:decidePolicyForNavigationAction:preferences:decisionHandler:"))) {
            caller.webView?(webView, decidePolicyFor: navigationAction, preferences: preferences, decisionHandler: decisionHandler)
        } else if let caller = callerNavigation,
                  caller.responds(to: Selector(("webView:decidePolicyForNavigationAction:decisionHandler:"))) {
            caller.webView?(webView, decidePolicyFor: navigationAction) { policy in decisionHandler(policy, preferences) }
        } else {
            decisionHandler(.allow, preferences)
        }
    }

    private func isSameDocumentFragment(_ url: URL, of current: URL?) -> Bool {
        guard url.fragment != nil, let current else { return false }
        return url.absoluteString.components(separatedBy: "#")[0] == current.absoluteString.components(separatedBy: "#")[0]
    }

    // MARK: Popups

    private static let popupLog = Logger(subsystem: "com.work42.browser", category: "popup")

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        guard let opener = webView as? PolicyWebView else { return nil }
        // "Open in New Tab in <widget>" was chosen for exactly this link: the owning widget opens it as a tab of
        // its own, never a popup window. One-shot; any other popup (a sign-in window) carries on below.
        if let separate = openSeparatelyLink, navigationAction.request.url == separate {
            openSeparatelyLink = nil
            offer(separate, kind: .popup) { _ in }
            return nil
        }
        if let url = navigationAction.request.url,
           let scheme = url.scheme?.lowercased(),
           scheme == "work42" || scheme == "file" || (WebLinkHost.handler?.ownsElsewhere(url, opener.linkSource) ?? false) {
            offer(url, kind: .popup) { _ in }
            return nil
        }
        // A popup shares its opener's content controller; give it its own so the policy handler is added once.
        configuration.userContentController = WKUserContentController()
        // Opener and popup must agree on identity; the popup inherits it, this keeps it explicit.
        if WebAppBrowserConfiguration.isApplied(to: opener.configuration) {
            WebAppBrowserConfiguration.apply(to: configuration)
        }
        let popup = Work42WebView.make(PolicyWebView.self, configuration: configuration, role: .interactive(source: opener.linkSource))
        if opener.popupHandler?(popup) == true { return popup }
        if let url = navigationAction.request.url, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            offer(url, kind: .popup) { _ in }
        } else {
            Self.popupLog.info("popup refused: opener has no tab host and the popup has no http(s) URL")
        }
        return nil
    }
}
