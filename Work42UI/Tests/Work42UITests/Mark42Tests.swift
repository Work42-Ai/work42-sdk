import SwiftUI
import Testing
@testable import Work42UI

// WOR-1089: the 42 mark has one source of shapes (`Mark42Geometry`) and one tuned glass look (`Glass42Style.standard`); `Mark42` draws it.
@MainActor
struct Mark42Tests {

    @Test func geometryBoundsAreTheMarksBox() {
        let box = Mark42Geometry.four.boundingBoxOfPath.union(Mark42Geometry.two.boundingBoxOfPath)
        // The box the orb and the spinner lay the mark out in holds the whole mark, and the mark fills it to its edges.
        #expect(Mark42Geometry.bounds.contains(box))
        #expect(abs(box.minX - Mark42Geometry.bounds.minX) <= 1)
        #expect(abs(box.maxX - Mark42Geometry.bounds.maxX) <= 1)
        #expect(abs(box.minY - Mark42Geometry.bounds.minY) <= 1)
        #expect(abs(box.maxY - Mark42Geometry.bounds.maxY) <= 1)
    }

    @Test func theSeamIsWhereTheFourEndsAndTheTwoBegins() {
        #expect(Mark42Geometry.seamX == 135)
        #expect(Mark42Geometry.four.boundingBoxOfPath.maxX == Mark42Geometry.seamX)
        #expect(Mark42Geometry.twoTop.boundingBoxOfPath.minX < Mark42Geometry.seamX)
    }

    @Test func theSampledOutlinesFollowTheExactOnes() {
        for (points, path) in [(Mark42Geometry.fourPoints, Mark42Geometry.four),
                               (Mark42Geometry.twoTopPoints, Mark42Geometry.twoTop),
                               (Mark42Geometry.twoBottomPoints, Mark42Geometry.twoBottom)] {
            let xs = points.map(\.x), ys = points.map(\.y)
            let box = path.boundingBoxOfPath
            #expect(abs(xs.min()! - box.minX) < 0.01)
            #expect(abs(xs.max()! - box.maxX) < 0.01)
            #expect(abs(ys.min()! - box.minY) < 0.01)
            #expect(abs(ys.max()! - box.maxY) < 0.01)
        }
    }

    @Test func orbGlyphTakesItsShapesFromTheGeometry() {
        #expect(OrbGlyph.four == Mark42Geometry.fourPoints)
        #expect(OrbGlyph.twoTop == Mark42Geometry.twoTopPoints)
        #expect(OrbGlyph.twoBottom == Mark42Geometry.twoBottomPoints)
        #expect(OrbGlyph.bounds == Mark42Geometry.bounds)
    }

    @Test func standardStyleIsTheTunedLook() {
        let style = Glass42Style.standard
        #expect(style.solidity == 0.78)
        #expect(style.shine == 0.90)
        #expect(style.depth == 0.50)
        // Clearer through the middle than at the top and the bottom.
        #expect(style.bodyMiddleOpacity < style.bodyEdgeOpacity)
        #expect(abs(style.bodyMiddleOpacity - 0.78 * (1 - 0.45 * 0.50)) < 1e-9)
        #expect(abs(style.glossOpacity - 0.55 * 0.90) < 1e-9)
        #expect(abs(style.edgeOpacity - 0.3 * 0.90) < 1e-9)
    }

    @Test func noShineAndNoDepthIsTodaysFlatFill() {
        let flat = Glass42Style(solidity: 1, shine: 0, depth: 0)
        #expect(flat.bodyEdgeOpacity == 1)
        #expect(flat.bodyMiddleOpacity == 1)
        #expect(flat.glossOpacity == 0)
        #expect(flat.edgeOpacity == 0)
    }

    private func pixels<V: View>(_ view: V, scale: CGFloat = 2) throws -> (data: [UInt8], width: Int, height: Int) {
        let renderer = ImageRenderer(content: view)
        renderer.scale = scale
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(
            data: &data, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return (data, image.width, image.height)
    }

    /// The share of pixels that are not fully transparent.
    private func coverage(_ picture: (data: [UInt8], width: Int, height: Int)) -> Double {
        let drawn = stride(from: 3, to: picture.data.count, by: 4).filter { picture.data[$0] > 8 }.count
        return Double(drawn) / Double(picture.width * picture.height)
    }

    @Test func markDrawsAtTheMinimumSize() throws {
        let picture = try pixels(Mark42().frame(width: 26, height: 14))
        #expect(coverage(picture) > 0.2)
    }

    @Test func markKeepsTheBrandColoursAndMonoTintsBoth() throws {
        let brand = try pixels(Mark42().frame(width: 120, height: 62))
        // The 4 (left) reads warm, the 2 (right) reads cool.
        func averageRedOverBlue(in column: ClosedRange<Double>) -> Double {
            var total = 0.0, count = 0.0
            for y in 0..<brand.height {
                for x in Int(column.lowerBound * Double(brand.width))..<Int(column.upperBound * Double(brand.width)) {
                    let index = (y * brand.width + x) * 4
                    guard brand.data[index + 3] > 200 else { continue }
                    total += Double(brand.data[index]) - Double(brand.data[index + 2])
                    count += 1
                }
            }
            return count > 0 ? total / count : 0
        }
        #expect(averageRedOverBlue(in: 0.10...0.40) > 20)    // the 4: red over blue
        #expect(averageRedOverBlue(in: 0.70...0.95) < -20)   // the 2: blue over red

        let mono = try pixels(Mark42(tint: .green).frame(width: 120, height: 62))
        var greenDominant = 0, opaque = 0
        for index in stride(from: 0, to: mono.data.count, by: 4) where mono.data[index + 3] > 200 {
            opaque += 1
            if mono.data[index + 1] >= mono.data[index] && mono.data[index + 1] >= mono.data[index + 2] { greenDominant += 1 }
        }
        #expect(opaque > 0)
        #expect(Double(greenDominant) / Double(max(opaque, 1)) > 0.9)
    }
}
