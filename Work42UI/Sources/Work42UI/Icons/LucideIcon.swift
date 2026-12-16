// LucideIcon.swift — the one icon vocabulary of the SDK, drawn natively.
//
// Plugins name their icons with Lucide names (`git-pull-request`, `file-text`); the Mac app draws them here and the marketplace
// draws the very same SVG files in the browser (`W42Symbol`), so an icon looks the same everywhere. The SVGs are Lucide's
// (ISC licence, `Resources/lucide/LICENSE`). They are parsed once into SwiftUI paths on a 24-point grid and stroked with the
// current foreground style, so they tint like any symbol and stay vector-sharp at every size.

import SwiftUI

/// A Lucide icon, stroked with the current foreground style. Size it with `.frame`, or with `.font` through `LucideIcon.font`.
public struct LucideIcon: View {
    private let name: String

    public init(_ name: String) {
        self.name = name
    }

    public var body: some View {
        Canvas { context, size in
            guard let drawing = LucideCatalog.drawing(named: name) else { return }
            let scale = min(size.width, size.height) / LucideDrawing.grid
            let dx = (size.width - LucideDrawing.grid * scale) / 2
            let dy = (size.height - LucideDrawing.grid * scale) / 2
            let transform = CGAffineTransform(translationX: dx, y: dy).scaledBy(x: scale, y: scale)
            let style = StrokeStyle(lineWidth: LucideDrawing.strokeWidth * scale, lineCap: .round, lineJoin: .round)
            for path in drawing.paths {
                context.stroke(path.applying(transform), with: .foreground, style: style)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

/// The parsed shapes of one icon, in Lucide's 24 x 24 grid.
public struct LucideDrawing: Sendable {
    public static let grid: CGFloat = 24
    public static let strokeWidth: CGFloat = 2
    public let paths: [Path]
}

/// The bundled Lucide set: which names exist, and their drawings.
public enum LucideCatalog {
    private static var cache: [String: LucideDrawing?] = [:]
    private static var knownNames: Set<String>?

    /// The directory the SVG files are bundled in.
    public static var directory: URL? { Bundle.module.url(forResource: "lucide", withExtension: nil) }

    /// Lucide names are lowercase letters, digits and hyphens (`arrow-up-right`).
    public static func isWellFormed(_ name: String) -> Bool {
        !name.isEmpty && name.count <= 64 && name.range(of: "^[a-z0-9]+(-[a-z0-9]+)*$", options: .regularExpression) != nil
    }

    /// Every icon name in the set.
    public static var names: Set<String> {
        if let knownNames { return knownNames }
        let files = directory.flatMap { try? FileManager.default.contentsOfDirectory(atPath: $0.path) } ?? []
        let found = Set(files.filter { $0.hasSuffix(".svg") }.map { String($0.dropLast(4)) })
        knownNames = found
        return found
    }

    /// Whether the set has an icon of this name.
    public static func contains(_ name: String) -> Bool {
        isWellFormed(name) && names.contains(name)
    }

    /// The drawing of an icon, or nil for a name outside the set.
    public static func drawing(named name: String) -> LucideDrawing? {
        if let hit = cache[name] { return hit }
        var drawing: LucideDrawing?
        if isWellFormed(name),
           let url = directory?.appendingPathComponent("\(name).svg"),
           let svg = try? String(contentsOf: url, encoding: .utf8) {
            drawing = LucideSVG.parse(svg)
        }
        cache[name] = .some(drawing)
        return drawing
    }
}

/// Reads the handful of elements Lucide icons use: path, circle, ellipse, rect, line, polyline and polygon.
enum LucideSVG {
    static func parse(_ svg: String) -> LucideDrawing? {
        var paths: [Path] = []
        let element = try? NSRegularExpression(pattern: "<(path|circle|ellipse|rect|line|polyline|polygon)\\b([^>]*?)/?>", options: [.dotMatchesLineSeparators])
        let attribute = try? NSRegularExpression(pattern: "([a-zA-Z-]+)\\s*=\\s*\"([^\"]*)\"")
        let whole = NSRange(svg.startIndex..., in: svg)
        element?.enumerateMatches(in: svg, range: whole) { match, _, _ in
            guard let match, let tagRange = Range(match.range(at: 1), in: svg), let bodyRange = Range(match.range(at: 2), in: svg) else { return }
            let body = String(svg[bodyRange])
            var attrs: [String: String] = [:]
            attribute?.enumerateMatches(in: body, range: NSRange(body.startIndex..., in: body)) { found, _, _ in
                guard let found, let key = Range(found.range(at: 1), in: body), let value = Range(found.range(at: 2), in: body) else { return }
                attrs[String(body[key])] = String(body[value])
            }
            func number(_ key: String) -> CGFloat { CGFloat(Double(attrs[key] ?? "") ?? 0) }
            switch String(svg[tagRange]) {
            case "path":
                paths.append(SVGPathData.parse(attrs["d"] ?? ""))
            case "circle":
                let r = number("r")
                paths.append(Path(ellipseIn: CGRect(x: number("cx") - r, y: number("cy") - r, width: 2 * r, height: 2 * r)))
            case "ellipse":
                let rx = number("rx"), ry = number("ry")
                paths.append(Path(ellipseIn: CGRect(x: number("cx") - rx, y: number("cy") - ry, width: 2 * rx, height: 2 * ry)))
            case "rect":
                let rect = CGRect(x: number("x"), y: number("y"), width: number("width"), height: number("height"))
                let rx = attrs["rx"].flatMap { Double($0) }.map { CGFloat($0) } ?? attrs["ry"].flatMap { Double($0) }.map { CGFloat($0) } ?? 0
                paths.append(rx > 0 ? Path(roundedRect: rect, cornerRadius: rx) : Path(rect))
            case "line":
                var line = Path()
                line.move(to: CGPoint(x: number("x1"), y: number("y1")))
                line.addLine(to: CGPoint(x: number("x2"), y: number("y2")))
                paths.append(line)
            default:
                let values = (attrs["points"] ?? "").split(whereSeparator: { $0 == " " || $0 == "," || $0 == "\n" }).compactMap { Double($0) }
                var shape = Path()
                for index in stride(from: 0, to: values.count - 1, by: 2) {
                    let point = CGPoint(x: values[index], y: values[index + 1])
                    index == 0 ? shape.move(to: point) : shape.addLine(to: point)
                }
                if String(svg[tagRange]) == "polygon" { shape.closeSubpath() }
                paths.append(shape)
            }
        }
        return paths.isEmpty ? nil : LucideDrawing(paths: paths)
    }
}

/// SVG path data (`d`): M L H V C S Q T A Z, absolute and relative.
enum SVGPathData {
    static func parse(_ d: String) -> Path {
        var scanner = Scanner(d)
        var path = Path()
        var current = CGPoint.zero, start = CGPoint.zero
        var lastCubic: CGPoint?, lastQuad: CGPoint?
        var command: Character = "M"

        while let next = scanner.nextCommand(or: command) {
            command = next
            let relative = command.isLowercase
            let base = relative ? current : .zero
            func point() -> CGPoint? {
                guard let x = scanner.number(), let y = scanner.number() else { return nil }
                return CGPoint(x: base.x + x, y: base.y + y)
            }
            var cubicOut: CGPoint?, quadOut: CGPoint?
            switch Character(command.uppercased()) {
            case "M":
                guard let p = point() else { return path }
                path.move(to: p); current = p; start = p
                command = relative ? "l" : "L"
            case "L":
                guard let p = point() else { return path }
                path.addLine(to: p); current = p
            case "H":
                guard let x = scanner.number() else { return path }
                current = CGPoint(x: relative ? current.x + x : x, y: current.y); path.addLine(to: current)
            case "V":
                guard let y = scanner.number() else { return path }
                current = CGPoint(x: current.x, y: relative ? current.y + y : y); path.addLine(to: current)
            case "C":
                guard let c1 = point(), let c2 = point(), let p = point() else { return path }
                path.addCurve(to: p, control1: c1, control2: c2); current = p; cubicOut = c2
            case "S":
                guard let c2 = point(), let p = point() else { return path }
                let c1 = lastCubic.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                path.addCurve(to: p, control1: c1, control2: c2); current = p; cubicOut = c2
            case "Q":
                guard let c = point(), let p = point() else { return path }
                path.addQuadCurve(to: p, control: c); current = p; quadOut = c
            case "T":
                guard let p = point() else { return path }
                let c = lastQuad.map { CGPoint(x: 2 * current.x - $0.x, y: 2 * current.y - $0.y) } ?? current
                path.addQuadCurve(to: p, control: c); current = p; quadOut = c
            case "A":
                guard let rx = scanner.number(), let ry = scanner.number(), let rotation = scanner.number(),
                      let large = scanner.flag(), let sweep = scanner.flag(), let p = point() else { return path }
                addArc(&path, from: current, to: p, rx: rx, ry: ry, rotation: rotation, large: large, sweep: sweep)
                current = p
            case "Z":
                path.closeSubpath(); current = start
            default:
                return path
            }
            lastCubic = cubicOut
            lastQuad = quadOut
        }
        return path
    }

    /// An SVG elliptical arc as cubic curves (endpoint to centre parameterisation, SVG 1.1 appendix F.6).
    private static func addArc(_ path: inout Path, from p0: CGPoint, to p1: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat, rotation: CGFloat, large: Bool, sweep: Bool) {
        var rx = abs(rxIn), ry = abs(ryIn)
        guard p0 != p1 else { return }
        guard rx > 0, ry > 0 else { path.addLine(to: p1); return }
        let phi = rotation * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosPhi * dx + sinPhi * dy
        let y1 = -sinPhi * dx + cosPhi * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= lambda.squareRoot(); ry *= lambda.squareRoot() }
        let numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1
        let factor = (large == sweep ? -1 : 1) * max(0, numerator / denominator).squareRoot()
        let cxp = factor * rx * y1 / ry
        let cyp = -factor * ry * x1 / rx
        let cx = cosPhi * cxp - sinPhi * cyp + (p0.x + p1.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let length = (ux * ux + uy * uy).squareRoot() * (vx * vx + vy * vy).squareRoot()
            let value = acos(max(-1, min(1, dot / length)))
            return (ux * vy - uy * vx) < 0 ? -value : value
        }
        let theta1 = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var delta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep, delta > 0 { delta -= 2 * .pi }
        if sweep, delta < 0 { delta += 2 * .pi }
        let segments = Int((abs(delta) / (.pi / 2)).rounded(.up))
        let step = delta / CGFloat(max(segments, 1))
        let t = 4 / 3 * tan(step / 4)
        var a = theta1
        for _ in 0..<max(segments, 1) {
            let b = a + step
            func map(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: cx + cosPhi * rx * x - sinPhi * ry * y, y: cy + sinPhi * rx * x + cosPhi * ry * y)
            }
            let c1 = map(cos(a) - t * sin(a), sin(a) + t * cos(a))
            let c2 = map(cos(b) + t * sin(b), sin(b) - t * cos(b))
            path.addCurve(to: map(cos(b), sin(b)), control1: c1, control2: c2)
            a = b
        }
    }

    /// A cursor over path data.
    private struct Scanner {
        private let chars: [Character]
        private var index = 0

        init(_ text: String) { chars = Array(text) }

        private mutating func skipSeparators() {
            while index < chars.count, chars[index] == " " || chars[index] == "," || chars[index] == "\n" || chars[index] == "\t" || chars[index] == "\r" { index += 1 }
        }

        /// The next command letter, or `repeating` when numbers follow directly; nil at the end.
        mutating func nextCommand(or repeating: Character) -> Character? {
            skipSeparators()
            guard index < chars.count else { return nil }
            if chars[index].isLetter, chars[index] != "e", chars[index] != "E" {
                defer { index += 1 }
                return chars[index]
            }
            return repeating
        }

        mutating func number() -> CGFloat? {
            skipSeparators()
            let begin = index
            if index < chars.count, chars[index] == "-" || chars[index] == "+" { index += 1 }
            var seenDot = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber { index += 1 } else if c == ".", !seenDot { seenDot = true; index += 1 } else { break }
            }
            if index < chars.count, chars[index] == "e" || chars[index] == "E" {
                index += 1
                if index < chars.count, chars[index] == "-" || chars[index] == "+" { index += 1 }
                while index < chars.count, chars[index].isNumber { index += 1 }
            }
            guard index > begin, let value = Double(String(chars[begin..<index])) else { index = begin; return nil }
            return CGFloat(value)
        }

        /// An arc flag: a single `0` or `1`, possibly written without a separator.
        mutating func flag() -> Bool? {
            skipSeparators()
            guard index < chars.count, chars[index] == "0" || chars[index] == "1" else { return nil }
            defer { index += 1 }
            return chars[index] == "1"
        }
    }
}
