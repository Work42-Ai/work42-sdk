// HostBrowser.swift - a browser-backed widget whose browser Work42 draws, in process and in an extension alike (SDK 3.8.0, WOR-933).
//
// In process, a `BrowserSurface` builds its web view in Work42's own process, so the browser is Work42's: signed in with the
// Browser widget's login, visible to agents, the iPad mirror and snapshots. An extension runs in its own sandboxed process, and
// a web view built there is none of that. So in an extension the surface builds no web view: it marks a spot in the widget's
// scene (an empty, transparent view) and reports the spot's frame to Work42, which stacks the widget instance's own browser
// over the scene at exactly that frame (the "over" layout chosen in WOR-932). The widget's code does not change:
//
// ```swift
// final class IssueWidget: Work42HostBrowserWidget {
//     static var hostBrowser: HostBrowserDeclaration { HostBrowserDeclaration() }   // spot "main", login shared with Browser
//     var browserSurface: BrowserSurfaceDeclaration? { ... }                          // from session data, or nil
//     func makeView(services: SessionServices) -> AnyView {
//         AnyView(VStack(spacing: 0) {
//             NoticeBar()                                                             // the widget's own SwiftUI, around the browser
//             BrowserSurface(spec: spec, cacheKey: "main", services: services)        // Work42 draws the browser here
//         })
//     }
// }
// ```
//
// The declaration is static (type-level) so Work42 knows the widget is browser-backed before any session exists or any URL is
// known (`Work42BrowserBacked.browserSurface` is read from an instance, which a session-less widget may answer with nil).
//
// SwiftUI drawn over the spot is hidden under Work42's browser: put notices around it, or present them as a popover, sheet or
// confirmation dialog (separate windows).

import CoreGraphics
import Foundation
import SwiftUI
import Work42UI

/// What a `Work42HostBrowserWidget` says about the browser Work42 draws for each of its instances.
nonisolated public struct HostBrowserDeclaration: Codable, Sendable, Equatable {
    /// The data store every widget browser shares with Work42's Browser widget: one login for both.
    public static let sharedDataStoreKey = "browser"

    /// The `cacheKey` of every `BrowserSurface` the widget places, one spot each. Almost every widget has one, `"main"`.
    public var spotIDs: [String]
    /// The login store Work42's browser for this widget uses. `"browser"` (the default) shares the Browser widget's login.
    public var dataStoreKey: String

    public init(spotIDs: [String] = ["main"], dataStoreKey: String = HostBrowserDeclaration.sharedDataStoreKey) {
        self.spotIDs = spotIDs
        self.dataStoreKey = dataStoreKey
    }
}

/// A browser-backed widget whose browser Work42 owns and draws wherever the widget runs (3.8.0). Each instance (per widget, per
/// session) gets its own tabs, never shared with the Browser widget or another instance; its login is the Browser widget's.
///
/// Discovered by cast, like `Work42BrowserBacked`: a widget that does not conform behaves as before.
public protocol Work42HostBrowserWidget: Work42BrowserBacked {
    /// Read from the type, before any session or URL exists.
    static var hostBrowser: HostBrowserDeclaration { get }
}

// MARK: - The spot a surface marks in an extension

/// Where a spot's page comes from: what Work42 needs to open the widget instance's browser.
nonisolated public struct HostBrowserSpotSpec: Sendable, Equatable {
    public var url: URL
    public var selector: String
    public var dataStoreKey: String
    public var title: String?
    public var icon: String

    public init(url: URL, selector: String, dataStoreKey: String, title: String?, icon: String) {
        self.url = url
        self.selector = selector
        self.dataStoreKey = dataStoreKey
        self.title = title
        self.icon = icon
    }
}

/// How a `BrowserSurface` in an extension tells Work42 where to draw its browser. Work42Extension sets it on a scene's content
/// when the host says it draws browsers there; without it (in process, or a host older than 3.8.0) the surface builds its own
/// web view as before. Plugins never set it.
nonisolated public struct HostBrowserSpotReporter: Sendable {
    /// `spotId` is the surface's `cacheKey`. `frame` is in the scene's coordinate space (points, top-left origin); nil when the
    /// spot left the view or has nothing to show. `spec` is nil until the surface knows its URL.
    public let report: @MainActor @Sendable (_ spotId: String, _ spec: HostBrowserSpotSpec?, _ frame: CGRect?) -> Void
    /// 3.9.0: the `selectionResolver` the surface at `spotId` was built with (nil: none), told before each `report`. Work42Extension
    /// keeps it, so Work42's browser over the spot asks the extension for the plugin's label (`extension.resolveSelection`).
    /// Nil on a reporter made with `init(report:)`.
    public let selectionResolver: (@MainActor @Sendable (_ spotId: String, _ resolver: WebSelectionResolver?) -> Void)?

    public init(report: @escaping @MainActor @Sendable (_ spotId: String, _ spec: HostBrowserSpotSpec?, _ frame: CGRect?) -> Void) {
        self.report = report
        self.selectionResolver = nil
    }

    public init(report: @escaping @MainActor @Sendable (_ spotId: String, _ spec: HostBrowserSpotSpec?, _ frame: CGRect?) -> Void,
                selectionResolver: @escaping @MainActor @Sendable (_ spotId: String, _ resolver: WebSelectionResolver?) -> Void) {
        self.report = report
        self.selectionResolver = selectionResolver
    }
}

private struct HostBrowserSpotReporterKey: EnvironmentKey {
    static let defaultValue: HostBrowserSpotReporter? = nil
}

public extension EnvironmentValues {
    /// Set by Work42Extension around a scene whose host draws its browsers (3.8.0); nil everywhere else.
    var hostBrowserSpotReporter: HostBrowserSpotReporter? {
        get { self[HostBrowserSpotReporterKey.self] }
        set { self[HostBrowserSpotReporterKey.self] = newValue }
    }
}

// MARK: - The spot view

/// Reads `hostBrowserSpotReporter` and hands it to `build`, so the public `BrowserSurface` holds no `@Environment` itself.
struct BrowserSurfaceHostReader<Content: View>: View {
    @Environment(\.hostBrowserSpotReporter) private var reporter
    let build: (HostBrowserSpotReporter?) -> Content

    init(@ViewBuilder build: @escaping (HostBrowserSpotReporter?) -> Content) { self.build = build }

    var body: some View { build(reporter) }
}

/// What a `BrowserSurface` draws in an extension whose host draws its browser: no web view. While the URL is resolving it shows
/// the opening indicator, and a failure shows the error card with Retry, as in process (Work42 draws nothing there yet). Once the
/// URL is known it is an empty, transparent spot that reports its frame, and Work42 stacks the browser over it. The surface's
/// `selectionResolver` goes to the reporter with every report (3.9.0), so Work42's browser gets the plugin's label.
struct BrowserSurfaceSpot: View {
    let spec: BrowserSurfaceSpec
    let spotId: String
    let reporter: HostBrowserSpotReporter
    var selectionResolver: WebSelectionResolver? = nil

    /// A provider's progress. A static URL needs none: it is read from `spec` on every render.
    @State private var phase: Phase = .resolving
    @State private var retry = 0

    enum Phase: Equatable {
        case resolving
        case ready(HostBrowserSpotSpec)
        case failed(String)
    }

    /// A static URL is known now, so no indicator flashes before the spot.
    private var effectivePhase: Phase {
        if case .url(let url) = spec.source { return .ready(Self.spotSpec(spec, url: url)) }
        return phase
    }

    static func spotSpec(_ spec: BrowserSurfaceSpec, url: URL) -> HostBrowserSpotSpec {
        HostBrowserSpotSpec(url: url, selector: spec.selector, dataStoreKey: spec.dataStoreKey, title: spec.title, icon: spec.icon)
    }

    /// The URL `spec` points at, waiting at most `timeout` for a provider.
    static func resolveURL(_ spec: BrowserSurfaceSpec, timeout: Duration = BrowserSurface.openingTimeout) async throws -> URL {
        switch spec.source {
        case .url(let url):
            return url
        case .provider(let provider):
            let timedOut = BrowserSurface.timedOutMessage
            return try await withThrowingTaskGroup(of: URL.self) { group in
                group.addTask { try await provider() }
                group.addTask {
                    try await Task.sleep(for: timeout)
                    throw WidgetServiceError(message: timedOut, suggestion: nil)
                }
                defer { group.cancelAll() }
                guard let url = try await group.next() else { throw CancellationError() }
                return url
            }
        @unknown default:
            throw WidgetServiceError(message: "this browser source is not supported", suggestion: nil)
        }
    }

    var body: some View {
        content
            .task(id: retry) {
                if case .ready = effectivePhase { return }
                phase = .resolving
                do {
                    let url = try await Self.resolveURL(spec)
                    guard !Task.isCancelled else { return }
                    phase = .ready(Self.spotSpec(spec, url: url))
                } catch {
                    guard !Task.isCancelled else { return }
                    phase = .failed((error as? WidgetServiceError)?.message ?? error.localizedDescription)
                }
            }
    }

    @ViewBuilder
    private var content: some View {
        switch effectivePhase {
        case .resolving:
            LoadingIndicator(label: "Opening \(spec.title ?? "Browser")…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            VStack(spacing: DT.s12) {
                Image(systemName: "exclamationmark.triangle")
                    .font(.system(size: 24, weight: .medium))
                    .foregroundStyle(.secondary)
                Text("Couldn't open \(spec.title ?? "Browser")")
                    .font(.system(size: DT.f13, weight: .semibold))
                Text(message)
                    .font(.system(size: DT.f12))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Retry") { retry += 1 }
            }
            .padding(DT.s24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .ready(let start):
            // Transparent and empty: Work42's browser is stacked over this frame. `.global` in a remote scene is the scene's
            // own coordinate space (WOR-932: 0 pt error).
            Color.clear
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .global) }) { frame in
                    // The resolver first, so the report that shows the browser already says whether it has one.
                    reporter.selectionResolver?(spotId, selectionResolver)
                    reporter.report(spotId, start, frame)
                }
                .onDisappear { reporter.report(spotId, start, nil) }
        }
    }
}
