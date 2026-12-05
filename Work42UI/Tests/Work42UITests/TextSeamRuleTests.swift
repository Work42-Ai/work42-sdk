// TextSeamRuleTests.swift — no text surface reaches comments, dictation or shared highlights except through the seam (WOR-936 G).
//
// A source scan of Work42UI and Work42PluginKit: outside `TextCommentSeam.swift` and the files of the three objects themselves, no
// source may name `AnnotationRegistry.shared`, `SharedSelectionHub.shared`, `SharedSelectionTextSurface(`, `SharedSelectionWebSurface(`
// or `\.pendingComments`. A surface that does would work in Work42 and silently lose its comments in an extension. The failure names
// the file and the line.

import Foundation
import Testing

enum SDKSources {
    /// The work42-sdk checkout this test file is in.
    static let root = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// The sources of the two packages plugins see.
    static let directories = ["Work42UI/Sources", "Work42PluginKit/Sources"]

    /// Every Swift source file, with its path relative to the checkout.
    static func files() throws -> [(path: String, text: String)] {
        var out: [(String, String)] = []
        for directory in directories {
            let base = root.appendingPathComponent(directory)
            guard let walker = FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in walker where url.pathExtension == "swift" {
                let path = String(url.path.dropFirst(root.path.count + 1))
                out.append((path, try String(contentsOf: url, encoding: .utf8)))
            }
        }
        return out.sorted { $0.0 < $1.0 }
    }

    /// `text` without its comments: whole comment lines go, and the rest of a line after ` //`.
    static func code(_ text: String) -> [String] {
        text.components(separatedBy: "\n").map { line in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("//") || trimmed.hasPrefix("*") || trimmed.hasPrefix("/*") { return "" }
            if let range = line.range(of: " // ") { return String(line[..<range.lowerBound]) }
            return line
        }
    }
}

enum TextSeamRule {
    static let forbidden = [
        "AnnotationRegistry.shared", "SharedSelectionHub.shared", "SharedSelectionTextSurface(", "SharedSelectionWebSurface(",
        "\\.pendingComments",
    ]
    static let allowed: Set<String> = [
        "TextCommentSeam.swift", "AnnotationSurface.swift", "SharedSelections.swift", "PendingCommentsStore.swift",
    ]

    /// Offering Dictate or Comment for a selection on iPadOS (WOR-1004, AC65): the seam's `editMenuActions()` builds the menu over the
    /// selection it published, so a surface that shows these items has published what they act on. Only the files that draw the items
    /// (the menu's definition, the web view's menu hook the seam's handlers go through) and the prose's legacy `onComment` path may
    /// name them.
    static let menuForbidden = ["Work42CommentMenu", "\\.dictateComment"]
    static let menuAllowed: Set<String> = [
        "Work42CommentCapsule.swift", "Work42WebView.swift", "Work42SelectableMarkdown.swift",
    ]

    /// `path:line: what` for each use of a forbidden name in `text`; none for an allowed file.
    static func violations(path: String, text: String) -> [String] {
        let file = (path as NSString).lastPathComponent
        guard !allowed.contains(file) else { return [] }
        var out: [String] = []
        for (index, line) in SDKSources.code(text).enumerated() {
            for name in forbidden where line.contains(name) {
                out.append("\(path):\(index + 1): \(name) — reach it through TextCommentSeam")
            }
            guard !menuAllowed.contains(file) else { continue }
            for name in menuForbidden where line.contains(name) {
                out.append("\(path):\(index + 1): \(name) — Dictate and Comment are TextCommentSeam.editMenuActions()")
            }
        }
        return out
    }
}

@Suite("Text surfaces reach comments only through the seam (WOR-936 G)")
struct TextSeamRuleTests {

    @Test("no source outside the seam reaches the registry, the hub, the shared surfaces or the store")
    func noSurfaceBypassesTheSeam() throws {
        let files = try SDKSources.files()
        #expect(files.count > 100, "the scan found the sources")
        let violations = files.flatMap { TextSeamRule.violations(path: $0.path, text: $0.text) }
        #expect(violations.isEmpty, "\(violations.joined(separator: "\n"))")
    }

    @Test("a violation is caught and names its file and line; comments and the allowed files are not")
    func theRuleBites() {
        let bad = "import SwiftUI\nstruct NewSurface: View {\n    @Environment(\\.pendingComments) var store\n}\n"
        #expect(TextSeamRule.violations(path: "Work42UI/Sources/Work42UI/NewSurface.swift", text: bad)
            == ["Work42UI/Sources/Work42UI/NewSurface.swift:3: \\.pendingComments — reach it through TextCommentSeam"])
        let dictation = "func f() { AnnotationRegistry.shared.present(s, in: nil) }"
        #expect(TextSeamRule.violations(path: "Work42PluginKit/Sources/Work42PluginKit/X.swift", text: dictation).count == 1)
        let commented = "// AnnotationRegistry.shared is reached through the seam\nlet a = 1 // SharedSelectionHub.shared\n"
        #expect(TextSeamRule.violations(path: "Work42UI/Sources/Work42UI/Y.swift", text: commented).isEmpty)
        #expect(TextSeamRule.violations(path: "Work42UI/Sources/Work42UI/Components/TextCommentSeam.swift", text: dictation).isEmpty)
        // A surface that builds the iPad's Dictate/Comment menu itself, or reads the microphone, is caught (AC65).
        let menu = "func m() {\n    let a = Work42CommentMenu.dictateAction { }\n}\n"
        #expect(TextSeamRule.violations(path: "Work42UI/Sources/Work42UI/Z.swift", text: menu)
            == ["Work42UI/Sources/Work42UI/Z.swift:2: Work42CommentMenu — Dictate and Comment are TextCommentSeam.editMenuActions()"])
        let microphone = "struct V: View { @Environment(\\.dictateComment) var d }"
        #expect(TextSeamRule.violations(path: "Work42UI/Sources/Work42UI/Z.swift", text: microphone).count == 1)
        #expect(TextSeamRule.violations(path: "Work42UI/Sources/Work42UI/WebSection/Work42WebView.swift", text: menu).isEmpty)
    }
}
