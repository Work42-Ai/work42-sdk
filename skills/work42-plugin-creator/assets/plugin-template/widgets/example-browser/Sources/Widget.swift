import SwiftUI
import Work42PluginKit

// A browser-based widget uses three things and nothing else: `Work42HostBrowserWidget` (SDK 3.8.0: Work42 owns and draws the
// browser, with its own tabs per widget instance and the Browser widget's login), a `BrowserSurface` placed in the widget's own
// SwiftUI, and `services.browser` (its tabs). `services.browser` is already scoped to this widget in this session, so it takes
// no widget id. Put notices around the surface, never over it: Work42's browser covers anything drawn on top of the spot.
// Do not use `configure:` or `BrowserWidgetModel`: they are deprecated.

final class ExampleBrowserWidget: Work42HostBrowserWidget {
    static var hostBrowser: HostBrowserDeclaration { HostBrowserDeclaration() }

    let id = "example-browser"
    let title = "Example browser"
    let icon = "globe"
    let linkIntents: [WidgetLinkIntentSpec] = []

    var browserSurface: BrowserSurfaceDeclaration? {
        BrowserSurfaceDeclaration(
            spec: BrowserSurfaceSpec(
                url: URL(string: "https://example.com")!, dataStoreKey: HostBrowserDeclaration.sharedDataStoreKey,
                title: "Example"),
            cacheKey: "main")
    }

    func makeView(services: SessionServices) -> AnyView {
        guard let declaration = browserSurface else { return AnyView(Text("No page yet").foregroundStyle(.secondary)) }
        return AnyView(
            VStack(spacing: 0) {
                Text("Example notice: the widget's own SwiftUI goes around the browser.")
                    .font(.caption)
                    .padding(6)
                BrowserSurface(spec: declaration.spec, cacheKey: declaration.cacheKey, services: services)
            }
            .task { await Self.answerTabBar(services) })
    }

    /// The "+" button asks for a tab and the widget decides what a new tab is; here, an empty one.
    private static func answerTabBar(_ services: SessionServices) async {
        let browser = services.browser
        let latest = LatestTabs()
        Task { for await state in browser.tabs { latest.state = state } }
        for await event in browser.events {
            switch event {
            case .newTabRequested:
                try? await browser.setTabs(latest.state.tabs + [BrowserTab(title: "New Tab")])
            case .tabClosed:
                break  // forget anything you kept for that tab
            @unknown default:
                break  // a later 3.x release may add events; ignore the ones you do not know
            }
        }
    }
}

/// The widget's tabs as the host last reported them.
@MainActor
private final class LatestTabs {
    var state = BrowserTabsState()
}

@_cdecl("work42_widget_sdk_version")
public func work42_widget_sdk_version() -> Int32 { Work42SDKCompatibility.versionProbeValue }

@_cdecl("work42_widget_main")
public func work42_widget_main() -> UnsafeMutableRawPointer {
    nonisolated(unsafe) var result: UnsafeMutableRawPointer!
    MainActor.assumeIsolated { result = WidgetEntryPoint.register(ExampleBrowserWidget()) }
    return result
}
