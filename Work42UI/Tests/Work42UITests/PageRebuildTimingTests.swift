import AppKit
import Foundation
import Testing
import WebKit
@testable import Work42UI

// WOR-1082 (0.0.47 check): how long a page the reaper gave up takes to come back when its widget is shown again. Local page, so this
// is the floor: the web view, its WebKit process and the load, without the network or the site's own scripts.
@MainActor
struct PageRebuildTimingTests {

    private func shown(_ live: WebSectionLiveView, in window: NSWindow) {
        let container = CachedWebViewContainer(webView: live.webView)
        container.live = live
        container.frame = window.contentView!.bounds
        window.contentView!.addSubview(container)
        container.adopt()
    }

    private func waitLoaded(_ live: WebSectionLiveView, timeout: Double = 15) async -> Bool {
        let deadline = ContinuousClock.now + .seconds(timeout)
        while ContinuousClock.now < deadline {
            if live.status == .loaded, !live.isHeld, !live.webView.isLoading, live.webView.url != nil { return true }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return false
    }

    @Test func timeFromShownToLoadedAfterARelease() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("rebuild-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("index.html")
        try "<html><body><h1>page</h1></body></html>".write(to: file, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(at: dir) }

        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        let spec = WebSectionSpec(url: file, selector: "", dataStoreKey: "rebuild-test", ephemeral: true)
        var timings: [(String, Double)] = []
        for round in 0..<4 {
            let start = ContinuousClock.now
            let live = WebSectionView.makeLiveView(spec: spec)   // what the cache does when the page was given up
            let made = ContinuousClock.now
            shown(live, in: window)
            let attached = ContinuousClock.now
            let ok = await waitLoaded(live)
            let loaded = ContinuousClock.now
            func ms(_ d: Duration) -> Double { Double(d.components.seconds) * 1000 + Double(d.components.attoseconds) / 1e15 }
            #expect(ok, "round \(round): the page never loaded")
            timings.append(("round \(round) \(round == 0 ? "cold" : "warm")", ms(loaded - start)))
            print("page-rebuild round \(round): makeLiveView \(ms(made - start)) ms, mount \(ms(attached - made)) ms, to loaded \(ms(loaded - attached)) ms, total \(ms(loaded - start)) ms")
            live.teardown()
        }
        #expect(timings.allSatisfy { $0.1 < 20_000 }, "a rebuilt local page takes seconds, not tens of seconds")
    }
}
