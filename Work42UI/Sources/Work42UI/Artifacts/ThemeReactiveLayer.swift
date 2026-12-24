// ThemeReactiveLayer.swift — live theme reactivity for a full-surface artifact
// webview (the `.artifacts` gallery detail view and an artifact's own tile).
//
// The artifact server bakes the ACTIVE theme's resolved `--w42-*` tokens into the
// shell CSS it serves, so an already-rendered artifact does not re-resolve on its
// own when the app theme changes. This modifier closes that gap by pushing the
// freshly-resolved color tokens into the LIVE page, so the open artifact reskins
// with NO reload (AC-C5): highlighting, callouts, tables, cards all re-resolve live.
//
// A kit page takes BOTH palettes (`window.__w42.theme.applyModes(light, dark)`) and
// writes them as stylesheet rules, so the page's own `.dark` class picks the right
// one. That matters because `.work42ThemeDidChange` is posted BEFORE the app's
// appearance settles: a push resolved for "the current appearance" can be the OLD
// mode's colours, and written as inline styles on `<html>` it would pin the page to
// them (a light/dark switch left the open artifact in the wrong mode, until the
// widget was reopened). A pre-kit page has only the flat `apply(tokens)`, which still
// gets the current mode's tokens. If neither exists, or the push fails, it falls back
// to a reload so the artifact still re-themes. Applied only at artifact call sites, so
// shared `WebSectionView` hosts (jira/github/browser) are unaffected.

import SwiftUI
import WebKit

public extension View {
    /// Re-theme a cached `WebSectionLiveView` in place when the app theme
    /// changes — pushes the current `--w42-*` color tokens to the live page
    /// (no reload), falling back to a reload only if the push can't apply.
    func themeReactive(live: WebSectionLiveView) -> some View {
        modifier(LiveThemeReactive(live: live))
    }
}

@MainActor
struct LiveThemeReactive: ViewModifier {
    let live: WebSectionLiveView

    /// This window's theme (the iPad shows one per window): only its own changes re-theme the page, with its own tokens.
    @Environment(\.themeScope) private var themeScope

    func body(content: Content) -> some View {
        content.onReceive(
            NotificationCenter.default.publisher(for: .work42ThemeDidChange)
        ) { note in
            guard note.isThemeChange(for: themeScope) else { return }
            applyLiveTheme()
        }
    }

    /// The script that applies one push. `light`, `dark` and `flat` are JSON objects.
    nonisolated static func script(light: String, dark: String, flat: String) -> String {
        """
        (function(){
          var t = window.__w42 && window.__w42.theme;
          if (!t) { return false; }
          if (typeof t.applyModes === "function") { t.applyModes(\(light), \(dark)); return true; }
          if (typeof t.apply === "function") { t.apply(\(flat)); return true; }
          return false;
        })()
        """
    }

    private func applyLiveTheme() {
        let (light, dark) = ThemeRuntime.withScope(themeScope) { CanvasTheme.colorTokensByAppearance() }
        let isDark = ThemeRuntime.withScope(themeScope) { PlatformAppearance.current.isDarkAppearance }
        guard
            let lightJSON = Self.json(light), let darkJSON = Self.json(dark)
        else {
            live.webView.reload()
            return
        }
        // Idempotent in the page (the same palettes change nothing), so there is no host-side dedupe to go
        // stale: a page that was reloaded in the meantime still gets its push.
        let js = Self.script(light: lightJSON, dark: darkJSON, flat: isDark ? darkJSON : lightJSON)
        live.webView.evaluateJavaScript(js) { result, error in
            let applied = (result as? Bool) ?? false
            if error != nil || !applied {
                MainActor.assumeIsolated { _ = live.webView.reload() }
            }
        }
    }

    private static func json(_ tokens: [String: String]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: tokens, options: [.sortedKeys]) else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
