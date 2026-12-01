// ExtensionHostBrowser.swift — Work42 draws an extension widget's browser, over a spot in the widget's scene (SDK 3.8.0, WOR-933).
//
// A `Work42HostBrowserWidget` is described with its `HostBrowserDeclaration` (`ExtensionWidgetDescription.hostBrowser`), so
// Work42 knows before any session that it owns the widget's browser. For each session that shows the widget, Work42 sends
// `extension.activate` (the widget instance runs `activate(services:)` with that session's services) and attaches the scene
// with `SessionContext.hostBrowser = true`. In that scene a `BrowserSurface` builds no web view: it is an empty spot, and the
// scene sends `scene.browserSpot` on its own connection each time the spot's frame changes. Work42 stacks the instance's own
// browser (its own tabs, the shared `"browser"` login) over the scene at exactly that frame. `services.browser` already reaches
// that browser, so tabs work as in process. `extension.releaseSession` ends the instance and drops its spots.
//
// The wire, both directions additive:
//
//   host → extension   extension.activate      { worktreePath }   → {}              (widgetId, sessionId in the envelope)
//   host → extension   scene.attach            { worktreePath, surface?, hostBrowser: true }
//   extension → host   scene.browserSpot       BrowserSpot        → {}              (on the scene connection)
//
// A host older than 3.8.0 never sets `hostBrowser`, so a 3.8.0 extension's surfaces keep building their own web view there.
// 3.9.0 adds the surface's selection resolver and the widget's `isSamePage` (`ExtensionSelectionBridge.swift`).

import CoreGraphics
import Foundation
import os
import SwiftUI
import Work42PluginKit

extension ExtensionPayload {
    /// A rectangle in a scene's coordinate space: points, origin top-left.
    nonisolated public struct SpotRect: Codable, Sendable, Equatable {
        public var x: Double, y: Double, width: Double, height: Double

        public init(x: Double, y: Double, width: Double, height: Double) {
            self.x = x; self.y = y; self.width = width; self.height = height
        }

        public init(_ rect: CGRect) {
            self.init(x: Double(rect.origin.x), y: Double(rect.origin.y), width: Double(rect.width), height: Double(rect.height))
        }

        public var cgRect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    /// `scene.browserSpot`: where one `BrowserSurface` of the scene is, and what it shows. The widget and session are the
    /// envelope's. One host browser per (widget, session, surface, spot).
    nonisolated public struct BrowserSpot: Codable, Sendable, Equatable {
        /// The `BrowserSurface`'s `cacheKey`.
        public var spotId: String
        /// The scene's `ExtensionSurface` (nil: the tile).
        public var surface: String?
        /// Nil when the spot left the view: Work42 hides the browser and keeps its tabs.
        public var frame: SpotRect?
        /// The page the surface was built with. Nil when it has none to show yet.
        public var spec: BrowserStart?
        /// 3.9.0: the surface has a `selectionResolver`, so Work42 asks `extension.resolveSelection` for a comment's label.
        /// Absent (nil, and every 3.8.0 extension): the page-title label, without asking.
        public var hasSelectionResolver: Bool?

        public init(spotId: String, surface: String?, frame: SpotRect?, spec: BrowserStart?) {
            self.spotId = spotId; self.surface = surface; self.frame = frame; self.spec = spec
        }

        public init(spotId: String, surface: String?, frame: SpotRect?, spec: BrowserStart?, hasSelectionResolver: Bool?) {
            self.init(spotId: spotId, surface: surface, frame: frame, spec: spec)
            self.hasSelectionResolver = hasSelectionResolver
        }
    }
}

extension ExtensionLog {
    static let scene = Logger(subsystem: subsystem, category: "scene")
}

// MARK: - A scene's spots (extension side)

/// The spots one scene reports: the last report of each, so a scene that is attached again replays them, and the order they go
/// out in. Plain Swift on the main actor; `Work42SceneModel` owns one per scene, tests drive it over an in-memory channel.
@MainActor
final class ExtensionSceneSpots {

    struct Identity: Equatable {
        let widgetId: String
        let sessionId: String
        let surface: String?
    }

    /// The widget, session and surface the scene was last attached for; nil before `scene.attach` and after the session is released.
    private(set) var identity: Identity?
    /// The last report of each spot, by `spotId`.
    private(set) var spots: [String: ExtensionPayload.BrowserSpot] = [:]
    /// Each spot's `selectionResolver` (3.9.0), by `spotId`: what `extension.resolveSelection` runs.
    private var resolvers: [String: WebSelectionResolver] = [:]
    /// The scene's own connection to Work42.
    var channel: ExtensionChannel?
    /// The send in flight, so reports reach Work42 in the order the frames changed.
    private var tail: Task<Void, Never>?

    /// What the scene's content gets as `hostBrowserSpotReporter`.
    var reporter: HostBrowserSpotReporter {
        HostBrowserSpotReporter(
            report: { [weak self] spotId, spec, frame in self?.report(spotId: spotId, spec: spec, frame: frame) },
            selectionResolver: { [weak self] spotId, resolver in self?.setSelectionResolver(resolver, spotId: spotId) })
    }

    /// The resolver the surface at `spotId` was built with, if any.
    func selectionResolver(spotId: String) -> WebSelectionResolver? { resolvers[spotId] }

    /// The surface at `spotId` has (or no longer has) a resolver. A spot already reported is sent again when that changes, so
    /// Work42 knows whether to ask; the same answer sends nothing (the closure itself is replaced: it may capture newer state).
    func setSelectionResolver(_ resolver: WebSelectionResolver?, spotId: String) {
        let had = resolvers[spotId] != nil
        resolvers[spotId] = resolver
        guard had != (resolver != nil), var spot = spots[spotId] else { return }
        spot.hasSelectionResolver = resolver != nil ? true : nil
        spots[spotId] = spot
        send(spot)
    }

    /// `scene.attach` succeeded for this identity. Another widget, session or surface starts with no spots; the same one is a
    /// re-attach, and every spot's last report is sent again.
    func attached(widgetId: String, sessionId: String, surface: String?) {
        let next = Identity(widgetId: widgetId, sessionId: sessionId, surface: surface)
        guard next == identity else {
            identity = next
            spots = [:]
            resolvers = [:]
            return
        }
        for spotId in spots.keys.sorted() { if let spot = spots[spotId] { send(spot) } }
    }

    /// The session ended (`extension.releaseSession`): its spots are dropped and nothing more is sent for it.
    func releaseSession(_ sessionId: String) {
        guard identity?.sessionId == sessionId else { return }
        identity = nil
        spots = [:]
        resolvers = [:]
    }

    /// The scene no longer draws for the host's browser (attached without `hostBrowser`).
    func reset() {
        identity = nil
        spots = [:]
        resolvers = [:]
    }

    func report(spotId: String, spec: HostBrowserSpotSpec?, frame: CGRect?) {
        guard let identity else { return }
        let spot = ExtensionPayload.BrowserSpot(
            spotId: spotId, surface: identity.surface, frame: frame.map(ExtensionPayload.SpotRect.init),
            spec: spec.map {
                ExtensionPayload.BrowserStart(url: $0.url, selector: $0.selector, dataStoreKey: $0.dataStoreKey, title: $0.title,
                                              icon: $0.icon, cacheKey: spotId)
            },
            hasSelectionResolver: resolvers[spotId] != nil ? true : nil)
        guard spots[spotId] != spot else { return }
        spots[spotId] = spot
        send(spot)
    }

    private func send(_ spot: ExtensionPayload.BrowserSpot) {
        guard let identity, let channel else { return }
        let previous = tail
        tail = Task { @MainActor in
            await previous?.value
            do {
                try await channel.call(ExtensionCallName.sceneBrowserSpot.service, ExtensionCallName.sceneBrowserSpot.method,
                                       sessionId: identity.sessionId, widgetId: identity.widgetId, payload: spot)
            } catch {
                ExtensionLog.scene.error("browser-spot-failed widget=\(identity.widgetId, privacy: .public) spot=\(spot.spotId, privacy: .public) error=\(String(describing: error), privacy: .public)")
            }
        }
    }

    /// Waits until every report sent so far has been answered, for tests.
    func flush() async { await tail?.value }
}
