// BrowserTextSeamTests.swift — a browser's highlight-to-comment goes through the text seam, which never shares (WOR-936 G, AC6).
//
// BrowserSurface's comment layer, mounted with a session's environment that HAS a shared place: a page selection is published for
// dictation in the browser's window, the dictated (or typed) comment goes to the widget's composer, and the hub hears nothing.
// Browsers share no highlights between people, like the built-in Browser (Yan, 2026-12-01).

import AppKit
import Foundation
import SwiftUI
import Testing
import WebKit
@testable import Work42PluginKit
@_spi(Work42Host) @testable import Work42UI

@MainActor
private final class SeamForwarder: AnnotationForwarding {
    var presents: [(selection: CommentableSelection, window: WindowFocus.ID?)] = []
    var clears: [WindowFocus.ID?] = []
    func forwardPresent(_ selection: CommentableSelection, window: WindowFocus.ID?, owner: String?) { presents.append((selection, window)) }
    func forwardClear(window: WindowFocus.ID?, owner: String?) { clears.append(window) }
}

private final class RecordingComposer: WidgetComposerService, @unchecked Sendable {
    @MainActor var attached: [(label: String, excerpt: String, body: String)] = []
    nonisolated func insert(text: String) async throws {}
    nonisolated func attach(sourceLabel: String, excerpt: String, body: String) async throws {
        await MainActor.run { attached.append((sourceLabel, excerpt, body)) }
    }
}

@Suite("BrowserSurface comments through the seam and shares no highlight (WOR-936 G)", .serialized)
@MainActor
struct BrowserTextSeamTests {
    private let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)

    init() { _ = NSApplication.shared }

    private func wait(_ condition: () -> Bool) async -> Bool {
        let deadline = Date(timeIntervalSinceNow: 10)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return condition()
    }

    @Test("a page selection: dictation in the browser's window and the widget's composer, and no hub report even with a place")
    func browserCommentsWithoutSharing() async throws {
        let forwarder = SeamForwarder()
        AnnotationRegistry.shared.forwarder = forwarder
        defer { AnnotationRegistry.shared.forwarder = nil }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("w42-browser-seam.html")
        try Data("<html><head><title>Seam page</title></head><body>words on a page</body></html>".utf8).write(to: url)
        let live = WebSectionView.makeLiveView(spec: WebAppCatalog.debugWeb(url: url))
        defer { live.teardown() }
        let composer = RecordingComposer()
        let place = SharedSelectionPlace(session: "S1", widget: "browser-tile")
        let windowID = ObjectIdentifier(window)
        let layer = BrowserSelectionCommentLayer(
            live: live, composer: composer, resolver: nil, pageURL: { url }, pageTitle: { "Seam page" }, fallbackLabel: "Widget")
        let host = NSHostingView(rootView: Color.clear.frame(width: 400, height: 300).modifier(layer)
            .environment(\.sharedSelectionPlace, place)
            .environment(\.windowFocusID, windowID)
            .environment(\.widgetCommentContext, WidgetCommentContext(slug: "github", title: "GitHub", sessionId: "S1")))
        host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        window.contentView = host
        defer { window.contentView = NSView() }
        host.layoutSubtreeIfNeeded()
        #expect(await wait { live.selectionHandler != nil })
        let hubBefore = SharedSelectionHub.shared.local

        live.selectionHandler?("words on a page", CGRect(x: 10, y: 10, width: 80, height: 14), [:])

        // Dictation hears it, in the browser's window.
        let present = try #require(forwarder.presents.last)
        #expect(present.window == windowID)
        #expect(present.selection.excerpt == "words on a page")
        #expect(present.selection.sourceLabel == "Seam page")
        // The dictated comment goes to the widget's composer, as the typed one does.
        present.selection.makeComment("dictated")
        #expect(await wait { composer.attached.count == 1 })
        #expect(composer.attached.first?.body == "dictated")
        #expect(composer.attached.first?.excerpt == "words on a page")
        // Nobody else sees the highlight: the hub was told nothing.
        #expect(SharedSelectionHub.shared.local == hubBefore)
        #expect(SharedSelectionHub.shared.local?.start.quote != "words on a page")
        // The selection was used up: it goes from dictation, in the browser's window.
        #expect(forwarder.clears.last == windowID)
    }

    @Test("a seam made for a browser has no place and makes no shared surface")
    func browserSeamNeverShares() {
        let seam = TextCommentSeam(environment: EnvironmentValues(), shares: false)
        let web = WKWebView()
        #expect(seam.share(web: web) == nil)
        #expect(seam.place == nil)
    }

    @Test("BrowserSurface keeps its layout (760 bytes)")
    func layoutUnchanged() {
        #expect(MemoryLayout<BrowserSurface>.size == 760)
    }
}
