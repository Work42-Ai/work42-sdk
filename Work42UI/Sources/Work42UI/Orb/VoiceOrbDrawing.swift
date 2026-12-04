// VoiceOrbDrawing.swift - what the ink and the ribbons draw, as pure functions of one frame (WOR-793, WOR-1010).
//
// The drawing is the approved prototype's, unchanged. What changed is where it runs: `VoiceOrb` advances the ribbons' state (`WaveMixer`) on
// the main thread, copies it into a `VoiceOrbFrame` (plain values), and the `Canvas` renders that frame on a background thread
// (`rendersAsynchronously`) instead of on the main thread, because the renderer touches nothing but the frame.

import SwiftUI

/// Everything one frame of the ink and the ribbons needs, copied out of the mixer so the renderer can run off the main thread.
struct VoiceOrbFrame: Sendable {
    /// The timeline's time: it moves the shared curve.
    var time: Double
    /// How loud the voice is overall: what bends the ink.
    var energy: Double
    var thinking: Bool
    /// The ribbons' own time (`WaveMixer.clock`) and smoothed level.
    var clock: Double
    var level: Double
    var weights: [Double]
    var colors: [Color.Resolved]
    var bands: [Double]
    var size: CGFloat
    var inkStrength: Double
    /// The twelve ribbons' fixed characters (`WaveMixer.waves`, main-actor state, so read where the frame is made).
    var waves: [WaveMixer.Wave]
}

/// The orb's drawing. File-level and `nonisolated`: a canvas renderer may run on any thread.
enum VoiceOrbDrawing {
    /// Where the band sits at `progress` (0 to 1 across the lens), as a fraction of the height. It humps up in the middle, and each
    /// `lane` bends a little differently with the voice.
    nonisolated static func curveY(_ progress: Double, time: Double, energy: Double, lane: Double = 0, thinking: Bool) -> Double {
        let speed = thinking ? 0.7 : 1.9
        let envelope = pow(sin(.pi * progress), 1.2)
        let hump = -0.045 * envelope
        // The band tilts slowly, so it is never a symmetric hump.
        let tilt = sin(time * 0.8) * 0.03 * (progress - 0.5) * 2 * envelope
        let bend = sin(progress * .pi * 2 + time * speed + lane * 1.7) * (0.008 + energy * 0.11) * envelope
        return 0.545 + hump + tilt + bend
    }

    nonisolated static func curve(in canvasSize: CGSize, frame: VoiceOrbFrame, energy: Double, lane: Double = 0, dy: Double = 0) -> Path {
        var path = Path()
        for step in 0...120 {
            let progress = Double(step) / 120
            let point = CGPoint(x: progress * canvasSize.width,
                                y: (curveY(progress, time: frame.time, energy: energy, lane: lane, thinking: frame.thinking) + dy)
                                    * canvasSize.height)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    /// Above the band: ink, darkest at the top, a little see-through so the glass's colour and the refraction show in it. Its lower
    /// edge is the shared curve.
    nonisolated static func ink(_ context: inout GraphicsContext, _ canvasSize: CGSize, _ frame: VoiceOrbFrame) {
        let inkColor = Color.black, inkStrength = frame.inkStrength
        var area = curve(in: canvasSize, frame: frame, energy: frame.energy)
        area.addLine(to: CGPoint(x: canvasSize.width, y: -1))
        area.addLine(to: CGPoint(x: 0, y: -1))
        area.closeSubpath()
        context.addFilter(.blur(radius: frame.size * 0.006))
        context.fill(area, with: .linearGradient(
            Gradient(stops: [
                .init(color: inkColor.opacity(0.72 * inkStrength), location: 0),
                .init(color: inkColor.opacity(0.58 * inkStrength), location: 0.7),
                .init(color: inkColor.opacity(0.42 * inkStrength), location: 1)
            ]),
            startPoint: .zero, endPoint: CGPoint(x: 0, y: canvasSize.height * 0.55)))
    }

    /// The band: twelve ribbons of light on the curve, around a white-hot core. Drawn in their own colours (normal blending), over the
    /// tinted glass, not mixed into it.
    nonisolated static func band(_ context: inout GraphicsContext, _ canvasSize: CGSize, _ frame: VoiceOrbFrame) {
        let size = frame.size
        // Faint ones first, so the leading ribbons sit on top.
        for index in frame.waves.indices.sorted(by: { frame.weights[$0] < frame.weights[$1] }) {
            let weight = frame.weights[index]
            guard weight > 0.01 else { continue }
            let ribbon = ribbon(frame.waves[index], in: canvasSize, frame: frame, weight: weight, level: frame.bands[index])
            let color = Color(frame.colors[index])
            context.drawLayer { glow in
                glow.addFilter(.blur(radius: size * (0.02 + 0.03 * frame.level)))
                glow.fill(ribbon.body, with: .color(color.opacity(0.45 * weight)))
            }
            context.fill(ribbon.body, with: .color(color.opacity(0.28 * weight)))
            context.drawLayer { line in
                line.addFilter(.blur(radius: size * 0.0025))
                line.stroke(ribbon.front, with: .color(color.opacity(min(1, 0.4 + 0.6 * weight))),
                            lineWidth: size * (0.003 + 0.006 * weight))
                line.stroke(ribbon.back, with: .color(color.opacity(0.5 * weight)), lineWidth: size * 0.003)
            }
        }
        let core = curve(in: canvasSize, frame: frame, energy: 0)
        context.drawLayer { glow in
            glow.addFilter(.blur(radius: size * 0.030))
            glow.stroke(core, with: .color(Color(red: 1, green: 0.95, blue: 0.82).opacity(0.55)), lineWidth: size * 0.034)
        }
        context.drawLayer { line in
            line.addFilter(.blur(radius: size * 0.005))
            line.stroke(core, with: .color(.white.opacity(0.9 - 0.4 * frame.level)), lineWidth: size * 0.010)
        }
    }

    /// One ribbon across the lens: its two edges and the body between them. Along the ribbon, three swells drift side to side; the
    /// ribbon's own band of the voice (`level`) lifts them (up to about a third of the lens) and sets how much they grow and shrink on
    /// their own, so a ribbon with nothing in its band is nearly flat and still. The ribbon twists as a sine travels along it, so its
    /// edges cross and part.
    nonisolated static func ribbon(_ wave: WaveMixer.Wave, in canvasSize: CGSize, frame: VoiceOrbFrame, weight: Double, level: Double)
        -> (front: Path, back: Path, body: Path)
    {
        let time = frame.clock
        let lift = (0.018 + level * 0.32) * (0.45 + 0.55 * weight)
        let sway = 0.25 + 0.75 * level
        let lobes = wave.lobes.map { lobe in
            let breath = pow(0.5 + 0.5 * sin(time * lobe.breath + lobe.phase * 1.7), 2)
            return (center: 0.5 + 0.36 * sin(time * lobe.drift + lobe.phase),
                    width: lobe.width,
                    height: lift * (1 - 0.7 * sway * (1 - breath)))
        }
        var front: [CGPoint] = [], back: [CGPoint] = []
        for step in 0...120 {
            let progress = Double(step) / 120
            let envelope = pow(sin(.pi * progress), 1.6)
            var height = 0.0
            for lobe in lobes { height += lobe.height * exp(-pow((progress - lobe.center) / lobe.width, 2)) }
            let twist = sin(progress * .pi * 2 * wave.frequency + time * wave.speed + wave.phase)
            let middle = curveY(progress, time: frame.time, energy: 0, thinking: frame.thinking) + wave.offset
            let x = progress * canvasSize.width
            front.append(CGPoint(x: x, y: (middle - height * envelope * twist) * canvasSize.height))
            back.append(CGPoint(x: x, y: (middle + height * envelope * twist * 0.45) * canvasSize.height))
        }
        var frontPath = Path(), backPath = Path(), body = Path()
        frontPath.addLines(front)
        backPath.addLines(back)
        body.addLines(front)
        body.addLines(back.reversed())
        body.closeSubpath()
        return (frontPath, backPath, body)
    }
}

/// The inside of the ball for one frame: the ink fade, the ink and the band, rendered off the main thread.
struct VoiceOrbFrameView: View {
    let frame: VoiceOrbFrame

    var body: some View {
        let frame = frame
        ZStack {
            // Just under the band the ink thins out into the glass, so the lower half keeps the glass's own colour.
            Circle().fill(LinearGradient(stops: [
                .init(color: Color.black.opacity(0.35 * frame.inkStrength), location: 0.50),
                .init(color: Color.black.opacity(0.10 * frame.inkStrength), location: 0.66),
                .init(color: .clear, location: 0.80)
            ], startPoint: .top, endPoint: .bottom))
            Canvas(rendersAsynchronously: true) { context, canvasSize in
                VoiceOrbDrawing.ink(&context, canvasSize, frame)
            }
            Canvas(rendersAsynchronously: true) { context, canvasSize in
                VoiceOrbDrawing.band(&context, canvasSize, frame)
            }
        }
        .frame(width: frame.size, height: frame.size)
        .clipShape(Circle())
    }
}
