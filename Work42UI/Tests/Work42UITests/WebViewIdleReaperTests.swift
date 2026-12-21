import Foundation
import Testing
import WebKit
@testable import Work42UI

// WOR-1070: a page nobody has looked at or driven for two minutes is given up (here, a fifth of a second), and only the page.
// The reaper is shared, so these run one at a time and put its limit back.
@MainActor
@Suite(.serialized)
struct WebViewIdleReaperTests {

    /// A page that loads nothing (the load waits for a window that never comes), with a counter for the times it is given up.
    private final class Page {
        let live: WebSectionLiveView
        var givenUp = 0
        init() {
            live = WebSectionView.makeLiveView(
                spec: WebSectionSpec(url: URL(string: "http://127.0.0.1:1/")!, selector: "", dataStoreKey: "reaper-test", ephemeral: true))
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

    private func wait(_ milliseconds: Int) async { try? await Task.sleep(for: .milliseconds(milliseconds)) }

    @Test func aPageInNoWindowIsGivenUpAfterTheLimit() async {
        await withLimit(.milliseconds(150)) {
            let page = Page()
            #expect(page.givenUp == 0)
            await wait(500)
            #expect(page.givenUp == 1)
            #expect(page.live.isTornDown)
        }
    }

    @Test func aPageInAWindowIsKeptForAsLongAsItIsThere() async {
        await withLimit(.milliseconds(800)) {
            let page = Page()
            page.live.containerWindowChanged(inWindow: true)
            await wait(1200)
            #expect(page.givenUp == 0 && !page.live.isTornDown)

            // The window goes: the clock starts then, not before.
            page.live.containerWindowChanged(inWindow: false)
            await wait(200)
            #expect(page.givenUp == 0)
            await wait(1500)
            #expect(page.givenUp == 1)
        }
    }

    @Test func comingBackBeforeTheLimitKeepsThePage() async {
        await withLimit(.milliseconds(800)) {
            let page = Page()
            page.live.containerWindowChanged(inWindow: true)
            page.live.containerWindowChanged(inWindow: false)
            await wait(250)
            page.live.containerWindowChanged(inWindow: true)
            await wait(1200)
            #expect(page.givenUp == 0)
            page.live.containerWindowChanged(inWindow: false)
        }
    }

    @Test func aRemountWithTwoContainersCountsAsOnePageOnScreen() async {
        await withLimit(.milliseconds(150)) {
            let page = Page()
            // The new mount gets its window before the old one lets go of its own.
            page.live.containerWindowChanged(inWindow: true)
            page.live.containerWindowChanged(inWindow: true)
            page.live.containerWindowChanged(inWindow: false)
            await wait(500)
            #expect(page.givenUp == 0, "one container is still in a window")
            page.live.containerWindowChanged(inWindow: false)
            await wait(500)
            #expect(page.givenUp == 1)
        }
    }

    @Test func touchingAPagePostponesGivingItUp() async {
        await withLimit(.milliseconds(800)) {
            let page = Page()
            await wait(400)
            WebViewIdleReaper.shared.touch(page.live)
            await wait(500)   // 900 ms in: past the limit, but only 500 ms since the touch
            #expect(page.givenUp == 0)
            await wait(1500)
            #expect(page.givenUp == 1)
        }
    }

    @Test func aPopupPageIsNeverGivenUp() async {
        await withLimit(.milliseconds(100)) {
            let page = Page()
            page.live.isAdopted = true
            await wait(400)
            #expect(page.givenUp == 0 && !page.live.isTornDown)
        }
    }

    @Test func aPageNoCacheOwnsIsLeftAlone() async {
        await withLimit(.milliseconds(100)) {
            let live = WebSectionView.makeLiveView(
                spec: WebSectionSpec(url: URL(string: "http://127.0.0.1:1/")!, selector: "", dataStoreKey: "reaper-test", ephemeral: true))
            await wait(400)
            #expect(!live.isTornDown)
        }
    }

    @Test func aPageTornDownByItsCacheIsNotGivenUpAgain() async {
        await withLimit(.milliseconds(100)) {
            let page = Page()
            page.live.teardown()   // released by its cache first
            await wait(400)
            #expect(page.givenUp == 0)
        }
    }

    // MARK: A tab the host keeps mounted but hides (WOR-1153)

    @Test func aPageInAWindowWhoseTabIsHiddenIsGivenUp() async {
        await withLimit(.milliseconds(150)) {
            let page = Page()
            page.live.containerWindowChanged(inWindow: true)
            page.live.visibilityChanged(false)   // `Work42View` keeps a visited tab mounted at zero opacity
            await wait(600)
            #expect(page.givenUp == 1, "in a window, but not on screen")
        }
    }

    @Test func aPageWhoseTabShowsAgainBeforeTheLimitIsKept() async {
        await withLimit(.milliseconds(800)) {
            let page = Page()
            page.live.containerWindowChanged(inWindow: true)
            page.live.visibilityChanged(false)
            await wait(300)
            page.live.visibilityChanged(true)
            await wait(1_200)
            #expect(page.givenUp == 0)
            page.live.containerWindowChanged(inWindow: false)
        }
    }

    @Test func aHostThatNeverSaysAnythingCountsAsVisible() async {
        await withLimit(.milliseconds(150)) {
            let page = Page()
            page.live.containerWindowChanged(inWindow: true)
            await wait(600)
            #expect(page.givenUp == 0, "a plain mount in a window stays")
            page.live.containerWindowChanged(inWindow: false)
        }
    }

    // MARK: Driving

    @Test func aDriverGetsTheLivePageAndKeepsItAlive() async {
        await withLimit(.milliseconds(800)) {
            let page = Page()
            var rebuilt = false
            await wait(400)
            let found = WebViewIdleReaper.shared.driven(page.live) { rebuilt = true; return nil }
            #expect(found === page.live)
            #expect(!rebuilt)
            await wait(500)   // 900 ms in: past the limit, but only 500 ms since driving
            #expect(page.givenUp == 0, "driving counted as use")
        }
    }

    @Test func aDriverRebuildsAPageThatWasGivenUp() async {
        await withLimit(.milliseconds(100)) {
            let page = Page()
            await wait(400)
            #expect(page.live.isTornDown)

            let fresh = Page()
            let found = WebViewIdleReaper.shared.driven(page.live) { fresh.live }
            #expect(found === fresh.live)
            #expect(WebViewIdleReaper.shared.isWatching(fresh.live), "the rebuilt page is under watch again")
        }
    }

    @Test func aDriverWithNoPageGetsNone() {
        #expect(WebViewIdleReaper.shared.driven(nil) { nil } == nil)
    }

    @Test func aDriverStartsAFirstLoadThatWasWaitingForAWindow() {
        let page = Page()
        #expect(page.live.isHeld, "built with no window, the first load is held")
        _ = WebViewIdleReaper.shared.driven(page.live) { nil }
        #expect(!page.live.isHeld, "a driver is not going to wait for a window")
        page.live.teardown()
    }

    @Test func theAddressToComeBackToIsNilForAPageThatLoadedNothing() {
        let page = Page()
        #expect(page.live.resumeURL == nil)
        page.live.teardown()
    }

    // MARK: A cache that holds pages

    @Test func theDefaultStoreGivesAPageUpAndBuildsItAgainOnRequest() async throws {
        let store = DefaultWebSectionLiveStore()
        // A page that loaded something: one that never did holds nothing and is kept (`aPageThatNeverLoadedIsKeptNotRebuilt`).
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("store-\(UUID().uuidString).html")
        try "<html><body>a</body></html>".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: file) }
        let spec = WebSectionSpec(url: file, selector: "", dataStoreKey: "reaper-test", ephemeral: true)
        let first = store.liveView(for: spec, cacheKey: "tab")
        #expect(store.liveView(for: spec, cacheKey: "tab") === first)
        first.startHeldLoadForDriving()
        for _ in 0..<400 where first.resumeURL == nil { try await Task.sleep(for: .milliseconds(25)) }
        #expect(first.resumeURL != nil, "the page loaded")

        first.onIdleUnload?(first)
        #expect(first.isTornDown)

        let second = store.liveView(for: spec, cacheKey: "tab")
        #expect(second !== first && !second.isTornDown)
        #expect(store.liveView(for: spec, cacheKey: "tab") === second)
        store.release(cacheKey: "tab")
    }

    @Test func aPopupAdoptedByTheStoreIsNeverGivenUp() {
        let store = DefaultWebSectionLiveStore()
        let spec = WebSectionSpec(url: URL(string: "about:blank")!, selector: "", dataStoreKey: "reaper-test", ephemeral: true)
        // A bare web view, as WebKit hands over for a window the page opened (one that already went through `makeLiveView` has its
        // script handlers installed, and adopting it would install them twice).
        let popup = WKWebView(frame: .zero, configuration: WKWebViewConfiguration())
        let adopted = store.adopt(popup, spec: spec, cacheKey: "popup")
        #expect(adopted.isAdopted)
        store.release(cacheKey: "popup")
    }
}
