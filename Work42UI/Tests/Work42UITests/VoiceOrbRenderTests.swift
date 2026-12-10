import SwiftUI
import Testing
@testable import Work42UI

// WOR-1010: the orb is drawn off the main thread from a copied frame. WOR-1070 changed how it is drawn (the glows and edge lines are
// each one blurred layer) and how its ribbons follow the voice (an exponential ease). These tests check what the drawing must do:
// every state draws, and a voice changes the picture.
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
            waves: WaveMixer.waves, morph: nil)
        return try pixels(VoiceOrbFrameView(frame: frame))
    }

    /// How much two renders differ: the summed absolute channel difference.
    private func difference(_ a: (data: [UInt8], width: Int, height: Int), _ b: (data: [UInt8], width: Int, height: Int)) -> Int {
        var total = 0
        for index in stride(from: 0, to: a.data.count, by: 4) {
            for channel in 0..<3 { total += abs(Int(a.data[index + channel]) - Int(b.data[index + channel])) }
        }
        return total
    }

    private let quiet = Array(repeating: 0.0, count: 12)
    private let speech = [0.9, 0.7, 0.5, 0.8, 0.3, 0.2, 0.6, 0.1, 0.4, 0.05, 0.0, 0.35]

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
        #expect(difference(silent, speaking) > 0, "speech and silence rendered the same")
    }

    @Test func theDrawingKeepsTheApprovedLiftAndPathSize() {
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

    @Test func theOverallLevelIsTheAverageOfTheBands() {
        #expect(VoiceOrb.overallLevel(of: [Double](repeating: 0, count: 12)) == 0)
        #expect(abs(VoiceOrb.overallLevel(of: [0.2, 0.6, 0.4]) - 0.4) < 1e-12)
        #expect(VoiceOrb.overallLevel(of: []) == 0)
        #expect(VoiceOrb.overallLevel(of: VoiceOrb.normalised([2, -1])) == 1.0 / 12, "clamped levels: one band at 1, one at 0, ten padded")
    }

    @Test func feedLevelsArePaddedAndClamped() {
        #expect(VoiceOrb.normalised([2, -1]) == [1, 0] + Array(repeating: 0, count: 10))
        #expect(VoiceOrb.normalised(Array(repeating: 0.5, count: 20)).count == VoiceBands.bandCount)
    }
}
