// ExtensionSelectionBridgeTests.swift — a host-drawn browser's selection label and same-page links (SDK 3.9.0, WOR-941).
//
// The spot's `hasSelectionResolver` flag, `extension.resolveSelection` and `extension.isSamePage` in the runtime, and the host's
// bounded asks on `ExtensionHostLink` with their fallbacks (timeout on a fake clock, an error, an extension older than 3.9.0,
// a crash).

import Foundation
import SwiftUI
import Testing
import Work42PluginKit
@testable import Work42Extension

// MARK: - Test widgets

/// github-like: a link inside the pull request being viewed (files, commits, checks) stays in the tab.
@MainActor
final class PullRequestLikeWidget: Work42Widget {
    let id = "prs"
    let title = "PRs"
    let icon = "arrow.triangle.pull"
    let linkIntents: [WidgetLinkIntentSpec] = []
    var asked = 0

    /// `owner/repo/pull/N` of a github.com PR URL.
    static func pullRequest(_ url: URL) -> String? {
        guard url.host == "github.com" else { return nil }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 4, parts[2] == "pull", Int(parts[3]) != nil else { return nil }
        return parts[0..<4].joined(separator: "/")
    }

    func isSamePage(_ url: URL, as pageURL: URL) -> Bool {
        asked += 1
        guard let pr = Self.pullRequest(url) else { return false }
        return pr == Self.pullRequest(pageURL)
    }

    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }
}

/// firebase-like: a Console link of the same project and product stays in the tab (`FirebaseProduct.isSamePage`).
@MainActor
final class ConsoleLikeWidget: Work42Widget {
    let id = "console"
    let title = "Console"
    let icon = "flame"
    let linkIntents: [WidgetLinkIntentSpec] = []

    static func parse(_ url: URL) -> (project: String, segment: String)? {
        guard url.scheme == "https", url.host == "console.firebase.google.com" else { return nil }
        var parts = url.pathComponents.filter { $0 != "/" }
        if parts.count >= 2, parts[0] == "u", Int(parts[1]) != nil { parts.removeFirst(2) }
        guard parts.count >= 3, parts[0] == "project" else { return nil }
        return (parts[1], parts[2])
    }

    func isSamePage(_ url: URL, as pageURL: URL) -> Bool {
        guard let a = Self.parse(url), let b = Self.parse(pageURL) else { return false }
        return a.project == b.project && a.segment == b.segment
    }

    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }
}

// MARK: - Helpers

/// A fake clock for the host's deadlines: every sleep waits for `fire()`, and records what it was asked to wait.
nonisolated final class ManualDeadline: @unchecked Sendable {
    private let lock = NSLock()
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var asked: [Duration] = []

    var sleep: ExtensionDeadline.Sleep {
        { duration in
            await withCheckedContinuation { continuation in
                self.lock.withLock { self.asked.append(duration); self.waiters.append(continuation) }
            }
        }
    }

    var requested: [Duration] { lock.withLock { asked } }

    /// The deadline passes for every sleep so far.
    func fire() {
        let pending = lock.withLock { defer { waiters = [] }; return waiters }
        for waiter in pending { waiter.resume() }
    }
}

/// A transport that keeps every request unanswered until `answerAll`.
nonisolated final class SilentExtension: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [@Sendable (Data?) -> Void] = []
    private(set) var count = 0

    var transport: ClosureExtensionTransport {
        ClosureExtensionTransport { [self] _, reply in lock.withLock { pending.append(reply); count += 1 } }
    }

    var received: Int { lock.withLock { count } }

    func answerAll(_ reply: ExtensionReply) {
        let replies = lock.withLock { defer { pending = [] }; return pending }
        for send in replies { send(try? ExtensionJSON.encode(reply)) }
    }

    /// The process died: every waiting request gets no reply.
    func crash() {
        let replies = lock.withLock { defer { pending = [] }; return pending }
        for send in replies { send(nil) }
    }
}

/// Waits (at most 2 s) until `condition` holds.
@MainActor
private func eventually(_ condition: () -> Bool) async -> Bool {
    for _ in 0..<200 {
        if condition() { return true }
        try? await Task.sleep(for: .milliseconds(10))
    }
    return condition()
}

@MainActor
private func selection(_ text: String = "let x = 1", page: String = "https://github.com/o/r/pull/42/files") -> WebSelection {
    WebSelection(text: text, viewRect: CGRect(x: 10, y: 20, width: 120, height: 16), pageURL: URL(string: page),
                 pageTitle: "Fix the thing by o · Pull Request #42", domContext: ["path": "Sources/A.swift"])
}

@MainActor
private func hostCall(_ method: String, sessionId: String? = "s1", widgetId: String? = "prs",
                      _ payload: some Encodable) throws -> ExtensionCall {
    try ExtensionCall.make(service: "extension", method: method, sessionId: sessionId, widgetId: widgetId, payload: payload)
}

// MARK: - The spot's flag

@Suite("Selection bridge: the spot says whether it has a resolver (3.9.0)", .serialized)
@MainActor
struct SelectionResolverSpotTests {

    private let spec = HostBrowserSpotSpec(url: URL(string: "https://github.com/o/r/pull/42")!, selector: "",
                                           dataStoreKey: "browser", title: "PR", icon: "globe")

    private func flags(_ host: FakeHost) throws -> [Bool?] {
        try host.calls.filter { $0.name == "scene.browserSpot" }
            .map { try ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: $0.payload).hasSelectionResolver }
    }

    @Test("a spot with a resolver reports hasSelectionResolver: true; one without sends no key at all")
    func flagOnlyWithResolver() async throws {
        let host = FakeHost()
        let spots = ExtensionSceneSpots()
        spots.channel = host.channel
        spots.attached(widgetId: "prs", sessionId: "s1", surface: nil)
        // What BrowserSurfaceSpot does: the resolver first, then the report.
        spots.reporter.selectionResolver?("main", { _ in ResolvedAnnotation(sourceLabel: "PR #42") })
        spots.reporter.report("main", spec, CGRect(x: 0, y: 40, width: 400, height: 300))
        spots.reporter.selectionResolver?("plain", nil)
        spots.reporter.report("plain", spec, CGRect(x: 0, y: 0, width: 10, height: 10))
        await spots.flush()

        let sent = host.calls.filter { $0.name == "scene.browserSpot" }
        #expect(sent.count == 2)
        let main = try ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: sent[0].payload)
        #expect(main.spotId == "main" && main.hasSelectionResolver == true)
        let plain = try #require(try JSONSerialization.jsonObject(with: sent[1].payload) as? [String: Any])
        #expect(plain["spotId"] as? String == "plain" && plain["hasSelectionResolver"] == nil)
        #expect(spots.selectionResolver(spotId: "main") != nil && spots.selectionResolver(spotId: "plain") == nil)
    }

    @Test("gaining or losing a resolver resends the spot once; a new closure with the same answer sends nothing")
    func flagChangesResend() async throws {
        let host = FakeHost()
        let spots = ExtensionSceneSpots()
        spots.channel = host.channel
        spots.attached(widgetId: "prs", sessionId: "s1", surface: nil)
        spots.report(spotId: "main", spec: spec, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        spots.setSelectionResolver({ _ in nil }, spotId: "main")
        spots.setSelectionResolver({ _ in ResolvedAnnotation(sourceLabel: "newer") }, spotId: "main")
        spots.setSelectionResolver(nil, spotId: "main")
        await spots.flush()
        #expect(try flags(host) == [nil, true, nil])
    }

    @Test("a re-attach replays the flag; another session or a release drops the resolvers")
    func resolversFollowTheScene() async throws {
        let host = FakeHost()
        let spots = ExtensionSceneSpots()
        spots.channel = host.channel
        spots.attached(widgetId: "prs", sessionId: "s1", surface: nil)
        spots.setSelectionResolver({ _ in nil }, spotId: "main")
        spots.report(spotId: "main", spec: spec, frame: CGRect(x: 0, y: 0, width: 10, height: 10))
        spots.attached(widgetId: "prs", sessionId: "s1", surface: nil)
        await spots.flush()
        #expect(try flags(host) == [true, true])

        spots.attached(widgetId: "prs", sessionId: "s2", surface: nil)
        #expect(spots.selectionResolver(spotId: "main") == nil)
        spots.setSelectionResolver({ _ in nil }, spotId: "main")
        spots.releaseSession("s2")
        #expect(spots.selectionResolver(spotId: "main") == nil)
    }

    @Test("BrowserSpot: the flag round-trips, and a 3.8.0 spot (no key) still decodes")
    func spotEncoding() throws {
        let flagged = ExtensionPayload.BrowserSpot(spotId: "main", surface: nil, frame: nil, spec: nil, hasSelectionResolver: true)
        let data = try ExtensionJSON.encode(flagged)
        #expect(try ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: data) == flagged)
        let old = Data(#"{"spotId":"main","frame":{"x":0,"y":0,"width":1,"height":1}}"#.utf8)
        let decoded = try ExtensionJSON.decode(ExtensionPayload.BrowserSpot.self, from: old)
        #expect(decoded.hasSelectionResolver == nil && decoded.frame?.width == 1)
    }

    @Test("a reporter made with init(report:) has no resolver hook (what a 3.8.0-style reporter is)")
    func reporterWithoutHook() {
        let reporter = HostBrowserSpotReporter { _, _, _ in }
        #expect(reporter.selectionResolver == nil)
    }
}

// MARK: - The runtime's answers

@Suite("Selection bridge: extension.resolveSelection and extension.isSamePage in the runtime (3.9.0)", .serialized)
@MainActor
struct SelectionBridgeRuntimeTests {

    private func runtime(_ host: FakeHost) -> Work42ExtensionRuntime {
        let runtime = Work42ExtensionRuntime(widgets: [ExtensionWidgetFactory("prs") { PullRequestLikeWidget() },
                                                       ExtensionWidgetFactory("console") { ConsoleLikeWidget() }],
                                             sessionHooks: nil)
        runtime.connect(host.channel)
        return runtime
    }

    private func resolve(_ runtime: Work42ExtensionRuntime, spotId: String, surface: String? = nil,
                         sessionId: String = "s1") async throws -> ExtensionPayload.OptionalResolvedAnnotation {
        let args = ExtensionPayload.ResolveSelection(spotId: spotId, surface: surface, selection: selection())
        let reply = await runtime.handle(try hostCall("resolveSelection", sessionId: sessionId, args))
        #expect(reply.error == nil, "\(reply.error?.message ?? "")")
        return try ExtensionJSON.decode(ExtensionPayload.OptionalResolvedAnnotation.self, from: try #require(reply.payload))
    }

    @Test("resolveSelection runs the spot's resolver with the selection and returns the plugin's label")
    func returnsPluginLabel() async throws {
        let host = FakeHost()
        let runtime = runtime(host)
        let spots = ExtensionSceneSpots()
        spots.attached(widgetId: "prs", sessionId: "s1", surface: nil)
        var seen: [WebSelection] = []
        spots.setSelectionResolver({ selection in
            seen.append(selection)
            return ResolvedAnnotation(sourceLabel: "PR #42 · \(selection.domContext["path"] ?? ""):L12–L18", excerpt: "refined")
        }, spotId: "main")
        runtime.track(spots)

        let answer = try await resolve(runtime, spotId: "main")
        #expect(answer.annotation == .init(sourceLabel: "PR #42 · Sources/A.swift:L12–L18", excerpt: "refined"))
        #expect(answer.resolved?.sourceLabel == "PR #42 · Sources/A.swift:L12–L18")
        let got = try #require(seen.first)
        #expect(got.text == "let x = 1" && got.pageURL?.absoluteString == "https://github.com/o/r/pull/42/files")
        #expect(got.viewRect == CGRect(x: 10, y: 20, width: 120, height: 16) && got.pageTitle?.contains("#42") == true)
    }

    @Test("resolveSelection answers nil (an absent key) for an unknown spot, another session, or a resolver that returns nil")
    func nilFallbacks() async throws {
        let host = FakeHost()
        let runtime = runtime(host)
        let spots = ExtensionSceneSpots()
        spots.attached(widgetId: "prs", sessionId: "s1", surface: nil)
        spots.setSelectionResolver({ _ in ResolvedAnnotation(sourceLabel: "PR #42") }, spotId: "main")
        spots.setSelectionResolver({ _ in nil }, spotId: "declines")
        runtime.track(spots)

        #expect(try await resolve(runtime, spotId: "nope").annotation == nil)
        #expect(try await resolve(runtime, spotId: "main", sessionId: "s2").annotation == nil)
        #expect(try await resolve(runtime, spotId: "declines").annotation == nil)
        let reply = await runtime.handle(try hostCall("resolveSelection", sessionId: "s1",
                                                      ExtensionPayload.ResolveSelection(spotId: "nope", surface: nil,
                                                                                        selection: selection())))
        #expect(String(decoding: try #require(reply.payload), as: UTF8.self) == "{}")
        // No scene at all, and a released session: nil too.
        _ = await runtime.handle(try hostCall("releaseSession", widgetId: nil, ExtensionEmpty()))
        #expect(try await resolve(runtime, spotId: "main").annotation == nil)
    }

    @Test("resolveSelection prefers the scene of the call's surface")
    func surfacePreference() async throws {
        let host = FakeHost()
        let runtime = runtime(host)
        let tile = ExtensionSceneSpots(), pill = ExtensionSceneSpots()
        tile.attached(widgetId: "prs", sessionId: "s1", surface: nil)
        pill.attached(widgetId: "prs", sessionId: "s1", surface: "pill")
        tile.setSelectionResolver({ _ in ResolvedAnnotation(sourceLabel: "tile") }, spotId: "main")
        pill.setSelectionResolver({ _ in ResolvedAnnotation(sourceLabel: "pill") }, spotId: "main")
        runtime.track(tile)
        runtime.track(pill)
        #expect(try await resolve(runtime, spotId: "main", surface: "pill").annotation?.sourceLabel == "pill")
        #expect(try await resolve(runtime, spotId: "main", surface: nil).annotation?.sourceLabel == "tile")
    }

    @Test("resolveSelection needs a widget and a session")
    func resolveNeedsIdentity() async throws {
        let host = FakeHost(); defer { withExtendedLifetime(host) {} }
        let runtime = runtime(host)
        let args = ExtensionPayload.ResolveSelection(spotId: "main", surface: nil, selection: selection())
        #expect(await runtime.handle(try hostCall("resolveSelection", sessionId: nil, args)).error?.message
            .contains("sessionId") == true)
    }

    private func same(_ runtime: Work42ExtensionRuntime, _ widgetId: String, _ url: String, _ page: String,
                      sessionId: String? = "s1") async throws -> Bool {
        let query = ExtensionPayload.SamePageQuery(url: URL(string: url)!, pageURL: URL(string: page)!)
        let reply = await runtime.handle(try hostCall("isSamePage", sessionId: sessionId, widgetId: widgetId, query))
        #expect(reply.error == nil, "\(reply.error?.message ?? "")")
        return try ExtensionJSON.decode(ExtensionPayload.SamePageAnswer.self, from: try #require(reply.payload)).same
    }

    @Test("isSamePage answers github-like samples: the PR's files, commits and checks stay; another PR or repo does not")
    func githubLike() async throws {
        let host = FakeHost(); defer { withExtendedLifetime(host) {} }
        let runtime = runtime(host)
        let page = "https://github.com/o/r/pull/42"
        #expect(try await same(runtime, "prs", "https://github.com/o/r/pull/42/files", page))
        #expect(try await same(runtime, "prs", "https://github.com/o/r/pull/42/commits/abc123", page))
        #expect(try await same(runtime, "prs", "https://github.com/o/r/pull/42/checks?check_run_id=7", page + "/files"))
        #expect(try await same(runtime, "prs", "https://github.com/o/r/pull/42#discussion_r1", page))
        #expect(try await !same(runtime, "prs", "https://github.com/o/r/pull/43", page))
        #expect(try await !same(runtime, "prs", "https://github.com/o/other/pull/42/files", page))
        #expect(try await !same(runtime, "prs", "https://github.com/o/r", page))
        #expect(try await !same(runtime, "prs", "https://github.com/o/r/issues/42", page))
    }

    @Test("isSamePage answers firebase-like samples: same project and product stay; another product or project does not")
    func firebaseLike() async throws {
        let host = FakeHost(); defer { withExtendedLifetime(host) {} }
        let runtime = runtime(host)
        let page = "https://console.firebase.google.com/project/p1/firestore/data"
        #expect(try await same(runtime, "console", "https://console.firebase.google.com/project/p1/firestore/indexes", page))
        #expect(try await same(runtime, "console", "https://console.firebase.google.com/u/0/project/p1/firestore/rules", page))
        #expect(try await !same(runtime, "console", "https://console.firebase.google.com/project/p1/authentication/users", page))
        #expect(try await !same(runtime, "console", "https://console.firebase.google.com/project/p2/firestore/data", page))
        #expect(try await !same(runtime, "console", "https://example.com/project/p1/firestore", page))
    }

    @Test("isSamePage asks the session's instance when it has one, else a fresh instance it never activates")
    func isSamePageInstance() async throws {
        let host = FakeHost()
        let runtime = runtime(host)
        #expect(try await same(runtime, "prs", "https://github.com/o/r/pull/1/files", "https://github.com/o/r/pull/1"))
        #expect(runtime.activeInstanceCount == 0)
        let active = try #require(runtime.instance(widgetId: "prs", sessionId: "s1", worktreePath: nil).widget as? PullRequestLikeWidget)
        #expect(try await same(runtime, "prs", "https://github.com/o/r/pull/1/files", "https://github.com/o/r/pull/1"))
        #expect(active.asked == 1)
        let unknown = await runtime.handle(try hostCall("isSamePage", widgetId: "nope",
                                                        ExtensionPayload.SamePageQuery(url: URL(string: "https://a.b")!,
                                                                                       pageURL: URL(string: "https://a.b")!)))
        #expect(unknown.error?.message.contains("no widget 'nope'") == true)
    }

    @Test("the new calls carry no request id (they change nothing) and their payloads round-trip")
    func wireShape() throws {
        let args = ExtensionPayload.ResolveSelection(spotId: "main", surface: "pill", selection: selection())
        #expect(try ExtensionJSON.decode(ExtensionPayload.ResolveSelection.self, from: ExtensionJSON.encode(args)) == args)
        #expect(try hostCall("resolveSelection", args).requestId == nil)
        let query = ExtensionPayload.SamePageQuery(url: URL(string: "https://a.b/1")!, pageURL: URL(string: "https://a.b")!)
        #expect(try hostCall("isSamePage", query).requestId == nil)
        let object = try #require(try JSONSerialization.jsonObject(with: ExtensionJSON.encode(args)) as? [String: Any])
        #expect(Set(object.keys) == ["spotId", "surface", "text", "viewRect", "pageURL", "pageTitle", "domContext"])
        #expect(try ExtensionJSON.encode(ExtensionPayload.SamePageAnswer(same: true)) == Data(#"{"same":true}"#.utf8))
        #expect(ExtensionHostCallName(rawValue: "extension.resolveSelection") == .resolveSelection)
        #expect(ExtensionHostCallName(rawValue: "extension.isSamePage") == .isSamePage)
    }
}

// MARK: - The host's bounded asks

@Suite("Selection bridge: the host asks with a bound and falls back (3.9.0)", .serialized)
@MainActor
struct SelectionBridgeHostTests {

    @Test("the bounds: 10 s for a label, 300 ms for a link")
    func bounds() {
        #expect(ExtensionHostLink.selectionResolveTimeout == .seconds(10))
        #expect(ExtensionHostLink.samePageDeadline == .milliseconds(300))
    }

    @Test("end to end: the host's selectionResolver gets the plugin's label, and resolveSelectionAnnotation uses it")
    func endToEndLabel() async throws {
        let pair = Pair(widgets: [ExtensionWidgetFactory("prs") { PullRequestLikeWidget() }])
        let spots = ExtensionSceneSpots()
        spots.attached(widgetId: "prs", sessionId: "s1", surface: nil)
        spots.setSelectionResolver({ _ in ResolvedAnnotation(sourceLabel: "PR #42 · A.swift:L12–L18") }, spotId: "main")
        pair.runtime.track(spots)

        let resolver = pair.link.selectionResolver(spotId: "main", surface: nil, widgetId: "prs", sessionId: "s1")
        let labelled = await resolveSelectionAnnotation(selection(), fallbackLabel: "Page title", resolver: resolver)
        #expect(labelled.sourceLabel == "PR #42 · A.swift:L12–L18" && labelled.excerpt == "let x = 1")
        // An unknown spot: the page-title fallback, raw text.
        let other = pair.link.selectionResolver(spotId: "other", surface: nil, widgetId: "prs", sessionId: "s1")
        let plain = await resolveSelectionAnnotation(selection(), fallbackLabel: "Page title", resolver: other)
        #expect(plain.sourceLabel == "Page title" && plain.excerpt == "let x = 1")
    }

    @Test("end to end: isSamePage through the link answers the widget's predicate")
    func endToEndSamePage() async throws {
        let pair = Pair(widgets: [ExtensionWidgetFactory("prs") { PullRequestLikeWidget() }])
        let page = URL(string: "https://github.com/o/r/pull/42")!
        #expect(await pair.link.isSamePage(URL(string: "https://github.com/o/r/pull/42/files")!, as: page,
                                           widgetId: "prs", sessionId: "s1"))
        #expect(await !pair.link.isSamePage(URL(string: "https://github.com/o/r/pull/7")!, as: page,
                                            widgetId: "prs", sessionId: "s1"))
    }

    @Test("a label that takes longer than the bound: the page title, at the bound (fake clock); the late answer is dropped")
    func resolveTimesOut() async throws {
        let silent = SilentExtension()
        let link = ExtensionHostLink(transport: silent.transport)
        let clock = ManualDeadline()
        var finished = false
        var label: String?
        let task = Task { @MainActor in
            label = await link.resolveSelection(selection(), spotId: "main", surface: nil, widgetId: "prs", sessionId: "s1",
                                                timeout: ExtensionHostLink.selectionResolveTimeout, sleep: clock.sleep)?.sourceLabel
            finished = true
        }
        #expect(await eventually { clock.requested.count == 1 && silent.received == 1 })
        #expect(clock.requested == [.seconds(10)])
        try await Task.sleep(for: .milliseconds(50))
        #expect(!finished, "answered before the deadline passed")
        clock.fire()
        await task.value
        #expect(finished && label == nil)
        silent.answerAll(try .success(ExtensionPayload.OptionalResolvedAnnotation(annotation: .init(sourceLabel: "late", excerpt: nil))))
    }

    @Test("isSamePage that takes longer than 300 ms: false, a new tab (fake clock)")
    func samePageTimesOut() async throws {
        let silent = SilentExtension()
        let link = ExtensionHostLink(transport: silent.transport)
        let clock = ManualDeadline()
        var result: Bool?
        let task = Task { @MainActor in
            result = await link.isSamePage(URL(string: "https://github.com/o/r/pull/42/files")!,
                                           as: URL(string: "https://github.com/o/r/pull/42")!, widgetId: "prs", sessionId: "s1",
                                           deadline: ExtensionHostLink.samePageDeadline, sleep: clock.sleep)
        }
        #expect(await eventually { clock.requested.count == 1 })
        #expect(clock.requested == [.milliseconds(300)])
        clock.fire()
        await task.value
        #expect(result == false)
        silent.answerAll(try .success(ExtensionPayload.SamePageAnswer(same: true)))
    }

    @Test("an answer before the deadline wins, and the deadline is never needed (fake clock never fires)")
    func answerBeforeDeadline() async throws {
        let pair = Pair(widgets: [ExtensionWidgetFactory("prs") { PullRequestLikeWidget() }])
        let clock = ManualDeadline()
        let same = await pair.link.isSamePage(URL(string: "https://github.com/o/r/pull/42/files")!,
                                              as: URL(string: "https://github.com/o/r/pull/42")!, widgetId: "prs", sessionId: "s1",
                                              deadline: ExtensionHostLink.samePageDeadline, sleep: clock.sleep)
        #expect(same)
        clock.fire()   // releases the parked timer; nothing changes
    }

    @Test("an extension older than 3.9.0 answers 'not supported': the page title and a new tab")
    func olderExtension() async throws {
        // What a 3.8.0 runtime answers a call it does not know.
        let old = ClosureExtensionTransport { data, reply in
            let call = try? ExtensionJSON.decode(ExtensionCall.self, from: data)
            let error = call.map(WidgetServiceError.unsupported) ?? WidgetServiceError(message: "?", suggestion: nil)
            reply(try? ExtensionJSON.encode(ExtensionReply(error: error)))
        }
        let link = ExtensionHostLink(transport: old)
        #expect(await link.resolveSelection(selection(), spotId: "main", surface: nil, widgetId: "prs", sessionId: "s1") == nil)
        #expect(await !link.isSamePage(URL(string: "https://github.com/o/r/pull/42/files")!,
                                       as: URL(string: "https://github.com/o/r/pull/42")!, widgetId: "prs", sessionId: "s1"))
    }

    @Test("a crash while asking, or a link already gone: the fallbacks, never a hang")
    func crashFallsBack() async throws {
        let silent = SilentExtension()
        let link = ExtensionHostLink(transport: silent.transport)
        let clock = ManualDeadline()
        var finished = false
        var label: String?
        let task = Task { @MainActor in
            label = await link.resolveSelection(selection(), spotId: "main", surface: nil, widgetId: "prs", sessionId: "s1",
                                                timeout: .seconds(10), sleep: clock.sleep)?.sourceLabel
            finished = true
        }
        #expect(await eventually { silent.received == 1 })
        silent.crash()   // before the deadline: the clock never fires
        await task.value
        #expect(finished && label == nil)
        clock.fire()

        link.connectionLost()
        #expect(await !link.isSamePage(URL(string: "https://a.b/1")!, as: URL(string: "https://a.b")!, widgetId: "prs",
                                       sessionId: "s1"))
    }

    @Test("the asks are .work: a resolver slower than the UI deadline is not a hang")
    func slowResolverIsNotAHang() async throws {
        let pair = Pair(widgets: [ExtensionWidgetFactory("prs") { PullRequestLikeWidget() }], deadline: .milliseconds(30))
        var hangs = 0
        pair.link.onHang = { _ in hangs += 1 }
        let spots = ExtensionSceneSpots()
        spots.attached(widgetId: "prs", sessionId: "s1", surface: nil)
        spots.setSelectionResolver({ _ in
            try? await Task.sleep(for: .milliseconds(150))
            return ResolvedAnnotation(sourceLabel: "slow but fine")
        }, spotId: "main")
        pair.runtime.track(spots)
        let label = await pair.link.resolveSelection(selection(), spotId: "main", surface: nil, widgetId: "prs", sessionId: "s1")
        #expect(label?.sourceLabel == "slow but fine")
        #expect(hangs == 0)
    }
}

// MARK: - The bounded wait

@Suite("ExtensionDeadline: the first of an answer and a deadline")
struct ExtensionDeadlineTests {

    @Test("the answer when it comes first; the fallback when the deadline does; the fallback when the work throws")
    func race() async {
        let never = ManualDeadline()
        #expect(await ExtensionDeadline.answer(within: .seconds(1), fallback: 0, sleep: never.sleep) { 42 } == 42)
        never.fire()

        let clock = ManualDeadline()
        let gate = ManualDeadline()
        async let late = ExtensionDeadline.answer(within: .seconds(1), fallback: -1, sleep: clock.sleep) {
            await gate.sleep(.zero)
            return 42
        }
        while clock.requested.isEmpty { await Task.yield() }
        clock.fire()
        #expect(await late == -1)
        gate.fire()

        struct Boom: Error {}
        let quiet = ManualDeadline()
        #expect(await ExtensionDeadline.answer(within: .seconds(1), fallback: 7, sleep: quiet.sleep) { throw Boom() } == 7)
        quiet.fire()
    }
}
