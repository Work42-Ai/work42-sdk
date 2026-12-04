import CoreGraphics
import Testing
@testable import Work42UI

// WOR-1001: the latest turn's room is computed by the one stack the rows live in, so moving the latest turn changes one number.
struct ConversationStackTests {

    private typealias Part = (role: ConversationStackRole, height: CGFloat)

    private func rows(_ heights: [CGFloat], latest: Int?, footer: CGFloat = 0) -> [Part] {
        var parts: [Part] = heights.enumerated().map { ($0.offset == latest ? .latestStart : .row, $0.element) }
        parts.append((.footer, footer))
        parts.append((.anchor, 0))
        return parts
    }

    @Test func aShortLatestTurnGetsTheRoomItLacks() {
        // Two earlier rows, then the latest message (50) and a footer (20): 70 of a 400 minimum leaves 330 after the footer.
        let plan = ConversationStackPlan.place(parts: rows([100, 80, 50], latest: 2, footer: 20), latestMinHeight: 400)
        #expect(plan.room == 330)
        #expect(plan.tops == [0, 100, 180, 230, 180])
        // Everything above the latest turn, then exactly the minimum.
        #expect(plan.totalHeight == CGFloat(580))
    }

    @Test func aLatestTurnTallerThanTheMinimumAddsNoRoom() {
        let plan = ConversationStackPlan.place(parts: rows([100, 500], latest: 1, footer: 20), latestMinHeight: 400)
        #expect(plan.room == 0)
        #expect(plan.totalHeight == 620)
    }

    @Test func theRoomCountsEverythingFromTheLatestMessageToTheFooter() {
        // The reply rows after the latest message are part of the turn: they use up the room.
        let plan = ConversationStackPlan.place(parts: rows([100, 50, 120, 90], latest: 1, footer: 10), latestMinHeight: 400)
        #expect(plan.room == CGFloat(130))
        #expect(plan.totalHeight == CGFloat(500))
    }

    @Test func movingTheLatestTurnChangesOnlyTheRoom() {
        // The same rows with the latest turn on the previous message or the new one: no row's top changes, the room moves.
        let heights: [CGFloat] = [100, 60, 200, 50]
        let before = ConversationStackPlan.place(parts: rows(heights, latest: 1, footer: 0), latestMinHeight: 400)
        let after = ConversationStackPlan.place(parts: rows(heights, latest: 3, footer: 0), latestMinHeight: 400)
        #expect(Array(before.tops[0..<4]) == Array(after.tops[0..<4]))
        #expect(before.room == 90 && after.room == 350)
        // The anchor follows the latest message.
        #expect(before.tops[5] == 100 && after.tops[5] == 360)
    }

    @Test func noLatestTurnLaysOutLikeAPlainStack() {
        let plan = ConversationStackPlan.place(parts: rows([100, 80], latest: nil, footer: 30), latestMinHeight: nil)
        #expect(plan.room == 0)
        #expect(plan.totalHeight == 210)
        // The anchor sits at the end.
        #expect(plan.tops.last == 210)
    }

    @Test func aMinimumWithoutALatestRowAddsNothing() {
        let plan = ConversationStackPlan.place(parts: rows([100], latest: nil, footer: 0), latestMinHeight: 400)
        #expect(plan.room == 0)
    }

    // WOR-1003: the host's reserved room is real content after the footer and comes out of the latest turn's minimum height.
    @Test func theMinimumHeightLeavesOutTheBottomRoom() {
        #expect(ConversationLatestTurn.minHeight(viewportHeight: 800, bottomRoom: 0) == 794)
        #expect(ConversationLatestTurn.minHeight(viewportHeight: 800, bottomRoom: 228) == 566)
        #expect(ConversationLatestTurn.minHeight(viewportHeight: 100, bottomRoom: 228) == 0)
        #expect(ConversationLatestTurn.minHeight(viewportHeight: 800) == ConversationLatestTurn.minHeight(viewportHeight: 800, bottomRoom: 0))
    }

    @Test func theBottomRoomIsRealContentAfterTheLatestTurnsRoom() {
        let minimum = ConversationLatestTurn.minHeight(viewportHeight: 600, bottomRoom: 200)
        let plan = ConversationStackPlan.place(parts: rows([100, 50], latest: 1, footer: 20), latestMinHeight: minimum, bottomRoom: 200)
        // The latest turn (70) is brought up to 394, then 200 more below it: the turn still ends one inset above the view's bottom.
        #expect(plan.room == 324)
        #expect(plan.totalHeight == CGFloat(100 + 394 + 200))
    }

    @Test func theBottomRoomIsAddedWithoutALatestTurnToo() {
        let plan = ConversationStackPlan.place(parts: rows([100, 80], latest: nil, footer: 30), latestMinHeight: nil, bottomRoom: 228)
        #expect(plan.room == 0)
        #expect(plan.totalHeight == 438)
        // The anchor stays at the end of the rows, above the room.
        #expect(plan.tops.last == 210)
    }

    @Test func noBottomRoomChangesNothing() {
        let parts = rows([100, 50], latest: 1, footer: 20)
        #expect(ConversationStackPlan.place(parts: parts, latestMinHeight: 400) == ConversationStackPlan.place(parts: parts, latestMinHeight: 400, bottomRoom: 0))
        #expect(ConversationStackPlan.place(parts: parts, latestMinHeight: 400, bottomRoom: -5).totalHeight == 500)
    }
}
