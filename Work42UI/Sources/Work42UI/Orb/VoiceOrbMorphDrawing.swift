// VoiceOrbMorphDrawing.swift - the orb's band while it is the thinking 42, or becoming it or the waves (WOR-1079).
//
// The 42's three loops are cut into twelve strings, one for each of the orb's ribbons: the outline into six, the hole (the 4's counter
// and the 2's slot, which run into one another) into three, the bar under the 2 into three. Out (the strings let go) every point goes from its place on the loop to its place on
// its ribbon; in (the strings gather) the other way, and both run round the loop the same way (down first from the cut): the in is not
// the out played backwards. A damped overshoot at the end of each point's move, so the lines oscillate into place. Nothing cross-fades:
// each string changes shape, colour and weight continuously, from the logo's thin white border to the orb's own ribbon, drawn by the
// same code, in the same layering, as the orb's ribbons.

import SwiftUI

extension VoiceOrbDrawing {
    /// Which of the twelve ribbons each string of each loop (the outline, the hole, the bar) is: all twelve, so no ribbon is missing
    /// while the others move and none appears when the move ends. Blue and orange are spread over the loops.
    nonisolated private static let loopRibbons: [[Int]] = [[0, 4, 7, 9, 2, 11], [1, 5, 8], [3, 6, 10]]
    nonisolated private static let loopDelays = [0.0, 0.20, 0.40]

    nonisolated static func morphBand(_ context: inout GraphicsContext, _ canvasSize: CGSize, _ frame: VoiceOrbFrame, _ morph: VoiceOrbMorph) {
        let size = frame.size
        let u = morph.unspool
        let transform = OrbGlyph.transform(for: canvasSize)
        let lead = 0.55

        // The brand colour, painted the way the spinner paints it, under the strings.
        OrbBrandPaint.draw(&context, canvasSize, paint: morph.paintLap, erase: morph.eraseLap)

        func along(_ line: [CGPoint], _ p: Double) -> CGPoint {
            let at = p * Double(line.count - 1)
            let lower = min(line.count - 1, Int(at)), upper = min(line.count - 1, lower + 1)
            let t = at - Double(lower)
            return CGPoint(x: line[lower].x + (line[upper].x - line[lower].x) * t, y: line[lower].y + (line[upper].y - line[lower].y) * t)
        }
        func mixed(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }

        var strings: [(key: Int, front: [CGPoint], back: [CGPoint], color: Color, weight: Double, level: Double)] = []
        for (slot, rope) in OrbGlyph.ropes.enumerated() {
            let ribbons = loopRibbons[min(slot, loopRibbons.count - 1)]
            // The loop with its corners as round as they are now, in canvas points.
            let loop: [CGPoint] = zip(rope.plain, rope.soft).map { plain, soft in
                CGPoint(x: plain.x + (soft.x - plain.x) * morph.soften, y: plain.y + (soft.y - plain.y) * morph.soften)
                    .applying(transform)
            }
            let total = loop.count - 1
            for (a, wave) in ribbons.enumerated() {
                let weight = frame.weights[wave]
                guard weight > 0.01 else { continue }
                let first = Double(total * a / ribbons.count), last = Double(total * (a + 1) / ribbons.count)
                let delay = loopDelays[min(slot, loopDelays.count - 1)] + 0.05 * Double(a)
                let local = min(1, max(0, (u - delay) / 0.45))
                let edges = ribbonPoints(frame.waves[wave], in: canvasSize, frame: frame, weight: weight, level: frame.bands[wave])
                var front: [CGPoint] = [], back: [CGPoint] = []
                for k in 0...steps {
                    let p = Double(k) / Double(steps)
                    let moved = min(1, max(0, local * (1 + lead) - lead * p))
                    let eased = moved >= 1 ? 1 : 1 - pow(1 - moved, 3) * cos(moved * .pi * 2.2)
                    // The same points as the ribbon's own (steps + 1 of them), so the finished orb is exactly the orb's ribbon.
                    let onLoop = along(loop, (first + (last - first) * p) / Double(total))
                    if morph.gathering {
                        front.append(mixed(edges.front[k], onLoop, eased))
                        back.append(mixed(edges.back[k], onLoop, eased))
                    } else {
                        front.append(mixed(onLoop, edges.front[k], eased))
                        back.append(mixed(onLoop, edges.back[k], eased))
                    }
                }
                // How much of a wave this string is: it starts as the logo's thin white border and ends as the orb's own ribbon.
                let waviness = morph.gathering ? 1 - local : local
                let to = frame.colors[wave]
                let w = Float(waviness)
                let color = Color(.sRGB, red: Double(1 + (to.red - 1) * w), green: Double(1 + (to.green - 1) * w),
                                  blue: Double(1 + (to.blue - 1) * w), opacity: 1)
                strings.append((wave, front, back, color, 0.35 + (weight - 0.35) * waviness, frame.bands[wave] * waviness))
            }
        }

        // The orb's own layering (faintest underneath), so nothing re-orders between the transition and the finished orb.
        let layered = strings.sorted { frame.weights[$0.key] < frame.weights[$1.key] }
        func body(_ string: (key: Int, front: [CGPoint], back: [CGPoint], color: Color, weight: Double, level: Double)) -> Path {
            var path = Path()
            path.addLines(string.front)
            path.addLines(string.back.reversed())
            path.closeSubpath()
            return path
        }
        context.drawLayer { glow in
            glow.addFilter(.blur(radius: size * 0.035))
            for s in layered { glow.fill(body(s), with: .color(s.color.opacity(0.45 * s.weight * (0.7 + 0.3 * s.level)))) }
        }
        for s in layered { context.fill(body(s), with: .color(s.color.opacity(0.28 * s.weight))) }
        context.drawLayer { lines in
            lines.addFilter(.blur(radius: size * 0.0025))
            for s in layered {
                var front = Path(), back = Path()
                front.addLines(s.front)
                back.addLines(s.back)
                lines.stroke(front, with: .color(s.color.opacity(min(1, 0.4 + 0.6 * s.weight))), lineWidth: size * (0.003 + 0.006 * s.weight))
                lines.stroke(back, with: .color(s.color.opacity(0.5 * s.weight)), lineWidth: size * 0.003)
            }
        }

        // The core line comes back with the strings.
        let amount = morph.inkAmount
        guard amount > 0.001 else { return }
        let core = curve(in: canvasSize, frame: frame, energy: 0)
        context.drawLayer { glow in
            glow.opacity = amount
            glow.addFilter(.blur(radius: size * 0.030))
            glow.stroke(core, with: .color(Color(red: 1, green: 0.95, blue: 0.82).opacity(0.55)), lineWidth: size * 0.034)
        }
        context.drawLayer { line in
            line.opacity = amount
            line.addFilter(.blur(radius: size * 0.005))
            line.stroke(core, with: .color(.white.opacity(0.9 - 0.4 * frame.level)), lineWidth: size * 0.010)
        }
    }
}
