// WebViewIdleReaper.swift — lets go of web pages nobody is looking at or driving (WOR-1070, WOR-1134).
//
// Every widget page is a `WebSectionLiveView` held in a cache, and a cached page is alive until its session ends: a WKWebView and the
// WebKit content process behind it, running the page's scripts, whether or not any window shows it. A person with a few sessions open
// has a handful of full web apps (Linear, GitHub) running unseen, and Activity Monitor lists each under the page's own name, away from
// "Work 42".
//
// A page is given up after `idleLimit` (five minutes) in which nobody wanted it. Only the page goes: the cache that held it records
// the address it was on and calls `teardown()`, so the web view is released and its process exits. Everything else of the widget is
// untouched (its model, its tabs, the cookies in its data store, its background agent), and the next time the page is shown or driven
// the cache builds a new one at the recorded address, still signed in.
//
// "Shown" is a mounted container in a window (`CachedWebViewContainer`); "driven" is something acting on the page without a window:
// an agent or device action, a script, a stream to another device. Those paths call `touch(_:)` (or `driven(_:rebuild:)`, which also
// rebuilds a page that was given up). A page WebKit created for a popup is never given up.
//
// Two ways to decide that nobody wants a page:
//   * With a `DemandRegistry` (`demand`) and a page that has a `demandKey`, the page is a resource of that registry: a window and a
//     drive are holds on it, and so is anyone else who holds the key (an iPad looking at the tab, an agent acting on it, a
//     background agent). It sleeps `idleLimit` after the last hold goes, unless it holds live state that cannot be rebuilt: a call
//     (camera or microphone), media playing, or text typed into a form and not sent.
//   * Without them, this reaper keeps its own clock per page, as before.

import Foundation
import WebKit

@MainActor
public final class WebViewIdleReaper {

    /// The reaper every live view reports to.
    public static let shared = WebViewIdleReaper()

    /// How long a page may be wanted by nobody before it is given up.
    public var idleLimit: Duration = .seconds(300)

    /// The registry that decides, for pages with a `demandKey`, whether anyone wants them. Nil: every page uses this reaper's own clock.
    public var demand: DemandRegistry?

    /// How long a drive (an agent or device action) keeps a page after its last action, when a registry decides.
    public var driveLease: Duration = .seconds(30)

    private struct Entry {
        weak var live: WebSectionLiveView?
        var attached = false
        var lastActivity = ContinuousClock.now
        var timer: Task<Void, Never>?
        /// Set while the registry decides for this page, with the key it is registered under.
        var registration: Registration?
        var registeredKey: ResourceKey?
        var windowHold: Demand?
        var driveHold: Demand?
    }

    private var entries: [ObjectIdentifier: Entry] = [:]

    public init() {}

    // MARK: Lifecycle of a tracked page

    /// A live view exists. Until it is in a window the clock runs.
    func track(_ live: WebSectionLiveView) {
        entries = entries.filter { $0.value.live != nil }
        let id = ObjectIdentifier(live)
        entries[id] = Entry(live: live)
        if !adoptIntoRegistry(live) { schedule(id) }
    }

    /// The live view was torn down or released: nothing more to watch.
    func untrack(_ live: WebSectionLiveView) {
        let id = ObjectIdentifier(live)
        guard let entry = entries[id] else { return }
        entry.timer?.cancel()
        entry.windowHold?.release()
        entry.driveHold?.release()
        entry.registration?.unregister()
        entries[id] = nil
    }

    /// The page was given a `demandKey` after it was built: from now on the registry decides for it.
    func keyChanged(_ live: WebSectionLiveView) {
        let id = ObjectIdentifier(live)
        guard entries[id] != nil else { return }
        // A page two tabs share is handed to the second tab with that tab's key: the registration and the holds move with it, or the
        // window would hold one key while another, held by nobody, ran its grace out and gave up a page that is on screen.
        if entries[id]?.registration != nil, entries[id]?.registeredKey != live.demandKey {
            entries[id]?.windowHold?.release()
            entries[id]?.windowHold = nil
            entries[id]?.driveHold?.release()
            entries[id]?.driveHold = nil
            entries[id]?.registration?.unregister()
            entries[id]?.registration = nil
            entries[id]?.registeredKey = nil
            if live.demandKey == nil {
                // No key any more: the reaper's own clock decides again, running only while no window shows the page.
                if entries[id]?.attached != true { schedule(id) }
                return
            }
        }
        if adoptIntoRegistry(live) { entries[id]?.timer?.cancel(); entries[id]?.timer = nil }
    }

    /// A window now shows the page: the clock stops.
    public func attached(_ live: WebSectionLiveView) {
        let id = ObjectIdentifier(live)
        guard entries[id] != nil else { return }
        entries[id]?.attached = true
        entries[id]?.timer?.cancel()
        entries[id]?.timer = nil
        if let registry = demand, entries[id]?.registration != nil, let key = live.demandKey, entries[id]?.windowHold == nil {
            entries[id]?.windowHold = registry.acquire(key, by: Consumer(id: "window:\(id.hashValue)", kind: .view, label: "window"))
        }
    }

    /// No window shows the page any more: the clock starts.
    public func detached(_ live: WebSectionLiveView) {
        let id = ObjectIdentifier(live)
        guard entries[id] != nil else { return }
        entries[id]?.attached = false
        entries[id]?.lastActivity = .now
        if entries[id]?.registration != nil {
            entries[id]?.windowHold?.release()
            entries[id]?.windowHold = nil
        } else {
            schedule(id)
        }
    }

    /// Something acted on the page without a window (an agent, a device, a script): it is wanted for another `idleLimit`.
    public func touch(_ live: WebSectionLiveView) {
        let id = ObjectIdentifier(live)
        entries[id]?.lastActivity = .now
        guard let registry = demand, entries[id]?.registration != nil, let key = live.demandKey else { return }
        if let hold = entries[id]?.driveHold, hold.isActive {
            hold.renew(for: driveLease)
        } else {
            entries[id]?.driveHold = registry.acquire(
                key, by: Consumer(id: "drive:\(id.hashValue)", kind: .agentTool, label: "driving"), ttl: driveLease)
        }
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

    /// Whether the registry, not this reaper's clock, decides for `live` (for tests).
    func isManagedByRegistry(_ live: WebSectionLiveView) -> Bool {
        entries[ObjectIdentifier(live)]?.registration != nil
    }

    // MARK: The registry's way

    /// Registers the page with the registry when it has a key and there is one. True when the registry now decides.
    private func adoptIntoRegistry(_ live: WebSectionLiveView) -> Bool {
        let id = ObjectIdentifier(live)
        guard let registry = demand, let key = live.demandKey, entries[id]?.registration == nil else {
            return entries[id]?.registration != nil
        }
        entries[id]?.registration = registry.register(
            key, grace: idleLimit,
            canSleep: { [weak live] in
                guard let live else { return true }
                return await live.canBeGivenUp()
            },
            wake: {},   // the cache that holds the page rebuilds it when it is shown or driven
            sleep: { [weak self, weak live] in
                guard let self, let live else { return }
                self.giveUp(live)
            })
        entries[id]?.registeredKey = key
        if entries[id]?.attached == true {
            entries[id]?.windowHold = registry.acquire(key, by: Consumer(id: "window:\(id.hashValue)", kind: .view, label: "window"))
        }
        return true
    }

    private func giveUp(_ live: WebSectionLiveView) {
        guard !live.isTornDown, !live.isAdopted, let unload = live.onIdleUnload else { return }
        unload(live)
    }

    // MARK: The clock (pages the registry does not decide for)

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
        guard !live.isTornDown, !live.isAdopted, live.onIdleUnload != nil else { return }
        // A page that cannot be given up without losing something (a call, media playing, text typed and not sent) is in use however
        // long it has been out of sight: the same question the registry's path asks. It is asked again after another `idleLimit`.
        Task { @MainActor [weak self, weak live] in
            guard let self, let live else { return }
            if await live.canBeGivenUp() {
                // It may have come back on screen while the question was asked.
                guard self.entries[id]?.attached != true else { return }
                self.giveUp(live)
            } else if self.entries[id]?.attached != true {
                self.entries[id]?.lastActivity = .now
                self.schedule(id)
            }
        }
    }
}

// MARK: - What a page cannot lose

extension WebSectionLiveView {

    /// Whether giving this page up now loses nothing the person cannot get back by reloading its address: no call (camera or
    /// microphone), no media playing, no text typed into a form (in the page or a same-origin frame) and not sent. A page that
    /// answers none of this within a few seconds is frozen and may go. A page whose check fails otherwise is kept: not knowing
    /// counts as unsaved.
    func canBeGivenUp() async -> Bool {
        if isTornDown { return true }
        if isAdopted { return false }
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none { return false }
        if await webView.requestMediaPlaybackState() == .playing { return false }
        if isTornDown { return true }
        if webView.isLoading { return true }   // nothing typed yet; the address it is loading is what is kept
        switch await Self.unsavedInput(in: webView, timeout: .seconds(3)) {
        case .some(let unsaved): return !unsaved
        case .none: return isUnresponsive   // no answer: frozen pages may go, a busy one is kept
        }
    }

    /// True when a form field holds text its page has not sent. Nil when the page did not answer in time.
    private static func unsavedInput(in webView: WKWebView, timeout: Duration) async -> Bool? {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool?, Never>) in
            let answer = OneAnswer(continuation)
            webView.evaluateJavaScript(unsavedInputScript) { result, error in
                // An answer that is not a plain yes or no (a failed script) is "unknown", which counts as unsaved.
                answer.give(error == nil ? ((result as? Bool) ?? true) : true)
            }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                answer.give(nil)
            }
        }
    }

    /// Resumes a continuation with the first answer only.
    @MainActor
    private final class OneAnswer {
        private var continuation: CheckedContinuation<Bool?, Never>?
        init(_ continuation: CheckedContinuation<Bool?, Never>) { self.continuation = continuation }
        func give(_ value: Bool?) {
            continuation?.resume(returning: value)
            continuation = nil
        }
    }

    /// Looks for a field whose value differs from the one the page set (typed text, a changed select, a ticked box, a chosen
    /// file) and for editable content with text, in the page and in every same-origin frame.
    private static let unsavedInputScript = """
    (function () {
      function dirty(doc) {
        var nodes = doc.querySelectorAll('input, textarea, select, [contenteditable=""], [contenteditable="true"]');
        for (var i = 0; i < nodes.length; i++) {
          var e = nodes[i];
          var tag = e.tagName;
          if (tag === 'INPUT') {
            var t = (e.type || 'text').toLowerCase();
            if (t === 'hidden' || t === 'submit' || t === 'button' || t === 'reset' || t === 'image') continue;
            if (t === 'checkbox' || t === 'radio') { if (e.checked !== e.defaultChecked) return true; continue; }
            if (t === 'file') { if (e.files && e.files.length) return true; continue; }
            if (e.value !== e.defaultValue) return true;
          } else if (tag === 'TEXTAREA') {
            if (e.value !== e.defaultValue) return true;
          } else if (tag === 'SELECT') {
            for (var j = 0; j < e.options.length; j++) { if (e.options[j].selected !== e.options[j].defaultSelected) return true; }
          } else if ((e.textContent || '').trim().length > 0) {
            return true;
          }
        }
        return false;
      }
      try {
        if (dirty(document)) return true;
        var frames = document.querySelectorAll('iframe');
        for (var k = 0; k < frames.length; k++) {
          try { if (frames[k].contentDocument && dirty(frames[k].contentDocument)) return true; } catch (e) {}
        }
        return false;
      } catch (e) { return true; }
    })()
    """
}
