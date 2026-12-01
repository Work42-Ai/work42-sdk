// ExtensionSelectionBridge.swift — a host-drawn browser's selection label and same-page links, from the extension (SDK 3.9.0,
// WOR-941, the rest of WOR-935).
//
// In process, a `BrowserSurface` runs its widget's `selectionResolver` to label a comment ("PR #42 · File.swift:L12–L18"), and
// Open Link asks the widget's `isSamePage` whether a link it claims stays in the tab. In an extension Work42 draws the browser
// (3.8.0, `ExtensionHostBrowser.swift`), and both closures live in the extension's process. The plugin API does not change: the
// surface still takes a `WebSelectionResolver`, the widget still implements `isSamePage`, and the SDK carries both across:
//
//   extension → host   scene.browserSpot           BrowserSpot { hasSelectionResolver: true }   (only when the surface has one)
//   host → extension   extension.resolveSelection  ResolveSelection → OptionalResolvedAnnotation  (widgetId, sessionId in the envelope)
//   host → extension   extension.isSamePage        SamePageQuery    → SamePageAnswer              (widgetId, sessionId in the envelope)
//
// Work42 asks through `ExtensionHostLink.selectionResolver(spotId:surface:widgetId:sessionId:)` (or `resolveSelection`) when the
// spot says it has a resolver, bounded by `selectionResolveTimeout` (10 s), and through `isSamePage(_:as:widgetId:sessionId:)` only
// for a link the clicked widget itself claims, bounded by `samePageDeadline` (300 ms). Both are sent as `.work` with their own
// bound, so a slow answer never counts as a hang. A timeout, an error, a crash, or an extension older than 3.9.0 (which answers
// "not supported") all give the in-process fallback: the page-title label (nil) and a new tab (false).

import CoreGraphics
import Foundation
import Work42PluginKit

extension ExtensionPayload {
    /// `extension.resolveSelection` arguments: a selection in the browser Work42 draws over spot `spotId`, as `WebSelection`.
    nonisolated public struct ResolveSelection: Codable, Sendable, Equatable {
        /// The `BrowserSurface`'s `cacheKey` (`BrowserSpot.spotId`).
        public var spotId: String
        /// The scene's `ExtensionSurface` the spot is in (`BrowserSpot.surface`; nil: the tile).
        public var surface: String?
        public var text: String
        /// The selection's rect in the browser's view space.
        public var viewRect: SpotRect
        public var pageURL: URL?
        public var pageTitle: String?
        /// Nearby DOM `data-*` attributes, `data-` stripped (`WebSelection.domContext`).
        public var domContext: [String: String]

        public init(spotId: String, surface: String?, text: String, viewRect: SpotRect, pageURL: URL?, pageTitle: String?,
                    domContext: [String: String]) {
            self.spotId = spotId; self.surface = surface; self.text = text; self.viewRect = viewRect
            self.pageURL = pageURL; self.pageTitle = pageTitle; self.domContext = domContext
        }

        @MainActor public init(spotId: String, surface: String?, selection: WebSelection) {
            self.init(spotId: spotId, surface: surface, text: selection.text, viewRect: SpotRect(selection.viewRect),
                      pageURL: selection.pageURL, pageTitle: selection.pageTitle, domContext: selection.domContext)
        }

        /// The selection the plugin's resolver is called with.
        @MainActor public var selection: WebSelection {
            WebSelection(text: text, viewRect: viewRect.cgRect, pageURL: pageURL, pageTitle: pageTitle, domContext: domContext)
        }
    }

    /// `extension.resolveSelection` reply. `annotation` nil (an absent key): no resolver, an unknown spot, or the resolver
    /// returned nil; Work42 uses the page-title label.
    nonisolated public struct OptionalResolvedAnnotation: Codable, Sendable, Equatable {
        /// `ResolvedAnnotation` as data.
        nonisolated public struct Annotation: Codable, Sendable, Equatable {
            public var sourceLabel: String
            public var excerpt: String?
            public init(sourceLabel: String, excerpt: String?) { self.sourceLabel = sourceLabel; self.excerpt = excerpt }
        }

        public var annotation: Annotation?

        public init(annotation: Annotation?) { self.annotation = annotation }

        @MainActor public init(_ resolved: ResolvedAnnotation?) {
            self.annotation = resolved.map { Annotation(sourceLabel: $0.sourceLabel, excerpt: $0.excerpt) }
        }

        /// The annotation as the resolver returned it.
        @MainActor public var resolved: ResolvedAnnotation? {
            annotation.map { ResolvedAnnotation(sourceLabel: $0.sourceLabel, excerpt: $0.excerpt) }
        }
    }

    /// `extension.isSamePage` arguments: `url` is the clicked link, `pageURL` the page of the tab it was clicked in.
    nonisolated public struct SamePageQuery: Codable, Sendable, Equatable {
        public var url: URL
        public var pageURL: URL
        public init(url: URL, pageURL: URL) { self.url = url; self.pageURL = pageURL }
    }

    /// `extension.isSamePage` reply: true navigates in the tab, false opens a new one.
    nonisolated public struct SamePageAnswer: Codable, Sendable, Equatable {
        public var same: Bool
        public init(same: Bool) { self.same = same }
    }
}

// MARK: - Host side

@MainActor
extension ExtensionHostLink {

    /// How long Work42 waits for a selection's label before it uses the page title (the resolver may run `gh pr diff`).
    nonisolated public static let selectionResolveTimeout: Duration = .seconds(10)
    /// How long Open Link waits for `isSamePage` before it opens a new tab (the predicate is string work).
    nonisolated public static let samePageDeadline: Duration = .milliseconds(300)

    /// The `selectionResolver:` for the `BrowserSurface` Work42 draws over a spot whose `BrowserSpot.hasSelectionResolver` is
    /// true: it asks the extension, as `resolveSelection`.
    public func selectionResolver(spotId: String, surface: String?, widgetId: String, sessionId: String) -> WebSelectionResolver {
        { [weak self] selection in
            await self?.resolveSelection(selection, spotId: spotId, surface: surface, widgetId: widgetId, sessionId: sessionId)
        }
    }

    /// The label the spot's resolver gives `selection`, or nil (page-title label) when it gives none, fails, does not answer
    /// within `timeout`, or the extension is older than 3.9.0. Never throws: a comment is never lost to it.
    public func resolveSelection(_ selection: WebSelection, spotId: String, surface: String?, widgetId: String, sessionId: String,
                                 timeout: Duration = ExtensionHostLink.selectionResolveTimeout) async -> ResolvedAnnotation? {
        await resolveSelection(selection, spotId: spotId, surface: surface, widgetId: widgetId, sessionId: sessionId,
                               timeout: timeout, sleep: ExtensionDeadline.sleep)
    }

    func resolveSelection(_ selection: WebSelection, spotId: String, surface: String?, widgetId: String, sessionId: String,
                          timeout: Duration, sleep: @escaping ExtensionDeadline.Sleep) async -> ResolvedAnnotation? {
        let args = ExtensionPayload.ResolveSelection(spotId: spotId, surface: surface, selection: selection)
        let none = ExtensionPayload.OptionalResolvedAnnotation(annotation: nil)
        return await ask("resolveSelection", args, widgetId: widgetId, sessionId: sessionId, within: timeout, fallback: none,
                         sleep: sleep).resolved
    }

    /// Whether the widget says `url` stays in the tab showing `pageURL`. False (a new tab, as before 3.9.0) when it says no,
    /// fails, does not answer within `deadline`, or the extension is older than 3.9.0. Ask it only for a link the clicked widget
    /// itself claims.
    public func isSamePage(_ url: URL, as pageURL: URL, widgetId: String, sessionId: String,
                           deadline: Duration = ExtensionHostLink.samePageDeadline) async -> Bool {
        await isSamePage(url, as: pageURL, widgetId: widgetId, sessionId: sessionId, deadline: deadline,
                         sleep: ExtensionDeadline.sleep)
    }

    func isSamePage(_ url: URL, as pageURL: URL, widgetId: String, sessionId: String, deadline: Duration,
                    sleep: @escaping ExtensionDeadline.Sleep) async -> Bool {
        await ask("isSamePage", ExtensionPayload.SamePageQuery(url: url, pageURL: pageURL), widgetId: widgetId,
                  sessionId: sessionId, within: deadline, fallback: ExtensionPayload.SamePageAnswer(same: false), sleep: sleep).same
    }

    /// Sends `extension.<method>` and returns its answer, or `fallback` on any error or after `bound`.
    private func ask<Payload: Encodable, Answer: Codable & Sendable>(
        _ method: String, _ payload: Payload, widgetId: String, sessionId: String, within bound: Duration,
        fallback: Answer, sleep: @escaping ExtensionDeadline.Sleep
    ) async -> Answer {
        let call: ExtensionCall
        do {
            call = try ExtensionCall.make(service: "extension", method: method, sessionId: sessionId, widgetId: widgetId,
                                          payload: payload)
        } catch {
            return fallback
        }
        return await ExtensionDeadline.answer(within: bound, fallback: fallback, sleep: sleep) { @MainActor [weak self] in
            guard let self else { return fallback }
            do {
                return try await self.send(call, kind: .work, as: Answer.self)
            } catch {
                ExtensionLog.scene.notice("host-call-fallback call=\(call.name, privacy: .public) widget=\(widgetId, privacy: .public) error=\(String(describing: error), privacy: .public)")
                throw error
            }
        }
    }
}

// MARK: - A bounded wait

/// The first of an answer and a deadline. The sleep is a parameter, so tests drive the deadline with a fake clock.
nonisolated enum ExtensionDeadline {
    typealias Sleep = @Sendable (Duration) async -> Void

    static let sleep: Sleep = { try? await Task.sleep(for: $0) }

    /// `work`'s result, or `fallback` when it throws or when `sleep(deadline)` returns first. A late `work` is not waited for:
    /// its task is cancelled and its result dropped.
    static func answer<T: Sendable>(within deadline: Duration, fallback: T, sleep: @escaping Sleep,
                                    _ work: @escaping @Sendable () async throws -> T) async -> T {
        let race = Race<T>()
        return await withCheckedContinuation { continuation in
            race.begin(continuation)
            race.hold(Task { race.finish((try? await work()) ?? fallback) },
                      Task { await sleep(deadline); race.finish(fallback) })
        }
    }

    /// Resumes its continuation once, with whichever side finishes first, and then cancels both sides.
    private final class Race<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<T, Never>?
        private var tasks: [Task<Void, Never>] = []
        private var done = false

        func begin(_ continuation: CheckedContinuation<T, Never>) {
            lock.withLock { self.continuation = continuation }
        }

        func hold(_ work: Task<Void, Never>, _ timer: Task<Void, Never>) {
            let finished = lock.withLock {
                if !done { tasks = [work, timer] }
                return done
            }
            if finished { work.cancel(); timer.cancel() }
        }

        func finish(_ value: T) {
            let (continuation, tasks) = lock.withLock {
                guard !done else { return (nil as CheckedContinuation<T, Never>?, [Task<Void, Never>]()) }
                done = true
                defer { self.continuation = nil; self.tasks = [] }
                return (self.continuation, self.tasks)
            }
            for task in tasks { task.cancel() }
            continuation?.resume(returning: value)
        }
    }
}
