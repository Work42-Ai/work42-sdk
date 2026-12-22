import AppKit
import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import Work42UI

// WOR-1082: "Loading earlier…" stayed at the top of the chat and never loaded anything. The row shows while older items are held back by
// the render window; a page used to load only on a reader's live upward scroll. A window whose rows do not fill the view cannot be
// scrolled, so no page ever came, and a page that landed the reader inside the departure margin waited for a move down. These mount a
// real `ConversationView` in a window and scroll it the way the live-scroll probe hears.

@MainActor
@Suite("ConversationView: loading earlier", .serialized)
struct ConversationLoadingEarlierTests {

    struct Line: Identifiable, Equatable {
        let id: Int
    }

    /// A hosting view that counts its layout turns, the churn a running animation costs.
    final class CountingHost: NSHostingView<AnyView> {
        var layouts = 0
        override func layout() {
            layouts += 1
            super.layout()
        }
    }

    /// A conversation in a window. `rowHeight` decides whether a page fills the view.
    final class Rig {
        let window: NSWindow
        let host: CountingHost
        let viewportHeight: CGFloat
        let rowHeight: CGFloat
        private(set) var count: Int
        private(set) var resetKey = 0

        private init(count: Int, rowHeight: CGFloat, viewportHeight: CGFloat) {
            self.viewportHeight = viewportHeight
            self.rowHeight = rowHeight
            self.count = count
            host = CountingHost(rootView: AnyView(EmptyView()))
            window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 600, height: viewportHeight), styleMask: [.titled], backing: .buffered, defer: false)
            window.contentView = host
            host.frame = NSRect(x: 0, y: 0, width: 600, height: viewportHeight)
            render()
        }

        /// A conversation mounted and settled. Async: the view's own waits (a page due, a hold) run on the main actor, which only
        /// gets a turn while the test awaits.
        static func make(count: Int, rowHeight: CGFloat, viewportHeight: CGFloat = 600) async -> Rig {
            let rig = Rig(count: count, rowHeight: rowHeight, viewportHeight: viewportHeight)
            await rig.settle()
            return rig
        }

        private func render() {
            let lines = (0..<count).map(Line.init)
            let rowHeight = rowHeight
            let view = ConversationView(
                items: lines, pageSize: 20, resetKey: resetKey,
                actor: { _ in nil }, date: { _ in nil }
            ) { line, _ in
                Text("Line \(line.id)").frame(maxWidth: .infinity, alignment: .leading).frame(height: rowHeight)
            } footer: {
                Color.clear.frame(height: 0)
            }
            host.rootView = AnyView(view.frame(width: 600, height: viewportHeight))
        }

        /// The conversation grows at its end, as a streaming reply does.
        func append(_ more: Int) async {
            count += more
            render()
            await pump()
        }

        /// Another conversation in the same view.
        func switchSession(count newCount: Int) async {
            count = newCount
            resetKey += 1
            render()
            await settle()
        }

        func pump() async {
            try? await Task.sleep(for: .milliseconds(5))
            host.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
        }

        func settle(_ turns: Int = 8) async { for _ in 0..<turns { await pump() } }

        /// Lets the view run for `seconds`, as a window left open does.
        func idle(_ seconds: TimeInterval) async {
            let end = Date(timeIntervalSinceNow: seconds)
            while Date() < end { await pump() }
        }

        var scrollView: NSScrollView? {
            func find(_ view: NSView) -> NSScrollView? {
                if let scroll = view as? NSScrollView, scroll.documentView != nil { return scroll }
                for sub in view.subviews { if let found = find(sub) { return found } }
                return nil
            }
            return find(host)
        }

        /// How many rows the view has laid out (what `ConversationView` reports); fewer than the items means "Loading earlier…" is there.
        var rows: Int { ConversationDiagnostics.windowRows }

        var documentHeight: CGFloat { scrollView?.documentView?.frame.height ?? 0 }
        var offset: CGFloat { scrollView?.contentView.bounds.origin.y ?? 0 }

        private func move(to y: CGFloat) async {
            guard let scroll = scrollView else { return }
            scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, y)))
            scroll.reflectScrolledClipView(scroll.contentView)
            await pump()
        }

        /// One reader gesture: a live scroll that goes from where the view is to `target`, in steps, then ends.
        func gesture(to target: CGFloat, steps: Int = 12) async {
            guard let scroll = scrollView else { return }
            NotificationCenter.default.post(name: NSScrollView.willStartLiveScrollNotification, object: scroll)
            await pump()
            let from = offset
            for step in 1...steps { await move(to: from + (target - from) * CGFloat(step) / CGFloat(steps)) }
            NotificationCenter.default.post(name: NSScrollView.didEndLiveScrollNotification, object: scroll)
            await settle()
        }

        func scrollToTop() async { await gesture(to: 0) }
    }

    // MARK: Reader-driven loads keep working

    @Test func aWindowOfTallRowsLoadsEarlierWhenTheReaderScrollsToTheTop() async {
        let rig = await Rig.make(count: 300, rowHeight: 120)
        #expect(rig.rows == 20)
        await rig.scrollToTop()
        #expect(rig.rows > 20, "reaching the top loads an earlier page (rows \(rig.rows))")
    }

    @Test func aMountedWindowOfTallRowsLoadsNothingByItself() async {
        // The first layouts of a mount report the top before the view lands on the bottom: nothing may load for them.
        let rig = await Rig.make(count: 300, rowHeight: 120)
        await rig.idle(0.8)
        #expect(rig.rows == 20, "a reader at the bottom loads no history (rows \(rig.rows))")
    }

    @Test func aReaderAtTheBottomIsNotMovedByAPageLoadingAtTheTop() async {
        let rig = await Rig.make(count: 300, rowHeight: 120)
        await rig.scrollToTop()
        await rig.idle(0.6)
        let before = rig.rows
        await rig.idle(0.6)
        #expect(rig.rows == before, "loading stops once the reader is placed (rows \(before) -> \(rig.rows))")
    }

    // MARK: The stuck states

    @Test func aWindowOfShortRowsFillsTheViewWithoutAnyScroll() async {
        // 20 rows of 12 pt are 240 pt in a 600 pt view: nothing can be scrolled, so nothing would ever ask for a page.
        let rig = await Rig.make(count: 300, rowHeight: 12)
        await rig.idle(1.5)
        #expect(rig.rows > 20, "the row must not wait for a scroll that cannot happen (rows \(rig.rows))")
        #expect(rig.documentHeight >= rig.viewportHeight, "the loaded rows fill the view (document \(rig.documentHeight))")
    }

    @Test func aShortWindowStopsLoadingOnceTheViewIsFull() async {
        let rig = await Rig.make(count: 300, rowHeight: 12)
        await rig.idle(2)
        let filled = rig.rows
        await rig.idle(1)
        #expect(rig.rows == filled, "no page beyond what fills the view (rows \(filled) -> \(rig.rows))")
        #expect(filled < 300)
    }

    @Test func aShortPageLoadedAtTheTopLoadsTheNextOneOnTheNextUpwardMove() async {
        // 20 rows of 40 pt are 800 pt in a 600 pt view: scrollable, but a page lands the reader within a viewport and a half of the top.
        let rig = await Rig.make(count: 300, rowHeight: 40)
        await rig.scrollToTop()
        await rig.idle(0.6)
        let afterFirst = rig.rows
        #expect(afterFirst > 20)
        await rig.gesture(to: 0)
        await rig.idle(0.6)
        await rig.gesture(to: 0)
        await rig.idle(0.6)
        #expect(rig.rows > afterFirst, "another upward move at the top asks again (rows \(afterFirst) -> \(rig.rows))")
    }

    @Test func aWholeConversationIsReachedFromTheTopOfAShortWindow() async {
        let rig = await Rig.make(count: 60, rowHeight: 40)
        for _ in 0..<8 {
            await rig.scrollToTop()
            await rig.idle(0.5)
            if rig.rows == 60 { break }
        }
        #expect(rig.rows == 60, "every earlier message loads (rows \(rig.rows))")
    }

    // MARK: Nothing earlier

    @Test func aConversationOfOneWindowShowsNoLoadingRow() async {
        let rig = await Rig.make(count: 20, rowHeight: 12)
        await rig.idle(0.6)
        #expect(rig.rows == 20)
        let few = await Rig.make(count: 5, rowHeight: 12)
        await few.idle(0.6)
        #expect(few.rows == 5)
        let one = await Rig.make(count: 21, rowHeight: 12)
        await one.idle(1)
        #expect(one.rows == 21, "the single held-back item loads and the row goes (rows \(one.rows))")
    }

    // MARK: While other things happen

    @Test func aPageDueWhileAReplyStreamsStillLoads() async {
        let rig = await Rig.make(count: 300, rowHeight: 12)
        for _ in 0..<10 {
            await rig.append(1)
            await rig.idle(0.2)
        }
        await rig.idle(1)
        #expect(rig.rows > 20, "(rows \(rig.rows))")
        #expect(rig.rows <= rig.count)
    }

    @Test func twoGesturesInARowLoadOnePagePerArrival() async {
        let rig = await Rig.make(count: 300, rowHeight: 120)
        await rig.scrollToTop()
        await rig.gesture(to: 0, steps: 2)
        await rig.idle(0.6)
        #expect(rig.rows >= 40 && rig.rows <= 80, "(rows \(rig.rows))")
    }

    @Test func switchingConversationWhileAPageIsDueStartsFromTheNewestPage() async {
        let rig = await Rig.make(count: 300, rowHeight: 12)
        await rig.idle(0.1)
        await rig.switchSession(count: 300)
        #expect(rig.rows == 20, "a new conversation shows its newest page (rows \(rig.rows))")
        await rig.idle(1.5)
        #expect(rig.rows > 20, "and fills the view as the first did (rows \(rig.rows))")
        await rig.switchSession(count: 8)
        await rig.idle(0.6)
        #expect(rig.rows == 8)
    }

    // MARK: Cost

    @Test func theViewIsQuietOnceItIsNotLoading() async {
        let rig = await Rig.make(count: 300, rowHeight: 120)
        await rig.idle(0.8)
        let start = rig.host.layouts
        await rig.idle(2)
        let turns = rig.host.layouts - start
        #expect(turns <= 4, "a window with older items held back lays out ~nothing at rest (\(turns) layout turns in 2 s)")
    }

    @Test func theViewIsQuietOnceAShortWindowIsFilled() async {
        let rig = await Rig.make(count: 300, rowHeight: 12)
        await rig.idle(2.5)
        let start = rig.host.layouts
        await rig.idle(2)
        let turns = rig.host.layouts - start
        #expect(turns <= 4, "no mark runs once the view is full (\(turns) layout turns in 2 s)")
    }

    // MARK: The rules

    @Test func theTopInViewIsDueOnlyWhenOlderItemsAreHeldBackAndNobodyIsScrolling() async {
        func due(hidden: Int = 280, top: CGFloat = 18, viewport: CGFloat = 600, live: Bool = false) -> Bool {
            ConversationFill.isDue(hiddenOlder: hidden, topOffset: top, viewportHeight: viewport, isLiveScrolling: live)
        }
        #expect(due())
        #expect(due(top: 0.5))
        #expect(!due(hidden: 0))
        #expect(!due(top: -40), "the top is above the view")
        #expect(!due(viewport: 0), "the view is not measured yet")
        #expect(!due(live: true), "a reader is scrolling: their arrival decides")
        #expect(!due(top: .infinity))
    }

    @Test func aFillLoadsWhateverThePhaseButNotWhileAPageIsOnItsWay() async {
        var paging = ConversationPaging()
        let first = paging.fill()
        #expect(first == 1)
        #expect(paging.fill() == nil, "a page is on its way")
        paging.pageDone(generation: 1, offsetFromTop: 0, viewportHeight: 600)
        #expect(paging.phase == .waitingForDeparture)
        #expect(paging.fill() == 2, "waiting for a departure that cannot come is the stuck state")
        paging.pageDone(generation: 2, offsetFromTop: 0, viewportHeight: 600, placed: false)
        #expect(paging.phase == .armed)
    }
}
