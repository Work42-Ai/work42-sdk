import Foundation
import Testing
import WebKit

@testable import Work42UI

// WOR-1134: a browser's pages and the demand registry. Pages are real (ephemeral, loading nothing); the registry runs on a clock
// the tests move.

/// A store that records what is released, and builds real pages that load nothing.
@MainActor
private final class RecordingStore: WebSectionLiveStore {
    var lives: [String: WebSectionLiveView] = [:]
    var released: [String] = []

    func liveView(for spec: WebSectionSpec, cacheKey: String) -> WebSectionLiveView {
        if let existing = lives[cacheKey] { return existing }
        var quiet = spec
        quiet.ephemeral = true
        let made = WebSectionView.makeLiveView(spec: quiet)
        lives[cacheKey] = made
        return made
    }

    func adopt(_ webView: WKWebView, spec: WebSectionSpec, cacheKey: String) -> WebSectionLiveView {
        let made = WebSectionView.makeLiveView(adopting: webView, spec: spec)
        lives[cacheKey] = made
        return made
    }

    func release(cacheKey: String) {
        released.append(cacheKey)
        lives[cacheKey]?.teardown()
        lives[cacheKey] = nil
    }
}

private let plainURL = URL(string: "https://example.com/")!
private let pullRequest = URL(string: "https://github.com/acme/repo/pull/7")!

@MainActor
@Suite("Browser pages and ownership")
struct BrowserPageOwnershipTests {

    private func rig() -> (store: RecordingStore, workspace: BrowserWorkspace, first: BrowserTab, second: BrowserTab) {
        let store = RecordingStore()
        let model = BrowserWidgetModel()
        let workspace = BrowserWorkspace(model: model, store: store, retainsStore: false)
        _ = model.openTab(url: plainURL, title: "Two", icon: "globe")
        return (store, workspace, model.tabs[0], model.tabs[1])
    }

    @Test("closing a tab releases its own page and every page it navigated to, such as a pull request's")
    func closeReleasesEverySlot() {
        let (store, workspace, first, second) = rig()
        _ = workspace.live(for: first, url: plainURL)
        _ = workspace.live(for: first, url: pullRequest)
        _ = workspace.live(for: second, url: plainURL)
        let pullRequestKey = URLIntentResolver.cacheKey(for: URLIntentResolver.classify(pullRequest), url: pullRequest)
        #expect(Set(store.lives.keys) == [BrowserWorkspace.cacheKey(of: first.id), pullRequestKey, BrowserWorkspace.cacheKey(of: second.id)])

        workspace.model.closeTab(first.id)
        #expect(Set(store.released) == [BrowserWorkspace.cacheKey(of: first.id), pullRequestKey])
        #expect(store.lives[BrowserWorkspace.cacheKey(of: second.id)] != nil)
    }

    @Test("a page two tabs share stays until the last of them closes")
    func sharedSlotStaysForTheOtherTab() {
        let (store, workspace, first, second) = rig()
        _ = workspace.live(for: first, url: pullRequest)
        _ = workspace.live(for: second, url: pullRequest)
        let key = URLIntentResolver.cacheKey(for: URLIntentResolver.classify(pullRequest), url: pullRequest)

        workspace.model.closeTab(first.id)
        #expect(!store.released.contains(key))
        #expect(store.lives[key] != nil)

        workspace.model.closeTab(second.id)
        #expect(store.released.contains(key))
    }

    @Test("closing the whole browser releases every tab's page")
    func releaseAllPages() {
        let (store, workspace, first, second) = rig()
        _ = workspace.live(for: first, url: plainURL)
        _ = workspace.live(for: first, url: pullRequest)
        _ = workspace.live(for: second, url: plainURL)
        workspace.releaseAllPages()
        #expect(store.lives.isEmpty)
    }

    @Test("a browser the cache owns does not keep the cache alive, and one that must does")
    func storeOwnership() {
        weak var weakStore: RecordingStore?
        var owned: BrowserWorkspace?
        do {
            let store = RecordingStore()
            weakStore = store
            owned = BrowserWorkspace(model: BrowserWidgetModel(), store: store, retainsStore: false)
        }
        #expect(weakStore == nil)
        #expect(owned != nil)

        weak var heldStore: RecordingStore?
        var retaining: BrowserWorkspace?
        do {
            let store = RecordingStore()
            heldStore = store
            retaining = BrowserWorkspace(model: BrowserWidgetModel(), store: store)
        }
        #expect(heldStore != nil)
        #expect(retaining != nil)
    }

    @Test("a page made for a tab carries the tab's demand key, so presence and devices can hold it")
    func pagesCarryTheirKey() {
        let (_, workspace, first, _) = rig()
        workspace.demandScope = "session-1"
        let live = workspace.live(for: first, url: plainURL)
        #expect(live.demandKey == BrowserWorkspace.demandKey(scope: "session-1", tab: first.id))
        #expect(live.demandKey?.description == "page/session-1/\(first.id.uuidString)")
    }
}

private let pageKey = ResourceKey(namespace: "page", scope: "s", id: "tab")

/// The reaper is shared and its limit and registry are global, so these join the reaper's own serialized suite instead of running
/// beside it, and each puts the reaper back as it found it.
extension WebViewIdleReaperTests {

    private var key: ResourceKey { pageKey }

    private final class DemandPage {
        let live: WebSectionLiveView
        var givenUp = 0
        init(key: ResourceKey?) {
            live = WebSectionView.makeLiveView(
                spec: WebSectionSpec(url: URL(string: "http://127.0.0.1:1/")!, selector: "", dataStoreKey: "page-demand", ephemeral: true))
            live.onIdleUnload = { [unowned self] page in
                givenUp += 1
                page.teardown()
            }
            live.demandKey = key
        }
    }

    private func withRegistry(_ body: (DemandRegistry, ManualDemandClock) async -> Void) async {
        // (the reaper's limit and registry are restored below)
        let reaper = WebViewIdleReaper.shared
        let clock = ManualDemandClock()
        let registry = DemandRegistry(clock: clock, observesSystemWake: false)
        let before = (reaper.demand, reaper.idleLimit, reaper.driveLease)
        reaper.demand = registry
        reaper.idleLimit = .seconds(300)
        reaper.driveLease = .seconds(30)
        defer { (reaper.demand, reaper.idleLimit, reaper.driveLease) = before }
        await body(registry, clock)
    }

    private func pass(_ registry: DemandRegistry, _ clock: ManualDemandClock, _ amount: Duration) async {
        clock.advance(by: amount)
        registry.sweep()
        await registry.settle()
    }

    @Test("a page with a key is a resource: it sleeps five minutes after nobody wants it, and a window is a hold")
    func windowIsAHold() async {
        await withRegistry { registry, clock in
            let page = DemandPage(key: key)
            #expect(WebViewIdleReaper.shared.isManagedByRegistry(page.live))
            #expect(registry.state(of: key) == .grace)

            page.live.containerWindowChanged(inWindow: true)
            await pass(registry, clock, .seconds(1_000))
            #expect(page.givenUp == 0)
            #expect(registry.state(of: key) == .awake)

            page.live.containerWindowChanged(inWindow: false)
            await pass(registry, clock, .seconds(299))
            #expect(page.givenUp == 0)
            await pass(registry, clock, .seconds(2))
            #expect(page.givenUp == 1)
            #expect(page.live.isTornDown)
        }
    }

    @Test("someone else holding the tab, an iPad or an agent, keeps a hidden page")
    func anotherHolderKeepsThePage() async {
        await withRegistry { registry, clock in
            let page = DemandPage(key: key)
            let ipad = registry.acquire(key, by: Consumer(id: "ipad", kind: .remote, label: "iPad"))
            await pass(registry, clock, .seconds(2_000))
            #expect(page.givenUp == 0)

            ipad.release()
            await pass(registry, clock, .seconds(301))
            #expect(page.givenUp == 1)
        }
    }

    @Test("an agent driving a page holds it for a lease, and the five minutes start after it")
    func drivingIsAShortLease() async {
        await withRegistry { registry, clock in
            let page = DemandPage(key: key)
            await pass(registry, clock, .seconds(250))
            _ = WebViewIdleReaper.shared.driven(page.live) { nil }
            await pass(registry, clock, .seconds(29))
            #expect(registry.isInUse(key))
            await pass(registry, clock, .seconds(2))   // the lease ran out at 30 s
            #expect(!registry.isInUse(key))
            await pass(registry, clock, .seconds(298))
            #expect(page.givenUp == 0)
            await pass(registry, clock, .seconds(3))
            #expect(page.givenUp == 1)
        }
    }

    @Test("a page given up leaves the registry, and holders that come later wait for its next page")
    func givenUpPageLeavesTheRegistry() async {
        await withRegistry { registry, clock in
            let page = DemandPage(key: key)
            await pass(registry, clock, .seconds(301))
            #expect(page.givenUp == 1)
            #expect(registry.state(of: key) == nil)

            let ipad = registry.acquire(key, by: Consumer(id: "ipad", kind: .remote, label: "iPad"))
            let rebuilt = DemandPage(key: key)   // the cache builds a page again when it is shown or driven
            #expect(registry.state(of: key) == .awake)
            await pass(registry, clock, .seconds(2_000))
            #expect(rebuilt.givenUp == 0)
            #expect(ipad.isActive)
        }
    }

    @Test("a page handed to a second tab moves its registration and its window hold to that tab's key, and stays while shown")
    func sharedPageFollowsItsNewKey() async {
        await withRegistry { registry, clock in
            let second = ResourceKey(namespace: "page", scope: key.scope, id: "second-tab")
            let page = DemandPage(key: key)
            page.live.containerWindowChanged(inWindow: true)
            #expect(registry.state(of: key) == .awake)

            page.live.demandKey = second                       // the same page, now the second tab's
            #expect(registry.state(of: key) == nil, "the old key no longer names a page")
            #expect(registry.state(of: second) == .awake, "the window's hold is on the new key")
            await pass(registry, clock, .seconds(2_000))
            #expect(page.givenUp == 0, "a page on screen is never given up")

            page.live.containerWindowChanged(inWindow: false)
            await pass(registry, clock, .seconds(299))
            #expect(page.givenUp == 0)
            await pass(registry, clock, .seconds(2))
            #expect(page.givenUp == 1, "once hidden, the five minutes run on the new key")
        }
    }

    @Test("a tab the host hides is no window hold: the page sleeps five minutes later, and showing it holds it again")
    func hiddenTabIsNoHold() async {
        await withRegistry { registry, clock in
            let page = DemandPage(key: key)
            page.live.containerWindowChanged(inWindow: true)
            page.live.visibilityChanged(true)
            await pass(registry, clock, .seconds(1_000))
            #expect(page.givenUp == 0)
            #expect(registry.state(of: key) == .awake)

            page.live.visibilityChanged(false)   // still in a window, at zero opacity
            await pass(registry, clock, .seconds(299))
            #expect(page.givenUp == 0)
            await pass(registry, clock, .seconds(2))
            #expect(page.givenUp == 1, "a hidden tab does not keep its page")
        }
    }

    @Test("an iPad or an agent holding a tab keeps its page while the Mac's window hides it, and it goes when they let go")
    func remoteHolderKeepsAPageTheMacHides() async {
        await withRegistry { registry, clock in
            let page = DemandPage(key: key)
            page.live.containerWindowChanged(inWindow: true)
            let ipad = registry.acquire(key, by: Consumer(id: "ipad", kind: .remote, label: "iPad"))
            page.live.visibilityChanged(false)
            await pass(registry, clock, .seconds(2_000))
            #expect(page.givenUp == 0, "the iPad is looking at it")

            ipad.release()
            await pass(registry, clock, .seconds(299))
            #expect(page.givenUp == 0)
            await pass(registry, clock, .seconds(2))
            #expect(page.givenUp == 1)
        }
    }

    @Test("a page that loses its key goes back to the reaper's own clock, and a shown page is not given up")
    func pageLosingItsKey() async {
        await withRegistry { registry, clock in
            let page = DemandPage(key: key)
            page.live.containerWindowChanged(inWindow: true)
            page.live.demandKey = nil
            #expect(!WebViewIdleReaper.shared.isManagedByRegistry(page.live))
            #expect(registry.state(of: key) == nil)
            await pass(registry, clock, .seconds(2_000))
            #expect(page.givenUp == 0)
        }
    }

    @Test("a page without a key keeps the reaper's own clock")
    func unkeyedPagesKeepTheOldWay() async {
        await withRegistry { registry, _ in
            let page = DemandPage(key: nil)
            #expect(!WebViewIdleReaper.shared.isManagedByRegistry(page.live))
            #expect(WebViewIdleReaper.shared.isWatching(page.live))
            #expect(registry.snapshot().isEmpty)
            page.live.teardown()
        }
    }
}
