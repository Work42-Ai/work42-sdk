// CommentTargetResolver.swift — what a dictation, or a voice turn, is about (WOR-793).
//
// One decision, used by Mac dictation, iPad dictation and voice mode. Priority, with the app in front:
//
//   1. a surface published a live commentable selection → a comment on it (wins even when its surface is an editable text view, so
//      highlight-comments on files, specs and diffs never regress: a published highlight is an explicit comment intent);
//   2. else, no editable field focused, and a widget is focused → a comment on the whole widget;
//   3. else an editable field is focused → plain text goes in it;
//   4. else nothing: dictation falls through to its other destinations (the clipboard, an external app).
//
// When the app is not in front there is no selection or widget to talk about, so only 3 and 4 apply. `appIsActive` is a parameter
// because the SDK has no notion of the host app: the Mac passes `NSApp.isActive`, the iPad passes `true`.

import Foundation

public enum CommentTarget {
    /// A live selection a surface published: the comment is made on it.
    case selection(CommentableSelection)
    /// A widget is focused and nothing is selected: the comment is on the whole widget.
    case wholeWidget(WholeWidgetCommentTarget)
    /// An editable text field is focused: no comment, the words are typed.
    case textField
    /// Nothing to comment on.
    case none
}

@MainActor
public enum CommentTargetResolver {
    /// `editableFieldFocused` is what the caller found out about the text cursor (dictation asks its inserter; it is async for web
    /// widgets). `registry` is a parameter so a test can stand in for the surfaces.
    public static func resolve(
        editableFieldFocused: Bool,
        appIsActive: Bool,
        registry: AnnotationRegistry = .shared
    ) -> CommentTarget {
        if appIsActive, let selection = registry.active { return .selection(selection) }
        if appIsActive, !editableFieldFocused, let target = registry.wholeWidgetProvider?() { return .wholeWidget(target) }
        return editableFieldFocused ? .textField : .none
    }
}
