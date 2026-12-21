// BrowserSurfaceRemountTests.swift — a released page comes back (0.0.50 follow-up).
//
// 0.0.50 really releases a hidden page (its WKWebView is deallocated). The field report: switch to another app while a web
// page is shown, come back, and the tile is empty; Reload does nothing; only closing and reopening the tab helps. These mount the
// real `BrowserSurface` in an ordered-front window with the app's reaper and `DemandRegistry`, release the page the way the app
// does (the window is covered), and assert what the person sees and can do afterwards: a new WKWebView loads the same address
// by itself, and Reload (the model's `liveView(drivenBy:)`, which the host headers call) rebuilds the page instead of doing nothing.

import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import Work42PluginKit
@testable import Work42UI

@Suite("A released page remounts when it is shown again", .serialized)
@MainActor
struct BrowserSurfaceRemountTests {

    private static let scope = "remount-session"

    private let directory: URL
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)

    init() throws {
        _ = NSApplication.shared
        CachedWebViewContainer.treatsWindowsAsShown = true
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("w42-surface-remount-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        window.orderFrontRegardless()
    }

    final class Tab: ObservableObject { @Published var isFront = true }

    private struct Row: View {
        @ObservedObject var tab: Tab
        let surface: BrowserSurface
        var body: some View {
            surface
                .environment(\.widgetCacheScope, BrowserSurfaceRemountTests.scope)
                .environment(\.widgetIsVisible, tab.isFront)
                .opacity(tab.isFront ? 1 : 0)
        }
    }

    private func page(_ name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data("<html><body>\(name)</body></html>".utf8).write(to: url)
        return url
    }

    private func mount(key: String, url: URL, tab: Tab) -> NSHostingView<Row> {
        let surface = BrowserSurface(spec: BrowserSurfaceSpec(url: url, dataStoreKey: "w42-surface-remount", title: "Board"), cacheKey: key)
        let host = NSHostingView(rootView: Row(tab: tab, surface: surface))
        host.frame = window.contentView!.bounds
        window.contentView!.addSubview(host)
        return host
    }

    private func wait(timeout: TimeInterval, until condition: () -> Bool) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return condition()
    }

    final class WeakWeb {
        weak var view: WKWebView?
        init(_ view: WKWebView?) { self.view = view }
    }

    private func waitGone(_ web: WeakWeb, timeout: TimeInterval) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            if web.view == nil { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return web.view == nil
    }

    private func isFailed(_ live: WebSectionLiveView?) -> Bool {
        if case .failed = live?.status { return true }
        return false
    }

    private func model(_ key: String) -> BrowserWidgetModel? { BrowserSurface.model(forKey: key, scope: Self.scope) }

    private func liveView(_ key: String) -> WebSectionLiveView? {
        guard let tab = model(key)?.tabs.first else { return nil }
        return BrowserSurfaceCache.shared.existing(forKey: "\(Self.scope)/\(key):\(tab.id)")
    }

    private func withAppWiring(_ body: () async throws -> Void) async rethrows {
        // One reaper-owning test at a time in the process (see `ReaperTestGate`).
        try await ReaperTestGate.shared.run {
            let reaper = WebViewIdleReaper.shared
            let (demand, limit) = (reaper.demand, reaper.idleLimit)
            reaper.demand = DemandRegistry(observesSystemWake: false)
            reaper.idleLimit = WebViewIdleReaper.defaultReleaseGrace
            defer {
                reaper.demand = demand
                reaper.idleLimit = limit
                CachedWebViewContainer.coveredWindows.remove(ObjectIdentifier(window))
            }
            try await body()
        }
    }

    private func teardown(_ key: String) {
        let cache = BrowserSurfaceCache.shared
        cache.scope = Self.scope
        cache.teardown(key: key)
        cache.scope = nil
    }

    /// The window is covered (the person is in another app) or shown again.
    private func setWindowShown(_ shown: Bool) {
        // This window only: the global flag is other suites' and stays as it is.
        if shown { CachedWebViewContainer.coveredWindows.remove(ObjectIdentifier(window)) } else { CachedWebViewContainer.coveredWindows.insert(ObjectIdentifier(window)) }
        NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
    }

    /// Mounts a surface, waits for its first load, then covers the window until its WKWebView is released.
    private func loadedThenReleased(key: String, name: String, tab: Tab) async throws -> (host: NSHostingView<Row>, url: URL) {
        let url = try page(name)
        let host = mount(key: key, url: url, tab: tab)
        #expect(await wait(timeout: 30) { liveView(key)?.status == .loaded }, "first load")
        let web = WeakWeb(liveView(key)?.webView)
        setWindowShown(false)
        #expect(await waitGone(web, timeout: 20), "the covered window's page is released")
        return (host, url)
    }

    // MARK: (a) Coming back loads the page again by itself

    @Test("(a) a covered window's page is released; when the window shows again a new WKWebView loads the same address, unasked")
    func comesBackOnItsOwn() async throws {
        try await withAppWiring {
            let key = "remount-a-\(UUID().uuidString)"
            let tab = Tab()
            let (host, url) = try await loadedThenReleased(key: key, name: "a.html", tab: tab)
            defer { host.removeFromSuperview(); teardown(key) }
            #expect(model(key)?.tabs.first?.url == url, "the tab keeps its address while its page is gone")

            setWindowShown(true)
            #expect(await wait(timeout: 20) { liveView(key)?.status == .loaded }, "a new page loads with no user action")
            #expect(liveView(key)?.webView.url?.lastPathComponent == url.lastPathComponent)
            #expect(liveView(key)?.isTornDown == false)
        }
    }

    @Test("(a2) a hidden tab's page is released; selecting the tab again loads it again")
    func hiddenTabComesBack() async throws {
        try await withAppWiring {
            let key = "remount-a2-\(UUID().uuidString)"
            let tab = Tab()
            let host = mount(key: key, url: try page("a2.html"), tab: tab)
            defer { host.removeFromSuperview(); teardown(key) }
            #expect(await wait(timeout: 30) { liveView(key)?.status == .loaded })
            let web = WeakWeb(liveView(key)?.webView)
            tab.isFront = false
            #expect(await waitGone(web, timeout: 20))
            tab.isFront = true
            #expect(await wait(timeout: 20) { liveView(key)?.status == .loaded })
        }
    }

    // MARK: (b) Reload on a released page rebuilds it

    @Test("(b) Reload on a released page with nothing showing builds the page and loads it; showing it later keeps that page")
    func reloadWhileHiddenThenShown() async throws {
        try await withAppWiring {
            let key = "remount-b-\(UUID().uuidString)"
            let tab = Tab()
            let (host, url) = try await loadedThenReleased(key: key, name: "b.html", tab: tab)
            defer { host.removeFromSuperview(); teardown(key) }

            // The header's Refresh: `model.liveView(drivenBy: "user")?.reload()`. It must never be a no-op.
            let live = model(key)?.liveView(drivenBy: "user")
            #expect(live != nil, "a driver gets a page for the tab even when none exists")
            live?.reload()
            #expect(await wait(timeout: 20) { liveView(key)?.status == .loaded }, "the rebuilt page loaded")
            #expect(liveView(key)?.webView.url?.lastPathComponent == url.lastPathComponent)

            setWindowShown(true)
            #expect(await wait(timeout: 20) { liveView(key)?.status == .loaded })
            #expect(liveView(key)?.isTornDown == false)
        }
    }

    // MARK: (d) A page that fails to load does not rebuild in a loop

    @Test("(d) a page that cannot load: a burst of shown-again signals makes one attempt, never a loop, and Reload still works")
    func failingPageDoesNotLoop() async throws {
        try await withAppWiring {
            let key = "remount-d-\(UUID().uuidString)"
            let tab = Tab()
            let missing = directory.appendingPathComponent("missing-\(UUID().uuidString).html")   // file: URL that does not exist
            let host = mount(key: key, url: missing, tab: tab)
            defer { host.removeFromSuperview(); teardown(key) }
            #expect(await wait(timeout: 30) { isFailed(liveView(key)) }, "the failed state shows (with its Retry)")
            let tabID = try #require(model(key)?.tabs.first?.id)
            let liveKey = "\(Self.scope)/\(key):\(tabID)"
            let spec = WebSectionSpec(url: missing, selector: "", dataStoreKey: "w42-surface-remount", title: "Board")

            for _ in 0..<50 { BrowserSurfaceCache.shared.pageShownAgain(forKey: liveKey, building: spec) }
            #expect(BrowserSurfaceCache.shared.remountAttempts(forKey: liveKey) == 1, "a burst of signals is one attempt")

            // Over the bound, however many signals arrive and however long it waits: the error stays and nothing rebuilds.
            for _ in 0..<(WebSectionRemountGovernor.maxAutomaticAttempts + 4) {
                try await Task.sleep(for: .milliseconds(400))
                BrowserSurfaceCache.shared.pageShownAgain(forKey: liveKey, building: spec)
            }
            #expect(BrowserSurfaceCache.shared.remountAttempts(forKey: liveKey) <= WebSectionRemountGovernor.maxAutomaticAttempts)

            // The person's Reload is never refused and starts the count again.
            model(key)?.reloadPage()
            #expect(BrowserSurfaceCache.shared.remountAttempts(forKey: liveKey) == 0)
            #expect(await wait(timeout: 20) { isFailed(liveView(key)) }, "it fails again, visibly, with the error state and its Retry")
        }
    }

    // MARK: (e) With a threshold above 0 a short absence keeps the page

    @Test("(e) threshold above 0: a page unseen for less than it is kept, then released once it has been unseen that long")
    func thresholdKeepsShortAbsences() async throws {
        let saved = WebSectionRemountPolicy.thresholdOverride
        WebSectionRemountPolicy.thresholdOverride = .seconds(6)
        defer { WebSectionRemountPolicy.thresholdOverride = saved }
        try await withAppWiring {
            WebViewIdleReaper.shared.idleLimit = .seconds(1)
            let key = "remount-e-\(UUID().uuidString)"
            let tab = Tab()
            let host = mount(key: key, url: try page("e.html"), tab: tab)
            defer { host.removeFromSuperview(); teardown(key) }
            #expect(await wait(timeout: 30) { liveView(key)?.status == .loaded })
            let web = WeakWeb(liveView(key)?.webView)
            setWindowShown(false)
            let hiddenAt = Date()
            try await Task.sleep(for: .seconds(3.5))
            #expect(web.view != nil, "unseen for 3.5 s of a 6 s threshold: the page is kept as it was")
            #expect(await waitGone(web, timeout: 25), "unseen past the threshold: released after all")
            #expect(Date().timeIntervalSince(hiddenAt) >= 6, "not before the threshold")
            setWindowShown(true)
            #expect(await wait(timeout: 20) { liveView(key)?.status == .loaded }, "and it comes back")
        }
    }

    // MARK: (c) Reload on a released page while visible

    @Test("(c) Reload on a released page while the window shows it loads it")
    func reloadWhileVisible() async throws {
        try await withAppWiring {
            let key = "remount-c-\(UUID().uuidString)"
            let tab = Tab()
            let (host, url) = try await loadedThenReleased(key: key, name: "c.html", tab: tab)
            defer { host.removeFromSuperview(); teardown(key) }
            setWindowShown(true)
            // Straight away, as a click would: whatever state the page is in (gone, rebuilt and held, loading) Refresh has an effect.
            model(key)?.liveView(drivenBy: "user")?.reload()
            #expect(await wait(timeout: 20) { liveView(key)?.status == .loaded })
            #expect(liveView(key)?.webView.url?.lastPathComponent == url.lastPathComponent)
            // And the chrome's other controls reach the page as well.
            #expect(model(key)?.peekLiveView?() != nil, "the header's status read finds the page again")
        }
    }
}
