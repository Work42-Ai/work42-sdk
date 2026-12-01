// ExtensionComments.swift — comments, dictation and shared highlights across the process boundary (SDK 3.9.0, WOR-939; WOR-936 B, H).
//
// In process, a text surface reaches three things through its seam (`TextCommentSeam`): the session's `PendingCommentsStore`, the
// `AnnotationRegistry` dictation reads, and the `SharedSelectionHub` that shares highlights. In an extension each of them is the
// extension's own, so a comment went to a throwaway store, dictation never heard a selection, and nobody saw a highlight. The plugin
// API does not change; Work42Extension wires all three once per scene (`Work42SceneModel.attach`):
//
//   - `ExtensionSessionComments`: one real store per session, mirrored. A local change is applied at once (marks appear without a
//     round trip) and sent to Work42, whose store stays the only source of truth; what Work42 pushes back replaces the mirror.
//   - `ExtensionAnnotationForwarder`: the registry's forwarder. A selection a scene presents goes to Work42, which registers it in
//     that scene's window under a token; dictation's commit comes back as `extension.commitSelection` and runs the selection's own
//     `makeComment`, once.
//   - `ExtensionSessionCollab`: the hub's connection for a session (this person's highlight out, `collab.report`) and the others'
//     highlights in (`collab.watch` → `hub.update`). Only `.shared` widgets share; a `.personal` or `.hosted` one, and every browser,
//     share nothing.
//
// The wire, additive (rule: open; `sessionId` and `widgetId` in the envelope):
//
//   extension → host   comments.watch            ExtensionSubscription<ExtensionEmpty>   items CommentSnapshot
//   extension → host   comments.append           CommentAppend    → {}
//   extension → host   comments.remove           CommentId        → {}
//   extension → host   comments.update           CommentUpdate    → {}
//   extension → host   comments.clear            CommentIds       → {}   (only those ids, never the whole strip)
//   extension → host   comments.presentSelection SelectionPresent → {}   (on the scene's own connection: it names the window)
//   extension → host   comments.clearSelection   SelectionToken   → {}   (on the scene's own connection)
//   extension → host   collab.report             CollabReport     → {}
//   extension → host   collab.watch              ExtensionSubscription<ExtensionEmpty>   items ExtensionRemoteSelections
//   host → extension   extension.commitSelection SelectionCommit  → {}
//   host → extension   scene.attach              SessionContext { …, place, commentContext }
//
// Everything Work42 pushes into a scene (a snapshot, the others' highlights) is applied at most once per
// `ExtensionPushPacing.minimumInterval` (50 ms), latest wins, and nothing is ever read on a beat: bursts of `evaluateJavaScript` 2 ms
// apart took down an extension's web content, and with it the process and every scene (WOR-937). An extension that dies loses
// nothing Work42 holds: the store is Work42's, a commit that cannot reach the extension falls back to a comment on the widget, and a
// restarted extension subscribes again and is sent the current snapshot.

import Foundation
import os
import SwiftUI
import Work42PluginKit
import Work42UI

extension ExtensionLog {
    static let comments = Logger(subsystem: subsystem, category: "comments")
}

// MARK: - Payloads

/// A document comment as data: one of the two anchored kinds a scene makes (`.spec`, `.widgetDocument`).
nonisolated public struct ExtensionDocumentComment: Codable, Sendable, Equatable {
    /// `kind` of a `.spec(path:)` comment.
    public static let specKind = "spec"
    /// `kind` of a `.widgetDocument(slug:documentKey:title:icon:)` comment.
    public static let widgetDocumentKind = "widgetDocument"

    /// Made in the extension and kept by Work42, so both sides name the comment the same way.
    public var id: UUID
    /// `spec` or `widgetDocument`.
    public var kind: String
    /// The spec path, or the document key: `"<sessionId>/<commentKey>"` either way.
    public var path: String
    /// `widgetDocument` only: the widget's slug, its title and its SF Symbol.
    public var slug: String?
    public var title: String?
    public var icon: String?
    /// 1-based, inclusive.
    public var startLine: Int
    public var endLine: Int
    public var excerpt: String
    public var body: String

    public init(id: UUID, kind: String, path: String, slug: String? = nil, title: String? = nil, icon: String? = nil,
                startLine: Int, endLine: Int, excerpt: String, body: String) {
        self.id = id; self.kind = kind; self.path = path; self.slug = slug; self.title = title; self.icon = icon
        self.startLine = startLine; self.endLine = endLine; self.excerpt = excerpt; self.body = body
    }

    /// The comment as data; nil for any other source (a file, a page, a comment on the whole widget).
    @MainActor public init?(_ comment: PendingComment) {
        switch comment.source {
        case .spec(let path):
            self.init(id: comment.id, kind: Self.specKind, path: path, startLine: comment.startLine, endLine: comment.endLine,
                      excerpt: comment.excerpt, body: comment.body)
        case .widgetDocument(let slug, let documentKey, let title, let icon):
            self.init(id: comment.id, kind: Self.widgetDocumentKind, path: documentKey, slug: slug, title: title, icon: icon,
                      startLine: comment.startLine, endLine: comment.endLine, excerpt: comment.excerpt, body: comment.body)
        default:
            return nil
        }
    }

    /// The comment as a store holds it; nil for a kind this SDK does not know, or a `widgetDocument` without its slug and title.
    @MainActor public var pendingComment: PendingComment? {
        let source: PendingComment.Source
        switch kind {
        case Self.specKind:
            source = .spec(path: path)
        case Self.widgetDocumentKind:
            guard let slug, let title else { return nil }
            source = .widgetDocument(slug: slug, documentKey: path, title: title, icon: icon)
        default:
            return nil
        }
        return PendingComment(id: id, source: source, startLine: startLine, endLine: endLine, excerpt: excerpt, body: body)
    }
}

/// Where a highlight is (`SharedSelectionPlace`): a session's widget, as Work42 lays it out, and the thing inside it.
nonisolated public struct ExtensionSharedPlace: Codable, Sendable, Equatable, Hashable {
    public var session: String
    /// The widget's layout id in the session (what Work42's tile calls it), not the plugin's widget id.
    public var widget: String
    public var surface: String?

    public init(session: String, widget: String, surface: String? = nil) {
        self.session = session; self.widget = widget; self.surface = surface
    }

    @MainActor public init(_ place: SharedSelectionPlace) {
        self.init(session: place.session, widget: place.widget, surface: place.surface)
    }

    @MainActor public var place: SharedSelectionPlace { SharedSelectionPlace(session: session, widget: widget, surface: surface) }
}

/// A quote with a little text on either side (`PageQuote`), as data.
nonisolated public struct ExtensionQuote: Codable, Sendable, Equatable {
    public var quote: String
    public var prefix: String
    public var suffix: String

    public init(quote: String, prefix: String, suffix: String) { self.quote = quote; self.prefix = prefix; self.suffix = suffix }
    @MainActor public init(_ quote: PageQuote) { self.init(quote: quote.quote, prefix: quote.prefix, suffix: quote.suffix) }
    @MainActor public var pageQuote: PageQuote { PageQuote(quote: quote, prefix: prefix, suffix: suffix) }
}

/// This person's highlight (`SharedSelectionLocal`), as data. Work42 refuses one whose place is not one it gave the plugin's scenes.
nonisolated public struct ExtensionSharedSelection: Codable, Sendable, Equatable {
    public var place: ExtensionSharedPlace
    public var start: ExtensionQuote
    public var end: ExtensionQuote?
    public var backward: Bool

    public init(place: ExtensionSharedPlace, start: ExtensionQuote, end: ExtensionQuote? = nil, backward: Bool = false) {
        self.place = place; self.start = start; self.end = end; self.backward = backward
    }

    @MainActor public init(_ local: SharedSelectionLocal) {
        self.init(place: ExtensionSharedPlace(local.place), start: ExtensionQuote(local.start), end: local.end.map(ExtensionQuote.init),
                  backward: local.backward)
    }
}

/// Someone else's highlight (`SharedSelectionRemote`), as Work42 sends it: who it is comes from Work42, never from an extension.
nonisolated public struct ExtensionRemoteSelection: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var red: Double, green: Double, blue: Double
    public var place: ExtensionSharedPlace
    public var start: ExtensionQuote
    public var end: ExtensionQuote?
    public var backward: Bool
    public var followed: Bool
    /// `typing`, `speaking`, or nil.
    public var activity: String?

    public init(id: String, name: String, red: Double, green: Double, blue: Double, place: ExtensionSharedPlace,
                start: ExtensionQuote, end: ExtensionQuote? = nil, backward: Bool = false, followed: Bool = false,
                activity: String? = nil) {
        self.id = id; self.name = name; self.red = red; self.green = green; self.blue = blue; self.place = place
        self.start = start; self.end = end; self.backward = backward; self.followed = followed; self.activity = activity
    }

    @MainActor public init(_ remote: SharedSelectionRemote) {
        self.init(id: remote.id, name: remote.name, red: remote.red, green: remote.green, blue: remote.blue,
                  place: ExtensionSharedPlace(remote.place), start: ExtensionQuote(remote.start), end: remote.end.map(ExtensionQuote.init),
                  backward: remote.backward, followed: remote.followed, activity: remote.activity?.rawValue)
    }

    @MainActor public var remote: SharedSelectionRemote {
        SharedSelectionRemote(id: id, name: name, red: red, green: green, blue: blue, place: place.place, start: start.pageQuote,
                              end: end?.pageQuote, backward: backward, followed: followed,
                              activity: activity.flatMap(SharedSelectionActivity.init(rawValue:)))
    }
}

/// `collab.watch` item: the others' highlights in the session now, in this plugin's widgets.
nonisolated public struct ExtensionRemoteSelections: Codable, Sendable, Equatable {
    public var selections: [ExtensionRemoteSelection]
    public init(selections: [ExtensionRemoteSelection]) { self.selections = selections }
}

extension ExtensionPayload {
    /// `comments.append`.
    nonisolated public struct CommentAppend: Codable, Sendable, Equatable {
        public var comment: ExtensionDocumentComment
        public init(comment: ExtensionDocumentComment) { self.comment = comment }
    }
    /// `comments.remove`.
    nonisolated public struct CommentId: Codable, Sendable, Equatable {
        public var id: UUID
        public init(id: UUID) { self.id = id }
    }
    /// `comments.update`.
    nonisolated public struct CommentUpdate: Codable, Sendable, Equatable {
        public var id: UUID
        public var body: String
        public init(id: UUID, body: String) { self.id = id; self.body = body }
    }
    /// `comments.clear`: only these ids go.
    nonisolated public struct CommentIds: Codable, Sendable, Equatable {
        public var ids: [UUID]
        public init(ids: [UUID]) { self.ids = ids }
    }
    /// `comments.watch` item: the session's document comments this plugin may see, now.
    nonisolated public struct CommentSnapshot: Codable, Sendable, Equatable {
        public var comments: [ExtensionDocumentComment]
        public init(comments: [ExtensionDocumentComment]) { self.comments = comments }
    }
    /// `comments.presentSelection`: a scene's live selection, for Work42's dictation. Work42 registers it in that scene's window.
    nonisolated public struct SelectionPresent: Codable, Sendable, Equatable {
        /// The extension's name for the selection: `extension.commitSelection` and `comments.clearSelection` say it back.
        public var token: UUID
        public var sourceLabel: String
        public var excerpt: String
        /// The scene's `ExtensionSurface` (nil: the tile).
        public var surface: String?
        public init(token: UUID, sourceLabel: String, excerpt: String, surface: String?) {
            self.token = token; self.sourceLabel = sourceLabel; self.excerpt = excerpt; self.surface = surface
        }
    }
    /// `comments.clearSelection`.
    nonisolated public struct SelectionToken: Codable, Sendable, Equatable {
        public var token: UUID
        public init(token: UUID) { self.token = token }
    }
    /// `extension.commitSelection`: dictation made `body` a comment on the selection `token` names.
    nonisolated public struct SelectionCommit: Codable, Sendable, Equatable {
        public var token: UUID
        public var body: String
        public init(token: UUID, body: String) { self.token = token; self.body = body }
    }
    /// `collab.report`: this person's highlight in the session, and what they are doing with it.
    nonisolated public struct CollabReport: Codable, Sendable, Equatable {
        /// Nil: the person has no highlight in this session any more.
        public var selection: ExtensionSharedSelection?
        /// `typing`, `speaking`, or nil.
        public var activity: String?
        public init(selection: ExtensionSharedSelection?, activity: String?) { self.selection = selection; self.activity = activity }
    }
}

// MARK: - Work42's end

/// What answers an extension's `comments.*` calls (3.9.0). Work42 sets one per link on `ExtensionHostServer.comments`; unset, the
/// calls fail with a named error. Work42 validates every call against the call's session and the plugin's widgets: a path that does not
/// start with `"<sessionId>/"`, or a `widgetDocument` slug that is not one of the plugin's widgets, is refused.
@MainActor
public protocol ExtensionCommentHost: AnyObject {
    /// `comments.append`: append `comment` (with its id) to the session's store.
    func append(_ comment: ExtensionDocumentComment, for call: ExtensionCall) async throws
    /// `comments.remove`: remove the session's document comment `id`, if it has one.
    func remove(id: UUID, for call: ExtensionCall) async throws
    /// `comments.update`.
    func update(id: UUID, body: String, for call: ExtensionCall) async throws
    /// `comments.clear`: remove these of the session's document comments, never any other.
    func clear(ids: [UUID], for call: ExtensionCall) async throws
    /// `comments.watch`: the session's document comments this plugin may see, now and on each change (debounced, about 50 ms).
    func watch(for call: ExtensionCall) throws -> AsyncStream<ExtensionPayload.CommentSnapshot>
    /// `comments.presentSelection`: register the selection in the window of the scene that sent it (the call comes on that scene's
    /// connection), with a `makeComment` that sends `extension.commitSelection` (`ExtensionHostLink.commitSelection`).
    func presentSelection(_ selection: ExtensionPayload.SelectionPresent, for call: ExtensionCall) async throws
    /// `comments.clearSelection`: take the selection `token` back, if it is still the one registered.
    func clearSelection(token: UUID, for call: ExtensionCall) async throws
}

/// What answers an extension's `collab.*` calls (3.9.0). Work42 sets one per link on `ExtensionHostServer.collaboration`; unset, the
/// calls fail with a named error. Work42 stamps the identity of the person on this Mac on every report, and never takes it from the
/// extension.
@MainActor
public protocol ExtensionCollaborationHost: AnyObject {
    /// `collab.report`: this person's highlight and activity in the call's session, from this link (nil selection: gone).
    func report(_ report: ExtensionPayload.CollabReport, for call: ExtensionCall) async throws
    /// `collab.watch`: the others' highlights in the call's session that are in this plugin's widgets (debounced, about 50 ms).
    func watch(for call: ExtensionCall) throws -> AsyncStream<ExtensionRemoteSelections>
}

@MainActor
extension ExtensionHostLink {

    /// How long dictation's commit waits for the extension before Work42 adds the comment on the widget instead.
    nonisolated public static let commitSelectionTimeout: Duration = .seconds(10)

    /// Runs the `makeComment` of the selection `token` names in the extension, with `body` (`extension.commitSelection`). False when it
    /// could not: the extension died, does not know the token, is older than 3.9.0, or did not answer within `timeout`. Work42 then
    /// appends `.widget(slug:sourceLabel:)` with the excerpt and `body`, so the comment is never lost (it only loses its line anchor).
    public func commitSelection(token: UUID, body: String, widgetId: String, sessionId: String,
                                timeout: Duration = ExtensionHostLink.commitSelectionTimeout) async -> Bool {
        let call: ExtensionCall
        do {
            call = try ExtensionCall.make(service: "extension", method: "commitSelection", sessionId: sessionId, widgetId: widgetId,
                                          payload: ExtensionPayload.SelectionCommit(token: token, body: body))
        } catch {
            return false
        }
        return await ExtensionDeadline.answer(within: timeout, fallback: false, sleep: ExtensionDeadline.sleep) { @MainActor [weak self] in
            guard let self else { return false }
            do {
                _ = try await self.send(call, kind: .work, as: ExtensionEmpty.self)
                return true
            } catch {
                ExtensionLog.comments.notice("commit-selection-fallback widget=\(widgetId, privacy: .public) error=\(String(describing: error), privacy: .public)")
                throw error
            }
        }
    }
}

// MARK: - The calls, extension side

/// The `comments.*` calls on one scope.
nonisolated struct ExtensionCommentsProxy {
    let scope: ExtensionServiceScope

    func append(_ comment: ExtensionDocumentComment) async throws {
        try await scope.call(.commentsAppend, ExtensionPayload.CommentAppend(comment: comment))
    }
    func remove(id: UUID) async throws { try await scope.call(.commentsRemove, ExtensionPayload.CommentId(id: id)) }
    func update(id: UUID, body: String) async throws {
        try await scope.call(.commentsUpdate, ExtensionPayload.CommentUpdate(id: id, body: body))
    }
    func clear(ids: [UUID]) async throws { try await scope.call(.commentsClear, ExtensionPayload.CommentIds(ids: ids)) }
    func watch() -> AsyncStream<ExtensionPayload.CommentSnapshot> {
        decodedStream(scope.subscribe(.commentsWatch, ExtensionEmpty()), as: ExtensionPayload.CommentSnapshot.self)
    }
    func presentSelection(_ selection: ExtensionPayload.SelectionPresent) async throws {
        try await scope.call(.commentsPresentSelection, selection)
    }
    func clearSelection(token: UUID) async throws {
        try await scope.call(.commentsClearSelection, ExtensionPayload.SelectionToken(token: token))
    }
}

/// The `collab.*` calls on one scope.
nonisolated struct ExtensionCollabProxy {
    let scope: ExtensionServiceScope

    func report(_ report: ExtensionPayload.CollabReport) async throws { try await scope.call(.collabReport, report) }
    func watch() -> AsyncStream<ExtensionRemoteSelections> {
        decodedStream(scope.subscribe(.collabWatch, ExtensionEmpty()), as: ExtensionRemoteSelections.self)
    }
}

// MARK: - Pacing what Work42 pushes

/// How often a push from Work42 may reach a scene's views (WOR-937: never faster than every 50 ms).
@MainActor
enum ExtensionPushPacing {
    static var minimumInterval: Duration = .milliseconds(50)
}

/// Applies the latest of the values pushed to it, at most once per `interval`: the first at once, a burst's last one `interval` after
/// the one before. Nothing runs while nothing is pushed; it never polls.
@MainActor
final class ExtensionPushCoalescer<Value> {
    private let interval: Duration
    private let apply: (Value) -> Void
    private var pending: Value?
    private var lastApplied: ContinuousClock.Instant?
    private var timer: Task<Void, Never>?
    /// How many values were applied, for tests.
    private(set) var applications = 0

    init(interval: Duration = ExtensionPushPacing.minimumInterval, apply: @escaping (Value) -> Void) {
        self.interval = interval
        self.apply = apply
    }

    func push(_ value: Value) {
        pending = value
        guard timer == nil else { return }
        let now = ContinuousClock.now
        guard let lastApplied, now - lastApplied < interval else {
            flush()
            return
        }
        let wait = interval - (now - lastApplied)
        timer = Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            guard !Task.isCancelled, let self else { return }
            self.timer = nil
            self.flush()
        }
    }

    /// Drops what is waiting (the source ended or the session went).
    func cancel() {
        timer?.cancel()
        timer = nil
        pending = nil
    }

    private func flush() {
        guard let value = pending else { return }
        pending = nil
        lastApplied = .now
        applications += 1
        apply(value)
    }
}

// MARK: - Sending in order

/// Runs sends one at a time, in the order they were asked for. A send with a `key` replaces one with the same key that has not gone
/// yet: only the latest of a person's highlight, or of a scene's selection, is worth sending.
@MainActor
final class ExtensionOrderedSender {
    private var queue: [(key: String?, send: @MainActor () async -> Void)] = []
    private var running: Task<Void, Never>?

    func send(key: String? = nil, _ send: @escaping @MainActor () async -> Void) {
        if let key, let index = queue.firstIndex(where: { $0.key == key }) {
            queue[index].send = send
        } else {
            queue.append((key, send))
        }
        guard running == nil else { return }
        running = Task { @MainActor [weak self] in
            while let self, !self.queue.isEmpty {
                let next = self.queue.removeFirst()
                await next.send()
            }
            self?.running = nil
        }
    }

    /// Returns once everything asked for so far has been sent, for tests.
    func flush() async {
        while let running { await running.value }
    }
}

// MARK: - Comments: one mirrored store per session

/// Each session's comment store in this process: a real `PendingCommentsStore` that every scene of the session shares (in process,
/// every widget of a session shares one), mirrored with Work42's.
@MainActor
final class ExtensionSessionComments {

    /// One session's store, what is sent for it and what Work42 last said.
    final class Session: PendingCommentsMirroring {
        let id: String
        let store = PendingCommentsStore()
        /// The widget whose scene attached last: the envelope of the calls that are about the whole session.
        var widgetId: String
        weak var owner: ExtensionSessionComments?
        fileprivate var watch: Task<Void, Never>?
        fileprivate var snapshots: ExtensionPushCoalescer<[ExtensionDocumentComment]>?
        /// What Work42 last sent, before the changes still on their way are laid over it.
        fileprivate var confirmed: [PendingComment] = []
        /// Appended here and not yet in a snapshot.
        fileprivate var unconfirmed: [UUID: PendingComment] = [:]
        /// Removed here and still in the last snapshot.
        fileprivate var removing: Set<UUID> = []
        /// Bodies changed here and not yet in a snapshot.
        fileprivate var updating: [UUID: String] = [:]

        init(id: String, widgetId: String) {
            self.id = id
            self.widgetId = widgetId
        }

        func mirrorAppended(_ comment: PendingComment) { owner?.appended(comment, in: self) }
        func mirrorRemoved(id: UUID) { owner?.removed(id, in: self) }
        func mirrorUpdated(id: UUID, body: String) { owner?.updated(id, body: body, in: self) }
        func mirrorCleared(ids: [UUID]) { owner?.cleared(ids, in: self) }

        /// The snapshots applied so far, for tests.
        var appliedSnapshots: Int { snapshots?.applications ?? 0 }
        var isWatching: Bool { watch != nil }
    }

    /// One change on its way to Work42.
    private enum Change {
        case append(ExtensionDocumentComment)
        /// A comment on the whole widget (the seam's unanchored comment): sent as `composer.attach`, which Work42 has answered since 3.2.0.
        case attach(widgetId: String, sourceLabel: String, excerpt: String, body: String)
        case remove(UUID)
        case update(UUID, String)
        case clear([UUID])

        var name: String {
            switch self {
            case .append: "comments.append"
            case .attach: "composer.attach"
            case .remove: "comments.remove"
            case .update: "comments.update"
            case .clear: "comments.clear"
            }
        }
    }

    private(set) var sessions: [String: Session] = [:]
    private var channel: ExtensionChannel?
    private let sender = ExtensionOrderedSender()
    /// Changes the connection was lost under: sent again, in order, when Work42 connects again.
    private var outbox: [(sessionId: String, widgetId: String, change: Change)] = []
    /// How long a change Work42 accepted is laid over its snapshots before the snapshots alone decide.
    static var confirmationWait: Duration = .seconds(5)

    /// The store `sessionId`'s scenes share, made (and watched) on first use. `widgetId` is the scene asking.
    func store(sessionId: String, widgetId: String) -> PendingCommentsStore {
        let session = sessions[sessionId] ?? {
            let made = Session(id: sessionId, widgetId: widgetId)
            made.owner = self
            made.store.mirror = made
            made.snapshots = ExtensionPushCoalescer { [weak self, weak made] comments in
                guard let self, let made else { return }
                self.apply(comments, to: made)
            }
            sessions[sessionId] = made
            return made
        }()
        session.widgetId = widgetId
        startWatching(session)
        return session.store
    }

    /// Work42 connected (again): changes lost on the way are sent, then every session is watched again, so the first snapshot after
    /// them is the truth.
    func connect(_ channel: ExtensionChannel) {
        self.channel = channel
        let pending = outbox
        outbox = []
        for entry in pending { send(entry.change, sessionId: entry.sessionId, widgetId: entry.widgetId) }
        for session in sessions.values { startWatching(session) }
    }

    /// The session ended: its store stops mirroring and its watch ends.
    func release(_ sessionId: String) {
        guard let session = sessions.removeValue(forKey: sessionId) else { return }
        session.watch?.cancel()
        session.watch = nil
        session.snapshots?.cancel()
        session.store.mirror = nil
        outbox.removeAll { $0.sessionId == sessionId }
    }

    /// Returns once every change made so far has been answered, for tests.
    func flush() async { await sender.flush() }

    // MARK: Watching

    private func startWatching(_ session: Session) {
        guard session.watch == nil, let channel, !channel.isClosed else { return }
        let proxy = ExtensionCommentsProxy(scope: ExtensionServiceScope(channel: channel, sessionId: session.id, widgetId: session.widgetId))
        session.watch = Task { @MainActor [weak session] in
            for await snapshot in proxy.watch() {
                guard let session else { return }
                session.snapshots?.push(snapshot.comments)
            }
            // Work42 ended it, or the connection went: the store keeps the last snapshot (its marks stay) until a new watch's first one.
            guard let session, !Task.isCancelled else { return }
            ExtensionLog.comments.notice("comments-watch-ended session=\(session.id, privacy: .public)")
            session.watch = nil
        }
    }

    /// Work42's snapshot, with the changes still on their way laid over it.
    private func apply(_ comments: [ExtensionDocumentComment], to session: Session) {
        let confirmed = comments.compactMap(\.pendingComment)
        session.confirmed = confirmed
        let ids = Set(confirmed.map(\.id))
        for id in ids { session.unconfirmed[id] = nil }
        session.removing = session.removing.filter { ids.contains($0) }
        for comment in confirmed where session.updating[comment.id] == comment.body { session.updating[comment.id] = nil }
        reapply(session)
    }

    private func reapply(_ session: Session) {
        var merged = session.confirmed.filter { !session.removing.contains($0.id) }.map { comment in
            guard let body = session.updating[comment.id] else { return comment }
            var changed = comment
            changed.body = body
            return changed
        }
        let local = session.store.comments.map(\.id)
        let waiting = session.unconfirmed.values.sorted {
            (local.firstIndex(of: $0.id) ?? .max) < (local.firstIndex(of: $1.id) ?? .max)
        }
        merged.append(contentsOf: waiting)
        session.store.applyMirror(merged)
    }

    // MARK: Local changes

    fileprivate func appended(_ comment: PendingComment, in session: Session) {
        if let document = ExtensionDocumentComment(comment) {
            session.unconfirmed[comment.id] = comment
            send(.append(document), sessionId: session.id, widgetId: session.widgetId)
        } else if case .widget(let slug, let label, _) = comment.source {
            send(.attach(widgetId: slug, sourceLabel: label, excerpt: comment.excerpt, body: comment.body), sessionId: session.id,
                 widgetId: slug)
        } else {
            ExtensionLog.comments.error("comment-not-mirrored session=\(session.id, privacy: .public) kind=\(comment.kindTag, privacy: .public)")
        }
    }

    fileprivate func removed(_ id: UUID, in session: Session) {
        session.unconfirmed[id] = nil
        session.updating[id] = nil
        session.removing.insert(id)
        send(.remove(id), sessionId: session.id, widgetId: session.widgetId)
    }

    fileprivate func updated(_ id: UUID, body: String, in session: Session) {
        if var waiting = session.unconfirmed[id] {
            waiting.body = body
            session.unconfirmed[id] = waiting
        } else {
            session.updating[id] = body
        }
        send(.update(id, body), sessionId: session.id, widgetId: session.widgetId)
    }

    fileprivate func cleared(_ ids: [UUID], in session: Session) {
        for id in ids {
            session.unconfirmed[id] = nil
            session.updating[id] = nil
        }
        session.removing.formUnion(ids)
        guard !ids.isEmpty else { return }
        send(.clear(ids), sessionId: session.id, widgetId: session.widgetId)
    }

    private func send(_ change: Change, sessionId: String, widgetId: String) {
        sender.send { [weak self] in
            guard let self else { return }
            guard let channel = self.channel, !channel.isClosed else {
                self.outbox.append((sessionId, widgetId, change))
                return
            }
            let scope = ExtensionServiceScope(channel: channel, sessionId: sessionId, widgetId: widgetId)
            let proxy = ExtensionCommentsProxy(scope: scope)
            do {
                switch change {
                case .append(let comment): try await proxy.append(comment)
                case .attach(_, let label, let excerpt, let body):
                    try await ExtensionComposerProxy(scope: scope).attach(sourceLabel: label, excerpt: excerpt, body: body)
                case .remove(let id): try await proxy.remove(id: id)
                case .update(let id, let body): try await proxy.update(id: id, body: body)
                case .clear(let ids): try await proxy.clear(ids: ids)
                }
                self.accepted(change, sessionId: sessionId)
            } catch {
                if channel.isClosed {
                    // Lost on the way: sent again when Work42 connects again (Work42 keys comments by their id).
                    self.outbox.append((sessionId, widgetId, change))
                } else {
                    ExtensionLog.comments.error("comment-change-refused call=\(change.name, privacy: .public) session=\(sessionId, privacy: .public) error=\(String(describing: error), privacy: .public)")
                    self.refused(change, sessionId: sessionId)
                }
            }
        }
    }

    /// Work42 took the change: its snapshots show it soon. If none does within `confirmationWait` (no watch, or a snapshot that
    /// leaves it out), the snapshots alone decide from then on.
    private func accepted(_ change: Change, sessionId: String) {
        let ids: [UUID]
        switch change {
        case .append(let comment): ids = [comment.id]
        case .remove(let id), .update(let id, _): ids = [id]
        case .clear(let cleared): ids = cleared
        case .attach: return
        }
        let wait = Self.confirmationWait
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: wait)
            guard let session = self?.sessions[sessionId] else { return }
            for id in ids {
                session.unconfirmed[id] = nil
                session.removing.remove(id)
                session.updating[id] = nil
            }
        }
    }

    /// Work42 refused the change (a path or widget it does not allow): what Work42 holds is what the store shows.
    private func refused(_ change: Change, sessionId: String) {
        guard let session = sessions[sessionId] else { return }
        switch change {
        case .append(let comment): session.unconfirmed[comment.id] = nil
        case .remove(let id): session.removing.remove(id)
        case .update(let id, _): session.updating[id] = nil
        case .clear(let ids): session.removing.subtract(ids)
        case .attach: return
        }
        reapply(session)
    }
}

// MARK: - Dictation: the registry's forwarder

/// The registry's forwarder in an extension process: every selection a scene presents goes to Work42, which registers it in that
/// scene's window; dictation's commit comes back by token. One per process, like the registry.
@MainActor
final class ExtensionAnnotationForwarder: AnnotationForwarding {
    static let shared = ExtensionAnnotationForwarder()

    /// A selection Work42 may commit.
    struct Held {
        let selection: CommentableSelection
        /// The registry window it was presented in (nil: the shared slot), which a commit uses up.
        let window: WindowFocus.ID?
        let sessionId: String
        let widgetId: String
    }

    private struct WeakScene { weak var model: Work42SceneModel? }
    private var scenes: [WindowFocus.ID: WeakScene] = [:]
    /// The scene that presented last: a present that names no window (a popover's composer before 3.9.0) goes to it.
    private weak var lastPresenting: Work42SceneModel?
    private var held: [UUID: Held] = [:]
    private var heldOrder: [UUID] = []
    /// The token each scene's window holds in Work42 now, and whether it was presented without a window.
    private var current: [WindowFocus.ID: (token: UUID, unscoped: Bool)] = [:]
    private let sender = ExtensionOrderedSender()
    /// How many selections are kept for a commit: a dictation that started on an older selection still finds it.
    static let kept = 16

    /// A scene that attached: its window is `model.windowID`.
    func register(_ model: Work42SceneModel) {
        scenes = scenes.filter { $0.value.model != nil }
        scenes[model.windowID] = WeakScene(model: model)
    }

    func forwardPresent(_ selection: CommentableSelection, window: WindowFocus.ID?, owner: String?) {
        guard let model = scene(for: window), let attachment = model.attachment else { return }
        lastPresenting = model
        let token = UUID()
        hold(token, Held(selection: selection, window: window, sessionId: attachment.sessionId, widgetId: attachment.widgetId))
        current[model.windowID] = (token, window == nil)
        let present = ExtensionPayload.SelectionPresent(token: token, sourceLabel: selection.sourceLabel, excerpt: selection.excerpt,
                                                        surface: attachment.surface)
        send(for: model, attachment) { try await $0.presentSelection(present) }
    }

    func forwardClear(window: WindowFocus.ID?, owner: String?) {
        guard let model = scene(for: window), let attachment = model.attachment,
              let held = current[model.windowID], held.unscoped == (window == nil) else { return }
        current[model.windowID] = nil
        send(for: model, attachment) { try await $0.clearSelection(token: held.token) }
    }

    /// `extension.commitSelection`: runs the selection's own `makeComment` with `body`, once, then the highlight is used up.
    func commit(token: UUID, body: String, sessionId: String?) throws {
        guard let selection = held[token], sessionId == nil || sessionId == selection.sessionId else {
            throw WidgetServiceError(message: "no selection \(token.uuidString) is held for dictation",
                                     suggestion: "Work42 adds the comment on the widget instead")
        }
        held[token] = nil
        heldOrder.removeAll { $0 == token }
        selection.selection.makeComment(body)
        AnnotationRegistry.shared.highlightUsedUp(in: selection.window)
    }

    /// The session ended: nothing of it can be committed any more.
    func release(_ sessionId: String) {
        for (token, entry) in held where entry.sessionId == sessionId { held[token] = nil }
        heldOrder.removeAll { held[$0] == nil }
    }

    /// Holds `selection` under `token` (also how a test or a frozen exchange gives the runtime a selection to commit).
    func hold(_ token: UUID, _ selection: Held) {
        held[token] = selection
        heldOrder.append(token)
        while heldOrder.count > Self.kept { held[heldOrder.removeFirst()] = nil }
    }

    func isHolding(_ token: UUID) -> Bool { held[token] != nil }

    /// Returns once every present and clear so far has been answered, for tests.
    func flush() async { await sender.flush() }

    private func scene(for window: WindowFocus.ID?) -> Work42SceneModel? {
        guard let window else { return lastPresenting }
        return scenes[window]?.model
    }

    /// Sends on the scene's own connection, which tells Work42 which scene (so which window) it is; the process's otherwise.
    private func send(for model: Work42SceneModel, _ attachment: Work42SceneModel.Attachment,
                      _ body: @escaping @MainActor (ExtensionCommentsProxy) async throws -> Void) {
        guard let channel = model.sceneChannel ?? model.runtime?.channel else { return }
        let proxy = ExtensionCommentsProxy(scope: ExtensionServiceScope(channel: channel, sessionId: attachment.sessionId,
                                                                        widgetId: attachment.widgetId))
        sender.send(key: "selection:\(model.windowID.hashValue)") {
            do { try await body(proxy) } catch {
                ExtensionLog.comments.notice("selection-forward-failed widget=\(attachment.widgetId, privacy: .public) error=\(String(describing: error), privacy: .public)")
            }
        }
    }
}

// MARK: - Shared highlights: the hub's connection per session

/// Connects the process's `SharedSelectionHub` to Work42 for each session a sharing scene shows: this person's highlight out, the
/// others' in.
@MainActor
final class ExtensionSessionCollab {

    final class Session {
        let id: String
        /// The plugin widget behind each place's layout id, for the envelope of a report.
        var widgets: [String: String] = [:]
        var lastWidgetId: String
        fileprivate var connected = false
        fileprivate var watch: Task<Void, Never>?
        fileprivate var remote: ExtensionPushCoalescer<[ExtensionRemoteSelection]>?
        /// The report Work42 has: nothing is sent twice, and nothing before there is something to say.
        fileprivate var sent = ExtensionPayload.CollabReport(selection: nil, activity: nil)

        init(id: String, widgetId: String) {
            self.id = id
            self.lastWidgetId = widgetId
        }

        var appliedUpdates: Int { remote?.applications ?? 0 }
        var isWatching: Bool { watch != nil }
    }

    /// The hub this process shares through (the process's; a test may give its own).
    static var hub: SharedSelectionHub { .shared }

    private(set) var sessions: [String: Session] = [:]
    private var channel: ExtensionChannel?
    private let sender = ExtensionOrderedSender()

    /// A scene of `widgetId` shares at `place`: the session's highlights are connected and watched.
    func retain(place: SharedSelectionPlace, widgetId: String) {
        let session = sessions[place.session] ?? {
            let made = Session(id: place.session, widgetId: widgetId)
            let id = place.session
            made.remote = ExtensionPushCoalescer { selections in
                Self.hub.update(selections.map(\.remote), in: id)
            }
            sessions[place.session] = made
            return made
        }()
        session.widgets[place.widget] = widgetId
        session.lastWidgetId = widgetId
        connect(session)
        startWatching(session)
    }

    /// Work42 connected (again): each session's highlight is sent again, and the others' watched again.
    func connect(_ channel: ExtensionChannel) {
        self.channel = channel
        for session in sessions.values {
            session.sent = ExtensionPayload.CollabReport(selection: nil, activity: nil)
            session.connected = false
            connect(session)
            startWatching(session)
        }
    }

    /// The session ended: its highlight goes for the others, and the others' go here.
    func release(_ sessionId: String) {
        guard let session = sessions.removeValue(forKey: sessionId) else { return }
        session.watch?.cancel()
        session.watch = nil
        session.remote?.cancel()
        Self.hub.disconnect(session: sessionId)
        let gone = ExtensionPayload.CollabReport(selection: nil, activity: nil)
        if session.sent != gone { report(gone, session: sessionId, widgetId: session.lastWidgetId) }
    }

    /// Returns once every report so far has been answered, for tests.
    func flush() async { await sender.flush() }

    private func connect(_ session: Session) {
        guard !session.connected else { return }
        session.connected = true
        Self.hub.connect(session: session.id) { [weak self, weak session] local, activity in
            guard let self, let session else { return }
            let report = ExtensionPayload.CollabReport(selection: local.map(ExtensionSharedSelection.init), activity: activity?.rawValue)
            guard report != session.sent else { return }
            session.sent = report
            let widgetId = local.flatMap { session.widgets[$0.place.widget] } ?? session.lastWidgetId
            self.report(report, session: session.id, widgetId: widgetId)
        }
    }

    private func report(_ report: ExtensionPayload.CollabReport, session: String, widgetId: String) {
        guard let channel, !channel.isClosed else { return }
        let proxy = ExtensionCollabProxy(scope: ExtensionServiceScope(channel: channel, sessionId: session, widgetId: widgetId))
        sender.send(key: "collab:\(session)") {
            do { try await proxy.report(report) } catch {
                ExtensionLog.comments.notice("collab-report-failed session=\(session, privacy: .public) error=\(String(describing: error), privacy: .public)")
            }
        }
    }

    private func startWatching(_ session: Session) {
        guard session.watch == nil, let channel, !channel.isClosed else { return }
        let proxy = ExtensionCollabProxy(scope: ExtensionServiceScope(channel: channel, sessionId: session.id, widgetId: session.lastWidgetId))
        session.watch = Task { @MainActor [weak session] in
            for await item in proxy.watch() {
                guard let session else { return }
                session.remote?.push(item.selections)
            }
            guard let session, !Task.isCancelled else { return }
            // The stream ended (Work42 or the connection went): nobody's dart stays behind.
            session.remote?.cancel()
            Self.hub.update([], in: session.id)
            session.watch = nil
            ExtensionLog.comments.notice("collab-watch-ended session=\(session.id, privacy: .public)")
        }
    }
}
