import CoreGraphics
import Testing
@testable import Work42UI

// WOR-793 / WOR-975: the latest turn's container is as tall as the view, so a reply grows into room that is already there.
struct ConversationLatestTurnTests {

    @Test func theContainerEndsAtTheViewsBottomEdge() {
        // With the latest message scrolled to the top, the container plus the 6 pt anchor under it is exactly the viewport, so
        // scrolling to the bottom anchor moves nothing (a finished turn does not shift the view).
        let viewport: CGFloat = 640
        let height = ConversationLatestTurn.minHeight(viewportHeight: viewport)
        #expect(height + 6 == viewport)
        // At the bottom for the pinned follow, which engages once the reply outgrows the container.
        #expect(viewport - (height + ConversationLatestTurn.bottomInset) <= ConversationPinning.threshold)
    }

    @Test func aViewTooShortForTheInsetsGivesNoNegativeHeight() {
        #expect(ConversationLatestTurn.minHeight(viewportHeight: 0) == 0)
        #expect(ConversationLatestTurn.minHeight(viewportHeight: 4) == 0)
        #expect(ConversationLatestTurn.minHeight(viewportHeight: 10) == 4)
    }

    @Test func theLatestTurnStartsAtTheRowWithThatId() {
        #expect(ConversationLatestTurn.start(of: AnyHashable("c"), in: ["a", "b", "c", "d"]) == 2)
        // The last one wins if an id repeats.
        #expect(ConversationLatestTurn.start(of: AnyHashable("a"), in: ["a", "b", "a"]) == 2)
    }

    @Test func noLatestTurnOrOneThatIsNotRenderedLaysOutAsBefore() {
        #expect(ConversationLatestTurn.start(of: nil, in: ["a", "b"]) == nil)
        #expect(ConversationLatestTurn.start(of: AnyHashable("zzz"), in: ["a", "b"]) == nil)
        #expect(ConversationLatestTurn.start(of: AnyHashable("a"), in: [String]()) == nil)
    }

    @Test func idsOfOtherTypesDoNotMatch() {
        // A latest id of another type never equals a row's id.
        #expect(ConversationLatestTurn.start(of: AnyHashable(2), in: ["2", "3"]) == nil)
        #expect(ConversationLatestTurn.start(of: AnyHashable(2), in: [1, 2, 3]) == 1)
    }
}
