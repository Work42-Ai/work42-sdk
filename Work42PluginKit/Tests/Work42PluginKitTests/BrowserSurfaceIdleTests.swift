import Foundation
import Testing
import WebKit
import Work42UI
@testable import Work42PluginKit

// WOR-1070: a surface's page that nobody has looked at or driven is given up by `WebViewIdleReaper`; the surface keeps its model and
// its tabs, and the next request builds the page again.
@MainActor
struct BrowserSurfaceIdleTests {

    private func spec(_ path: String = "a") -> WebSectionSpec {
        WebSectionSpec(url: URL(string: "http://127.0.0.1:1/\(path)")!, selector: "", dataStoreKey: "idle-test", ephemeral: true)
    }

    /// A page that loaded something (a local file): one that never loaded holds nothing and is kept, not given up.
    private func loadedSpec() throws -> WebSectionSpec {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("idle-\(UUID().uuidString).html")
        try "<html><body>idle</body></html>".write(to: file, atomically: true, encoding: .utf8)
        return WebSectionSpec(url: file, selector: "", dataStoreKey: "idle-test", ephemeral: true)
    }

    private func loaded(_ live: WebSectionLiveView) async throws {
        live.startHeldLoadForDriving()
        for _ in 0..<400 where live.resumeURL == nil { try await Task.sleep(for: .milliseconds(25)) }
    }

    @Test func aPageGivenUpIsGoneFromTheCacheAndBuiltAgainOnRequest() async throws {
        let cache = BrowserSurfaceCache()
        let spec = try loadedSpec()
        let first = cache.liveView(forKey: "s/w:tab1", building: spec)
        #expect(cache.existing(forKey: "s/w:tab1") === first)
        try await loaded(first)
        #expect(first.resumeURL != nil)

        first.onIdleUnload?(first)

        #expect(first.isTornDown)
        #expect(cache.existing(forKey: "s/w:tab1") == nil)
        #expect(cache.existingLiveView(forKey: "s/w:tab1") == nil)

        let second = cache.liveView(forKey: "s/w:tab1", building: spec)
        #expect(second !== first && !second.isTornDown)
        #expect(cache.liveView(forKey: "s/w:tab1", building: spec) === second)
    }

    @Test func aPageThatNeverLoadedIsKeptAtItsSpecAddress() {
        // Nothing loaded (the load waits for the screen): it holds no process, its held load is the address to come back to, and
        // giving it up only made the surface build it again at once (WOR-1082).
        let cache = BrowserSurfaceCache()
        let first = cache.liveView(forKey: "s/w:tab1", building: spec("start"))
        #expect(first.resumeURL == nil)
        first.onIdleUnload?(first)
        #expect(!first.isTornDown)
        #expect(cache.liveView(forKey: "s/w:tab1", building: spec("start")) === first)
        #expect(first.isHeld, "its first load still waits for the screen")
    }

    @Test func aHiddenSurfaceThatBuildsItsPageAgainEndsWithOneUnloadedPageNotALoop() async throws {
        // The 0.0.47 loop: the reaper gives a page up, the surface's `body` (which builds a page whenever the cache has none) builds
        // another at once, the reaper gives that one up five minutes later, and so on, a new page every five minutes for ever. The
        // page built again holds its load for the screen and has nothing to give up, so the second round ends the loop.
        let cache = BrowserSurfaceCache()
        let spec = try loadedSpec()
        let first = cache.liveView(forKey: "s/w:tab1", building: spec)
        try await loaded(first)

        first.onIdleUnload?(first)                                       // round one: the loaded page goes
        let rebuilt = cache.liveView(forKey: "s/w:tab1", building: spec) // the body builds it again, unseen
        #expect(rebuilt !== first && rebuilt.isHeld && rebuilt.webView.url == nil, "not loaded: nothing on screen")

        for _ in 0..<5 {                                                 // every later round: nothing to give up, nothing rebuilt
            rebuilt.onIdleUnload?(rebuilt)
            #expect(cache.liveView(forKey: "s/w:tab1", building: spec) === rebuilt)
        }
        #expect(!rebuilt.isTornDown)
    }

    @Test func aDriverGetsAPageRebuiltWithItsFirstLoadStarted() async throws {
        let cache = BrowserSurfaceCache()
        let spec = try loadedSpec()
        let first = cache.liveView(forKey: "s/w:tab1", building: spec)
        try await loaded(first)
        first.onIdleUnload?(first)

        let driven = cache.drivenLiveView(forKey: "s/w:tab1", building: spec)
        #expect(driven != nil && driven !== first)
        #expect(driven?.isHeld == false, "no window is coming: the load starts")
        #expect(cache.existingLiveView(forKey: "s/w:tab1") === driven)
    }

    @Test func aDriverOnAPageThatIsStillThereGetsThatPage() {
        let cache = BrowserSurfaceCache()
        let page = cache.liveView(forKey: "s/w:tab1", building: spec())
        #expect(cache.drivenLiveView(forKey: "s/w:tab1", building: spec()) === page)
    }

    @Test func aPopupIsNeverGivenUp() {
        let cache = BrowserSurfaceCache()
        // A bare web view, as WebKit hands over for a window the page opened.
        let popup = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let adopted = cache.adoptLiveView(forKey: "s/w:popup", webView: popup, spec: spec("popup"))
        #expect(adopted.isAdopted)
    }

    @Test func releasingAPageAndTearingDownASurfaceForgetThePagesGivenUp() {
        let cache = BrowserSurfaceCache()
        let page = cache.liveView(forKey: "s/w:tab1", building: spec())
        page.onIdleUnload?(page)
        cache.releaseLiveView(forKey: "s/w:tab1")
        #expect(cache.existing(forKey: "s/w:tab1") == nil)

        let other = cache.liveView(forKey: "s/w:tab2", building: spec())
        other.onIdleUnload?(other)
        cache.tearDown(scopedKey: "s/w")
        #expect(cache.existing(forKey: "s/w:tab2") == nil)
    }
}
