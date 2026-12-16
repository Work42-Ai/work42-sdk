// Work42Icon.swift — the icon a plugin declares, wherever the app shows it.
//
// A plugin names its icons (widgets, session types, workflow stages, intents) with Lucide names, the one vocabulary the
// marketplace draws too (`LucideIcon`). The app's own controls are not plugin-declared and keep using SF Symbols; this view
// lets the shared places (tab strip, session menus, workflow canvas, palette) take either: a Lucide name draws the Lucide
// icon, anything else is the app's own SF Symbol.

import SwiftUI

public struct Work42Icon: View {
    private let name: String
    private let size: CGFloat
    private let weight: Font.Weight

    /// `size` is the icon's side in points, the same number the surrounding `.font(.system(size:))` used.
    public init(_ name: String, size: CGFloat = 14, weight: Font.Weight = .regular) {
        self.name = name
        self.size = size
        self.weight = weight
    }

    public var body: some View {
        if LucideCatalog.contains(name) {
            LucideIcon(name).frame(width: size, height: size)
        } else {
            Image(systemName: name).font(.system(size: size, weight: weight))
        }
    }
}
