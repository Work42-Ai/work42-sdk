// Work42MarkdownText.swift - The markdown view plugins and the app render
// prose with, so MarkdownUI never appears in Work42UI's public interface.
//
// MarkdownUI is an `internal import` of this module: plugin binaries link
// only Work42-owned types, and MarkdownUI can be upgraded without breaking
// plugins built against an earlier SDK. The app's chat needs two extras a
// plugin has no use for (a pre-parsed document cache and the body-size /
// local-image options); they live behind `@_spi(Work42Host)`, which is
// printed only to the private module interface the app ships no copy of.

internal import MarkdownUI
import SwiftUI
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// The markdown themes Work42 ships. Both render identically today; `.flow42`
/// is the pre-redesign name kept for the app's existing call sites.
public enum Work42MarkdownTheme: Sendable {
    case work42
    case flow42
}

extension Work42MarkdownTheme {
    fileprivate var markdownUITheme: MarkdownUI.Theme {
        switch self {
        case .work42: .work42
        case .flow42: .flow42
        }
    }
}

/// A markdown document parsed once, so a lazily rebuilt row does not re-run the
/// cmark parse each time its body builds. Host-app only.
@_spi(Work42Host)
public struct Work42ParsedMarkdown: @unchecked Sendable {
    fileprivate let content: MarkdownContent

    public init(_ markdown: String) {
        content = MarkdownContent(markdown)
    }
}

/// Renders markdown with the Work42 theme. The text is selectable and commentable (SDK 3.9.0): a selection gets the 42 capsule, a
/// comment in the session's strip, dictation-to-comment and, in a shared widget, the others' highlights. With a `commentKey` the
/// comment is anchored to the selected source lines and the lines with comments are marked; without, it is a comment on the widget.
/// Links stay clickable.
///
///     Work42MarkdownText(report)                       // plugin default
///     Work42MarkdownText(report, theme: .flow42)
///     Work42MarkdownText(report, commentKey: "qa/report")
public struct Work42MarkdownText: View {
    private enum Source {
        /// The plugin form: selectable prose through the text seam (WOR-936 G).
        case selectable(SelectableMarkdownSource)
        case parsed(MarkdownContent)
    }

    private let source: Source
    private let theme: Work42MarkdownTheme
    private let bodyFontSize: CGFloat?
    private let resolvesLocalFileImages: Bool

    public init(_ markdown: String, theme: Work42MarkdownTheme = .work42) {
        self.init(markdown, theme: theme, commentKey: nil)
    }

    /// - Parameter commentKey: a stable, session-scoped key for what is being commented on (`"qa/report"`): comments are anchored to
    ///   the selected lines and kept apart from any other text's. Nil: a selection comments on the widget.
    public init(_ markdown: String, theme: Work42MarkdownTheme = .work42, commentKey: String? = nil) {
        self.source = .selectable(SelectableMarkdownSource(text: markdown, commentKey: commentKey))
        self.theme = theme
        self.bodyFontSize = nil
        self.resolvesLocalFileImages = false
    }

    /// Host-app form: a pre-parsed document, an optional body size (also forces
    /// primary-colour body text) and `file://` image resolution.
    @_spi(Work42Host)
    public init(
        parsed: Work42ParsedMarkdown,
        theme: Work42MarkdownTheme,
        bodyFontSize: CGFloat? = nil,
        resolvesLocalFileImages: Bool = false
    ) {
        self.source = .parsed(parsed.content)
        self.theme = theme
        self.bodyFontSize = bodyFontSize
        self.resolvesLocalFileImages = resolvesLocalFileImages
    }

    @ViewBuilder
    private var base: some View {
        switch source {
        case .selectable(let document): Markdown(document.text).markdownTheme(theme.markdownUITheme)
        case .parsed(let content): Markdown(content).markdownTheme(theme.markdownUITheme)
        }
    }

    public var body: some View {
        switch source {
        case .selectable(let document):
            #if canImport(AppKit)
            SelectableMarkdownText(document: document, theme: theme)
            #else
            // iPadOS shows no plugin widget of its own: plain selection, as the host's own markdown there.
            base.textSelection(.enabled)
            #endif
        case .parsed:
            hostBody
        }
    }

    @ViewBuilder
    private var hostBody: some View {
        if let size = bodyFontSize {
            if resolvesLocalFileImages {
                base
                    .markdownImageProvider(LocalFileImageProvider())
                    .markdownTextStyle {
                        FontSize(size)
                        ForegroundColor(.primary)
                    }
            } else {
                base.markdownTextStyle {
                    FontSize(size)
                    ForegroundColor(.primary)
                }
            }
        } else if resolvesLocalFileImages {
            base.markdownImageProvider(LocalFileImageProvider())
        } else {
            base
        }
    }
}

// MARK: - Selectable

/// What a plugin's `Work42MarkdownText` shows: one box, so the view keeps the size it had before it could comment.
final class SelectableMarkdownSource: @unchecked Sendable {
    let text: String
    let commentKey: String?

    init(text: String, commentKey: String?) {
        self.text = text
        self.commentKey = commentKey
    }
}

#if canImport(AppKit)
/// A plugin's markdown as selectable prose (`Work42SelectableProse`, one text view per run of prose, so a drag selects across
/// paragraphs), its code blocks as commentable `CodePanel`s, and the blocks prose cannot draw (images, raw HTML) as before. Every
/// selection goes through the text seam; links open through `openURL`, as MarkdownUI opened them.
struct SelectableMarkdownText: View {
    let document: SelectableMarkdownSource
    let theme: Work42MarkdownTheme
    @Environment(\.openURL) private var openURL

    var body: some View {
        let segments = LocatedMarkdownCache.shared.segments(document.text)
        TextCommentsReader { comments in
            let marked = TextCommentSeam.ranges(commentKey: document.commentKey, environment: comments)
                .map { $0.startLine...max($0.startLine, $0.endLine) }
            VStack(alignment: .leading, spacing: ChatMetrics.paragraphSpacing) {
                ForEach(Array(segments.enumerated()), id: \.offset) { _, located in
                    switch located.segment {
                    case .prose(let text):
                        Work42SelectableProse(
                            text, comments: .init(commentKey: document.commentKey, lineMap: .attributes, marked: marked),
                            onOpenLink: { openURL($0) })
                            .frame(maxWidth: .infinity, alignment: .leading)
                    case .code(let language, let code):
                        CodePanel(title: language ?? "code", copyText: code) {
                            CodePanelCode(code, commentKey: document.commentKey, firstLine: located.firstLine ?? 1)
                        }
                    case .markdown(let source):
                        Markdown(source).markdownTheme(theme.markdownUITheme)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Parsed segments by text, so a body that is built again does not parse again.
@MainActor
final class LocatedMarkdownCache {
    static let shared = LocatedMarkdownCache(capacity: 128)

    private let capacity: Int
    private var entries: [String: [Work42MarkdownSegments.Located]] = [:]
    private var order: [String] = []

    init(capacity: Int) { self.capacity = max(capacity, 1) }

    func segments(_ text: String) -> [Work42MarkdownSegments.Located] {
        if let hit = entries[text] { return hit }
        let parsed = Work42MarkdownSegments.located(text, bodyFontSize: ChatMetrics.bodyFontSize)
        entries[text] = parsed
        order.append(text)
        while order.count > capacity { entries[order.removeFirst()] = nil }
        return parsed
    }
}
#endif

// MARK: - LocalFileImageProvider

/// A MarkdownUI `ImageProvider` that resolves `file://` URLs to local
/// disk images via `NSImage`, enabling inline image rendering in agent
/// messages and error rows.
///
/// Non-`file://` URLs (http, https, etc.) render as `Color.clear` — this
/// provider is intentionally local-only. Work42 sessions don't fetch
/// external images at render time.
struct LocalFileImageProvider: ImageProvider {

    init() {}

    nonisolated func makeImage(url: URL?) -> some View {
        localImage(url: url)
    }

    @ViewBuilder
    nonisolated private func localImage(url: URL?) -> some View {
        if let url, url.isFileURL, let platformImage = PlatformImage.loadFile(at: url) {
            Image(platformImage: platformImage)
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            // Unknown scheme or unreadable file: render nothing.
            Color.clear.frame(width: 0, height: 0)
        }
    }
}
