// ReleasedPagePlaceholder.swift — what a tile shows while its page is gone (0.0.50 follow-up).
//
// A page `WebViewIdleReaper` gave up has no web view: its tab, address and title are all that is left, and they are enough to bring
// it back. The tile shows them (never a blank or "New Tab" state), keeps Reload working, and tells its host when it is on screen
// again so the host rebuilds the page by itself (`BrowserWorkspace.pageShownAgain`).

import SwiftUI

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// The tile of a tab whose page was released. `onShown` fires when the tile is on screen (its window shows, the app is in front, the
/// tile mounted): the host rebuilds the page. `onReload` is the button.
public struct ReleasedPagePlaceholder: View {
    public let title: String
    public let url: URL?
    public let onShown: @MainActor () -> Void
    public let onReload: @MainActor () -> Void

    public init(title: String, url: URL?, onShown: @escaping @MainActor () -> Void, onReload: @escaping @MainActor () -> Void) {
        self.title = title
        self.url = url
        self.onShown = onShown
        self.onReload = onReload
    }

    public var body: some View {
        VStack(spacing: DT.s12) {
            Image(systemName: "globe")
                .font(.system(size: 28, weight: .light))
                .foregroundStyle(.tertiary)
            Text(title.isEmpty ? (url?.host ?? "Page") : title)
                .font(.system(size: DT.f13, weight: .medium))
                .lineLimit(1)
            if let url {
                Text(url.absoluteString)
                    .font(.system(size: DT.f11))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .multilineTextAlignment(.center)
            }
            Button("Reload", action: { onReload() })
        }
        .padding(DT.s24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(OnScreenProbe(onShown: onShown))
    }
}

#if canImport(AppKit)

/// Calls `onShown` each time its window shows (not covered, not minimised) or the app comes to the front, and once when it is first
/// put in a window that shows.
private struct OnScreenProbe: NSViewRepresentable {
    let onShown: @MainActor () -> Void

    func makeNSView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onShown = onShown
        return view
    }

    func updateNSView(_ view: ProbeView, context: Context) { view.onShown = onShown }

    @MainActor
    final class ProbeView: NSView {
        var onShown: (@MainActor () -> Void)?
        private var observers: [NSObjectProtocol] = []

        isolated deinit { observers.forEach { NotificationCenter.default.removeObserver($0) } }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach { NotificationCenter.default.removeObserver($0) }
            observers = []
            guard let window else { return }
            let center = NotificationCenter.default
            observers.append(center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            })
            observers.append(center.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            })
            report()
        }

        override func viewDidUnhide() {
            super.viewDidUnhide()
            report()
        }

        /// A turn later: the signal arrives in a layout or a view update, and the host changes observable state.
        private func report() {
            guard let window, CachedWebViewContainer.isShown(window), !isHiddenOrHasHiddenAncestor else { return }
            DispatchQueue.main.async { [weak self] in self?.onShown?() }
        }
    }
}

#else

private struct OnScreenProbe: UIViewRepresentable {
    let onShown: @MainActor () -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.onShown = onShown
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) { view.onShown = onShown }

    @MainActor
    final class ProbeView: UIView {
        var onShown: (@MainActor () -> Void)?
        private var observer: NSObjectProtocol?

        isolated deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            guard window != nil else { return }
            observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.report() }
            }
            report()
        }

        private func report() {
            DispatchQueue.main.async { [weak self] in self?.onShown?() }
        }
    }
}

#endif
