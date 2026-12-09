import SwiftUI
import Testing
@testable import Work42UI

// WOR-793 / WOR-977: the voice orb's colours by state, and how they ease from one state to the next.
struct VoiceOrbPaletteTests {

    private let environment = EnvironmentValues()
    private let theme = Color.Resolved(red: 0.9, green: 0.3, blue: 0.1, opacity: 1)
    private let agent = Color.Resolved(red: 0.1, green: 0.4, blue: 0.9, opacity: 1)

    private func targets(_ phase: VoiceOrbPhase) -> [WavePalette.Target] {
        WavePalette.targets(for: phase, theme: theme, agent: agent, environment: environment)
    }

    private func same(_ a: Color.Resolved, _ b: Color.Resolved, tolerance: Float = 0.0001) -> Bool {
        abs(a.red - b.red) <= tolerance && abs(a.green - b.green) <= tolerance && abs(a.blue - b.blue) <= tolerance
    }

    // MARK: The palette

    @Test func everyStateHasTwelveTargets() {
        for phase in VoiceOrbPhase.allCases {
            #expect(targets(phase).count == 12)
            #expect(targets(phase).count == WaveMixer.waves.count)
        }
    }

    @Test func listeningLeadsWithTheThemeAndFollowsWithTheAgent() {
        let listening = targets(.listening)
        #expect(same(listening[0].color, theme) && listening[0].weight == 1.0)
        #expect(same(listening[6].color, agent) && listening[6].weight == 0.6)
        // Six leading ribbons outweigh four following ones.
        #expect(listening[..<6].allSatisfy { $0.weight >= 0.7 })
        #expect(listening[6..<10].allSatisfy { $0.weight <= 0.6 })
    }

    @Test func speakingSwapsTheRoles() {
        let speaking = targets(.speaking)
        #expect(same(speaking[0].color, agent) && speaking[0].weight == 1.0)
        #expect(same(speaking[6].color, theme) && speaking[6].weight == 0.6)
        // The same weights as listening: only the colours move.
        #expect(speaking.map(\.weight) == targets(.listening).map(\.weight))
    }

    @Test func thinkingUsesOnlyTheWork42Colours() {
        let thinking = targets(.thinking)
        let brand = [DT.cyan, DT.magentaMid, DT.orange].map { $0.resolve(in: environment) }
        for (index, brandColour) in brand.enumerated() {
            #expect(same(thinking[index].color, brandColour))
            #expect(thinking[index].weight == 0.85)
        }
        // Neither the theme nor the agent's colour is anywhere in it, even lightened or deepened.
        for target in thinking {
            for other in [theme, agent] {
                #expect(!same(target.color, other, tolerance: 0.02))
            }
        }
        #expect(Set(thinking.map(\.weight)) == [0.85, 0.75, 0.65, 0.5])
    }

    @Test func unavailableIsGreyAndFaint() {
        for target in targets(.unavailable) {
            #expect(target.color.red == target.color.green && target.color.green == target.color.blue)
            #expect(target.weight == 0.25)
        }
    }

    @Test func shadesLightenTowardWhiteAndDeepenTowardBlack() {
        #expect(same(WavePalette.shade(theme, 0), theme))
        let lighter = WavePalette.shade(theme, 0.35), deeper = WavePalette.shade(theme, -0.25)
        #expect(lighter.red > theme.red && lighter.green > theme.green && lighter.blue > theme.blue)
        #expect(deeper.red < theme.red && deeper.green < theme.green && deeper.blue < theme.blue)
        #expect(same(WavePalette.shade(theme, 1), Color.Resolved(red: 1, green: 1, blue: 1, opacity: 1)))
    }

    // MARK: The mixer

    /// A mixer that has followed `levels` for `seconds` at 60 frames a second, listening.
    private func following(_ levels: [Double], seconds: Double, snap: Bool = false) -> WaveMixer {
        let mixer = WaveMixer()
        var time = 0.0
        mixer.advance(to: time, towards: targets(.listening), level: 0.1, thinking: false, bands: levels, snap: snap)
        while time < seconds {
            time += 1.0 / 60
            mixer.advance(to: time, towards: targets(.listening), level: 0.1, thinking: false, bands: levels, snap: snap)
        }
        return mixer
    }

    @Test func aRibbonEasesTowardItsBandInsteadOfJumpingToIt() {
        var levels = [Double](repeating: 0, count: 12)
        levels[2] = 1
        let early = following(levels, seconds: 0.05)
        #expect(early.bands[2] < 0.4, "50 ms after a band jumps to full, its ribbon is still on the way: \(early.bands[2])")
        let later = following(levels, seconds: 0.173)
        // One time constant (0.173 s): about 63 % of the way, with the breathing on top.
        #expect(later.bands[2] > 0.5 && later.bands[2] < 0.8, "\(later.bands[2])")
        let settled = following(levels, seconds: 1.5)
        #expect(settled.bands[2] > 0.95, "\(settled.bands[2])")
    }

    @Test func theFollowTimeIsTheApprovedOne() {
        #expect(WaveMixer.followSeconds == 0.173)
        #expect(WaveMixer.breathingFloor == 0.06)
    }

    @Test func aRibbonWithNothingInItsBandStillBreathesALittle() {
        var levels = [Double](repeating: 0, count: 12)
        levels[2] = 1
        let mixer = following(levels, seconds: 1.5)
        let quiet = mixer.bands.enumerated().filter { $0.offset != 2 }.map(\.element)
        #expect(quiet.allSatisfy { $0 > 0.005 && $0 <= WaveMixer.breathingFloor + 1e-9 }, "breathing, not still and not moving: \(quiet)")
        // And the breathing is movement: the same ribbon is not at the same height a moment later.
        let before = mixer.bands[0]
        var time = 1.5
        for _ in 0..<20 { time += 1.0 / 60; mixer.advance(to: time, towards: targets(.listening), level: 0.1, thinking: false, bands: levels) }
        #expect(mixer.bands[0] != before)
    }

    @Test func reduceMotionShowsTheLevelsAsTheyAreWithNoBreathing() {
        var levels = [Double](repeating: 0, count: 12)
        levels[2] = 0.5
        let mixer = following(levels, seconds: 0.2, snap: true)
        #expect(mixer.bands[2] == 0.5)
        #expect(mixer.bands.enumerated().allSatisfy { $0.offset == 2 || $0.element == 0 })
    }

    @Test func withoutBandsEveryRibbonTakesTheOverallLevel() {
        let mixer = WaveMixer()
        var time = 0.0
        for _ in 0..<60 { time += 1.0 / 60; mixer.advance(to: time, towards: targets(.thinking), level: 0.3, thinking: true) }
        #expect(mixer.bands.allSatisfy { abs($0 - mixer.level) < 1e-9 })
    }

    @Test func theFirstFrameIsTheStatesOwnColours() {
        let mixer = WaveMixer()
        mixer.advance(to: 0, towards: targets(.listening), level: 0.5, thinking: false)
        for index in 0..<12 {
            #expect(same(mixer.colors[index], targets(.listening)[index].color))
            #expect(mixer.weights[index] == targets(.listening)[index].weight)
        }
    }

    @Test func aStateChangeEasesInsteadOfJumping() {
        let mixer = WaveMixer()
        mixer.advance(to: 0, towards: targets(.listening), level: 0.5, thinking: false)
        let from = mixer.colors[0], to = targets(.speaking)[0].color
        // One frame later: part of the way, not there.
        mixer.advance(to: 1.0 / 60, towards: targets(.speaking), level: 0.5, thinking: false)
        let moved = mixer.colors[0]
        #expect(!same(moved, from) && !same(moved, to))
        #expect(moved.red < from.red && moved.red > to.red)
        // And there within two seconds, as every other ribbon.
        var time = 1.0 / 60
        while time < 2 { time += 0.1; mixer.advance(to: time, towards: targets(.speaking), level: 0.5, thinking: false) }
        for index in 0..<12 { #expect(same(mixer.colors[index], targets(.speaking)[index].color, tolerance: 0.02)) }
    }

    @Test func snappingGoesStraightToTheTargets() {
        // Reduce Motion, and the unavailable state: the clock stops, so easing would never finish.
        let mixer = WaveMixer()
        mixer.advance(to: 0, towards: targets(.listening), level: 0.5, thinking: false)
        mixer.advance(to: 0, towards: targets(.unavailable), level: 0, thinking: false, snap: true)
        for index in 0..<12 {
            #expect(same(mixer.colors[index], targets(.unavailable)[index].color))
            #expect(mixer.weights[index] == targets(.unavailable)[index].weight)
        }
        #expect(mixer.level == 0)
    }

    @Test func theLevelRisesFasterThanItFalls() {
        let rising = WaveMixer()
        rising.advance(to: 0, towards: targets(.listening), level: 0, thinking: false)
        rising.advance(to: 0.016, towards: targets(.listening), level: 1, thinking: false)

        let falling = WaveMixer()
        falling.advance(to: 0, towards: targets(.listening), level: 1, thinking: false)
        var time = 0.0
        while time < 2 { time += 0.05; falling.advance(to: time, towards: targets(.listening), level: 1, thinking: false) }
        let before = falling.level
        falling.advance(to: time + 0.016, towards: targets(.listening), level: 0, thinking: false)

        #expect(rising.level > before - falling.level)
        #expect(rising.level > 0.2)
    }

    @Test func theClockSlowsToHalfSpeedWhileThinking() {
        let mixer = WaveMixer()
        var time = 0.0
        // The first frame has no earlier one to measure from: it only starts the clock.
        mixer.advance(to: 0, towards: targets(.listening), level: 0.3, thinking: false)
        func run(_ seconds: Double, thinking: Bool) {
            let end = time + seconds
            while time < end { time += 0.05; mixer.advance(to: time, towards: targets(.listening), level: 0.3, thinking: thinking) }
        }
        run(1, thinking: false)
        #expect(abs(mixer.clock - 1) < 0.01)

        run(10, thinking: true)   // eased into thinking
        let before = mixer.clock
        run(1, thinking: true)
        #expect(abs((mixer.clock - before) - 0.45) < 0.02)
    }

    @Test func aLongGapBetweenFramesDoesNotJumpTheClock() {
        // The app was in the background: one frame arrives seconds later; the ribbons do not leap.
        let mixer = WaveMixer()
        mixer.advance(to: 0, towards: targets(.listening), level: 0.3, thinking: false)
        mixer.advance(to: 30, towards: targets(.listening), level: 0.3, thinking: false)
        #expect(mixer.clock <= 0.1 + 0.0001)
    }

    // MARK: The glass's tint

    @Test func theGlassTakesEachStatesColour() {
        func target(_ phase: VoiceOrbPhase) -> Color.Resolved {
            VoiceOrbTint.target(for: phase, theme: theme, agent: agent, environment: environment)
        }
        #expect(same(target(.listening), theme))
        #expect(same(target(.speaking), agent))
        #expect(same(target(.thinking), Color.white.resolve(in: environment)), "thinking has no tint: plain, clear glass")
        let grey = target(.unavailable)
        #expect(grey.red == grey.green && grey.green == grey.blue)
    }

    @Test func theTintEasesAndCanSnap() {
        let tint = VoiceOrbTint()
        #expect(same(tint.advance(to: theme, time: 0), theme))
        // One frame later toward the agent's colour: part of the way.
        let step = tint.advance(to: agent, time: 1.0 / 60)
        #expect(!same(step, theme) && !same(step, agent))
        // Snapping (Reduce Motion) goes straight there.
        #expect(same(tint.advance(to: agent, time: 2.0 / 60, snap: true), agent))
    }
}
