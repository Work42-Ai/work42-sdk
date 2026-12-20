import Foundation
import Observation
import Testing
@testable import Work42Extension

// WOR-1082: `ExtensionStatePusher.run` registered an observation on every pass, timer wakes included, and a registration is removed
// only when it fires: 104,698 of them (and as many streams) were live in a Meet42Extension after 30 hours.
@Observable
private final class Counter {
    var value = 0
    var other = 0
}

@MainActor
struct ArmedObservationTests {

    @Test func timerWakesWithNoChangeDoNotRegisterAgain() {
        let model = Counter()
        let observation = ArmedObservation()
        for _ in 0..<50 { _ = observation.read { model.value } }   // 50 timer wake-ups, nothing changed
        #expect(observation.registrations == 1)
    }

    @Test func aChangeFiresOnceWakesTheLoopAndTheNextReadArmsAgain() async {
        let model = Counter()
        let observation = ArmedObservation()
        #expect(observation.read { model.value } == 0)
        model.value = 7
        var woken = false
        for await _ in observation.wakes { woken = true; break }
        #expect(woken)
        #expect(observation.read { model.value } == 7, "the value is still read")
        #expect(observation.registrations == 2)
        for _ in 0..<20 { _ = observation.read { model.value } }
        #expect(observation.registrations == 2)
    }

    @Test func manyChangesAndWakeUpsStayAtOneRegistrationPerChange() async {
        let model = Counter()
        let observation = ArmedObservation()
        for round in 1...10 {
            _ = observation.read { model.value }
            _ = observation.read { model.value }   // a timer wake in between
            model.value = round
            for await _ in observation.wakes { break }
        }
        #expect(observation.registrations == 10)
    }
}
