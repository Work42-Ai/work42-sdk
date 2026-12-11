// Mark42Geometry.swift - the Work42 "42" mark's outlines: the one source every surface draws from (WOR-1089).
//
// Design space is 256 x 256, y down, contour-traced from docs/brand/work42-mark.png. The mark is the 4, the 2's top piece (bar, curl,
// middle bar) and the 2's bottom bar. The 4 extends 1pt past the seam (x 135) so the abutting fills never show an anti-aliased
// hairline; the 2 renders on top of it. `Loader42`, `OrbGlyph`, `Mark42`, the Mac launch and the iPad sign-in all take their shapes
// from here.

import SwiftUI
import CoreGraphics

public nonisolated enum Mark42Geometry {
    /// The mark's box in design space.
    public static let bounds = CGRect(x: 7, y: 64, width: 242, height: 124)

    /// Where the 4 meets the 2.
    public static let seamX: CGFloat = 135

    // MARK: Exact outlines (with the curves)

    /// The 4.
    public static var four: CGPath {
        let p = CGMutablePath()
        p.move(to: .init(x: 50, y: 140))
        p.addLine(to: .init(x: 96, y: 140))
        p.addLine(to: .init(x: 96, y: 128))
        p.addLine(to: .init(x: 80, y: 128))
        p.addLine(to: .init(x: 103, y: 103))
        p.addLine(to: .init(x: 135, y: 103))
        p.addLine(to: .init(x: 135, y: 128))
        p.addLine(to: .init(x: 126, y: 128))
        p.addLine(to: .init(x: 126, y: 188))
        p.addLine(to: .init(x: 96, y: 188))
        p.addLine(to: .init(x: 96, y: 166))
        p.addLine(to: .init(x: 8, y: 166))
        p.addLine(to: .init(x: 7, y: 141))
        p.addLine(to: .init(x: 16, y: 134))
        p.addLine(to: .init(x: 80, y: 64))
        p.addLine(to: .init(x: 135, y: 64))
        p.addLine(to: .init(x: 135, y: 90))
        p.addLine(to: .init(x: 100, y: 90))
        p.closeSubpath()
        return p
    }

    /// The 2's top piece (bar + curl + middle bar).
    public static var twoTop: CGPath {
        let p = CGMutablePath()
        p.move(to: .init(x: 134, y: 64))
        p.addLine(to: .init(x: 222, y: 64))
        p.addCurve(to: .init(x: 249, y: 87),
                   control1: .init(x: 238, y: 64), control2: .init(x: 249, y: 71))
        p.addLine(to: .init(x: 249, y: 107))
        p.addCurve(to: .init(x: 228, y: 128),
                   control1: .init(x: 249, y: 121), control2: .init(x: 240, y: 128))
        p.addLine(to: .init(x: 134, y: 128))
        p.addLine(to: .init(x: 134, y: 103))
        p.addLine(to: .init(x: 213, y: 103))
        p.addQuadCurve(to: .init(x: 218, y: 98.5), control: .init(x: 218, y: 103))
        p.addLine(to: .init(x: 218, y: 94.5))
        p.addQuadCurve(to: .init(x: 213, y: 90), control: .init(x: 218, y: 90))
        p.addLine(to: .init(x: 134, y: 90))
        p.closeSubpath()
        return p
    }

    /// The 2's bottom bar.
    public static var twoBottom: CGPath {
        CGPath(rect: CGRect(x: 135, y: 139, width: 114, height: 27), transform: nil)
    }

    /// The whole 2 (top piece and bottom bar) as one path.
    public static var two: CGPath {
        let p = CGMutablePath()
        p.addPath(twoTop)
        p.addPath(twoBottom)
        return p
    }

    // MARK: SwiftUI

    public static var fourShape: Path { Path(four) }
    public static var twoShape: Path { Path(two) }

    // MARK: Outlines as points (the curves sampled), for code that morphs or resamples the outline

    private static func p(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }

    private static func cubic(_ a: CGPoint, _ c1: CGPoint, _ c2: CGPoint, _ b: CGPoint) -> [CGPoint] {
        (1...24).map { step in
            let t = Double(step) / 24, u = 1 - t
            return CGPoint(x: u * u * u * a.x + 3 * u * u * t * c1.x + 3 * u * t * t * c2.x + t * t * t * b.x,
                           y: u * u * u * a.y + 3 * u * u * t * c1.y + 3 * u * t * t * c2.y + t * t * t * b.y)
        }
    }

    private static func quad(_ a: CGPoint, _ c: CGPoint, _ b: CGPoint) -> [CGPoint] {
        (1...12).map { step in
            let t = Double(step) / 12, u = 1 - t
            return CGPoint(x: u * u * a.x + 2 * u * t * c.x + t * t * b.x, y: u * u * a.y + 2 * u * t * c.y + t * t * b.y)
        }
    }

    /// The 4's corners.
    public static let fourPoints: [CGPoint] = [
        p(50, 140), p(96, 140), p(96, 128), p(80, 128), p(103, 103), p(135, 103), p(135, 128), p(126, 128), p(126, 188), p(96, 188),
        p(96, 166), p(8, 166), p(7, 141), p(16, 134), p(80, 64), p(135, 64), p(135, 90), p(100, 90),
    ]

    /// The 2's top piece, its curves sampled.
    public static let twoTopPoints: [CGPoint] = {
        var points = [p(134, 64), p(222, 64)]
        points += cubic(p(222, 64), p(238, 64), p(249, 71), p(249, 87))
        points.append(p(249, 107))
        points += cubic(p(249, 107), p(249, 121), p(240, 128), p(228, 128))
        points += [p(134, 128), p(134, 103), p(213, 103)]
        points += quad(p(213, 103), p(218, 103), p(218, 98.5))
        points.append(p(218, 94.5))
        points += quad(p(218, 94.5), p(218, 90), p(213, 90))
        points.append(p(134, 90))
        return points
    }()

    /// The 2's bottom bar's corners.
    public static let twoBottomPoints: [CGPoint] = [p(135, 139), p(249, 139), p(249, 166), p(135, 166)]
}
