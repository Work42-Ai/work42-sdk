// ConversationBottomRoom.swift - how a host reserves room below a `ConversationView`'s last row (WOR-793, WOR-1003).
//
// An environment value and a modifier, not a `ConversationView` parameter, for the reason `ConversationLatestTurn.swift` gives: a new
// stored property on the public struct would break every plugin built against an earlier SDK.

import SwiftUI

private struct ConversationBottomRoomKey: EnvironmentKey {
    static var defaultValue: CGFloat { 0 }
}

extension EnvironmentValues {
    var conversationBottomRoom: CGFloat {
        get { self[ConversationBottomRoomKey.self] }
        set { self[ConversationBottomRoomKey.self] = newValue }
    }
}

extension View {
    /// Reserves `height` points of room below the footer of a `ConversationView` inside this view, for something the host floats over
    /// the bottom of the conversation (the voice orb). The room is real content, so the last message can scroll up above it, and it is
    /// subtracted from the latest turn's minimum height, so a reply growing into its room ends above it. A change while the view is
    /// at the bottom scrolls to the new bottom with a 0.3 s ease-out; scrolled up, the view stays where it is. 0 (the default) adds none.
    public func conversationBottomRoom(_ height: CGFloat) -> some View {
        environment(\.conversationBottomRoom, max(0, height))
    }
}

/// Reads the environment value and hands it to `build`.
struct ConversationBottomRoomReader<Content: View>: View {
    @Environment(\.conversationBottomRoom) private var room
    let build: (CGFloat) -> Content

    var body: some View { build(room) }
}
