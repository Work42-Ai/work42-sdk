import SwiftUI
import Testing
@testable import Work42UI

// WOR-1010: the orb is drawn off the main thread from a copied frame, and must look exactly as it did. `LegacyOrbDrawing` is the drawing
// as it was before that change (the instance methods of `VoiceOrb`, verbatim, reading the mixer inside the canvas); each state is rendered
// both ways from the same mixer state and the pixels compared.
@MainActor
struct VoiceOrbRenderTests {

    private let environment = EnvironmentValues()
    private let theme = Color.Resolved(red: 0.9, green: 0.3, blue: 0.1, opacity: 1)
    private let agent = Color.Resolved(red: 0.1, green: 0.4, blue: 0.9, opacity: 1)
    private let size: CGFloat = 144

    /// A mixer that has run for a moment in `phase`, with a voice that differs from band to band.
    private func mixer(for phase: VoiceOrbPhase, bands: [Double]) -> (WaveMixer, energy: Double, time: Double) {
        let mixer = WaveMixer()
        let targets = WavePalette.targets(for: phase, theme: theme, agent: agent, environment: environment)
        let follows = phase == .listening || phase == .speaking
        let energy = phase == .unavailable ? 0 : phase == .thinking ? 0.3 : bands.reduce(0, +) / Double(bands.count)
        var time = 1000.0
        for step in 0..<12 {
            time = 1000 + Double(step) * 0.05
            mixer.advance(to: time, towards: targets, level: energy, thinking: phase == .thinking, bands: follows ? bands : nil,
                          snap: phase == .unavailable)
        }
        return (mixer, energy, time)
    }

    private func pixels<V: View>(_ view: V) throws -> (data: [UInt8], width: Int, height: Int) {
        let renderer = ImageRenderer(content: view.frame(width: size, height: size))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        let width = image.width, height = image.height
        var data = [UInt8](repeating: 0, count: width * height * 4)
        let context = try #require(CGContext(
            data: &data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return (data, width, height)
    }

    private func compare(_ phase: VoiceOrbPhase, bands: [Double], inkStrength: Double = 1) throws {
        let (mixer, energy, time) = mixer(for: phase, bands: bands)
        let old = LegacyOrbDrawing(phase: phase, mixer: mixer, size: size, inkStrength: inkStrength, time: time, energy: energy)
        let frame = VoiceOrbFrame(
            time: time, energy: energy, thinking: phase == .thinking, clock: mixer.clock, level: mixer.level,
            weights: mixer.weights, colors: mixer.colors, bands: mixer.bands, size: size, inkStrength: inkStrength,
            waves: WaveMixer.waves)
        let before = try pixels(old.body)
        let after = try pixels(VoiceOrbFrameView(frame: frame))
        #expect(before.width == after.width && before.height == after.height)
        // Something was drawn (a blank render would pass the comparison trivially).
        #expect(before.data.contains { $0 != 0 })
        var worst = 0, differing = 0
        for index in before.data.indices {
            let delta = abs(Int(before.data[index]) - Int(after.data[index]))
            worst = max(worst, delta)
            if delta > 0 { differing += 1 }
        }
        // Identical, but for the renderer's own rounding noise: one run of the silent state differed by 1 of 255 in 2 of 331 776 values
        // between two renders of the same code, so the bar is "at most 1, in under 0.01 % of the values", not bit for bit.
        #expect(worst <= 1 && differing * 10_000 < before.data.count, "\(phase): \(differing) channel values differ, by up to \(worst)")
    }

    /// The renderer's own noise floor: the same old drawing rendered twice.
    @Test func theOldDrawingAgainstItselfInSilence() throws {
        let (mixer, energy, time) = mixer(for: .listening, bands: quiet)
        let old = LegacyOrbDrawing(phase: .listening, mixer: mixer, size: size, inkStrength: 1, time: time, energy: energy)
        let a = try pixels(old.body)
        let b = try pixels(old.body)
        let differing = a.data.indices.filter { a.data[$0] != b.data[$0] }.count
        #expect(differing == 0, "\(differing) channel values differ between two renders of the same view")
    }

    private let speech = [0.9, 0.7, 0.5, 0.8, 0.3, 0.2, 0.6, 0.1, 0.4, 0.05, 0.0, 0.35]
    private let quiet = Array(repeating: 0.0, count: 12)

    @Test func listeningLooksTheSame() throws { try compare(.listening, bands: speech) }
    @Test func listeningInSilenceLooksTheSame() throws { try compare(.listening, bands: quiet) }
    @Test func speakingLooksTheSame() throws { try compare(.speaking, bands: speech) }
    @Test func thinkingLooksTheSame() throws { try compare(.thinking, bands: quiet) }
    @Test func unavailableLooksTheSame() throws { try compare(.unavailable, bands: quiet) }
    @Test func lightInkLooksTheSame() throws { try compare(.listening, bands: speech, inkStrength: 0.12) }

    // MARK: The glass's tint stops easing once it is there

    @Test func tintSettlesAndStaysAtItsTarget() {
        let easer = VoiceOrbTint()
        let target = Color.Resolved(red: 0.2, green: 0.5, blue: 0.9, opacity: 1)
        let start = Color.Resolved(red: 1, green: 0.4, blue: 0.1, opacity: 1)
        _ = easer.advance(to: start, time: 0)
        #expect(easer.isSettled(at: start))
        #expect(!easer.isSettled(at: target))
        var time = 0.0
        for _ in 0..<600 {
            time += 1.0 / 30
            _ = easer.advance(to: target, time: time)
            if easer.isSettled(at: target) { break }
        }
        #expect(easer.isSettled(at: target))
        // About 0.45 s per time constant: settled well within five seconds, not instantly.
        #expect(time > 1 && time < 5)
        #expect(easer.advance(to: target, time: time + 1) == target)
    }

    @Test func feedLevelsArePaddedAndClamped() {
        #expect(VoiceOrb.normalised([2, -1]) == [1, 0] + Array(repeating: 0, count: 10))
        #expect(VoiceOrb.normalised(Array(repeating: 0.5, count: 20)).count == VoiceBands.bandCount)
    }
}

/// The orb's inside as it was drawn before WOR-1010: immediate-mode canvases on the main thread, reading the mixer. The state is
/// advanced by the test instead of inside the canvas (advancing is `WaveMixer`'s own logic, tested in `VoiceOrbPaletteTests`).
@MainActor
private struct LegacyOrbDrawing {
    var phase: VoiceOrbPhase
    var mixer: WaveMixer
    var size: CGFloat
    var inkStrength: Double
    var time: Double
    var energy: Double

    var body: some View {
        ZStack {
            inkFade
            ink(time: time, energy: energy)
            band(time: time, energy: energy)
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
    }

    private var inkColor: Color { .black }

    private func curveY(_ progress: Double, time: Double, energy: Double, lane: Double = 0) -> Double {
        let speed = phase == .thinking ? 0.7 : 1.9
        let envelope = pow(sin(.pi * progress), 1.2)
        let hump = -0.045 * envelope
        let tilt = sin(time * 0.8) * 0.03 * (progress - 0.5) * 2 * envelope
        let bend = sin(progress * .pi * 2 + time * speed + lane * 1.7) * (0.008 + energy * 0.11) * envelope
        return 0.545 + hump + tilt + bend
    }

    private func curve(in canvasSize: CGSize, time: Double, energy: Double, lane: Double = 0, dy: Double = 0) -> Path {
        var path = Path()
        for step in 0...120 {
            let progress = Double(step) / 120
            let point = CGPoint(x: progress * canvasSize.width,
                                y: (curveY(progress, time: time, energy: energy, lane: lane) + dy) * canvasSize.height)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    private var inkFade: some View {
        Circle().fill(LinearGradient(stops: [
            .init(color: inkColor.opacity(0.35 * inkStrength), location: 0.50),
            .init(color: inkColor.opacity(0.10 * inkStrength), location: 0.66),
            .init(color: .clear, location: 0.80)
        ], startPoint: .top, endPoint: .bottom))
    }

    private func ink(time: Double, energy: Double) -> some View {
        Canvas { context, canvasSize in
            var area = curve(in: canvasSize, time: time, energy: energy)
            area.addLine(to: CGPoint(x: canvasSize.width, y: -1))
            area.addLine(to: CGPoint(x: 0, y: -1))
            area.closeSubpath()
            context.addFilter(.blur(radius: size * 0.006))
            context.fill(area, with: .linearGradient(
                Gradient(stops: [
                    .init(color: inkColor.opacity(0.72 * inkStrength), location: 0),
                    .init(color: inkColor.opacity(0.58 * inkStrength), location: 0.7),
                    .init(color: inkColor.opacity(0.42 * inkStrength), location: 1)
                ]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: canvasSize.height * 0.55)))
        }
    }

    private func band(time: Double, energy: Double) -> some View {
        Canvas { context, canvasSize in
            for index in WaveMixer.waves.indices.sorted(by: { mixer.weights[$0] < mixer.weights[$1] }) {
                let weight = mixer.weights[index]
                guard weight > 0.01 else { continue }
                let ribbon = ribbon(WaveMixer.waves[index], in: canvasSize, time: mixer.clock, curveTime: time, weight: weight,
                                    level: mixer.bands[index])
                let color = Color(mixer.colors[index])
                context.drawLayer { glow in
                    glow.addFilter(.blur(radius: size * (0.02 + 0.03 * mixer.level)))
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
            let core = curve(in: canvasSize, time: time, energy: 0)
            context.drawLayer { glow in
                glow.addFilter(.blur(radius: size * 0.030))
                glow.stroke(core, with: .color(Color(red: 1, green: 0.95, blue: 0.82).opacity(0.55)), lineWidth: size * 0.034)
            }
            context.drawLayer { line in
                line.addFilter(.blur(radius: size * 0.005))
                line.stroke(core, with: .color(.white.opacity(0.9 - 0.4 * mixer.level)), lineWidth: size * 0.010)
            }
        }
    }

    private func ribbon(_ wave: WaveMixer.Wave, in canvasSize: CGSize, time: Double, curveTime: Double,
                        weight: Double, level: Double) -> (front: Path, back: Path, body: Path) {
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
            let middle = curveY(progress, time: curveTime, energy: 0) + wave.offset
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
