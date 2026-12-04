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
    @State private var mixer = WaveMixer()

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
        self.levels = (0..<VoiceBands.bandCount).map { $0 < levels.count ? max(0, min(1, levels[$0])) : 0 }
        self.agent = agent
        self.size = size
    }

    /// How loud the voice is overall: what bends the ink and the band's curve.
    private var level: Double { levels.reduce(0, +) / Double(levels.count) }

    /// Listening and speaking move each ribbon with its own band. Thinking and the unavailable state have no voice to follow.
    private var followsBands: Bool { phase == .listening || phase == .speaking }

    /// The ink: always neutral. The glass's colour lives in the glass, under the ink and the ribbons, not on them.
    private var inkColor: Color { .black }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 60, paused: reduceMotion || phase == .unavailable)) { timeline in
            let time = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate
            let energy = phase == .unavailable ? 0 : phase == .thinking ? 0.3 : level
            ZStack {
                inkFade
                ink(time: time, energy: energy)
                band(time: time, energy: energy)
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
        }
        .saturation(phase == .unavailable ? 0 : 1)
        .accessibilityElement()
        .accessibilityLabel("Voice mode, \(phase.rawValue)")
    }

    // MARK: The curve the ink and the band share

    /// Where the band sits at `progress` (0 to 1 across the lens), as a fraction of the height. It humps up in the middle, and each
    /// `lane` bends a little differently with the voice.
    private func curveY(_ progress: Double, time: Double, energy: Double, lane: Double = 0) -> Double {
        let speed = phase == .thinking ? 0.7 : 1.9
        let envelope = pow(sin(.pi * progress), 1.2)
        let hump = -0.045 * envelope
        // The band tilts slowly, so it is never a symmetric hump.
        let tilt = sin(time * 0.8) * 0.03 * (progress - 0.5) * 2 * envelope
        let bend = sin(progress * .pi * 2 + time * speed + lane * 1.7) * (0.008 + energy * 0.11) * envelope
        return 0.545 + hump + tilt + bend
    }

    private func curve(in canvasSize: CGSize, time: Double, energy: Double, lane: Double = 0, dy: Double = 0) -> Path {
        var path = Path()
        for step in 0...120 {
            let progress = Double(step) / 120
            let point = CGPoint(x: progress * canvasSize.width,
                                y: (curveY(progress, time: time, energy: energy, lane: lane) + dy) * canvasSize.height)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        return path
    }

    // MARK: Layers

    /// Just under the band the ink thins out into the glass, so the lower half keeps the glass's own colour.
    private var inkFade: some View {
        Circle().fill(LinearGradient(stops: [
            .init(color: inkColor.opacity(0.35 * inkStrength), location: 0.50),
            .init(color: inkColor.opacity(0.10 * inkStrength), location: 0.66),
            .init(color: .clear, location: 0.80)
        ], startPoint: .top, endPoint: .bottom))
    }

    /// Above the band: ink, darkest at the top, a little see-through so the glass's colour and the refraction show in it. Its lower
    /// edge is the shared curve.
    private func ink(time: Double, energy: Double) -> some View {
        Canvas { context, canvasSize in
            var area = curve(in: canvasSize, time: time, energy: energy)
            area.addLine(to: CGPoint(x: canvasSize.width, y: -1))
            area.addLine(to: CGPoint(x: 0, y: -1))
            area.closeSubpath()
            context.addFilter(.blur(radius: size * 0.006))
            context.fill(area, with: .linearGradient(
                Gradient(stops: [
                    .init(color: inkColor.opacity(0.72 * inkStrength), location: 0),
                    .init(color: inkColor.opacity(0.58 * inkStrength), location: 0.7),
                    .init(color: inkColor.opacity(0.42 * inkStrength), location: 1)
                ]),
                startPoint: .zero, endPoint: CGPoint(x: 0, y: canvasSize.height * 0.55)))
        }
    }

    /// The band: twelve ribbons of light on the curve, around a white-hot core. The ribbons are always the same twelve; each state
    /// only moves them to new colours and weights, and `mixer` eases every ribbon there from wherever it is, so the motion never
    /// restarts. Drawn in their own colours (normal blending), over the tinted glass, not mixed into it.
    private func band(time: Double, energy: Double) -> some View {
        let targets = WavePalette.targets(for: phase, theme: (themeAccent ?? DT.systemAccent).resolve(in: environment),
                                          agent: agent.resolve(in: environment), environment: environment)
        return Canvas { context, canvasSize in
            mixer.advance(to: time, towards: targets, level: energy, thinking: phase == .thinking,
                          bands: followsBands ? levels : nil, snap: reduceMotion || phase == .unavailable)
            // Faint ones first, so the leading ribbons sit on top.
            for index in WaveMixer.waves.indices.sorted(by: { mixer.weights[$0] < mixer.weights[$1] }) {
                let weight = mixer.weights[index]
                guard weight > 0.01 else { continue }
                let ribbon = ribbon(WaveMixer.waves[index], in: canvasSize, time: mixer.clock, curveTime: time, weight: weight,
                                    level: mixer.bands[index])
                let color = Color(mixer.colors[index])
                context.drawLayer { glow in
                    glow.addFilter(.blur(radius: size * (0.02 + 0.03 * mixer.level)))
                    glow.fill(ribbon.body, with: .color(color.opacity(0.45 * weight)))
                }
                context.fill(ribbon.body, with: .color(color.opacity(0.28 * weight)))
                context.drawLayer { line in
                    line.addFilter(.blur(radius: size * 0.0025))
                    line.stroke(ribbon.front, with: .color(color.opacity(min(1, 0.4 + 0.6 * weight))),
                                lineWidth: size * (0.003 + 0.006 * weight))
                    line.stroke(ribbon.back, with: .color(color.opacity(0.5 * weight)), lineWidth: size * 0.003)
                }
            }
            let core = curve(in: canvasSize, time: time, energy: 0)
            context.drawLayer { glow in
                glow.addFilter(.blur(radius: size * 0.030))
                glow.stroke(core, with: .color(Color(red: 1, green: 0.95, blue: 0.82).opacity(0.55)), lineWidth: size * 0.034)
            }
            context.drawLayer { line in
                line.addFilter(.blur(radius: size * 0.005))
                line.stroke(core, with: .color(.white.opacity(0.9 - 0.4 * mixer.level)), lineWidth: size * 0.010)
            }
        }
    }

    /// One ribbon across the lens: its two edges and the body between them. Along the ribbon, three swells drift side to side; the
    /// ribbon's own band of the voice (`level`) lifts them (up to about a third of the lens) and sets how much they grow and shrink on
    /// their own, so a ribbon with nothing in its band is nearly flat and still. The ribbon twists as a sine travels along it, so its
    /// edges cross and part.
    private func ribbon(_ wave: WaveMixer.Wave, in canvasSize: CGSize, time: Double, curveTime: Double,
                        weight: Double, level: Double) -> (front: Path, back: Path, body: Path) {
        let lift = (0.018 + level * 0.32) * (0.45 + 0.55 * weight)
        let sway = 0.25 + 0.75 * level
        let lobes = wave.lobes.map { lobe in
            let breath = pow(0.5 + 0.5 * sin(time * lobe.breath + lobe.phase * 1.7), 2)
            return (center: 0.5 + 0.36 * sin(time * lobe.drift + lobe.phase),
                    width: lobe.width,
                    height: lift * (1 - 0.7 * sway * (1 - breath)))
        }
        var front: [CGPoint] = [], back: [CGPoint] = []
        for step in 0...120 {
            let progress = Double(step) / 120
            let envelope = pow(sin(.pi * progress), 1.6)
            var height = 0.0
            for lobe in lobes { height += lobe.height * exp(-pow((progress - lobe.center) / lobe.width, 2)) }
            let twist = sin(progress * .pi * 2 * wave.frequency + time * wave.speed + wave.phase)
            let middle = curveY(progress, time: curveTime, energy: 0) + wave.offset
            let x = progress * canvasSize.width
            front.append(CGPoint(x: x, y: (middle - height * envelope * twist) * canvasSize.height))
            back.append(CGPoint(x: x, y: (middle + height * envelope * twist * 0.45) * canvasSize.height))
        }
        var frontPath = Path(), backPath = Path(), body = Path()
        frontPath.addLines(front)
        backPath.addLines(back)
        body.addLines(front)
        body.addLines(back.reversed())
        body.closeSubpath()
        return (frontPath, backPath, body)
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

extension View {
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
    @State private var tintEaser = VoiceOrbTint()

    public init(phase: VoiceOrbPhase, agent: Color, size: CGFloat = 144) {
        self.phase = phase
        self.agent = agent
        self.size = size
    }

    public var body: some View {
        TimelineView(.animation(minimumInterval: 1 / 30, paused: reduceMotion || phase == .unavailable)) { timeline in
            let theme = (themeAccent ?? DT.systemAccent).resolve(in: environment), agentColor = agent.resolve(in: environment)
            let target = VoiceOrbTint.target(for: phase, theme: theme, agent: agentColor, environment: environment)
            let tint = Color(tintEaser.advance(
                to: target, time: timeline.date.timeIntervalSinceReferenceDate, snap: reduceMotion || phase == .unavailable))
            let side = size * 2
            Rectangle().fill(Color.white.opacity(0.001))
                .colorEffect(ShaderLibrary.bundle(.module).sphereSurface(
                    .float2(CGPoint(x: size, y: size)), .float(size / 2), .float(Glass.ior), .float(Glass.reflection),
                    .float(Glass.specular), .float(Glass.caustic), .color(tint), .float(Glass.tintStrength)))
                .frame(width: side, height: side)
                .allowsHitTesting(false)
        }
    }
}

/// The glass: how it bends light, how much it tints, and how it reflects. Fixed, and the same in light and dark. (A file-level type: a
/// generic type cannot hold static stored properties.)
private enum Glass {
    static let ior = 1.3, depth = 1.0, absorption = 0.05, dispersion = 0.015
    static let reflection = 1.0, specular = 1.0, caustic = 0.6, shadow = 0.8, tintStrength = 0.55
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
