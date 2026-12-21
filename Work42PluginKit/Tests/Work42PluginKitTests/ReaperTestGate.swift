// ReaperTestGate.swift — one test at a time may own the process-wide reaper.
//
// `WebViewIdleReaper.shared` (its demand registry and its grace) is process-wide, and the real-window release suites swap both for the
// app's wiring. Swift Testing runs suites in parallel, and two suites swapping them at once restore each other's values mid-test. A
// suite takes this gate for the length of one test.

@MainActor
final class ReaperTestGate {
    static let shared = ReaperTestGate()

    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func run<T>(_ body: () async throws -> T) async rethrows -> T {
        if busy {
            await withCheckedContinuation { waiters.append($0) }
        } else {
            busy = true
        }
        defer {
            if waiters.isEmpty { busy = false } else { waiters.removeFirst().resume() }
        }
        return try await body()
    }
}
