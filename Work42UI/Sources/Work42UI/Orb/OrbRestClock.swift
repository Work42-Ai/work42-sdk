// OrbRestClock.swift — when the voice orb has nothing to show and stops drawing (WOR-1082, 0.0.51).
//
// Listening in a quiet room, the orb's ribbons ran on a 60 Hz timeline for as long as voice mode lived: on the Air, with the person away
// for 31 minutes and the microphone live, the orb was the largest part of the main thread's 50% (a full ink-and-ribbon redraw each frame).
// After `restAfter` seconds of listening in which the voice's level never reached `wakeLevel`, the orb stops its timeline and keeps its
// last frame; a slow watcher (`pollEvery`) reads the level feed and the orb goes on at once when the level rises or the phase changes.
// An orb in a conversation is never at rest: speaking, thinking and a person talking all end it.

import Foundation

struct OrbRestClock: Equatable {
    /// Seconds of unbroken quiet while listening before the orb rests.
    static let restAfter: TimeInterval = 30
    /// The overall level (0 to 1, the average of the ribbons' bands) at which a resting orb draws again, and below which it is quiet.
    /// Voice processing leaves a silent room at 0 on the meter's scale, so ordinary room noise is quiet and speech is not.
    static let wakeLevel = 0.04
    /// How often a resting orb looks at the level feed (seconds): 4 wake-ups a second instead of 60 frames.
    static let pollEvery: TimeInterval = 0.25

    private var quietSince: TimeInterval?

    /// One frame's look at the orb: its overall `level`, whether it is `listening`, and the timeline's clock. True when it has been
    /// quiet and listening for `restAfter`.
    mutating func note(level: Double, listening: Bool, at time: TimeInterval) -> Bool {
        guard listening, level < Self.wakeLevel else {
            quietSince = nil
            return false
        }
        let since = quietSince ?? time
        quietSince = since
        return time - since >= Self.restAfter
    }

    mutating func reset() { quietSince = nil }
}

/// A reference holder for `OrbRestClock`, so the orb can advance it from inside a timeline's content without writing view state
/// (a write during a view update is the host's problem; only the end of the quiet is written, a turn later).
@MainActor
final class OrbRestWatch {
    var clock = OrbRestClock()
}
