// Mark42.swift - the glass 42, still (WOR-1089).
//
// For every place the brand mark sits without moving: the comment capsule, the iPad sign-in, the Mac launch's last frame, the dictation
// pill's Home capability. The spinner (`Loader42`) draws the same look with Core Animation layers.
//
// Usage:
//
//     Mark42()                                 // the glass 42 in the brand's orange and violet
//         .frame(width: 96)                    // size via frame; the mark keeps its aspect
//     Mark42(tint: .white)                     // the same glass in one tint (mono)

import SwiftUI

public struct Mark42: View {
    private let style: Glass42Style
    private let tint: Color?

    /// - Parameters:
    ///   - style: the glass look; `Glass42Style.standard` unless a surface needs another.
    ///   - tint: draws both glyphs in this one colour (the mono variant); nil keeps the brand's orange 4 and violet 2.
    public init(style: Glass42Style = .standard, tint: Color? = nil) {
        self.style = style
        self.tint = tint
    }

    public var body: some View {
        Canvas { context, size in
            Mark42Renderer.draw(&context, size: size, style: style, tint: tint)
        }
        .aspectRatio(Mark42Geometry.bounds.width / Mark42Geometry.bounds.height, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The drawing, nonisolated so a canvas may run it on any thread. `Mark42` uses `draw`; a surface that paints the glass itself (the
/// Mac launch's colour bloom, the voice orb's pencils) clips a context to its own shape and calls `glass`.
public nonisolated enum Mark42Renderer {
    /// The whole mark, aspect-fit and centred in `size`.
    public static func draw(_ context: inout GraphicsContext, size: CGSize, style: Glass42Style, tint: Color?) {
        let box = Mark42Geometry.bounds
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(size.width / box.width, size.height / box.height)
        // Design space to canvas: aspect-fit, centred.
        let toCanvas = CGAffineTransform(a: scale, b: 0, c: 0, d: scale,
                                         tx: size.width / 2 - box.midX * scale, ty: size.height / 2 - box.midY * scale)

        let four = Mark42Geometry.fourShape.applying(toCanvas)
        let two = Mark42Geometry.twoShape.applying(toCanvas)
        glass(&context, glyph: four, scale: scale, style: style,
              top: tint ?? Glass42Style.orange.top.color(), bottom: tint ?? Glass42Style.orange.bottom.color())
        glass(&context, glyph: two, scale: scale, style: style,
              top: tint ?? Glass42Style.violet.top.color(), bottom: tint ?? Glass42Style.violet.bottom.color())
    }

    /// One glyph: the tinted body, the gloss, the specular rim and the cool edge. `warmLight` (0 to 1) adds the voice orb's warm bottom
    /// light on the glyph's lower half; the still mark leaves it at 0. `glyph` is in canvas points and `scale` is points per design unit.
    public static func glass(_ context: inout GraphicsContext, glyph: Path, scale: CGFloat, style: Glass42Style, top: Color, bottom: Color,
                             warmLight: Double = 0) {
        let box = glyph.boundingRect
        let light = Glass42Style.light
        let rim = style.rimOpacities

        // Body: the tint, clearer through the middle.
        context.fill(glyph, with: .linearGradient(Gradient(stops: [
            .init(color: top.opacity(style.bodyEdgeOpacity), location: 0),
            .init(color: top.opacity(style.bodyMiddleOpacity), location: Glass42Style.bodyMiddleStop),
            .init(color: bottom.opacity(style.bodyEdgeOpacity), location: 1),
        ]), startPoint: CGPoint(x: 0, y: box.minY), endPoint: CGPoint(x: 0, y: box.maxY)))

        guard style.shine > 0.001 else { return }
        context.drawLayer { inner in
            inner.clip(to: glyph)
            // Gloss over the upper half.
            inner.fill(glyph, with: .linearGradient(
                Gradient(colors: [light.color(opacity: style.glossOpacity), light.color(opacity: 0)]),
                startPoint: CGPoint(x: 0, y: box.minY), endPoint: CGPoint(x: 0, y: box.midY)))
            // Specular rim, bright at the top-left like the app icon's light.
            inner.drawLayer { rimLayer in
                rimLayer.addFilter(.blur(radius: max(0.4, Glass42Style.rimBlur * scale)))
                rimLayer.stroke(glyph, with: .linearGradient(
                    Gradient(colors: [light.color(opacity: rim.start), light.color(opacity: rim.middle), light.color(opacity: rim.end)]),
                    startPoint: CGPoint(x: box.minX, y: box.minY), endPoint: CGPoint(x: box.maxX, y: box.maxY)),
                    lineWidth: max(Glass42Style.minimumLineWidth, Glass42Style.rimWidth * scale))
            }
            // The faint cool edge.
            inner.stroke(glyph, with: .color(Glass42Style.edge.color(opacity: style.edgeOpacity)),
                         lineWidth: max(Glass42Style.minimumLineWidth, Glass42Style.edgeWidth * scale))
            // The orb's warm light catches the lower edges.
            if warmLight > 0.001 {
                inner.fill(glyph, with: .linearGradient(
                    Gradient(colors: [Glass42Style.warmLight.color(opacity: 0), Glass42Style.warmLight.color(opacity: 0.5 * warmLight)]),
                    startPoint: CGPoint(x: 0, y: box.midY), endPoint: CGPoint(x: 0, y: box.maxY)))
            }
        }
    }
}

#if DEBUG

#Preview("Mark42 · light") {
    VStack(spacing: 24) {
        Mark42().frame(width: 26)
        Mark42().frame(width: 48)
        Mark42().frame(width: 120)
    }
    .padding(32)
    .background(Color(white: 0.96))
    .preferredColorScheme(.light)
}

#Preview("Mark42 · dark") {
    VStack(spacing: 24) {
        Mark42().frame(width: 26)
        Mark42().frame(width: 48)
        Mark42().frame(width: 120)
    }
    .padding(32)
    .background(Color(white: 0.11))
    .preferredColorScheme(.dark)
}

#endif
