// OrbBrandPaint.swift - the brand colour on the orb's 42, painted the way `Loader42` paints it (WOR-1079).
//
// A pencil per limb, its stroke growing along its route inside a mask, over the logo's own shapes: the same routes, widths, windows and
// easing as the spinner (design space 256 x 256). One lap paints; a second lap erases along the same route. The colour is the ribbons' own surface
// (WOR-1099), a glow, a see-through body and a thin edge line, with a soft shadow so it sits inside the ball. Every other 42 is glass.

import SwiftUI

nonisolated enum OrbBrandPaint {
    struct Pencil: Sendable {
        let path: Path
        let width: Double
        /// The window of the paint lap and of the erase lap, as shares of the spinner's whole cycle.
        let paint: (Double, Double)
        let erase: (Double, Double)
        /// The violet limb's long lap eases with the spinner's curve; the others are linear.
        let violet: Bool
        let clip: CGRect?
    }

    /// How solid the ribbon surface's body is (0 clear, 1 solid). 0.20 from the playground washed out on the iPad's small orb, so 0.6.
    static let ribbonSolidity = 0.6

    /// The brand's orange and violet as the strings carry them (the 4 is orange, the 2 violet).
    static let orangeLight = Color.Resolved(red: 1.0, green: 0.62, blue: 0.26, opacity: 1)
    static let violetLight = Color.Resolved(red: 0.64, green: 0.46, blue: 1.0, opacity: 1)

    private static func line(_ a: (Double, Double), _ b: (Double, Double)) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: a.0, y: a.1))
        p.addLine(to: CGPoint(x: b.0, y: b.1))
        return p
    }

    static let orange: [Pencil] = {
        var top = Path()
        top.move(to: CGPoint(x: 140, y: 77))
        top.addLine(to: CGPoint(x: 104, y: 77))
        top.addQuadCurve(to: CGPoint(x: 80.4, y: 87.1), control: CGPoint(x: 90, y: 77))
        top.addLine(to: CGPoint(x: 16, y: 155))
        return [
            Pencil(path: top, width: 40, paint: (0, 0.0405), erase: (0.5, 0.5405), violet: false, clip: nil),
            Pencil(path: line((7, 153), (126, 153)), width: 26, paint: (0.0405, 0.0874), erase: (0.5405, 0.5874), violet: false, clip: nil),
            Pencil(path: line((111, 153), (111, 188)), width: 30, paint: (0.0874, 0.1049), erase: (0.5874, 0.6049), violet: false, clip: nil),
            Pencil(path: line((100, 142), (122, 96)), width: 52, paint: (0.1246, 0.1589), erase: (0.6246, 0.6589), violet: false,
                   clip: CGRect(x: 0, y: 96, width: 135, height: 46)),
        ]
    }()

    static let violet: [Pencil] = {
        var main = Path()
        main.move(to: CGPoint(x: 133, y: 115))
        main.addLine(to: CGPoint(x: 219, y: 115))
        main.addCurve(to: CGPoint(x: 219, y: 77), control1: CGPoint(x: 236, y: 115), control2: CGPoint(x: 236, y: 77))
        main.addLine(to: CGPoint(x: 128, y: 77))
        return [
            Pencil(path: main, width: 46, paint: (0.1589, 0.5), erase: (0.6589, 1.0), violet: true, clip: nil),
            Pencil(path: line((133, 152), (254, 152)), width: 46, paint: (0.1589, 0.2444), erase: (0.6589, 0.7444), violet: false, clip: nil),
        ]
    }()

    /// The spinner's violet easing, cubic-bezier(0.29, 0.514, 0.645, 0.73).
    static func violetEase(_ x: Double) -> Double {
        let x1 = 0.29, y1 = 0.514, x2 = 0.645, y2 = 0.73
        func bezier(_ t: Double, _ a: Double, _ b: Double) -> Double {
            3 * (1 - t) * (1 - t) * t * a + 3 * (1 - t) * t * t * b + t * t * t
        }
        var low = 0.0, high = 1.0
        for _ in 0..<24 {
            let mid = (low + high) / 2
            if bezier(mid, x1, x2) < x { low = mid } else { high = mid }
        }
        return bezier((low + high) / 2, y1, y2)
    }

    private static func path(_ outline: [CGPoint], _ transform: CGAffineTransform) -> Path {
        var path = Path()
        path.addLines(outline)
        path.closeSubpath()
        return path.applying(transform)
    }

    /// Draws the colour: `paint` and `erase` are the two laps, 0 to 1. The colour is glass (`Glass42Style`, drawn by `Mark42Renderer`, the
    /// same look as the still mark and the spinner), painted into the logo's shapes the way the spinner paints it. `touches` give it
    /// depth inside the ball: a soft contact shadow under it, and the orb's warm bottom light on its lower edges (the bend, the tilt and
    /// the dispersion are applied where the whole 42 is drawn, `VoiceOrbDrawing.morphBand` and `VoiceOrbFrameView`).
    static func draw(_ context: inout GraphicsContext, _ canvas: CGSize, paint: Double, erase: Double,
                     style: Glass42Style = .standard, touches: OrbInsideTouches = .standard) {
        guard paint > 0.0001, erase < 0.9999 else { return }
        let transform = OrbGlyph.transform(for: canvas)
        // Points per design unit (`OrbGlyph.transform` is design space to canvas).
        let scale = transform.a
        let lapPaint = paint * 0.5, lapErase = 0.5 + erase * 0.5
        func fill(_ pencils: [Pencil], glyph: Path, colours: (top: Glass42Style.RGB, bottom: Glass42Style.RGB)) {
            // What the pencils have painted so far: each stroke grown along its route, as a mask.
            func paintMask(_ mask: inout GraphicsContext) {
                for pencil in pencils {
                    func local(_ window: (Double, Double), _ at: Double) -> Double {
                        let t = min(1, max(0, (at - window.0) / (window.1 - window.0)))
                        return pencil.violet ? violetEase(t) : t
                    }
                    let end = local(pencil.paint, lapPaint), start = local(pencil.erase, lapErase)
                    guard end > start else { continue }
                    let stroke = pencil.path.applying(transform).trimmedPath(from: start, to: end)
                    mask.drawLayer { piece in
                        if let clip = pencil.clip { piece.clip(to: Path(clip.applying(transform))) }
                        piece.stroke(stroke, with: .color(.white),
                                     style: StrokeStyle(lineWidth: pencil.width * scale, lineCap: .butt, lineJoin: .round))
                    }
                }
            }
            // A soft contact shadow under the painted part, so the 42 floats above the ink.
            if touches.shadow > 0.001 {
                context.drawLayer { shade in
                    shade.translateBy(x: scale * 3 * touches.shadow, y: scale * 7 * touches.shadow)
                    shade.addFilter(.blur(radius: scale * 4.5 * touches.shadow))
                    shade.clipToLayer { paintMask(&$0) }
                    shade.fill(glyph, with: .color(Color.black.opacity(0.45 * touches.shadow)))
                }
            }
            // The ribbons' own surface, not glass (WOR-1099): a soft glow, a see-through body and a thin bright edge line, in the limb's
            // colour, the way `VoiceOrbDrawing.band` draws a ribbon.
            let tint = colours.top.color()
            context.drawLayer { layer in
                layer.clipToLayer { paintMask(&$0) }
                layer.drawLayer { glow in
                    glow.addFilter(.blur(radius: scale * 9))
                    glow.fill(glyph, with: .color(tint.opacity(0.45)))
                    glow.stroke(glyph, with: .color(tint.opacity(0.55)), lineWidth: scale * 5)
                }
                layer.fill(glyph, with: .color(tint.opacity(ribbonSolidity)))
                layer.drawLayer { line in
                    line.addFilter(.blur(radius: scale * 0.6))
                    line.stroke(glyph, with: .color(tint.opacity(0.95)), lineWidth: scale * 2.2)
                    line.stroke(glyph, with: .color(Color.white.opacity(0.35)), lineWidth: scale * 0.8)
                }
            }
        }
        var four = path(OrbGlyph.four, transform)
        fill(orange, glyph: four, colours: Glass42Style.orange)
        four = path(OrbGlyph.twoTop, transform)
        four.addPath(path(OrbGlyph.twoBottom, transform))
        fill(violet, glyph: four, colours: Glass42Style.violet)
    }
}
