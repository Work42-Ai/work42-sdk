import AppKit
import Foundation
import Testing
import WebKit
@testable import Work42UI

// WOR-1082: nine hidden pages stayed alive 11 to 14 minutes in a 0.0.46 run. These pin the reasons a hidden page could not be given
// up, and the report that says which reason holds each one now.
// Nested in the reaper's suite so they run one at a time with it: both change the shared reaper's `idleLimit`.
extension WebViewIdleReaperTests {
@MainActor
@Suite("Page release")
struct PageRelease {

    // MARK: The unsaved-input veto

    /// Loads `html` in a bare web view and answers what the veto script says about it.
    private func unsaved(_ html: String, focus: String? = nil) async throws -> Bool {
        let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        web.loadHTMLString("<html><body>\(html)</body></html>", baseURL: URL(string: "https://example.com/"))
        for _ in 0..<100 where web.isLoading || web.url == nil { try await Task.sleep(for: .milliseconds(50)) }
        if let focus { _ = try await web.evaluateJavaScript("document.querySelector('\(focus)').focus()") }
        return try await web.evaluateJavaScript(WebSectionLiveView.unsavedInputScript) as? Bool ?? true
    }

    @Test func aSelectShowingItsFirstOptionIsNotUnsaved() async throws {
        // No option says `selected`, so the browser picks the first: that is what every page with a dropdown looks like.
        let dropdown = "<form><select><option>One</option><option>Two</option></select></form>"
        #expect(try await unsaved(dropdown) == false)
    }

    @Test func aSelectTheUserChangedInsideAFormIsUnsaved() async throws {
        let changed = "<form><select id=s><option>One</option><option>Two</option></select></form><script>document.getElementById('s').selectedIndex = 1</script>"
        #expect(try await unsaved(changed) == true)
    }

    @Test func aSelectWithAMarkedDefaultStaysCleanUntilChanged() async throws {
        let marked = "<form><select><option>One</option><option selected>Two</option></select></form>"
        #expect(try await unsaved(marked) == false)
    }

    @Test func aToggleOutsideAFormIsTheAppsAndNotUnsaved() async throws {
        let toggle = "<input type=checkbox id=c><script>document.getElementById('c').checked = true</script>"
        #expect(try await unsaved(toggle) == false)
        let inForm = "<form><input type=checkbox id=c></form><script>document.getElementById('c').checked = true</script>"
        #expect(try await unsaved(inForm) == true)
    }

    @Test func editableContentWithTextIsUnsavedOnlyWhileItHasTheFocus() async throws {
        // A Confluence title or a Jira description is editable and always has text.
        let editable = "<div id=e contenteditable=true>Spec</div>"
        #expect(try await unsaved(editable) == false)
        #expect(try await unsaved(editable, focus: "#e") == true)
    }

    @Test func typedTextIsStillUnsaved() async throws {
        #expect(try await unsaved("<textarea id=t></textarea><script>document.getElementById('t').value = 'half a comment'</script>") == true)
        #expect(try await unsaved("<input id=i><script>document.getElementById('i').value = 'x'</script>") == true)
        #expect(try await unsaved("<input value=kept>") == false)
    }

    // MARK: Pages that never answer

    private final class Page {
        let live: WebSectionLiveView
        var givenUp = 0
        init() {
            live = WebSectionView.makeLiveView(
                spec: WebSectionSpec(url: URL(string: "http://127.0.0.1:1/")!, selector: "", dataStoreKey: "release-test", ephemeral: true))
            live.onIdleUnload = { [unowned self] page in
                givenUp += 1
                page.teardown()
            }
        }
    }

    private func withLimit(_ limit: Duration, _ body: () async throws -> Void) async rethrows {
        let reaper = WebViewIdleReaper.shared
        let before = reaper.idleLimit
        reaper.idleLimit = limit
        defer { reaper.idleLimit = before }
        try await body()
    }

    // MARK: The report

    @Test func aPageNobodyShowsIsReportedAsNotYetIdleThenGoes() async {
        await withLimit(.milliseconds(600)) {
            let page = Page()
            WebViewIdleReaper.shared.setLabel("jira", for: page.live)
            let report = WebViewIdleReaper.shared.heldReasons().first { $0.label == "jira" }
            #expect(report?.reason == "not-yet-idle")
            #expect(report?.decidedBy == "clock")
            #expect(report?.dataStoreKey == nil, "an ephemeral page keeps no data store")
            #expect((report?.remainingSeconds ?? 0) > 0)
            try? await Task.sleep(for: .milliseconds(1_500))
            #expect(page.givenUp == 1)
            #expect(WebViewIdleReaper.shared.heldReasons().first { $0.label == "jira" } == nil, "a page that is gone is not listed")
        }
    }

    @Test func aShownPageIsReportedVisibleAndAHiddenOneCountsItsHiddenTime() async {
        await withLimit(.seconds(60)) {
            let page = Page()
            WebViewIdleReaper.shared.setLabel("github:acme/repo#7", for: page.live)
            page.live.containerWindowChanged(inWindow: true)
            #expect(WebViewIdleReaper.shared.heldReasons().first { $0.label == "github:acme/repo#7" }?.reason == "visible")
            page.live.containerWindowChanged(inWindow: false)
            try? await Task.sleep(for: .milliseconds(300))
            let hidden = WebViewIdleReaper.shared.heldReasons().first { $0.label == "github:acme/repo#7" }
            #expect(hidden?.reason == "not-yet-idle")
            #expect((hidden?.hiddenSeconds ?? 0) >= 0.25)
            page.live.teardown()
        }
    }

    @Test func aPopupAndAPageNoCacheOwnsAreReportedAsNeverGivenUp() {
        let popup = Page()
        popup.live.isAdopted = true
        WebViewIdleReaper.shared.setLabel("popup", for: popup.live)
        #expect(WebViewIdleReaper.shared.heldReasons().first { $0.label == "popup" }?.reason == "adopted")
        popup.live.teardown()

        let orphan = WebSectionView.makeLiveView(
            spec: WebSectionSpec(url: URL(string: "http://127.0.0.1:1/")!, selector: "", dataStoreKey: "release-test", ephemeral: true))
        WebViewIdleReaper.shared.setLabel("orphan", for: orphan)
        #expect(WebViewIdleReaper.shared.heldReasons().first { $0.label == "orphan" }?.reason == "no-owner")
        orphan.teardown()
    }

    @Test func aRegistryPageNamesItsHoldersAndWhenItsGraceEnds() async {
        let reaper = WebViewIdleReaper.shared
        let before = reaper.demand
        let registry = DemandRegistry(observesSystemWake: false)
        reaper.demand = registry
        defer { reaper.demand = before }
        await withLimit(.seconds(60)) {
            let page = Page()
            let key = BrowserWorkspace.demandKey(scope: "session-1", tab: UUID())
            page.live.demandKey = key
            WebViewIdleReaper.shared.setLabel("browser:tab", for: page.live)

            var report = reaper.heldReasons().first { $0.pageKey == key.description }
            #expect(report?.decidedBy == "registry")
            #expect(report?.reason == "not-yet-idle", "no holder: in grace")
            #expect((report?.remainingSeconds ?? 0) > 0)

            let holder = registry.acquire(key, by: Consumer(id: "device:ipad", kind: .remote, label: "iPad"))
            report = reaper.heldReasons().first { $0.pageKey == key.description }
            #expect(report?.reason == "demand")
            #expect(report?.holders == ["remote:iPad"])

            holder.release()
            report = reaper.heldReasons().first { $0.pageKey == key.description }
            #expect(report?.reason == "not-yet-idle")
            page.live.teardown()
        }
    }

    @Test func readingTheReportDrivesNothing() async {
        await withLimit(.milliseconds(500)) {
            let page = Page()
            WebViewIdleReaper.shared.setLabel("quiet", for: page.live)
            // Reading the report, like a header reading `peekLiveView`, is not use: the page still goes on schedule.
            for _ in 0..<5 {
                _ = WebViewIdleReaper.shared.heldReasons()
                try? await Task.sleep(for: .milliseconds(200))
            }
            #expect(page.givenUp == 1)
            #expect(page.live.isHeld || page.live.isTornDown, "no load was started for it")
        }
    }

    @Test func telemetryAsksTheReaperWhyAPageIsKept() {
        let reaper = WebViewIdleReaper.shared
        #expect(Work42WebView.holdReasonProvider != nil, "the reaper wires itself to the page list")
        let before = reaper.demand
        let registry = DemandRegistry(observesSystemWake: false)
        reaper.demand = registry
        defer { reaper.demand = before }
        let page = Page()
        let key = BrowserWorkspace.demandKey(scope: "session-2", tab: UUID())
        page.live.demandKey = key
        #expect(reaper.holdCode(for: page.live.webView) == "not_loaded", "never loaded: its held first load is what is kept")
        let ipad = registry.acquire(key, by: Consumer(id: "device:ipad", kind: .remote, label: "iPad"))
        #expect(reaper.holdCode(for: page.live.webView) == "demand_remote")
        ipad.release()
        let driving = registry.acquire(key, by: Consumer(id: "drive:x", kind: .agentTool, label: "driving"))
        #expect(reaper.holdCode(for: page.live.webView) == "driven_unknown")
        driving.release()
        page.live.containerWindowChanged(inWindow: true)
        let again = registry.acquire(key, by: Consumer(id: "device:ipad2", kind: .remote, label: "iPad"))
        #expect(reaper.holdCode(for: page.live.webView) == nil, "a shown page is not held by anything")
        again.release()
        let ownerless = WebSectionView.makeLiveView(
            spec: WebSectionSpec(url: URL(string: "http://127.0.0.1:1/")!, selector: "", dataStoreKey: "release-test", ephemeral: true))
        #expect(reaper.holdCode(for: ownerless.webView) == "no_owner", "a hidden page no cache can give up says so")
        // `teardown()` lets go of the page's web view (the live view answers a shared inert one afterwards), so something outside has to
        // hold it for the reaper to see a retained page: this local does.
        let held = ownerless.webView
        ownerless.teardown()
        #expect(reaper.holdCode(for: held) == "released_retained", "torn down, and something still holds its web view")
        #expect(ownerless.webView !== held, "the live view itself no longer holds the page's web view")
        #expect(reaper.holdCode(for: WKWebView()) == "not_registered", "not a page of this reaper")
        page.live.teardown()
    }

    @Test func aLoadedHiddenPageCountsDownItsGraceInTheCode() async throws {
        let (file, cleanup) = try localPage()
        defer { cleanup() }
        let reaper = WebViewIdleReaper.shared
        let before = reaper.demand
        let registry = DemandRegistry(observesSystemWake: false)
        reaper.demand = registry
        defer { reaper.demand = before }
        try await withLimit(.seconds(60)) {
            let live = WebSectionView.makeLiveView(spec: WebSectionSpec(url: file, selector: "", dataStoreKey: "grace-code", ephemeral: true))
            live.onIdleUnload = { $0.teardown() }
            live.demandKey = BrowserWorkspace.demandKey(scope: "session-3", tab: UUID())
            live.startHeldLoadForDriving()
            for _ in 0..<400 where live.resumeURL == nil { try await Task.sleep(for: .milliseconds(25)) }
            #expect(live.resumeURL != nil)
            let code = reaper.holdCode(for: live.webView) ?? ""
            #expect(code.hasPrefix("grace_") && code.hasSuffix("s"), "loaded, nobody wants it: \(code)")
            live.teardown()
        }
    }

    // MARK: A released page is not loaded again unseen (WOR-1082, 0.0.47)

    private func localPage() throws -> (URL, () -> Void) {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("gate-\(UUID().uuidString).html")
        try "<html><body>gate</body></html>".write(to: file, atomically: true, encoding: .utf8)
        return (file, { try? FileManager.default.removeItem(at: file) })
    }

    private func mount(_ live: WebSectionLiveView, in window: NSWindow) {
        let container = CachedWebViewContainer(webView: live.webView)
        container.live = live
        live.mountMade(container)   // as the representable does: a page with a container is held for the screen
        container.frame = window.contentView!.bounds
        window.contentView!.addSubview(container)
        container.adopt()
    }

    @Test func aPageInAWindowWhoseTabIsHiddenDoesNotLoadUntilItIsShown() async throws {
        let (file, cleanup) = try localPage()
        defer { cleanup() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.orderFrontRegardless()
        let live = WebSectionView.makeLiveView(spec: WebSectionSpec(url: file, selector: "", dataStoreKey: "gate-test", ephemeral: true))
        live.visibilityChanged(false)   // `Work42View` keeps a visited tab mounted at zero opacity
        mount(live, in: window)
        // A headless test window never reports itself as on screen, so say it, as the container does for a real one.
        live.containerWindowChanged(inWindow: true)
        try await Task.sleep(for: .milliseconds(800))
        #expect(live.isHeld, "mounted in a window but not on screen: the first load waits")
        #expect(live.webView.url == nil)

        live.visibilityChanged(true)
        for _ in 0..<400 where live.webView.url == nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(!live.isHeld)
        #expect(live.webView.url != nil, "it loads the moment its tab is shown")
        live.teardown()
    }

    @Test func aPageInAWindowThatIsCoveredOrAsleepDoesNotLoad() async throws {
        let (file, cleanup) = try localPage()
        defer { cleanup() }
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 600, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        let live = WebSectionView.makeLiveView(spec: WebSectionSpec(url: file, selector: "", dataStoreKey: "gate-test", ephemeral: true))
        mount(live, in: window)
        // The tab is the front one, but the window shows nothing (covered, minimised, the screen asleep): no container reports on
        // screen. The load used to start here, so a page the reaper gave up came back unseen, every five minutes, all night.
        live.visibilityChanged(true)
        try await Task.sleep(for: .milliseconds(800))
        #expect(live.isHeld && live.webView.url == nil, "nothing is shown, so nothing loads")

        live.containerWindowChanged(inWindow: true)   // the window comes back on screen
        for _ in 0..<400 where live.webView.url == nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(live.webView.url != nil, "it loads the moment the window shows again")
        live.teardown()
    }

    @Test func aPageThatNeverLoadedIsKeptNotRebuilt() {
        // The surface's `body` builds a page again as soon as the cache lets one go; a page that never loaded holds nothing, so
        // letting it go only started the loop (a new page every five minutes).
        let store = DefaultWebSectionLiveStore()
        let spec = WebSectionSpec(url: URL(string: "http://127.0.0.1:1/never")!, selector: "", dataStoreKey: "gate-test", ephemeral: true)
        let first = store.liveView(for: spec, cacheKey: "never")
        #expect(first.isHeld && first.resumeURL == nil)
        first.onIdleUnload?(first)
        #expect(!first.isTornDown, "nothing to free")
        #expect(store.liveView(for: spec, cacheKey: "never") === first)
        store.release(cacheKey: "never")
    }

    @Test func aLookAtATabsPageNeverBuildsOne() {
        // What a hidden tab does: it looks (`existingLive`), it never builds, so a released page stays released until it is shown.
        let store = DefaultWebSectionLiveStore()
        let model = BrowserWidgetModel()
        let workspace = BrowserWorkspace(model: model, store: store)
        let url = URL(string: "http://127.0.0.1:1/hidden")!
        _ = model.openTab(url: url, title: "t", icon: "globe")
        let tab = model.tabs.last!
        #expect(workspace.existingLive(for: tab, url: url) == nil, "nothing built by looking")
        let built = workspace.live(for: tab, url: url)
        #expect(workspace.existingLive(for: tab, url: url) === built)
        store.release(cacheKey: BrowserWorkspace.cacheKey(of: tab.id))
        #expect(workspace.existingLive(for: tab, url: url) == nil, "released: a look does not bring it back")
    }

    @Test func theReleaseGraceIsTenSecondsAndTunable() throws {
        // The policy's one number: a page no window shows goes ten seconds after the last window stopped showing it.
        #expect(WebViewIdleReaper.defaultReleaseGrace == .seconds(10))
        let suite = try #require(UserDefaults(suiteName: "w42-grace-\(UUID().uuidString)"))
        #expect(WebViewIdleReaper.configuredReleaseGrace(suite) == .seconds(10))
        suite.set(3.0, forKey: WebViewIdleReaper.releaseGraceDefaultsKey)
        #expect(WebViewIdleReaper.configuredReleaseGrace(suite) == .seconds(3))
        suite.set(-5.0, forKey: WebViewIdleReaper.releaseGraceDefaultsKey)
        #expect(WebViewIdleReaper.configuredReleaseGrace(suite) == .seconds(10), "nonsense falls back to the default")
    }

    @Test func aShownPageIsNeverGivenUpAndAHiddenOneGoesAfterTheGraceFromWhenItWasLastShown() async {
        await withLimit(.milliseconds(400)) {
            let page = Page()
            page.live.containerWindowChanged(inWindow: true)
            try? await Task.sleep(for: .milliseconds(1_200))   // three graces on screen
            #expect(page.givenUp == 0, "a page a window shows is always kept")

            page.live.containerWindowChanged(inWindow: false)
            try? await Task.sleep(for: .milliseconds(200))
            #expect(page.givenUp == 0, "inside the grace, flipping back keeps it")
            page.live.containerWindowChanged(inWindow: true)
            try? await Task.sleep(for: .milliseconds(600))
            #expect(page.givenUp == 0)

            page.live.containerWindowChanged(inWindow: false)   // the clock runs from here
            try? await Task.sleep(for: .milliseconds(1_200))
            #expect(page.givenUp == 1, "hidden past the grace: released")
        }
    }

    @Test func theDriverIsNamedAndSanitized() {
        let reaper = WebViewIdleReaper.shared
        #expect(WebViewIdleReaper.sanitized("Agent") == "agent")
        #expect(WebViewIdleReaper.sanitized("device:iPad Pro/../x") == "deviceipadprox")
        #expect(WebViewIdleReaper.sanitized("") == "unknown")
        #expect(WebViewIdleReaper.sanitized(String(repeating: "a", count: 40)).count == 16)

        let page = Page()
        _ = reaper.driven(page.live, by: "agent") { nil }
        #expect(reaper.holdCode(for: page.live.webView) == "driven_agent", "a page with no registry is named for its driver")
        let report = reaper.heldReasons().first { $0.driver == "agent" }
        #expect(report != nil && (report?.drivenSecondsAgo ?? 99) < 5)
        page.live.teardown()
    }

    @Test func aModelsPeekReadsThePageWithoutCountingAsUse() {
        let model = BrowserWidgetModel()
        #expect(model.peekLiveView == nil)
        let page = Page()
        model.peekLiveView = { [weak live = page.live] in live }
        model.activeLiveView = { WebViewIdleReaper.shared.driven(page.live) { nil } }
        #expect(page.live.isHeld, "the first load waits for a window")
        #expect(model.peekLiveView?() === page.live)
        #expect(page.live.isHeld, "peeking does not start it")
        _ = model.activeLiveView?()
        #expect(!page.live.isHeld, "a driver does")
        page.live.teardown()
    }
}
}
