// VoiceOrbPalette.swift - the voice orb's colours and the motion state that carries them from one state to the next (WOR-793).
//
// Pure: no drawing. `VoiceOrb` draws twelve ribbons of light; this file says what each should be in a state (`WavePalette`), keeps their
// live colours, weights and the voice level between frames so a change never jumps (`WaveMixer`), and eases the glass's tint the same
// way (`VoiceOrbTint`). The orb is part of the design system: it is drawn from `DT` tokens and looks the same in the app, on the iPad and
// in any plugin.

import SwiftUI

/// What the orb is showing.
public enum VoiceOrbPhase: String, CaseIterable, Identifiable, Sendable {
    /// The person is talking: the theme colour leads, the ribbons move with the microphone.
    case listening
    /// The agent is working: only the Work42 colours, at a steady gentle level.
    case thinking
    /// The agent is talking: its colour leads, the ribbons move with its voice.
    case speaking
    /// Voice mode cannot listen (the microphone was refused, say): grey and still.
    case unavailable

    public var id: String { rawValue }
}

/// What each of the twelve ribbons should become in a state: its colour and its weight (0 hidden, 1 leading). Three kinds of colour,
/// each in several shades:
///
/// - Listening: the theme colour leads (six ribbons), the agent follows (four), plus one faint highlight of each.
/// - Speaking: the same ribbons, roles swapped: the agent leads, the theme follows.
/// - Thinking: only the Work42 colours, the blue, purple and orange of the app icon and the 42 animation, four shades each.
enum WavePalette {
    struct Target { var color: Color.Resolved; var weight: Double }

    static func targets(for phase: VoiceOrbPhase, theme: Color.Resolved, agent: Color.Resolved,
                        environment: EnvironmentValues) -> [Target] {
        let leadShades = [0.0, 0.35, -0.25, 0.55, -0.4, 0.15], leadWeights = [1.0, 0.95, 0.9, 0.8, 0.75, 0.7]
        let followShades = [0.0, 0.3, -0.2, 0.5], followWeights = [0.6, 0.55, 0.5, 0.45]
        func roles(lead: Color.Resolved, follow: Color.Resolved) -> [Target] {
            zip(leadShades, leadWeights).map { Target(color: shade(lead, $0), weight: $1) }
                + zip(followShades, followWeights).map { Target(color: shade(follow, $0), weight: $1) }
                + [Target(color: shade(lead, 0.7), weight: 0.35), Target(color: shade(follow, 0.6), weight: 0.3)]
        }
        switch phase {
        case .listening: return roles(lead: theme, follow: agent)
        case .speaking: return roles(lead: agent, follow: theme)
        case .thinking:
            let brand = [DT.cyan, DT.magentaMid, DT.orange].map { $0.resolve(in: environment) }
            let shades = [0.0, 0.35, -0.3, 0.55], weights = [0.85, 0.75, 0.65, 0.5]
            return (0..<WaveMixer.waves.count).map { index in
                Target(color: shade(brand[index % 3], shades[index / 3]), weight: weights[index / 3])
            }
        case .unavailable:
            let grey = Color(white: 0.6).resolve(in: environment)
            return Array(repeating: Target(color: grey, weight: 0.25), count: WaveMixer.waves.count)
        }
    }

    /// A lighter (toward white, `amount` > 0) or deeper (toward black, < 0) shade of `color`.
    nonisolated static func shade(_ color: Color.Resolved, _ amount: Double) -> Color.Resolved {
        let toward: Float = amount > 0 ? 1 : 0
        let t = Float(abs(amount))
        return Color.Resolved(red: color.red + (toward - color.red) * t, green: color.green + (toward - color.green) * t,
                              blue: color.blue + (toward - color.blue) * t, opacity: 1)
    }
}

/// The twelve ribbons' live state between frames. Every frame it eases each ribbon's colour and weight toward the state's targets,
/// and smooths the voice level (quick to rise, slower to fall), so a state change or a pause never jumps. A class, so the render
/// closure can carry it from frame to frame without redrawing the view.
final class WaveMixer {
    /// One swell along a ribbon: how fast it drifts side to side, how fast it grows and shrinks, how wide it is, where it starts.
    struct Lobe { let drift: Double; let breath: Double; let width: Double; let phase: Double }
    /// One ribbon: how many twists it has across the lens, how fast they travel (and which way), where it starts, how far above or
    /// below the curve it sits, and its three swells.
    struct Wave { let frequency: Double; let speed: Double; let phase: Double; let offset: Double; let lobes: [Lobe] }

    /// The same twelve ribbons in every state, each with its own fixed character (a seeded spread, so it never changes run to run).
    static let waves: [Wave] = {
        var seed: UInt64 = 0x42_793
        func random(_ range: ClosedRange<Double>) -> Double {
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return range.lowerBound + Double(seed >> 11) / Double(1 << 53) * (range.upperBound - range.lowerBound)
        }
        return (0..<12).map { index in
            Wave(frequency: random(0.7...1.8), speed: (index.isMultiple(of: 2) ? 1 : -1) * random(1.6...3.4),
                 phase: random(0...(2 * .pi)), offset: random(-0.012...0.012),
                 lobes: (0..<3).map { _ in
                     Lobe(drift: random(0.25...0.9), breath: random(1.2...3.2), width: random(0.09...0.2), phase: random(0...(2 * .pi)))
                 })
        }
    }()

    private(set) var colors: [Color.Resolved] = Array(repeating: Color.Resolved(red: 1, green: 1, blue: 1, opacity: 1), count: 12)
    private(set) var weights: [Double] = Array(repeating: 0, count: 12)
    private(set) var level: Double = 0
    /// Each ribbon's own level: its band of the voice while listening or speaking, else the overall level on every ribbon.
    private(set) var bands: [Double] = Array(repeating: 0, count: 12)
    /// Where the ribbons are heading while they follow the voice: the band levels, eased (`followSeconds`), before the breathing is added.
    private var followed: [Double] = Array(repeating: 0, count: 12)
    /// The ribbons' own time: it runs slower while thinking, and eases between speeds instead of jumping.
    private(set) var clock: Double = 0
    private var rate: Double = 1
    private var lastTime: Double?

    /// Seconds a ribbon takes to follow its band most of the way (an exponential ease, the value Yan approved in `VoiceOrbLab`). Slow
    /// enough that speech after a pause grows into the ribbons instead of jumping into them.
    static let followSeconds = 0.173
    /// How much of each ribbon is a slow breathing motion that is always there while listening or speaking. None: a ribbon with
    /// nothing in its band is still (the orb as it was before WOR-1073; the option stays for the lab).
    static let breathingFloor = 0.0

    /// Moves the state to `time`. `snap` goes straight to the targets (Reduce Motion, and the unavailable state, where the clock stops).
    ///
    /// `bands` are the voice's twelve band levels (`VoiceBands`): each ribbon follows its own, eased over `followSeconds`, with a little
    /// breathing (`breathingFloor`) added. Without them every ribbon takes the overall `level`, smoothed as always (thinking).
    func advance(
        to time: Double, towards targets: [WavePalette.Target], level target: Double, thinking: Bool, bands: [Double]? = nil,
        snap: Bool = false
    ) {
        let dt = min(0.1, max(0, time - (lastTime ?? time)))
        let first = lastTime == nil || snap
        lastTime = time

        rate += ((thinking ? 0.45 : 1) - rate) * (1 - exp(-dt / 0.6))
        clock += dt * rate

        let rise = 1 - exp(-dt / 0.05), fall = 1 - exp(-dt / 0.28)
        level += (target - level) * (snap ? 1 : target > level ? rise : fall)
        if let follow = bands {
            let ease = snap ? 1 : 1 - exp(-dt / Self.followSeconds)
            let floor = Self.breathingFloor
            for index in self.bands.indices {
                followed[index] += ((index < follow.count ? follow[index] : 0) - followed[index]) * ease
                // Reduce Motion and the unavailable state have no clock to breathe with: the level is shown as it is.
                let breathing = snap ? 0 : floor * (0.55 + 0.45 * sin(clock * 1.4 + Double(index) * 0.9))
                self.bands[index] = snap ? followed[index] : breathing + (1 - floor) * followed[index]
            }
        } else {
            for index in self.bands.indices {
                self.bands[index] = level
                followed[index] = level
            }
        }

        let ease = first ? 1 : Float(1 - exp(-dt / 0.45))
        for index in colors.indices {
            let to = targets[index].color, from = colors[index]
            colors[index] = Color.Resolved(red: from.red + (to.red - from.red) * ease,
                                           green: from.green + (to.green - from.green) * ease,
                                           blue: from.blue + (to.blue - from.blue) * ease, opacity: 1)
            weights[index] += (targets[index].weight - weights[index]) * Double(ease)
        }
    }
}

/// The glass's colour in each state, eased the same way (about 0.45 s), so it never switches at once. A class, like `WaveMixer`.
final class VoiceOrbTint {
    private var current: Color.Resolved?
    private var lastTime: Double?

    /// The glass's colour in a state: the theme's while listening, the agent's while speaking, none while thinking (white filters
    /// nothing, so the glass is plain and clear), grey when unavailable.
    static func target(for phase: VoiceOrbPhase, theme: Color.Resolved, agent: Color.Resolved, environment: EnvironmentValues)
        -> Color.Resolved
    {
        switch phase {
        case .listening: theme
        case .speaking: agent
        case .thinking: Color.white.resolve(in: environment)
        case .unavailable: Color(white: 0.5).resolve(in: environment)
        }
    }

    func advance(to target: Color.Resolved, time: Double, snap: Bool = false) -> Color.Resolved {
        guard let from = current, let last = lastTime, !snap else {
            current = target
            lastTime = time
            return target
        }
        let dt = min(0.1, max(0, time - last))
        lastTime = time
        let t = Float(1 - exp(-dt / 0.45))
        var next = Color.Resolved(red: from.red + (target.red - from.red) * t, green: from.green + (target.green - from.green) * t,
                                  blue: from.blue + (target.blue - from.blue) * t, opacity: 1)
        // The ease only ever approaches the target; within a fiftieth of an 8-bit step it is there (so the clock can stop).
        if Self.distance(next, target) < 0.0004 { next = target }
        current = next
        return next
    }

    /// The tint has reached `target` (and stays, until the target changes).
    func isSettled(at target: Color.Resolved) -> Bool {
        guard let current else { return false }
        return Self.distance(current, target) == 0
    }

    private static func distance(_ a: Color.Resolved, _ b: Color.Resolved) -> Float {
        max(abs(a.red - b.red), abs(a.green - b.green), abs(a.blue - b.blue))
    }
}
