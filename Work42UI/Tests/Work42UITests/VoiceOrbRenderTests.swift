import SwiftUI
import Testing
@testable import Work42UI

// WOR-1010: the orb is drawn off the main thread from a copied frame. WOR-1070 changed how it looks (each ribbon sits at its pitch,
// the glows and edge lines are drawn in one blurred layer each), so these tests no longer compare it with the old drawing. They check
// what the new drawing must do: every state draws, a voice changes the picture, and the picture says which pitch the voice has.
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
        let energy = phase == .unavailable ? 0 : phase == .thinking ? 0.3 : VoiceOrb.overallLevel(of: bands)
        var time = 1000.0
        for step in 0..<40 {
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

    private func render(_ phase: VoiceOrbPhase, bands: [Double], inkStrength: Double = 1) throws -> (data: [UInt8], width: Int, height: Int) {
        let (mixer, energy, time) = mixer(for: phase, bands: bands)
        let frame = VoiceOrbFrame(
            time: time, energy: energy, thinking: phase == .thinking, clock: mixer.clock, level: mixer.level,
            weights: mixer.weights, colors: mixer.colors, bands: mixer.bands, size: size, inkStrength: inkStrength,
            waves: WaveMixer.waves)
        return try pixels(VoiceOrbFrameView(frame: frame))
    }

    /// How much two renders differ in the columns `columns` (a share of the width, 0 to 1): the summed absolute channel difference.
    private func difference(_ a: (data: [UInt8], width: Int, height: Int), _ b: (data: [UInt8], width: Int, height: Int),
                            columns: ClosedRange<Double>) -> Int {
        let first = Int(columns.lowerBound * Double(a.width)), last = Int(columns.upperBound * Double(a.width))
        var total = 0
        for y in 0..<a.height {
            for x in first..<last {
                let index = (y * a.width + x) * 4
                for channel in 0..<3 { total += abs(Int(a.data[index + channel]) - Int(b.data[index + channel])) }
            }
        }
        return total
    }

    private let quiet = Array(repeating: 0.0, count: 12)
    private let speech = [0.9, 0.7, 0.5, 0.8, 0.3, 0.2, 0.6, 0.1, 0.4, 0.05, 0.0, 0.35]
    private let deep = [0.75, 0.7, 0.6, 0.5, 0.15, 0, 0, 0, 0, 0, 0, 0]
    private let bright = [0, 0, 0, 0, 0, 0, 0, 0.15, 0.5, 0.6, 0.7, 0.75]

    @Test func everyStateDrawsSomething() throws {
        for phase in VoiceOrbPhase.allCases {
            let image = try render(phase, bands: phase == .listening || phase == .speaking ? speech : quiet)
            #expect(image.data.contains { $0 != 0 }, "\(phase) rendered nothing")
        }
    }

    @Test func lightInkStillDrawsTheRibbons() throws {
        let image = try render(.listening, bands: speech, inkStrength: 0.12)
        #expect(image.data.contains { $0 != 0 })
    }

    @Test func aVoiceChangesThePicture() throws {
        let silent = try render(.listening, bands: quiet)
        let speaking = try render(.listening, bands: speech)
        #expect(difference(silent, speaking, columns: 0...1) > 0, "speech and silence rendered the same")
    }

    @Test func aDeepVoiceChangesTheLeftOfTheOrbMoreAndAHighVoiceTheRight() throws {
        let silent = try render(.listening, bands: quiet)
        let deepVoice = try render(.listening, bands: deep)
        let brightVoice = try render(.listening, bands: bright)

        let deepLeft = difference(silent, deepVoice, columns: 0...0.4), deepRight = difference(silent, deepVoice, columns: 0.6...1)
        #expect(deepLeft > deepRight, "a deep voice: left \(deepLeft), right \(deepRight)")

        let brightLeft = difference(silent, brightVoice, columns: 0...0.4), brightRight = difference(silent, brightVoice, columns: 0.6...1)
        #expect(brightRight > brightLeft, "a high voice: left \(brightLeft), right \(brightRight)")
    }

    @Test func eachRibbonSitsWhereItsPitchIs() {
        // The swells of ribbon `index` are centred on 0.1 + 0.8 * index / 11, drifting 0.07 either side.
        let mixer = WaveMixer()
        let frame = VoiceOrbFrame(
            time: 0, energy: 0.5, thinking: false, clock: 3, level: 0.5, weights: Array(repeating: 1, count: 12),
            colors: mixer.colors, bands: Array(repeating: 1, count: 12), size: size, inkStrength: 1, waves: WaveMixer.waves)
        func points(_ index: Int, level: Double) -> [CGPoint] {
            var out: [CGPoint] = []
            VoiceOrbDrawing.ribbon(WaveMixer.waves[index], index: index, in: CGSize(width: 1000, height: 1000), frame: frame,
                                   weight: 1, level: level).front.forEach { element in
                switch element {
                case .move(let point), .line(let point): out.append(point)
                default: break
                }
            }
            return out
        }
        /// Where along the lens (0 to 1) a ribbon lifts when its level goes from 0 to 1: the lift's centre of mass across the width.
        func liftCentre(_ index: Int) -> Double {
            let rest = points(index, level: 0), lifted = points(index, level: 1)
            let lift = zip(rest, lifted).map { abs($0.y - $1.y) }
            return zip(lifted, lift).reduce(0) { $0 + Double($1.0.x) * Double($1.1) } / 1000 / max(1e-9, Double(lift.reduce(0, +)))
        }
        // A ribbon spans the lens, so look at where it lifts: the lowest ribbon lifts left of the middle, the highest right of it.
        #expect(liftCentre(0) < 0.4, "\(liftCentre(0))")
        #expect(liftCentre(11) > 0.6, "\(liftCentre(11))")
        #expect(liftCentre(0) < liftCentre(5) && liftCentre(5) < liftCentre(11))
        #expect(VoiceOrbDrawing.steps == 60)
        #expect(VoiceOrbDrawing.maxLift == 0.35)
    }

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

    @Test func theOverallLevelIsTheLoudestBandNotTheAverage() {
        // Each ribbon follows its own pitch, so a voice lights a few bands: the average of twelve would be a fraction of its loudness.
        var oneBand = [Double](repeating: 0, count: 12)
        oneBand[2] = 0.6
        #expect(VoiceOrb.overallLevel(of: oneBand) == 0.6)
        #expect(oneBand.reduce(0, +) / 12 < 0.06, "the mean this replaces")

        #expect(VoiceOrb.overallLevel(of: [Double](repeating: 0, count: 12)) == 0)
        #expect(VoiceOrb.overallLevel(of: [0.2, 0.7, 0.4]) == 0.7)
        #expect(VoiceOrb.overallLevel(of: []) == 0)
        #expect(VoiceOrb.overallLevel(of: VoiceOrb.normalised([2, -1])) == 1, "clamped levels: the loudest is 1")
    }

    @Test func aVoiceInOneBandMovesTheOrbMoreNowThanTheAverageWouldHave() throws {
        // The picture a single active band makes, drawn from the loudest band (what ships) and from the mean (what it replaced): the
        // ink bends further and the glow is stronger with the loudest band, so the orb is no longer quiet for a voice in few bands.
        let one = [0.0, 0, 0.7, 0, 0, 0, 0, 0, 0, 0, 0, 0]
        let silent = try render(.listening, bands: quiet)
        let loudest = try render(.listening, bands: one)
        let (mixer, _, time) = mixer(for: .listening, bands: one)
        let meanFrame = VoiceOrbFrame(
            time: time, energy: one.reduce(0, +) / 12, thinking: false, clock: mixer.clock, level: one.reduce(0, +) / 12,
            weights: mixer.weights, colors: mixer.colors, bands: mixer.bands, size: size, inkStrength: 1, waves: WaveMixer.waves)
        let mean = try pixels(VoiceOrbFrameView(frame: meanFrame))
        let shipped = difference(silent, loudest, columns: 0...1)
        let replaced = difference(silent, mean, columns: 0...1)
        #expect(shipped > replaced, "drawn from the loudest band the orb changes by \(shipped); from the mean it changed by \(replaced)")
    }

    @Test func feedLevelsArePaddedAndClamped() {
        #expect(VoiceOrb.normalised([2, -1]) == [1, 0] + Array(repeating: 0, count: 10))
        #expect(VoiceOrb.normalised(Array(repeating: 0.5, count: 20)).count == VoiceBands.bandCount)
    }
}
