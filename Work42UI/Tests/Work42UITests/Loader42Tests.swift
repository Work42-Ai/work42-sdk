#if canImport(AppKit)
import AppKit
import SwiftUI
import Testing
@testable import Work42UI

// WOR-1089: the spinner's fills are glass (a tinted body, gloss, rim and edge under the pencil masks), and the part no pencil has
// reached yet is a faint glass silhouette. The pencil animations only start in a window, so a loader that was never shown draws just the
// silhouette: that is what these tests look at.
@MainActor
struct Loader42Tests {

    /// The loader's layer tree drawn into a bitmap: the summed alpha and the colour range it covers.
    private func render(_ view: Loader42View, side: CGFloat) throws -> (alpha: Int, drawn: Int, width: Int, height: Int) {
        view.frame = CGRect(x: 0, y: 0, width: side, height: side)
        view.layout()
        let scale = 2
        let pixels = Int(side) * scale
        var data = [UInt8](repeating: 0, count: pixels * pixels * 4)
        let context = try #require(CGContext(
            data: &data, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: pixels * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        let layer = try #require(view.layer)
        layer.render(in: context)
        var alpha = 0, drawn = 0
        for index in stride(from: 3, to: data.count, by: 4) where data[index] > 4 {
            alpha += Int(data[index])
            drawn += 1
        }
        return (alpha, drawn, pixels, pixels)
    }

    @Test func anUnpaintedLoaderShowsAFaintGlassSilhouette() throws {
        let picture = try render(Loader42View(), side: 96)
        // The silhouette covers the mark (not nothing) ...
        #expect(Double(picture.drawn) / Double(picture.width * picture.height) > 0.2)
        // ... and it is faint: the average alpha over what it covers stays low (the flat 14% shade it replaces was ~36 of 255).
        #expect(Double(picture.alpha) / Double(max(picture.drawn, 1)) < 90)
    }

    @Test func aMonoLoaderDrawsTheSameSilhouetteAndSwitchingStyleDoesNotBreakIt() throws {
        let view = Loader42View()
        let brand = try render(view, side: 96)
        view.style = .mono(.white)
        let mono = try render(view, side: 96)
        view.style = .brand
        let brandAgain = try render(view, side: 96)
        #expect(mono.drawn == brand.drawn)
        #expect(brandAgain.drawn == brand.drawn)
    }

    @Test func theSmallestLoaderStillDraws() throws {
        let picture = try render(Loader42View(), side: Loader42.minimumSize)
        #expect(picture.drawn > 0)
    }
}
#endif
