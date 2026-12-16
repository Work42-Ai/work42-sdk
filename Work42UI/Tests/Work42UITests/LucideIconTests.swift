import Foundation
import SwiftUI
import Testing
@testable import Work42UI

@MainActor
@Suite("LucideIcon")
struct LucideIconTests {
    @Test("the bundled set has every icon and its licence")
    func bundledSet() throws {
        #expect(LucideCatalog.names.count > 2000)
        let directory = try #require(LucideCatalog.directory)
        #expect(FileManager.default.fileExists(atPath: directory.appendingPathComponent("LICENSE").path))
        #expect(LucideCatalog.contains("git-pull-request"))
        #expect(!LucideCatalog.contains("arrow.triangle.pull"))
        #expect(!LucideCatalog.contains("../etc/passwd"))
    }

    @Test("names are lowercase kebab-case")
    func wellFormed() {
        #expect(LucideCatalog.isWellFormed("arrow-up-right"))
        #expect(LucideCatalog.isWellFormed("test-tubes"))
        #expect(!LucideCatalog.isWellFormed("Arrow"))
        #expect(!LucideCatalog.isWellFormed("doc.text"))
        #expect(!LucideCatalog.isWellFormed(""))
    }

    @Test("every bundled icon parses into shapes that stay inside the 24-point grid")
    func everyIconParses() throws {
        var failures: [String] = []
        for name in LucideCatalog.names.sorted() {
            guard let drawing = LucideCatalog.drawing(named: name) else { failures.append("\(name): no drawing"); continue }
            for path in drawing.paths {
                let box = path.boundingRect
                if box.minX < -1 || box.minY < -1 || box.maxX > 25 || box.maxY > 25 || box.isNull {
                    failures.append("\(name): \(box)")
                }
            }
        }
        #expect(failures.isEmpty, "\(failures.prefix(10))")
    }

    @Test("arcs and relative commands land where the SVG says")
    func pathData() {
        // A circle drawn as two arcs: radius 5 around (12, 12).
        let circle = SVGPathData.parse("M7 12a5 5 0 1 0 10 0a5 5 0 1 0-10 0")
        let box = circle.boundingRect
        #expect(abs(box.minX - 7) < 0.01 && abs(box.maxX - 17) < 0.01)
        #expect(abs(box.minY - 7) < 0.01 && abs(box.maxY - 17) < 0.01)
        let square = SVGPathData.parse("M2 2h4v4H2z")
        #expect(square.boundingRect == CGRect(x: 2, y: 2, width: 4, height: 4))
    }
}
