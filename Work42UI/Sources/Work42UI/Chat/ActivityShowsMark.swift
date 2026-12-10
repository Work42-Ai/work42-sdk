// ActivityShowsMark.swift - whether the chat's live activity line draws the 42 mark (WOR-1080).
//
// An environment value and a modifier, for the reason `ConversationBottomRoom.swift` gives. While voice mode's orb is on screen the orb is
// the agent's working sign (it is the 42 itself while thinking), so a host turns the line's mark off and the line keeps its sentence and
// its seconds.

import SwiftUI

private struct ActivityShowsMarkKey: EnvironmentKey {
    static var defaultValue: Bool { true }
}

extension EnvironmentValues {
    /// Whether a live activity line draws the 42 mark. `true` (the default) is the chat as it always was.
    public var activityShowsMark: Bool {
        get { self[ActivityShowsMarkKey.self] }
        set { self[ActivityShowsMarkKey.self] = newValue }
    }
}

extension View {
    /// Draws the 42 mark on the live activity lines inside this view (`true`, the default) or leaves it out (`false`): the line then has
    /// no mark and no space for one, and its sentence starts where the mark did.
    public func activityShowsMark(_ shows: Bool) -> some View {
        environment(\.activityShowsMark, shows)
    }
}
