// Loader42.swift - The animated 42-mark loader.
//
// The brand mark is a racing circuit: a "pencil" paints the 4 limb by
// limb (top bar → diagonal → crossbar → stem → leaning limb), crosses
// the seam on the middle lane into the 2 (middle bar → curl up → top
// bar, with the bottom straight riding along), then a second lap erases
// the color along the exact same route. The cycle is a closed loop —
// the erase ends where the paint begins — so the restart is invisible.
//
// This is a 1:1 port of the approved SVG artifact (`42-circuit-loader`):
// same per-limb pencil paths/widths, same keyTimes and cubic-bezier
// splines. Keep the two in sync if either changes. The glyph outlines are
// `Mark42Geometry`'s (contour-traced from docs/brand/work42-mark.png).
//
// The paint is glass (WOR-1089): the pencils reveal a tinted body with a
// gloss, a specular rim and a cool edge (`Glass42Style`, the same look as
// the still `Mark42`), and the part the pencil hasn't reached yet is a
// faint glass silhouette. The glass is static layers under the pencil
// masks: the motion is exactly what it was with flat fills.
//
// Performance: everything runs as Core Animation keyframe animations on
// CAShapeLayer stroke ends inside mask layers — zero per-frame SwiftUI
// body re-eval, zero TimelineView. Same discipline as ThinkingIndicator
// (see its header for the O(N²) selection-overlay regression story).
//
// Usage:
//
//     Loader42()                          // brand orange/violet
//     Loader42(style: .mono(.white))      // single color (splash, dark HUD)
//     Loader42(style: .mono(DT.cyan))
//         .frame(width: 90, height: 90)   // size via frame; mark keeps aspect
//
// Reduced motion: renders the fully-painted static mark.

import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

// MARK: - Public SwiftUI wrapper

public struct Loader42: View {

    public enum Style: Equatable {
        /// Brand orange 4 + violet 2 (adaptive per appearance). ALWAYS use
        /// this in the app — the loader is a brand mark, not a tinted
        /// control, so it keeps the logo's own colors on every theme.
        case brand
        /// Single color for both glyphs. Reserved for surfaces where brand
        /// colors physically can't work (e.g. printed on a solid brand-
        /// colored fill). Not for general theming.
        case mono(Color)
    }

    /// The mark is illegible below this — the component enforces it.
    public static let minimumSize: CGFloat = 26

    private let style: Style

    public init(style: Style = .brand) {
        self.style = style
    }

    public var body: some View {
        Loader42Representable(style: style)
            .frame(minWidth: Self.minimumSize, minHeight: Self.minimumSize)
    }
}

#if canImport(AppKit)
private struct Loader42Representable: NSViewRepresentable {
    let style: Loader42.Style

    func makeNSView(context: Context) -> Loader42View {
        let view = Loader42View()
        view.style = style
        return view
    }

    func updateNSView(_ view: Loader42View, context: Context) {
        view.style = style
    }
}
#else
private struct Loader42Representable: UIViewRepresentable {
    let style: Loader42.Style

    func makeUIView(context: Context) -> Loader42View {
        let view = Loader42View()
        view.style = style
        return view
    }

    func updateUIView(_ view: Loader42View, context: Context) {
        view.style = style
    }
}
#endif

// MARK: - Layer-backed view

#if canImport(AppKit)
public typealias Loader42BaseView = NSView
#else
public typealias Loader42BaseView = UIView
#endif

public final class Loader42View: Loader42BaseView {

    public var style: Loader42.Style = .brand {
        didSet { if style != oldValue { applyColors() } }
    }

    /// One full cycle: paint lap + erase lap.
    public static let cycleDuration: TimeInterval = 3.4

    // Design space of the traced mark (matches the SVG viewBox).
    private static let designSize: CGFloat = 256

    private let container = CALayer()
    /// The undiscovered circuit: each side's faint glass silhouette.
    private var shadeGlyphs: [GlassGlyphLayers] = []
    /// The painted glass: the 4, and the 2 (its top piece and bottom bar as one glyph).
    private var orangeGlyph: GlassGlyphLayers?
    private var violetGlyph: GlassGlyphLayers?
    private var pencils: [CAShapeLayer] = []

    // MARK: Init

    public override init(frame: CGRect) {
        super.init(frame: frame)
        #if canImport(AppKit)
        wantsLayer = true
        #endif
        buildLayerTree()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        #if canImport(AppKit)
        wantsLayer = true
        #endif
        buildLayerTree()
    }

    // MARK: Geometry (glyph outlines + pencil routes, design coords)

    // The glyph outlines themselves are `Mark42Geometry`'s: the 4 extends 1pt past the seam (x135) so the abutting fills can never show
    // an anti-aliased hairline, and the 2 renders on top of it.

    /// One pencil = one limb of the choreography.
    private struct Pencil {
        let path: CGPath
        let width: CGFloat
        /// Normalized [start, end] of the paint window in the cycle.
        let paint: (Double, Double)
        /// Erase window (mirror of paint at +0.5).
        let erase: (Double, Double)
        /// Timing curve inside both windows.
        let timing: CAMediaTimingFunction
        /// Optional extra clip (design coords) beyond the glyph-side clip.
        let clip: CGRect?
    }

    private static let linearFn = CAMediaTimingFunction(name: .linear)
    /// Violet section curve — the lap easing is cubic-bezier(.2,.7,.6,.82):
    /// a 3.5× launch off the line and a brake that lands at 0.45× — visibly
    /// slowing, NEVER stopping, so the loop reads continuous. The orange
    /// limbs encode the launch via their window sizing (linear inside);
    /// this subdivided curve carries the long brake through the 2.
    private static let violetFn = CAMediaTimingFunction(controlPoints: 0.29, 0.514, 0.645, 0.73)

    private static func line(_ points: [(CGFloat, CGFloat)]) -> CGPath {
        let p = CGMutablePath()
        p.move(to: .init(x: points[0].0, y: points[0].1))
        for pt in points.dropFirst() { p.addLine(to: .init(x: pt.0, y: pt.1)) }
        return p
    }

    /// Orange pencils. Start/end points overshoot past the seam clip so
    /// visible fronts enter and exit at speed (no slow-motion slivers).
    private static func orangePencils() -> [Pencil] {
        // Top bar + diagonal as ONE stroke with a rounded bend — the
        // front rotates smoothly from vertical to 45° through the corner.
        let topAndDiagonal = CGMutablePath()
        topAndDiagonal.move(to: .init(x: 140, y: 77))
        topAndDiagonal.addLine(to: .init(x: 104, y: 77))
        topAndDiagonal.addQuadCurve(to: .init(x: 80.4, y: 87.1), control: .init(x: 90, y: 77))
        topAndDiagonal.addLine(to: .init(x: 16, y: 155))

        return [
            Pencil(path: topAndDiagonal, width: 40,
                   paint: (0, 0.0405), erase: (0.5, 0.5405), timing: linearFn, clip: nil),
            // Crossbar, left → right.
            Pencil(path: line([(7, 153), (126, 153)]), width: 26,
                   paint: (0.0405, 0.0874), erase: (0.5405, 0.5874), timing: linearFn, clip: nil),
            // Stem tip, down.
            Pencil(path: line([(111, 153), (111, 188)]), width: 30,
                   paint: (0.0874, 0.1049), erase: (0.5874, 0.6049), timing: linearFn, clip: nil),
            // Leaning upper limb, up and out toward the seam.
            Pencil(path: line([(100, 142), (122, 96)]), width: 52,
                   paint: (0.1246, 0.1589), erase: (0.6246, 0.6589), timing: linearFn,
                   clip: CGRect(x: 0, y: 96, width: 135, height: 46)),
        ]
    }

    private static func violetPencils() -> [Pencil] {
        // Mid seam → middle bar → curl up → top bar → past the top seam.
        let main = CGMutablePath()
        main.move(to: .init(x: 133, y: 115))
        main.addLine(to: .init(x: 219, y: 115))
        main.addCurve(to: .init(x: 219, y: 77),
                      control1: .init(x: 236, y: 115), control2: .init(x: 236, y: 77))
        main.addLine(to: .init(x: 128, y: 77))

        return [
            Pencil(path: main, width: 46,
                   paint: (0.1589, 0.5), erase: (0.6589, 1.0), timing: violetFn, clip: nil),
            // Bottom straight rides along with the middle-bar sweep.
            Pencil(path: line([(133, 152), (254, 152)]), width: 46,
                   paint: (0.1589, 0.2444), erase: (0.6589, 0.7444), timing: linearFn, clip: nil),
        ]
    }

    // MARK: Layer tree

    /// `NSView.layer` is optional, `UIView.layer` is not; both promote to this.
    private var rootLayer: CALayer? { layer }

    private func buildLayerTree() {
        guard let root = rootLayer else { return }
        // The glyphs are traced in SVG/top-left coordinates. AppKit layers have a bottom-left origin, so they need the
        // flip; a UIView's layer already has its origin at the top-left, and flipping it draws the mark upside down.
        #if canImport(AppKit)
        container.isGeometryFlipped = true
        #endif
        container.bounds = CGRect(x: 0, y: 0, width: Self.designSize, height: Self.designSize)
        root.addSublayer(container)

        // Undiscovered circuit: the exact silhouette as a faint glass shade.
        for path in [Mark42Geometry.four, Mark42Geometry.two] {
            let shade = GlassGlyphLayers(path: path, designSize: Self.designSize)
            container.addSublayer(shade.root)
            shadeGlyphs.append(shade)
        }

        // Painted glass, each side revealed only by its own side's pencils. (A glass glyph clips itself to the glyph with its own
        // mask, so the pencil mask sits on a group around it.)
        let orange = GlassGlyphLayers(path: Mark42Geometry.four, designSize: Self.designSize)
        orangeGlyph = orange
        let orangeGroup = CALayer()
        orangeGroup.frame = container.bounds
        orangeGroup.addSublayer(orange.root)
        orangeGroup.mask = Self.makeMask(
            clip: CGRect(x: 0, y: 0, width: 135, height: 256),
            pencils: Self.orangePencils(), into: &pencils
        )
        container.addSublayer(orangeGroup)

        let violet = GlassGlyphLayers(path: Mark42Geometry.two, designSize: Self.designSize)
        violetGlyph = violet
        let violetGroup = CALayer()
        violetGroup.frame = container.bounds
        violetGroup.addSublayer(violet.root)
        violetGroup.mask = Self.makeMask(
            clip: CGRect(x: 133, y: 0, width: 123, height: 256),
            pencils: Self.violetPencils(), into: &pencils
        )
        container.addSublayer(violetGroup)

        applyColors()
        restartAnimationsIfNeeded()
    }

    /// A mask layer clipped to one side of the seam, holding that side's
    /// pencil strokes. Mask coverage is alpha-based, so opaque strokes
    /// reveal the fill wherever they've painted.
    private static func makeMask(
        clip: CGRect, pencils specs: [Pencil], into registry: inout [CAShapeLayer]
    ) -> CALayer {
        let mask = CALayer()
        mask.frame = clip
        mask.bounds = clip // keep children in glyph coordinates
        mask.masksToBounds = true
        for spec in specs {
            let pencil = CAShapeLayer()
            pencil.path = spec.path
            pencil.lineWidth = spec.width
            pencil.strokeColor = PlatformColor.white.cgColor
            pencil.fillColor = nil
            pencil.lineCap = .butt
            pencil.lineJoin = .round
            pencil.strokeStart = 0
            pencil.strokeEnd = 0
            pencil.frame = CGRect(x: 0, y: 0, width: designSize, height: designSize)
            // Stash the choreography on the layer for animation setup.
            pencil.setValue([spec.paint.0, spec.paint.1, spec.erase.0, spec.erase.1],
                            forKey: "loader42.windows")
            pencil.setValue(spec.timing, forKey: "loader42.timing")
            if let clipRect = spec.clip {
                let wrap = CALayer()
                wrap.frame = clipRect
                wrap.bounds = clipRect
                wrap.masksToBounds = true
                wrap.addSublayer(pencil)
                mask.addSublayer(wrap)
            } else {
                mask.addSublayer(pencil)
            }
            registry.append(pencil)
        }
        return mask
    }

    // MARK: Colors

    /// The unpainted circuit: a faint glass silhouette, tinted with the label colour so it reads on light and dark.
    private static let shadeStyle = Glass42Style(solidity: 0.09, shine: 0.35, depth: 0)

    private func applyColors() {
        var orange = (top: Glass42Style.orange.top.cgColor(), bottom: Glass42Style.orange.bottom.cgColor())
        var violet = (top: Glass42Style.violet.top.cgColor(), bottom: Glass42Style.violet.bottom.cgColor())
        var shade = CGColor(gray: 0.5, alpha: 1)
        // Dynamic colours (the label colour, a caller's mono tint) resolve under the view's own appearance.
        func resolve() {
            #if canImport(AppKit)
            shade = NSColor.labelColor.cgColor
            #else
            shade = UIColor.label.cgColor
            #endif
            if case .mono(let color) = style {
                let mono = PlatformColor(color).cgColor
                orange = (mono, mono)
                violet = (mono, mono)
            }
        }
        #if canImport(AppKit)
        effectiveAppearance.performAsCurrentDrawingAppearance { resolve() }
        #else
        traitCollection.performAsCurrent { resolve() }
        #endif

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        orangeGlyph?.apply(style: .standard, top: orange.top, bottom: orange.bottom)
        violetGlyph?.apply(style: .standard, top: violet.top, bottom: violet.bottom)
        for glyph in shadeGlyphs { glyph.apply(style: Self.shadeStyle, top: shade, bottom: shade) }
        CATransaction.commit()
    }

    private func applyScale() {
        let scale = min(bounds.width, bounds.height) / Self.designSize
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        container.position = CGPoint(x: bounds.midX, y: bounds.midY)
        container.transform = CATransform3DMakeScale(scale, scale, 1)
        // The rim and the edge never draw thinner than a point, however small the mark.
        for glyph in shadeGlyphs + [orangeGlyph, violetGlyph].compactMap({ $0 }) { glyph.setScale(scale) }
        CATransaction.commit()
    }

    private var reduceMotion: Bool {
        #if canImport(AppKit)
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        #else
        UIAccessibility.isReduceMotionEnabled
        #endif
    }

    #if canImport(AppKit)
    public override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    public override func layout() {
        super.layout()
        applyScale()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        restartAnimationsIfNeeded()
    }
    #else
    public override func traitCollectionDidChange(_ previous: UITraitCollection?) {
        super.traitCollectionDidChange(previous)
        applyColors()
    }

    public override func layoutSubviews() {
        super.layoutSubviews()
        applyScale()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        restartAnimationsIfNeeded()
    }
    #endif

    // MARK: Animation

    private func restartAnimationsIfNeeded() {
        guard window != nil else { return }
        if reduceMotion {
            // Static, fully painted mark.
            for pencil in pencils {
                pencil.removeAllAnimations()
                pencil.strokeStart = 0
                pencil.strokeEnd = 1
            }
            return
        }
        // One shared timebase so every limb stays phase-locked.
        let now = container.convertTime(CACurrentMediaTime(), from: nil)
        for pencil in pencils {
            guard
                let windows = pencil.value(forKey: "loader42.windows") as? [Double],
                let timing = pencil.value(forKey: "loader42.timing") as? CAMediaTimingFunction
            else { continue }
            pencil.removeAllAnimations()
            pencil.strokeStart = 0
            pencil.strokeEnd = 0

            // Paint: strokeEnd 0→1 inside the paint window.
            let paint = CAKeyframeAnimation(keyPath: "strokeEnd")
            paint.values = [0, 0, 1, 1]
            paint.keyTimes = [0, NSNumber(value: windows[0]), NSNumber(value: windows[1]), 1]
            paint.timingFunctions = [Self.linearFn, timing, Self.linearFn]
            // Erase: strokeStart 0→1 inside the erase window. Both reset
            // to 0 at the cycle wrap — empty→empty, invisible.
            let erase = CAKeyframeAnimation(keyPath: "strokeStart")
            erase.values = [0, 0, 1, 1]
            erase.keyTimes = [0, NSNumber(value: windows[2]), NSNumber(value: windows[3]), 1]
            erase.timingFunctions = [Self.linearFn, timing, Self.linearFn]

            for (key, anim) in [("loader42.paint", paint), ("loader42.erase", erase)] {
                anim.duration = Self.cycleDuration
                anim.repeatCount = .infinity
                anim.beginTime = now
                anim.isRemovedOnCompletion = false
                pencil.add(anim, forKey: key)
            }
        }
    }
}

// MARK: - One glyph in glass

/// One glyph drawn as glass with Core Animation layers (the look of `Mark42`, from `Glass42Style`): the tinted body, the gloss over the
/// upper half, the specular rim and the cool edge, all clipped to the glyph. Nothing in here animates: the pencil masks around it reveal
/// it, so the spinner stays pure Core Animation.
///
/// Every gradient layer covers the whole design box and takes its own start and end points from the glyph's bounding box, so a gradient
/// and the mask that clips it share one coordinate space.
private final class GlassGlyphLayers {
    /// Everything for this glyph, clipped to the glyph's outline.
    let root = CALayer()
    private let body = CAGradientLayer()
    private let gloss = CAGradientLayer()
    private let rim = CAGradientLayer()
    private let rimStroke = CAShapeLayer()
    private let edge = CAShapeLayer()

    init(path: CGPath, designSize: CGFloat) {
        let bounds = CGRect(x: 0, y: 0, width: designSize, height: designSize)
        let box = path.boundingBoxOfPath
        root.frame = bounds

        let clip = CAShapeLayer()
        clip.frame = bounds
        clip.path = path
        root.mask = clip

        // Unit coordinates of the glyph's box inside the design box (y runs down, as the design coordinates do).
        let top = box.minY / designSize, middle = box.midY / designSize, bottom = box.maxY / designSize
        let left = box.minX / designSize, right = box.maxX / designSize

        // Body: the tint, clearer through the middle.
        body.frame = bounds
        body.startPoint = CGPoint(x: 0.5, y: top)
        body.endPoint = CGPoint(x: 0.5, y: bottom)
        body.locations = [0, NSNumber(value: Glass42Style.bodyMiddleStop), 1]
        root.addSublayer(body)

        // Gloss: white over the upper half, fading to clear at the glyph's mid-height.
        gloss.frame = bounds
        gloss.startPoint = CGPoint(x: 0.5, y: top)
        gloss.endPoint = CGPoint(x: 0.5, y: middle)
        root.addSublayer(gloss)

        // Rim: a stroke of the outline, lit from the top-left, seen through the glyph's clip (so only its inner half shows).
        rim.frame = bounds
        rim.startPoint = CGPoint(x: left, y: top)
        rim.endPoint = CGPoint(x: right, y: bottom)
        rimStroke.frame = bounds
        rimStroke.path = path
        rimStroke.fillColor = nil
        rimStroke.strokeColor = PlatformColor.white.cgColor
        rimStroke.lineJoin = .round
        rimStroke.lineWidth = Glass42Style.rimWidth
        rim.mask = rimStroke
        root.addSublayer(rim)

        // Edge: the faint cool line along the outline.
        edge.frame = bounds
        edge.path = path
        edge.fillColor = nil
        edge.lineJoin = .round
        edge.lineWidth = Glass42Style.edgeWidth
        root.addSublayer(edge)
    }

    /// Colours the stack: `top` and `bottom` are the tint at the glyph's top and bottom (the same colour for a mono mark).
    func apply(style: Glass42Style, top: CGColor, bottom: CGColor) {
        let edgeOpacity = style.bodyEdgeOpacity, middleOpacity = style.bodyMiddleOpacity
        body.colors = [top.copy(alpha: edgeOpacity) ?? top, top.copy(alpha: middleOpacity) ?? top, bottom.copy(alpha: edgeOpacity) ?? bottom]

        let light = Glass42Style.light
        gloss.colors = [light.cgColor(opacity: style.glossOpacity), light.cgColor(opacity: 0)]

        let rimOpacities = style.rimOpacities
        rim.colors = [light.cgColor(opacity: rimOpacities.start), light.cgColor(opacity: rimOpacities.middle),
                      light.cgColor(opacity: rimOpacities.end)]
        rim.locations = [0, 0.5, 1]

        edge.strokeColor = Glass42Style.edge.cgColor(opacity: style.edgeOpacity)
    }

    /// `scale` is points per design unit: a line never draws thinner than one point.
    func setScale(_ scale: CGFloat) {
        guard scale > 0 else { return }
        rimStroke.lineWidth = max(Glass42Style.rimWidth, Glass42Style.minimumLineWidth / scale)
        edge.lineWidth = max(Glass42Style.edgeWidth, Glass42Style.minimumLineWidth / scale)
    }
}
