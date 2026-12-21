// WebSectionView.swift - Reusable embedded web section (NSViewRepresentable).
//
// Wraps a WKWebView so a real web app can be embedded as a native
// SwiftUI widget, driven entirely by a `WebSectionSpec` value. The
// component is web-app-agnostic — it never branches on the specific
// site. Jira is the first consumer; new integrations are a new
// WebSectionSpec, not new WebKit code.
//
// Subtask T-005.1 scope (this file): build the WKWebView from a
// WKWebViewConfiguration + WKUserContentController, back it with a
// PERSISTENT WKWebsiteDataStore keyed by `spec.dataStoreKey` (so login
// survives restarts), and LOAD `spec.url`. Nothing else.
//
// Clean seams left for later subtasks:
//   .2 — selector isolation: a `WKUserScript` is added to the
//        `WKUserContentController` (see `userContentController` below;
//        the install point is marked SEAM .2).
//   .3 — DONE: SPA navigation + SSO/login popups. A `Coordinator`
//        (NSObject) acts as `WKNavigationDelegate` (re-runs the isolation
//        script on navigation events for SPA route changes) and
//        `WKUIDelegate` (routes `window.open` SSO popups into this same
//        webview). Auth persistence is provided by the persistent
//        (non-ephemeral) `WKWebsiteDataStore` from .1, keyed by
//        `spec.dataStoreKey`, so login survives app restarts.
//   .4 — JS->Swift signals: register a `WKScriptMessageHandler` on the
//        same `WKUserContentController`.
//   .7 — live-view caching (LiveWidgetBackends-style) so tab switches
//        don't reload. This file deliberately creates a fresh webview
//        per `makeNSView`; caching is wired by the widget owner later.

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import Foundation
import Observation
import OSLog
import SwiftUI
import WebKit

/// Embeds one section of a web app as a native view, configured by a
/// `WebSectionSpec`. See file header for the subtask boundaries.
public struct WebSectionView: PlatformViewRepresentable {

    /// The configuration that drives this section. Changing the `url`
    /// reloads the page; the persistent store is keyed by
    /// `dataStoreKey` so the session is preserved.
    public let spec: WebSectionSpec

    /// OPTIONAL JS->Swift signal callback (subtask T-005.4). When non-nil,
    /// a `WKScriptMessageHandler` is registered on the webview's
    /// `WKUserContentController` under `Self.messageHandlerName` and the
    /// matching signal `WKUserScript` is injected; the closure fires
    /// (on the main actor) for each `WebSectionSignal` the page posts
    /// (section loaded, title changed). When nil, NO handler is registered
    /// and the injected JS post is a guarded no-op — the seam costs nothing
    /// for consumers that don't need it.
    public var onSignal: ((WebSectionSignal) -> Void)?

    /// Ignored. Every link a web view shows goes to the host's Open Link intent (`WebLinkHost`); kept so
    /// source written against earlier SDKs still compiles.
    public var onOpenLink: ((URL) -> Void)?

    /// Name the JS->Swift message handler is registered under, matching
    /// the `window.webkit.messageHandlers.<name>` lookup in the injected
    /// signal script. Stable + web-app-agnostic (not Jira-specific).
    public static let messageHandlerName = "webSection"

    /// Name the JS->Swift message handler for text-selection events
    /// (AC2 — cozy-nimbus). The handler is always registered (zero cost
    /// when `selectionHandler` is nil — the Coordinator discards the
    /// message). Distinct from `messageHandlerName` so the two seams
    /// don't collide on the same `WKUserContentController`.
    public static let selectionHandlerName = "w42Selection"

    /// Name the link policy's JS->Swift message handler is registered under (`Work42WebView` owns it).
    public static let linkHandlerName = "w42Link"

    /// Name the JS->Swift message handler for element-picker events
    /// (lanky-pine.2). The handler is always registered; the Coordinator
    /// discards messages when `pickHandler` and `onPickerStopped` are both
    /// nil — zero cost for consumers that don't need it.
    public static let elementPickHandlerName = "w42ElementPick"

    /// Name of the JS->Swift message handler for the deterministic
    /// content-ready signal. The injected readiness script posts to it once
    /// `document.readyState === "complete"` AND two `requestAnimationFrame`s
    /// have elapsed (guaranteeing a first paint), so the loading overlay lifts
    /// on real painted content, not merely on `didFinish`. Always registered.
    public static let contentReadyHandlerName = "w42ContentReady"

    public init(
        spec: WebSectionSpec,
        onSignal: ((WebSectionSignal) -> Void)? = nil,
        onOpenLink: ((URL) -> Void)? = nil
    ) {
        self.spec = spec
        self.onSignal = onSignal
        self.onOpenLink = onOpenLink
    }

    #if canImport(AppKit)
    public func makeNSView(context: Context) -> WKWebView { makeWebView(context: context) }
    public func updateNSView(_ webView: WKWebView, context: Context) { updateWebView(webView, context: context) }
    public static func dismantleNSView(_ webView: WKWebView, coordinator: Coordinator) {
        dismantleWebView(webView, coordinator: coordinator)
    }
    #else
    public func makeUIView(context: Context) -> WKWebView { makeWebView(context: context) }
    public func updateUIView(_ webView: WKWebView, context: Context) { updateWebView(webView, context: context) }
    public static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        dismantleWebView(webView, coordinator: coordinator)
    }
    #endif

    private func makeWebView(context: Context) -> WKWebView {
        return Self.buildWebView(spec: spec, onSignal: onSignal, coordinator: context.coordinator)
    }

    /// Build a fully-configured `WKWebView` for a spec, wiring the
    /// isolation user script, the optional JS->Swift signal seam, the
    /// persistent data store, and the navigation/UI delegates to the
    /// supplied `coordinator`.
    ///
    /// Factored out of `makeNSView` so the LiveWidgetBackends-style cache
    /// (subtask T-005.7 / AC8) can construct the SAME configured webview
    /// once and reuse it across SwiftUI tear-down + remount. The webview
    /// holds its delegates *weakly*, so the caller is responsible for
    /// keeping `coordinator` alive as long as the returned webview lives
    /// (see `WebSectionLiveView`, which bundles the two).
    static func buildWebView(
        spec: WebSectionSpec,
        onSignal: ((WebSectionSignal) -> Void)?,
        coordinator: Coordinator
    ) -> WKWebView {
        let userContentController = WKUserContentController()
        Self.installScripts(into: userContentController, spec: spec, onSignal: onSignal, coordinator: coordinator)

        let configuration = WKWebViewConfiguration()
        configuration.userContentController = userContentController
        // Persistent (non-ephemeral) data store keyed by the spec so
        // login sessions survive app restarts. NOTE (T-005.3): this is the
        // persistent store — `WKWebsiteDataStore(forIdentifier:)`, NOT
        // `.nonPersistent()` — which is what lets an SSO/login completed
        // via the WKUIDelegate popup path below persist across relaunch.
        // macOS does not inherit
        // Safari/Chrome cookies — the user authenticates once inside
        // this webview and WebKit keeps the session under this
        // identifier.
        //
        // EPHEMERAL opt-in (`spec.ephemeral`, default false): a consumer
        // that serves local, app-authored content needing no persisted
        // auth (the agent canvas, spec Decision 5) gets a
        // `WKWebsiteDataStore.nonPersistent()` instead — nothing is written
        // to disk and `dataStoreKey` maps to no on-disk identity. This is
        // the only branch on the flag; the component stays web-app-agnostic.
        configuration.websiteDataStore = spec.ephemeral
            ? WKWebsiteDataStore.nonPersistent()
            : Self.persistentDataStore(forKey: spec.dataStoreKey)

        // Use OverscrollPassthroughWebView so wheel events chain to the
        // enclosing chat scroll view when the page is at its top/bottom
        // boundary (feat/spec-as-html.11).
        // Web apps present Safari's identity (local ephemeral content has no provider to satisfy).
        if !spec.ephemeral { WebAppBrowserConfiguration.apply(to: configuration) }
        let webView = Work42WebView.make(OverscrollPassthroughWebView.self, configuration: configuration, role: .interactive(source: nil))
        webView.overscrollMode = .passthroughAtBoundary
        // Safari-style two-finger back/forward swipe on WebKit's native history. Local ephemeral content (the agent
        // canvas) is not a browsing surface and keeps no gesture.
        webView.allowsBackForwardNavigationGestures = !spec.ephemeral
        // Artifact pages draw their own page background (the canvas theme
        // paints --w42-backdrop on body), so the web view itself paints
        // nothing: a page that makes html/body transparent (the meet42
        // brief and summary) shows the pane behind it. Other web apps keep
        // WebKit's default opaque background.
        if spec.dataStoreKey == WebAppCatalog.artifactDataStoreKey {
            webView.setValue(false, forKey: "drawsBackground")
            webView.underPageBackgroundColor = .clear
        }
        // SEAM .3: navigation + UI delegates. The Coordinator re-runs the
        // isolation script on SPA navigation (Jira switches issues without
        // a full reload, so the `.atDocumentEnd` user script above doesn't
        // fire) and routes SSO/login popups (`window.open`) back into this
        // same webview so Atlassian auth flows complete inside the widget.
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        // SEAM .4: a JS->Swift message handler is wired here / on the
        // userContentController by the next subtask. Left untouched.

        let initialRequest = URLRequest(url: spec.url)
        coordinator.navState.beginIntent(initialRequest, now: Date())
        webView.load(initialRequest)

        // Wire the overscroll handler proxy AFTER the webview is created so
        // the proxy can hold a weak reference to it (avoids a retain cycle
        // through the UCC → config → webview chain).
        coordinator.overscrollProxy = OverscrollInstaller.wireProxy(
            webView: webView,
            controller: userContentController
        )

        return webView
    }

    /// Installs every user script and message handler a Work42 web section needs onto `userContentController`,
    /// wiring the handlers to `coordinator`. Shared by `buildWebView` (a view it creates) and `makeLiveView(adopting:)`
    /// (a popup WebKit created), so both get identical scripts before their first load.
    static func installScripts(
        into userContentController: WKUserContentController,
        spec: WebSectionSpec,
        onSignal: ((WebSectionSignal) -> Void)?,
        coordinator: Coordinator
    ) {
        // A WKUserContentController is the hook for everything the
        // later subtasks layer on: injected user scripts (.2 selector
        // isolation) and JS->Swift message handlers (.4 signals). We
        // create it now so the configuration is final and the seams
        // have a home, even though .1 adds nothing to it.
        // SEAM .2: selector-isolation WKUserScript. The script source is
        // generated by the pure `WebSectionScript.isolation(selector:)`
        // (testable without WebKit), then injected at `.atDocumentEnd`
        // so the DOM exists when it runs. Injecting via WKUserScript
        // (rather than inline <script>/eval) bypasses the target site's
        // Content-Security-Policy. Main frame only is fine for Jira; the
        // SPA-navigation re-injection lives in SEAM .3.
        let isolationScript = WKUserScript(
            source: WebSectionScript.isolation(selector: spec.selector),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(isolationScript)
        // Always-on Flutter accessibility. Flutter web only renders its
        // semantics tree while accessibility is enabled, and it resets on load /
        // hot-restart. This script auto-clicks the `flt-semantics-placeholder`
        // whenever it appears, so the semantic nodes are ALWAYS present for the
        // preview scan + highlight picker to read from ONE shared source of
        // truth. Feature-detected — a no-op (self-stopping) on non-Flutter pages,
        // so it is safe on every web tile.
        let flutterSemanticsScript = WKUserScript(
            source: WebSectionScript.flutterSemanticsEnabler,
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(flutterSemanticsScript)
        // SEAM .4 (DONE): JS->Swift signals. Only wired when a consumer
        // supplied `onSignal` — otherwise the seam is inert and the page
        // posts to a handler that was never registered (the injected
        // script guards that case). Two pieces:
        //   1. Inject the signal WKUserScript so the page posts `loaded`/
        //      `title` payloads to `messageHandlers.<messageHandlerName>`.
        //   2. Register a WKScriptMessageHandler under the same name.
        // RETAIN-CYCLE NOTE: `WKUserContentController` retains its message
        // handlers *strongly*, and the controller is owned by the webview,
        // which SwiftUI keeps alongside the Coordinator. Registering the
        // Coordinator directly would create
        // userContentController -> Coordinator and (since the Coordinator
        // would need the webview to fire callbacks) risk a cycle that
        // outlives the view. So we register a tiny `MessageHandlerProxy`
        // that holds a WEAK reference to the Coordinator (same shape as
        // how the Coordinator itself is a non-owning delegate), and we
        // explicitly tear the handler down in `dismantleNSView`.
        if onSignal != nil {
            let signalScript = WKUserScript(
                source: WebSectionScript.signal(
                    selector: spec.selector,
                    handlerName: Self.messageHandlerName
                ),
                injectionTime: .atDocumentEnd,
                forMainFrameOnly: true
            )
            userContentController.addUserScript(signalScript)
            let proxy = MessageHandlerProxy(coordinator: coordinator)
            coordinator.messageProxy = proxy
            userContentController.add(proxy, name: Self.messageHandlerName)
        }

        // SEAM — Text-selection tracking (AC2 cozy-nimbus). Always
        // inject the selection script and register the handler so the
        // webview can report selected text back to Swift without a
        // teardown/rebuild cycle. The Coordinator discards the message
        // when `selectionHandler` is nil — zero cost for consumers that
        // don't need it. A dedicated `SelectionHandlerProxy` mirrors the
        // MessageHandlerProxy pattern to avoid the retain-cycle risk.
        let selectionScript = WKUserScript(
            source: WebSectionScript.selectionTracking(handlerName: Self.selectionHandlerName),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        userContentController.addUserScript(selectionScript)
        let selectionProxy = SelectionHandlerProxy(coordinator: coordinator)
        coordinator.selectionProxy = selectionProxy
        userContentController.add(selectionProxy, name: Self.selectionHandlerName)

        // SEAM — Element picker (lanky-pine.2). Always inject:
        //   1. The picker-core.js asset at .atDocumentStart so
        //      window.__pickerCore is available before the picker shim runs.
        //   2. The elementPicker IIFE at .atDocumentEnd which wires the
        //      webkit.messageHandlers transport and exposes __w42Picker.
        // Both scripts are unconditional — the Coordinator discards messages
        // when both `pickHandler` and `onPickerStopped` are nil. The
        // ElementPickHandlerProxy mirrors SelectionHandlerProxy to avoid
        // retain-cycle risks with WKUserContentController.
        if let pickerCoreURL = Bundle.module.url(forResource: "picker-core", withExtension: "js"),
           let pickerCoreSource = try? String(contentsOf: pickerCoreURL, encoding: .utf8) {
            let pickerCoreScript = WKUserScript(
                source: pickerCoreSource,
                injectionTime: .atDocumentStart,
                forMainFrameOnly: false
            )
            userContentController.addUserScript(pickerCoreScript)
        }
        // Resolve the system accent color to a hex string so the picker
        // overlays match the user's chosen macOS appearance accent.
        // On macOS 26, NSColor.controlAccentColor.usingColorSpace(.sRGB)
        // returns nil for dynamic system colors, so we fall back to reading
        // the AppleAccentColor UserDefaults key directly.
        let pickerAccentHex = Self.systemAccentColorHex()
        let pickerScript = WKUserScript(
            source: WebSectionScript.elementPicker(handlerName: Self.elementPickHandlerName, accentHex: pickerAccentHex),
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: false
        )
        userContentController.addUserScript(pickerScript)
        let pickProxy = ElementPickHandlerProxy(coordinator: coordinator)
        coordinator.pickProxy = pickProxy
        userContentController.add(pickProxy, name: Self.elementPickHandlerName)

        // SEAM — Diagram expand. Register the `w42Diagram` handler at BUILD time
        // (before load) so `window.webkit.messageHandlers.w42Diagram` exists
        // when the injected diagram bridge runs — a handler added after the page
        // loads is not exposed to that page. Always-on; the expand sink
        // (`coordinator.diagramExpandHandler`) is wired later by
        // `DiagramOverlayLayer`, and Expand presses are dropped until it is.
        let diagramProxy = DiagramMessageProxy()
        diagramProxy.onExpand = { [weak coordinator] svg in
            coordinator?.diagramExpandHandler?(svg)
        }
        coordinator.diagramProxy = diagramProxy
        userContentController.add(diagramProxy, name: DiagramMessageProxy.name)

        // SEAM — Flutter mockup. Same build-time registration so
        // `window.webkit.messageHandlers.w42FlutterMockup` exists for the injected
        // component runtime; the sink (`coordinator.flutterMockupHandler`) is wired
        // later by the app-side FlutterMockupController.
        let flutterMockupProxy = FlutterMockupProxy()
        flutterMockupProxy.onMessage = { [weak coordinator] body in
            coordinator?.flutterMockupHandler?(body)
        }
        coordinator.flutterMockupProxy = flutterMockupProxy
        userContentController.add(flutterMockupProxy, name: FlutterMockupProxy.name)

        // SEAM — Overscroll passthrough (feat/spec-as-html.11). Inject the
        // scroll-state script BEFORE finalising the configuration so it fires
        // on every navigation. The handler proxy is registered AFTER the
        // OverscrollPassthroughWebView is created (the proxy holds it weakly).
        let overscrollScript = WKUserScript(
            source: OverscrollInstaller.scrollStateScript,
            injectionTime: .atDocumentEnd,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(overscrollScript)

        // SEAM — Deterministic content-ready signal. Inject at document start so
        // it can hook `load`/`readystatechange`, then post `w42ContentReady`
        // once the document is complete AND two rAFs have elapsed (first paint
        // guaranteed). This is what makes the loading overlay lift on real
        // painted content rather than on `didFinish` alone. Re-runs on every
        // full navigation (document-start scripts fire per full load); SPA
        // pushState navigations keep the already-painted state.
        let contentReadyScript = WKUserScript(
            source: Self.contentReadyScript(handlerName: Self.contentReadyHandlerName),
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        )
        userContentController.addUserScript(contentReadyScript)
        let contentReadyProxy = ContentReadyProxy(coordinator: coordinator)
        coordinator.contentReadyProxy = contentReadyProxy
        userContentController.add(contentReadyProxy, name: Self.contentReadyHandlerName)
    }

    /// SwiftUI builds one `Coordinator` per representable instance; it is
    /// the `WKNavigationDelegate`/`WKUIDelegate` for the webview. It owns
    /// no view state — it only needs the `selector` so it can re-inject
    /// the isolation script on SPA navigation.
    public func makeCoordinator() -> Coordinator {
        Coordinator(selector: spec.selector, onSignal: onSignal)
    }

    /// Navigation + UI delegate for the embedded webview.
    ///
    /// SPA navigation case: the `.atDocumentEnd` `WKUserScript` only runs
    /// on a full document load. Jira (a React SPA) swaps issues without a
    /// page reload, which fires `didFinish` and same-document navigation
    /// callbacks but not a fresh document load — so the isolation would be
    /// lost. The Coordinator re-evaluates the SAME isolation source on
    /// those events to keep the section cropped. (The injected script's
    /// own `MutationObserver` handles in-place re-renders; this handles
    /// route changes that may tear down and rebuild the observer's tree.)
    ///
    /// Popup case: Atlassian SSO/login often opens via `window.open`,
    /// which WebKit surfaces through `createWebViewWith`. Returning a new
    /// webview here would strand the popup outside the widget, so instead we
    /// load the popup's request in the existing webview and return nil.
    @MainActor
    public final class Coordinator: NSObject, WKNavigationDelegate, WKUIDelegate {
        private let isolationSource: String

        /// OPTIONAL JS->Swift signal sink (subtask T-005.4). Nil when the
        /// consumer didn't ask for signals, in which case no message
        /// handler is registered at all.
        private let onSignal: ((WebSectionSignal) -> Void)?

        /// OPTIONAL status-update callback (lanky-pine.3). Set by
        /// `WebSectionLiveView` so the Coordinator can write navigation
        /// lifecycle changes directly into the observable model without
        /// creating a retain cycle (the closure captures `live` weakly via
        /// a `[weak live]` capture list).
        var onStatusChange: ((WebSectionStatus) -> Void)?

        /// OPTIONAL content-ready callback. Fired by the injected readiness
        /// script (via `ContentReadyProxy`) once the page is complete AND has
        /// painted. `WebSectionLiveView` sets `hasPaintedContent = true` here so
        /// the loading overlay lifts on real content, not merely on `didFinish`.
        var onContentReady: (() -> Void)?

        /// OPTIONAL current-URL callback. Fires on `didFinish` with the page the
        /// webview actually landed on, so consumers can persist the real page
        /// after IN-PAGE navigation (link clicks), not just the last typed URL.
        var onURLChange: ((URL) -> Void)?

        /// Which navigation owns the view and what recovery may do (WOR-111). Every mutation notifies the live
        /// view so it can sync the stall flag and re-arm the watchdog.
        var navState = WebSectionNavigationState() {
            didSet { onNavigationStateChange?() }
        }

        /// Fired after every `navState` mutation. Set by `WebSectionLiveView`.
        var onNavigationStateChange: (() -> Void)?

        /// Fired when the web content process terminates. Set by `WebSectionLiveView`.
        var onProcessTerminated: (() -> Void)?

        /// OPTIONAL text-selection callback (AC2 / AC7 — cozy-nimbus).
        /// Receives the selected text, the view-space `CGRect` bounding the
        /// selection, and an optional file path extracted from the surrounding
        /// GitHub diff DOM `data-path` (e.g. `Sources/Foo/Bar.swift`), nil when
        /// the selection is outside a diff file section. An empty string +
        /// `.zero` means the selection was cleared.
        ///
        /// AC7: the diff line / side are NO LONGER read from the DOM — the
        /// consumer (the PR widget) recovers the precise `(line, side)`
        /// anchor by matching the text against the PR's unified diff
        /// (`UnifiedDiffLocator`). Settable after construction so
        /// `WebSectionLiveView` can wire it without rebuilding the `WKWebView`.
        var selectionHandler: ((String, CGRect, [String: String]) -> Void)?

        /// The weak-proxy content-ready message handler. Held strongly here so
        /// it outlives a single representable; torn down in `dismantleNSView`.
        var contentReadyProxy: ContentReadyProxy?

        /// The weak-proxy message handler registered on the
        /// `WKUserContentController`. Held here (strongly) so it lives as
        /// long as the Coordinator; the proxy itself only weakly references
        /// us, so there is no cycle. Torn down in `dismantleNSView`.
        var messageProxy: MessageHandlerProxy?

        /// The weak-proxy message handler for text-selection events.
        /// Same retain-cycle-avoidance pattern as `messageProxy`.
        /// Torn down in `dismantleNSView`.
        var selectionProxy: SelectionHandlerProxy?

        /// OPTIONAL element-pick callback (lanky-pine.2 / AC3).
        /// Receives the CSS selector, the view-space bounding rect, the
        /// element's normalized text, and the page URL when JS posts a
        /// `capture` payload. The picker remains armed for subsequent picks;
        /// the consumer (BrowserHighlightLayer) takes the snapshot and appends
        /// a `.browserHighlight` PendingComment. Settable after construction
        /// so `WebSectionLiveView` can wire it without rebuilding the WKWebView.
        ///
        /// Parameters: (selector, viewRect, text, pageUrl)
        var pickHandler: ((String, CGRect, String, String) -> Void)?

        /// OPTIONAL callback fired when the picker is stopped (AC6). The JS
        /// posts `{ type: "stop" }` when the user presses Esc or when Swift
        /// calls `window.__w42Picker.stop()`. The consumer (BrowserWidgetModel
        /// / BrowserHighlightLayer) flips `isPicking` back to false and clears
        /// any overlay state. Settable after construction like `pickHandler`.
        var onPickerStopped: (() -> Void)?

        /// OPTIONAL callback fired when the user deselects a previously-picked
        /// element by clicking it again (toggle-deselect). The JS posts
        /// `{ type: "deselect", selector }` and this closure receives the
        /// selector so the consumer (BrowserHighlightLayer) can remove the
        /// corresponding `.browserHighlight` PendingComment from the store.
        /// Settable after construction like `pickHandler`.
        var deselectHandler: ((String) -> Void)?

        /// The weak-proxy message handler for element-picker events.
        /// Same retain-cycle-avoidance pattern as `messageProxy`.
        /// Torn down in `dismantleNSView`.
        var pickProxy: ElementPickHandlerProxy?

        /// The weak-proxy scroll-state handler for overscroll passthrough
        /// (feat/spec-as-html.11). Non-nil when the webview was built via
        /// `buildWebView` (which always wires the `.passthroughAtBoundary`
        /// handler). Torn down in `dismantleNSView`.
        var overscrollProxy: OverscrollHandlerProxy?

        /// OPTIONAL diagram-expand sink. The `w42Diagram` message handler is
        /// ALWAYS registered at build time (so `window.webkit.messageHandlers.
        /// w42Diagram` exists when the page loads — a dynamically-added handler
        /// is not exposed to an already-loaded page); this callback is wired
        /// later by `DiagramOverlayLayer` when it mounts. Fires with the
        /// diagram's SVG when its Expand button is pressed. Nil = dropped.
        var diagramExpandHandler: ((String) -> Void)?

        /// The weak-proxy message handler for the diagram-expand signal. Same
        /// retain-cycle-avoidance pattern as the others. Torn down in
        /// `dismantleNSView`.
        var diagramProxy: DiagramMessageProxy?

        /// OPTIONAL Flutter-mockup sink. The `w42FlutterMockup` handler is always
        /// registered at build time; this callback is wired by the app-side
        /// `FlutterMockupController` when the artifact host mounts. Fires with the
        /// raw message body (`{type,id,app,device}`). Nil = dropped.
        var flutterMockupHandler: (([String: Any]) -> Void)?

        /// The weak-proxy handler for the Flutter-mockup signal. Same teardown as
        /// the others (`dismantleNSView`).
        var flutterMockupProxy: FlutterMockupProxy?

        init(selector: String, onSignal: ((WebSectionSignal) -> Void)? = nil) {
            // Precompute the (pure, deterministic) isolation source once;
            // it never changes for a given selector.
            self.isolationSource = WebSectionScript.isolation(selector: selector)
            self.onSignal = onSignal
            super.init()
        }

        /// Decode a JS payload from the injected signal script into a
        /// `WebSectionSignal` and forward it to `onSignal`. Called by the
        /// `MessageHandlerProxy`. Tolerant of unexpected shapes: an
        /// unrecognized `type` is dropped rather than crashing.
        func handleMessageBody(_ body: Any) {
            guard let onSignal,
                  let dict = body as? [String: Any],
                  let typeString = dict["type"] as? String,
                  let kind = WebSectionSignal.Kind(rawValue: typeString)
            else { return }
            let title = dict["title"] as? String
            onSignal(WebSectionSignal(kind: kind, title: title))
        }

        /// Decode a JS payload from the injected selection-tracking script
        /// and call `selectionHandler`. Called by `SelectionHandlerProxy`.
        ///
        /// Coordinate transform: the JS reports coordinates in CSS-pixel
        /// PAGE space (viewport-relative `getBoundingClientRect()` +
        /// `window.scrollX/Y`). We convert them to VIEW space by
        /// subtracting the scroll offset and scaling by `devicePixelRatio`
        /// — `WebSectionView.selectionViewRect` is the pure, testable form
        /// of that math.
        func handleSelectionMessageBody(_ body: Any) {
            guard let handler = selectionHandler,
                  let dict = body as? [String: Any],
                  let type = dict["type"] as? String
            else { return }

            if type == "clear" {
                handler("", .zero, [:])
                return
            }
            guard type == "textSelection",
                  let text = dict["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let x = dict["x"] as? Double,
                  let y = dict["y"] as? Double,
                  let w = dict["width"] as? Double,
                  let h = dict["height"] as? Double,
                  let scrollX = dict["scrollX"] as? Double,
                  let scrollY = dict["scrollY"] as? Double,
                  let dpr = dict["devicePixelRatio"] as? Double
            else { return }

            // `domContext` is a generic map of nearby ancestor `data-*`
            // attributes (data- prefix stripped). Empty for plain text with no
            // annotated ancestors. A widget's WebSelectionResolver interprets
            // whichever keys it needs (GitHub reads `path`); the SDK keeps this
            // site-neutral. JS objects bridge as `[String: Any]`, so map the
            // string values across explicitly.
            var domContext: [String: String] = [:]
            if let rawContext = dict["domContext"] as? [String: Any] {
                for (key, value) in rawContext {
                    if let string = value as? String { domContext[key] = string }
                }
            }

            let viewRect = WebSectionView.selectionViewRect(
                pageX: x, pageY: y,
                width: w, height: h,
                scrollX: scrollX, scrollY: scrollY,
                devicePixelRatio: dpr
            )
            handler(text, viewRect, domContext)
        }

        /// Decode a JS payload from the injected element-picker script and
        /// dispatch to `pickHandler` or `onPickerStopped`. Called by
        /// `ElementPickHandlerProxy`.
        ///
        /// Coordinate transform: the JS reports `x`/`y` in CSS-pixel PAGE
        /// space (`getBoundingClientRect().left + scrollX`, `.top + scrollY`),
        /// same convention as the selection tracker. We reuse the same
        /// `selectionViewRect` transform (subtract scroll, no DPR scaling) to
        /// convert to WKWebView view space.
        func handlePickMessageBody(_ body: Any) {
            guard let dict = body as? [String: Any],
                  let type = dict["type"] as? String
            else { return }

            if type == "stop" {
                onPickerStopped?()
                return
            }
            if type == "deselect" {
                if let selector = dict["selector"] as? String {
                    DispatchQueue.main.async { [weak self] in
                        self?.deselectHandler?(selector)
                    }
                }
                return
            }
            guard type == "capture",
                  let handler = pickHandler,
                  let selector = dict["selector"] as? String,
                  let text = dict["text"] as? String,
                  let url = dict["url"] as? String,
                  let x = dict["x"] as? Double,
                  let y = dict["y"] as? Double,
                  let w = dict["width"] as? Double,
                  let h = dict["height"] as? Double,
                  let scrollX = dict["scrollX"] as? Double,
                  let scrollY = dict["scrollY"] as? Double,
                  let dpr = dict["devicePixelRatio"] as? Double
            else { return }

            let viewRect = WebSectionView.selectionViewRect(
                pageX: x, pageY: y,
                width: w, height: h,
                scrollX: scrollX, scrollY: scrollY,
                devicePixelRatio: dpr
            )
            handler(selector, viewRect, text, url)
        }

        /// The navigation token for a callback; WebKit always supplies one, the placeholder keeps a nil from trapping.
        private func token(_ navigation: WKNavigation?) -> AnyObject { navigation ?? Self.missingToken }
        private static let missingToken = NSObject()

        /// Records a top-level request the page (not the host) made, so Retry knows what the user was after.
        /// Everything is allowed through; the link policy in front of this delegate has already decided ownership.
        public func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            preferences: WKWebpagePreferences,
            decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy, WKWebpagePreferences) -> Void
        ) {
            #if !canImport(AppKit)
            // A page that tries to open an app (Linear's `linear://` hand-off, then its `?noRedirect=1` retry) cannot be followed
            // here: iOS has no app to hand it to, and letting WebKit try fails the whole tab as "unsupported URL", again and again.
            // The navigation is cancelled (a policy cancel is not a failure) and the page stays as it is. macOS hands these to the system.
            if let url = navigationAction.request.url, Self.isAppLaunchScheme(url) {
                decisionHandler(.cancel, preferences)
                return
            }
            #endif
            if navigationAction.targetFrame?.isMainFrame == true,
               Self.recordsAsIntent(navigationAction.navigationType),
               let url = navigationAction.request.url,
               !Self.isSameDocumentAnchor(url, currentURL: webView.url) {
                navState.recordPageRequest(navigationAction.request, now: Date())
            }
            decisionHandler(.allow, preferences)
        }

        /// The schemes a web view loads itself. Anything else (`linear://`, `slack://`, `zoommtg://`) names an app.
        static let webSchemes: Set<String> = ["http", "https", "about", "blob", "data", "file", "javascript", "work42", "w42-artifact"]

        /// Whether `url` asks to open an app rather than load a page.
        static func isAppLaunchScheme(_ url: URL) -> Bool {
            guard let scheme = url.scheme?.lowercased(), !scheme.isEmpty else { return false }
            return !webSchemes.contains(scheme)
        }

        /// Reloads and history moves are not new intents; everything else is a request someone asked for.
        static func recordsAsIntent(_ type: WKNavigationType) -> Bool {
            switch type {
            case .reload, .backForward: return false
            default: return true
            }
        }

        /// Set status to `.loading` when a provisional navigation begins.
        /// Covers both initial page loads and navigations triggered by the
        /// user typing a new URL in the chrome address bar.
        public func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
            navState.didStart(token: token(navigation), now: Date())
            onStatusChange?(.loading)
        }

        public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
            navState.didCommit(token: token(navigation), url: webView.url)
        }

        /// Re-apply isolation after each finished navigation (covers SPA
        /// route changes that fire `didFinish` without a full reload), and
        /// set status to `.loaded`. A finish from a superseded navigation changes nothing.
        public func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            guard navState.didFinish(token: token(navigation), url: webView.url) else { return }
            onStatusChange?(.loaded)
            // Report the actually-loaded page so consumers can persist it (a
            // link-click navigation moves the URL without any typed input).
            if let current = webView.url {
                onURLChange?(current)
            }
            reapplyIsolation(in: webView)
        }

        /// The web content process died (memory pressure, crash). The live view owns the bounded recovery.
        public func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            onProcessTerminated?()
        }

        static func isSameDocumentAnchor(_ candidate: URL, currentURL: URL?) -> Bool {
            guard candidate.fragment?.isEmpty == false, let currentURL else { return false }
            var lhs = URLComponents(url: candidate, resolvingAgainstBaseURL: false)
            var rhs = URLComponents(url: currentURL, resolvingAgainstBaseURL: false)
            lhs?.fragment = nil
            rhs?.fragment = nil
            return lhs?.url == rhs?.url
        }

        /// A committed navigation failed (the server closed the connection mid-stream). `didFail` fires after a
        /// response was already received.
        public func webView(
            _ webView: WKWebView,
            didFail navigation: WKNavigation!,
            withError error: Error
        ) {
            handleFailure(token(navigation), error)
        }

        /// A provisional navigation failed before a response (DNS failure, network unreachable, SSL error, ...).
        public func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            handleFailure(token(navigation), error)
        }

        /// Stale failures are dropped; an expected cancellation (Stop, replacement) is not an error.
        private func handleFailure(_ token: AnyObject, _ error: Error) {
            switch navState.didFail(token: token, error: error) {
            case .ignored: return
            case .cancelled: onStatusChange?(.loaded)
            case .failed(let description): onStatusChange?(.failed(description: description))
            }
        }

        /// Re-apply isolation on same-document navigation (history
        /// pushState/replaceState — how Jira moves between issues).
        public func webView(
            _ webView: WKWebView,
            didReceiveServerRedirectForProvisionalNavigation navigation: WKNavigation!
        ) {
            reapplyIsolation(in: webView)
        }

        #if canImport(AppKit)
        // MARK: - JS dialog delegates (native-web-dialog-parity, subtask .1)

        /// Shared presentation helper: present `alert` as a window-modal sheet
        /// when the webview has a host window, or fall back to app-modal
        /// `runModal()` when `webView.window` is nil (offscreen tile, teardown
        /// race). Calls `completion` **exactly once** with the user's
        /// `ModalResponse` in either path, satisfying AC7 and AC9.
        ///
        /// Reused by the alert, confirm, and prompt delegate methods below, and
        /// by the auth-challenge sheet in subtask .3. Keeping the
        /// sheet-or-modal branching in one place means every caller inherits the
        /// exactly-once guarantee automatically.
        private func presentWebDialog(
            _ alert: NSAlert,
            over webView: WKWebView,
            completion: @escaping (NSApplication.ModalResponse) -> Void
        ) {
            if let window = webView.window {
                alert.beginSheetModal(for: window) { response in
                    completion(response)
                }
            } else {
                // AC9: no-window fallback — still return a real result so the
                // page is never left waiting for a completion handler that never
                // arrives (which would cause a WebKit exception / hung JS).
                let response = alert.runModal()
                completion(response)
            }
        }

        /// AC1: JS `alert(message)` — present a native sheet with a single OK
        /// button and unblock the page by calling the completion handler on
        /// dismissal.
        ///
        /// `messageText` = the originating page host (the "<host> says"
        /// convention real browsers use); `informativeText` = the message from
        /// JS. Completion is called once via `presentWebDialog`, satisfying AC7.
        public func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable () -> Void
        ) {
            let host = frame.request.url?.host ?? webView.url?.host ?? "This page"
            let alert = NSAlert()
            alert.messageText = host
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            presentWebDialog(alert, over: webView) { _ in
                completionHandler()
            }
        }

        /// AC2: JS `confirm(message)` — present OK / Cancel and return the
        /// user's boolean choice to the page via the completion handler.
        ///
        /// Returns `true` when the user taps OK (`.alertFirstButtonReturn`) and
        /// `false` on Cancel or sheet dismissal. Completion is called exactly
        /// once (AC7).
        public func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
        ) {
            let host = frame.request.url?.host ?? webView.url?.host ?? "This page"
            let alert = NSAlert()
            alert.messageText = host
            alert.informativeText = message
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")
            presentWebDialog(alert, over: webView) { response in
                completionHandler(response == .alertFirstButtonReturn)
            }
        }

        /// AC3: JS `prompt(message, defaultText)` — present an editable text
        /// field pre-filled and selected with `defaultText`; return the entered
        /// string on OK (empty string `""` when the user clears it, not `nil` —
        /// matching browser `prompt` semantics) and `nil` on Cancel.
        ///
        /// The `NSTextField` accessory pattern mirrors `makeAccessoryView` in
        /// `PlayPanelView.swift` (the repo's existing prior art for alert
        /// accessories). Completion is called exactly once (AC7).
        public func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (String?) -> Void
        ) {
            let host = frame.request.url?.host ?? webView.url?.host ?? "This page"
            let alert = NSAlert()
            alert.messageText = host
            alert.informativeText = prompt
            alert.addButton(withTitle: "OK")
            alert.addButton(withTitle: "Cancel")

            // Editable accessory field — pre-filled with `defaultText` and
            // fully selected so the user can type over without clearing first.
            // 240 pt width matches NSAlert's minimum content column width.
            let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
            field.stringValue = defaultText ?? ""
            field.selectText(nil)   // select all on sheet open
            alert.accessoryView = field

            presentWebDialog(alert, over: webView) { response in
                if response == .alertFirstButtonReturn {
                    // Return the field's current string value; empty string (not
                    // nil) when the user cleared it — matches browser prompt("…").
                    completionHandler(field.stringValue)
                } else {
                    completionHandler(nil)
                }
            }
        }

        /// AC4: `<input type="file">` — present a native `NSOpenPanel` so the
        /// user can pick files (or directories when
        /// `parameters.allowsDirectories` is set) without leaving the app.
        ///
        /// `WKOpenPanelParameters`' public API on macOS exposes only two
        /// properties: `allowsMultipleSelection` and `allowsDirectories`.
        /// There is no accept-type filter; do not attempt content-type
        /// filtering. Completion is called exactly once on every path
        /// (AC4, AC7, AC9).
        ///
        /// Presentation: window-modal sheet via
        /// `panel.beginSheetModal(for:)` when the webview has a host
        /// window; app-modal `panel.runModal()` as the no-window fallback
        /// (offscreen widget, teardown race) so the page is never left
        /// waiting for a completion handler that never arrives.
        public func webView(
            _ webView: WKWebView,
            runOpenPanelWith parameters: WKOpenPanelParameters,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable ([URL]?) -> Void
        ) {
            let panel = NSOpenPanel()
            panel.canChooseFiles = true
            panel.canChooseDirectories = parameters.allowsDirectories
            panel.allowsMultipleSelection = parameters.allowsMultipleSelection

            if let window = webView.window {
                panel.beginSheetModal(for: window) { response in
                    completionHandler(response == .OK ? panel.urls : nil)
                }
            } else {
                // AC9: no-window fallback — still return a real result so
                // the page is never left waiting for a completion handler
                // that never arrives (which would cause a WebKit exception
                // / hung JS).
                let response = panel.runModal()
                completionHandler(response == .OK ? panel.urls : nil)
            }
        }

        /// AC5/AC6: HTTP Basic/Digest authentication challenge — present a
        /// native username + masked-password sheet so the user can
        /// authenticate inline without leaving the widget.
        ///
        /// The switch on `authenticationMethod` is exhaustive-via-default:
        ///
        /// • **Basic / Digest** — show "Sign in to <host>" with a stacked
        ///   `NSTextField` (username) + `NSSecureTextField` (password)
        ///   accessory view. "Sign In" responds with a session-scoped
        ///   `URLCredential` (`.forSession` — nothing written to keychain);
        ///   "Cancel" cancels the challenge. Sheet / runModal follows the
        ///   same window-or-fallback path as all other dialog helpers via
        ///   `presentWebDialog`, satisfying AC7 and AC9.
        ///
        /// • **Every other method** — `NSURLAuthenticationMethodServerTrust`,
        ///   client certificate, NTLM, Negotiate, or any future method — is
        ///   handled with `.performDefaultHandling` (AC6). This is the
        ///   critical TLS-safety branch: implementing this delegate without
        ///   the default case would intercept server-trust validation and
        ///   silently break HTTPS for every page these widgets load.
        ///   `.performDefaultHandling` tells WebKit to behave exactly as it
        ///   would if this method were not implemented at all, preserving
        ///   today's behaviour. Completion is called exactly once on every
        ///   path (AC7).
        public func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let method = challenge.protectionSpace.authenticationMethod

            // AC6: pass every non-Basic/Digest challenge straight through so
            // that server-trust (TLS certificate) validation is entirely
            // unchanged. This must be the default branch — scoping it only
            // to explicitly known "other" methods would leave any unrecognised
            // future method unhandled and risk breaking HTTPS.
            guard method == NSURLAuthenticationMethodHTTPBasic ||
                  method == NSURLAuthenticationMethodHTTPDigest else {
                completionHandler(.performDefaultHandling, nil)
                return
            }

            // AC5: Build the Sign In sheet — "Sign in to <host>" messageText
            // with a stacked username + masked-password accessory view.
            let host = challenge.protectionSpace.host
            let alert = NSAlert()
            alert.messageText = "Sign in to \(host)"
            alert.addButton(withTitle: "Sign In")
            alert.addButton(withTitle: "Cancel")

            // Stack NSTextField (username) above NSSecureTextField (password).
            // AppKit coordinate space has y=0 at the bottom, so the password
            // field sits at the bottom (y=0) and the username field is above
            // it with a 6-pt gap (y=28). Width (240 pt) matches the prompt
            // accessory established in subtask .1.
            let userField = NSTextField(frame: NSRect(x: 0, y: 28, width: 240, height: 22))
            userField.placeholderString = "Username"

            let passField = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 22))
            passField.placeholderString = "Password"

            let container = NSView(frame: NSRect(x: 0, y: 0, width: 240, height: 54))
            container.addSubview(userField)
            container.addSubview(passField)
            alert.accessoryView = container

            // Reuse the shared sheet-or-runModal helper so the exactly-once
            // completion guarantee (AC7) and the no-window fallback (AC9) are
            // inherited automatically. Translate the single `ModalResponse`
            // into the two-value (disposition, credential?) tuple the auth
            // completion handler expects.
            presentWebDialog(alert, over: webView) { response in
                if response == .alertFirstButtonReturn {
                    // "Sign In": build a session-scoped credential. `.forSession`
                    // means WebKit holds it for the lifetime of the process but
                    // writes nothing to the keychain.
                    completionHandler(
                        .useCredential,
                        URLCredential(
                            user: userField.stringValue,
                            password: passField.stringValue,
                            persistence: .forSession
                        )
                    )
                } else {
                    // "Cancel" or sheet dismissal: abort the challenged request.
                    completionHandler(.cancelAuthenticationChallenge, nil)
                }
            }
        }

        #else
        // MARK: - JS dialog delegates (iPadOS)

        /// The view controller to present a dialog from: the topmost one in the web view's window.
        private func presenter(for webView: WKWebView) -> UIViewController? {
            var top = webView.window?.rootViewController
            while let presented = top?.presentedViewController { top = presented }
            return top
        }

        public func webView(
            _ webView: WKWebView,
            runJavaScriptAlertPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable () -> Void
        ) {
            let host = frame.request.url?.host ?? webView.url?.host ?? "This page"
            guard let top = presenter(for: webView) else { completionHandler(); return }
            let alert = UIAlertController(title: host, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler() })
            top.present(alert, animated: true)
        }

        public func webView(
            _ webView: WKWebView,
            runJavaScriptConfirmPanelWithMessage message: String,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (Bool) -> Void
        ) {
            let host = frame.request.url?.host ?? webView.url?.host ?? "This page"
            guard let top = presenter(for: webView) else { completionHandler(false); return }
            let alert = UIAlertController(title: host, message: message, preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(false) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in completionHandler(true) })
            top.present(alert, animated: true)
        }

        public func webView(
            _ webView: WKWebView,
            runJavaScriptTextInputPanelWithPrompt prompt: String,
            defaultText: String?,
            initiatedByFrame frame: WKFrameInfo,
            completionHandler: @escaping @MainActor @Sendable (String?) -> Void
        ) {
            let host = frame.request.url?.host ?? webView.url?.host ?? "This page"
            guard let top = presenter(for: webView) else { completionHandler(nil); return }
            let alert = UIAlertController(title: host, message: prompt, preferredStyle: .alert)
            alert.addTextField { $0.text = defaultText ?? "" }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in completionHandler(nil) })
            alert.addAction(UIAlertAction(title: "OK", style: .default) { _ in
                completionHandler(alert.textFields?.first?.text ?? "")
            })
            top.present(alert, animated: true)
        }

        /// HTTP Basic/Digest sign-in; every other challenge (notably TLS server trust) gets WebKit's default handling.
        public func webView(
            _ webView: WKWebView,
            didReceive challenge: URLAuthenticationChallenge,
            completionHandler: @escaping @MainActor @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
        ) {
            let method = challenge.protectionSpace.authenticationMethod
            guard method == NSURLAuthenticationMethodHTTPBasic || method == NSURLAuthenticationMethodHTTPDigest,
                  let top = presenter(for: webView) else {
                completionHandler(.performDefaultHandling, nil)
                return
            }
            let alert = UIAlertController(
                title: "Sign in to \(challenge.protectionSpace.host)", message: nil, preferredStyle: .alert)
            alert.addTextField { $0.placeholder = "Username"; $0.autocapitalizationType = .none }
            alert.addTextField { $0.placeholder = "Password"; $0.isSecureTextEntry = true }
            alert.addAction(UIAlertAction(title: "Cancel", style: .cancel) { _ in
                completionHandler(.cancelAuthenticationChallenge, nil)
            })
            alert.addAction(UIAlertAction(title: "Sign In", style: .default) { _ in
                let user = alert.textFields?[0].text ?? ""
                let pass = alert.textFields?[1].text ?? ""
                completionHandler(.useCredential, URLCredential(user: user, password: pass, persistence: .forSession))
            })
            top.present(alert, animated: true)
        }
        #endif

        private func reapplyIsolation(in webView: WKWebView) {
            // Best-effort: ignore the result/error. If the target node
            // isn't present yet the script no-ops, and the injected
            // MutationObserver will re-apply once it appears.
            webView.evaluateJavaScript(isolationSource, completionHandler: nil)
        }
    }

    /// Weak forwarding shim for the JS->Swift message handler (subtask
    /// T-005.4). `WKUserContentController.add(_:name:)` retains its handler
    /// STRONGLY; if we registered the Coordinator directly the controller
    /// (owned by the webview) would keep the Coordinator alive for the
    /// webview's whole lifetime and could form a retain cycle. This proxy
    /// is what gets retained instead — it holds the Coordinator `weak`, so
    /// the only strong edge is Coordinator -> proxy (via `messageProxy`),
    /// which breaks cleanly when SwiftUI releases the Coordinator. The
    /// handler is also explicitly removed in `dismantleNSView`.
    @MainActor
    public final class MessageHandlerProxy: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init()
        }

        public func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            coordinator?.handleMessageBody(message.body)
        }
    }

    /// Weak forwarding shim for the deterministic content-ready JS->Swift
    /// message handler. Same retain-cycle-avoidance shape as
    /// `MessageHandlerProxy`: the controller retains the proxy strongly; the
    /// proxy holds only a weak back-reference to the Coordinator.
    @MainActor
    public final class ContentReadyProxy: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init()
        }

        public func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            coordinator?.onContentReady?()
        }
    }

    /// The JS injected at document start that posts `handlerName` once the
    /// document has reached `readyState === "complete"` AND two
    /// `requestAnimationFrame`s have elapsed — i.e. the first paint of the
    /// loaded content has actually happened. Idempotent per document (guards
    /// with a `fired` flag), and defensive against a missing handler.
    static func contentReadyScript(handlerName: String) -> String {
        """
        (function () {
          var fired = false;
          function post() {
            if (fired) return; fired = true;
            requestAnimationFrame(function () {
              requestAnimationFrame(function () {
                try {
                  window.webkit.messageHandlers.\(handlerName).postMessage({});
                } catch (e) {}
              });
            });
          }
          if (document.readyState === "complete") { post(); return; }
          window.addEventListener("load", post);
          document.addEventListener("readystatechange", function () {
            if (document.readyState === "complete") post();
          });
        })();
        """
    }

    /// Weak forwarding shim for the text-selection JS->Swift message
    /// handler (AC2 — cozy-nimbus). Same retain-cycle-avoidance pattern
    /// as `MessageHandlerProxy`: `WKUserContentController` retains its
    /// handlers strongly; we register this shim instead of the Coordinator
    /// and hold only a weak back-reference, so the cycle breaks when
    /// SwiftUI releases the Coordinator.
    @MainActor
    public final class SelectionHandlerProxy: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init()
        }

        public func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            coordinator?.handleSelectionMessageBody(message.body)
        }
    }

    /// Weak forwarding shim for the element-picker JS->Swift message handler
    /// (lanky-pine.2). Same retain-cycle-avoidance pattern as
    /// `SelectionHandlerProxy`: `WKUserContentController` retains its
    /// handlers strongly; we register this shim instead of the Coordinator
    /// and hold only a weak back-reference, so the cycle breaks when SwiftUI
    /// releases the Coordinator.
    @MainActor
    public final class ElementPickHandlerProxy: NSObject, WKScriptMessageHandler {
        weak var coordinator: Coordinator?

        init(coordinator: Coordinator) {
            self.coordinator = coordinator
            super.init()
        }

        public func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            coordinator?.handlePickMessageBody(message.body)
        }
    }

    /// Pure, unit-testable coordinate transform: converts a text selection
    /// rect from CSS-pixel PAGE space (as reported by the injected JS) to
    /// WKWebView VIEW space.
    ///
    /// The JS reports coordinates as:
    ///   `x = rect.left + window.scrollX`
    ///   `y = rect.top  + window.scrollY`
    /// i.e. page-space (NOT viewport-relative). Subtracting `scrollX`/`Y`
    /// converts back to viewport-relative CSS pixels. `devicePixelRatio`
    /// is not applied here because WKWebView already reports layout in CSS
    /// pixels (device-independent units), so no DPR scaling is needed for
    /// the overlay coordinate; the JS passes it for completeness but we
    /// deliberately ignore it in the view-space conversion.
    ///
    /// - Parameters:
    ///   - pageX: Selection rect left edge in page-space CSS pixels.
    ///   - pageY: Selection rect top edge in page-space CSS pixels.
    ///   - width: Selection rect width in CSS pixels.
    ///   - height: Selection rect height in CSS pixels.
    ///   - scrollX: `window.scrollX` at the time of the event.
    ///   - scrollY: `window.scrollY` at the time of the event.
    ///   - devicePixelRatio: `window.devicePixelRatio` (unused; carried
    ///     for API completeness so callers can test the transform fully).
    /// - Returns: The selection rect in WKWebView view-local coordinates
    ///   (CSS pixels, origin at top-left of the visible viewport).
    public static func selectionViewRect(
        pageX: Double,
        pageY: Double,
        width: Double,
        height: Double,
        scrollX: Double,
        scrollY: Double,
        devicePixelRatio: Double
    ) -> CGRect {
        let viewX = pageX - scrollX
        let viewY = pageY - scrollY
        return CGRect(x: viewX, y: viewY, width: width, height: height)
    }

    /// Tear down the JS->Swift message handler when SwiftUI discards the
    /// webview, so the `WKUserContentController` stops strongly retaining
    /// the proxy. Without this the proxy (and through it nothing, since it
    /// only weakly holds the Coordinator) would linger with the controller;
    /// removing it keeps teardown clean and symmetric with `makeNSView`.
    static func dismantleWebView(_ webView: WKWebView, coordinator: Coordinator) {
        let controller = webView.configuration.userContentController
        controller.removeScriptMessageHandler(forName: Self.messageHandlerName)
        coordinator.messageProxy = nil
        // Tear down the content-ready handler symmetrically.
        controller.removeScriptMessageHandler(forName: Self.contentReadyHandlerName)
        coordinator.contentReadyProxy = nil
        // Also tear down the selection message handler symmetrically.
        controller.removeScriptMessageHandler(forName: Self.selectionHandlerName)
        coordinator.selectionProxy = nil
        // Tear down the element-picker message handler symmetrically.
        controller.removeScriptMessageHandler(forName: Self.elementPickHandlerName)
        coordinator.pickProxy = nil
        // Tear down the overscroll scroll-state handler (feat/spec-as-html.11).
        OverscrollInstaller.teardown(from: controller, proxy: coordinator.overscrollProxy)
        coordinator.overscrollProxy = nil
        // Tear down the diagram-expand handler symmetrically.
        controller.removeScriptMessageHandler(forName: DiagramMessageProxy.name)
        coordinator.diagramProxy = nil
        coordinator.diagramExpandHandler = nil
    }

    private func updateWebView(_ webView: WKWebView, context: Context) {
        // Reload only if the spec now points at a different URL, so
        // routine SwiftUI updates don't kick off a reload (which would
        // also drop any in-progress login or SPA state).
        if webView.url != spec.url {
            webView.load(URLRequest(url: spec.url))
        }
    }

    /// Build (or reattach to) the persistent `WKWebsiteDataStore` for a
    /// given key. On macOS 14+ each identifier maps to its own
    /// on-disk store, so distinct integrations stay isolated while a
    /// shared key reuses one logged-in session. The identifier is a
    /// stable UUID derived from the key.
    private static func persistentDataStore(forKey key: String) -> WKWebsiteDataStore {
        WKWebsiteDataStore(forIdentifier: stableIdentifier(forKey: key))
    }

    /// Read the system accent color as a CSS hex string, reliably on macOS 26+.
    ///
    /// `NSColor.controlAccentColor.usingColorSpace(.sRGB)` returns nil on
    /// macOS 26 for dynamic system colors. We use `CGColor.converted(to:intent:options:)`
    /// instead, which works on macOS 26+. Falls back to reading the
    /// `AppleAccentColor` UserDefaults key directly when the CGColor conversion
    /// also fails.
    ///
    /// Key mapping: -1 = multicolor, 1 = red, 2 = orange, 3 = yellow,
    /// 4 = green, 5 = blue (default), 6 = purple, 7 = pink.
    static func systemAccentColorHex() -> String {
        // Theme-first: a custom theme pins an explicit accent hex — use it
        // directly (already sRGB). Only the System palette (`accent: system`)
        // falls through to the macOS controlAccentColor resolution below.
        let isDark = PlatformAppearance.current.isDarkAppearance
        let tokens = isDark ? ThemeRuntime.current.spec.dark : ThemeRuntime.current.spec.light
        if case .hex(let h) = tokens.accent { return h }
        let nsColor = PlatformColor.platformAccent
        if let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
           let cgColor = nsColor.cgColor.converted(to: colorSpace, intent: .perceptual, options: nil),
           let comps = cgColor.components, comps.count >= 3 {
            let r = Int((comps[0] * 255).rounded())
            let g = Int((comps[1] * 255).rounded())
            let b = Int((comps[2] * 255).rounded())
            return String(format: "#%02x%02x%02x", r, g, b)
        }
        // Fallback: UserDefaults accent index
        // macOS accent indices: -1=multicolor, 0=graphite, 1=red, 2=orange, 3=yellow, 4=green, 5=blue, 6=purple, 7=pink
        switch UserDefaults.standard.object(forKey: "AppleAccentColor") as? Int {
        case 1: return "#ff3b30"  // red
        case 2: return "#ff9500"  // orange
        case 3: return "#ffcc00"  // yellow
        case 4: return "#34c759"  // green
        case 6: return "#af52de"  // purple
        case 7: return "#ff2d55"  // pink
        default: return "#007aff" // blue (default / graphite / multicolor)
        }
    }

    /// Deterministically map an arbitrary key string to a UUID so the
    /// same `dataStoreKey` always resolves to the same persistent
    /// store across launches. Uses a fixed namespace + an FNV-1a hash
    /// of the key to fill the 16 UUID bytes (RFC-4122 variant/version
    /// bits set), avoiding any dependency on CryptoKit. Public so a host that must name a store it did not open (the iPad removing
    /// the shared stores it kept before accounts had their own) maps a key to the same identifier the web views use.
    public static func stableIdentifier(forKey key: String) -> UUID {
        // Fixed namespace prefix so our identifiers are unlikely to
        // collide with any default/other store UUID.
        var bytes = [UInt8](repeating: 0, count: 16)
        let namespace: [UInt8] = [0x42, 0x57, 0x53, 0x53] // "BWSS"
        for i in 0..<4 { bytes[i] = namespace[i] }

        // FNV-1a 64-bit over the key, spread across the remaining 12
        // bytes by re-seeding so different keys diverge well.
        let keyBytes = Array(key.utf8)
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        let prime: UInt64 = 0x0000_0100_0000_01b3
        for byte in keyBytes {
            hash ^= UInt64(byte)
            hash = hash &* prime
        }
        for offset in 0..<12 {
            bytes[4 + offset] = UInt8(truncatingIfNeeded: hash >> (UInt64(offset % 8) * 8))
            if offset % 8 == 7 {
                // Re-mix so the second 8-byte run isn't a repeat of the
                // first when keys are short.
                hash ^= UInt64(offset)
                hash = hash &* prime
            }
        }

        // RFC-4122: version 4 (random) and variant bits.
        bytes[6] = (bytes[6] & 0x0F) | 0x40
        bytes[8] = (bytes[8] & 0x3F) | 0x80

        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

// MARK: - Cached live view (LiveWidgetBackends-style, subtask T-005.7 / AC8)

/// A retained bundle of a configured `WKWebView` and the `Coordinator`
/// that serves as its navigation/UI/message delegate.
///
/// `WKWebView` holds its `navigationDelegate`/`uiDelegate` *weakly*, and
/// the JS->Swift `MessageHandlerProxy` only weakly references the
/// Coordinator. So a webview on its own would lose its delegates the
/// moment SwiftUI released the representable's Coordinator. This holder
/// keeps the two together for as long as the holder is retained, which is
/// exactly what a LiveWidgetBackends-style cache wants: store ONE
/// `WebSectionLiveView` per widget identity and the underlying `WKWebView`
/// (with its login session, scroll position, and SPA state) survives tab
/// switches and widget reopen — no reload.
///
/// Build one via ``WebSectionView/makeLiveView(spec:onSignal:)`` and embed
/// it with ``CachedWebSectionView``. Release it (drop the last strong
/// reference) when the widget/session closes; ``teardown()`` detaches the
/// message handler symmetrically with `WebSectionView.dismantleNSView`.
@Observable
@MainActor
public final class WebSectionLiveView {

    /// The configured, already-loading webview. Reused across remounts. After `teardown()` this is a shared inert web view
    /// (`releasedPlaceholder`), never the page's own: the page's web view is let go at teardown (WOR-1082, 0.0.51).
    ///
    /// Why it is not a stored `let`. SwiftUI keeps the VALUES of the views it last rendered (`CachedWebSectionView.live`, the
    /// modifiers wrapped around it, a surface's closures) for as long as their host has not rendered again, and a host that is not in
    /// a window (a hidden session's panel, a covered or ordered-out window, a tile kept for later) does not render. Each of those
    /// values held this object, and this object held the web view for ever: in 0.0.50 the reaper gave 35 of 38 hidden pages up, the
    /// cache forgot them, `teardown()` ran, and every WKWebView (and the WebContent process behind it) stayed for as long as the stale
    /// tree did (`released_retained`, up to 77 minutes). Now the only strong reference to the web view that this object keeps is
    /// dropped by `teardown()`, and the containers that mount it let go of it too.
    public var webView: WKWebView { web ?? Self.releasedPlaceholder }

    /// The page's web view while it lives; nil after `teardown()`.
    @ObservationIgnored private var web: WKWebView?

    /// What `webView` answers after `teardown()`: one blank web view for the whole process, never navigated, so a stale view that
    /// still reads the page (an address, a loading flag) finds an inert one and nothing holds a released page's own.
    private static let releasedPlaceholder: WKWebView = {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        return WKWebView(frame: .zero, configuration: configuration)
    }()

    /// The delegate that owns SPA-navigation re-isolation, SSO popup
    /// routing, and (optionally) the JS->Swift signal sink. Retained here
    /// so it outlives any individual SwiftUI representable instance.
    let coordinator: WebSectionView.Coordinator

    /// Navigation lifecycle status updated by the `Coordinator`'s
    /// `WKNavigationDelegate` callbacks (lanky-pine.3 / AC10, AC11).
    ///
    /// Starts at `.loading` (the webview begins loading its first URL in
    /// `buildWebView`). Transitions:
    ///   - `.loading`  on `didStartProvisionalNavigation`
    ///   - `.loaded`   on `didFinish`
    ///   - `.failed`   on `didFail` / `didFailProvisionalNavigation`
    ///
    /// `public` so `Work42App` targets (BrowserChromeRow, subtasks .5 and
    /// .7) can observe it alongside the webview.
    public var status: WebSectionStatus = .loading

    /// Whether the loaded page has actually painted its content — set true when
    /// the injected readiness script posts `contentReady` (readyState complete +
    /// two rAFs), reset to false when a new full navigation starts
    /// (`didStartProvisionalNavigation` → `.loading`). Drives the loading
    /// overlay so it lifts on real content, not merely on `didFinish`.
    public var hasPaintedContent: Bool = false

    /// KVO token observing `webView.url`. `WKWebView.url` is KVO-compliant and
    /// updates on EVERY navigation — full loads AND same-document `pushState`
    /// navigations (how GitHub/Turbo, Jira, etc. move between pages without a
    /// full reload, which `didFinish` does NOT fire for). This is what makes
    /// `onURLChange` catch in-page link clicks, not just typed URLs.
    /// The token auto-invalidates when this object deallocates (no explicit
    /// deinit — a nonisolated deinit can't touch this @MainActor property).
    private var urlObservation: NSKeyValueObservation?

    /// True while the current navigation has been incomplete for 30 seconds and the page offers "Retry" and
    /// "Keep waiting". Additive to `status` so existing exhaustive switches over `WebSectionStatus` keep compiling.
    public private(set) var isStalled: Bool = false

    /// True after the web content process died and the page was reloaded (or could not be). In-page state that
    /// lived only in memory (an unsent draft) is gone; cookies and the address were kept. The host may disclose it.
    public private(set) var didRecoverFromProcessTermination: Bool = false

    /// The pending stall timer and the deadline it was armed for, so repeated state changes re-arm only when the
    /// deadline actually moved.
    private var watchdog: Task<Void, Never>?
    private var watchdogDeadline: Date?

    /// Watches WebKit's own `isLoading`: the ground truth the status is reconciled against when a delegate
    /// callback is lost (see `scheduleIdleCheck`).
    private var loadingObservation: NSKeyValueObservation?
    private var idleCheck: Task<Void, Never>?

    /// True once `teardown()` ran: the view's delegates and handlers are detached, so it can no longer report a
    /// load. Hosts and caches must not show or drive it; every action below is a no-op on it.
    public private(set) var isTornDown: Bool = false

    /// True when the visibility probe got no answer within five seconds (or failed): the page may be frozen. The
    /// cached view shows recovery controls; the page itself is left untouched so a healthy SPA keeps its state.
    public private(set) var isUnresponsive: Bool = false

    /// True while a load is waiting for the view to get a window (a view built for a tab that is not on screen
    /// holds its first load back). The page is on its way: WebKit is idle in that time, so nothing may treat
    /// the idle view as a finished or failed load. Computed from the web view; no stored state.
    public var isHeld: Bool {
        (webView as? OverscrollPassthroughWebView)?.hasDeferredLoad == true
    }

    /// Whether the stall watchdog is armed for the active navigation. Tests read it; nothing else does.
    var isWatchdogArmed: Bool { watchdog != nil }

    /// How long a returning-to-visible page has to answer the probe.
    var probeTimeout: Duration = .seconds(5)

    /// Test seam: stands in for the JavaScript round-trip. Receives a completion to call with whether the page
    /// answered. Nil uses the real page.
    var probeEvaluator: ((@escaping @MainActor (Bool) -> Void) -> Void)?

    /// Probes started by this view, ever. Widget-owned work is the probe only; tests read this to prove nothing
    /// runs while hidden.
    private(set) var probeCount = 0

    private var probeTask: Task<Void, Never>?
    private var probeToken = 0
    private var probeGeneration = 0
    private var lastVisible: Bool?

    /// Whether this view keeps its cookies in a persistent data store (everything but artifacts and previews).
    /// Only persistent views take part in the sign-in import: they reload when it finishes, and show its banner.
    public let isPersistent: Bool

    /// The key of the persistent data store this view keeps its cookies in; nil for an ephemeral view. A sign-in import aimed at
    /// particular stores (`SignInCookieStore.install(_:onlyInto:)`) reloads only the views whose key it names.
    public let dataStoreKey: String?

    /// Observes `.work42BrowserCookiesImported`. Removed in `teardown()`.
    private var cookieImportObserver: NSObjectProtocol?

    // MARK: Letting go of a page nobody is looking at (WOR-1070)

    /// What the cache holding this page does when `WebViewIdleReaper` gives it up: record the address, `teardown()`, forget the view.
    /// Nil for a view no cache owns, which the reaper then leaves alone.
    public var onIdleUnload: (@MainActor (WebSectionLiveView) -> Void)?

    /// A page WebKit created for a window the page opened (and keeps `window.opener` for): never given up.
    public var isAdopted = false

    /// The resource this page is in the demand registry (WOR-1134), set by whoever knows what tab or slot the page is. With a
    /// registry configured on `WebViewIdleReaper`, a page with a key is kept while anyone holds the key and given up after
    /// `idleLimit` without a holder; a page without one is given up by the reaper's own clock.
    public var demandKey: ResourceKey? {
        didSet { if demandKey != oldValue { WebViewIdleReaper.shared.keyChanged(self) } }
    }

    /// The address to come back to when this page is given up: where it is now, unless it has not loaded anything (no address, or the
    /// blank page).
    public var resumeURL: URL? {
        guard let url = webView.url, url.absoluteString != "about:blank" else { return nil }
        return url
    }

    /// How many mounted containers of this page are in a window now (a remount briefly has two).
    private var containersInWindow = 0

    /// A container that shows this page entered or left a window that is on screen (`inWindow` is false for a window that is hidden,
    /// minimised or covered, as well as for no window). While any is in one, the page is on screen.
    func containerWindowChanged(inWindow: Bool) {
        containersInWindow = max(0, containersInWindow + (inWindow ? 1 : -1))
        updateAttachment()
    }

    /// Whether `WebViewIdleReaper` has been told the page is attached.
    private var isAttached = false

    /// A container shows the page in a window that is on screen, and the host has not said its tab is hidden.
    var isOnScreen: Bool { containersInWindow > 0 && lastVisible != false }

    /// Whether the held first load may start: not while the host says the tab is hidden, and not while a container shows the page in a
    /// window that is not on screen. A web view put in a window with no container (an off-screen renderer) loads as it always did.
    var mayStartHeldLoad: Bool {
        guard lastVisible != false else { return false }
        return containersInWindow > 0 || !mounts.contains { $0.container != nil }
    }

    /// Tells the reaper when the page starts or stops being on screen: a container in a window that shows AND a host that says the tab
    /// is visible (`widgetIsVisible`). A tab kept mounted at zero opacity is in a window but not on screen; counting it as attached kept
    /// hidden pages, and the process behind each, alive for hours (WOR-1153). A host that never says anything counts as visible.
    private func updateAttachment() {
        let onScreen = isOnScreen
        guard onScreen != isAttached else { return }
        isAttached = onScreen
        if onScreen {
            WebViewIdleReaper.shared.attached(self)
            // A load held back while the page was not on screen (a rebuilt page in a covered window or a hidden tab) starts now.
            (webView as? OverscrollPassthroughWebView)?.replayDeferredLoadIfAttached()
        } else {
            WebViewIdleReaper.shared.detached(self)
        }
    }

    /// Starts a first load that is waiting for a window. For a driver (an agent, a device) acting on a page nobody shows: loading
    /// detached is why the load is held for a window, but the DOM can be read and driven all the same, and a driver is not going to
    /// wait for a window that will not come. Nothing happens for a page with no held load.
    public func startHeldLoadForDriving() {
        (webView as? OverscrollPassthroughWebView)?.replayDeferredLoadForDriving()
    }

    init(webView: WKWebView, coordinator: WebSectionView.Coordinator, isPersistent: Bool, dataStoreKey: String? = nil) {
        self.web = webView
        self.coordinator = coordinator
        self.isPersistent = isPersistent
        self.dataStoreKey = isPersistent ? dataStoreKey : nil
        defer { WebViewIdleReaper.shared.track(self) }
        // The held first load starts only while the page is on screen (see `OverscrollPassthroughWebView.loadGate`).
        (webView as? OverscrollPassthroughWebView)?.loadGate = { [weak self] in self?.mayStartHeldLoad ?? true }
        if isPersistent {
            cookieImportObserver = NotificationCenter.default.addObserver(
                forName: .work42BrowserCookiesImported, object: nil, queue: .main
            ) { [weak self] note in
                let keys = note.userInfo?[Notification.work42DataStoreKeysUserInfoKey] as? [String]
                MainActor.assumeIsolated { self?.reloadAfterCookieImport(storeKeys: keys) }
            }
        }
        // Wire the coordinator's status callback so every nav-delegate event
        // propagates into this observable property. The closure captures
        // `self` weakly to avoid a retain cycle (coordinator → live).
        coordinator.onStatusChange = { [weak self] newStatus in
            self?.status = newStatus
            // A new full navigation invalidates any prior paint — reset so the
            // overlay reappears until the fresh content paints.
            if case .loading = newStatus { self?.hasPaintedContent = false }
        }
        // The injected readiness script reports a real first paint here.
        // Paint readiness counts only once the active navigation has finished: a readiness message from a page
        // that was already replaced must not lift the overlay over the one now loading. (A page whose message is
        // dropped here still lifts the overlay through the `.loaded` fallback in `CachedWebSectionView`.)
        coordinator.onContentReady = { [weak self] in
            guard let self, self.coordinator.navState.phase == .finished else { return }
            self.hasPaintedContent = true
        }
        coordinator.onNavigationStateChange = { [weak self] in
            self?.navigationStateDidChange()
        }
        // `buildWebView` has already recorded the first navigation intent (and, off-window, held its load),
        // before this callback existed. Sync once now, so the stall watchdog is armed for that first load too:
        // a first load that never starts then ends in the "taking too long" notice instead of an endless wash.
        navigationStateDidChange()
        coordinator.onProcessTerminated = { [weak self] in
            self?.handleProcessTermination()
        }
        // Observe url so same-document (pushState) navigations report through
        // onURLChange too — `didFinish` alone misses Turbo/PJAX route changes.
        // `change.newValue` (URL, Sendable) avoids touching the @MainActor
        // `webView.url` from this nonisolated KVO closure; hop to main to reach
        // the @MainActor coordinator (KVO fires on main, but stay defensive).
        loadingObservation = webView.observe(\.isLoading, options: [.new]) { [weak self] _, change in
            let loading = change.newValue ?? false
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.webViewLoadingChanged(loading) }
            }
        }
        scheduleIdleCheck()
        urlObservation = webView.observe(\.url, options: [.new]) { [weak self] _, change in
            guard let newURL = change.newValue ?? nil else { return }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.coordinator.onURLChange?(newURL)
                }
            }
        }
    }

    /// The text-selection callback (AC2 — cozy-nimbus). Setting this wires
    /// the callback into the `Coordinator` so the cached `WKWebView`
    /// delivers selection events without a teardown/rebuild. Setting to
    /// nil clears the callback (events are discarded). The selection
    /// tracking script is always injected at `buildWebView` time, so this
    /// is purely a handler swap, not a DOM change.
    ///
    /// The closure receives: the selected text, the view-space bounding rect,
    /// and an optional file path extracted from the GitHub diff DOM `data-path`
    /// (non-nil only when the selection is inside a diff file section). AC7:
    /// the diff line / side are recovered Swift-side from the PR patch, not the
    /// DOM, so they are no longer part of this callback.
    public var selectionHandler: ((String, CGRect, [String: String]) -> Void)? {
        get { coordinator.selectionHandler }
        set { coordinator.selectionHandler = newValue }
    }

    /// The element-pick callback (lanky-pine.2 / AC3). Receives the CSS
    /// selector, the view-space bounding rect, the element's normalized text,
    /// and the page URL when JS posts a `capture` payload. Setting this wires
    /// the callback into the `Coordinator` without rebuilding the `WKWebView`.
    /// Setting to nil clears it (events are discarded).
    ///
    /// Parameters: (selector, viewRect, text, pageUrl)
    public var pickHandler: ((String, CGRect, String, String) -> Void)? {
        get { coordinator.pickHandler }
        set { coordinator.pickHandler = newValue }
    }

    /// Callback fired when the picker is stopped by the user (Esc) or by Swift
    /// calling `stopPicker()` / `window.__w42Picker.stop()`. Setting this
    /// wires the callback into the Coordinator without rebuilding the WKWebView.
    public var onPickerStopped: (() -> Void)? {
        get { coordinator.onPickerStopped }
        set { coordinator.onPickerStopped = newValue }
    }

    /// Callback fired on `didFinish` with the page the webview actually landed
    /// on. Lets the browser widget persist the real current page after in-page
    /// link navigation (not just typed URLs). Handler swap only — no rebuild.
    public var onURLChange: ((URL) -> Void)? {
        get { coordinator.onURLChange }
        set { coordinator.onURLChange = newValue }
    }

    /// The widget this web view belongs to (the link policy offers it to Open Link with every link). Nil for
    /// views that are no widget.
    public var linkSource: String? {
        get { (webView as? PolicyWebView)?.linkSource }
        set { (webView as? PolicyWebView)?.linkSource = newValue }
    }

    /// Set by a tab host to adopt a `window.open` popup of this page as a tab (see `PolicyWebView.popupHandler`).
    public var popupHandler: ((PolicyWebView) -> Bool)? {
        get { (webView as? PolicyWebView)?.popupHandler }
        set { (webView as? PolicyWebView)?.popupHandler = newValue }
    }

    /// Fired when the page closes its own window (`window.close()`); the tab host closes the tab.
    public var onClose: (() -> Void)? {
        get { (webView as? PolicyWebView)?.onClose }
        set { (webView as? PolicyWebView)?.onClose = newValue }
    }

    /// Callback fired when the user deselects a previously-picked element by
    /// clicking it again (toggle-deselect). Setting this wires the callback into
    /// the Coordinator without rebuilding the WKWebView. Setting to nil clears it.
    public var deselectHandler: ((String) -> Void)? {
        get { coordinator.deselectHandler }
        set { coordinator.deselectHandler = newValue }
    }

    /// Arm the element picker in the webview by evaluating
    /// `window.__w42Picker.start()`. No-op if the picker script was not
    /// injected (the JS call is a guarded no-op for null/missing __w42Picker).
    public func startPicker() {
        webView.evaluateJavaScript("window.__w42Picker?.start()", completionHandler: nil)
    }

    /// Disarm the element picker in the webview by evaluating
    /// `window.__w42Picker.stop()`. This also triggers the Esc path in JS
    /// (which posts `{ type: "stop" }` → `onPickerStopped`).
    public func stopPicker() {
        webView.evaluateJavaScript("window.__w42Picker?.stop()", completionHandler: nil)
    }

    /// A sign-in import just wrote cookies: a persistent view showing a web page reloads to pick them up. `storeKeys` is the list of
    /// stores the import was aimed at; a view in none of them has nothing new to pick up. Nil (an import into every store) reloads all.
    func reloadAfterCookieImport(storeKeys: [String]?) {
        guard !isTornDown, isPersistent, Self.importReaches(viewKey: dataStoreKey, storeKeys: storeKeys),
              let scheme = webView.url?.scheme?.lowercased(), scheme == "http" || scheme == "https" else { return }
        reload()
    }

    /// Whether a sign-in import aimed at `storeKeys` wrote into the store of a view keyed `viewKey`. An import with no list went into
    /// every store; a view with no key (ephemeral) is never reached by a list.
    nonisolated static func importReaches(viewKey: String?, storeKeys: [String]?) -> Bool {
        guard let storeKeys else { return true }
        guard let viewKey else { return false }
        return storeKeys.contains(viewKey)
    }

    /// Reload the current page in the cached webview.
    ///
    /// A committed, healthy page is re-fetched (`WKWebView.reload()`), keeping the same data store, delegates and
    /// login state — the agent canvas widget calls this when its `content.html` changes on disk. When there is
    /// nothing committed to reload (the first load failed or never finished) or the reload cannot start, the
    /// latest safe address the user or page asked for is loaded instead. A POST is never replayed.
    public func reload() {
        guard !isTornDown else { Self.returnLog.notice("reload ignored: the view was torn down"); return }
        switch coordinator.navState.retryAction() {
        case .reload:
            if webView.url != nil, webView.reload() != nil {
                setLoading()
            } else if let url = coordinator.navState.lastSafeURL ?? homeURL {
                load(url)
            }
        case .load(let request):
            load(request)
        case .none:
            // A page built again after it was given up has not committed anything yet: Reload loads the address it was built for,
            // it is never a no-op.
            if let url = webView.url ?? homeURL { load(url) }
        }
    }

    /// The address this page was built for (its spec's), the last resort of `reload()` for a page that has not committed anything.
    var homeURL: URL?

    /// Make a fresh attempt at the current intended address (the error overlay's and the stall notice's Retry).
    /// Same recovery rules as `reload()`.
    public func retry() {
        reload()
    }

    /// Stop the load in flight. The view keeps whatever page it had, no error is shown for the cancellation, and
    /// the stall watchdog is cancelled. Refresh afterwards reloads normally.
    public func stopLoading() {
        guard !isTornDown else { Self.returnLog.notice("stop ignored: the view was torn down"); return }
        // The state first: the navigation WebKit is about to cancel must already count as stale.
        coordinator.navState.stop()
        webView.stopLoading()
        if case .loading = status { status = .loaded }
    }

    /// "Keep waiting" on the stall notice: hide it and allow another 30 seconds without restarting the request.
    public func keepWaiting() {
        guard !isTornDown else { Self.returnLog.notice("keep waiting ignored: the view was torn down"); return }
        coordinator.navState.keepWaiting(now: Date())
    }

    /// Load `url` in this view (what "keep it here" does after the router declined or the user
    /// chose to stay, and what the address bar does).
    public func load(_ url: URL) {
        load(URLRequest(url: url))
    }

    /// Brings this page to `url` because somebody else moved the tab: nothing when it is already there, a step back or forward
    /// when `url` is the page before or after in its history, else a load.
    public func show(_ url: URL) {
        if webView.url == url { return }
        let history = webView.backForwardList
        if history.backItem?.url == url { webView.goBack() } else if history.forwardItem?.url == url { webView.goForward() } else { load(url) }
    }

    func load(_ request: URLRequest) {
        guard !isTornDown else {
            Self.returnLog.notice("load ignored: the view was torn down (\(request.url?.host ?? "no host", privacy: .public))")
            return
        }
        coordinator.navState.beginIntent(request, now: Date())
        setLoading()
        webView.load(request)
    }

    private func setLoading() {
        status = .loading
        scheduleIdleCheck()
        isUnresponsive = false
        hasPaintedContent = false
        didRecoverFromProcessTermination = false
    }

    // MARK: - Visibility

    /// The hosting tab became visible or hidden. Hiding only invalidates a probe in flight: nothing runs while
    /// hidden. Becoming visible repaints natively and, if the page had finished loading, probes it once.
    func visibilityChanged(_ visible: Bool) {
        let previous = lastVisible
        lastVisible = visible
        updateAttachment()
        guard visible else {
            invalidateProbe()
            return
        }
        // Coming back from hidden is the usual edge. The first time a view is ever visible is not one, unless its
        // first load is still held back: a single-tab widget has no tab switch to give that load another chance.
        guard previous == false || isHeld else { return }
        pageReturned("visible")
        guard status == .loaded else { return }
        startProbe()
    }

    // MARK: - Mounts of this view

    private struct WeakMount { weak var container: CachedWebViewContainer? }
    private var mounts: [WeakMount] = []

    /// A new mount of this view was made. SwiftUI may make two for one tile and keep either, so every mount is
    /// tracked until it is dismantled.
    func mountMade(_ container: CachedWebViewContainer) {
        mounts.removeAll { $0.container == nil || $0.container === container }
        mounts.append(WeakMount(container: container))
    }

    /// A mount was dismantled. If it was the one holding the web view, the web view is now in no view at all and
    /// its held load can never start, so it goes to a mount that is still alive: the one in a window if there is
    /// one, otherwise the newest. (The QA log showed SwiftUI keeping the first of two mounts and dismantling the
    /// second 40 ms later, after the second had taken the web view; the tile in the window was left empty until
    /// the next tab switch, 21 s later.)
    func mountDismantled(_ container: CachedWebViewContainer) {
        mounts.removeAll { $0.container == nil || $0.container === container }
        guard !isTornDown, webView.superview == nil else { return }
        let alive = mounts.compactMap(\.container)
        guard let survivor = alive.first(where: { $0.window != nil }) ?? alive.last else { return }
        Self.returnLog.notice("""
            web view handed to a surviving mount after another was dismantled \
            (\(alive.count, privacy: .public) alive, window=\(survivor.window != nil, privacy: .public))
            """)
        survivor.adopt()
    }

    // MARK: - A page that comes back on screen

    private static let returnLog = Logger(subsystem: "com.work42.browser", category: "return")

    /// The in-page repaint: a one-step change of the root's opacity with a forced layout in between, undone at
    /// once. It makes WebKit re-composite a page that painted while hidden, without destroying any layout box,
    /// so the page's own scroll panes keep their positions.
    private static let repaintScript =
        "(function(){var r=document.documentElement;if(!r)return;var o=r.style.opacity;"
        + "r.style.opacity='0.999';void r.offsetHeight;r.style.opacity=o;})()"

    /// The page was shown again: it became visible after being hidden, or this view was hosted again (the Home
    /// page re-mounts its widgets when you come back to it, with no visibility change). Two things can be wrong
    /// then, and both are fixed here:
    ///   1. The state says the page is loaded, or loading, but the view holds no page at all. The widget would
    ///      never load it again, so the address it should show is loaded.
    ///   2. The page is there but WebKit never re-composited it, so it reads blank. It is repainted.
    /// One-shot work; nothing runs while the page is hidden.
    func pageReturned(_ reason: String) {
        guard !isTornDown else { return }
        // 0. A load held for a window starts now if the view has one: a single-tab widget has no tab switch
        //    to give it a second chance. It runs once (the hold is cleared) and only with a window, and
        //    nothing else is loaded on top of it, so WebKit never gets two loads for one page.
        if let held = webView as? OverscrollPassthroughWebView, held.replayDeferredLoadIfAttached() {
            Self.returnLog.notice("returned (\(reason, privacy: .public)): the held first load was started")
            scheduleIdleCheck()
            return
        }
        webView.setNeedsDisplay(webView.bounds)
        #if canImport(AppKit)
        webView.layer?.setNeedsDisplay()
        webView.needsLayout = true
        #else
        webView.layer.setNeedsDisplay()
        webView.setNeedsLayout()
        #endif

        let current = webView.url
        let hasPage = current != nil && current?.absoluteString != "about:blank"
        let deferred = (webView as? OverscrollPassthroughWebView)?.hasDeferredLoad == true
        let expected = coordinator.navState.lastSafeURL ?? coordinator.navState.intended?.url
        Self.returnLog.notice("""
            returned (\(reason, privacy: .public)): status=\(String(describing: self.status), privacy: .public) \
            host=\(current?.host ?? "none", privacy: .public) loading=\(self.webView.isLoading) \
            deferred=\(deferred) painted=\(self.hasPaintedContent) window=\(self.webView.window != nil) \
            size=\(Int(self.webView.frame.width))x\(Int(self.webView.frame.height)) \
            where=\((self.webView as? OverscrollPassthroughWebView)?.hierarchyDescription ?? "n/a", privacy: .public)
            """)

        // 1. The state believes there is a page; the view has none.
        var failed = false
        if case .failed = status { failed = true }
        if !hasPage, !webView.isLoading, !deferred, !failed, let expected,
           expected.absoluteString != "about:blank", expected != current {
            Self.returnLog.warning("no page in the view; loading \(expected.host ?? "the last address", privacy: .public) again")
            load(URLRequest(url: expected))
            return
        }
        // 2. The page is there; make sure it is painted.
        if status == .loaded, hasPage {
            webView.evaluateJavaScript(Self.repaintScript, completionHandler: nil)
        }
    }

    private func startProbe() {
        invalidateProbe()
        probeCount += 1
        let token = probeToken
        probeGeneration = coordinator.navState.generation
        let respond: @MainActor (Bool) -> Void = { [weak self] answered in
            guard let self, self.probeToken == token else { return }
            self.probeTask?.cancel()
            self.probeTask = nil
            self.isUnresponsive = !answered
        }
        probeTask = Task { @MainActor [weak self, timeout = probeTimeout] in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, let self, self.probeToken == token else { return }
            self.probeTask = nil
            self.isUnresponsive = true
        }
        if let probeEvaluator {
            probeEvaluator(respond)
        } else {
            webView.evaluateJavaScript("1") { _, error in
                DispatchQueue.main.async { MainActor.assumeIsolated { respond(error == nil) } }
            }
        }
    }

    /// Drops the pending probe: a late answer or timeout of an older probe no longer counts.
    private func invalidateProbe() {
        probeToken += 1
        probeTask?.cancel()
        probeTask = nil
    }

    /// "Keep waiting" on the unresponsive notice: leave the page as it is.
    public func dismissUnresponsiveNotice() {
        isUnresponsive = false
    }

    // MARK: - Idle reconciliation

    private func webViewLoadingChanged(_ loading: Bool) {
        if loading {
            idleCheck?.cancel()
            idleCheck = nil
        } else {
            scheduleIdleCheck()
        }
    }

    /// The loading overlay keys off `status`, which the navigation delegate maintains. If a callback is ever lost
    /// the status would stay `.loading` forever, so one second after WebKit goes idle with the status still
    /// loading, it is corrected from what the view actually shows. A load waiting for a window (a view built while
    /// hidden) and a load WebKit is still running are not idle and are left alone.
    private func scheduleIdleCheck() {
        idleCheck?.cancel()
        guard status == .loading, !isTornDown, !webView.isLoading else { idleCheck = nil; return }
        idleCheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self else { return }
            self.idleCheck = nil
            guard self.status == .loading, !self.isTornDown, !self.webView.isLoading else { return }
            if (self.webView as? OverscrollPassthroughWebView)?.hasDeferredLoad == true { return }
            switch self.coordinator.navState.reconcileIdle(url: self.webView.url) {
            case .failed(let description): self.status = .failed(description: description)
            default: self.status = .loaded
            }
        }
    }

    // MARK: - Navigation health

    /// Syncs the observable stall flag and keeps exactly one watchdog armed for the active navigation.
    private func navigationStateDidChange() {
        let state = coordinator.navState
        // A new navigation supersedes the probe, and a page that is loading again is not "unresponsive".
        if state.phase == .loading || state.generation != probeGeneration {
            if probeTask != nil { invalidateProbe() }
            if state.phase == .loading, isUnresponsive { isUnresponsive = false }
        }
        if isStalled != state.isStalled { isStalled = state.isStalled }
        guard state.phase == .loading, !state.isStalled, let deadline = state.stallDeadline else {
            cancelWatchdog()
            return
        }
        if watchdog != nil, watchdogDeadline == deadline { return }
        watchdog?.cancel()
        watchdogDeadline = deadline
        let generation = state.generation
        watchdog = Task { @MainActor [weak self] in
            let delay = deadline.timeIntervalSinceNow
            if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
            guard !Task.isCancelled, let self else { return }
            self.watchdog = nil
            self.watchdogDeadline = nil
            // Dropped inside the state unless this is still the navigation the timer was armed for.
            _ = self.coordinator.navState.stallTimerFired(generation: generation, now: Date())
        }
    }

    private func cancelWatchdog() {
        watchdog?.cancel()
        watchdog = nil
        watchdogDeadline = nil
    }

    /// One automatic reload of the safe intended address per incident chain; after that the page shows Retry.
    private func handleProcessTermination() {
        switch coordinator.navState.processTerminated(now: Date()) {
        case .reload(let request):
            status = .loading
            hasPaintedContent = false
            didRecoverFromProcessTermination = true
            webView.load(request)
        case .manual:
            didRecoverFromProcessTermination = true
            status = .failed(description: "The page stopped responding. Retry to reload it; anything you had not saved on the page was lost.")
        }
    }

    /// Wire (or clear) the native diagram-expand sink. The `w42Diagram` message
    /// handler is always registered at build time; this only sets the callback
    /// the injected diagram bridge's Expand button delivers the diagram SVG to,
    /// so `DiagramOverlayLayer` can present the native dialog without rebuilding
    /// the webview. Pass nil on teardown.
    public func setDiagramExpandHandler(_ handler: ((String) -> Void)?) {
        coordinator.diagramExpandHandler = handler
    }

    /// Wire (or clear) the native Flutter-mockup sink. The `w42FlutterMockup`
    /// handler is always registered at build time; this sets the callback the
    /// page's `<w42-flutter-mockup>` posts `{type,id,app,device}` to, so the
    /// app-side `FlutterMockupController` can spawn the run without rebuilding the
    /// webview. Pass nil on teardown.
    public func setFlutterMockupHandler(_ handler: (([String: Any]) -> Void)?) {
        coordinator.flutterMockupHandler = handler
    }

    /// Clear all website data (cookies, cache, local storage) from the
    /// webview's data store and reload the page.
    ///
    /// Removes every data type tracked by `WKWebsiteDataStore` since the
    /// epoch — effectively a full wipe — then calls `webView.reload()` so
    /// the widget starts fresh and the user can re-authenticate. Intended for
    /// the persistent-store widgets (Jira, GitHub PR) where stale or expired
    /// session state can leave the widget stuck on a login or error page.
    ///
    /// This is a no-op on ephemeral stores (the canvas widget) because they
    /// hold no data across navigations, but calling it there is harmless.
    public func clearData() async {
        let dataStore = webView.configuration.websiteDataStore
        await dataStore.removeData(
            ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(),
            modifiedSince: Date(timeIntervalSince1970: 0)
        )
        webView.reload()
    }

    // MARK: - Find-in-page (dewy-flint.1)

    /// Perform a find-in-page search for the given query.
    ///
    /// Clears any existing highlights, walks the page's text nodes (top frame
    /// only — cross-origin iframes are not searched), wraps every
    /// case-insensitive match in a yellow `<mark class="w42-find">` and the
    /// first match in an orange `w42-find-active` mark, then scrolls the
    /// active match into view. Persists state in `window.__w42FindState` so
    /// `findNext()` / `findPrevious()` can advance without re-scanning.
    ///
    /// - Parameter query: The text to search for. An empty or blank query
    ///   clears existing highlights and returns `(0, 0)`.
    /// - Returns: `(current, total)` where `current` is the 1-based index of
    ///   the active match (0 when there are no matches) and `total` is the
    ///   total match count.
    public func find(_ query: String) async -> (current: Int, total: Int) {
        let accentHex = WebSectionView.systemAccentColorHex()
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(WebSectionScript.find(query: query, activeColor: accentHex)) { result, _ in
                continuation.resume(returning: Self.decodeFindResult(result))
            }
        }
    }

    /// Advance to the next match, wrapping from the last to the first.
    ///
    /// No-op (returns `(0, 0)`) when no find has been run or there are no
    /// matches on the current page.
    ///
    /// - Returns: `(current, total)` reflecting the newly active match.
    public func findNext() async -> (current: Int, total: Int) {
        let accentHex = WebSectionView.systemAccentColorHex()
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(WebSectionScript.findNext(activeColor: accentHex)) { result, _ in
                continuation.resume(returning: Self.decodeFindResult(result))
            }
        }
    }

    /// Move to the previous match, wrapping from the first to the last.
    ///
    /// No-op (returns `(0, 0)`) when no find has been run or there are no
    /// matches on the current page.
    ///
    /// - Returns: `(current, total)` reflecting the newly active match.
    public func findPrevious() async -> (current: Int, total: Int) {
        let accentHex = WebSectionView.systemAccentColorHex()
        return await withCheckedContinuation { continuation in
            webView.evaluateJavaScript(WebSectionScript.findPrevious(activeColor: accentHex)) { result, _ in
                continuation.resume(returning: Self.decodeFindResult(result))
            }
        }
    }

    /// Remove all match highlights from the page and reset find state.
    ///
    /// Safe to call at any time — a no-op if no find is active. Fire-and-
    /// forget: does not wait for the JS to complete.
    public func clearFind() {
        webView.evaluateJavaScript(WebSectionScript.findClear(), completionHandler: nil)
    }

    /// Decode the `{ current, total }` object returned by the find scripts.
    ///
    /// WKWebView bridges JavaScript numbers as `NSNumber`, so we read via
    /// `NSNumber.intValue` rather than casting directly to `Int`.
    private static func decodeFindResult(_ result: Any?) -> (current: Int, total: Int) {
        guard let dict = result as? [String: Any] else { return (current: 0, total: 0) }
        let current = (dict["current"] as? NSNumber)?.intValue ?? 0
        let total   = (dict["total"]   as? NSNumber)?.intValue ?? 0
        return (current: current, total: total)
    }

    // MARK: - Zoom (dewy-flint.1)

    /// The current zoom level of the webview (1.0 = 100%).
    ///
    /// Reads `WKWebView.pageZoom` directly. The zoom is per-webview (per-tab)
    /// and survives in-tab navigation. `WKWebView.pageZoom` is available on
    /// macOS 14+; this target requires macOS 15 so no availability guard is
    /// needed.
    public var pageZoom: CGFloat {
        webView.pageZoom
    }

    /// Set the zoom level, clamped to the range 50%–300%.
    ///
    /// Values below 0.5 are clamped to 0.5; values above 3.0 are clamped to
    /// 3.0. The zoom is applied immediately and persists for all in-tab
    /// navigations since it lives on the `WKWebView` instance.
    ///
    /// - Parameter zoom: The desired zoom multiplier (1.0 = 100%, 0.5 = 50%,
    ///   3.0 = 300%).
    public func setZoom(_ zoom: CGFloat) {
        webView.pageZoom = min(3.0, max(0.5, zoom))
    }

    /// Increase the zoom level by one 10% step, clamped to 300%.
    public func zoomIn() {
        setZoom(pageZoom + 0.1)
    }

    /// Decrease the zoom level by one 10% step, clamped to 50%.
    public func zoomOut() {
        setZoom(pageZoom - 0.1)
    }

    /// Reset the zoom level to 100%.
    public func resetZoom() {
        setZoom(1.0)
    }

    /// Detach the JS->Swift message handler from the webview's content
    /// controller, mirroring `WebSectionView.dismantleNSView`. Call this
    /// before dropping the holder so the `WKUserContentController` stops
    /// retaining the message proxy. Idempotent.
    public func teardown() {
        isTornDown = true
        WebViewIdleReaper.shared.untrack(self)
        if let cookieImportObserver { NotificationCenter.default.removeObserver(cookieImportObserver) }
        cookieImportObserver = nil
        idleCheck?.cancel()
        idleCheck = nil
        loadingObservation = nil
        invalidateProbe()
        cancelWatchdog()
        coordinator.onNavigationStateChange = nil
        coordinator.onProcessTerminated = nil
        coordinator.onContentReady = nil
        // The handlers a host hung on the page. The web view outlives this object while WebKit or a container still holds it, and
        // a handler that captured the host's view or model would then hold them, and they the page: a page that was torn down but
        // never freed (WOR-1082, 0.0.49).
        popupHandler = nil
        onURLChange = nil
        onClose = nil
        selectionHandler = nil
        onIdleUnload = nil
        urlObservation = nil
        WebSectionView.dismantleWebView(webView, coordinator: coordinator)
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        releaseWebView()
    }

    /// The last step of `teardown()`: the page's web view is blanked (if something outside this object still holds it, it holds an
    /// empty document, not 450 to 800 MB of DOM and scripts), taken out of every container that mounts it, and let go of by the
    /// containers and by this object. Without this a stale SwiftUI tree (a host that is not in a window never renders again) kept the
    /// page, and the process behind it, for as long as the tree lived (WOR-1082, 0.0.51: `released_retained`).
    private func releaseWebView() {
        guard web != nil else { return }
        freeContentOfReleasedPage()
        for mount in mounts { mount.container?.letGoOfWebView() }
        mounts = []
        containersInWindow = 0
        web = nil
    }

    /// Called at teardown (and by the reaper after the cache gave the page up, and read its address): whatever still holds the web
    /// view (a mounted container, a modifier) must not keep the page's memory; a released page that something kept alive was 450 to
    /// 800 MB each in 0.0.47. An empty document frees the page's DOM and scripts at once. A page already let go of has nothing to free.
    func freeContentOfReleasedPage() {
        guard let web, !isAdopted, web.url != nil else { return }
        web.stopLoading()
        web.loadHTMLString("", baseURL: nil)
    }
}

extension WebSectionView {

    /// Construct a retained, configured live webview for a spec — the
    /// cacheable unit for the LiveWidgetBackends pattern (subtask T-005.7).
    ///
    /// This builds the SAME webview `makeNSView` would (isolation script,
    /// optional signal seam, persistent data store keyed by
    /// `spec.dataStoreKey`, navigation/UI delegates) but hands back a
    /// `WebSectionLiveView` that retains the Coordinator alongside it, so a
    /// cache can hold the result and reuse the underlying `WKWebView`
    /// across tab switches without reloading the page or dropping the
    /// login session.
    @MainActor
    public static func makeLiveView(
        spec: WebSectionSpec,
        onSignal: ((WebSectionSignal) -> Void)? = nil,
        onOpenLink: ((URL) -> Void)? = nil
    ) -> WebSectionLiveView {
        let coordinator = Coordinator(selector: spec.selector, onSignal: onSignal)
        let webView = buildWebView(spec: spec, onSignal: onSignal, coordinator: coordinator)
        let live = WebSectionLiveView(
            webView: webView, coordinator: coordinator, isPersistent: !spec.ephemeral, dataStoreKey: spec.dataStoreKey)
        live.homeURL = spec.url
        return live
    }

    /// Wraps a web view WebKit already created (a `window.open` popup) in a live view, without loading anything:
    /// WebKit loads the popup's own request. Runs the same script and handler installation as `makeLiveView(spec:)`,
    /// so it must be called before `createWebViewWith` returns and the first load starts.
    @MainActor
    public static func makeLiveView(
        adopting webView: WKWebView,
        spec: WebSectionSpec,
        onSignal: ((WebSectionSignal) -> Void)? = nil
    ) -> WebSectionLiveView {
        let coordinator = Coordinator(selector: spec.selector, onSignal: onSignal)
        installScripts(
            into: webView.configuration.userContentController,
            spec: spec,
            onSignal: onSignal,
            coordinator: coordinator
        )
        webView.navigationDelegate = coordinator
        webView.uiDelegate = coordinator
        if let overscroll = webView as? OverscrollPassthroughWebView {
            coordinator.overscrollProxy = OverscrollInstaller.wireProxy(
                webView: overscroll,
                controller: webView.configuration.userContentController
            )
        }
        return WebSectionLiveView(
            webView: webView, coordinator: coordinator, isPersistent: !spec.ephemeral, dataStoreKey: spec.dataStoreKey)
    }
}

/// Embeds an externally-owned, cached `WebSectionLiveView` as a SwiftUI
/// view without taking ownership of its lifecycle.
///
/// Unlike `WebSectionView` (which builds a fresh `WKWebView` per
/// `makeNSView`), this view adopts a `WKWebView` that lives in a
/// LiveWidgetBackends-style cache. SwiftUI may tear this wrapper down and
/// remount it freely (tab switch, layout change); the underlying
/// `_CachedWebViewRepresentable` puts the SAME cached webview into its own
/// container each time (`CachedWebViewContainer`), so the page is never reloaded and the session/scroll/SPA state is
/// preserved. Cleanup (detaching delegates, dropping the cache entry) is
/// the cache owner's job — see `WebSectionLiveView.teardown()`.
///
/// Overlays (lanky-pine.3 / AC10, AC11):
///   - While `live.status == .loading`: the glass logo loader (`LoadingIndicator`)
///     is centered over the webview.
///   - While `live.status == .failed(let desc)`: an error view with a
///     heading, the failure description, and a **Retry** button that calls
///     `live.reload()` (which resets status to `.loading` on the next
///     `didStartProvisionalNavigation` callback).
@MainActor
public struct CachedWebSectionView: View {

    /// The retained, configured live webview pulled from the cache.
    public let live: WebSectionLiveView

    public init(live: WebSectionLiveView) {
        self.live = live
    }

    /// This tab's visibility, threaded from the app chassis (`Work42View`). The
    /// overlay stays up while the view is not visible so a page that finishes
    /// loading while hidden is never revealed unpainted (blank); it lifts once
    /// the content has painted AND the view is on screen.
    @Environment(\.widgetIsVisible) private var isVisible

    public var body: some View {
        _CachedWebViewRepresentable(live: live)
            // The web view on screen must be the live view the host hands over: that is the one its Refresh, Stop
            // and address bar drive. Without this identity the representable keeps the first NSView it made, so a
            // host that rebuilds a cached view for the same tab leaves the old one showing and the new one never
            // gets a window (and a view without a window holds every load back).
            .id(ObjectIdentifier(live))
            .overlay {
                if case .failed(let description) = live.status {
                    errorOverlay(description: description)
                } else if live.isUnresponsive, case .loaded = live.status {
                    unresponsiveOverlay
                } else if live.isStalled, case .loading = live.status {
                    stalledOverlay
                } else if shouldShowLoadingOverlay {
                    loadingOverlay
                } else {
                    EmptyView()
                }
            }
            // The sign-in import banner: every persistent web view showing a web page, until an import succeeds or
            // the user opts out. Ephemeral views (artifacts, previews) never show it. The state is shared, so hiding
            // it is immediate everywhere.
            #if canImport(AppKit)
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsImportBanner {
                    ImportBannerView(state: .shared).padding(DT.s8)
                }
            }
            #endif
    }

    #if canImport(AppKit)
    private var showsImportBanner: Bool {
        guard live.isPersistent, !ImportBannerState.shared.resolved, !ImportBannerState.shared.browsers.isEmpty,
              let scheme = live.webView.url?.scheme?.lowercased() else { return false }
        return scheme == "http" || scheme == "https"
    }
    #endif

    /// Keep the loading overlay up until the page has genuinely painted its
    /// content AND this view is visible — so it reads as "ready" exactly when
    /// real content is on screen, never revealing an unpainted (blank) webview.
    /// Bounded fallback: a page that reached `.loaded` (didFinish) but never
    /// posted `contentReady` still lifts the overlay once visible, so a
    /// quiet/edge page is not stuck spinning; requiring visibility means the
    /// hidden→visible repaint nudge has already fired, so this never reveals a
    /// blank surface.
    private var shouldShowLoadingOverlay: Bool {
        if live.hasPaintedContent && isVisible { return false }
        if case .loaded = live.status, isVisible { return false }
        return true
    }

    // MARK: - Loading overlay (AC10)

    @ViewBuilder
    private var loadingOverlay: some View {
        ZStack {
            // Semi-transparent background so the webview (which may be
            // partially rendered) doesn't show through distractingly.
            Color.platformWindowBackground.opacity(0.85)
            // The glass logo loader: the animated 42 mark on the design system's Liquid Glass capsule
            // (not a generic spinner), the same indicator every web-based surface uses. It says what is
            // loading, so a slow page reads as slow and not as stuck.
            LoadingIndicator(label: loadingLabel)
        }
    }

    /// "Loading github.com…": the address being shown, or the one requested while the view still has none.
    private var loadingLabel: String {
        Self.loadingLabel(forHost: live.webView.url?.host ?? live.coordinator.navState.intended?.url?.host)
    }

    static func loadingLabel(forHost host: String?) -> String {
        host.map { "Loading \($0)…" } ?? "Loading…"
    }

    // MARK: - Unresponsive notice

    @ViewBuilder
    private var unresponsiveOverlay: some View {
        ZStack {
            Color.platformWindowBackground.opacity(0.92)
            VStack(spacing: 14) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 30, weight: .light))
                    .foregroundStyle(.secondary)

                Text("This page isn't responding")
                    .font(.system(size: 14, weight: .semibold))

                Text("Retry reloads the page; anything on it you haven't saved will be lost. Or keep waiting.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)

                HStack(spacing: 10) {
                    Button {
                        live.dismissUnresponsiveNotice()
                    } label: {
                        Text("Keep waiting")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(.quaternary, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        live.retry()
                    } label: {
                        Text("Retry")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 20)
                            .padding(.vertical, 7)
                            .background(DT.systemAccent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
        }
    }

    // MARK: - Stall notice

    @ViewBuilder
    private var stalledOverlay: some View {
        ZStack {
            Color.platformWindowBackground.opacity(0.92)
            VStack(spacing: 14) {
                LoadingIndicator(label: loadingLabel)

                Text("This page is taking too long")
                    .font(.system(size: 14, weight: .semibold))

                Text("It hasn't finished loading. You can try again or keep waiting.")
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)

                HStack(spacing: 10) {
                    Button {
                        live.keepWaiting()
                    } label: {
                        Text("Keep waiting")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 16)
                            .padding(.vertical, 7)
                            .background(.quaternary, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        live.retry()
                    } label: {
                        Text("Retry")
                            .font(.system(size: 13, weight: .medium))
                            .padding(.horizontal, 20)
                            .padding(.vertical, 7)
                            .background(DT.systemAccent, in: Capsule())
                            .foregroundStyle(.white)
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(24)
        }
    }

    // MARK: - Error overlay (AC11)

    @ViewBuilder
    private func errorOverlay(description: String) -> some View {
        ZStack {
            Color.platformWindowBackground
            VStack(spacing: 16) {
                Image(systemName: "wifi.slash")
                    .font(.system(size: 32, weight: .light))
                    .foregroundStyle(.secondary)

                Text("Page failed to load")
                    .font(.system(size: 14, weight: .semibold))

                Text(description)
                    .font(.system(size: 12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 320)

                Button {
                    live.retry()
                } label: {
                    Text("Retry")
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 20)
                        .padding(.vertical, 7)
                        .background(DT.systemAccent, in: Capsule())
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
            }
            .padding(24)
        }
    }
}

// MARK: - One mount of a cached web view

/// What `_CachedWebViewRepresentable` hands to SwiftUI: one container per mount, with the shared cached
/// `WKWebView` inside it. SwiftUI can mount the same cached view a second time before it has torn the first mount
/// down (the QA log showed 34 ms between the two), and a web view has one superview: if the representable returned
/// the web view itself, the older mount's teardown removed it from the newer, visible one and left that tile empty,
/// with a held first load that never started. With a container per mount the newest mount adopts the web view, and
/// an older mount can only release it while it is still the one holding it.
#if canImport(AppKit)
@MainActor
final class CachedWebViewContainer: NSView {
    /// The page's web view while the page lives; nil once `letGoOfWebView()` ran (the page was torn down).
    private(set) var webView: WKWebView!

    private static let log = Logger(subsystem: "com.work42.browser", category: "host")
    private let mountedAt = Date()
    private var timeline: Task<Void, Never>?
    /// The live view this is a mount of, so a dismantled mount can hand the web view on.
    weak var live: WebSectionLiveView?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    /// Told when the window's occlusion changes (covered, minimised, display asleep): the page on screen is then not on screen.
    private var occlusionObserver: NSObjectProtocol?

    isolated deinit {
        timeline?.cancel()
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
    }

    /// Where this container sits: window state, frame, and the superview chain with each view's size.
    var placement: String {
        var chain: [String] = []
        var next: NSView? = superview
        while let view = next, chain.count < 12 {
            let size = "\(Int(view.frame.width))x\(Int(view.frame.height))"
            chain.append("\(String(describing: type(of: view)).prefix(60))(\(size)\(view.isHidden ? ",hidden" : ""))")
            next = view.superview
        }
        let windowState = window.map { "window(visible=\($0.isVisible),key=\($0.isKeyWindow),occluded=\(!$0.occlusionState.contains(.visible)))" }
            ?? "no window"
        return "\(windowState) frame=\(Int(frame.width))x\(Int(frame.height)) app.active=\(NSApp.isActive) "
            + "superviews=\(chain.isEmpty ? "none" : chain.joined(separator: " > "))"
    }

    func elapsed() -> String { String(format: "%.2fs", Date().timeIntervalSince(mountedAt)) }

    /// While this container has no window, log where it is at growing intervals, so a mount that SwiftUI never
    /// attaches (or attaches late) shows what its ancestors looked like meanwhile. Stops at the window.
    func startPlacementTimeline(label: String) {
        timeline?.cancel()
        guard window == nil else { return }
        timeline = Task { @MainActor [weak self] in
            for delay in [0.25, 0.25, 0.5, 1, 2, 4, 8, 16] as [Double] {
                try? await Task.sleep(for: .seconds(delay))
                guard let self, !Task.isCancelled else { return }
                if self.window != nil { return }
                Self.log.notice("""
                    unattached \(self.elapsed(), privacy: .public) after \(label, privacy: .public): \
                    \(self.placement, privacy: .public)
                    """)
            }
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Self.log.notice("""
            container \(self.window == nil ? "left its window" : "got a window", privacy: .public) \
            \(self.elapsed(), privacy: .public) after it was made: \(self.placement, privacy: .public)
            """)
        if window != nil { timeline?.cancel() }
        observeOcclusion()
        reportWindow()
    }

    override func viewDidHide() {
        super.viewDidHide()
        reportWindow()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        reportWindow()
    }

    private func observeOcclusion() {
        if let occlusionObserver { NotificationCenter.default.removeObserver(occlusionObserver) }
        occlusionObserver = nil
        guard let window else { return }
        occlusionObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.reportWindow() }
        }
    }

    /// In a window that shows: not covered or minimised, and neither this container nor an ancestor hidden.
    private var isOnScreen: Bool {
        guard let window else { return false }
        // A window a test never shows is never "visible" to the window server; tests that load pages in one say so here.
        return Self.isShown(window) && !isHiddenOrHasHiddenAncestor
    }

    /// Whether `window` shows (not covered, not minimised). The one answer for every container and for `ReleasedPagePlaceholder`'s probe.
    static func isShown(_ window: NSWindow) -> Bool {
        if treatsWindowsAsShown { return !coveredWindows.contains(ObjectIdentifier(window)) }
        return window.occlusionState.contains(.visible)
    }

    /// For tests only: count any window as shown.
    static var treatsWindowsAsShown = false

    /// For tests only: windows that count as covered even while `treatsWindowsAsShown` is set, so a test can cover its own window
    /// without flipping the global flag another test in the same process is relying on.
    static var coveredWindows: Set<ObjectIdentifier> = []

    /// Tells the live view when this container enters or leaves a window, once per change: `WebViewIdleReaper` gives up a page no
    /// window has shown for two minutes.
    private var reportedInWindow = false

    private func reportWindow() {
        let inWindow = isOnScreen
        guard inWindow != reportedInWindow else { return }
        reportedInWindow = inWindow
        live?.containerWindowChanged(inWindow: inWindow)
    }

    override func layout() {
        super.layout()
        if let webView, webView.superview === self, webView.frame != bounds { webView.frame = bounds }
    }

    /// Take the web view into this container, from wherever it is. The newest mount wins.
    func adopt() {
        guard let webView, webView.superview !== self else { return }
        webView.removeFromSuperview()
        webView.frame = bounds
        webView.autoresizingMask = [.width, .height]
        addSubview(webView)
    }

    /// Take the web view back only when nothing holds it (an older mount took it out when it went away); a web
    /// view that lives in another mount stays there.
    func reclaimIfOrphaned() {
        guard let webView, webView.superview == nil else { return }
        adopt()
    }

    /// This mount is going away: let the web view go only if this container is the one holding it.
    func relinquish() {
        guard let webView, webView.superview === self else { return }
        webView.removeFromSuperview()
    }

    /// The page was torn down: this container, which a stale SwiftUI tree may keep for a long time, no longer holds its web view.
    func letGoOfWebView() {
        if webView?.superview === self { webView.removeFromSuperview() }
        webView = nil
    }
}

#else
@MainActor
final class CachedWebViewContainer: UIView {
    /// The page's web view while the page lives; nil once `letGoOfWebView()` ran (the page was torn down).
    private(set) var webView: WKWebView!
    private let mountedAt = Date()
    /// The live view this is a mount of, so a dismantled mount can hand the web view on.
    weak var live: WebSectionLiveView?

    init(webView: WKWebView) {
        self.webView = webView
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }

    var placement: String { "frame=\(Int(frame.width))x\(Int(frame.height)) window=\(window != nil)" }
    func elapsed() -> String { String(format: "%.2fs", Date().timeIntervalSince(mountedAt)) }
    func startPlacementTimeline(label: String) {}

    /// Tells the live view when this container enters or leaves a window, once per change (see the macOS container).
    private var reportedInWindow = false

    override func didMoveToWindow() {
        super.didMoveToWindow()
        let inWindow = window != nil
        guard inWindow != reportedInWindow else { return }
        reportedInWindow = inWindow
        live?.containerWindowChanged(inWindow: inWindow)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let webView, webView.superview === self, webView.frame != bounds { webView.frame = bounds }
    }

    func adopt() {
        guard let webView, webView.superview !== self else { return }
        webView.removeFromSuperview()
        webView.frame = bounds
        webView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(webView)
    }

    func reclaimIfOrphaned() {
        guard let webView, webView.superview == nil else { return }
        adopt()
    }

    func relinquish() {
        guard let webView, webView.superview === self else { return }
        webView.removeFromSuperview()
    }

    /// The page was torn down: this container no longer holds its web view.
    func letGoOfWebView() {
        if webView?.superview === self { webView.removeFromSuperview() }
        webView = nil
    }
}
#endif

// MARK: - Private representable

/// The thin `NSViewRepresentable` that adopts the cached `WKWebView`.
/// Kept private so callers always go through `CachedWebSectionView` (which
/// owns the loading/error overlay layer).
@MainActor
private struct _CachedWebViewRepresentable: PlatformViewRepresentable {
    let live: WebSectionLiveView

    func makeCoordinator() -> Coordinator { Coordinator() }

    #if canImport(AppKit)
    func makeNSView(context: Context) -> CachedWebViewContainer { makeContainer(context: context) }
    func updateNSView(_ container: CachedWebViewContainer, context: Context) { updateContainer(container, context: context) }
    static func dismantleNSView(_ container: CachedWebViewContainer, coordinator: Coordinator) {
        dismantleContainer(container, coordinator: coordinator)
    }
    #else
    func makeUIView(context: Context) -> CachedWebViewContainer { makeContainer(context: context) }
    func updateUIView(_ container: CachedWebViewContainer, context: Context) { updateContainer(container, context: context) }
    static func dismantleUIView(_ container: CachedWebViewContainer, coordinator: Coordinator) {
        dismantleContainer(container, coordinator: coordinator)
    }
    #endif

    private func makeContainer(context: Context) -> CachedWebViewContainer {
        // Every time a view is hosted again (the Home page re-mounts its widgets when you come back to it) the page
        // is checked and repainted. Once on the next turn, and once more when the layout has settled.
        let live = live
        let container = CachedWebViewContainer(webView: live.webView)
        container.live = live
        live.mountMade(container)
        container.adopt()
        let described = (live.webView as? OverscrollPassthroughWebView)?.hierarchyDescription ?? "n/a"
        Logger(subsystem: "com.work42.browser", category: "host")
            .notice("mounted (visible=\(context.environment.widgetIsVisible, privacy: .public)): \(described, privacy: .public)")
        container.startPlacementTimeline(label: "mount")
        DispatchQueue.main.async { live.pageReturned("hosted") }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { live.pageReturned("hosted, settled") }
        return container
    }

    private static func dismantleContainer(_ container: CachedWebViewContainer, coordinator: Coordinator) {
        Logger(subsystem: "com.work42.browser", category: "host")
            .notice("dismantled \(container.elapsed(), privacy: .public) after it was made: \(container.placement, privacy: .public)")
        container.relinquish()
        container.live?.mountDismantled(container)
    }

    private func updateContainer(_ container: CachedWebViewContainer, context: Context) {
        // SwiftUI can mount the same cached view a second time before it tears the first mount down, and the
        // older mount's teardown must not take the page out of the newer one. If it did, this mount is empty:
        // take the web view back.
        container.reclaimIfOrphaned()
        if container.window == nil { container.startPlacementTimeline(label: "update") }
        // The cached webview owns its own state (URL, session, scroll); URL
        // changes are handled by rebuilding the cache entry under a new key,
        // not by reloading in place — so this stays a no-op for that.
        //
        // The one thing it DOES do: thread this tab's visibility to the live view, which repaints natively and
        // runs its single bounded responsiveness probe on a hidden→visible edge. Deferred a turn because this is
        // a view update and the live view's state is observable.
        let isVisible = context.environment.widgetIsVisible
        guard context.coordinator.wasVisible != isVisible else { return }
        context.coordinator.wasVisible = isVisible
        let live = live
        DispatchQueue.main.async { live.visibilityChanged(isVisible) }
    }

    @MainActor
    final class Coordinator {
        /// Last visibility reported to the live view from this representable; nil until the first update.
        var wasVisible: Bool?
    }
}

#if canImport(AppKit)
extension Color {
    static var platformWindowBackground: Color { Color(nsColor: .windowBackgroundColor) }
}
#else
extension Notification.Name {
    /// Posted by the macOS sign-in import; never posted on iPadOS (there is no browser-profile import).
    static let work42BrowserCookiesImported = Notification.Name("work42BrowserCookiesImported")
}
extension Color {
    static var platformWindowBackground: Color { Color(uiColor: .systemBackground) }
}
#endif
