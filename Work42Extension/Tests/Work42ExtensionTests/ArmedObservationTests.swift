import Foundation
import Observation
import Testing
@testable import Work42Extension

// WOR-1082: `ExtensionStatePusher.run` registered an observation on every pass, timer wakes included, and a registration is removed
// only when it fires: 104,698 of them (and as many streams) were live in a Meet42Extension after 30 hours. The fix keeps one armed
// registration; these pin that it never loses or delays a change (0.0.47 regression check).
@Observable
private final class Counter {
    var value = 0
    var other = 0
}

@Observable
private final class Leaf {
    var value = 0
}

/// Holds the objects a read touches in a plain property, as a widget does when its intents are rebuilt from state nobody observes.
@Observable
private final class Holder {
    @ObservationIgnored var leaves: [Leaf] = [Leaf()]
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

    // MARK: Never lost, never late

    /// The pusher's loop without its timer and its send: reads, reports what it read when it changed, waits for a wake. Whatever
    /// reaches `seen` reached it through an observation, never a timer.
    private func consumer(_ observation: ArmedObservation, read: @escaping @MainActor () -> Int, seen: AsyncStream<Int>.Continuation) -> Task<Void, Never> {
        Task { @MainActor in
            var last: Int?
            var previous: Int?
            while !Task.isCancelled {
                let value = observation.read({ read() }, previous: &previous)
                if value != last { last = value; seen.yield(value) }
                for await _ in observation.wakes { break }
            }
        }
    }

    @Test func everyChangeMadeWhileTheLoopIsBusyOrBetweenReadAndRearmIsObserved() async {
        let model = Counter()
        let observation = ArmedObservation()
        let (seen, seenContinuation) = AsyncStream<Int>.makeStream(bufferingPolicy: .unbounded)
        let loop = consumer(observation, read: { model.value }, seen: seenContinuation)
        let changes = 3_000
        // Changes are made with and without yielding to the loop, so some land mid-iteration and some right after a read.
        let writer = Task { @MainActor in
            for n in 1...changes {
                model.value = n
                if n % 3 == 0 { await Task.yield() }
                if n % 7 == 0 { try? await Task.sleep(for: .microseconds(50)) }
            }
        }
        var latest = 0
        let deadline = ContinuousClock.now + .seconds(10)
        for await value in seen {
            latest = value
            if value == changes || ContinuousClock.now > deadline { break }
        }
        writer.cancel()
        loop.cancel()
        #expect(latest == changes, "the last change was never observed: a wake was lost")
    }

    @Test func objectsReadForTheFirstTimeAfterARearmlessReadAreTrackedAtOnce() async {
        // The read touches whatever `leaves` holds, and `leaves` is not observed: replacing it fires nothing. The next read touches
        // new objects that the armed registration knows nothing about; a change to them must still wake the loop (no timer here).
        let holder = Holder()
        let observation = ArmedObservation()
        var previous: [Int]?
        func read() -> [Int] { holder.leaves.map(\.value) }
        #expect(observation.read({ read() }, previous: &previous) == [0])
        holder.leaves = [Leaf(), Leaf()]
        #expect(observation.read({ read() }, previous: &previous) == [0, 0], "a timer wake sees the new leaves")
        holder.leaves[1].value = 5
        var woken = false
        let waiter = Task { @MainActor in for await _ in observation.wakes { woken = true; break } }
        // The wake is already buffered, so this returns at once; the wait only absorbs a busy main actor in a full test run.
        for _ in 0..<500 where !woken { try? await Task.sleep(for: .milliseconds(10)) }
        waiter.cancel()
        #expect(woken, "a change to an object first read after the arm woke nobody until the timer")
    }

    // MARK: Latency, before and after

    /// The 4.4.1 loop: a new stream and a new registration on every pass.
    private func oldConsumer(read: @escaping @MainActor () -> Int, seen: AsyncStream<Int>.Continuation) -> Task<Void, Never> {
        Task { @MainActor in
            var last: Int?
            while !Task.isCancelled {
                let (wakes, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
                let value = withObservationTracking({ read() }, onChange: { wake.yield() })
                if value != last { last = value; seen.yield(value) }
                for await _ in wakes { break }
            }
        }
    }

    private func meanLatency(_ makeLoop: (Counter, AsyncStream<Int>.Continuation) -> Task<Void, Never>) async -> (mean: Double, worst: Double) {
        let model = Counter()
        let (seen, continuation) = AsyncStream<Int>.makeStream(bufferingPolicy: .unbounded)
        let loop = makeLoop(model, continuation)
        var iterator = seen.makeAsyncIterator()
        _ = await iterator.next()   // the first read
        var latencies: [Double] = []
        for n in 1...300 {
            let start = ContinuousClock.now
            model.value = n
            _ = await iterator.next()
            let elapsed = ContinuousClock.now - start
            latencies.append(Double(elapsed.components.attoseconds) / 1e15 + Double(elapsed.components.seconds) * 1000)
            try? await Task.sleep(for: .milliseconds(2))
        }
        loop.cancel()
        return (latencies.reduce(0, +) / Double(latencies.count), latencies.max() ?? 0)
    }

    @Test func aChangeIsPushedAsPromptlyAsBefore() async {
        let old = await meanLatency { model, seen in oldConsumer(read: { model.value }, seen: seen) }
        let observation = ArmedObservation()
        let new = await meanLatency { model, seen in consumer(observation, read: { model.value }, seen: seen) }
        print("armed-observation latency ms: 4.4.1 loop mean \(old.mean) worst \(old.worst); armed loop mean \(new.mean) worst \(new.worst)")
        #expect(new.mean < 50, "a change waits for a timer instead of waking the loop")
        #expect(new.worst < 500)
    }
}
