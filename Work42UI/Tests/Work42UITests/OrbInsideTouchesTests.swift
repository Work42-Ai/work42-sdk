import SwiftUI
import Testing
@testable import Work42UI

// WOR-1089: the thinking 42 is glass and sits inside the ball (bend, shadow, light, tilt, dispersion). The touches scale by how much of
// the orb is the 42, so the listening and speaking waves are drawn exactly as they were.
@MainActor
struct OrbInsideTouchesTests {

    private func frame(morph: VoiceOrbMorph?) -> VoiceOrbFrame {
        let mixer = WaveMixer()
        return VoiceOrbFrame(
            time: 1000, energy: 0.3, thinking: false, clock: mixer.clock, level: mixer.level, weights: mixer.weights,
            colors: mixer.colors, bands: mixer.bands, size: 144, inkStrength: 1, waves: WaveMixer.waves, morph: morph)
    }

    @Test func standardTouchesAreTheTunedValues() {
        let touches = OrbInsideTouches.standard
        #expect(touches.bend == 0.39)
        #expect(touches.shadow == 0.60)
        #expect(touches.light == 0.60)
        #expect(touches.tilt == 0.60)
        #expect(touches.dispersion == 0.30)
    }

    @Test func noMorphMeansNoBendAndNoSplit() {
        #expect(VoiceOrbFrameView.formed(frame(morph: nil)) == 0)
    }

    @Test func theWavesAreNotBent() {
        // Out (the strings let go) at 1: the waves are fully back.
        var waves = VoiceOrbMorph()
        waves.gathering = false
        waves.unspool = 1
        #expect(waves.waveAmount == 1)
        #expect(VoiceOrbFrameView.formed(frame(morph: waves)) == 0)
    }

    @Test func theClosed42IsFullyBent() {
        var closed = VoiceOrbMorph()
        closed.gathering = false
        closed.unspool = 0
        #expect(closed.waveAmount == 0)
        #expect(VoiceOrbFrameView.formed(frame(morph: closed)) == 1)
    }

    @Test func theTouchesFadeWithTheMorph() {
        var gathering = VoiceOrbMorph()
        gathering.gathering = true
        var last = -1.0
        for step in 0...10 {
            gathering.unspool = Double(step) / 10
            let formed = VoiceOrbFrameView.formed(frame(morph: gathering))
            // Gathering: the waves at 0, the closed 42 at 1, and never backwards.
            #expect(formed >= last)
            #expect(formed >= 0 && formed <= 1)
            last = formed
        }
        #expect(last == 1)
    }
}
