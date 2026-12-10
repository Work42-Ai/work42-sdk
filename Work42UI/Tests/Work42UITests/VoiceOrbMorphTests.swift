import SwiftUI
import Testing
@testable import Work42UI

// WOR-1079: the thinking state is the brand's 42. The orb's waves gather into the 42's border, the colour paints on as the spinner paints
// it, and when thinking ends the strings let go into the waves again. These check the geometry, the state machine and, above all, that
// no move ends with a visible cut: each arrives at rest and the finished move is exactly the orb's own drawing.
@MainActor
struct VoiceOrbMorphTests {

    // MARK: The glyph

    @Test func theLogoHasThreeLoopsAndEachIsARope() {
        let ropes = OrbGlyph.ropes
        #expect(ropes.count == 3, "the outline, the hole (the 4's counter and the 2's slot run into one), the bar: \(ropes.map { $0.plain.count })")
        for rope in ropes {
            #expect(rope.plain.count == rope.soft.count)
            #expect(rope.plain.first == rope.plain.last, "a closed loop")
            #expect(rope.plain.count > 100)
        }
        // Largest first.
        func area(_ points: [CGPoint]) -> Double {
            let xs = points.map(\.x), ys = points.map(\.y)
            return Double((xs.max()! - xs.min()!) * (ys.max()! - ys.min()!))
        }
        #expect(area(ropes[0].plain) > area(ropes[1].plain) && area(ropes[1].plain) > area(ropes[2].plain))
    }

    @Test func roundingKeepsTheLoopsInsideTheLogoAndMovesOnlyTheCorners() {
        for rope in OrbGlyph.ropes {
            let moved = zip(rope.plain, rope.soft).map { Double(hypot($0.x - $1.x, $0.y - $1.y)) }
            // Never far from the exact outline: it is rounded, not reshaped.
            #expect(moved.max()! < 6, "\(moved.max()!)")
            // And most of it (the straight runs) is where it was.
            #expect(moved.filter { $0 < 0.05 }.count > moved.count / 3)
        }
    }

    @Test func theOutlineRopeStartsAtTheLeftTipOfTheFour() {
        // Preset C cuts the outline 88% round from the left tip; its first point is not the tip, but the left tip is on the rope.
        let outline = OrbGlyph.ropes[0].plain
        let minX = outline.map(\.x).min()!
        #expect(abs(minX - 7) < 1.5, "the mark's left edge is at x 7 in design space: \(minX)")
    }

    // MARK: The state machine

    /// Advances a machine `seconds` at 60 fps asking for `target`; returns every phase it passed through.
    private func run(_ machine: OrbMorphMachine, _ target: OrbMorphTarget, seconds: Double, from time: inout Double) -> [OrbMorphMachine.Phase] {
        var phases: [OrbMorphMachine.Phase] = []
        for _ in 0..<Int(seconds * 60) {
            time += 1.0 / 60
            machine.advance(to: time, requested: target)
            if phases.last != machine.phase { phases.append(machine.phase) }
        }
        return phases
    }

    @Test func listeningAndSpeakingAreJustTheWaves() {
        let machine = OrbMorphMachine()
        var time = 0.0
        _ = run(machine, .listening, seconds: 1, from: &time)
        #expect(machine.phase == .waves && machine.snapshot == nil && machine.inkAmount == 1)
        _ = run(machine, .speaking, seconds: 1, from: &time)
        #expect(machine.phase == .waves && machine.waveSpeaking)
    }

    @Test func thinkingGathersTheWavesIntoThe42ThenLoopsTheColour() {
        let machine = OrbMorphMachine()
        var time = 0.0
        let phases = run(machine, .thinking, seconds: 6, from: &time)
        #expect(phases == [.entering, .thinking], "\(phases)")
        // In the loop the 42 is closed, with exact corners, and the colour paints and erases.
        var painted = false, erased = false
        for _ in 0..<600 {
            time += 1.0 / 60
            machine.advance(to: time, requested: .thinking)
            let s = machine.state
            #expect(s.unspool == 0 && !s.gathering && s.soften == 0)
            painted = painted || s.paintLap > 0.99 && s.eraseLap == 0
            erased = erased || s.eraseLap > 0.99
        }
        #expect(painted && erased, "the colour paints, holds and erases while the agent thinks")
    }

    @Test func leavingThinkingFinishesTheColourLapThenReturnsToTheWavesWithoutAWait() {
        for target in [OrbMorphTarget.listening, .speaking] {
            let machine = OrbMorphMachine()
            var time = 0.0
            _ = run(machine, .thinking, seconds: 6.5, from: &time)   // in the loop, mid-lap
            var elapsed = 0.0
            var phases: [OrbMorphMachine.Phase] = []
            var maxPaintBeforeRelease = 0.0
            while machine.phase != .waves || elapsed == 0, elapsed < 12 {
                time += 1.0 / 60
                elapsed += 1.0 / 60
                machine.advance(to: time, requested: target)
                if phases.last != machine.phase { phases.append(machine.phase) }
                if machine.phase == .finishing { maxPaintBeforeRelease = max(maxPaintBeforeRelease, machine.state.paintLap) }
            }
            #expect(phases == [.finishing, .releasing, .waves], "\(phases)")
            #expect(machine.waveSpeaking == (target == .speaking))
            // The lap is finished faster, then the strings: well under the sum of the lap and the release at normal speed.
            #expect(elapsed < OrbMorphMachine.releaseSeconds + 2.2, "\(elapsed) s to leave")
            #expect(machine.snapshot == nil)
        }
    }

    @Test func theColourIsOffBeforeTheStringsAreAllLetGo() {
        let machine = OrbMorphMachine()
        var time = 0.0
        _ = run(machine, .thinking, seconds: 6.5, from: &time)
        var colourOffAt: Double?, releaseDone = false
        var elapsed = 0.0
        while machine.phase != .waves || elapsed == 0, elapsed < 12 {
            time += 1.0 / 60
            elapsed += 1.0 / 60
            machine.advance(to: time, requested: .speaking)
            if colourOffAt == nil, machine.state.eraseLap >= 0.9999 { colourOffAt = elapsed }
            releaseDone = machine.phase == .waves
        }
        #expect(releaseDone)
        #expect(colourOffAt != nil && colourOffAt! < elapsed - 1.5, "the colour is gone well before the waves are back: \(String(describing: colourOffAt)) of \(elapsed)")
    }

    @Test func everyMoveArrivesAtRest() {
        // The strings' progress must have no speed left as it reaches its end, or the hand-over would show as a jolt.
        for (target, from) in [(OrbMorphTarget.speaking, 6.5), (.thinking, 0.0)] {
            let machine = OrbMorphMachine()
            var time = 0.0
            if from > 0 { _ = run(machine, .thinking, seconds: from, from: &time) }
            var unspool: [Double] = []
            for _ in 0..<(60 * 14) {
                time += 1.0 / 60
                machine.advance(to: time, requested: target)
                // The orb's wave amount (it does not jump when the strings switch from letting go to gathering).
                if machine.phase == .releasing || machine.phase == .entering { unspool.append(machine.state.waveAmount) }
            }
            let speeds = zip(unspool, unspool.dropFirst()).map { abs($1 - $0) * 60 }
            guard speeds.count > 20 else { Issue.record("no move recorded"); continue }
            let peak = speeds.max()!
            #expect(speeds.last! < peak * 0.02 + 1e-9, "the move ends at \(speeds.last!) per second, its peak is \(peak)")
            #expect(speeds.first! < peak * 0.05 + 1e-9, "and starts at rest: first \(speeds.first!), peak \(peak), \(target)")
        }
    }

    @Test func theInkAndTheCoreComeBackWithTheStrings() {
        var morph = VoiceOrbMorph(unspool: 0, gathering: false, soften: 1, paintLap: 1, eraseLap: 1)
        #expect(morph.inkAmount == 0)
        morph.unspool = 0.5
        #expect(morph.inkAmount > 0.3 && morph.inkAmount < 0.8)
        morph.unspool = 1
        #expect(morph.inkAmount == 1)
        // In (gathering) it is the other way round.
        morph = VoiceOrbMorph(unspool: 1, gathering: true, soften: 0, paintLap: 0, eraseLap: 0)
        #expect(morph.inkAmount == 0 && morph.waveAmount == 0)
    }

    // MARK: No cut: the end of a move is exactly the orb

    private let environment = EnvironmentValues()
    private let theme = Color.Resolved(red: 0.9, green: 0.3, blue: 0.1, opacity: 1)
    private let agent = Color.Resolved(red: 0.1, green: 0.4, blue: 0.9, opacity: 1)
    private let size: CGFloat = 144

    private func frame(morph: VoiceOrbMorph?) -> VoiceOrbFrame {
        let mixer = WaveMixer()
        let targets = WavePalette.targets(for: .listening, theme: theme, agent: agent, environment: environment)
        let bands = [0.9, 0.7, 0.5, 0.8, 0.3, 0.2, 0.6, 0.1, 0.4, 0.05, 0.0, 0.35]
        var time = 1000.0
        for step in 0..<60 {
            time = 1000 + Double(step) / 30
            mixer.advance(to: time, towards: targets, level: 0.5, thinking: false, bands: bands)
        }
        return VoiceOrbFrame(time: time, energy: 0.5, thinking: false, clock: mixer.clock, level: mixer.level, weights: mixer.weights,
                             colors: mixer.colors, bands: mixer.bands, size: size, inkStrength: 1, waves: WaveMixer.waves, morph: morph)
    }

    private func pixels(_ frame: VoiceOrbFrame) throws -> [UInt8] {
        let renderer = ImageRenderer(content: VoiceOrbFrameView(frame: frame).frame(width: size, height: size))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return data
    }

    private func meanDifference(_ a: [UInt8], _ b: [UInt8]) -> Double {
        var total = 0
        for index in a.indices { total += abs(Int(a[index]) - Int(b[index])) }
        return Double(total) / Double(a.count)
    }

    @Test func theFinishedReleaseIsExactlyTheOrbsOwnDrawing() throws {
        // The last frame of the release (the strings all in their places) against the orb with no morph at all.
        let waves = try pixels(frame(morph: nil))
        let finished = try pixels(frame(morph: VoiceOrbMorph(unspool: 1, gathering: false, soften: 1, paintLap: 1, eraseLap: 1)))
        #expect(meanDifference(waves, finished) < 0.05, "\(meanDifference(waves, finished)) of 255 per channel")
    }

    @Test func theStartOfAGatherIsExactlyTheOrbsOwnDrawing() throws {
        let waves = try pixels(frame(morph: nil))
        let start = try pixels(frame(morph: VoiceOrbMorph(unspool: 0, gathering: true, soften: 1, paintLap: 0, eraseLap: 0)))
        #expect(meanDifference(waves, start) < 0.05, "\(meanDifference(waves, start))")
    }

    @Test func theEndOfAGatherIsExactlyTheClosed42() throws {
        // Gathering ends (strings home, corners exact, colour starting) and the thinking loop begins at the same picture.
        let ends = try pixels(frame(morph: VoiceOrbMorph(unspool: 1, gathering: true, soften: 0, paintLap: 1, eraseLap: 0)))
        let loop = try pixels(frame(morph: VoiceOrbMorph(unspool: 0, gathering: false, soften: 0, paintLap: 1, eraseLap: 0)))
        #expect(meanDifference(ends, loop) < 0.05, "\(meanDifference(ends, loop))")
    }

    @Test func thePaintedMarkDrawsTheBrandColours() throws {
        let image = try pixels(frame(morph: VoiceOrbMorph(unspool: 0, gathering: false, soften: 0, paintLap: 1, eraseLap: 0)))
        let empty = try pixels(frame(morph: VoiceOrbMorph(unspool: 0, gathering: false, soften: 0, paintLap: 1, eraseLap: 1)))
        #expect(meanDifference(image, empty) > 1, "the colour is there when painted and gone when erased")
    }
}
