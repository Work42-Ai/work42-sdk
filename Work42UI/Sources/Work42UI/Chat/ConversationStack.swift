// ConversationStack.swift - the one stack `ConversationView` lays its rows, footer and latest-turn room in (WOR-793, WOR-1001).
//
// The latest turn used to be a second container: the rows from the latest message to the end moved out of one `ForEach` into a
// `VStack` with a minimum height. Moving the latest turn (a send) moved every row of the previous turn between two structural
// positions, so SwiftUI rebuilt them. Here every row stays in ONE `ForEach`, in this layout, and the room for the reply is computed
// by the layout: moving the latest turn changes one number (where the room starts), and no row changes parent.
//
// Like the plain `VStack` it replaces this layout is eager (no lazy realization), so the blank-at-mount rule in `ConversationView`
// still holds.

import SwiftUI

/// What a subview of `ConversationStack` is.
nonisolated enum ConversationStackRole: Equatable {
    /// A row (its divider, the gap before it and the host's row).
    case row
    /// The row that starts the latest turn.
    case latestStart
    /// The first of the rows kept in view above the latest turn (WOR-1064): a row like any other, but the anchor goes to its top.
    case contextStart
    /// The host's footer.
    case footer
    /// A zero-height marker the scroll proxy targets, placed at the top of the latest turn (or of its context rows).
    case anchor
}

private nonisolated struct ConversationStackRoleKey: LayoutValueKey {
    static let defaultValue = ConversationStackRole.row
}

extension View {
    func conversationStackRole(_ role: ConversationStackRole) -> some View {
        layoutValue(key: ConversationStackRoleKey.self, value: role)
    }
}

/// Where each subview goes: pure, so the room math is tested without a view.
nonisolated enum ConversationStackPlan {
    struct Placement: Equatable {
        /// The top of each subview, in the order given.
        var tops: [CGFloat]
        var totalHeight: CGFloat
        /// The space added after the footer so the latest turn is `minHeight` tall (0 when it already is).
        var room: CGFloat
    }

    /// Stacks `parts` top to bottom. With a `latestMinHeight` and a `.latestStart` among them, the latest turn runs from that row to
    /// the end of the `.footer` (or the last part), and empty space is added after it so that everything from the anchor to the end
    /// is `latestMinHeight` tall (0 when it already is). The `.anchor` takes the top of the latest turn (or the end, when there is none)
    /// and no height; with a `.contextStart` row above the latest turn it takes the top of that row instead, but no more than
    /// `maxContext` above the latest turn (it then sits inside the row, which shows its last part), so the rows between stay in view
    /// when the view scrolls to the anchor. `maxContext` 0 puts the anchor at the latest turn, as before.
    /// `bottomRoom` is more empty space after all of it (the host's reserved room), on top of the latest turn's room.
    static func place(
        parts: [(role: ConversationStackRole, height: CGFloat)], latestMinHeight: CGFloat?, bottomRoom: CGFloat = 0,
        maxContext: CGFloat = 0
    ) -> Placement {
        var tops = [CGFloat](repeating: 0, count: parts.count)
        var y: CGFloat = 0
        var latestTop: CGFloat?
        var latestEnd: CGFloat?
        var contextTop: CGFloat?
        for (index, part) in parts.enumerated() {
            if part.role == .anchor { continue }
            tops[index] = y
            if part.role == .latestStart { latestTop = y }
            if part.role == .contextStart, latestTop == nil { contextTop = y }
            y += part.height
            if part.role == .footer || latestTop != nil { latestEnd = y }
        }
        // Where the view scrolls to: the context rows' top, kept within `maxContext` of the latest turn.
        var anchorTop = latestTop
        if let latestTop, let contextTop, contextTop < latestTop {
            anchorTop = max(contextTop, latestTop - max(0, maxContext))
        }
        var room: CGFloat = 0
        if let latestMinHeight, let anchorTop, let latestEnd {
            room = max(0, latestMinHeight - (latestEnd - anchorTop))
        }
        for (index, part) in parts.enumerated() where part.role == .anchor { tops[index] = anchorTop ?? y }
        return Placement(tops: tops, totalHeight: y + room + max(0, bottomRoom), room: room)
    }
}

struct ConversationStack: Layout {
    /// The latest turn's minimum height; nil when no turn is the latest.
    var latestMinHeight: CGFloat?
    /// Room the host reserved below everything.
    var bottomRoom: CGFloat = 0
    /// How far above the latest turn the anchor may sit, to keep the context rows in view (0: at the latest turn).
    var maxContext: CGFloat = 0

    private func parts(_ subviews: Subviews, width: CGFloat?) -> (parts: [(role: ConversationStackRole, height: CGFloat)], width: CGFloat) {
        var widest: CGFloat = 0
        let parts = subviews.map { subview -> (role: ConversationStackRole, height: CGFloat) in
            let role = subview[ConversationStackRoleKey.self]
            let size = subview.sizeThatFits(ProposedViewSize(width: width, height: nil))
            widest = max(widest, size.width)
            return (role, role == .anchor ? 0 : size.height)
        }
        return (parts, widest)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let measured = parts(subviews, width: proposal.width)
        let plan = ConversationStackPlan.place(
            parts: measured.parts, latestMinHeight: latestMinHeight, bottomRoom: bottomRoom, maxContext: maxContext)
        return CGSize(width: measured.width, height: plan.totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let measured = parts(subviews, width: bounds.width)
        let plan = ConversationStackPlan.place(
            parts: measured.parts, latestMinHeight: latestMinHeight, bottomRoom: bottomRoom, maxContext: maxContext)
        for (index, subview) in subviews.enumerated() {
            subview.place(
                at: CGPoint(x: bounds.minX, y: bounds.minY + plan.tops[index]), anchor: .topLeading,
                proposal: ProposedViewSize(width: bounds.width, height: measured.parts[index].height))
        }
    }
}
