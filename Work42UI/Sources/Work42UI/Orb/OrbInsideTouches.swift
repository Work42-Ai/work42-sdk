// OrbInsideTouches.swift - what makes the thinking 42 sit inside the orb's glass ball instead of on it (WOR-1089).
//
// The 42 is painted as glass (`Glass42Style`); these touches, tuned by Yan in the orb playground, give it depth: it bends toward the
// ball's rim like it does through a glass sphere, casts a soft shadow on the ink behind it, catches the orb's warm bottom light, turns
// slowly, and splits red and blue at its edges. Each is 0 (off) to 1 and fades with the 42 (see `VoiceOrbMorph.waveAmount`): the
// listening and speaking waves are drawn exactly as they were.

import Foundation

nonisolated struct OrbInsideTouches: Sendable, Equatable {
    /// How much the 42 bends toward the rim (the `insideSphere` shader's sampling pull).
    var bend: Double
    /// A soft contact shadow under the 42, on the ink and glass behind it.
    var shadow: Double
    /// The orb's warm bottom light on the 42's lower edges.
    var light: Double
    /// A slow tilt of the whole 42 inside the ball.
    var tilt: Double
    /// A red/blue split at the 42's edges, strongest near the rim.
    var dispersion: Double

    /// The tuned values.
    static let standard = OrbInsideTouches(bend: 0.39, shadow: 0.60, light: 0.60, tilt: 0.60, dispersion: 0.30)
    /// No touches: the glass 42 flat on the ink.
    static let none = OrbInsideTouches(bend: 0, shadow: 0, light: 0, tilt: 0, dispersion: 0)
}
