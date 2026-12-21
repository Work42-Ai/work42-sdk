// VoiceOrb.swift - the voice avatar, part of the design system (WOR-793).
//
// A glass ball floating over the chat. What is behind it is refracted by `VoiceOrbLens.metal`; inside it a neutral black ink dome sits
// above a band of twelve ribbons of light around a white core, both on one curve the voice bends; on top the glass's surface draws its
// reflection, highlight and rim light. Approved as a running prototype (the `voice-orb-locked` artifact); the values here are the
// prototype's.
//
// Colours by state (`WavePalette`): listening, the theme accent leads and the agent follows; speaking, the agent leads and the theme
// follows; thinking, only the Work42 blue, purple and orange. The glass is tinted the same way (`VoiceOrbTint`). Everything eases
// between states from wherever it is.

import SwiftUI

/// The ink and the ribbons: what is inside the glass ball, drawn in their own colours over the tinted glass (not mixed into it).
///
/// A ribbon's colour and weight, and the level, ease between states in `WaveMixer`, so the motion never restarts. Under Reduce Motion
/// the orb is still, coloured by state.
public struct VoiceOrb: View {
    var phase: VoiceOrbPhase
    /// One level for each ribbon (`VoiceBands.bandCount`), 0 to 1.
    var levels: [Double]
    var agent: Color
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @Environment(\.voiceOrbInkStrength) private var inkStrength
    @Environment(\.voiceOrbThemeAccent) private var themeAccent
    @Environment(\.voiceOrbPaused) private var paused
    @Environment(\.voiceOrbLevelFeed) private var feed
    @State private var mixer = WaveMixer()
    /// The thinking 42 and the moves into and out of it.
    @State private var morph = OrbMorphMachine()
    /// Listening in silence for `OrbRestClock.restAfter`: the timeline stops and the orb keeps its last frame (WOR-1082).
    @State private var rest = OrbRestWatch()
    @State private var resting = false

    /// - Parameters:
    ///   - phase: what the orb shows.
    ///   - level: how loud the voice is, 0 to 1: the person's while listening, the agent's while speaking. Every ribbon follows it.
    ///   - agent: the agent's colour.
    ///   - size: the ball's diameter.
    public init(phase: VoiceOrbPhase, level: Double, agent: Color, size: CGFloat = 144) {
        self.init(phase: phase, levels: Array(repeating: level, count: VoiceBands.bandCount), agent: agent, size: size)
    }

    /// - Parameters:
    ///   - phase: what the orb shows.
    ///   - levels: how loud each band of the voice is, 0 to 1, lowest band first (`VoiceBands.levels(at:)`): ribbon 1 follows the
    ///     first, ribbon 12 the last. Fewer than twelve are padded with 0, more are cut.
    ///   - agent: the agent's colour.
    ///   - size: the ball's diameter.
    public init(phase: VoiceOrbPhase, levels: [Double], agent: Color, size: CGFloat = 144) {
        self.phase = phase
        self.levels = Self.normalised(levels)
        self.agent = agent
        self.size = size
    }

    /// Pads with 0, cuts and clamps a feed's levels the way the initializer does.
    static func normalised(_ levels: [Double]) -> [Double] {
        (0..<VoiceBands.bandCount).map { $0 < levels.count ? max(0, min(1, levels[$0])) : 0 }
    }

    /// How loud the voice is as a whole, which bends the ink and lights the glow and the core: the average of the bands.
    static func overallLevel(of levels: [Double]) -> Double { levels.isEmpty ? 0 : levels.reduce(0, +) / Double(levels.count) }

    /// Listening and speaking move each ribbon with its own band. Thinking and the unavailable state have no voice to follow.
    private var followsBands: Bool { phase == .listening || phase == .speaking }

    public var body: some View {
        // Resolved when the inputs change, not on every frame.
        let theme = (themeAccent ?? DT.systemAccent).resolve(in: environment), agentColor = agent.resolve(in: environment)
        let targets = WavePalette.targets(for: phase, theme: theme, agent: agentColor, environment: environment)
        // The thinking 42 moves between the waves and the logo, so the ribbons' colours are always a wave state's (never the thinking
        // palette's): listening's or speaking's, whichever it comes from or goes to.
        let listeningTargets = WavePalette.targets(for: .listening, theme: theme, agent: agentColor, environment: environment)
        let speakingTargets = WavePalette.targets(for: .speaking, theme: theme, agent: agentColor, environment: environment)
        // Reduce Motion and the unavailable state keep their own look (no morph).
        let morphs = !reduceMotion && phase != .unavailable
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || phase == .unavailable || paused || resting)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            // A host that feeds the levels is read here, once a frame, so the levels never go through observed state.
            let levels = feed.map { Self.normalised($0.read()) } ?? self.levels
            let level = Self.overallLevel(of: levels)
            let _ = noteRest(level: level, at: time)
            if morphs {
                let wanted: OrbMorphTarget = phase == .thinking ? .thinking : phase == .speaking ? .speaking : .listening
                let _ = morph.advance(to: time, requested: wanted)
                let _ = mixer.advance(to: time, towards: morph.waveSpeaking ? speakingTargets : listeningTargets, level: level,
                                      thinking: false, bands: levels, snap: false)
                VoiceOrbFrameView(frame: VoiceOrbFrame(
                    time: time, energy: level, thinking: false, clock: mixer.clock, level: mixer.level,
                    weights: mixer.weights, colors: mixer.colors, bands: mixer.bands, size: size,
                    // The ink dome and the glass under it stay exactly as they are through the whole move: only the strings and the core
                    // line change.
                    inkStrength: inkStrength, waves: WaveMixer.waves, morph: morph.snapshot))
            } else {
                let energy = phase == .unavailable ? 0 : phase == .thinking ? 0.3 : level
                // The state is advanced here, on the main thread; the canvases only draw the copy.
                let _ = mixer.advance(to: time, towards: targets, level: energy, thinking: phase == .thinking,
                                      bands: followsBands ? levels : nil, snap: reduceMotion || phase == .unavailable)
                VoiceOrbFrameView(frame: VoiceOrbFrame(
                    time: time, energy: energy, thinking: phase == .thinking, clock: mixer.clock, level: mixer.level,
                    weights: mixer.weights, colors: mixer.colors, bands: mixer.bands, size: size, inkStrength: inkStrength,
                    waves: WaveMixer.waves, morph: nil))
            }
        }
        .saturation(phase == .unavailable ? 0 : 1)
        // A resting orb draws nothing: only this watcher runs, four times a second, and ends the rest when the voice is heard.
        .background { if resting { restWatcher } }
        .onChange(of: phase) { _, _ in wake() }
        .onChange(of: levels) { _, new in if Self.overallLevel(of: new) >= OrbRestClock.wakeLevel { wake() } }
        .accessibilityElement()
        .accessibilityLabel("Voice mode, \(phase.rawValue)")
    }

    /// One frame's look at the quiet: when it has lasted `OrbRestClock.restAfter` the timeline stops. The state is written a turn
    /// later (never inside the frame that read it).
    private func noteRest(level: Double, at time: TimeInterval) {
        guard !resting, rest.clock.note(level: level, listening: phase == .listening, at: time) else { return }
        DispatchQueue.main.async { resting = true }
    }

    /// The voice is heard, or the phase changed: the orb draws again from the next frame.
    private func wake() {
        rest.clock.reset()
        if resting { resting = false }
    }

    /// Reads the level feed while the orb rests.
    private var restWatcher: some View {
        TimelineView(.periodic(from: .now, by: OrbRestClock.pollEvery)) { _ in
            let heard = feed.map { Self.overallLevel(of: Self.normalised($0.read())) >= OrbRestClock.wakeLevel } ?? false
            let _ = heard ? DispatchQueue.main.async { wake() } : ()
            Color.clear
        }
    }
}

private struct VoiceOrbInkStrengthKey: EnvironmentKey {
    static let defaultValue: Double = 1
}

extension EnvironmentValues {
    /// How much of the ink darkens the ball's upper half, 0 (none) to 1 (as designed). An environment value, not an init parameter,
    /// so the orb's public initializers stay as they are.
    var voiceOrbInkStrength: Double {
        get { self[VoiceOrbInkStrengthKey.self] }
        set { self[VoiceOrbInkStrengthKey.self] = newValue }
    }
}

private struct VoiceOrbThemeAccentKey: EnvironmentKey {
    static let defaultValue: Color? = nil
}

extension EnvironmentValues {
    /// The theme's colour the orb uses (listening), when the host has already resolved it. Nil: `DT.systemAccent` in this view's
    /// environment. An environment value, so the orb's public initializers stay as they are.
    var voiceOrbThemeAccent: Color? {
        get { self[VoiceOrbThemeAccentKey.self] }
        set { self[VoiceOrbThemeAccentKey.self] = newValue }
    }
}

/// Where the orb reads the voice's levels, once a frame, when its host does not pass them as a value: a value written into observed
/// state redraws the host's whole view for every change, and a feed does not.
@MainActor
public final class VoiceOrbLevelFeed {
    let read: () -> [Double]

    /// - Parameter read: the band levels now, 0 to 1, lowest band first (`VoiceBands.levels(at:)`); called once a frame on the main thread.
    public init(_ read: @escaping () -> [Double]) { self.read = read }
}

private struct VoiceOrbPausedKey: EnvironmentKey {
    static let defaultValue = false
}

private struct VoiceOrbLevelFeedKey: EnvironmentKey {
    static let defaultValue: VoiceOrbLevelFeed? = nil
}

extension EnvironmentValues {
    /// The host says the orb is out of sight (its window is hidden or covered): nothing animates until it is false again.
    var voiceOrbPaused: Bool {
        get { self[VoiceOrbPausedKey.self] }
        set { self[VoiceOrbPausedKey.self] = newValue }
    }

    var voiceOrbLevelFeed: VoiceOrbLevelFeed? {
        get { self[VoiceOrbLevelFeedKey.self] }
        set { self[VoiceOrbLevelFeedKey.self] = newValue }
    }
}

extension View {
    /// Stops the orb's animation while `paused` (its window is hidden or covered). The orb keeps its last frame and goes on from it.
    public func voiceOrbPaused(_ paused: Bool) -> some View {
        environment(\.voiceOrbPaused, paused)
    }

    /// Makes `VoiceOrb` read its levels from `feed` once a frame instead of from the levels it was given.
    public func voiceOrbLevelFeed(_ feed: VoiceOrbLevelFeed?) -> some View {
        environment(\.voiceOrbLevelFeed, feed)
    }

    /// Scales the ink on `VoiceOrb`: lower it where the glass under the ball is see-through and the ink would hide what is behind.
    public func voiceOrbInkStrength(_ strength: Double) -> some View {
        environment(\.voiceOrbInkStrength, max(0, min(1, strength)))
    }

    /// Gives the orb the theme colour to use, already resolved in the right theme (a window that draws another Mac's theme resolves
    /// it in that Mac's scope). Without it the orb reads `DT.systemAccent` from its own environment.
    public func voiceOrbThemeAccent(_ color: Color?) -> some View {
        environment(\.voiceOrbThemeAccent, color)
    }
}

/// The glass's surface alone: the rim reflection, soft highlight and caustic, tinted by the state, over whatever glass is under it. It
/// reads nothing behind it, so it sits on any ball (the lens, or the system's glass). The view is a square twice the ball's size, the
/// ball at its centre, like `VoiceOrbView`.
public struct VoiceOrbSurface: View {
    var phase: VoiceOrbPhase
    var agent: Color
    var size: CGFloat
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @Environment(\.voiceOrbThemeAccent) private var themeAccent
    @Environment(\.voiceOrbPaused) private var paused
    @State private var tintEaser = VoiceOrbTint()
    /// The tint has reached its target: the surface's picture no longer changes, so the timeline stops until the target moves.
    @State private var settled = false

    public init(phase: VoiceOrbPhase, agent: Color, size: CGFloat = 144) {
        self.phase = phase
        self.agent = agent
        self.size = size
    }

    public var body: some View {
        let theme = (themeAccent ?? DT.systemAccent).resolve(in: environment), agentColor = agent.resolve(in: environment)
        let target = VoiceOrbTint.target(for: phase, theme: theme, agent: agentColor, environment: environment)
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || phase == .unavailable || paused || settled)) { timeline in
            let tint = Color(tintEaser.advance(
                to: target, time: timeline.date.timeIntervalSinceReferenceDate, snap: reduceMotion || phase == .unavailable))
            let _ = settleIfDone(at: target)
            let side = size * 2
            Rectangle().fill(Color.white.opacity(0.001))
                .colorEffect(ShaderLibrary.bundle(.module).sphereSurface(
                    .float2(CGPoint(x: size, y: size)), .float(size / 2), .float(Glass.ior), .float(Glass.reflection),
                    .float(Glass.specular), .float(Glass.caustic), .color(tint), .float(Glass.tintStrength)))
                .frame(width: side, height: side)
                .allowsHitTesting(false)
        }
        .onChange(of: target) { settled = false }
    }

    /// Stops the clock once the tint has reached `target`; changed state is written after the frame, not during it.
    private func settleIfDone(at target: Color.Resolved) {
        guard !settled, tintEaser.isSettled(at: target) else { return }
        DispatchQueue.main.async { settled = true }
    }
}

/// The glass: how it bends light, how much it tints, and how it reflects. Fixed, and the same in light and dark. (A file-level type: a
/// generic type cannot hold static stored properties.)
private enum Glass {
    static let ior = 1.3, depth = 1.0, absorption = 0.05, dispersion = 0.015
    static let reflection = 1.0, specular = 1.0, caustic = 0.6, shadow = 0.8, tintStrength = 0.25
}

/// The whole orb: the glass ball refracting `backdrop`, the ink and ribbons inside it, and the glass's surface over them.
///
/// The view is a square twice the ball's size, the ball at its centre: `backdrop` is the content behind the ball and one radius around
/// it on every side, drawn to fill that square. Everything outside the ball is clear except its faint contact shadow, so the view can
/// float over the real content (a panel over a chat) without drawing a copy of it, unless `showsBackdropOutside` is true.
///
/// The backdrop is flattened into one image before the lens reads it: a layer effect samples only what SwiftUI has drawn into the
/// layer, so a backdrop drawn by AppKit views, or by the window itself, must come in as an `Image`.
public struct VoiceOrbView<Backdrop: View>: View {
    var phase: VoiceOrbPhase
    var levels: [Double]
    var agent: Color
    var size: CGFloat
    var showsBackdropOutside: Bool
    let backdrop: Backdrop
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.self) private var environment
    @Environment(\.voiceOrbThemeAccent) private var themeAccent
    @State private var tintEaser = VoiceOrbTint()

    /// - Parameters:
    ///   - phase: what the orb shows.
    ///   - level: how loud the voice is, 0 to 1: the person's while listening, the agent's while speaking.
    ///   - agent: the agent's colour.
    ///   - size: the ball's diameter; the view is twice as wide and tall.
    ///   - showsBackdropOutside: draws the backdrop around the ball too (a preview), instead of leaving it clear.
    ///   - backdrop: what is behind the ball and one radius around it.
    public init(
        phase: VoiceOrbPhase, level: Double, agent: Color, size: CGFloat = 144, showsBackdropOutside: Bool = false,
        @ViewBuilder backdrop: () -> Backdrop
    ) {
        self.init(
            phase: phase, levels: Array(repeating: level, count: VoiceBands.bandCount), agent: agent, size: size,
            showsBackdropOutside: showsBackdropOutside, backdrop: backdrop)
    }

    /// - Parameters:
    ///   - levels: how loud each band of the voice is, 0 to 1, lowest first (`VoiceBands.levels(at:)`): each ribbon follows one.
    ///   - phase, agent, size, showsBackdropOutside, backdrop: as above.
    public init(
        phase: VoiceOrbPhase, levels: [Double], agent: Color, size: CGFloat = 144, showsBackdropOutside: Bool = false,
        @ViewBuilder backdrop: () -> Backdrop
    ) {
        self.phase = phase
        self.levels = levels
        self.agent = agent
        self.size = size
        self.showsBackdropOutside = showsBackdropOutside
        self.backdrop = backdrop()
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || phase == .unavailable)) { timeline in
            // The glass's colour eases to each state's, like the ribbons, instead of switching.
            let theme = (themeAccent ?? DT.systemAccent).resolve(in: environment), agentColor = agent.resolve(in: environment)
            let target = VoiceOrbTint.target(for: phase, theme: theme, agent: agentColor, environment: environment)
            let tint = Color(tintEaser.advance(
                to: target, time: timeline.date.timeIntervalSinceReferenceDate, snap: reduceMotion || phase == .unavailable))
            let side = size * 2
            let center = CGPoint(x: size, y: size)
            ZStack {
                // What is behind the ball, bent by it and tinted by the glass.
                backdrop
                    .frame(width: side, height: side)
                    .drawingGroup()
                    .layerEffect(ShaderLibrary.bundle(.module).sphereLens(
                        .float2(center), .float(size / 2), .float(Glass.ior), .float(Glass.depth), .float(Glass.absorption),
                        .float(Glass.dispersion), .float(Glass.shadow), .color(tint), .float(Glass.tintStrength),
                        .float(showsBackdropOutside ? 1 : 0)),
                        maxSampleOffset: CGSize(width: side, height: side))

                VoiceOrb(phase: phase, levels: levels, agent: agent, size: size)

                // The glass's surface, over what is inside the ball. Not quite clear, so every pixel reaches the shader.
                Rectangle().fill(Color.white.opacity(0.001))
                    .colorEffect(ShaderLibrary.bundle(.module).sphereSurface(
                        .float2(center), .float(size / 2), .float(Glass.ior), .float(Glass.reflection), .float(Glass.specular),
                        .float(Glass.caustic), .color(tint), .float(Glass.tintStrength)))
                    .allowsHitTesting(false)
            }
            .frame(width: side, height: side)
        }
    }
}

// MARK: - Previews

#if DEBUG

/// A stand-in chat, drawn with plain SwiftUI so the lens has something to bend: a page colour, two bubbles, a reply and a composer.
private struct OrbSampleChat: View {
    let dark: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            Rectangle().fill(dark ? Color(white: 0.11) : Color(white: 0.97))
            VStack(alignment: .leading, spacing: 14) {
                bubble("why does this rebuild the model every single time")
                Text("Because each take makes a fresh transcriber, and preparing it allocates the model again. For voice mode we keep one alive for the whole session.")
                    .font(.system(size: 15)).foregroundStyle(dark ? .white : .black).frame(maxWidth: 520, alignment: .leading)
                bubble("and does the iPad do the same")
            }
            .padding(.horizontal, 28).padding(.bottom, 96)
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack {
                Text("Message Claude about WOR-793…").foregroundStyle(.secondary)
                Spacer()
            }
            .padding(.horizontal, 16).frame(height: 64)
            .background(dark ? Color(white: 0.16) : .white, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .padding(.horizontal, 24).padding(.bottom, 20)
        }
    }

    private func bubble(_ text: String) -> some View {
        Text(text).font(.system(size: 15)).foregroundStyle(DT.accentForeground)
            .padding(.horizontal, 12).padding(.vertical, 10)
            .background(Color.orange.opacity(0.15), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .frame(maxWidth: .infinity, alignment: .trailing)
    }
}

/// The orb over the sample chat, at the same place the chat has under it, with a speech-like level (syllables inside phrases).
private struct OrbPreviewStage: View {
    let phase: VoiceOrbPhase
    let agent: AgentIdentity
    let dark: Bool

    var body: some View {
        let stage = CGSize(width: 640, height: 420)
        let ball: CGFloat = 144
        let center = CGPoint(x: stage.width / 2, y: stage.height - 120)
        ZStack(alignment: .topLeading) {
            OrbSampleChat(dark: dark).frame(width: stage.width, height: stage.height)
            TimelineView(.animation) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                VoiceOrbView(phase: phase, level: Self.level(t), agent: agent.color.swiftUI, size: ball) {
                    // The same chat, shifted so each point lines up with the chat behind the ball.
                    OrbSampleChat(dark: dark)
                        .frame(width: stage.width, height: stage.height)
                        .offset(x: ball - center.x, y: ball - center.y)
                        .frame(width: ball * 2, height: ball * 2, alignment: .topLeading)
                        .clipped()
                }
                .position(x: center.x, y: center.y)
            }
        }
        .frame(width: stage.width, height: stage.height)
        .preferredColorScheme(dark ? .dark : .light)
    }

    private static func level(_ t: Double) -> Double {
        let syllable = pow(max(0, sin(t * 8.3)), 0.7) * (0.55 + 0.45 * sin(t * 2.3 + sin(t * 0.9)))
        let phrase = min(1, max(0, (sin(t * 0.8) + 0.25 * sin(t * 2.9) + 0.7) / 0.25))
        return min(1, 0.08 + 0.85 * syllable * phrase)
    }
}

#Preview("Listening · Claude · dark") { OrbPreviewStage(phase: .listening, agent: SupportedAgents.claude, dark: true) }
#Preview("Listening · Codex · light") { OrbPreviewStage(phase: .listening, agent: SupportedAgents.codex, dark: false) }
#Preview("Speaking · Claude · dark") { OrbPreviewStage(phase: .speaking, agent: SupportedAgents.claude, dark: true) }
#Preview("Speaking · Codex · light") { OrbPreviewStage(phase: .speaking, agent: SupportedAgents.codex, dark: false) }
#Preview("Thinking · Claude · dark") { OrbPreviewStage(phase: .thinking, agent: SupportedAgents.claude, dark: true) }
#Preview("Thinking · Codex · light") { OrbPreviewStage(phase: .thinking, agent: SupportedAgents.codex, dark: false) }
#Preview("Unavailable · Claude · dark") { OrbPreviewStage(phase: .unavailable, agent: SupportedAgents.claude, dark: true) }
#Preview("Unavailable · Claude · light") { OrbPreviewStage(phase: .unavailable, agent: SupportedAgents.claude, dark: false) }

#endif
