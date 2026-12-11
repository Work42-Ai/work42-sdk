// VoiceOrbMorphDrawing.swift - the orb's band while it is the thinking 42, or becoming it or the waves (WOR-1079).
//
// The 42's three loops are cut into twelve strings, one for each of the orb's ribbons: the outline into six, the hole (the 4's counter
// and the 2's slot, which run into one another) into three, the bar under the 2 into three. Out (the strings let go) every point goes
// from its place on the loop to its place on its ribbon; in (the strings gather) the other way, and both run round the loop the same
// way (down first from the cut): the in is not the out played backwards. A damped overshoot at the end of each point's move, so the
// lines oscillate into place. Nothing cross-fades: each string changes shape, colour and weight continuously, from the brand's own
// light (orange along the 4, violet along the 2) to the orb's ribbon colour, drawn by the same code, in the same layering, as the
// orb's ribbons.

import SwiftUI

extension VoiceOrbDrawing {
    /// Which of the twelve ribbons each string of each loop (the outline, the hole, the bar) is: all twelve, so no ribbon is missing
    /// while the others move and none appears when the move ends. Blue and orange are spread over the loops.
    nonisolated private static let loopRibbons: [[Int]] = [[0, 4, 7, 9, 2, 11], [1, 5, 8], [3, 6, 10]]
    nonisolated private static let loopDelays = [0.0, 0.20, 0.40]

    /// One string of the 42: which ribbon it is, its two edges, how much of a wave it is (0 the logo's light, 1 the ribbon), the
    /// ribbon's colour, and its weight and level.
    nonisolated private struct MorphString {
        var key: Int
        var front: [CGPoint]
        var back: [CGPoint]
        var waviness: Double
        var wave: Color.Resolved
        var weight: Double
        var level: Double
    }

    nonisolated static func morphBand(_ context: inout GraphicsContext, _ canvasSize: CGSize, _ frame: VoiceOrbFrame, _ morph: VoiceOrbMorph) {
        let size = frame.size
        let u = morph.unspool
        let transform = OrbGlyph.transform(for: canvasSize)
        let lead = 0.55

        // The 42 floats like the idle waves while the agent thinks: the colour and the strings drift together, and (WOR-1089) turn
        // slowly about the middle of the ball, so the 42 looks like it hangs in it. The turn fades in as the 42 forms.
        let touches = OrbInsideTouches.standard
        var floatAndTilt = morph.floatTransform(in: canvasSize)
        let tiltAmount = touches.tilt * (1 - morph.waveAmount)
        if tiltAmount > 0.001 {
            let t = frame.time, mid = CGPoint(x: canvasSize.width / 2, y: canvasSize.height / 2)
            let squash = 1 - 0.09 * tiltAmount * (0.5 + 0.5 * sin(t * 0.5))
            let tilt = CGAffineTransform(a: squash, b: 0.05 * tiltAmount * sin(t * 0.43), c: 0.06 * tiltAmount * sin(t * 0.37 + 1), d: 1,
                                         tx: 0, ty: 0)
            floatAndTilt = floatAndTilt
                .concatenating(CGAffineTransform(translationX: -mid.x, y: -mid.y))
                .concatenating(tilt)
                .concatenating(CGAffineTransform(translationX: mid.x, y: mid.y))
        }
        let drift = floatAndTilt

        // The brand colour, glass painted as the spinner paints it, inside the ball and under the strings.
        var painter = context
        painter.concatenate(drift)
        OrbBrandPaint.draw(&painter, canvasSize, paint: morph.paintLap, erase: morph.eraseLap, touches: touches)

        func along(_ line: [CGPoint], _ p: Double) -> CGPoint {
            let at = p * Double(line.count - 1)
            let lower = min(line.count - 1, Int(at)), upper = min(line.count - 1, lower + 1)
            let t = at - Double(lower)
            return CGPoint(x: line[lower].x + (line[upper].x - line[lower].x) * t, y: line[lower].y + (line[upper].y - line[lower].y) * t)
        }
        func mixed(_ a: CGPoint, _ b: CGPoint, _ t: Double) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }

        var strings: [MorphString] = []
        for (slot, rope) in OrbGlyph.ropes.enumerated() {
            let ribbons = loopRibbons[min(slot, loopRibbons.count - 1)]
            // The loop with its corners as round as they are now, in canvas points.
            let loop: [CGPoint] = zip(rope.plain, rope.soft).map { plain, soft in
                CGPoint(x: plain.x + (soft.x - plain.x) * morph.soften, y: plain.y + (soft.y - plain.y) * morph.soften)
                    .applying(transform).applying(drift)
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
                let waviness = morph.gathering ? 1 - local : local
                strings.append(MorphString(key: wave, front: front, back: back, waviness: waviness, wave: frame.colors[wave],
                                           weight: 0.35 + (weight - 0.35) * waviness, level: frame.bands[wave] * waviness))
            }
        }

        // A string's colour: the brand's light while it is the logo (orange along the 4, violet along the 2, with the seam where they
        // meet), moving to the ribbon's own colour as it becomes the ribbon. Fully a ribbon, it is that one colour, as the orb's own.
        let seam = Double(CGPoint(x: 135, y: 0).applying(transform).x / max(1, canvasSize.width))
        func shading(_ s: MorphString, _ opacity: Double) -> GraphicsContext.Shading {
            let w = Float(s.waviness)
            func mix(_ brand: Color.Resolved) -> Color {
                Color(.sRGB, red: Double(brand.red + (s.wave.red - brand.red) * w), green: Double(brand.green + (s.wave.green - brand.green) * w),
                      blue: Double(brand.blue + (s.wave.blue - brand.blue) * w), opacity: opacity)
            }
            let orange = mix(OrbBrandPaint.orangeLight), violet = mix(OrbBrandPaint.violetLight)
            return .linearGradient(Gradient(stops: [
                .init(color: orange, location: 0), .init(color: orange, location: max(0, seam - 0.004)),
                .init(color: violet, location: min(1, seam + 0.004)), .init(color: violet, location: 1),
            ]), startPoint: .zero, endPoint: CGPoint(x: canvasSize.width, y: 0))
        }

        // The orb's own layering (faintest underneath), so nothing re-orders between the transition and the finished orb.
        let layered = strings.sorted { frame.weights[$0.key] < frame.weights[$1.key] }
        func body(_ s: MorphString) -> Path {
            var path = Path()
            path.addLines(s.front)
            path.addLines(s.back.reversed())
            path.closeSubpath()
            return path
        }
        func edge(_ points: [CGPoint]) -> Path {
            var path = Path()
            path.addLines(points)
            return path
        }
        context.drawLayer { glow in
            glow.addFilter(.blur(radius: size * 0.035))
            for s in layered {
                // While it is still the logo a string has no glow (the colour is a solid fill, as the spinner's): the glow comes in
                // as it becomes a ribbon, so a finished ribbon is exactly the orb's.
                glow.fill(body(s), with: shading(s, s.waviness * 0.45 * s.weight * (0.7 + 0.3 * s.level)))
            }
        }
        for s in layered { context.fill(body(s), with: shading(s, 0.28 * s.weight)) }
        context.drawLayer { lines in
            lines.addFilter(.blur(radius: size * 0.0025))
            for s in layered {
                lines.stroke(edge(s.front), with: shading(s, min(1, 0.4 + 0.6 * s.weight)), lineWidth: size * (0.003 + 0.006 * s.weight))
                lines.stroke(edge(s.back), with: shading(s, 0.5 * s.weight), lineWidth: size * 0.003)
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
