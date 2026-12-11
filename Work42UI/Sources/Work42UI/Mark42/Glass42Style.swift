// Glass42Style.swift - how the glass 42 looks: the values every surface shares (WOR-1089).
//
// The look the app icon has (a tinted glass body, gloss, a specular rim), drawn by the component itself with gradients instead of
// `.glassEffect`: it renders the same on macOS, iOS and the web, and keeps the spinner pure Core Animation. Approved as a live
// mockup and tuned by Yan in the orb playground: `standard` is the tuned look.

import SwiftUI
import CoreGraphics

public nonisolated struct Glass42Style: Sendable, Equatable {
    /// How much of the tint the body shows, 0 (clear) to 1 (solid; today's flat fill).
    public var solidity: Double
    /// How strong the gloss, the specular rim and the cool edge are, 0 (flat) to 1.
    public var shine: Double
    /// How much clearer the body is through the middle, 0 (even) to 1.
    public var depth: Double

    public init(solidity: Double, shine: Double, depth: Double) {
        self.solidity = solidity
        self.shine = shine
        self.depth = depth
    }

    /// The tuned look: every surface uses it. Solidity 0.95 after Yan saw 0.78 wash out on the iPad (WOR-1098).
    public static let standard = Glass42Style(solidity: 0.95, shine: 0.90, depth: 0.50)

    // MARK: Colours

    /// A colour as plain components, usable from SwiftUI, Core Graphics and Core Animation alike.
    public struct RGB: Sendable, Equatable {
        public var red: Double
        public var green: Double
        public var blue: Double

        public init(_ red: Double, _ green: Double, _ blue: Double) {
            self.red = red
            self.green = green
            self.blue = blue
        }

        public func color(opacity: Double = 1) -> Color { Color(.sRGB, red: red, green: green, blue: blue, opacity: opacity) }

        public func cgColor(opacity: Double = 1) -> CGColor {
            CGColor(srgbRed: red, green: green, blue: blue, alpha: opacity)
        }
    }

    /// The 4's tint, top to bottom (orange).
    public static let orange = (top: RGB(1.0, 0.64, 0.28), bottom: RGB(0.97, 0.52, 0.20))
    /// The 2's tint, top to bottom (violet).
    public static let violet = (top: RGB(0.64, 0.46, 1.0), bottom: RGB(0.52, 0.32, 0.96))
    /// The gloss and the rim's light.
    public static let light = RGB(1, 1, 1)
    /// The faint cool edge.
    public static let edge = RGB(0.16, 0.42, 0.57)
    /// The warm light that comes up from the bottom of the voice orb and catches the 42's lower edges.
    public static let warmLight = RGB(1.0, 0.84, 0.58)

    // MARK: Derived opacities and widths (design units are the 256-unit box of `Mark42Geometry`)

    /// The body's opacity at the top and the bottom of the glyph.
    public var bodyEdgeOpacity: Double { solidity }
    /// The body's opacity at 45% of the glyph's height: clearer through the middle.
    public var bodyMiddleOpacity: Double { solidity * (1 - 0.45 * depth) }
    /// Where the body's middle stop sits, as a share of the glyph's height.
    public static let bodyMiddleStop = 0.45

    /// The gloss's opacity at the top of the glyph (it fades to clear at the glyph's mid-height).
    public var glossOpacity: Double { 0.55 * shine }

    /// The rim's opacity at its top-left, middle and bottom-right.
    public var rimOpacities: (start: Double, middle: Double, end: Double) { (0.95 * shine, 0.08 * shine, 0.6 * shine) }
    /// The rim's stroke width and blur, in design units.
    public static let rimWidth = 4.5
    public static let rimBlur = 0.6

    /// The cool edge's opacity and stroke width (design units).
    public var edgeOpacity: Double { 0.3 * shine }
    public static let edgeWidth = 2.0

    /// A line never draws thinner than one pixel, so the rim and the edge hold at the 26pt minimum.
    public static let minimumLineWidth = 1.0
}
