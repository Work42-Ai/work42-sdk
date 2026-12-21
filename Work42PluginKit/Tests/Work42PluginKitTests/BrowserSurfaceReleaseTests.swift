// BrowserSurfaceReleaseTests.swift — WOR-1082, 0.0.49.
//
// The field data said 0 `page_release` in 13 samples and hidden pages up to 554 s old against a 10 s policy. These mount the real
// `BrowserSurface` in a real window, with the reaper and a `DemandRegistry` wired as the app wires them (a page is a registry
// resource, the reaper's grace is the shipped default), and count what is alive: a page counts as released when its WKWebView is
// gone (that is what telemetry counts), not when the cache forgot it.

import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import Work42PluginKit
@testable import Work42UI

@Suite("A page nobody shows is released within the grace", .serialized)
@MainActor
struct BrowserSurfaceReleaseTests {

    private static let scope = "release-session"

    private let directory: URL
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)

    init() throws {
        _ = NSApplication.shared
        CachedWebViewContainer.treatsWindowsAsShown = true   // a page loads only on screen; this window is never shown
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("w42-surface-release-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        // A window that was never ordered in does not run SwiftUI's update cycle, so the surface's views kept what they captured
        // before the page was given up; a real window is on screen, and so is this one.
        window.orderFrontRegardless()
    }

    /// What `Work42View` does to a tab: it stays mounted at zero opacity and the environment says it is not the front one.
    final class Tab: ObservableObject { @Published var isFront = true }

    private struct Row: View {
        @ObservedObject var tab: Tab
        let surface: BrowserSurface
        var body: some View {
            surface
                .environment(\.widgetCacheScope, BrowserSurfaceReleaseTests.scope)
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
        let surface = BrowserSurface(spec: BrowserSurfaceSpec(url: url, dataStoreKey: "w42-surface-release", title: "Board"), cacheKey: key)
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

    /// A web view held weakly: what is left of a page once the cache, the model and the views let it go.
    final class WeakWeb {
        weak var view: WKWebView?
        /// The live view that wrapped it, and its coordinator, to tell which of them something still holds.
        weak var live: WebSectionLiveView?
        init(_ view: WKWebView?) { self.view = view }
        convenience init(live: WebSectionLiveView?) {
            self.init(live?.webView)
            self.live = live
        }
    }

    /// Whether the page's WKWebView has been released (a method, not a closure over the box: a closure that captures only the box
    /// and is passed next to ones that capture `self` trips a SIL "function type mismatch" in the Swift 6.2 toolchain).
    private func isGone(_ web: WeakWeb) -> Bool { web.view == nil }

    private func writeAddresses(_ web: WeakWeb) {
        guard let live = web.live else { return }
        let text = "pid=\(ProcessInfo.processInfo.processIdentifier) live=\(Unmanaged.passUnretained(live).toOpaque()) web=\(Unmanaged.passUnretained(live.webView).toOpaque())"
        try? text.write(toFile: "/tmp/w1082/addresses.txt", atomically: true, encoding: .utf8)
    }

    /// Who still holds a web view that should be gone: its superview chain and window, for a failure message.
    private func describe(_ web: WeakWeb) -> String {
        guard let view = web.view else { return "gone" }
        var chain: [String] = []
        var next = view.superview
        while let v = next, chain.count < 6 { chain.append(String(describing: type(of: v))); next = v.superview }
        return "liveViewAlive=\(web.live != nil) tornDown=\(web.live?.isTornDown == true) superviews=\(chain.joined(separator: " > ")) window=\(view.window != nil) url=\(view.url?.lastPathComponent ?? "nil") loading=\(view.isLoading)"
    }

    /// Polls until `web` is released or `timeout` passes. A loop of its own, not `wait(until:)` with a closure over the box.
    private func waitGone(_ web: WeakWeb, timeout: TimeInterval) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            if web.view == nil { return true }
            try? await Task.sleep(for: .milliseconds(50))
        }
        return web.view == nil
    }

    private func liveView(_ key: String) -> WebSectionLiveView? {
        guard let tab = BrowserSurface.model(forKey: key, scope: Self.scope)?.tabs.first else { return nil }
        return BrowserSurfaceCache.shared.existing(forKey: "\(Self.scope)/\(key):\(tab.id)")
    }

    /// The app's wiring: the reaper decides with a registry, at the shipped grace.
    private func withAppWiring(_ body: () async throws -> Void) async rethrows {
        let reaper = WebViewIdleReaper.shared
        let (demand, limit) = (reaper.demand, reaper.idleLimit)
        reaper.demand = DemandRegistry(observesSystemWake: false)
        reaper.idleLimit = WebViewIdleReaper.defaultReleaseGrace
        defer { reaper.demand = demand; reaper.idleLimit = limit }
        try await body()
    }

    private func teardown(_ key: String) {
        let cache = BrowserSurfaceCache.shared
        cache.scope = Self.scope
        cache.teardown(key: key)
        cache.scope = nil
    }

    // MARK: A widget tab that is hidden

    @Test("a mounted tab that is no longer in front: its page's WKWebView is gone within 15 s, and comes back when shown")
    func hiddenTabReleasesItsPage() async throws {
        try await withAppWiring {
            let key = "release-hidden-\(UUID().uuidString)"
            let tab = Tab()
            var host: NSHostingView<Row>? = mount(key: key, url: try page("a.html"), tab: tab)
            defer { host?.removeFromSuperview(); teardown(key) }
            #expect(await wait(timeout: 30) { liveView(key)?.status == .loaded })
            let web = WeakWeb(live: liveView(key))
            #expect(!isGone(web))

            tab.isFront = false                   // the person goes to another tab; this one stays mounted at zero opacity
            let started = Date()
            let gone = await waitGone(web, timeout: 15)
            let after = Date().timeIntervalSince(started)
            #expect(liveView(key) == nil, "the cache let the page go")
            if !gone {
                // Diagnosis: is it the model's page observers that keep it? Bind the model to another page and look again.
                BrowserSurface.model(forKey: key, scope: Self.scope)?.bind(to: WKWebView())
                try await Task.sleep(for: .milliseconds(500))
                #expect(isGone(web), "diagnosis: still alive after the model followed another page too (\(describe(web)))")
                // Is it the SwiftUI view graph? Take the hosting view away and look again.
                host?.removeFromSuperview()
                host = nil
                try await Task.sleep(for: .seconds(1))
                #expect(isGone(web), "diagnosis: still alive after the hosting view went too (\(describe(web)))")
                if ProcessInfo.processInfo.environment["W42_HOLD_ON_FAIL"] != nil {
                    // Leave the process up so `leaks <pid> --traceTree=<address>` can print who holds the page. The addresses are
                    // written by a function that returns, so this frame (which sleeps) keeps no reference of its own to the page.
                    writeAddresses(web)
                    try await Task.sleep(for: .seconds(400))
                }
            }
            #expect(gone, "the page's WKWebView must be released, not only forgotten by the cache (still alive after \(Int(after)) s; \(describe(web)))")
            #expect(after < 15)

            tab.isFront = true                     // shown again: one page, built at its address, loads
            #expect(await wait(timeout: 30) { liveView(key)?.status == .loaded })
            #expect(liveView(key)?.webView !== nil)
            #expect(BrowserSurface.model(forKey: key, scope: Self.scope)?.tabs.count == 1)
        }
    }

    @Test("a tab that is hidden before its first page was built builds none")
    func hiddenTabNeverBuilds() async throws {
        try await withAppWiring {
            let key = "release-never-\(UUID().uuidString)"
            let tab = Tab()
            tab.isFront = false
            let host = mount(key: key, url: try page("b.html"), tab: tab)
            defer { host.removeFromSuperview(); teardown(key) }
            #expect(await wait(timeout: 10) { BrowserSurface.model(forKey: key, scope: Self.scope) != nil })
            try await Task.sleep(for: .milliseconds(600))
            #expect(liveView(key) == nil, "a hidden tab never builds a page")
            tab.isFront = true
            #expect(await wait(timeout: 30) { liveView(key)?.status == .loaded })
        }
    }

    @Test("a surface that leaves its window (the widget's tile was removed from the layout): the page goes within 15 s")
    func unmountedSurfaceReleasesItsPage() async throws {
        try await withAppWiring {
            let key = "release-unmounted-\(UUID().uuidString)"
            let tab = Tab()
            var host: NSHostingView<Row>? = mount(key: key, url: try page("c.html"), tab: tab)
            defer { teardown(key) }
            #expect(await wait(timeout: 30) { liveView(key)?.status == .loaded })
            let web = WeakWeb(liveView(key)?.webView)
            host?.removeFromSuperview()
            host = nil                              // SwiftUI lets the tile's views go with the layout
            try await Task.sleep(for: .milliseconds(200))
            let unmountedGone = await waitGone(web, timeout: 15)
            #expect(unmountedGone, "the page of a surface no window shows is released")
        }
    }

    @Test("a window that is covered or minimised: the page goes within 15 s")
    func occludedWindowReleasesItsPage() async throws {
        try await withAppWiring {
            let key = "release-occluded-\(UUID().uuidString)"
            let tab = Tab()
            let host = mount(key: key, url: try page("d.html"), tab: tab)
            defer { host.removeFromSuperview(); teardown(key) }
            #expect(await wait(timeout: 30) { liveView(key)?.status == .loaded })
            let web = WeakWeb(liveView(key)?.webView)
            // The container reports on screen through the window's occlusion state; a test window has none, so say what it reports
            // when the window is covered: not in a window that shows.
            CachedWebViewContainer.treatsWindowsAsShown = false
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
            let occludedGone = await waitGone(web, timeout: 15)
            #expect(occludedGone, "a page in a covered window is released")
            CachedWebViewContainer.treatsWindowsAsShown = true
        }
    }
}
