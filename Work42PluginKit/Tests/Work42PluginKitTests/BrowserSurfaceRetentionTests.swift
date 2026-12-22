// BrowserSurfaceRetentionTests.swift — WOR-1082, 0.0.51.
//
// 0.0.50 field data: 35 of 38 hidden pages were `released_retained` (the reaper gave the page up and the cache forgot it, but the page's
// WKWebView was alive for up to 77 minutes, one WebContent process each). `BrowserSurfaceReleaseTests` passes with a window that SwiftUI
// keeps updating. These mount the real `BrowserSurface` the way the app hosts a plugin widget (chrome owned by the host, the tab kept
// mounted at zero opacity, the window covered or ordered out, the tile hidden by AppKit) and assert the WKWebView is DEALLOCATED, not
// only forgotten. When it is not, the failure message names who holds it (`leaks --traceTree` on this process, `W42_LEAKS=1`).

import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import Work42PluginKit
@testable import Work42UI

private struct RetComposer: WidgetComposerService {
    nonisolated func insert(text: String) async throws {}
    nonisolated func attach(sourceLabel: String, excerpt: String, body: String) async throws {}
    nonisolated func clearCommentableSelection() async throws {}
}
private struct RetShell: WidgetShellService {
    nonisolated func run(command: String) async throws -> WidgetShellResult { WidgetShellResult(stdout: "", stderr: "", exitCode: 0) }
}
private struct RetIntents: WidgetIntentsService {
    nonisolated func execute(id: String, params: [String: WidgetJSONValue]) async throws {}
}
private struct RetStorage: WidgetStorageService {
    nonisolated func get(namespace: String, key: String) async throws -> WidgetJSONValue? { nil }
    nonisolated func list(namespace: String) async throws -> [String: WidgetJSONValue] { [:] }
    nonisolated func set(key: String, value: WidgetJSONValue) async throws {}
    nonisolated func delete(key: String) async throws {}
}
private struct RetPill: WidgetPillService {
    nonisolated func present(widgetId: String, sessionId: String) async throws {}
    nonisolated func dismiss(widgetId: String) async throws {}
    nonisolated func isPresented(widgetId: String) async throws -> Bool { false }
}

@Suite("A released page's WKWebView is deallocated, whatever hides it", .serialized)
@MainActor
struct BrowserSurfaceRetentionTests {

    private static let scope = "retention-session"

    private let directory: URL
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: [.titled], backing: .buffered, defer: false)

    init() throws {
        _ = NSApplication.shared
        CachedWebViewContainer.treatsWindowsAsShown = true
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("w42-surface-retention-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 900, height: 700))
        window.orderFrontRegardless()
    }

    final class Tab: ObservableObject { @Published var isFront = true }

    /// The app's hosting of a plugin widget: the host owns the chrome, the tab stays mounted at zero opacity when it is not in front.
    private struct Row: View {
        @ObservedObject var tab: Tab
        let surface: BrowserSurface
        var body: some View {
            surface
                .browserChromeHostOwned(true)
                .environment(\.widgetCacheScope, BrowserSurfaceRetentionTests.scope)
                .environment(\.widgetIsVisible, tab.isFront)
                .opacity(tab.isFront ? 1 : 0)
        }
    }

    private func page(_ name: String) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try Data("<html><body>\(name)</body></html>".utf8).write(to: url)
        return url
    }

    private func mount(key: String, url: URL, tab: Tab, withServices: Bool = false) -> NSHostingView<Row> {
        // The plugin host-browser path (`ExtensionBrowserWidgetView`) passes the session's services explicitly, which turns on the
        // highlight-to-comment layer (it holds the live view in its own modifier).
        let services = withServices
            ? SessionServices(composer: RetComposer(), shell: RetShell(), intents: RetIntents(), storage: RetStorage(), pill: RetPill(),
                              sessionId: Self.scope)
            : nil
        let surface = BrowserSurface(
            spec: BrowserSurfaceSpec(url: url, dataStoreKey: "w42-surface-retention", title: "Board"), cacheKey: key, services: services)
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
        weak var live: WebSectionLiveView?
        init(live: WebSectionLiveView?) { view = live?.webView; self.live = live }
    }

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

    private func withAppWiring(_ body: () async throws -> Void) async rethrows {
        try await ReaperTestGate.shared.run {
            let reaper = WebViewIdleReaper.shared
            let (demand, limit) = (reaper.demand, reaper.idleLimit)
            reaper.demand = DemandRegistry(observesSystemWake: false)
            reaper.idleLimit = .seconds(2)   // the shipped policy with a shorter grace, so the suite is quick
            defer { reaper.demand = demand; reaper.idleLimit = limit }
            try await body()
        }
    }

    private func teardown(_ key: String) {
        let cache = BrowserSurfaceCache.shared
        cache.scope = Self.scope
        cache.teardown(key: key)
        cache.scope = nil
    }

    /// Who holds `web` now: its superviews, and with `W42_LEAKS=1` the reference path `leaks --traceTree` finds in this process.
    private func describe(_ web: WeakWeb, name: String) -> String {
        guard let view = web.view else { return "gone" }
        var chain: [String] = []
        var next = view.superview
        while let v = next, chain.count < 8 { chain.append(String(describing: type(of: v))); next = v.superview }
        var text = "liveAlive=\(web.live != nil) tornDown=\(web.live?.isTornDown == true) window=\(view.window != nil) superviews=\(chain.joined(separator: ">"))"
        if ProcessInfo.processInfo.environment["W42_LEAKS"] == "1" {
            let address = String(UInt(bitPattern: Unmanaged.passUnretained(view).toOpaque()), radix: 16)
            let output = "/tmp/w42-leaks-\(name).txt"
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/leaks")
            task.arguments = ["--traceTree=0x\(address)", "\(ProcessInfo.processInfo.processIdentifier)"]
            FileManager.default.createFile(atPath: output, contents: nil)
            task.standardOutput = FileHandle(forWritingAtPath: output)
            task.standardError = task.standardOutput
            try? task.run()
            task.waitUntilExit()
            text += " leaks=\(output)"
        }
        return text
    }

    /// Mounts a surface, waits for its page, runs `hide`, and asserts the web view is deallocated within `timeout`.
    /// `staysForgotten`: the cache has no page for the tab afterwards. A tab whose environment still says visible (hidden by AppKit, a
    /// window ordered out) is built again by its surface's body once the page is gone, as for a tile that is shown: its first load is
    /// held for a window, so that page holds no process, and what this test is about is the first page's WKWebView.
    private func scenario(
        _ name: String, timeout: TimeInterval = 15, staysForgotten: Bool = true, withServices: Bool = false,
        hide: (Tab, NSHostingView<Row>) -> Void
    ) async throws {
        try await withAppWiring {
            let key = "retention-\(name)-\(UUID().uuidString)"
            let tab = Tab()
            let host = mount(key: key, url: try page("\(name).html"), tab: tab, withServices: withServices)
            defer { host.removeFromSuperview(); teardown(key); window.orderFrontRegardless(); CachedWebViewContainer.treatsWindowsAsShown = true }
            #expect(await wait(timeout: 30) { liveView(key)?.status == .loaded })
            let web = WeakWeb(live: liveView(key))
            #expect(web.view != nil)
            hide(tab, host)
            let gone = await waitGone(web, timeout: timeout)
            if staysForgotten { #expect(liveView(key) == nil, "the cache let the page go (\(name))") }
            else { #expect(liveView(key) !== web.live, "the cache let the first page go (\(name))") }
            #expect(gone, "\(name): the page's WKWebView must be deallocated, not only forgotten by the cache; \(describe(web, name: name))")
        }
    }

    @Test("a hidden tab with the chrome owned by the host (the app's setup)")
    func hiddenTabHostOwnedChrome() async throws {
        try await scenario("hidden-tab") { tab, _ in tab.isFront = false }
    }

    @Test("the plugin host-browser path (services passed, comment layer on): hidden tab, and a hosting view kept out of its window")
    func hostBrowserWithServices() async throws {
        try await scenario("host-browser-hidden", withServices: true) { tab, _ in tab.isFront = false }
        var kept: NSHostingView<Row>?
        try await scenario("host-browser-detached", withServices: true) { _, host in kept = host; host.removeFromSuperview() }
        _ = kept
    }

    // A page in a hidden view answers the reaper's questions (media, unsaved input) slowly or not at all, so these two wait for the
    // strikes the reaper allows before it gives a page that does not answer up.
    @Test("the tile hidden by AppKit (a session that is not shown), the environment still saying visible")
    func tileHiddenByAppKit() async throws {
        try await scenario("appkit-hidden", timeout: 90, staysForgotten: false) { _, host in host.isHidden = true }
    }

    @Test("the whole window ordered out (covered or on another Space), nothing else changes")
    func windowOrderedOut() async throws {
        try await scenario("ordered-out", timeout: 90, staysForgotten: false) { _, _ in
            CachedWebViewContainer.treatsWindowsAsShown = false
            window.orderOut(nil)
            NotificationCenter.default.post(name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
    }

    @Test("the tile taken out of the window but its hosting view kept alive (a hidden session's panel)")
    func hostingViewDetachedButKept() async throws {
        var kept: NSHostingView<Row>?
        try await scenario("detached-kept") { _, host in kept = host; host.removeFromSuperview() }
        _ = kept
    }
}
