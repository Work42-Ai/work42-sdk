// BrowserWorkspaceRemountTests.swift — the Mac Browser tile's logic when its page was given up (0.0.50 follow-up).
//
// The tile (`BrowserActiveTab`, app) takes its page from a store that is not observable. What it relies on, tested here with the SDK's
// own store: a released tab reads as released, a driver (Reload) gets a rebuilt page at the tab's address and bumps `pageEpoch` so the
// tile shows it, and a shown-again signal rebuilds a missing page once however many signals come.

import Foundation
import Testing
@testable import Work42UI

@Suite("BrowserWorkspace brings a released page back", .serialized)
@MainActor
struct BrowserWorkspaceRemountTests {

    private func makeWorkspace() -> (BrowserWorkspace, DefaultWebSectionLiveStore, BrowserTab, URL) {
        let url = URL(string: "https://example.com/docs")!
        let model = BrowserWidgetModel(canEditURL: true, initialURL: url)
        let store = DefaultWebSectionLiveStore()
        let workspace = BrowserWorkspace(model: model, store: store)
        let tab = model.tabs[0]
        return (workspace, store, tab, url)
    }

    /// What `WebViewIdleReaper` does through the store's `onIdleUnload`: the page is torn down and forgotten, its address kept.
    private func release(_ live: WebSectionLiveView) {
        live.onIdleUnload?(live)
    }

    private func settle() async { try? await Task.sleep(for: .milliseconds(100)) }

    @Test("a tab that never had a page is not released; one whose page was given up is")
    func releasedState() {
        let (workspace, _, tab, url) = makeWorkspace()
        #expect(!workspace.isReleased(tab, url: url), "never built is not released")
        let live = workspace.live(for: tab, url: url)
        #expect(!workspace.isReleased(tab, url: url))
        // A page that never loaded is kept by the store (nothing to free), so give up one that has an address.
        live.teardown()
        #expect(workspace.isReleased(tab, url: url), "torn down reads as released")
    }

    @Test("a driver (Reload) gets a page again at the tab's address, and the tile is told to show it")
    func drivenRebuildBumpsEpoch() async {
        let (workspace, _, tab, url) = makeWorkspace()
        let first = workspace.live(for: tab, url: url)
        await settle()
        let epoch = workspace.pageEpoch
        first.teardown()
        let rebuilt = workspace.drivenLive(for: tab, by: "user")
        #expect(rebuilt != nil)
        #expect(rebuilt !== first)
        #expect(rebuilt?.isTornDown == false)
        await settle()
        #expect(workspace.pageEpoch > epoch, "the tile's body runs again and shows the new page, not the freed one")
        #expect(!workspace.isReleased(tab, url: url))
    }

    @Test("shown again with its page gone: one rebuild however many signals; a healthy page is left alone")
    func shownAgainRebuildsOnce() async {
        let (workspace, store, tab, url) = makeWorkspace()
        let first = workspace.live(for: tab, url: url)
        // A page that is there is left as it is: no new page, no reload.
        workspace.pageShownAgain(tab)
        await settle()
        #expect(workspace.live(for: tab, url: url) === first)

        first.teardown()
        for _ in 0..<20 { workspace.pageShownAgain(tab) }
        await settle()
        let key = BrowserWorkspace.cacheKey(of: tab.id)
        let rebuilt = store.existingLiveView(cacheKey: key)
        #expect(rebuilt != nil && rebuilt !== first, "the page is built again by itself")
        #expect(rebuilt?.isTornDown == false)
        let again = rebuilt
        for _ in 0..<20 { workspace.pageShownAgain(tab) }
        #expect(store.existingLiveView(cacheKey: key) === again, "a page that is there is never replaced by more signals")
    }

    @Test("a model's page actions rebuild through the driver; with none wired they do nothing but do not crash")
    func modelActionsUseTheDriver() async {
        let (workspace, _, tab, url) = makeWorkspace()
        let model = workspace.model
        var asked: [String] = []
        model.drivenLiveView = { driver in
            asked.append(driver)
            return workspace.drivenLive(for: tab, by: driver)
        }
        let first = workspace.live(for: tab, url: url)
        first.teardown()
        model.reloadPage()
        model.stopPage()
        model.goBackInPage()
        model.goForwardInPage()
        model.loadInPage(url)
        #expect(asked == ["user", "user", "user", "user", "user"])
        #expect(!workspace.isReleased(tab, url: url), "the actions rebuilt the page")
        model.drivenLiveView = nil
        model.activeLiveView = nil
        model.reloadPage()   // no host wired: nothing to rebuild, and it is safe
    }
}
