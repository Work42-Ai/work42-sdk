// ConversationLatestTurn.swift - how a host tells `ConversationView` which message starts the latest turn (WOR-793, WOR-975).
//
// An environment value and a modifier, not a `ConversationView` parameter, for the reason `ConversationLoadMoreEnvironment.swift`
// gives: `ConversationView` is a public struct a plugin builds in its own code, and the SDK is not built with library evolution, so a
// new stored property or a changed init would break every plugin built against an earlier SDK. The environment is read in a nested
// view (`ConversationLatestTurnReader`), which changes nothing the plugin has compiled in.

import SwiftUI

private struct ConversationLatestTurnKey: EnvironmentKey {
    static var defaultValue: AnyHashable? { nil }
}

extension EnvironmentValues {
    var conversationLatestTurn: AnyHashable? {
        get { self[ConversationLatestTurnKey.self] }
        set { self[ConversationLatestTurnKey.self] = newValue }
    }
}

extension View {
    /// Tells a `ConversationView` inside this view which item is the message the viewer sent that starts the latest turn (the item's
    /// `id`). The rows from it to the end, and the footer, are laid in one container at least as tall as the view, so a reply grows
    /// into space that is already there; a send scrolls that message to the top of the view. The space is content, not padding: it
    /// stays when the reader scrolls up. Nil (the default) lays the conversation out as before: the newest line at the bottom.
    public func conversationLatestTurn(_ id: AnyHashable?) -> some View {
        environment(\.conversationLatestTurn, id)
    }
}

/// Reads the environment value and hands it to `build`.
struct ConversationLatestTurnReader<Content: View>: View {
    @Environment(\.conversationLatestTurn) private var latestTurn
    let build: (AnyHashable?) -> Content

    var body: some View { build(latestTurn) }
}

// MARK: The rows kept in view above the latest turn (WOR-1064)

private struct ConversationLatestTurnContextKey: EnvironmentKey {
    static var defaultValue: AnyHashable? { nil }
}

extension EnvironmentValues {
    var conversationLatestTurnContext: AnyHashable? {
        get { self[ConversationLatestTurnContextKey.self] }
        set { self[ConversationLatestTurnContextKey.self] = newValue }
    }
}

extension View {
    /// Tells a `ConversationView` inside this view which earlier item (the item's `id`) is the first of the rows to keep in view above
    /// the latest turn: a send scrolls to it instead of to the viewer's own message, so the messages before the new one stay visible.
    /// Only meaningful with `conversationLatestTurn`; the rows from it up to the latest turn stay in view as far as 40% of the view's
    /// height allows (a taller stretch shows its last part). Nil (the default), or an item that is not before the latest turn, scrolls
    /// to the latest message itself, as before.
    public func conversationLatestTurnContext(_ id: AnyHashable?) -> some View {
        environment(\.conversationLatestTurnContext, id)
    }
}

/// Reads the context environment value and hands it to `build`.
struct ConversationLatestTurnContextReader<Content: View>: View {
    @Environment(\.conversationLatestTurnContext) private var context
    let build: (AnyHashable?) -> Content

    var body: some View { build(context) }
}

/// The geometry of the latest turn's container.
public nonisolated enum ConversationLatestTurn {

    /// Below the container: the 6 pt bottom anchor. Not the content's 18 pt bottom padding: "scroll to the bottom" lines up the
    /// anchor's edge, so the two resting positions (the latest message at the top, and the bottom) are the same only if the padding
    /// is left out. It stays below the fold, reachable by scrolling 18 pt further.
    static let bottomInset: CGFloat = 6

    /// How much of the view the rows kept above the latest turn may take: the new message's first line sits no lower than this
    /// fraction of the view's height.
    static let contextFraction: CGFloat = 0.4

    /// The container's minimum height for a viewport `viewportHeight` tall. With the latest message scrolled to the top of the view,
    /// the container and the anchor under it then end exactly at the view's bottom edge, so the view counts as at the bottom (the
    /// pinned follow of a growing reply works from there) and a scroll to the bottom moves nothing.
    public static func minHeight(viewportHeight: CGFloat) -> CGFloat {
        minHeight(viewportHeight: viewportHeight, bottomRoom: 0)
    }

    /// The same with `bottomRoom` points reserved below the footer (`conversationBottomRoom`): the latest turn's room ends above it.
    static func minHeight(viewportHeight: CGFloat, bottomRoom: CGFloat) -> CGFloat {
        max(0, viewportHeight - bottomInset - bottomRoom)
    }

    /// Where the latest turn starts among the rendered rows: the index of the row whose id is `latest`, or nil when it is not
    /// rendered (no latest turn, or older than the window), which lays the conversation out as before.
    public static func start<ID: Hashable>(of latest: AnyHashable?, in ids: [ID]) -> Int? {
        guard let latest else { return nil }
        return ids.lastIndex { AnyHashable($0) == latest }
    }
}
