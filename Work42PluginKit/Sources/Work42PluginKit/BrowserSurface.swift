// BrowserSurface.swift — the SDK's browser base component, rebuilt on the
// shared Work42UI browser base (browser-widgets-not-extending-from-browser.2,
// AC2 + AC4) and extended with the widget-facing hook API (.3, AC3 + AC5).
//
// Previously this file contained a parallel chrome implementation
// (`BrowserSurfaceChromeRow`) and a minimal model that duplicated the app's
// `BrowserWidgetModel`. That parallel code is now deleted; `BrowserSurface`
// composes the shared base directly — the same `BrowserWidgetModel` +
// `BrowserChromeRow` + `BrowserFindBar` (+ `BrowserTabBar` when >1 tab) over
// `CachedWebSectionView` that the app's `BrowserActiveTab` uses.
//
// ## Key design points
//
//   - `BrowserSurfaceCache` holds two caches side-by-side:
//       * Model cache:    `cacheKey → BrowserWidgetModel`
//       * Live-view cache:`"<cacheKey>:<tabID>" → WebSectionLiveView`
//     `teardown(key: cacheKey)` releases both the model and all per-tab
//     live views whose key starts with `"<cacheKey>:"`.
//
//   - `BrowserSurfaceState` keeps only the provider-resolution phase states
//     (`resolving` / `failed(message)` / `ready`) and the `retryNonce` for
//     the Retry button.  The `urlDraft` field is gone — `BrowserWidgetModel`
//     owns the URL state now.  The non-generic `@Observable` class held via
//     `@State` avoids the Swift 6.3 release-inliner crash and dead-click
//     classes documented in the repo.
//
//   - `BrowserSurface` exposes the model's hook API two ways (.3):
//
//       (a) `configure: ((BrowserWidgetModel) -> Void)?` — an optional
//           closure on init. Invoked EXACTLY ONCE with the surface's model
//           when it becomes live:
//             • On new model creation: right after model seeding in
//               `resolveIfNeeded()`.
//             • On cache-hit, first mount of a new `BrowserSurface` value:
//               on the first `.task` execution for this view instance.
//           "Once" is guarded by `BrowserSurfaceState.configureInvoked`
//           which persists within a view mount but resets on true
//           unmount+remount (new `BrowserSurface` value, new `@State`).
//           This means a full widget-deactivate+reactivate cycle calls
//           configure again on the cache-hit path — intentional, since the
//           widget may need to re-wire its intent closures.
//
//           Use configure to: wire `model.onNewTab` / `model.onTabClosed`,
//           stash the model reference for use in intents, etc.
//
//       (b) `BrowserSurface.model(forKey:)` — a public static accessor
//           backed by `BrowserSurfaceCache.shared`. Returns nil when the
//           surface has not yet resolved. Use from a widget's declared
//           intent `perform` closure to drive `openTab` / `closeTab` /
//           `setURL` / find / zoom from outside the view.
//
//   - Default hook wiring (set before `configure:` runs, overrideable):
//       • `model.onNewTab`: opens an empty tab (`openTab(title:"New Tab")`).
//       • `model.onTabClosed`: composed — cache-release fires FIRST, then
//         whatever `configure` placed on `model.onTabClosed`. This guarantees
//         the per-tab live-view slot is always freed regardless of what the
//         widget's configure closure does.
//
//   - `BrowserSurfaceReady` always renders the chrome row when a tab is
//     active. When the active tab has no URL yet (empty tab, opened via
//     `model.openTab(url: nil, ...)`), it renders a "New Tab" placeholder
//     instead of the webview. Typing a URL in the capsule and pressing
//     Return calls `model.navigateToDraft()` (wired in `BrowserChromeRow`),
//     which calls `model.updateTab(activeTabId, url:)` — pinning the URL
//     onto the tab — and triggers a re-render that builds the live view.
//
//   - `BrowserSurfaceReady` holds `@ObservedObject var model` so
//     tab-count changes reliably re-render through AnyView-erased widget
//     boundaries (same dual @Observable+ObservableObject pattern the app uses).
//
//   - The provider-resolution short-circuit (AC4): a cache hit on the model
//     immediately renders `BrowserSurfaceReady` without re-running the provider
//     or flashing the spinner — identical to the old live-view cache-hit path.
//
// ## Tab bar
//
//   The tab bar is rendered by `BrowserChromeRow` (via `BrowserTabBar`) when
//   `model.showsTabBar` is true (tabs.count > 1). This comes free from the
//   shared base — no extra code in BrowserSurface.
//
// ## SDK version (AC5)
//
//   Adding the `configure:` parameter to `BrowserSurface.init` changes the
//   init's mangled Swift symbol from
//   `BrowserSurface.init(spec:cacheKey:)` to
//   `BrowserSurface.init(spec:cacheKey:configure:)`. A widget dylib built
//   against SDK v2 references the OLD mangled symbol; `dlopen(RTLD_NOW)` on
//   the new framework will fail with "symbol not found", which the loader
//   catches and surfaces as a fail-loud error card (never a crash). The ABI
//   version is bumped from 2 to 3 in Work42PluginKit.swift so `widget.yaml`
//   staleness detection and the version-mismatch card name the correct target
//   version.
//
// The public `BrowserSurfaceSpec` API (source .url/.provider, selector,
// dataStoreKey, title, icon) is unchanged.
//
// The `BrowserSurfaceChromeRow` struct and the `urlDraft` property of
// `BrowserSurfaceState` are deleted in the .2 commit.
//
// ## Usage example (.3 hook API)
//
// ```swift
// func makeView(services: SessionServices) -> AnyView {
//     AnyView(BrowserSurface(
//         spec: BrowserSurfaceSpec(
//             url: jiraURL,
//             selector: "[data-vc=\"issue-body-container\"]",
//             dataStoreKey: "jira",
//             title: "Jira"
//         ),
//         cacheKey: id,
//         configure: { model in
//             // Wire onNewTab to open Jira's "New Issue" URL.
//             model.onNewTab = { [weak model] in
//                 model?.openTab(url: newIssueURL, title: "New Issue")
//             }
//             // Stash model for intents.
//             self.browserModel = model
//         }
//     ))
// }
//
// // In a declared intent:
// func perform() async throws -> some IntentResult {
//     BrowserSurface.model(forKey: id, scope: services?.sessionId ?? "home")?.openTab(url: url, title: "…")
//     return .result()
// }
// ```

import Combine
import Observation
import SwiftUI
import WebKit
import Work42UI

// MARK: - BrowserSurfaceSpec

/// Spec-shaped input for one browser surface. Mirrors `WebSectionSpec`'s
/// vocabulary (url / selector / dataStoreKey / title — see
/// docs/web-section.md) but allows the URL to be *produced by widget
/// code* asynchronously, because an agent-built widget often has to
/// compute its target (e.g. read a ticket id via `services.shell`) before
/// it can browse there.
public struct BrowserSurfaceSpec {

    /// Where the page URL comes from.
    public enum Source {
        /// A static URL, known at spec-construction time.
        case url(URL)
        /// Widget-supplied async producer. Runs ONCE per surface identity
        /// (the resolved model is cached under `cacheKey`); a thrown
        /// error renders a fail-loud error card with Retry — never a
        /// silent blank surface.
        case provider(@Sendable () async throws -> URL)
    }

    public var source: Source

    /// Optional CSS selector to isolate and pin to fill the surface;
    /// empty string = show the whole page. Same semantics as
    /// `WebSectionSpec.selector` (auth-gated selectors like GitHub's
    /// `.logged-in .application-main` work unchanged).
    public var selector: String

    /// Identity of the persistent login store
    /// (`WebSectionSpec.dataStoreKey`): authenticate once per key, survive
    /// restarts; distinct keys isolate distinct web apps.
    public var dataStoreKey: String

    /// Human-facing label shown in the chrome row.
    public var title: String?

    /// SF Symbol for the chrome row's leading icon.
    public var icon: String

    public init(
        source: Source,
        selector: String = "",
        dataStoreKey: String,
        title: String? = nil,
        icon: String = "globe"
    ) {
        self.source = source
        self.selector = selector
        self.dataStoreKey = dataStoreKey
        self.title = title
        self.icon = icon
    }

    /// Convenience for the static-URL case.
    public init(
        url: URL,
        selector: String = "",
        dataStoreKey: String,
        title: String? = nil,
        icon: String = "globe"
    ) {
        self.init(
            source: .url(url),
            selector: selector,
            dataStoreKey: dataStoreKey,
            title: title,
            icon: icon
        )
    }
}

// MARK: - BrowserSurfaceDeclaration

/// What a browser-backed widget says about its surface, separately from drawing it (WOR-644).
///
/// A widget declares its `BrowserSurface` once, here, and its `body` builds the view from the declaration
/// (`BrowserSurface(declaration)`). The host can then read the widget's tabs without the widget being on screen: a device that
/// opens a tab the Mac never showed gets the widget's data, because the host builds the model from the declaration
/// (`BrowserSurface.resolveHeadless`) and no view is needed. See `Work42BrowserBacked`.
public struct BrowserSurfaceDeclaration {
    public var spec: BrowserSurfaceSpec
    /// Identity of the cached model and live views, as for `BrowserSurface`: the widget's `id`.
    public var cacheKey: String
    /// Called once with the model when it is built, wherever it is built (a mounted surface or the host's headless resolve).
    public var configure: ((BrowserWidgetModel) -> Void)?

    /// Declares a surface (SDK 3.1.0). Drive its tabs with `services.browser`; there is nothing to configure.
    public init(spec: BrowserSurfaceSpec, cacheKey: String) {
        self.spec = spec
        self.cacheKey = cacheKey
        self.configure = nil
    }

    @available(*, deprecated, message: "Use BrowserSurfaceDeclaration(spec:cacheKey:) and drive the tabs with try await services.browser.setTabs(tabs). services.browser is already scoped to this widget; BrowserWidgetModel is no longer public API for plugins.")
    public init(spec: BrowserSurfaceSpec, cacheKey: String, configure: ((BrowserWidgetModel) -> Void)? = nil) {
        self.spec = spec
        self.cacheKey = cacheKey
        self.configure = configure
    }
}

// MARK: - BrowserSurfaceCache

/// Process-wide cache of `BrowserWidgetModel` instances and their per-tab
/// `WebSectionLiveView` slots, keyed by surface identity (the widget's
/// `cacheKey`).
///
/// Two caches side-by-side:
///   * **Model cache**: `cacheKey → BrowserWidgetModel`
///   * **Live-view cache**: `"<cacheKey>:<tabID>" → WebSectionLiveView`
///
/// Ownership: entries live until explicitly torn down. A widget releases
/// its entry in `deactivate()` via `teardown(key:)`; the loader may call
/// `teardownAll(withPrefix:)` when a session closes.
///
/// `teardown(key: cacheKey)` releases the model for that surface AND all
/// live views whose key starts with `"<cacheKey>:"`.
///
/// ## @Observable (AC7)
///
/// `BrowserSurfaceCache` is `@Observable` so host-side SwiftUI views that read
/// `existingModel(forKey:)` inside their `body` (or from closures called
/// during `body`) establish an observation dependency on `models`. When a
/// `BrowserSurface` resolves its URL and inserts its model into the cache,
/// that observation fires — re-rendering the host's chrome closure so it can
/// switch from the generic title header to the browser chrome header without
/// polling. This is the "model appeared" re-render mechanism for AC7.
@Observable
@MainActor
public final class BrowserSurfaceCache {

    public static let shared = BrowserSurfaceCache()

    // MARK: - Storage

    /// Model cache: surface cacheKey → BrowserWidgetModel.
    private var models: [String: BrowserWidgetModel] = [:]

    /// Live-view cache: "<cacheKey>:<tabID>" → WebSectionLiveView.
    /// Callers pass the full per-tab key when building or retrieving a live view.
    private var liveViews: [String: WebSectionLiveView] = [:]

    /// Where each page `WebViewIdleReaper` gave up was, by the same per-tab key: the next page built there opens at that address.
    @ObservationIgnored private var resumeURLs: [String: URL] = [:]

    /// The app uses `shared`. Internal so tests that wipe a whole cache (`teardownAll(withPrefix: "")`) wipe one of their own,
    /// never the process-wide one another suite is reading at the same time (WOR-914).
    init() {}

    // MARK: - Headless models (WOR-644)

    /// How many `BrowserSurface` views are mounted on each (scoped) key: a model the host built without a view is the host's to
    /// let go of only while none is.
    private var mountCounts: [String: Int] = [:]
    /// Keys whose model the host built headless (`BrowserSurface.resolveHeadless`) and no widget lifecycle owns.
    private var headlessKeys: Set<String> = []
    /// Headless resolutions under way, so two readers of one widget share one provider run.
    private var headlessRuns: [String: Task<Void, Never>] = [:]

    func mounted(_ key: String) { mountCounts[key, default: 0] += 1 }

    func unmounted(_ key: String) {
        guard let count = mountCounts[key] else { return }
        if count <= 1 { mountCounts[key] = nil } else { mountCounts[key] = count - 1 }
    }

    func mountCount(forKey key: String) -> Int { mountCounts[key] ?? 0 }

    func markHeadless(_ key: String) { headlessKeys.insert(key) }

    func isHeadless(_ key: String) -> Bool { headlessKeys.contains(key) }

    func headlessRun(forKey key: String) -> Task<Void, Never>? { headlessRuns[key] }

    func setHeadlessRun(_ run: Task<Void, Never>?, forKey key: String) { headlessRuns[key] = run }

    /// Lets go of a model the host built headless, unless a view is showing it now. A model a widget's own lifecycle built is
    /// left to that lifecycle.
    func releaseHeadless(scopedKey key: String) {
        guard headlessKeys.contains(key), mountCount(forKey: key) == 0 else { return }
        headlessKeys.remove(key)
        tearDown(scopedKey: key)
    }

    // MARK: - Session scope

    /// Set by the host around a widget instance's `activate`/`deactivate`, so a widget's own
    /// `teardown(key: id)` reaches the entries of ITS session only. Nil everywhere else.
    public var scope: String?

    /// The namespace of a key with no session scope. A view with no scope never uses it (it gets a key of its own, see
    /// `isolatedScope(environment:isolationID:)`), so nothing is ever cached under it and a lookup there finds nothing.
    static let unscopedNamespace = "unscoped"

    /// The cache key a surface in `scope` uses for `key` (`"<scope>/<key>"`). With no scope the key is placed in a namespace nothing
    /// populates, never left bare: an instance is always its session's own (WOR-794, AC18).
    public static func scopedKey(_ key: String, scope: String?) -> String {
        "\(scope ?? unscopedNamespace)/\(key)"
    }

    /// The cache key of an instance: its session, its widget and, for a personal widget, its device (WOR-794).
    public static func scopedKey(for instance: InstanceKey) -> String { instance.cacheKey }

    /// The scope a mounted surface caches under. The environment's session scope when the host gave one; otherwise a scope that belongs
    /// to this one view (`isolated` is true), so a surface rendered outside a host never meets another surface's pages, tabs or history.
    static func effectiveScope(environment: String?, isolationID: String) -> (scope: String, isolated: Bool) {
        if let environment, !environment.isEmpty { return (environment, false) }
        return ("\(unscopedNamespace)-\(isolationID)", true)
    }

    // MARK: - Internal model cache

    /// Return the cached model for `key`, or nil when none was built yet.
    /// Used by `BrowserSurface` to short-circuit provider re-resolution on
    /// remounts (AC4: a cache hit never re-runs the provider).
    ///
    /// Also exposed via `BrowserSurface.model(forKey:)` for widget-intent
    /// code that drives tabs/URL/find/zoom outside the view.
    func existingModel(forKey key: String) -> BrowserWidgetModel? {
        models[key]
    }

    /// Return the cached model for `key`, creating one via `building` on first use.
    func model(forKey key: String, building: () -> BrowserWidgetModel) -> BrowserWidgetModel {
        if let m = models[key] { return m }
        let m = building()
        models[key] = m
        return m
    }

    // MARK: - Live-view cache (public)

    /// The cached live view for `key`, or nil when none was built yet.
    ///
    /// With the per-tab key scheme (`"<cacheKey>:<tabID>"`), pass the full
    /// per-tab key. Passing a bare `cacheKey` returns nil after the migration
    /// to per-tab keys — use `existingModel(forKey:)` to check surface resolution.
    public func existing(forKey key: String) -> WebSectionLiveView? {
        liveViews[key]
    }

    /// Return the cached live view for `key`, building (and caching) one from
    /// `spec` on first use. With the per-tab key scheme, pass the full
    /// `"<cacheKey>:<tabID>"` key.
    public func liveView(forKey key: String, building spec: WebSectionSpec) -> WebSectionLiveView {
        // Never hand back a view that was torn down: its delegates are detached, so it could not report a load.
        if let live = liveViews[key], !live.isTornDown { return live }
        // A page `WebViewIdleReaper` gave up for being unseen comes back at the address it was on.
        var built = spec
        if let url = resumeURLs.removeValue(forKey: key) { built.url = url }
        let live = WebSectionView.makeLiveView(spec: built)
        live.onIdleUnload = { [weak self] live in self?.giveUp(live, forKey: key) }
        liveViews[key] = live
        WebViewIdleReaper.shared.setLabel(key, for: live)
        return live
    }

    /// The page at `key` if it exists, for a read that must not count as use or build anything (a view's `body`).
    func peekLiveView(forKey key: String) -> WebSectionLiveView? {
        existingLiveView(forKey: key)
    }

    /// The page something is driving without a window (an agent or device action, a stream): the cached one, or, if it was given
    /// up for being unseen, a new one at the address it was on, with its first load started at once. The page counts as in use for
    /// another `WebViewIdleReaper.idleLimit`.
    public func drivenLiveView(forKey key: String, building spec: WebSectionSpec) -> WebSectionLiveView? {
        drivenLiveView(forKey: key, building: spec, by: "unknown")
    }

    /// `drivenLiveView(forKey:building:)`, naming the driver for telemetry (`agent`, `device`, `stream`, `user`, `surface`…).
    public func drivenLiveView(forKey key: String, building spec: WebSectionSpec, by driver: String) -> WebSectionLiveView? {
        // The person's own action starts the automatic retries over.
        if driver == "user" { governors[key] = nil }
        return WebViewIdleReaper.shared.driven(existingLiveView(forKey: key), by: driver) { liveView(forKey: key, building: spec) }
    }

    /// The automatic-retry budget of each page (by per-tab key), see `WebSectionRemountGovernor`.
    @ObservationIgnored private var governors: [String: WebSectionRemountGovernor] = [:]
    @ObservationIgnored private var retryTasks: [String: Task<Void, Never>] = [:]

    /// How many automatic attempts the page at `key` has used since it last loaded or the person acted (for tests).
    func remountAttempts(forKey key: String) -> Int { governors[key]?.attempts ?? 0 }

    /// The tile of the page at `key` is on screen again (the app came to the front, its window was uncovered, its tab was selected).
    /// A page that is gone is built at its address, one that failed is reloaded, as `WebSectionRemountPolicy` decides; a page that
    /// is fine is left alone. Debounced, retried with backoff a few times and then left to Reload, so a page that cannot load never
    /// loops.
    func pageShownAgain(forKey key: String, building spec: WebSectionSpec) {
        let page = existingLiveView(forKey: key)
        let failed: Bool = { if case .failed = page?.status { return true }; return false }()
        if page?.status == .loaded { governors[key] = nil }
        guard WebSectionRemountPolicy.decide(pageExists: page != nil, looksBroken: failed, unseenFor: .seconds(1_000_000_000)) == .remount else { return }
        var governor = governors[key] ?? WebSectionRemountGovernor()
        let verdict = governor.requestAutomatic()
        governors[key] = governor
        switch verdict {
        case .allow:
            retryTasks.removeValue(forKey: key)?.cancel()
            if let page { page.reload() } else { _ = liveView(forKey: key, building: spec) }
        case .wait(let delay):
            guard retryTasks[key] == nil else { return }
            retryTasks[key] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                self.retryTasks[key] = nil
                self.pageShownAgain(forKey: key, building: spec)
            }
        case .exhausted:
            break   // the error overlay stays, with its working Retry and the chrome's Reload
        @unknown default:
            break
        }
    }

    /// Forgets where the page at `key` was when it was given up: its address was changed meanwhile (another device moved the tab),
    /// so it builds from the tab's own address instead.
    func forgetResumeURL(forKey key: String) {
        resumeURLs[key] = nil
    }

    /// `WebViewIdleReaper` is giving the page up: the address it is on is kept, the web view is torn down and the process behind it
    /// goes. The surface's model and its tabs stay, so showing the surface again builds the page at that address.
    private func giveUp(_ live: WebSectionLiveView, forKey key: String) {
        guard liveViews[key] === live else { return }
        // A page that never loaded (its first load is still held for the screen) holds no process and no memory, and its held load
        // is the address to come back to: tearing it down only to have the surface's `body` build it again was the churn that
        // made a new page every five minutes (WOR-1082).
        guard live.resumeURL != nil || !live.isHeld else { return }
        resumeURLs[key] = live.resumeURL
        live.teardown()
        liveViews.removeValue(forKey: key)
    }

    /// Stores a popup web view WebKit created as the live view at `key`. Nothing is loaded: WebKit loads the
    /// popup's own request, and the popup keeps `window.opener`.
    func adoptLiveView(forKey key: String, webView: WKWebView, spec: WebSectionSpec) -> WebSectionLiveView {
        let live = WebSectionView.makeLiveView(adopting: webView, spec: spec)
        live.isAdopted = true
        liveViews[key] = live
        resumeURLs[key] = nil
        return live
    }

    /// The live view cached at `key`, if one exists and is still usable. A popup tab has no URL when it opens,
    /// so its live view is found here instead of being built from the tab's URL.
    func existingLiveView(forKey key: String) -> WebSectionLiveView? {
        liveViews[key].flatMap { $0.isTornDown ? nil : $0 }
    }

    /// Release the single live view stored at `key` (full per-tab key:
    /// `"<cacheKey>:<tabID>"`). Used by the composed `onTabClosed` handler to
    /// free a closed tab's cached webview slot without tearing down the whole
    /// surface.
    ///
    /// No-op when no live view exists for `key`.
    func releaseLiveView(forKey key: String) {
        liveViews[key]?.teardown()
        liveViews.removeValue(forKey: key)
        resumeURLs[key] = nil
        governors[key] = nil
        retryTasks.removeValue(forKey: key)?.cancel()
    }

    // MARK: - Teardown

    /// Tear down and drop the cached model and ALL per-tab live views for the
    /// surface identified by `key` (the widget's `cacheKey`). Live views are
    /// keyed `"<key>:<tabID>"` — all entries whose key starts with `"<key>:"` are
    /// torn down.
    ///
    /// Call from the widget's `deactivate()` — a cached `WKWebView` is a
    /// heavyweight resource and "done means inert".
    public func teardown(key rawKey: String) {
        // With no scope set the key is taken as given, as before. No view ever caches under a bare key now (an unscoped surface gets a
        // scope of its own), so this reaches only what a caller put there directly, never another surface's instance.
        tearDown(scopedKey: scope.map { Self.scopedKey(rawKey, scope: $0) } ?? rawKey)
    }

    /// `teardown(key:)` for a key that already carries its scope.
    func tearDown(scopedKey key: String) {
        headlessKeys.remove(key)
        // Release the model for this surface.
        models.removeValue(forKey: key)
        // Release all per-tab live views: keys are "<key>:<tabID>".
        let tabPrefix = "\(key):"
        let liveKeysToRemove = liveViews.keys.filter { $0.hasPrefix(tabPrefix) }
        for liveKey in liveKeysToRemove {
            liveViews[liveKey]?.teardown()
            liveViews.removeValue(forKey: liveKey)
        }
        // Pages given up for being unseen have no live view to find above, only an address to come back to.
        for resumeKey in resumeURLs.keys where resumeKey.hasPrefix(tabPrefix) { resumeURLs[resumeKey] = nil }
        for retryKey in retryTasks.keys where retryKey.hasPrefix(tabPrefix) { retryTasks.removeValue(forKey: retryKey)?.cancel() }
        for governorKey in governors.keys where governorKey.hasPrefix(tabPrefix) { governors[governorKey] = nil }
    }

    /// Tear down every cached surface whose `cacheKey` starts with `prefix`
    /// (empty prefix = everything). For host-side cleanup when a session closes.
    public func teardownAll(withPrefix prefix: String = "") {
        // Collect surface keys (model keys) that match the prefix.
        let surfaceKeys = models.keys.filter { prefix.isEmpty || $0.hasPrefix(prefix) }
        for key in surfaceKeys {
            teardown(key: key)
        }
        // Also clean up orphaned live views (surface built a live view but no model
        // was registered — should not happen in normal use, but handled defensively).
        // Live view key format: "<surfaceKey>:<tabID>".
        let orphanLiveKeys = liveViews.keys.filter { liveKey in
            guard !prefix.isEmpty else { return true }
            guard let colonIdx = liveKey.firstIndex(of: ":") else { return false }
            return String(liveKey[..<colonIdx]).hasPrefix(prefix)
        }
        for liveKey in orphanLiveKeys {
            liveViews[liveKey]?.teardown()
            liveViews.removeValue(forKey: liveKey)
        }
    }
}

// MARK: - Scope reader

/// Reads `widgetCacheScope` from the environment and hands it to `build`.
private struct BrowserSurfaceScopeReader<Content: View>: View {
    @Environment(\.widgetCacheScope) private var scope
    let build: (String?) -> Content

    init(@ViewBuilder build: @escaping (String?) -> Content) { self.build = build }

    var body: some View { build(scope) }
}

// MARK: - State reader

/// Holds the surface's `BrowserSurfaceState` (a `@State`) and hands it to `build`. It lives in a view of its own, at the root of the
/// surface's body, so it has the surface's lifetime without being a stored property of the public `BrowserSurface`.
private struct BrowserSurfaceStateReader<Content: View>: View {
    @State private var state = BrowserSurfaceState()
    let build: (BrowserSurfaceState) -> Content

    init(@ViewBuilder build: @escaping (BrowserSurfaceState) -> Content) { self.build = build }

    var body: some View { build(state) }
}

// MARK: - ResolveID

/// Identity of a resolution run: a new value restarts `resolveIfNeeded`.
private struct ResolveID: Equatable {
    let retry: Int
    let hasModel: Bool
}

// MARK: - BrowserSurfaceState

/// Per-mount observable state for a `BrowserSurface`: the async URL-provider
/// resolution phase and the configure-once guard.
///
/// A non-generic `@Observable` class held via `@State` — the repo's safe
/// pattern:
///   - A generic `@StateObject` class is the documented Swift 6.3 release-
///     inliner crash class.
///   - Per-frame `@State` writes from escaping callbacks are the documented
///     dead-click class.
///
/// Intentionally minimal: only the resolution phase, the retry nonce, and
/// the `configureInvoked` flag live here. `BrowserWidgetModel` owns the URL
/// draft, tab list, find/zoom state, and all other browser state.
@Observable
@MainActor
final class BrowserSurfaceState {

    enum Resolution {
        /// The URL provider hasn't finished yet.
        case resolving
        /// The provider threw; fail loud with the message.
        case failed(String)
        /// The provider has not answered within `BrowserSurface.openingTimeout`: say so, with Retry. A late
        /// answer still opens the surface unless Retry has started a newer attempt.
        case timedOut
        /// The surface has its URL and the model is live.
        case ready
    }

    var resolution: Resolution = .resolving

    /// Names this one mounted surface when the host gave it no session scope, so what it caches is its own and no other surface's.
    /// Lives here, not on `BrowserSurface`, because a stored property there would change the struct's pinned layout (ABI).
    let isolationID = UUID().uuidString

    /// Bumped to re-run a failed provider resolution (Retry button).
    var retryNonce = 0

    /// Counts resolution attempts. An attempt that finds a newer one has started (Retry) drops its answer, so a
    /// provider that answers late never overrides a Retry.
    var generation = 0

    /// Guards the `configure:` closure — set to true after the first
    /// `wireHooks` call for this view mount. Resets to false when the
    /// `BrowserSurface` value is truly unmounted (new `@State` instance),
    /// so a full widget-deactivate+reactivate cycle re-calls configure on
    /// the cache-hit path.
    var configureInvoked = false
}

// MARK: - BrowserSurface

/// The browser base component for custom widgets. Compose it from a widget's
/// `makeView` with a `BrowserSurfaceSpec`, the widget's `id` as `cacheKey`,
/// and an optional `configure:` closure for hook wiring.
///
/// ## Hook API (AC3)
///
/// The hook API *is* the public `BrowserWidgetModel` surface — every method
/// (`openTab`, `closeTab`, `selectTab`, `updateTab`, `replaceTabs`, `setURL`,
/// `navigateToDraft`, `openFind`, `closeFind`, `zoomIn`, `zoomOut`,
/// `resetZoom`) and every callback (`onNewTab`, `onTabClosed`) is already
/// public on the model. Two access paths reach the model from widget code:
///
///   (a) `configure: ((BrowserWidgetModel) -> Void)?` — an optional closure
///       on init, called ONCE when the model becomes live. Use to wire
///       `onNewTab` / `onTabClosed`, stash the model for intents, etc.
///
///   (b) `BrowserSurface.model(forKey:)` — a static accessor backed by
///       `BrowserSurfaceCache.shared`. Returns nil before resolution. Use
///       from a widget's declared intent `perform` closure to drive tabs,
///       URL, find, or zoom from outside the view.
///
/// ## Empty-tab support
///
/// `model.openTab(url: nil, title:)` opens a tab with no URL. The chrome row
/// is always rendered when any tab is active; an empty tab renders a "New
/// Tab" placeholder body instead of a webview. Typing a URL in the capsule
/// pins it onto the active tab (`navigateToDraft` → `updateTab`) and the
/// next re-render builds the live webview from the tab's URL.
///
/// ## Default hook wiring
///
/// Before `configure:` runs, the surface sets these defaults on the model:
///   - `onNewTab`: opens an empty tab (overrideable by `configure`).
///   - `onTabClosed`: composed — cache-release fires FIRST (freeing the
///     closed tab's live-view slot), then whatever `configure` placed on
///     `model.onTabClosed`. See `wireHooks(on:cacheKey:configure:)`.
///
/// ## Tab bar
///
/// The tab bar appears when `model.tabs.count > 1` and hides at ≤1 — this
/// comes free from `BrowserChromeRow` → `BrowserTabBar` (same behaviour as
/// the built-in browser widget).
public struct BrowserSurface: View {

    public let spec: BrowserSurfaceSpec

    /// Identity of the cached model and live views (`BrowserSurfaceCache`) —
    /// pass the widget's `id`. Two surfaces sharing a key share one model and
    /// one set of per-tab webviews.
    public let cacheKey: String

    /// Called ONCE with the surface's `BrowserWidgetModel` when it becomes
    /// live. Wire callbacks, stash the model for intents, etc. The surface
    /// sets default `onNewTab` and composed `onTabClosed` BEFORE calling this
    /// closure, so `configure` can override either.
    ///
    /// Nil (the default) is equivalent to no-op configure — the two-arg call
    /// `BrowserSurface(spec:cacheKey:)` preserves the existing call signature.
    public let configure: ((BrowserWidgetModel) -> Void)?

    /// The session services. When present, the surface owns highlight-to-comment
    /// for EVERY tab: selecting text shows the floating "＋" bubble + composer and
    /// publishes the selection for dictate-to-comment — no per-widget wiring.
    /// Nil (previews / tests / hosts that don't pass services) disables the
    /// comment pipeline but keeps every other behaviour identical.
    ///
    /// When nil, the surface falls back to `EnvironmentValues.widgetSessionServices`, which
    /// the host sets around every plugin widget — so highlight-to-comment works for any
    /// browser widget without it passing `services:`. An explicit value always wins.
    ///
    /// The environment is read inside the internal `BrowserSurfaceReady`, NOT here: this struct is
    /// embedded by value in every widget, so any new stored property (an `@Environment` wrapper
    /// stores its value inline) changes its size and crashes widgets built against another SDK.
    /// `PublicLayoutStabilityTests` pins that size.
    public let services: SessionServices?

    /// Optional plugin hook that enriches a raw selection into a useful source
    /// label / excerpt (e.g. GitHub → "PR #42 · File.swift:L12–L18") right
    /// before the comment reaches the composer. Applies identically to the
    /// typed and dictated paths. Nil → the SDK's plain page-title / host label.
    public let selectionResolver: WebSelectionResolver?

    /// A browser surface (SDK 3.1.0). Drive its tabs with `services.browser`; there is nothing to configure.
    public init(
        spec: BrowserSurfaceSpec,
        cacheKey: String,
        services: SessionServices? = nil,
        selectionResolver: WebSelectionResolver? = nil
    ) {
        self.spec = spec
        self.cacheKey = cacheKey
        self.services = services
        self.selectionResolver = selectionResolver
        self.configure = nil
    }

    @available(*, deprecated, message: "Drop configure: and drive the tabs with try await services.browser.setTabs(tabs) and services.browser.events. services.browser is already scoped to this widget; BrowserWidgetModel is no longer public API for plugins.")
    public init(
        spec: BrowserSurfaceSpec,
        cacheKey: String,
        services: SessionServices? = nil,
        selectionResolver: WebSelectionResolver? = nil,
        configure: ((BrowserWidgetModel) -> Void)? = nil
    ) {
        self.spec = spec
        self.cacheKey = cacheKey
        self.services = services
        self.selectionResolver = selectionResolver
        self.configure = configure
    }

    /// A surface built from the widget's declaration (WOR-644): what a `Work42BrowserBacked` widget's `body` returns, so the view
    /// and the host's headless resolve are made from the same declaration.
    public init(_ declaration: BrowserSurfaceDeclaration) {
        self.spec = declaration.spec
        self.cacheKey = declaration.cacheKey
        self.services = nil
        self.selectionResolver = nil
        self.configure = declaration.configure
    }

    /// The services the comment pipeline uses: the explicit parameter, else the environment's.
    static func effectiveServices(explicit: SessionServices?, environment: SessionServices?) -> SessionServices? {
        explicit ?? environment
    }

    public var body: some View {
        // The state, the scope and the host's spot reporter are held by nested views: a stored `@State` or `@Environment` here
        // would make this struct's size depend on SwiftUI's storage for them (`@State` grew it by 16 bytes between the Xcode 26.4
        // and 27.2 SDKs).
        BrowserSurfaceHostReader { reporter in
            if let reporter {
                // In an extension whose host draws the browser (3.8.0): a spot, never a web view in this process.
                BrowserSurfaceSpot(spec: spec, spotId: cacheKey, reporter: reporter, selectionResolver: selectionResolver)
            } else {
                inProcessBody
            }
        }
    }

    /// The surface as it has always been: the model, the chrome and the web views, built in this process.
    @ViewBuilder
    private var inProcessBody: some View {
        BrowserSurfaceStateReader { state in
            BrowserSurfaceScopeReader { environmentScope in
                // Every instance is its session's own (WOR-794). A surface the host gave no scope is a bug in the host: debug builds say so,
                // and every build keeps this surface's pages to itself instead of sharing a bare key with another surface.
                let resolved = BrowserSurfaceCache.effectiveScope(environment: environmentScope, isolationID: state.isolationID)
                let _ = { if resolved.isolated { assertionFailure("BrowserSurface '\(cacheKey)' was rendered without a session scope (widgetCacheScope); it gets an isolated instance, but the host must set the scope.") } }()
                let key = BrowserSurfaceCache.scopedKey(cacheKey, scope: resolved.scope)
                content(cacheKey: key, state: state)
                    // Counted while on screen, so the host lets go of a headless model only when no view shows it (WOR-644).
                    .onAppear { BrowserSurfaceCache.shared.mounted(key) }
                    .onDisappear {
                        BrowserSurfaceCache.shared.unmounted(key)
                        // An isolated surface has no owner to tear it down, so it goes with its view.
                        if resolved.isolated { BrowserSurfaceCache.shared.tearDown(scopedKey: key) }
                    }
                    // Re-runs when Retry is pressed AND when the cached model disappears while this surface is on
                    // screen (its widget was deactivated around a session visit): the surface rebuilds its model and
                    // views instead of showing a spinner with nothing behind it. Reading the cache here is what
                    // makes the body observe it.
                    .task(id: ResolveID(
                        retry: state.retryNonce,
                        hasModel: BrowserSurfaceCache.shared.existingModel(forKey: key) != nil
                    )) {
                        await resolveIfNeeded(cacheKey: key, state: state)
                    }
            }
        }
    }

    @ViewBuilder
    private func content(cacheKey: String, state: BrowserSurfaceState) -> some View {
        // A cached model means this surface already resolved once — render it
        // immediately. Remounts must never re-run the provider or flash a
        // spinner (AC4: cache hit short-circuits resolution).
        if let model = BrowserSurfaceCache.shared.existingModel(forKey: cacheKey) {
            BrowserSurfaceReady(
                model: model, cacheKey: cacheKey, spec: spec,
                services: services,
                selectionResolver: selectionResolver,
                onRetry: { [state] in state.retryNonce += 1 }
            )
        } else {
            switch state.resolution {
            case .resolving:
                BrowserSurfaceOpening(title: displayTitle)
            case .failed(let message):
                errorCard(heading: "\(displayTitle) failed to resolve its URL", message: message, state: state)
            case .timedOut:
                errorCard(heading: "Couldn't open \(displayTitle)", message: BrowserSurface.timedOutMessage, state: state)
            case .ready:
                // `.ready` with no cached model can't happen in normal use
                // (resolution populates the cache before flipping state) —
                // render the indicator rather than trap.
                BrowserSurfaceOpening(title: displayTitle)
            }
        }
    }

    /// What the surface calls itself in its loading and error states.
    private var displayTitle: String { spec.title ?? "Browser" }

    // MARK: - Public hook accessor

    /// Return the cached `BrowserWidgetModel` for the surface with the given
    /// `cacheKey`, or nil when none is live yet.
    ///
    /// Use from a widget's declared intent `perform` closure to drive
    /// `openTab` / `closeTab` / `setURL` / find / zoom programmatically,
    /// outside the view:
    ///
    /// ```swift
    /// func perform() async throws -> some IntentResult {
    ///     BrowserSurface.model(forKey: myWidgetId, scope: services?.sessionId ?? "home")?.openTab(url: url, title: "…")
    ///     return .result()
    /// }
    /// ```
    ///
    /// Returns nil before the surface has resolved its URL (provider still
    /// running or not yet mounted). The cache is populated in
    /// `resolveIfNeeded()` before the state flips to `.ready`.
    ///
    /// An instance belongs to a session (WOR-794): a surface is cached under its session's scope, so a bare key never finds one. Use
    /// `model(forKey:scope:)` with the widget's session id.
    @available(*, deprecated, message: "Use try await services.browser.setTabs(tabs) (or selectTab / updateTab). services.browser is already scoped to this widget and its session.")
    public static func model(forKey cacheKey: String) -> BrowserWidgetModel? {
        BrowserSurfaceCache.shared.existingModel(forKey: cacheKey)
    }

    /// The model of the surface with `cacheKey` in `scope` (a session id, or `"home"`): what a host asks for
    /// when one widget is shown in several sessions.
    @available(*, deprecated, message: "Use try await services.browser.setTabs(tabs) (or selectTab / updateTab). services.browser is already scoped to this widget and its session.")
    public static func model(forKey cacheKey: String, scope: String?) -> BrowserWidgetModel? {
        BrowserSurfaceCache.shared.existingModel(forKey: BrowserSurfaceCache.scopedKey(cacheKey, scope: scope))
    }

    // MARK: - Headless resolution (WOR-644)

    /// Builds the surface's model without a view, as a mounted surface would, and returns it: what the host does to read a
    /// `Work42BrowserBacked` widget's tabs that no panel is showing (a device opened a tab the Mac never showed). A cached model is
    /// returned at once and the provider never runs again. The model is cached under the same scoped key a view would use, so a view
    /// that mounts later reuses it. Nil when the provider failed or did not answer in `openingTimeout`; a late answer still lands
    /// in the cache.
    @MainActor
    public static func resolveHeadless(_ declaration: BrowserSurfaceDeclaration, scope: String) async -> BrowserWidgetModel? {
        await resolveHeadless(declaration, scope: scope, timeout: openingTimeout)
    }

    /// `resolveHeadless` with an explicit wait, so tests can drive it quickly.
    @MainActor
    static func resolveHeadless(
        _ declaration: BrowserSurfaceDeclaration, scope: String, timeout: Duration
    ) async -> BrowserWidgetModel? {
        let cache = BrowserSurfaceCache.shared
        let key = BrowserSurfaceCache.scopedKey(declaration.cacheKey, scope: scope)
        if let model = cache.existingModel(forKey: key), !model.tabs.isEmpty { return model }
        let run: Task<Void, Never>
        if let running = cache.headlessRun(forKey: key) {
            run = running
        } else {
            let existed = cache.existingModel(forKey: key) != nil
            run = Task { @MainActor in
                await resolve(
                    spec: declaration.spec, cacheKey: key, state: BrowserSurfaceState(), configure: declaration.configure,
                    timeout: timeout)
                // A model the host built is the host's to let go of; one a view or the widget's own lifecycle built is not.
                if !existed, cache.mountCount(forKey: key) == 0, cache.existingModel(forKey: key) != nil {
                    cache.markHeadless(key)
                }
                cache.setHeadlessRun(nil, forKey: key)
            }
            cache.setHeadlessRun(run, forKey: key)
        }
        await wait(for: run, timeout: timeout)
        guard let model = cache.existingModel(forKey: key), !model.tabs.isEmpty else { return nil }
        return model
    }

    /// Lets go of a model `resolveHeadless` built, when no view is showing it. A model a widget's own lifecycle built (a mounted
    /// surface, `teardown` in `deactivate`) is left alone.
    @MainActor
    public static func releaseHeadless(cacheKey: String, scope: String) {
        BrowserSurfaceCache.shared.releaseHeadless(scopedKey: BrowserSurfaceCache.scopedKey(cacheKey, scope: scope))
    }

    @MainActor
    private final class ResumeOnce {
        private var taken = false
        func take() -> Bool {
            defer { taken = true }
            return !taken
        }
    }

    /// Returns when `run` finishes or `timeout` passes, whichever is first. `run` is not cancelled: a slow provider's late answer
    /// still lands.
    @MainActor
    private static func wait(for run: Task<Void, Never>, timeout: Duration) async {
        let once = ResumeOnce()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let sleeper = Task { @MainActor in
                try? await Task.sleep(for: timeout)
                guard !Task.isCancelled else { return }
                if once.take() { continuation.resume() }
            }
            Task { @MainActor in
                await run.value
                sleeper.cancel()
                if once.take() { continuation.resume() }
            }
        }
    }

    // MARK: - Resolution

    /// Resolve the spec's URL source, build the `BrowserWidgetModel`, and seed
    /// its first tab. Runs once per surface identity: a model cache hit
    /// short-circuits, so remounts and tab switches never re-run a provider.
    ///
    /// On NEW model creation: seeds the first tab, then calls `wireHooks` once.
    /// On CACHE HIT (model already exists, new BrowserSurface value mounting):
    /// calls `wireHooks` once on the first `.task` execution; subsequent
    /// `.task` executions (re-renders) are guarded by `state.configureInvoked`.
    private func resolveIfNeeded(cacheKey: String, state: BrowserSurfaceState) async {
        await Self.resolve(
            spec: spec, cacheKey: cacheKey, state: state, configure: configure, services: services,
            timeout: Self.openingTimeout)
    }

    /// How long the surface waits for its URL provider (or for a first tab) before it says it could not open.
    static let openingTimeout: Duration = .seconds(10)

    static let timedOutMessage = "It is taking longer than expected. Try again."

    /// `resolveIfNeeded`'s work, on explicit inputs so tests can drive it with a short `timeout`. A surface that
    /// is still resolving when `timeout` passes shows the timed-out state with Retry instead of an endless
    /// indicator; an answer that arrives after that still opens the surface. Retry starts a new attempt
    /// (`state.generation`), and an older attempt that answers after it drops its answer.
    @MainActor
    static func resolve(
        spec: BrowserSurfaceSpec,
        cacheKey: String,
        state: BrowserSurfaceState,
        configure: ((BrowserWidgetModel) -> Void)?,
        services: SessionServices? = nil,
        timeout: Duration
    ) async {
        let existing = BrowserSurfaceCache.shared.existingModel(forKey: cacheKey)
        // Cache hit: already resolved. Call wireHooks on first mount only,
        // then flip to ready. A cached model with no tab at all is not "resolved": it falls through to be
        // seeded again, which is also what Retry does for it.
        if let model = existing, !model.tabs.isEmpty {
            if !state.configureInvoked {
                state.configureInvoked = true
                BrowserSurface.wireHooks(on: model, cacheKey: cacheKey, configure: configure, services: services)
            }
            state.resolution = .ready
            return
        }
        // The model is gone but this surface resolved before: its cache entry was torn down under it. Wait a beat
        // before rebuilding — a widget that is closing removes this view in the same pass as its deactivate, which
        // cancels this task, so nothing is rebuilt (and leaked) for a surface nobody sees any more.
        if existing == nil, state.configureInvoked {
            try? await Task.sleep(for: .milliseconds(100))
            guard !Task.isCancelled else { return }
            state.configureInvoked = false
        }
        state.generation += 1
        let generation = state.generation
        state.resolution = .resolving
        let deadline = Task { @MainActor in
            try? await Task.sleep(for: timeout)
            guard !Task.isCancelled, state.generation == generation, case .resolving = state.resolution else { return }
            state.resolution = .timedOut
        }
        defer { deadline.cancel() }

        let url: URL
        switch spec.source {
        case .url(let staticURL):
            url = staticURL
        case .provider(let provider):
            do {
                url = try await provider()
            } catch {
                // Fail loud (AC4 / repo's fail-loud rule): the widget's URL
                // producer failing must render as an error card, never a
                // silent blank webview.
                guard state.generation == generation else { return }
                state.resolution = .failed(error.localizedDescription)
                return
            }
        }
        // A Retry started a newer attempt while this one waited: its answer wins, this one is dropped.
        guard state.generation == generation else { return }

        // Build (or retrieve) the model and seed its first tab.
        let model = BrowserSurfaceCache.shared.model(forKey: cacheKey) {
            BrowserWidgetModel(
                canEditURL: true,
                presetSelector: spec.selector,
                initialURL: url
            )
        }
        // Only seed the tab if the model is fresh (empty tab list).
        // A repeated call (e.g. retry after a partial failure) must not
        // open a duplicate tab if the model was already partially built.
        if model.tabs.isEmpty {
            _ = model.openTab(
                url: url,
                title: spec.title ?? url.host ?? url.absoluteString,
                icon: spec.icon
            )
        }

        // Wire default + widget-supplied hooks. Called exactly once per model
        // creation — the configureInvoked guard is set here so any subsequent
        // cache-hit path (e.g. a retry loop) doesn't re-call wireHooks.
        if !state.configureInvoked {
            state.configureInvoked = true
            BrowserSurface.wireHooks(on: model, cacheKey: cacheKey, configure: configure, services: services)
        }
        state.resolution = .ready
    }

    // MARK: - Hook wiring

    /// Wire the default `onNewTab` / `onTabClosed` hooks onto `model`, call the
    /// widget's `configure:` closure (if provided), then compose the
    /// cache-release into `onTabClosed`.
    ///
    /// ## Wiring sequence
    ///
    ///   1. Set `model.onNewTab` to the default (open an empty tab). The widget's
    ///      `configure:` closure can override this by assigning its own closure.
    ///   2. Call `configure?(model)` — the widget wires its callbacks and may
    ///      stash the model reference.
    ///   3. Compose `model.onTabClosed`:
    ///        - Cache-release (`BrowserSurfaceCache` drops `"<cacheKey>:<tabID>"`).
    ///        - Widget-set handler (whatever `configure` placed on `onTabClosed`).
    ///      The cache-release always runs FIRST, ensuring the live-view slot is
    ///      freed regardless of what the widget's handler does.
    ///
    /// `internal` (not `private`) so `Work42PluginKitTests` can call it directly
    /// via `@testable import Work42PluginKit` and verify hook behaviour without
    /// requiring a running SwiftUI view.
    static func wireHooks(
        on model: BrowserWidgetModel,
        cacheKey: String,
        configure: ((BrowserWidgetModel) -> Void)?,
        services: SessionServices? = nil
    ) {
        // 1. Default: + button opens an empty tab.
        //    configure can override this by assigning its own model.onNewTab.
        model.onNewTab = { [weak model] in
            guard let model else { return }
            _ = model.openTab(title: "New Tab", icon: "globe")
        }

        // 2. Call the widget's configure closure. It may:
        //    - Override model.onNewTab
        //    - Set model.onTabClosed
        //    - Stash the model reference for use in intents
        configure?(model)

        // 3. Compose onTabClosed: save whatever configure set, then replace
        //    with a closure that releases the live view FIRST, then calls the
        //    widget's handler (if any).
        //
        //    This is safe even when configure did NOT set onTabClosed (nil is
        //    captured and the composed closure becomes a cache-release-only handler).
        //    It is also safe when configure set onTabClosed to be the same default
        //    we set above — the cache-release runs once since the composed closure
        //    replaces the previous one.
        let widgetTabClosed = model.onTabClosed
        model.onTabClosed = { tabID in
            // Cache-release first: free the closed tab's live-view slot.
            BrowserSurfaceCache.shared.releaseLiveView(forKey: "\(cacheKey):\(tabID)")
            // Then call the widget's handler (may be nil → no-op).
            widgetTabClosed?(tabID)
        }

        // 4. Let the host put its own listeners on top (services.browser's events), now that the defaults are in.
        BrowserTabsRegistry.attach?(model, cacheKey, services)
    }

    // MARK: - Fail-loud error card

    /// Fail-loud error state for a URL provider that threw or took too long, with Retry.
    private func errorCard(heading: String, message: String, state: BrowserSurfaceState) -> some View {
        BrowserSurfaceOpenError(heading: heading, message: message) {
            state.retryNonce += 1
        }
    }
}

// MARK: - Opening and open-error states

/// The branded indicator a surface shows while it has no page to show yet (the URL provider is working, or the
/// first tab is being made). Names the widget, so a slow one reads as slow and not as stuck.
private struct BrowserSurfaceOpening: View {
    let title: String

    var body: some View {
        LoadingIndicator(label: "Opening \(title)…")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A surface that could not open (the provider failed, or neither a model nor a tab appeared in time), with Retry.
private struct BrowserSurfaceOpenError: View {
    let heading: String
    let message: String
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: DT.s12) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 24, weight: .medium))
                .foregroundStyle(.secondary)
            Text(heading)
                .font(.system(size: DT.f13, weight: .semibold))
            Text(message)
                .font(.system(size: DT.f12))
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .textSelection(.enabled)
            Button("Retry", action: onRetry)
        }
        .padding(DT.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - BrowserSurfaceReady

/// Renders the resolved browser surface: the shared `BrowserChromeRow` (with
/// `BrowserTabBar` when >1 tab) above the content area, with the
/// `BrowserFindBar` overlay when `model.isFinding` is true.
///
/// ## Always-visible chrome (when not host-owned)
///
/// The chrome row is rendered whenever `activeTab` is non-nil (i.e. any time
/// the surface is live and has at least one tab), UNLESS `browserChromeHostOwned`
/// is `true` in the environment. When the host owns the chrome (AC7 header
/// routing), `BrowserSurfaceReady` skips its own `BrowserChromeRow` + `Divider`
/// so exactly one chrome row renders (the host's header). The find-bar overlay
/// and empty-tab placeholder always render in the body regardless.
///
/// When `browserChromeHostOwned` is `false` (the default), the chrome row is
/// always-visible: when the active tab has no URL yet (an empty tab), an
/// `emptyTabPlaceholder` is shown instead of a webview. This lets widgets open
/// empty tabs via `model.openTab(url: nil, ...)` and show the full chrome UI
/// (address bar, + button, back/forward) from the first moment.
///
/// ## First navigation in an empty tab
///
/// Typing a URL in the capsule and pressing Return calls
/// `model.navigateToDraft()` (wired in `BrowserChromeRow.onSubmit`). That
/// method calls `model.updateTab(activeTabId, url:)`, pinning the URL onto
/// the tab. The `@ObservedObject` subscription on `model` triggers a
/// re-render; on the next render `activeTab.url` is non-nil, `liveView(for:url:)`
/// builds and caches the live view, and `CachedWebSectionView` renders it.
/// The `onNavigate` callback in the chrome row calls
/// `live?.load(url)` — which is a no-op for an empty tab
/// (live is nil at that moment) since the initial page load happens through the
/// live view's `WebSectionView.buildWebView(spec:)` on construction.
///
/// ## Model wiring
///
/// `@ObservedObject var model` ensures tab-count changes reliably trigger
/// re-renders through AnyView-erased widget boundaries (the dual
/// @Observable+ObservableObject pattern with `objectWillChange.send()`).
///
/// `bind(to:)` + `syncZoom(from:)` + `activeLiveView` closure are wired
/// on `.onAppear` and re-wired on `.onChange(of: model.activeTabId)` so
/// every tab switch correctly rebinds to the new tab's `WKWebView`. Empty
/// tabs (no URL) are skipped — there is no live view to bind to.
///
/// Per-tab live views are keyed `"<cacheKey>:<tabID>"` in `BrowserSurfaceCache`.
@MainActor
private struct BrowserSurfaceReady: View {

    @ObservedObject var model: BrowserWidgetModel
    let cacheKey: String
    let spec: BrowserSurfaceSpec

    /// Session services, forwarded from `BrowserSurface`. When present, the web
    /// content area gets the generic highlight-to-comment layer.
    var services: SessionServices?

    /// The host-injected services, used when `services` is nil (see `BrowserSurface.services`).
    @Environment(\.widgetSessionServices) private var environmentServices

    /// Plugin selection resolver, forwarded from `BrowserSurface`.
    var selectionResolver: WebSelectionResolver?

    /// Retry for the "couldn't open" state: runs the surface's resolution again (it seeds a first tab when the
    /// model has none).
    var onRetry: () -> Void = {}

    /// While the model has no tab: whether the wait has run past `BrowserSurface.openingTimeout`, and which
    /// attempt it is (Retry restarts the wait). Private view state; the public struct is untouched.
    @State private var noTabsTimedOut = false
    @State private var noTabsAttempt = 0

    /// The widget this surface belongs to, set by the host around every plugin widget. Every link clicked in
    /// the page is offered to Open Link with it as the source.
    @Environment(\.work42LinkSource) private var linkSource

    /// The session this surface is in (`widgetCacheScope`), when the host gave one: the scope of its pages' demand keys.
    @Environment(\.widgetCacheScope) private var cacheScope

    /// Whether the host shows this widget's tab (`Work42View` sets it per tab); true outside the host.
    @Environment(\.widgetIsVisible) private var widgetIsVisible

    /// When `true`, the host's widget-chrome engine owns and renders the browser
    /// chrome row in the widget header (AC7). Skip the in-body chrome row +
    /// divider here to avoid a double header. The find-bar overlay and
    /// empty-tab placeholder still render in the body.
    @Environment(\.browserChromeHostOwned) private var chromeHostOwned

    // MARK: - Active tab

    /// The currently-selected tab, or the first tab when `activeTabId` is nil.
    private var activeTab: BrowserTab? {
        if let id = model.activeTabId {
            return model.tabs.first(where: { $0.id == id })
        }
        return model.tabs.first
    }

    // MARK: - Live-view helpers

    /// The per-tab live-view cache key: "<cacheKey>:<tabID>".
    private func tabLiveKey(for tabID: UUID) -> String {
        "\(cacheKey):\(tabID)"
    }

    /// Return (or build) the `WebSectionLiveView` for `tab` at `url`.
    /// The live view is keyed `"<cacheKey>:<tab.id>"` in `BrowserSurfaceCache`
    /// so it survives SwiftUI remounts and tab switches without reloading.
    private func liveView(for tab: BrowserTab, url: URL) -> WebSectionLiveView {
        let sectionSpec = WebSectionSpec(
            url: url,
            selector: spec.selector,
            dataStoreKey: spec.dataStoreKey,
            title: spec.title
        )
        let live = BrowserSurfaceCache.shared.liveView(
            forKey: tabLiveKey(for: tab.id),
            building: sectionSpec
        )
        live.linkSource = linkSource
        // The page is a resource of the demand registry, named like a Browser tab's page: whoever looks at this tab (this Mac's window, an
        // iPad, an agent acting on it) holds it, and it is given up a while after the last one lets go, then rebuilt at its address
        // when someone looks again. Without a session there is nobody to hold it but a window, which the reaper tracks itself.
        if let cacheScope { live.demandKey = BrowserWorkspace.demandKey(scope: cacheScope, tab: tab.id) }
        // Nothing of this view struct is captured: the handler lives on the web view for as long as the page does, and a copy of the
        // struct (with its state, its environment and its closures) kept every page the reaper gave up alive (WOR-1082).
        let (pageSpec, scopeKey, source) = (spec, cacheKey, linkSource)
        live.popupHandler = { [model] popup in
            Self.adoptPopup(popup, opener: tab, model: model, spec: pageSpec, cacheKey: scopeKey, linkSource: source)
        }
        return live
    }

    /// The live view `tab` shows: built from its URL, or, for a popup tab that has no URL yet, the popup web view
    /// adopted into the cache. Nil for an empty tab.
    private func currentLiveView(for tab: BrowserTab) -> WebSectionLiveView? {
        // A tab that is mounted but not shown (zero opacity, another tab in front) never builds a page: it uses the one there is,
        // and builds one the moment it is shown (this body runs again when `widgetIsVisible` changes). A hidden build was one of
        // the ways a released page came straight back (WOR-1082).
        if !widgetIsVisible { return BrowserSurfaceCache.shared.existingLiveView(forKey: tabLiveKey(for: tab.id)) }
        if let url = tab.url { return liveView(for: tab, url: url) }
        return BrowserSurfaceCache.shared.existingLiveView(forKey: tabLiveKey(for: tab.id))
    }

    /// A page in `opener` opened a window: it becomes a tab right after `opener`, backed by the web view WebKit
    /// made, so `window.opener` keeps working. `window.close()` closes the tab and returns to the opener.
    private static func adoptPopup(
        _ popup: PolicyWebView, opener: BrowserTab, model: BrowserWidgetModel,
        spec: BrowserSurfaceSpec, cacheKey: String, linkSource: String?
    ) -> Bool {
        let tab = BrowserTab(title: "New Tab", icon: spec.icon)
        let sectionSpec = WebSectionSpec(
            url: opener.url ?? URL(string: "about:blank")!,
            selector: spec.selector,
            dataStoreKey: spec.dataStoreKey,
            title: spec.title
        )
        let adopted = BrowserSurfaceCache.shared.adoptLiveView(
            forKey: "\(cacheKey):\(tab.id)", webView: popup, spec: sectionSpec
        )
        adopted.linkSource = linkSource
        adopted.popupHandler = { [model] nested in
            Self.adoptPopup(nested, opener: tab, model: model, spec: spec, cacheKey: cacheKey, linkSource: linkSource)
        }
        adopted.onClose = { [weak model] in
            // WebKit is inside its own close callback: let it return before the view is torn down.
            DispatchQueue.main.async {
                guard let model else { return }
                model.closeTab(tab.id)
                if model.tabs.contains(where: { $0.id == opener.id }) { model.selectTab(opener.id) }
            }
        }
        model.openTab(id: tab.id, url: nil, title: tab.title, icon: tab.icon, after: opener.id)
        return true
    }

    // MARK: - Body

    var body: some View {
        if let tab = activeTab {
            // Resolve the live view when the tab has a URL (or is an adopted popup); nil for empty tabs.
            let live: WebSectionLiveView? = currentLiveView(for: tab)
            VStack(spacing: 0) {
                // Shared chrome row — rendered when the surface is live and
                // the host does NOT own the chrome header (AC7).
                //
                // When `chromeHostOwned == true`, the app's widget-chrome engine
                // renders an equivalent `BrowserChromeRow` in the widget's header
                // area via `makeWebWidgetChrome`. Skipping the in-body row here
                // prevents a double header (the bug this subtask fixes).
                //
                // When `chromeHostOwned == false` (the default — standalone
                // `BrowserSurface`, previews, or a host not yet routing the chrome
                // to its header), the row renders as before.
                //
                // `@ObservedObject` on `model` ensures the tab bar below the URL
                // capsule re-renders on tab changes. `live?.status` is read here
                // for `@Observable` tracking so the loading spinner updates when
                // navigation status changes.
                if !chromeHostOwned {
                    BrowserChromeRow(
                        icon: spec.icon,
                        label: spec.title ?? "Browser",
                        model: model,
                        // Weak: the chrome row's closures live in the view graph, which can keep a closure from an earlier
                        // body for as long as the row exists, and a strong `live` kept every page the reaper gave up alive.
                        // The model's page actions, not `live`: a page the reaper gave up is rebuilt by them, so Reload, Stop, Back and
                        // Forward are never a no-op on a released page (0.0.50 follow-up).
                        onRefresh: { [weak model] in
                            model?.reloadPage()
                        },
                        onGoBack: { [weak model] in
                            model?.goBackInPage()
                        },
                        onGoForward: { [weak model] in
                            model?.goForwardInPage()
                        },
                        onStop: { [weak model] in
                            model?.stopPage()
                        },
                        onNavigate: { [weak live] navURL in
                            // When a live view exists, load the URL in the webview.
                            // For an empty tab or a released page (live == nil): navigateToDraft() already called
                            // updateTab(activeTabId, url:) from the chrome row's onSubmit, pinning the URL onto the tab. The
                            // re-render builds the page at that address, so the address a released page was given up at must not
                            // win over it.
                            if let live, !live.isTornDown {
                                live.load(navURL)
                            } else {
                                BrowserSurfaceCache.shared.forgetResumeURL(forKey: tabLiveKey(for: tab.id))
                            }
                        },
                        webStatus: live?.status ?? .loaded
                    )
                    Divider()
                }
                if let live {
                    // Web content area: the cached live webview.
                    CachedWebSectionView(live: live)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        // Generic highlight-to-comment: select text → "＋" bubble +
                        // composer, and dictate-to-comment, for EVERY browser widget.
                        // Applied only when the host passed services (the composer
                        // sink). Keyed to the live view so it re-wires per tab.
                        .modifier(BrowserSelectionCommentLayer(
                            live: live,
                            composer: BrowserSurface.effectiveServices(explicit: services, environment: environmentServices)?.composer,
                            resolver: selectionResolver,
                            pageURL: { [weak live] in live?.webView.url },
                            pageTitle: { [weak live] in live?.webView.title },
                            fallbackLabel: spec.title
                        ))
                        // Find bar overlay (dewy-flint): shown top-trailing when isFinding.
                        // Renders regardless of chromeHostOwned — the find bar is body
                        // content, not part of the chrome row.
                        .overlay(alignment: .topTrailing) {
                            if model.isFinding {
                                BrowserFindBar(model: model)
                                    .padding(DT.s8)
                            }
                        }
                } else if tab.url != nil, !widgetIsVisible {
                    // Hidden and its page is gone: nothing to show and nothing is built; showing the tab builds it at once.
                    Color.clear
                } else if let url = tab.url {
                    // Shown with an address and no page: the remount is already starting (this body builds the page, the tile's
                    // probe asks again). Only the brief loading state, or the failure state once the bounded retries are spent;
                    // the chrome stays usable and Reload is the manual fallback.
                    ReleasedPagePlaceholder(
                        title: tab.title, url: url,
                        onShown: { shownAgain(tab) },
                        onReload: { [weak model] in model?.reloadPage() })
                } else {
                    // Empty-tab placeholder: the active tab has no URL yet.
                    // Typing in the address bar and pressing Return will pin a
                    // URL onto the tab and build its live webview on the next render.
                    // Renders regardless of chromeHostOwned — the placeholder is
                    // body content, not chrome.
                    emptyTabPlaceholder
                }
            }
            // Stable id so SwiftUI knows which content to remount on tab switch.
            .id("surface:\(tab.id)")
            .onAppear { [weak live] in
                noTabsTimedOut = false      // a tab exists: the no-tab wait, if there was one, is over
                // What a driver (Reload, an agent, a device) acts on needs no page: it rebuilds a released one.
                wireDriver(tab: tab)
                // Wire the model to the live view (if any). Empty tabs have no
                // live view yet; wiring happens on the next render after the URL
                // is pinned via navigateToDraft().
                if let live {
                    wireModel(to: live, tab: tab)
                }
            }
            // Re-wire to the new active tab's live view on every tab switch.
            .onChange(of: model.activeTabId) { _, _ in
                guard let newTab = activeTab else { return }
                wireDriver(tab: newTab)
                guard let newLive = currentLiveView(for: newTab) else { return }
                wireModel(to: newLive, tab: newTab)
            }
            // The app came back to the front: a page that is gone or failed is built or reloaded again, unasked.
            .onReceive(NotificationCenter.default.publisher(for: WebSectionRemountPolicy.appBecameActive)) { _ in
                shownAgain(tab)
            }
            // The page behind the tab was built again (the reaper gave the old one up): the model follows it, or its back and
            // forward state and find would stay on the page that is gone.
            .onChange(of: live.map { ObjectIdentifier($0) }) { [weak live] old, new in
                guard new != nil, let live else { return }   // old is nil when the tab was hidden and has just been shown
                wireModel(to: live, tab: tab)
            }
        } else {
            // No tabs at all: transitional state before resolveIfNeeded seeds the first tab. The branded
            // indicator shows until it is seeded; if that takes too long, say so, with Retry.
            let title = spec.title ?? "Browser"
            if noTabsTimedOut {
                BrowserSurfaceOpenError(
                    heading: "Couldn't open \(title)", message: BrowserSurface.timedOutMessage
                ) {
                    noTabsTimedOut = false
                    noTabsAttempt += 1
                    onRetry()
                }
            } else {
                BrowserSurfaceOpening(title: title)
                    .task(id: noTabsAttempt) {
                        try? await Task.sleep(for: BrowserSurface.openingTimeout)
                        guard !Task.isCancelled else { return }
                        noTabsTimedOut = true
                    }
            }
        }
    }

    // MARK: - Empty-tab placeholder

    /// Shown in the content area when the active tab has no URL yet.
    /// Mirrors the built-in browser's "New Tab / Enter a URL in the address
    /// bar above" empty-state pattern — SDK-side, no app types required.
    private var emptyTabPlaceholder: some View {
        VStack(spacing: DT.s12) {
            Image(systemName: "globe")
                .font(.system(size: 32, weight: .thin))
                .foregroundStyle(.tertiary)
            Text("New Tab")
                .font(.system(size: DT.f15, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("Enter a URL in the address bar above")
                .font(.system(size: DT.f13))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - Shown again / driver wiring

    /// The tab's tile is on screen again (the app came to the front, the tile mounted): a page that is gone or failed comes back.
    private func shownAgain(_ tab: BrowserTab) {
        guard widgetIsVisible, let url = tab.url else { return }
        BrowserSurfaceCache.shared.pageShownAgain(
            forKey: tabLiveKey(for: tab.id),
            building: WebSectionSpec(url: url, selector: spec.selector, dataStoreKey: spec.dataStoreKey, title: spec.title))
    }

    /// What the model's drivers (the chrome's Reload, an agent or device action, a stream to another device) act on for `tab`: its page,
    /// or, if `WebViewIdleReaper` gave it up for being unseen, a new one at the address it was on. It names the page by its cache key
    /// and holds none, so it needs no page to exist and keeps working after the page was released and rebuilt.
    private func wireDriver(tab: BrowserTab) {
        let liveKey = tabLiveKey(for: tab.id)
        let (selector, dataStoreKey, title, tabID) = (spec.selector, spec.dataStoreKey, spec.title, tab.id)
        model.drivenLiveView = { [weak model] driver in
            let cache = BrowserSurfaceCache.shared
            let existing = cache.existingLiveView(forKey: liveKey)
            guard let url = model?.tabs.first(where: { $0.id == tabID })?.url ?? existing?.webView.url else { return existing }
            return cache.drivenLiveView(
                forKey: liveKey,
                building: WebSectionSpec(url: url, selector: selector, dataStoreKey: dataStoreKey, title: title),
                by: driver)
        }
        model.activeLiveView = { [weak model] in model?.liveView(drivenBy: "surface") }
        // What a `body` reads (a header's load status): the page if there is one, never a rebuilt one and never a use of the page.
        model.peekLiveView = { BrowserSurfaceCache.shared.peekLiveView(forKey: liveKey) }
    }

    // MARK: - Model wiring

    /// Wire the shared model to `live` for `tab`:
    ///   - `bind(to:)` sets up Combine KVO to mirror canGoBack/canGoForward/urlDraft.
    ///   - `syncZoom(from:)` reads the tab's pageZoom into `model.zoomPercent`.
    ///   - `activeLiveView` closure lets model find/zoom methods reach the current webview.
    ///   - `onURLChange` tracks in-page navigation onto the tab's URL record.
    ///
    /// Called on `.onAppear` (initial) and on `.onChange(of: model.activeTabId)`
    /// (tab switch) — mirroring `BrowserActiveTab`'s wiring pattern.
    private func wireModel(to live: WebSectionLiveView, tab: BrowserTab) {
        model.bind(to: live.webView)
        model.syncZoom(from: live.webView)
        wireDriver(tab: tab)
        let liveKey = tabLiveKey(for: tab.id)
        // Another device moved a tab (the shared address): its page here, if it has one yet, shows it.
        let prefix = cacheKey
        model.showInTab = { id, url in
            let key = "\(prefix):\(id)"
            if let page = BrowserSurfaceCache.shared.existingLiveView(forKey: key) {
                page.show(url)
            } else {
                // No page (given up for being unseen): the tab's own address, which the model has just updated, is where it opens.
                BrowserSurfaceCache.shared.forgetResumeURL(forKey: key)
            }
        }
        // Track in-page navigation (link clicks, SPA pushState) onto the tab's
        // URL so a remount or tab-template restore reopens the actual visited page.
        live.onURLChange = { [weak model] landed in
            guard let model,
                  let current = model.tabs.first(where: { $0.id == tab.id }),
                  current.url != landed
            else { return }
            // A popup tab opens as "New Tab" with no address: it takes its host once it lands.
            model.updateTab(tab.id, title: current.title == "New Tab" ? landed.host : nil, url: landed)
        }
    }
}
