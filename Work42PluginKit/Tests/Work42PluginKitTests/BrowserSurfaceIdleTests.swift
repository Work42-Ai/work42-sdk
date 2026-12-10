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

    @Test func aPageGivenUpIsGoneFromTheCacheAndBuiltAgainOnRequest() {
        let cache = BrowserSurfaceCache()
        let first = cache.liveView(forKey: "s/w:tab1", building: spec())
        #expect(cache.existing(forKey: "s/w:tab1") === first)

        first.onIdleUnload?(first)

        #expect(first.isTornDown)
        #expect(cache.existing(forKey: "s/w:tab1") == nil)
        #expect(cache.existingLiveView(forKey: "s/w:tab1") == nil)

        let second = cache.liveView(forKey: "s/w:tab1", building: spec())
        #expect(second !== first && !second.isTornDown)
        #expect(cache.liveView(forKey: "s/w:tab1", building: spec()) === second)
    }

    @Test func aPageNeverShownComesBackAtTheSpecAddress() {
        // Nothing loaded (the load waits for a window), so there is no address to resume: the spec's is used.
        let cache = BrowserSurfaceCache()
        let first = cache.liveView(forKey: "s/w:tab1", building: spec("start"))
        #expect(first.resumeURL == nil)
        first.onIdleUnload?(first)
        let second = cache.liveView(forKey: "s/w:tab1", building: spec("start"))
        #expect(second.isHeld, "built again from the spec; its first load waits for a window")
    }

    @Test func aDriverGetsAPageRebuiltWithItsFirstLoadStarted() {
        let cache = BrowserSurfaceCache()
        let first = cache.liveView(forKey: "s/w:tab1", building: spec())
        first.onIdleUnload?(first)

        let driven = cache.drivenLiveView(forKey: "s/w:tab1", building: spec())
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
