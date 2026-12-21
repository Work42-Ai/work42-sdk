// WebViewIdleReaper.swift — lets go of web pages nobody is looking at or driving (WOR-1070, WOR-1134).
//
// Every widget page is a `WebSectionLiveView` held in a cache, and a cached page is alive until its session ends: a WKWebView and the
// WebKit content process behind it, running the page's scripts, whether or not any window shows it. A person with a few sessions open
// has a handful of full web apps (Linear, GitHub) running unseen, and Activity Monitor lists each under the page's own name, away from
// "Work 42".
//
// THE POLICY (WOR-1082). A page a window shows is always kept. A page no window shows is given up `idleLimit` (the release grace,
// `defaultReleaseGrace`, ten seconds) after the last window stopped showing it, unless a call (camera, microphone), media, unsaved
// typed text or a drive lease (an agent or device acting on it) keeps it. Only the page goes: the cache that held it records the
// address it was on and calls `teardown()`, so the web view is released and its process exits. Everything else of the widget is
// untouched (its model, its tabs, the cookies in its data store, its extension host and that host's state and background agents),
// and the next time the page is shown or driven the cache builds a new one at the recorded address, still signed in. A page that is
// built while nothing shows it does not load until a window shows it (`OverscrollPassthroughWebView.loadGate`), then loads at once.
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
    public static let shared: WebViewIdleReaper = {
        let reaper = WebViewIdleReaper()
        // Telemetry lists pages through `Work42WebView`; it asks the reaper why one is kept (WOR-1082).
        Work42WebView.holdReasonProvider = { [unowned reaper] web in reaper.holdCode(for: web) }
        return reaper
    }()

    /// THE release policy's one number (WOR-1082): how long after the last window stopped showing a page, with nobody driving it and
    /// nothing in it that cannot be rebuilt, the page is given up. Long enough that flipping between tabs does not tear pages down
    /// and build them again, short enough that a hidden page costs nothing for more than a moment. A page a window shows is never given up.
    public static let defaultReleaseGrace: Duration = .seconds(10)

    /// The `UserDefaults` key (seconds, a number above 0) that tunes `defaultReleaseGrace` for one Mac, until it comes from Remote Config.
    public static let releaseGraceDefaultsKey = "work42.pageReleaseGraceSeconds"

    /// `defaultReleaseGrace`, or the seconds `releaseGraceDefaultsKey` holds.
    public static func configuredReleaseGrace(_ defaults: UserDefaults = .standard) -> Duration {
        let seconds = defaults.double(forKey: releaseGraceDefaultsKey)
        return seconds > 0 ? .seconds(seconds) : defaultReleaseGrace
    }

    /// How long a page may be wanted by nobody before it is given up (the release grace; the name is from when it was five minutes).
    public var idleLimit: Duration = WebViewIdleReaper.configuredReleaseGrace()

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
        // What `heldReasons()` reports (WOR-1082).
        let trackedAt = ContinuousClock.now
        var lastVisibleAt: ContinuousClock.Instant?
        var label: String?
        /// Why the page was last kept when it was asked whether it could go, and since when that has been the answer.
        var veto: (reason: String, since: ContinuousClock.Instant)?
        /// How many questions in a row the page did not answer in time.
        var unanswered = 0
        /// Who last drove the page and when (`touch(_:by:)`).
        var lastDriver: String?
        var lastDrivenAt: ContinuousClock.Instant?
    }

    /// A page that has not answered this many times in a row is frozen or buried in work, and goes: asking again every `idleLimit`
    /// (at least five seconds) kept nine of them, and the process behind each, for as long as the app ran (WOR-1082).
    static let maxUnanswered = 3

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
        let web = live.webView
        releasedWebViews[ObjectIdentifier(web)] = WeakWebView(view: web)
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
        entries[id]?.veto = nil   // a veto is about the page as it was when nobody showed it
        entries[id]?.unanswered = 0
        entries[id]?.lastVisibleAt = .now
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
        entries[id]?.lastVisibleAt = .now
        if entries[id]?.registration != nil {
            entries[id]?.windowHold?.release()
            entries[id]?.windowHold = nil
        } else {
            schedule(id)
        }
    }

    /// Something acted on the page without a window (an agent, a device, a script): it is wanted for another `idleLimit`.
    public func touch(_ live: WebSectionLiveView) {
        touch(live, by: "unknown")
    }

    /// `touch(_:)`, naming who acted (`agent`, `device`, `stream`, `user`, `surface`…): kept with the page so telemetry can say
    /// who keeps a hidden page `driven` (WOR-1082). The name is cut to lowercase letters, digits and `_`, 16 at most.
    public func touch(_ live: WebSectionLiveView, by driver: String) {
        let id = ObjectIdentifier(live)
        entries[id]?.lastActivity = .now
        entries[id]?.lastDrivenAt = .now
        entries[id]?.lastDriver = Self.sanitized(driver)
        guard let registry = demand, entries[id]?.registration != nil, let key = live.demandKey else { return }
        if let hold = entries[id]?.driveHold, hold.isActive {
            hold.renew(for: driveLease)
        } else {
            entries[id]?.driveHold = registry.acquire(
                key, by: Consumer(id: "drive:\(id.hashValue)", kind: .agentTool, label: "driving:\(Self.sanitized(driver))"),
                ttl: driveLease)
        }
    }

    /// A driver's name as telemetry may carry it: `[a-z0-9_]`, 16 characters at most, `unknown` when nothing is left.
    static func sanitized(_ driver: String) -> String {
        let cleaned = String(driver.lowercased().unicodeScalars.compactMap { scalar -> Character? in
            let c = Character(scalar)
            return (c >= "a" && c <= "z") || (c >= "0" && c <= "9") || c == "_" ? c : nil
        }.prefix(16))
        return cleaned.isEmpty ? "unknown" : cleaned
    }

    /// The page a driver acts on: `live` when it is still there, else the one `rebuild` makes (a page this reaper gave up is
    /// rebuilt at the address it was on). The page is touched, and a first load that was waiting for a window starts now, since a
    /// driver wants the page and no window is coming. Nil when there is no page.
    public func driven(_ live: WebSectionLiveView?, rebuild: () -> WebSectionLiveView?) -> WebSectionLiveView? {
        driven(live, by: "unknown", rebuild: rebuild)
    }

    /// `driven(_:rebuild:)`, naming the driver (see `touch(_:by:)`).
    public func driven(_ live: WebSectionLiveView?, by driver: String, rebuild: () -> WebSectionLiveView?) -> WebSectionLiveView? {
        let page = live.flatMap { $0.isTornDown ? nil : $0 } ?? rebuild()
        guard let page else { return nil }
        touch(page, by: driver)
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
            canSleep: { [weak self, weak live] in
                guard let self, let live else { return true }
                return await self.mayGiveUp(live)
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
        // A cache that kept the page (it never loaded) has nothing to free; one that tore it down has its address by now.
        if live.isTornDown { live.freeContentOfReleasedPage() }
    }

    /// Asks the page whether it can go, and remembers why not. A page that does not answer `maxUnanswered` times in a row goes anyway.
    private func mayGiveUp(_ live: WebSectionLiveView) async -> Bool {
        let id = ObjectIdentifier(live)
        // The inactivity threshold (`WebSectionRemountPolicy`, default 0 = off) is read now: a page unseen for less than it is kept,
        // however long the grace was, and asked about again after the next grace.
        let threshold = WebSectionRemountPolicy.inactivityThreshold
        if threshold > .zero, let entry = entries[id] {
            let since = [entry.lastVisibleAt, entry.lastDrivenAt, entry.trackedAt].compactMap { $0 }.max() ?? entry.trackedAt
            if ContinuousClock.now - since < threshold {
                if entries[id]?.veto?.reason != "inactivity" { entries[id]?.veto = ("inactivity", .now) }
                return false
            }
        }
        let verdict = await live.giveUpVerdict()
        switch verdict {
        case .free:
            entries[id]?.veto = nil
            entries[id]?.unanswered = 0
            return true
        case .kept(let reason, let unanswered):
            if entries[id]?.veto?.reason != reason { entries[id]?.veto = (reason, .now) }
            if unanswered {
                let count = (entries[id]?.unanswered ?? 0) + 1
                entries[id]?.unanswered = count
                if count >= Self.maxUnanswered { return true }
            } else {
                entries[id]?.unanswered = 0
            }
            return false
        }
    }

    // MARK: Diagnostics (WOR-1082)

    /// Names a page for `heldReasons()`: the cache slot it lives in (`jira`, `github:owner/repo#42`, `<scope>/<widget>:<tab>`).
    public func setLabel(_ label: String, for live: WebSectionLiveView) {
        entries[ObjectIdentifier(live)]?.label = label
    }

    /// One tracked page and why it is still alive.
    public nonisolated struct HeldPage: Sendable, Equatable, Codable {
        /// `visible`: a window shows it. `demand`: the registry has holders (see `holders`). `drive`: an agent or device action
        /// drove it within its lease. `veto`: nobody wants it but it cannot be given up (see `veto`). `not-yet-idle`: nobody wants it,
        /// its grace or `idleLimit` has not run out. `adopted`: a popup, never given up. `no-owner`: no cache owns it, never given up.
        public var reason: String
        /// The demand key the registry knows the page by, else its cache slot label, else a short id.
        public var pageKey: String
        /// The cache slot (`jira`, `github:owner/repo#42`, …); the widget kind is its first component.
        public var label: String?
        public var dataStoreKey: String?
        /// Host of the address it is on; never the path or query.
        public var host: String?
        /// Whether the registry (`registry`) or this reaper's own clock (`clock`) decides for the page.
        public var decidedBy: String
        public var ageSeconds: Double
        /// Seconds since a window last showed it; 0 while shown, the age for a page never shown.
        public var hiddenSeconds: Double
        /// `kind:label` of each demand holder (registry pages).
        public var holders: [String]
        /// Why the question "can this go" was answered no, and for how long that has been so.
        public var veto: String?
        public var vetoSeconds: Double?
        /// Seconds until it would be asked about giving up, when nothing holds it.
        public var remainingSeconds: Double?
        /// Who last drove the page (`agent`, `device`, `stream`, `user`, `surface`…) and how long ago; nil when nobody did.
        public var driver: String?
        public var drivenSecondsAgo: Double?
    }

    /// Every tracked page and why it is alive, for telemetry and the Debug card. Reads state only: it never drives, loads or
    /// asks a page anything.
    public func heldReasons() -> [HeldPage] {
        let now = ContinuousClock.now
        let statuses = Dictionary(uniqueKeysWithValues: (demand?.snapshot() ?? []).map { ($0.key, $0) })
        var report: [HeldPage] = []
        for (id, entry) in entries {
            guard let live = entry.live, !live.isTornDown else { continue }
            let key = live.demandKey
            let status = key.flatMap { statuses[$0] }
            let managed = entry.registration != nil
            let holders = (status?.holders ?? []).map { "\($0.kind.rawValue):\($0.label)" }
            let hidden = entry.attached ? 0 : Self.seconds(now - (entry.lastVisibleAt ?? entry.trackedAt))
            var remaining: Double?
            let reason: String
            if live.isAdopted {
                reason = "adopted"
            } else if live.onIdleUnload == nil {
                reason = "no-owner"
            } else if entry.attached {
                reason = "visible"
            } else if managed {
                if let status, !status.holders.isEmpty {
                    reason = status.holders.allSatisfy { $0.label.hasPrefix("driving") } ? "drive" : "demand"
                } else if entry.veto != nil {
                    reason = "veto"
                } else {
                    reason = "not-yet-idle"
                    remaining = status?.graceRemainingSeconds
                }
            } else if entry.veto != nil {
                reason = "veto"
            } else {
                reason = "not-yet-idle"
                remaining = max(0, Self.seconds(entry.lastActivity + idleLimit - now))
            }
            report.append(HeldPage(
                reason: reason,
                pageKey: key?.description ?? entry.label ?? "page:\(id.hashValue)",
                label: entry.label,
                dataStoreKey: live.dataStoreKey,
                host: live.webView.url?.host,
                decidedBy: managed ? "registry" : "clock",
                ageSeconds: Self.seconds(now - entry.trackedAt),
                hiddenSeconds: hidden,
                holders: holders,
                veto: entry.veto?.reason,
                vetoSeconds: entry.veto.map { Self.seconds(now - $0.since) },
                remainingSeconds: remaining,
                driver: entry.lastDriver,
                drivenSecondsAgo: entry.lastDrivenAt.map { Self.seconds(now - $0) }))
        }
        return report.sorted { ($0.hiddenSeconds, $0.pageKey) > ($1.hiddenSeconds, $1.pageKey) }
    }

    /// Why the reaper keeps the page behind `web`, as a short code for telemetry (`[a-z0-9_]`, 40 characters at most), or nil for a
    /// page a window shows. A page that is not shown always gets a code (WOR-1082: 0.0.49 reported `none` for ten of thirteen hidden
    /// pages, because a page the reaper had let go of, or never knew, had no entry to ask):
    ///   * `not_registered`: no live view of this reaper owns the web view; `released_retained`: the reaper gave the page up (or its
    ///     cache tore it down) and something still holds the web view, so its process stays.
    ///   * `no_owner`, `adopted`: no cache can give the page up / a popup.
    ///   * `demand_<kinds>`: the registry has holders other than a drive (`view` this Mac, `remote` a device, `agenttool`...).
    ///   * `driven_<driver>`: a drive lease (an agent, a device, a stream) is running.
    ///   * `veto_<reason>`: asked whether it can go, it said no (`media`, `call`, `unsaved_input`, `no_answer`).
    ///   * `not_loaded`: it never loaded, holds no process, and its held first load is what is kept.
    ///   * `grace_<N>s`: nobody wants it; it goes in about N seconds. `asleep_kept`: the registry put it to sleep and the cache
    ///     did not let it go.
    func holdCode(for web: WKWebView) -> String? {
        guard let entry = entries.values.first(where: { $0.live?.webView === web }), let live = entry.live else {
            releasedWebViews = releasedWebViews.filter { $0.value.view != nil }
            return releasedWebViews[ObjectIdentifier(web)] != nil ? "released_retained" : "not_registered"
        }
        if entry.attached { return nil }
        if live.isAdopted { return "adopted" }
        if live.onIdleUnload == nil { return "no_owner" }
        let status = entry.registration != nil ? live.demandKey.flatMap { key in demand?.snapshot().first { $0.key == key } } : nil
        if let status, !status.holders.isEmpty {
            if status.holders.allSatisfy({ $0.label.hasPrefix("driving") }) { return "driven_\(entry.lastDriver ?? "unknown")" }
            let kinds = Set(status.holders.filter { !$0.label.hasPrefix("driving") }.map { $0.kind.rawValue.lowercased() }).sorted()
            return String("demand_\(kinds.joined(separator: "_"))".prefix(40))
        }
        // No holder: a drive still counts while its lease (the registry's) or its clock (this reaper's own) has not run out.
        if let at = entry.lastDrivenAt, ContinuousClock.now - at < (entry.registration != nil ? driveLease : idleLimit) {
            return "driven_\(entry.lastDriver ?? "unknown")"
        }
        if let veto = entry.veto?.reason { return "veto_\(veto.replacingOccurrences(of: "-", with: "_"))" }
        if live.isHeld && live.resumeURL == nil { return "not_loaded" }
        if let status, status.state == .asleep { return "asleep_kept" }
        let remaining = status?.graceRemainingSeconds ?? max(0, Self.seconds(entry.lastActivity + idleLimit - ContinuousClock.now))
        return "grace_\(min(999, Int(remaining.rounded(.up))))s"
    }

    /// Web views of pages that were let go (`untrack`), to tell `released_retained` from `not_registered` in `holdCode`.
    private struct WeakWebView { weak var view: WKWebView? }
    private var releasedWebViews: [ObjectIdentifier: WeakWebView] = [:]

    private static func seconds(_ duration: Duration) -> Double {
        let parts = duration.components
        return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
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
            if await self.mayGiveUp(live) {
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
        if case .free = await giveUpVerdict() { return true }
        return false
    }

    /// The answer to "can this page go", with the reason when it cannot. `unanswered` is true when the page did not answer in time.
    enum GiveUpVerdict: Equatable {
        case free
        case kept(reason: String, unanswered: Bool)
    }

    func giveUpVerdict() async -> GiveUpVerdict {
        if isTornDown { return .free }
        if isAdopted { return .kept(reason: "adopted", unanswered: false) }
        if webView.cameraCaptureState != .none || webView.microphoneCaptureState != .none {
            return .kept(reason: "call", unanswered: false)
        }
        // The answer comes from the page's process. A busy or frozen one may never give it, and the registry's pump (one per page)
        // waits for this verdict: without a limit the release question hung for ever and the page was never given up (WOR-1082).
        switch await Self.mediaState(of: webView, timeout: .seconds(3)) {
        case .some(.playing): return .kept(reason: "media", unanswered: false)
        case .some: break
        case .none: if !isTornDown, !isUnresponsive { return .kept(reason: "no-answer", unanswered: true) }
        }
        if isTornDown { return .free }
        if webView.isLoading { return .free }   // nothing typed yet; the address it is loading is what is kept
        switch await Self.unsavedInput(in: webView, timeout: .seconds(3)) {
        case .some(let unsaved): return unsaved ? .kept(reason: "unsaved-input", unanswered: false) : .free
        case .none:
            // No answer: a frozen page may go. A busy one is kept, but only for so many questions in a row (the reaper counts them).
            return isUnresponsive ? .free : .kept(reason: "no-answer", unanswered: true)
        }
    }

    /// The page's media playback state, nil when its process did not answer within `timeout`.
    private static func mediaState(of webView: WKWebView, timeout: Duration) async -> WKMediaPlaybackState? {
        await withCheckedContinuation { (continuation: CheckedContinuation<WKMediaPlaybackState?, Never>) in
            let box = StateAnswer(continuation)
            webView.requestMediaPlaybackState { box.give($0) }
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                box.give(nil)
            }
        }
    }

    @MainActor
    private final class StateAnswer {
        private var continuation: CheckedContinuation<WKMediaPlaybackState?, Never>?
        init(_ continuation: CheckedContinuation<WKMediaPlaybackState?, Never>) { self.continuation = continuation }
        func give(_ value: WKMediaPlaybackState?) {
            continuation?.resume(returning: value)
            continuation = nil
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

    /// Looks for a field whose value differs from the one the page set (typed text, a chosen file, and a changed select or ticked
    /// box inside a form) and for editable content with text that has the focus, in the page and in every same-origin frame.
    ///
    /// What it does not count, because every page of a web app has it and it made the Jira, Confluence and GitHub pages
    /// impossible to give up (WOR-1082): a `<select>` showing its first option (no option has `selected` in the markup, so the
    /// browser's choice differs from "the default"), a checkbox, radio or select outside a form (a toggle of the app, kept by the
    /// app), and editable content nobody is typing in (a Confluence page title or a Jira description is one, always with text).
    static let unsavedInputScript = """
    (function () {
      function inForm(e) { return !!e.form || !!(e.closest && e.closest('form')); }
      function dirty(doc) {
        var active = doc.activeElement;
        var nodes = doc.querySelectorAll('input, textarea, select, [contenteditable=""], [contenteditable="true"]');
        for (var i = 0; i < nodes.length; i++) {
          var e = nodes[i];
          var tag = e.tagName;
          if (tag === 'INPUT') {
            var t = (e.type || 'text').toLowerCase();
            if (t === 'hidden' || t === 'submit' || t === 'button' || t === 'reset' || t === 'image') continue;
            if (t === 'checkbox' || t === 'radio') { if (inForm(e) && e.checked !== e.defaultChecked) return true; continue; }
            if (t === 'file') { if (e.files && e.files.length) return true; continue; }
            if (e.value !== e.defaultValue) return true;
          } else if (tag === 'TEXTAREA') {
            if (e.value !== e.defaultValue) return true;
          } else if (tag === 'SELECT') {
            if (!inForm(e)) continue;
            var multiple = e.multiple || e.size > 1;
            var firstSelected = -1, defaultIndex = -1;
            for (var j = 0; j < e.options.length; j++) {
              if (e.options[j].defaultSelected && defaultIndex < 0) defaultIndex = j;
              if (e.options[j].selected && firstSelected < 0) firstSelected = j;
              if (multiple && e.options[j].selected !== e.options[j].defaultSelected) return true;
            }
            // A single select with no `selected` option shows its first option.
            if (!multiple && firstSelected !== (defaultIndex < 0 ? 0 : defaultIndex)) return true;
          } else if ((e.textContent || '').trim().length > 0) {
            if (active && (e === active || e.contains(active))) return true;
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
