// OrbRestClockTests.swift — the voice orb stops drawing after 30 s of quiet listening and goes on the moment it is heard (WOR-1082, 0.0.51).

import Testing
@testable import Work42UI

@Suite("OrbRestClock")
struct OrbRestClockTests {

    private func run(_ clock: inout OrbRestClock, level: Double, listening: Bool = true, from: Double, seconds: Double) -> Bool {
        var rested = false
        var t = from
        while t <= from + seconds {
            rested = clock.note(level: level, listening: listening, at: t) || rested
            t += 1.0 / 60
        }
        return rested
    }

    @Test("a quiet room rests after thirty seconds, not before")
    func restsAfterThirtySeconds() {
        var clock = OrbRestClock()
        #expect(!run(&clock, level: 0.0, from: 100, seconds: 29))
        #expect(run(&clock, level: 0.0, from: 129, seconds: 2))
    }

    @Test("a sound in the middle starts the thirty seconds again")
    func soundRestartsTheQuiet() {
        var clock = OrbRestClock()
        #expect(!run(&clock, level: 0.01, from: 100, seconds: 25))
        #expect(!run(&clock, level: 0.2, from: 125, seconds: 0.5))
        #expect(!run(&clock, level: 0.01, from: 126, seconds: 25), "twenty-five quiet seconds since the sound")
        #expect(run(&clock, level: 0.01, from: 151, seconds: 6))
    }

    @Test("speaking, thinking and an unavailable orb never rest")
    func onlyListeningRests() {
        var clock = OrbRestClock()
        #expect(!run(&clock, level: 0, listening: false, from: 100, seconds: 120))
    }

    @Test("a reset (the phase changed) forgets the quiet")
    func resetForgets() {
        var clock = OrbRestClock()
        _ = run(&clock, level: 0, from: 100, seconds: 28)
        clock.reset()
        #expect(!run(&clock, level: 0, from: 128, seconds: 5))
    }

    @Test("ordinary speech is far above the wake level")
    func wakeLevelIsBelowSpeech() {
        #expect(OrbRestClock.wakeLevel < 0.1)
        #expect(OrbRestClock.pollEvery <= 0.25)
    }
}
