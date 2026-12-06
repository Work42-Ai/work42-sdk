// ExtensionScenes.swift — one widget scene's state, and how a scene's view finds its connection (SDK 3.8.0, WOR-933).
//
// ExtensionKit makes a scene's SwiftUI view and its XPC connection separately and gives them nothing in common: the view
// comes from `PrimitiveAppExtensionScene`'s `content: () -> Content`, the connection from `onConnection: (NSXPCConnection) ->
// Bool`, with no scene id on either (checked against the macOS 27.2 SDK). So they are paired in arrival order: whichever comes
// first parks a model and the other takes it (WOR-861). Two scenes of one extension process that activate at the same time can
// cross: A's connection ends up driving B's view (WOR-932's side finding).
//
// The rule that keeps the pairing right: **Work42 activates one scene of an extension process at a time**, and configures the
// next one only after the previous one's `scene.attach` replied. Since 3.8.0 the scene answers `scene.attach` only once its
// view has taken the model too (or after `viewWait`), so a reply means both halves of that scene met, and the waiting lists
// never hold more than one model. A second entry means two scenes activated at once: it is logged, and debug builds stop on
// an assertion, instead of silently crossing.
//
// Plain Swift on the main actor, so it is tested without ExtensionKit; `Work42PluginExtension` connects it to the real scene.

import Foundation
import os
import SwiftUI
import Work42PluginKit

// MARK: - Pairing

/// Pairs each scene's view with its connection in arrival order, and reports when two scenes overlap.
@MainActor
final class ExtensionScenePairing<Model: AnyObject> {
    private(set) var waitingForView: [Model] = []
    private(set) var waitingForConnection: [Model] = []
    private let make: () -> Model
    /// Told when a waiting list would hold a second model: two scenes activated at once, which can cross them.
    var onOverlap: (String) -> Void = { message in assertionFailure(message) }

    init(make: @escaping () -> Model) { self.make = make }

    /// The model for a scene view that just appeared.
    func forView() -> Model {
        if !waitingForView.isEmpty { return waitingForView.removeFirst() }
        return park(in: &waitingForConnection, side: "views")
    }

    /// The model for a scene connection that just arrived.
    func forConnection() -> Model {
        if !waitingForConnection.isEmpty { return waitingForConnection.removeFirst() }
        return park(in: &waitingForView, side: "connections")
    }

    private func park(in list: inout [Model], side: String) -> Model {
        if !list.isEmpty {
            let message = "two scenes of this extension activated at once (\(list.count + 1) \(side) waiting): Work42 must activate one scene per extension process at a time, after the previous scene.attach replied"
            ExtensionLog.scene.fault("\(message, privacy: .public)")
            onOverlap(message)
        }
        let model = make()
        list.append(model)
        return model
    }
}

// MARK: - A scene

/// One widget scene's state: what it shows, its spots, and whether its view has taken it.
@MainActor
final class Work42SceneModel: ObservableObject {
    /// The pairing every scene of this process goes through.
    static let pairing = ExtensionScenePairing { Work42SceneModel() }

    /// How long `scene.attach` waits for the scene's view before it replies anyway.
    static var viewWait: Duration = .seconds(2)

    @Published var content: AnyView?
    @Published var failure: String?
    let spots = ExtensionSceneSpots()

    /// What the scene's content was last attached with (3.9.0): every scene, browser or not, gets the session's comment store, the
    /// widget's services, a window of its own, its place and its widget, so every SDK text surface in it comments, dictates and shares
    /// as in process (WOR-936 B, G, H).
    struct Attachment {
        let widgetId: String
        let sessionId: String
        let surface: String?
        let store: PendingCommentsStore
        let services: SessionServices
        let place: SharedSelectionPlace?
        let commentContext: WidgetCommentContext?
    }
    private(set) var attachment: Attachment?
    /// The scene's window for the registry (`\.windowFocusID`): a selection forwarded from it says which scene it came from.
    var windowID: WindowFocus.ID { ObjectIdentifier(self) }
    /// The scene's own connection to Work42 (its spots and its selections go on it), once ExtensionKit gave it.
    var sceneChannel: ExtensionChannel? { spots.channel }
    /// The runtime the scene was attached by: its connection is the fallback for the scene's.
    private(set) weak var runtime: Work42ExtensionRuntime?

    private var lastContentSize: CGSize?
    private var contentSizeTail: Task<Void, Never>?

    /// Reports only real, changed pill content; the scene channel binds the report to this exact scene at the host.
    func reportContentSize(_ size: CGSize) {
        guard let attachment, attachment.surface == ExtensionSurface.pill, let channel = sceneChannel,
              size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else { return }
        if let last = lastContentSize,
           abs(last.width - size.width) < 0.5, abs(last.height - size.height) < 0.5 { return }
        lastContentSize = size
        let previous = contentSizeTail
        contentSizeTail = Task { @MainActor in
            await previous?.value
            do {
                try await channel.call("scene", "contentSize", sessionId: attachment.sessionId, widgetId: attachment.widgetId,
                                       payload: ExtensionPayload.ContentSize(width: size.width, height: size.height))
            } catch {
                ExtensionLog.scene.error("content-size-failed widget=\(attachment.widgetId, privacy: .public) error=\(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Wait for ordered size reports, without a real ExtensionKit scene, in tests.
    func flushContentSize() async { await contentSizeTail?.value }

    private(set) var hasView = false
    private var viewWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]

    static func forView() -> Work42SceneModel {
        let model = pairing.forView()
        model.viewArrived()
        return model
    }

    static func forConnection() -> Work42SceneModel { pairing.forConnection() }

    /// The scene's view took this model.
    func viewArrived() {
        hasView = true
        let waiters = viewWaiters.values
        viewWaiters = [:]
        for waiter in waiters { waiter.resume() }
    }

    /// Returns when the view took this model, or after `timeout`.
    func waitForView(timeout: Duration) async {
        if hasView { return }
        let id = UUID()
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            viewWaiters[id] = continuation
            Task { @MainActor in
                try? await Task.sleep(for: timeout)
                guard let waiter = self.viewWaiters.removeValue(forKey: id) else { return }
                ExtensionLog.scene.notice("scene-attach-replied-without-view after=\(String(describing: timeout), privacy: .public)")
                waiter.resume()
            }
        }
    }

    /// `scene.attach`: shows `widgetId`'s view for `sessionId`, with the host drawing its browsers when the host says so, then
    /// replies once the view has taken this model.
    func attach(_ call: ExtensionCall, runtime: Work42ExtensionRuntime?) async -> ExtensionReply {
        let reply: ExtensionReply
        do {
            guard let runtime else { throw WidgetServiceError.hostInterrupted }
            guard let widgetId = call.widgetId, let sessionId = call.sessionId else {
                throw WidgetServiceError(message: "scene.attach needs a widgetId and a sessionId",
                                         suggestion: "the host must set both on the scene's first call")
            }
            let context = try ExtensionJSON.decode(ExtensionPayload.SessionContext.self, from: call.payload)
            // The tile by default; since 3.4.0 the host may ask for the pill, the custom header or an action-area popover.
            let view = try runtime.view(widgetId: widgetId, sessionId: sessionId, worktreePath: context.worktreePath,
                                        surface: context.surface)
            // 3.9.0: the session's comments, dictation and shared highlights, for every scene.
            let wired = try runtime.sceneWiring(widgetId: widgetId, sessionId: sessionId, context: context)
            self.runtime = runtime
            attachment = wired
            lastContentSize = nil
            runtime.annotations.register(self)
            let session = AnyView(view
                .environment(\.pendingComments, wired.store)
                .environmentObject(wired.store)
                .environment(\.widgetSessionServices, wired.services)
                .environment(\.windowFocusID, windowID)
                .environment(\.sharedSelectionPlace, wired.place)
                .environment(\.widgetCommentContext, wired.commentContext))
            if context.hostBrowser == true {
                // 3.8.0: every BrowserSurface in this scene is a spot Work42 draws over.
                spots.attached(widgetId: widgetId, sessionId: sessionId, surface: context.surface)
                runtime.track(spots)
                content = AnyView(session.environment(\.hostBrowserSpotReporter, spots.reporter))
            } else {
                spots.reset()
                content = session
            }
            failure = nil
            reply = try .success(ExtensionEmpty())
        } catch {
            failure = (error as? WidgetServiceError)?.errorDescription ?? error.localizedDescription
            reply = .failure(error)
        }
        await waitForView(timeout: Self.viewWait)
        return reply
    }
}

struct Work42SceneView: View {
    @StateObject private var model = Work42SceneModel.forView()

    var body: some View {
        if let content = model.content {
            if model.attachment?.surface == ExtensionSurface.pill {
                content
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                        model.reportContentSize(size)
                    }
            } else {
                content
            }
        } else if let failure = model.failure {
            Text(failure).foregroundStyle(.secondary).padding()
        } else {
            Color.clear
        }
    }
}
