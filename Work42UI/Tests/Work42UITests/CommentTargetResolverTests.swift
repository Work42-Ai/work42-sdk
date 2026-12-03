// CommentTargetResolverTests.swift — WOR-793: Mac dictation, iPad dictation and voice mode decide what they are about with one
// function, so for any focus and selection they target the same thing. These pin its priority.

import Foundation
import Testing
@testable import Work42UI

@MainActor
@Suite("Comment target (dictation and voice mode, WOR-793)")
struct CommentTargetResolverTests {
    private func selection(_ label: String) -> CommentableSelection {
        CommentableSelection(sourceLabel: label, excerpt: "text", screenRect: nil, makeComment: { _ in })
    }

    private func widget(_ title: String) -> WholeWidgetCommentTarget {
        WholeWidgetCommentTarget(
            title: title, screenRect: nil, append: { _ in }, captureScreenshot: { nil }, stageScreenshotAttachment: { _ in })
    }

    /// A registry with a published selection and/or a focused widget, as the surfaces and the session panel would leave it.
    private func registry(selection sel: CommentableSelection? = nil, widget target: WholeWidgetCommentTarget? = nil) -> AnnotationRegistry {
        let registry = AnnotationRegistry()
        if let sel { registry.present(sel) }
        registry.wholeWidgetProvider = { target }
        return registry
    }

    private func label(of target: CommentTarget) -> String {
        switch target {
        case .selection(let selection): "selection:\(selection.sourceLabel)"
        case .wholeWidget(let widget): "widget:\(widget.title)"
        case .textField: "textField"
        case .none: "none"
        }
    }

    @Test("a published selection wins, even over a focused widget and an editable field")
    func selectionWins() {
        let registry = registry(selection: selection("Files"), widget: widget("Browser"))
        for editable in [false, true] {
            let target = CommentTargetResolver.resolve(editableFieldFocused: editable, appIsActive: true, registry: registry)
            #expect(label(of: target) == "selection:Files")
        }
    }

    @Test("with no selection, a focused widget is the whole-widget target, unless an editable field is focused")
    func wholeWidget() {
        let registry = registry(widget: widget("Browser"))
        #expect(label(of: CommentTargetResolver.resolve(editableFieldFocused: false, appIsActive: true, registry: registry)) == "widget:Browser")
        #expect(label(of: CommentTargetResolver.resolve(editableFieldFocused: true, appIsActive: true, registry: registry)) == "textField")
    }

    @Test("with nothing selected and no widget focused, an editable field means typing, else nothing")
    func fieldOrNothing() {
        let registry = registry()
        #expect(label(of: CommentTargetResolver.resolve(editableFieldFocused: true, appIsActive: true, registry: registry)) == "textField")
        #expect(label(of: CommentTargetResolver.resolve(editableFieldFocused: false, appIsActive: true, registry: registry)) == "none")
    }

    @Test("when the app is not the active one there is no selection or widget to talk about")
    func inactiveApp() {
        let registry = registry(selection: selection("Files"), widget: widget("Browser"))
        #expect(label(of: CommentTargetResolver.resolve(editableFieldFocused: false, appIsActive: false, registry: registry)) == "none")
        #expect(label(of: CommentTargetResolver.resolve(editableFieldFocused: true, appIsActive: false, registry: registry)) == "textField")
    }
}
