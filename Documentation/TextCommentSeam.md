# The text seam and its host hooks (WOR-936 G, B; SDK 3.9.0)

For hosts: Work42 and Work42Extension. Plugins never touch any of this; they show text with the Work42 components
(`AuthoringPlugins.md`, "Text: comments, dictation and shared highlights").

## The seam

Every SDK text surface reaches comments, dictation, shared highlights and its widget only through `TextCommentSeam`
(`Work42UI/Sources/Work42UI/Components/TextCommentSeam.swift`, internal plus `@_spi(Work42Host)`):

| Surface | What its seam does |
|---|---|
| `Work42MarkdownDocument` | the page's selection is published for dictation with the document's comment (`.spec` or `.widgetDocument`); the capsule opens the composer (in the document's window) |
| `MarkdownPreview` (a plugin's own) | capsule → the plugin's `onAddComment`; dictation only as the plugin wires it; shared highlights |
| `Work42MarkdownText`, `CodePanel(title:code:commentKey:)`, `CodePanelCode` | selectable prose/code (`Work42SelectableProse`); capsule + the seam's composer, dictation, shared highlights; `.widgetDocument` on the selected lines with `commentKey`, `.widget` without |
| `Work42SelectableProse` (the host's chat) | shared highlights only; the host comments its own way |
| `CommentComposerPopover` | while open: dictation commits into it (its window), typing activity |
| `BrowserSurface` (Work42PluginKit) | dictation in its window and the widget's composer; a seam made with `shares: false`: never a shared highlight |

The seam reads, from the surface's environment:

| Value | Who sets it |
|---|---|
| `\.pendingComments` | the session's store (in an extension: the mirrored store) |
| `\.windowFocusID` | the window (in an extension: one id per scene) |
| `\.sharedSelectionPlace` | the tile's place; nil where nothing is shared (the built-in Browser) |
| `\.widgetCommentContext` (`WidgetCommentContext`, new, public) | the widget's slug, title, icon and session; `sharesHighlights: false` for a personal widget |

and uses the process's `AnnotationRegistry.shared` and `SharedSelectionHub.shared`.

Rules: one capsule per window (selecting in another surface of the window takes the first one's away); a web page is never
read on a beat (its own script reports its selection) and the others' highlights are pushed into it at most every 50 ms.

`TextSeamRuleTests` fails on any other source that names `AnnotationRegistry.shared`, `SharedSelectionHub.shared`,
`SharedSelectionTextSurface(`, `SharedSelectionWebSurface(` or `\.pendingComments`. `TextSurfaceCatalogTests` fails on a
public view type that shows selectable text and is in neither `TextSurfaceCatalog.all` nor its documented exclusions, and
drives a selection in each catalogued surface.

## Host hooks

What Work42Extension (WOR-939) wires once per extension process and scene; Work42 itself sets none of the first three.

- **`PendingCommentsStore.mirror`** (`PendingCommentsMirroring`): hears each local `append` (the full comment), `remove`,
  `update` and `clear` (the ids it held), right after `persistence`. Send them to Work42 (`comments.*`).
- **`PendingCommentsStore.applyMirror(_:)`**: replaces the comments with Work42's snapshot (`comments.watch`), animated;
  calls neither `mirror` nor `persistence`.
- **`AnnotationRegistry.forwarder`** (`AnnotationForwarding`): hears every `present(_:in:owner:)` and `clear(in:)` after the
  registry applied it, with the window and the owner (a surface's seam owner is `"text:<uuid>"`; nil for the composer and
  the browser). Keep the selection's `makeComment` by a token and run it on `extension.commitSelection`.
- **Scene environment**: set the four values above on every scene. `windowFocusID` = the scene's identity, so a forwarded
  present names its scene; `widgetCommentContext` = the widget (from `scene.attach`).
- **`MarkdownPreviewCommentPresenter.presentComposer/presentViewer(…, windowID:)`**: the NSPopover is hosted outside the
  caller's views; the overload puts the window into the popover's environment, so the composer's own dictation present names
  it (the WOR-937 spike saw `nil` 3 of 3 times without it).
- **`TextSurfaceCatalog.all`**: the extension scene test iterates it, so a new surface is covered on the extension path too.
