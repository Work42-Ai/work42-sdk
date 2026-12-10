// OrbGlyph.swift - the brand mark's outline as the strings the orb's ribbons become while the agent thinks (WOR-1079).
//
// The contours are `Loader42`'s (design space 256 x 256, y down): the 4, the 2's top piece (bar, curl, middle bar) and the 2's bottom
// bar. Joined they have three loops: the outline, the hole (the counter of the 4 and the slot of the 2 run into one another) and the bar
// under the 2. Each loop is a rope, cut where `cuts` says and run round the same way (down first from the cut): `ropes` has each one
// twice, exact and with its corners rounded, point for point, so the rounding can be animated by blending the two.

import SwiftUI

nonisolated enum OrbGlyph {
    /// The mark's box in design space.
    static let bounds = CGRect(x: 7, y: 64, width: 242, height: 124)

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

    /// The 4 (`Loader42.orangeGlyphPath`).
    static let four: [CGPoint] = [
        p(50, 140), p(96, 140), p(96, 128), p(80, 128), p(103, 103), p(135, 103), p(135, 128), p(126, 128), p(126, 188), p(96, 188),
        p(96, 166), p(8, 166), p(7, 141), p(16, 134), p(80, 64), p(135, 64), p(135, 90), p(100, 90),
    ]

    /// The 2's top piece (`Loader42.violetTopPath`).
    static let twoTop: [CGPoint] = {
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

    /// The 2's bottom bar (`Loader42.violetBottomPath`).
    static let twoBottom: [CGPoint] = [p(135, 139), p(249, 139), p(249, 166), p(135, 166)]

    /// Where each of the three loops (the outline, the hole, the bar) is cut: the share of the way round it from its left tip, going
    /// down first. Preset C of the lab.
    static let cuts = [0.88, 0.25, 0.7]

    /// One loop as a rope: the same points twice, exact and rounded. The last point is the first.
    struct Rope: Sendable {
        var plain: [CGPoint]
        var soft: [CGPoint]
    }

    /// The three loops, largest first, cut and rotated.
    static let ropes: [Rope] = makeRopes()

    /// Points on each rope: 600 segments.
    private static let density = 600

    // MARK: Geometry

    static func length(_ points: [CGPoint]) -> Double {
        zip(points, points.dropFirst()).reduce(0) { $0 + Double(hypot($1.1.x - $1.0.x, $1.1.y - $1.0.y)) }
    }

    /// `count + 1` points spaced evenly along `points`.
    static func resample(_ points: [CGPoint], count: Int) -> [CGPoint] {
        let total = length(points)
        guard total > 0, points.count > 1 else { return Array(repeating: points.first ?? .zero, count: count + 1) }
        var cumulative = [0.0]
        for (a, b) in zip(points, points.dropFirst()) { cumulative.append(cumulative.last! + Double(hypot(b.x - a.x, b.y - a.y))) }
        var out: [CGPoint] = []
        var segment = 0
        for step in 0...count {
            let target = total * Double(step) / Double(count)
            while segment < points.count - 2, cumulative[segment + 1] < target { segment += 1 }
            let span = cumulative[segment + 1] - cumulative[segment]
            let t = span > 0 ? min(1, max(0, (target - cumulative[segment]) / span)) : 0
            out.append(CGPoint(x: points[segment].x + (points[segment + 1].x - points[segment].x) * t,
                               y: points[segment].y + (points[segment + 1].y - points[segment].y) * t))
        }
        return out
    }

    /// The closed loops of a path (each subpath as points, the last equal to the first).
    static func loops(of path: Path) -> [[CGPoint]] {
        var out: [[CGPoint]] = []
        var current: [CGPoint] = []
        func finish() {
            if current.count > 2 {
                if current.first != current.last { current.append(current[0]) }
                out.append(current)
            }
            current = []
        }
        path.forEach { element in
            switch element {
            case .move(let point): finish(); current = [point]
            case .line(let point): current.append(point)
            case .quadCurve(let point, _): current.append(point)
            case .curve(let point, _, _): current.append(point)
            case .closeSubpath: finish()
            }
        }
        finish()
        return out
    }

    private static func box(_ points: [CGPoint]) -> Double {
        guard let minX = points.map(\.x).min(), let maxX = points.map(\.x).max(),
              let minY = points.map(\.y).min(), let maxY = points.map(\.y).max() else { return 0 }
        return Double((maxX - minX) * (maxY - minY))
    }

    private static func makeRopes() -> [Rope] {
        // The 4 and the 2 are one outline: the three contours joined, so there is no seam where they meet.
        var union = Path()
        for (index, outline) in [four, twoTop, twoBottom].enumerated() {
            var part = Path()
            part.addLines(outline)
            part.closeSubpath()
            union = index == 0 ? part : union.union(part)
        }
        let ordered = loops(of: union).sorted { box($0) > box($1) }
        return ordered.enumerated().map { slot, loop in
            let dense = resample(loop, count: density)
            let body = Array(dense.dropLast())
            let n = body.count
            // Rounded: each point averaged with its neighbours round the loop.
            let window = 7
            let span = Double(2 * window + 1)
            let soft: [CGPoint] = (0..<n).map { i in
                var x = 0.0, y = 0.0
                for j in -window...window {
                    let q = body[((i + j) % n + n) % n]
                    x += Double(q.x)
                    y += Double(q.y)
                }
                return CGPoint(x: x / span, y: y / span)
            }
            // From the middle of the left edge, down first, then shifted to the cut.
            let minX = body.map(\.x).min() ?? 0
            let tip = body.indices.filter { body[$0].x < minX + 1 }.sorted { body[$0].y < body[$1].y }
            let start = tip.isEmpty ? 0 : tip[tip.count / 2]
            var order = Array(start..<n) + Array(0..<start)
            if n > 8, body[order[8]].y < body[order[0]].y { order = [order[0]] + order.dropFirst().reversed() }
            let cut = cuts[min(slot, cuts.count - 1)]
            let shift = Int((cut - cut.rounded(.down)) * Double(n)) % n
            if shift > 0 { order = Array(order[shift...] + order[..<shift]) }
            order.append(order[0])
            return Rope(plain: order.map { body[$0] }, soft: order.map { soft[$0] })
        }
    }

    /// Design space to canvas: the mark is 54% of the canvas width, centred (it sits inside the ball, not out to its edge).
    static func transform(for canvas: CGSize) -> CGAffineTransform {
        let scale = canvas.width * 0.54 / bounds.width
        return CGAffineTransform(a: scale, b: 0, c: 0, d: scale, tx: canvas.width / 2 - bounds.midX * scale,
                                 ty: canvas.height / 2 - bounds.midY * scale)
    }
}
