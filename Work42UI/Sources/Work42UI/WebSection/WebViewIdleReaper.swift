// WebViewIdleReaper.swift — lets go of web pages nobody is looking at or driving (WOR-1070).
//
// Every widget page is a `WebSectionLiveView` held in a cache, and a cached page is alive until its session ends: a WKWebView and the
// WebKit content process behind it, running the page's scripts, whether or not any window shows it. A person with a few sessions open
// has a handful of full web apps (Linear, GitHub) running unseen, and Activity Monitor lists each under the page's own name, away from
// "Work 42".
//
// A page is given up after `idleLimit` (two minutes) in which it was in no window and nothing drove it. Only the page goes: the cache
// that held it records the address it was on and calls `teardown()`, so the web view is released and its process exits. Everything
// else of the widget is untouched (its model, its tabs, the cookies in its data store, its background agent), and the next time the
// page is shown or driven the cache builds a new one at the recorded address, still signed in.
//
// "Shown" is a mounted container in a window (`CachedWebViewContainer`); "driven" is something acting on the page without a window:
// an agent or device action, a script, a stream to another device. Those paths call `touch(_:)` (or `driven(_:rebuild:)`, which also
// rebuilds a page that was given up). A page WebKit created for a popup, and one capturing the camera or the microphone, are never
// given up.

import Foundation
import WebKit

@MainActor
public final class WebViewIdleReaper {

    /// The reaper every live view reports to.
    public static let shared = WebViewIdleReaper()

    /// How long a page may be in no window, undriven, before it is given up.
    public var idleLimit: Duration = .seconds(120)

    private struct Entry {
        weak var live: WebSectionLiveView?
        var attached = false
        var lastActivity = ContinuousClock.now
        var timer: Task<Void, Never>?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    public init() {}

    // MARK: Lifecycle of a tracked page

    /// A live view exists. Until it is in a window the clock runs.
    func track(_ live: WebSectionLiveView) {
        entries = entries.filter { $0.value.live != nil }
        let id = ObjectIdentifier(live)
        entries[id] = Entry(live: live)
        schedule(id)
    }

    /// The live view was torn down or released: nothing more to watch.
    func untrack(_ live: WebSectionLiveView) {
        let id = ObjectIdentifier(live)
        entries[id]?.timer?.cancel()
        entries[id] = nil
    }

    /// A window now shows the page: the clock stops.
    public func attached(_ live: WebSectionLiveView) {
        let id = ObjectIdentifier(live)
        guard entries[id] != nil else { return }
        entries[id]?.attached = true
        entries[id]?.timer?.cancel()
        entries[id]?.timer = nil
    }

    /// No window shows the page any more: the clock starts.
    public func detached(_ live: WebSectionLiveView) {
        let id = ObjectIdentifier(live)
        guard entries[id] != nil else { return }
        entries[id]?.attached = false
        entries[id]?.lastActivity = .now
        schedule(id)
    }

    /// Something acted on the page without a window (an agent, a device, a script): it is wanted for another `idleLimit`.
    public func touch(_ live: WebSectionLiveView) {
        entries[ObjectIdentifier(live)]?.lastActivity = .now
    }

    /// The page a driver acts on: `live` when it is still there, else the one `rebuild` makes (a page this reaper gave up is
    /// rebuilt at the address it was on). The page is touched, and a first load that was waiting for a window starts now, since a
    /// driver wants the page and no window is coming. Nil when there is no page.
    public func driven(_ live: WebSectionLiveView?, rebuild: () -> WebSectionLiveView?) -> WebSectionLiveView? {
        let page = live.flatMap { $0.isTornDown ? nil : $0 } ?? rebuild()
        guard let page else { return nil }
        touch(page)
        page.startHeldLoadForDriving()
        return page
    }

    /// Whether the clock is running for `live` (for tests).
    func isWatching(_ live: WebSectionLiveView) -> Bool {
        entries[ObjectIdentifier(live)]?.timer != nil
    }

    // MARK: The clock

    private func schedule(_ id: ObjectIdentifier) {
        entries[id]?.timer?.cancel()
        entries[id]?.timer = Task { @MainActor [weak self] in
            // Sleeps until the page has been idle for `idleLimit` since its last activity, looking again each time it wakes (a touch
            // moves the due time without restarting the clock).
            while !Task.isCancelled {
                guard let self, let entry = self.entries[id] else { return }
                let due = entry.lastActivity + self.idleLimit
                if ContinuousClock.now >= due {
                    self.fire(id)
                    return
                }
                try? await Task.sleep(until: due, clock: .continuous)
            }
        }
    }

    private func fire(_ id: ObjectIdentifier) {
        guard let entry = entries[id], let live = entry.live, !entry.attached else { return }
        entries[id]?.timer = nil
        guard !live.isTornDown, !live.isAdopted, let unload = live.onIdleUnload else { return }
        // A page on a call is in use however long it has been out of sight.
        guard live.webView.cameraCaptureState == .none, live.webView.microphoneCaptureState == .none else {
            entries[id]?.lastActivity = .now
            schedule(id)
            return
        }
        unload(live)
    }
}
