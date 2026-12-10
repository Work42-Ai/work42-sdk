// OrbBrandPaint.swift - the brand colour on the orb's 42, painted the way `Loader42` paints it (WOR-1079).
//
// A pencil per limb, its stroke growing along its route inside a mask, over the logo's own shapes: the same routes, widths, windows and
// easing as the spinner (design space 256 x 256). One lap paints; a second lap erases along the same route.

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

    /// Draws the colour: `paint` and `erase` are the two laps, 0 to 1.
    static func draw(_ context: inout GraphicsContext, _ canvas: CGSize, paint: Double, erase: Double) {
        guard paint > 0.0001, erase < 0.9999 else { return }
        let transform = OrbGlyph.transform(for: canvas)
        let scale = transform.a
        let lapPaint = paint * 0.5, lapErase = 0.5 + erase * 0.5
        func fill(_ pencils: [Pencil], glyph: Path, colours: [Color]) {
            let box = glyph.boundingRect
            // The colour is light inside the glass, in the waves' own language (a ribbon's glow and its translucent body), not a solid
            // sticker: a wide soft glow under, and the colour itself translucent with blurred edges.
            for (blur, opacity) in [(canvas.width * 0.045, 0.55), (canvas.width * 0.011, 0.42)] {
                context.drawLayer { outer in
                    outer.opacity = opacity
                    outer.addFilter(.blur(radius: blur))
                    outer.drawLayer { layer in
                        layer.clipToLayer { mask in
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
                        layer.fill(glyph, with: .linearGradient(Gradient(colors: colours), startPoint: CGPoint(x: 0, y: box.minY),
                                                               endPoint: CGPoint(x: 0, y: box.maxY)))
                    }
                }
            }
        }
        var four = path(OrbGlyph.four, transform)
        fill(orange, glyph: four, colours: [Color(red: 1.0, green: 0.64, blue: 0.28), Color(red: 0.97, green: 0.52, blue: 0.20)])
        four = path(OrbGlyph.twoTop, transform)
        four.addPath(path(OrbGlyph.twoBottom, transform))
        fill(violet, glyph: four, colours: [Color(red: 0.64, green: 0.46, blue: 1.0), Color(red: 0.52, green: 0.32, blue: 0.96)])
    }
}
