// BrowserWorkspace.swift — the tab and live-view logic of the Browser widget, once, for every platform (WOR-599).
//
// `BrowserWidgetModel` holds the tabs, the address, back/forward, find and zoom; `WebSectionLiveView` is a page. What joins
// them is this: which live view a tab shows, how a Jira or GitHub PR address gets its preset and its own slot, how a tab's
// first address is pinned so its view is never rebuilt when the person navigates, how a window a page opens becomes a tab, and
// what closing a tab releases. The Mac's `BrowserWidgetView` and the iPad's browser both compose it, each over its own store
// of live views (`WebSectionLiveStore`), so a fix here is a fix on both.

import Observation
import os
import SwiftUI
import WebKit

/// Where a browser keeps its live views: one per cache slot, alive until released. The Mac's `LiveWidgetBackends` is one; a
/// device with no such cache uses `DefaultWebSectionLiveStore`.
@MainActor
public protocol WebSectionLiveStore: AnyObject {
    /// The view in `cacheKey`, built from `spec` on first use and rebuilt when the spec changes (an adopted popup keeps its view).
    func liveView(for spec: WebSectionSpec, cacheKey: String) -> WebSectionLiveView
    /// Stores a popup web view WebKit created as the live view at `cacheKey`, loading nothing.
    func adopt(_ webView: WKWebView, spec: WebSectionSpec, cacheKey: String) -> WebSectionLiveView
    /// Tears down and forgets the view in `cacheKey`.
    func release(cacheKey: String)
    /// The view in `cacheKey` if there is one: a look, never a build (a hidden tab must not build a page, WOR-1082).
    func existingLiveView(cacheKey: String) -> WebSectionLiveView?
}

public extension WebSectionLiveStore {
    /// A store that cannot look says there is none.
    func existingLiveView(cacheKey: String) -> WebSectionLiveView? { nil }
}

@MainActor
public final class DefaultWebSectionLiveStore: WebSectionLiveStore {
    private var lives: [String: WebSectionLiveView] = [:]
    private var specs: [String: WebSectionSpec] = [:]
    private var adopted: Set<String> = []
    /// Where each page `WebViewIdleReaper` gave up was, so the page built next time opens there.
    private var resumeURLs: [String: URL] = [:]

    public init() {}

    public func liveView(for spec: WebSectionSpec, cacheKey: String) -> WebSectionLiveView {
        // Never hand back a page that was torn down: it can no longer load, and showing it is the empty tile of 0.0.50.
        if let existing = lives[cacheKey], !existing.isTornDown, specs[cacheKey] == spec || adopted.contains(cacheKey) { return existing }
        lives[cacheKey]?.teardown()
        // A page given up for being unseen comes back where it was, unless the spec itself changed meanwhile.
        var built = spec
        if let url = resumeURLs.removeValue(forKey: cacheKey), specs[cacheKey] == spec { built.url = url }
        let made = WebSectionView.makeLiveView(spec: built)
        made.onIdleUnload = { [weak self] live in self?.giveUp(live, cacheKey: cacheKey) }
        lives[cacheKey] = made
        specs[cacheKey] = spec
        return made
    }

    public func adopt(_ webView: WKWebView, spec: WebSectionSpec, cacheKey: String) -> WebSectionLiveView {
        lives[cacheKey]?.teardown()
        let made = WebSectionView.makeLiveView(adopting: webView, spec: spec)
        made.isAdopted = true
        lives[cacheKey] = made
        specs[cacheKey] = spec
        adopted.insert(cacheKey)
        resumeURLs[cacheKey] = nil
        return made
    }

    public func existingLiveView(cacheKey: String) -> WebSectionLiveView? { lives[cacheKey].flatMap { $0.isTornDown ? nil : $0 } }

    public func release(cacheKey: String) {
        lives[cacheKey]?.teardown()
        lives[cacheKey] = nil
        specs[cacheKey] = nil
        adopted.remove(cacheKey)
        resumeURLs[cacheKey] = nil
    }

    /// `WebViewIdleReaper` is giving the page up: its address is kept (and its spec, so the next request builds it again), the web
    /// view and the process behind it go.
    private func giveUp(_ live: WebSectionLiveView, cacheKey: String) {
        guard lives[cacheKey] === live else { return }
        // A page that never loaded holds nothing and its held load is the address to come back to (WOR-1082).
        guard live.resumeURL != nil || !live.isHeld else { return }
        resumeURLs[cacheKey] = live.resumeURL
        live.teardown()
        lives[cacheKey] = nil
    }
}

@MainActor
@Observable
public final class BrowserWorkspace {
    public let model: BrowserWidgetModel
    /// Where the live views are kept. Held weakly when the store owns this workspace (`retainsStore: false`): the Mac's cache keeps
    /// every workspace it makes, so a strong reference back would keep the cache, and every page in it, alive for good.
    @ObservationIgnored private weak var weakStore: (any WebSectionLiveStore)?
    @ObservationIgnored private var strongStore: (any WebSectionLiveStore)?
    /// Stands in if the store that owned this workspace is gone; a workspace never outlives its owner in practice.
    @ObservationIgnored private lazy var orphanStore: any WebSectionLiveStore = DefaultWebSectionLiveStore()
    private var store: any WebSectionLiveStore { weakStore ?? strongStore ?? orphanStore }
    /// The session (or other scope) this browser's pages belong to, for the demand registry: a tab's page is the resource
    /// `page/<scope>/<tab id>`, the key presence and the devices hold when they look at that tab. Nil: pages are not in the registry.
    @ObservationIgnored public var demandScope: String?
    /// Every cache slot a tab's pages have lived in: a plain tab's own slot and the slot of each Jira or GitHub PR address it went
    /// to. Closing the tab releases all of them.
    @ObservationIgnored private var pageKeys: [UUID: Set<String>] = [:]
    /// A data store key for plain pages, to keep a device's logins apart per Mac; nil is the shared `browser` store.
    @ObservationIgnored private let genericDataStoreKey: String?
    /// A CSS selector a custom widget isolates on its plain pages (a Jira or GitHub address keeps its own preset); nil or empty
    /// shows the whole page.
    @ObservationIgnored private let genericSelector: String?
    /// Keeps every page's data store apart per owner (a device's account): each persistent store key gets `@<scope>` appended, the
    /// Jira and GitHub PR presets and plain pages alike. Nil leaves the keys as they are.
    @ObservationIgnored private let dataStoreScope: String?
    /// The URL each tab's web view was first built with. A tab that navigates keeps its view, so the pin does not move.
    public private(set) var pins: [UUID: URL] = [:]

    /// The data store key `key` becomes inside `scope`: one stable name per (key, scope), so a scope's logins are never another's.
    public static func scoped(_ key: String, scope: String) -> String { "\(key)@\(scope)" }

    /// Joins `model` to `store`: wires the new-tab and close-tab callbacks, makes sure there is a tab to type into, and pins
    /// the addresses the tabs already have.
    public init(
        model: BrowserWidgetModel, store: any WebSectionLiveStore, genericDataStoreKey: String? = nil, genericSelector: String? = nil,
        dataStoreScope: String? = nil, retainsStore: Bool = true
    ) {
        self.model = model
        if retainsStore { strongStore = store } else { weakStore = store }
        self.genericDataStoreKey = genericDataStoreKey
        self.genericSelector = genericSelector
        self.dataStoreScope = dataStoreScope
        model.onNewTab = { [weak model] in _ = model?.openTab(url: nil, title: "New Tab", icon: "globe") }
        model.onTabClosed = { [weak self] id in self?.release(tab: id) }
        model.showInTab = { [weak self] id, url in self?.show(url, inTab: id) }
        if model.tabs.isEmpty {
            _ = model.openTab(url: model.url, title: model.url?.host ?? "New Tab", icon: "globe")
        }
        syncPins()
    }

    public var activeTab: BrowserTab? {
        if let id = model.activeTabId, let tab = model.tabs.first(where: { $0.id == id }) { return tab }
        return model.tabs.first
    }

    /// The address a tab shows: its pin, else its own URL (a tab that already has one must not read as empty before the pin).
    public func shownURL(for tab: BrowserTab) -> URL? { pins[tab.id] ?? tab.url }

    /// The live view of the active tab, if it has a page.
    public var activeLive: WebSectionLiveView? {
        guard let tab = activeTab, let url = shownURL(for: tab) else { return nil }
        return live(for: tab, url: url)
    }

    /// Pins the first URL of any tab that has one, and drops the pins of closed tabs.
    public func syncPins() {
        var next = pins
        for tab in model.tabs where next[tab.id] == nil {
            if let url = tab.url { next[tab.id] = url }
        }
        let alive = Set(model.tabs.map(\.id))
        next = next.filter { alive.contains($0.key) }
        if next != pins { pins = next }
    }

    /// The live view for `tab` at `url`: a Jira or GitHub PR address gets its preset (and its own slot, sharing that app's
    /// login); anything else is a plain page in this tab's slot. Also keeps the tab's address and its popups in step.
    public func live(for tab: BrowserTab, url: URL) -> WebSectionLiveView {
        let (spec, key) = slot(for: tab, url: url)
        pageKeys[tab.id, default: []].insert(key)
        let live = store.liveView(for: spec, cacheKey: key)
        builtKeys.insert(key)
        // A page that is not the one this tab showed before (the reaper gave the old one up and a driver or a shown-again signal built
        // this) has to be put on screen: the views that read `pageEpoch` run again. Deferred, because this can run inside a `body`.
        let id = ObjectIdentifier(live)
        if let previous = lastLiveIDs.updateValue(id, forKey: key), previous != id { bumpPageEpoch() }
        WebViewIdleReaper.shared.setLabel(key, for: live)
        if let demandScope { live.demandKey = Self.demandKey(scope: demandScope, tab: tab.id) }
        // A page the person clicked to (not typed) is kept on the tab, so a restored tab reopens the real page.
        live.onURLChange = { [weak model] landed in
            guard let model, let current = model.tabs.first(where: { $0.id == tab.id }), current.url != landed else { return }
            // A popup tab opens as "New Tab" at about:blank: it takes its host once it lands.
            model.updateTab(tab.id, title: current.title == "New Tab" ? landed.host : nil, url: landed)
        }
        // A window the page opens becomes a tab next to this one (sign-in popups, target=_blank).
        live.popupHandler = { [weak self] popup in self?.adoptPopup(popup, openedBy: tab) ?? false }
        return live
    }

    /// The page `tab` has at `url` if there is one: a look, never a build. A tab nobody shows reads this, so a page the reaper gave
    /// up is not made again until the tab is shown (WOR-1082).
    public func existingLive(for tab: BrowserTab, url: URL) -> WebSectionLiveView? {
        store.existingLiveView(cacheKey: slot(for: tab, url: url).key)
    }

    // MARK: A page that was given up comes back (0.0.50 follow-up)

    /// Bumped whenever a tab's page is replaced by another (rebuilt after the reaper gave it up): a view that reads it runs again and
    /// shows the page that exists now, instead of the web view that was freed. Observed; written only from a later turn.
    public private(set) var pageEpoch = 0
    @ObservationIgnored private var epochBumpPending = false
    @ObservationIgnored private var builtKeys: Set<String> = []
    @ObservationIgnored private var lastLiveIDs: [String: ObjectIdentifier] = [:]
    @ObservationIgnored private var governors: [UUID: WebSectionRemountGovernor] = [:]
    @ObservationIgnored private var retryTasks: [UUID: Task<Void, Never>] = [:]
    /// When no window last showed each tab's page (set by `pageHidden`), to tell a short absence from a long one.
    @ObservationIgnored private var unseenSince: [UUID: ContinuousClock.Instant] = [:]

    private func bumpPageEpoch() {
        guard !epochBumpPending else { return }
        epochBumpPending = true
        DispatchQueue.main.async { [weak self] in
            self?.epochBumpPending = false
            self?.pageEpoch += 1
        }
    }

    /// Whether `tab` had a page that is gone now (given up for being unseen, or torn down): its tile shows the placeholder and the
    /// chrome stays usable. A tab that never had a page is not released, it is just not built yet.
    public func isReleased(_ tab: BrowserTab, url: URL) -> Bool {
        let key = slot(for: tab, url: url).key
        guard builtKeys.contains(key) else { return false }
        guard let page = store.existingLiveView(cacheKey: key) else { return true }
        return page.isTornDown
    }

    /// The page a driver acts on for `tab`: the page, rebuilt at the tab's address if it was given up. The person's own Reload is a
    /// fresh start for the automatic retries.
    public func drivenLive(for tab: BrowserTab, by driver: String) -> WebSectionLiveView? {
        guard let url = shownURL(for: tab) else { return nil }
        if driver == "user" { governors[tab.id] = nil }
        return live(for: tab, url: url)
    }

    /// The tab's page stopped being on screen (the app went to the background, the window was covered, another tab came to the front).
    public func pageHidden(_ tab: BrowserTab) {
        if unseenSince[tab.id] == nil { unseenSince[tab.id] = .now }
    }

    /// The tab's page may be on screen again (the app came back to the front, the window was uncovered, the tab was selected, its tile
    /// was mounted). A page that is gone, torn down or failed is built or reloaded again by itself, as `WebSectionRemountPolicy` says:
    /// no user action. Safe to call as often as signals come: it is debounced, retried with backoff a few times, and then leaves the
    /// error to Reload.
    public func pageShownAgain(_ tab: BrowserTab) {
        guard let url = shownURL(for: tab) else { return }
        let key = slot(for: tab, url: url).key
        let page = builtKeys.contains(key) ? store.existingLiveView(cacheKey: key).flatMap { $0.isTornDown ? nil : $0 } : nil
        // Never built is the first build, not a comeback: the host's `body` makes it.
        guard builtKeys.contains(key) else { return }
        let failed: Bool = { if case .failed = page?.status { return true }; return false }()
        let unseen = unseenSince[tab.id].map { ContinuousClock.now - $0 } ?? .seconds(1_000_000_000)
        switch WebSectionRemountPolicy.decide(pageExists: page != nil, looksBroken: failed, unseenFor: unseen) {
        case .reshow:
            unseenSince[tab.id] = nil
            if page?.status == .loaded { governors[tab.id] = nil }
        case .remount:
            attemptRemount(tab, url: url, page: page)
        }
    }

    private func attemptRemount(_ tab: BrowserTab, url: URL, page: WebSectionLiveView?) {
        var governor = governors[tab.id] ?? WebSectionRemountGovernor()
        let verdict = governor.requestAutomatic()
        governors[tab.id] = governor
        switch verdict {
        case .allow:
            retryTasks[tab.id]?.cancel()
            retryTasks[tab.id] = nil
            unseenSince[tab.id] = nil
            if let page { page.reload() } else { _ = live(for: tab, url: url) }
            bumpPageEpoch()
        case .wait(let delay):
            guard retryTasks[tab.id] == nil else { return }
            retryTasks[tab.id] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                self.retryTasks[tab.id] = nil
                self.pageShownAgain(tab)
            }
        case .exhausted:
            Self.log.notice("page of a tab is not rebuilt again by itself: \(WebSectionRemountGovernor.maxAutomaticAttempts, privacy: .public) attempts in a row; Reload retries")
        }
    }

    private static let log = Logger(subsystem: "com.work42.browser", category: "remount")

    private func slot(for tab: BrowserTab, url: URL) -> (spec: WebSectionSpec, key: String) {
        let intent = URLIntentResolver.classify(url)
        var spec = URLIntentResolver.spec(for: intent, url: url)
        let key: String
        switch intent {
        case .githubPR, .jira:
            key = URLIntentResolver.cacheKey(for: intent, url: url)
        case .generic:
            key = Self.cacheKey(of: tab.id)
            if let genericDataStoreKey { spec.dataStoreKey = genericDataStoreKey }
            if let genericSelector, !genericSelector.isEmpty { spec.selector = genericSelector }
        @unknown default:
            key = Self.cacheKey(of: tab.id)
            if let genericDataStoreKey { spec.dataStoreKey = genericDataStoreKey }
            if let genericSelector, !genericSelector.isEmpty { spec.selector = genericSelector }
        }
        applyScope(to: &spec)
        return (spec, key)
    }

    /// Moves a persistent spec into this workspace's scope; an ephemeral spec has no store to scope.
    private func applyScope(to spec: inout WebSectionSpec) {
        guard let dataStoreScope, !spec.ephemeral else { return }
        spec.dataStoreKey = Self.scoped(spec.dataStoreKey, scope: dataStoreScope)
    }

    /// The cache slot of a plain tab's page.
    public static func cacheKey(of tab: UUID) -> String { "browser:\(tab)" }

    /// The demand resource of a tab's page: what a device that looks at the tab, or an agent that acts on it, holds.
    public static func demandKey(scope: String, tab: UUID) -> ResourceKey {
        ResourceKey(namespace: "page", scope: scope, id: tab.uuidString)
    }

    /// Typing an address loads it in the active tab's own view; an empty tab builds its view from it.
    public func navigate(to url: URL) {
        guard let tab = activeTab else { return }
        if pins[tab.id] != nil { activeLive?.load(url) } else { syncPins() }
    }

    /// Another device moved tab `id` to `url`: its page (built if it had none yet) shows it.
    private func show(_ url: URL, inTab id: UUID) {
        guard let tab = model.tabs.first(where: { $0.id == id }), let shown = shownURL(for: tab) else { return }
        live(for: tab, url: pins[id] ?? shown).show(url)
    }

    /// A page in `opener` opened a window: it becomes the tab right after it, backed by the web view WebKit made, so
    /// `window.opener` keeps working. `window.close()` closes the tab and returns to the opener.
    private func adoptPopup(_ popup: PolicyWebView, openedBy opener: BrowserTab) -> Bool {
        let id = UUID()
        // The popup's own request decides what loads; the tab needs a URL to render at all, and the page's real address
        // replaces this one as soon as it lands.
        let blank = URL(string: "about:blank")!
        var spec = URLIntentResolver.spec(for: URLIntentResolver.classify(blank), url: blank)
        // The popup's web view already shares its opener's store; the spec's key is what the live view reports it by.
        if let genericDataStoreKey { spec.dataStoreKey = genericDataStoreKey }
        applyScope(to: &spec)
        pageKeys[id, default: []].insert(Self.cacheKey(of: id))
        let live = store.adopt(popup, spec: spec, cacheKey: Self.cacheKey(of: id))
        live.onClose = { [weak self] in
            // WebKit is inside its own close callback: let it return before the view is torn down.
            DispatchQueue.main.async {
                guard let self else { return }
                self.model.closeTab(id)
                if self.model.tabs.contains(where: { $0.id == opener.id }) { self.model.selectTab(opener.id) }
            }
        }
        model.openTab(id: id, url: blank, title: "New Tab", icon: "globe", after: opener.id)
        return true
    }

    /// The browser itself is going (its widget was closed): every page of every tab goes, whatever slot it is in.
    public func releaseAllPages() {
        var keys = pageKeys.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for tab in model.tabs { keys.insert(Self.cacheKey(of: tab.id)) }
        pageKeys = [:]
        for key in keys { store.release(cacheKey: key); builtKeys.remove(key); lastLiveIDs[key] = nil }
        retryTasks.values.forEach { $0.cancel() }
        retryTasks = [:]
        syncPins()
    }

    /// A tab closed: every page it had goes, the plain page and the Jira or GitHub PR pages it navigated to, except a slot another
    /// tab of this browser still uses (two tabs on one PR share its page).
    private func release(tab id: UUID) {
        var keys = pageKeys.removeValue(forKey: id) ?? []
        keys.insert(Self.cacheKey(of: id))
        let inUse = pageKeys.values.reduce(into: Set<String>()) { $0.formUnion($1) }
        for key in keys where !inUse.contains(key) { store.release(cacheKey: key); builtKeys.remove(key); lastLiveIDs[key] = nil }
        retryTasks.removeValue(forKey: id)?.cancel()
        governors[id] = nil
        unseenSince[id] = nil
        syncPins()
    }
}
