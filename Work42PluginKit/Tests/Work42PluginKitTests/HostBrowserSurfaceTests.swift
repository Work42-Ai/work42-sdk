// HostBrowserSurfaceTests.swift — `BrowserSurface` where Work42 draws the browser (SDK 3.8.0, WOR-933).
//
// Real surfaces mounted in a window. With a `hostBrowserSpotReporter` in the environment (what Work42Extension sets in a scene
// whose host draws browsers) the surface is an empty spot that reports its frame and page, and never builds a web view or a
// model. Without it (in process) it builds its model and web view exactly as before.

import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import Work42PluginKit
@testable import Work42UI

/// What a reporter was told, in order.
@MainActor
private final class SpotLog {
    struct Entry: Equatable { let spotId: String; let spec: HostBrowserSpotSpec?; let frame: CGRect? }
    var entries: [Entry] = []
    var reporter: HostBrowserSpotReporter {
        HostBrowserSpotReporter { [weak self] spotId, spec, frame in self?.entries.append(Entry(spotId: spotId, spec: spec, frame: frame)) }
    }

    /// 3.9.0: each resolver the surface handed over, in order with the reports (`entries.count` when it came).
    var resolvers: [(spotId: String, resolver: WebSelectionResolver?, reportsBefore: Int)] = []
    var reporterWithResolvers: HostBrowserSpotReporter {
        HostBrowserSpotReporter(
            report: { [weak self] spotId, spec, frame in self?.entries.append(Entry(spotId: spotId, spec: spec, frame: frame)) },
            selectionResolver: { [weak self] spotId, resolver in
                guard let self else { return }
                self.resolvers.append((spotId, resolver, self.entries.count))
            })
    }
}

@MainActor
private final class DeclaredWidget: Work42HostBrowserWidget {
    static var hostBrowser: HostBrowserDeclaration { HostBrowserDeclaration(spotIDs: ["main", "preview"]) }
    let id = "declared"
    let title = "Declared"
    let icon = "doc"
    let linkIntents: [WidgetLinkIntentSpec] = []
    var browserSurface: BrowserSurfaceDeclaration? { nil }
    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }
}

@MainActor
private final class InstanceOnlyWidget: Work42BrowserBacked {
    let id = "instance-only"
    let title = "Instance only"
    let icon = "globe"
    let linkIntents: [WidgetLinkIntentSpec] = []
    var browserSurface: BrowserSurfaceDeclaration? { nil }
    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }
}

@Suite("HostBrowserDeclaration and Work42HostBrowserWidget (3.8.0)")
@MainActor
struct HostBrowserDeclarationKitTests {

    @Test("the defaults: one spot, \"main\", and the Browser widget's login store")
    func defaults() throws {
        let declaration = HostBrowserDeclaration()
        #expect(declaration.spotIDs == ["main"])
        #expect(declaration.dataStoreKey == "browser" && HostBrowserDeclaration.sharedDataStoreKey == "browser")
        let decoded = try JSONDecoder().decode(HostBrowserDeclaration.self, from: JSONEncoder().encode(declaration))
        #expect(decoded == declaration)
    }

    @Test("the declaration is read from the widget's type, with no instance and no surface")
    func readFromType() {
        let widget: any Work42Widget = DeclaredWidget()
        #expect((type(of: widget) as? any Work42HostBrowserWidget.Type)?.hostBrowser.spotIDs == ["main", "preview"])
        let older: any Work42Widget = InstanceOnlyWidget()
        #expect(type(of: older) as? any Work42HostBrowserWidget.Type == nil)
        #expect(older is any Work42BrowserBacked)
    }
}

@Suite("BrowserSurface: a spot where Work42 draws the browser, unchanged in process (3.8.0)", .serialized)
@MainActor
struct HostBrowserSurfaceTests {

    private static let scope = "host-browser-session"
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled],
                                  backing: .buffered, defer: false)

    init() {
        _ = NSApplication.shared
        window.contentView = NSView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    }

    private func mount(_ view: some View) -> NSHostingView<AnyView> {
        let host = NSHostingView(rootView: AnyView(view.environment(\.widgetCacheScope, Self.scope)))
        host.frame = window.contentView!.bounds
        window.contentView!.addSubview(host)
        return host
    }

    private func wait(timeout: TimeInterval = 30, until condition: () -> Bool) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    private func webViews(in view: NSView) -> [WKWebView] {
        (view as? WKWebView).map { [$0] } ?? view.subviews.flatMap(webViews(in:))
    }

    private func spec(_ path: String) -> BrowserSurfaceSpec {
        BrowserSurfaceSpec(url: URL(string: "about:blank#\(path)")!, dataStoreKey: "w42-host-browser-tests", title: "Page")
    }

    private func tearDown(_ key: String) {
        BrowserSurfaceCache.shared.tearDown(scopedKey: BrowserSurfaceCache.scopedKey(key, scope: Self.scope))
    }

    @Test("with a reporter: the surface reports its frame and page, and builds no web view and no model")
    func spotInsideAnExtension() async throws {
        let key = "spot-\(UUID().uuidString)"
        let log = SpotLog()
        let surface = VStack(spacing: 0) {
            Text("notice").frame(height: 40)
            BrowserSurface(spec: spec("a"), cacheKey: key)
        }
        .environment(\.hostBrowserSpotReporter, log.reporter)
        let host = mount(surface)
        defer { host.removeFromSuperview(); tearDown(key) }

        #expect(await wait { log.entries.last?.frame != nil })
        let last = try #require(log.entries.last)
        #expect(last.spotId == key)
        #expect(last.spec?.url.absoluteString == "about:blank#a")
        #expect(last.spec?.dataStoreKey == "w42-host-browser-tests" && last.spec?.title == "Page")
        // Below the 40 pt notice, the rest of the window: Work42 places its browser exactly here. `.global` is the window's space
        // here, so it starts above the title bar; in a remote scene it is the scene's own space (WOR-932).
        let titleBar = window.frame.height - window.contentView!.frame.height
        func settled() -> Bool {
            guard let frame = log.entries.last?.frame else { return false }
            return abs(frame.minY - (titleBar + 40)) < 1 && abs(frame.width - 800) < 1 && abs(frame.height - 560) < 1
        }
        #expect(await wait(timeout: 5, until: settled), "last frame: \(String(describing: log.entries.last?.frame)), all: \(log.entries.map(\.frame))")

        try await Task.sleep(for: .milliseconds(300))
        #expect(webViews(in: host).isEmpty, "a spot must never build a WKWebView")
        #expect(BrowserSurfaceCache.shared.existingModel(forKey: BrowserSurfaceCache.scopedKey(key, scope: Self.scope)) == nil)
    }

    @Test("a resize reports the new frame, and removing the surface reports a nil frame")
    func spotTracksTheLayout() async throws {
        let key = "spot-resize-\(UUID().uuidString)"
        let log = SpotLog()
        let host = mount(BrowserSurface(spec: spec("b"), cacheKey: key).environment(\.hostBrowserSpotReporter, log.reporter))
        defer { tearDown(key) }
        #expect(await wait { log.entries.last?.frame?.width == 800 })

        host.frame = NSRect(x: 0, y: 0, width: 500, height: 300)
        #expect(await wait { log.entries.last?.frame?.width == 500 && log.entries.last?.frame?.height == 300 })

        host.removeFromSuperview()
        host.rootView = AnyView(EmptyView())
        #expect(await wait { log.entries.last.map { $0.frame == nil } ?? false })
    }

    @Test("a provider's URL is resolved in the extension; the spot is reported once it is known")
    func providerResolvesBeforeTheSpot() async throws {
        let key = "spot-provider-\(UUID().uuidString)"
        let log = SpotLog()
        let provided = BrowserSurfaceSpec(source: .provider({
            try await Task.sleep(for: .milliseconds(100))
            return URL(string: "about:blank#provided")!
        }), dataStoreKey: "browser", title: "Provided")
        let host = mount(BrowserSurface(spec: provided, cacheKey: key).environment(\.hostBrowserSpotReporter, log.reporter))
        defer { host.removeFromSuperview(); tearDown(key) }
        #expect(await wait { log.entries.last?.frame != nil })
        #expect(log.entries.allSatisfy { $0.spec?.url.absoluteString == "about:blank#provided" })
        #expect(webViews(in: host).isEmpty)
    }

    @Test("a provider that fails shows the error and reports no spot")
    func failingProviderReportsNothing() async throws {
        let key = "spot-failing-\(UUID().uuidString)"
        let log = SpotLog()
        let failing = BrowserSurfaceSpec(source: .provider({ throw WidgetServiceError(message: "no ticket", suggestion: nil) }),
                                         dataStoreKey: "browser")
        let host = mount(BrowserSurface(spec: failing, cacheKey: key).environment(\.hostBrowserSpotReporter, log.reporter))
        defer { host.removeFromSuperview(); tearDown(key) }
        try await Task.sleep(for: .milliseconds(500))
        #expect(log.entries.isEmpty)
        #expect(webViews(in: host).isEmpty)
    }

    @Test("resolveURL: a static URL at once, a provider's answer, a provider that takes too long times out")
    func resolveURL() async throws {
        #expect(try await BrowserSurfaceSpot.resolveURL(spec("c")).absoluteString == "about:blank#c")
        let slow = BrowserSurfaceSpec(source: .provider({
            try await Task.sleep(for: .seconds(5))
            return URL(string: "about:blank#late")!
        }), dataStoreKey: "browser")
        await #expect(throws: WidgetServiceError.self) {
            _ = try await BrowserSurfaceSpot.resolveURL(slow, timeout: .milliseconds(50))
        }
    }

    @Test("without a reporter (in process): the surface builds its model and its web view, as before")
    func inProcessUnchanged() async throws {
        let key = "in-process-\(UUID().uuidString)"
        let host = mount(BrowserSurface(spec: spec("d"), cacheKey: key))
        defer { host.removeFromSuperview(); tearDown(key) }
        let scoped = BrowserSurfaceCache.scopedKey(key, scope: Self.scope)
        #expect(await wait { BrowserSurfaceCache.shared.existingModel(forKey: scoped)?.tabs.count == 1 })
        #expect(await wait { !webViews(in: host).isEmpty })
    }

    @Test("3.9.0: the spot hands the surface's selectionResolver to the reporter before each report; none hands nil")
    func spotHandsOverTheResolver() async throws {
        let key = "spot-resolver-\(UUID().uuidString)"
        let log = SpotLog()
        let resolver: WebSelectionResolver = { selection in
            ResolvedAnnotation(sourceLabel: "PR #42 · \(selection.domContext["path"] ?? ""):L12–L18")
        }
        let host = mount(BrowserSurface(spec: spec("r"), cacheKey: key, selectionResolver: resolver)
            .environment(\.hostBrowserSpotReporter, log.reporterWithResolvers))
        defer { host.removeFromSuperview(); tearDown(key) }
        #expect(await wait { log.entries.last?.frame != nil })
        let first = try #require(log.resolvers.first)
        #expect(first.spotId == key && first.reportsBefore == 0, "the resolver must come before the first report")
        #expect(log.resolvers.count == log.entries.filter { $0.frame != nil }.count)
        // It is the plugin's own closure.
        let selection = WebSelection(text: "x", viewRect: .zero, pageURL: nil, pageTitle: nil, domContext: ["path": "A.swift"])
        #expect(await first.resolver?(selection)?.sourceLabel == "PR #42 · A.swift:L12–L18")

        let plainKey = "spot-no-resolver-\(UUID().uuidString)"
        let plainLog = SpotLog()
        let plain = mount(BrowserSurface(spec: spec("p"), cacheKey: plainKey).environment(\.hostBrowserSpotReporter,
                                                                                         plainLog.reporterWithResolvers))
        defer { plain.removeFromSuperview(); tearDown(plainKey) }
        #expect(await wait { plainLog.entries.last?.frame != nil })
        #expect(!plainLog.resolvers.isEmpty && plainLog.resolvers.allSatisfy { $0.resolver == nil })
    }

    @Test("BrowserSurface keeps its 760-byte layout: the spot's state lives in nested views")
    func layoutUnchanged() {
        #expect(MemoryLayout<BrowserSurface>.size == 760)
    }
}
