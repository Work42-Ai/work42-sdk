// OrbMorph.swift - the orb's thinking state as the 42, and the moves into and out of it (WOR-1079).
//
// Thinking is the brand's 42: the orb's waves gather into the 42's empty border (the logo's four loops, cut into the orb's twelve
// ribbons), the brand colour paints on the way the spinner paints it while the strings are still settling, and the colour then loops
// (paint, hold, erase) while the agent thinks. Leaving thinking finishes the colour lap first (a little faster), the corners round and
// the strings are cut and let go into the waves. Every move arrives at rest and the layering is the orb's own throughout, so a hand-over
// from one move to the next cannot be seen.
//
// `OrbMorphMachine` is the state machine (main actor, advanced once a frame); `VoiceOrbMorph` is the copy of its state a frame carries
// to the renderer.

import SwiftUI

/// What the morph looks like at one moment: the plain values the renderer needs.
nonisolated struct VoiceOrbMorph: Sendable, Equatable {
    /// 0 to 1: the strings' own progress. Out (`gathering` false) 0 is the closed 42 and 1 the waves; in (`gathering` true) 0 is the waves
    /// and 1 the closed 42.
    var unspool = 1.0
    var gathering = false
    /// How round the 42's corners are, 0 (the exact logo) to 1.
    var soften = 1.0
    /// The colour's paint lap and erase lap, 0 to 1 each (the spinner's).
    var paintLap = 1.0
    var eraseLap = 1.0
    /// How much the closed 42 floats, 0 (at rest) to 1, and the clock of its drift in seconds. It floats like the idle waves while the
    /// agent thinks, easing in as the strings close and out before they let go.
    var float = 0.0
    var floatClock = 0.0

    /// The 42's drift, a slow movement of the whole mark about the middle of the ball: a drift, a slight turn and a slight swell, each on
    /// its own period so it never repeats exactly. The identity at rest.
    func floatTransform(in canvas: CGSize) -> CGAffineTransform {
        guard float > 0.0001 else { return .identity }
        let c = floatClock, e = float, size = canvas.width
        let dx = e * size * 0.016 * (sin(c * 0.62) + 0.4 * sin(c * 1.13 + 1))
        let dy = e * size * 0.020 * (sin(c * 0.81 + 0.7) + 0.35 * sin(c * 1.37))
        let turn = e * 0.035 * sin(c * 0.47 + 2), grow = 1 + e * 0.018 * sin(c * 0.55 + 4)
        let mid = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        return CGAffineTransform(translationX: -mid.x, y: -mid.y)
            .concatenating(CGAffineTransform(scaleX: grow, y: grow))
            .concatenating(CGAffineTransform(rotationAngle: turn))
            .concatenating(CGAffineTransform(translationX: mid.x + dx, y: mid.y + dy))
    }

    /// How much of the orb is back, 0 (the 42) to 1 (the waves).
    var waveAmount: Double { gathering ? 1 - unspool : unspool }

    /// How much of the orb's bright core line shows: it comes back with the strings. (The ink dome and the glass never change.)
    var inkAmount: Double {
        let t = min(1, max(0, (waveAmount - 0.05) / 0.95))
        return t * t * (3 - 2 * t)
    }
}

enum OrbMorphTarget {
    case listening, speaking, thinking
}

@MainActor
final class OrbMorphMachine {
    enum Phase { case waves, entering, thinking, finishing, releasing }

    // Timing, seconds (as validated in the lab).
    static let colourSeconds = 1.7
    static let softenSeconds = 0.7
    static let releaseSeconds = 2.8
    /// How long before the strings finish closing the colour starts painting.
    static let overlapSeconds = 2.0
    static let holdPainted = 0.7
    static let holdEmpty = 0.35
    /// How much faster the colour lap finishes when thinking ends.
    static let exitSpeed = 2.4

    private(set) var phase = Phase.waves
    private(set) var state = VoiceOrbMorph()
    /// Whether the waves are the agent's (speaking) rather than the person's (listening): picks their colours.
    private(set) var waveSpeaking = false

    private var last: Double?
    private var clock = 0.0
    private var lapClock = 0.0

    private static let enterSeconds = max(releaseSeconds, releaseSeconds - overlapSeconds + colourSeconds)
    private static let lapLength = colourSeconds + holdPainted + colourSeconds + holdEmpty

    /// Zero speed and zero acceleration at both ends (smootherstep): a move arrives at rest.
    private static func curve(_ v: Double) -> Double {
        let t = min(1, max(0, v))
        return t * t * t * (t * (t * 6 - 15) + 10)
    }

    /// The colour laps ease in and out with a cubic, so each rests at both ends (the lab's choice: it suits the soft, organic 42).
    private static func lapCurve(_ v: Double) -> Double {
        let x = min(1, max(0, v))
        return x < 0.5 ? 4 * x * x * x : 1 - pow(-2 * x + 2, 3) / 2
    }

    private var floatEffect = 0.0
    private var floatClock = 0.0

    /// The morph to draw, or nil when the orb is just its waves.
    var snapshot: VoiceOrbMorph? {
        guard phase != .waves else { return nil }
        var morph = state
        morph.float = floatEffect
        morph.floatClock = floatClock
        return morph
    }

    func advance(to time: Double, requested: OrbMorphTarget) {
        let dt = min(0.1, max(0, time - (last ?? time)))
        last = time
        if requested != .thinking { waveSpeaking = requested == .speaking }
        guard dt > 0 || phase == .waves else { return }
        floatClock += dt
        if phase == .thinking {
            floatEffect = min(1, floatEffect + dt / 0.8)
        } else if phase != .entering {
            floatEffect = max(0, floatEffect - dt / 0.5)
        }
        switch phase {
        case .waves:
            state = VoiceOrbMorph()
            if requested == .thinking { phase = .entering; clock = 0 }
        case .entering:
            clock += dt
            let g = min(1, max(0, clock / Self.releaseSeconds))
            let s = min(1, max(0, (clock - (Self.releaseSeconds - Self.softenSeconds)) / Self.softenSeconds))
            state = VoiceOrbMorph(unspool: Self.curve(g), gathering: true, soften: 1 - Self.curve(s),
                                  paintLap: Self.lapCurve((clock - (Self.releaseSeconds - Self.overlapSeconds)) / Self.colourSeconds), eraseLap: 0)
            floatEffect = Self.curve((g - 0.7) / 0.3)
            if clock >= Self.enterSeconds {
                phase = .thinking
                lapClock = Self.colourSeconds
            }
        case .thinking:
            lapClock += dt
            applyLoop(soften: 0)
            if requested != .thinking { phase = .finishing }
        case .finishing:
            // The colour lap is finished (a little faster) along the same route. The painted hold is skipped, the corners start rounding
            // as the erase passes halfway and the strings are let go before it has quite finished: each step runs into the next.
            let inLap = lapClock.truncatingRemainder(dividingBy: Self.lapLength)
            if inLap >= Self.colourSeconds && inLap < Self.colourSeconds + Self.holdPainted {
                lapClock += Self.colourSeconds + Self.holdPainted - inLap
            }
            lapClock += dt * Self.exitSpeed
            applyLoop(soften: state.soften)
            state.soften = Self.step(state.soften, towards: state.eraseLap >= 0.5 ? 1 : 0, dt: dt)
            if state.eraseLap >= 0.8 { phase = .releasing; clock = 0 }
        case .releasing:
            clock += dt
            let erase = min(1, state.eraseLap + dt * Self.exitSpeed / Self.colourSeconds)
            let soften = Self.step(state.soften, towards: 1, dt: dt)
            state = VoiceOrbMorph(unspool: Self.curve(clock / Self.releaseSeconds), gathering: false, soften: soften, paintLap: 1,
                                  eraseLap: erase)
            if clock >= Self.releaseSeconds { phase = .waves; state = VoiceOrbMorph() }
        }
    }

    /// One lap of the thinking loop: paint, hold the colour, erase, hold the empty 42.
    private func applyLoop(soften: Double) {
        let c = lapClock.truncatingRemainder(dividingBy: Self.lapLength)
        let paintEnd = Self.colourSeconds, holdEnd = paintEnd + Self.holdPainted, eraseEnd = holdEnd + Self.colourSeconds
        var paint = 1.0, erase = 0.0
        if c < paintEnd {
            paint = Self.lapCurve(c / Self.colourSeconds)
        } else if c < holdEnd {
            paint = 1
        } else if c < eraseEnd {
            erase = Self.lapCurve((c - holdEnd) / Self.colourSeconds)
        } else {
            erase = 1
        }
        state = VoiceOrbMorph(unspool: 0, gathering: false, soften: soften, paintLap: paint, eraseLap: erase)
    }

    private static func step(_ value: Double, towards target: Double, dt: Double) -> Double {
        let amount = dt / max(0.05, softenSeconds)
        return value + min(amount, max(-amount, target - value))
    }
}
