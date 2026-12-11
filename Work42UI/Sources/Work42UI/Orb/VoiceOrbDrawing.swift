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
    /// The thinking 42 coming together or apart (WOR-1079); nil when the orb is just its waves.
    var morph: VoiceOrbMorph?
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

    /// Points along each curve and ribbon edge, less one: 60 look the same at the orb's sizes as 120 did, for half the path work.
    nonisolated static let steps = 60

    /// How far a ribbon at full level lifts, as a fraction of the lens (approved in `VoiceOrbLab`).
    nonisolated static let maxLift = 0.35

    nonisolated static func curve(in canvasSize: CGSize, frame: VoiceOrbFrame, energy: Double, lane: Double = 0, dy: Double = 0) -> Path {
        var path = Path()
        for step in 0...steps {
            let progress = Double(step) / Double(steps)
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
        // Well past the ball on three sides, so the wide feather below has ink to blur from and the top never thins at the rim.
        let pad = canvasSize.width * 0.3
        area.addLine(to: CGPoint(x: canvasSize.width + pad, y: -pad))
        area.addLine(to: CGPoint(x: -pad, y: -pad))
        area.closeSubpath()
        // The lower edge is feathered wide: the dark top melts into the glass below with no line where the ink ends.
        context.addFilter(.blur(radius: frame.size * 0.07))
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
        if let morph = frame.morph {
            morphBand(&context, canvasSize, frame, morph)
            return
        }
        let size = frame.size
        // Faint ones first, so the leading ribbons sit on top.
        let ribbons = frame.waves.indices.sorted(by: { frame.weights[$0] < frame.weights[$1] }).compactMap { index -> (
            index: Int, weight: Double, color: Color, path: (front: Path, back: Path, body: Path))? in
            let weight = frame.weights[index]
            guard weight > 0.01 else { return nil }
            return (index, weight, Color(frame.colors[index]),
                    ribbon(frame.waves[index], in: canvasSize, frame: frame, weight: weight, level: frame.bands[index]))
        }
        // Every glow in ONE blurred layer, then the bodies, then every edge line in ONE more: three blur passes for the band, not two per
        // ribbon. The glow's radius is fixed and its strength follows the level through opacity, so nothing about it changes the cost.
        context.drawLayer { glow in
            glow.addFilter(.blur(radius: size * 0.035))
            for ribbon in ribbons {
                glow.fill(ribbon.path.body, with: .color(ribbon.color.opacity(0.45 * ribbon.weight * (0.7 + 0.3 * frame.bands[ribbon.index]))))
            }
        }
        for ribbon in ribbons { context.fill(ribbon.path.body, with: .color(ribbon.color.opacity(0.28 * ribbon.weight))) }
        context.drawLayer { lines in
            lines.addFilter(.blur(radius: size * 0.0025))
            for ribbon in ribbons {
                lines.stroke(ribbon.path.front, with: .color(ribbon.color.opacity(min(1, 0.4 + 0.6 * ribbon.weight))),
                             lineWidth: size * (0.003 + 0.006 * ribbon.weight))
                lines.stroke(ribbon.path.back, with: .color(ribbon.color.opacity(0.5 * ribbon.weight)), lineWidth: size * 0.003)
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
    /// ribbon's own band of the voice (`level`) lifts them (up to `maxLift` of the lens) and sets how much they grow and shrink on
    /// their own, so a ribbon with nothing in its band is nearly flat and still. The ribbon twists as a sine travels along it, so its
    /// edges cross and part.
    nonisolated static func ribbon(_ wave: WaveMixer.Wave, in canvasSize: CGSize, frame: VoiceOrbFrame, weight: Double,
                                   level: Double) -> (front: Path, back: Path, body: Path)
    {
        let edges = ribbonPoints(wave, in: canvasSize, frame: frame, weight: weight, level: level)
        var frontPath = Path(), backPath = Path(), body = Path()
        frontPath.addLines(edges.front)
        backPath.addLines(edges.back)
        body.addLines(edges.front)
        body.addLines(edges.back.reversed())
        body.closeSubpath()
        return (frontPath, backPath, body)
    }

    /// The two edges of a ribbon as points (`steps + 1` of each): what the thinking 42's strings turn into and out of.
    nonisolated static func ribbonPoints(_ wave: WaveMixer.Wave, in canvasSize: CGSize, frame: VoiceOrbFrame, weight: Double,
                                         level: Double) -> (front: [CGPoint], back: [CGPoint])
    {
        let time = frame.clock
        let lift = (0.018 + level * maxLift) * (0.45 + 0.55 * weight)
        let sway = 0.25 + 0.75 * level
        let lobes = wave.lobes.map { lobe in
            let breath = pow(0.5 + 0.5 * sin(time * lobe.breath + lobe.phase * 1.7), 2)
            return (center: 0.5 + 0.36 * sin(time * lobe.drift + lobe.phase),
                    width: lobe.width,
                    height: lift * (1 - 0.7 * sway * (1 - breath)))
        }
        var front: [CGPoint] = [], back: [CGPoint] = []
        for step in 0...steps {
            let progress = Double(step) / Double(steps)
            let envelope = pow(sin(.pi * progress), 1.6)
            var height = 0.0
            for lobe in lobes { height += lobe.height * exp(-pow((progress - lobe.center) / lobe.width, 2)) }
            let twist = sin(progress * .pi * 2 * wave.frequency + time * wave.speed + wave.phase)
            let middle = curveY(progress, time: frame.time, energy: 0, thinking: frame.thinking) + wave.offset
            let x = progress * canvasSize.width
            front.append(CGPoint(x: x, y: (middle - height * envelope * twist) * canvasSize.height))
            back.append(CGPoint(x: x, y: (middle + height * envelope * twist * 0.45) * canvasSize.height))
        }
        return (front, back)
    }
}

/// The inside of the ball for one frame: the ink fade, the ink and the band, rendered off the main thread.
struct VoiceOrbFrameView: View {
    let frame: VoiceOrbFrame

    /// How much of the orb is the 42 right now, 0 (the waves, or no morph at all) to 1 (the closed 42): what the touches that bend and
    /// split the 42 scale by, so the listening and speaking orb is drawn exactly as it was.
    static func formed(_ frame: VoiceOrbFrame) -> Double {
        guard let morph = frame.morph else { return 0 }
        return min(1, max(0, 1 - morph.waveAmount))
    }

    var body: some View {
        let frame = frame
        ZStack {
            // Under the band the ink thins out into the glass over a long run: mostly a straight line down with a slight curve at both
            // ends (many stops of one smooth curve), so no line shows where the dark ends and the glass's own colour takes over.
            Circle().fill(LinearGradient(stops: (0...16).map { step in
                let x = Double(step) / 16
                let fade = 1 - (0.65 * x + 0.35 * x * x * (3 - 2 * x))
                return .init(color: Color.black.opacity(0.42 * frame.inkStrength * fade), location: 0.02 + 0.86 * x)
            } + [.init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            Canvas(rendersAsynchronously: true) { context, canvasSize in
                VoiceOrbDrawing.ink(&context, canvasSize, frame)
            }
            Canvas(rendersAsynchronously: true) { context, canvasSize in
                VoiceOrbDrawing.band(&context, canvasSize, frame)
            }
            // The thinking 42 bends toward the rim and splits at its edges like it is seen through the glass (WOR-1089). Both fade
            // with the 42 (and are 0 for the waves and with no morph), so the listening and speaking orb is exactly as it was.
            .layerEffect(ShaderLibrary.bundle(.module).insideSphere(
                .float2(CGPoint(x: frame.size / 2, y: frame.size / 2)), .float(frame.size / 2),
                .float(OrbInsideTouches.standard.bend * VoiceOrbFrameView.formed(frame)),
                .float(OrbInsideTouches.standard.dispersion * VoiceOrbFrameView.formed(frame))),
                maxSampleOffset: CGSize(width: frame.size * 0.3, height: frame.size * 0.3))
        }
        .frame(width: frame.size, height: frame.size)
        .clipShape(Circle())
    }
}
