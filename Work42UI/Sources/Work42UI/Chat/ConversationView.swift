// ConversationView.swift — the shared scrolling conversation (WOR-235).
//
// One component for the agent chat and the meeting transcript. It owns everything about a long,
// growing, bottom-anchored list so no consumer re-implements it:
//
//   • Windowing. Only the newest `renderCount` items are laid out (starts at one page). The rest
//     load automatically, a page at a time, when the user scrolls within a viewport of the top;
//     the previously topmost row stays under the pointer (no "Show earlier" button).
//   • Bottom pinning. The view starts at, and follows, the newest item while the user is at the
//     bottom. Scrolled up, it never moves; a "Jump to latest" pill counts what arrived.
//   • Labels. With three or more actors every non-me run is labeled with a `GlassAvatar`, a name
//     and a time; with two it is sides only (see `ConversationLayout`).
//
// The scroll machinery is lifted from `Flow42ChatView` (the plain-VStack, `defaultScrollAnchor`,
// live-scroll-gesture design and its hard-won lessons are preserved on purpose).

#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif
import SwiftUI

// MARK: - Public model

/// Who an item belongs to, as the avatar and name to draw.
public struct ConversationActor: Sendable, Hashable {
    /// Stable identity. Items with equal ids are the same actor.
    public let id: String
    public let name: String
    public let initials: String
    /// The plain colour of this actor's avatar glass, initials and name.
    public let color: Color
    /// True for the local user: trailing edge, accent bubble, never labeled in automatic mode.
    public let isMe: Bool
    /// A profile photo shown in the avatar's glass ring instead of the initials, when there is one.
    public let imageURL: URL?
    /// True when the actor's messages sit in a bubble tinted with `color` (a person in the session), instead of the neutral one.
    public let tintsBubble: Bool

    public init(id: String, name: String, initials: String, color: Color, isMe: Bool) {
        self.init(id: id, name: name, initials: initials, color: color, isMe: isMe, imageURL: nil)
    }

    public init(
        id: String, name: String, initials: String, color: Color, isMe: Bool, imageURL: URL?, tintsBubble: Bool = false
    ) {
        self.id = id
        self.name = name
        self.initials = initials
        self.color = color
        self.isMe = isMe
        self.imageURL = imageURL
        self.tintsBubble = tintsBubble
    }
}

/// What a row builder needs to know about where its item sits.
public struct ConversationRowContext: Sendable {
    /// The item's actor; nil for items that belong to no one (system events, tool cards).
    public let actor: ConversationActor?
    /// True once the conversation has three or more actors.
    public let labeled: Bool
    /// True when the item is the first of a run from the same actor.
    public let isRunStart: Bool
    public let date: Date?
    /// True when my own runs are labeled too (`ConversationLabels.always`).
    public let labelsMe: Bool

    public init(actor: ConversationActor?, labeled: Bool, isRunStart: Bool, date: Date?) {
        self.init(actor: actor, labeled: labeled, isRunStart: isRunStart, date: date, labelsMe: false)
    }

    public init(actor: ConversationActor?, labeled: Bool, isRunStart: Bool, date: Date?, labelsMe: Bool) {
        self.actor = actor
        self.labeled = labeled
        self.isRunStart = isRunStart
        self.date = date
        self.labelsMe = labelsMe
    }

    /// Avatar, name and time belong with this item: labeled mode and first of a run, and either not
    /// me or my runs are labeled too.
    public var showsLabel: Bool {
        guard labeled, isRunStart, let actor else { return false }
        return !actor.isMe || labelsMe
    }
}

// MARK: - Bubble helper

/// A `ChatBubble` placed according to a `ConversationRowContext`: me trailing in accent, others
/// leading and neutral. In labeled mode a run's first item carries the avatar, coloured name and
/// time, and its continuation lines are indented to line up under the first.
public struct ConversationBubble<Content: View>: View {
    let context: ConversationRowContext
    let avatarSize: CGFloat
    @ViewBuilder let content: () -> Content

    public init(
        context: ConversationRowContext,
        avatarSize: CGFloat = 32,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.context = context
        self.avatarSize = avatarSize
        self.content = content
    }

    private static var timeFormatter: DateFormatter { conversationTimeFormatter }

    public var body: some View {
        if let actor = context.actor, actor.isMe {
            if context.labeled && context.labelsMe {
                mineLabeled(actor)
            } else {
                ChatBubble(side: .trailing, style: .accent, content: content)
            }
        } else if context.labeled, let actor = context.actor {
            HStack(alignment: .top, spacing: 8) {
                if context.showsLabel {
                    Work42Avatar(
                        initials: actor.initials, color: actor.color, imageURL: actor.imageURL, size: .nearest(to: avatarSize))
                } else {
                    Color.clear.frame(width: avatarSize, height: 1)
                }
                VStack(alignment: .leading, spacing: 0) {
                    if context.showsLabel {
                        caption(actor, nameFirst: true).padding(.horizontal, 6).padding(.top, 2)
                    }
                    ChatBubble(side: .leading, style: Self.style(for: actor), content: content)
                        .transformEnvironment(\.chatBubbleContainerWidth) { $0 = $0 > 0 ? max(1, $0 - avatarSize - 8) : 0 }
                }
            }
        } else {
            ChatBubble(side: .leading, style: Self.style(for: context.actor), content: content)
        }
    }

    /// The bubble of someone else: tinted with their colour when they ask for it (a person in the session), else neutral.
    private static func style(for actor: ConversationActor?) -> ChatBubbleStyle {
        if let actor, actor.tintsBubble { return .speaker(actor.color) }
        return .neutral
    }

    /// My run in a conversation that labels everyone: the time and my name above the bubble, my
    /// avatar to its right; continuation lines keep a same-width gap so they line up.
    private func mineLabeled(_ actor: ConversationActor) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Spacer(minLength: 0)
            VStack(alignment: .trailing, spacing: 0) {
                if context.showsLabel {
                    caption(actor, nameFirst: false).padding(.horizontal, 6).padding(.top, 2)
                }
                ChatBubble(side: .trailing, style: .accent, content: content)
                    .transformEnvironment(\.chatBubbleContainerWidth) { $0 = $0 > 0 ? max(1, $0 - avatarSize - 8) : 0 }
            }
            if context.showsLabel {
                Work42Avatar(initials: actor.initials, color: actor.color, imageURL: actor.imageURL, size: .nearest(to: avatarSize))
            } else {
                Color.clear.frame(width: avatarSize, height: 1)
            }
        }
    }

    /// Name and time, in reading order for the side: name then time on the leading side, time then
    /// name on the trailing side.
    private func caption(_ actor: ConversationActor, nameFirst: Bool) -> some View {
        let name = Text(actor.name)
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(actor.color)
        return HStack(spacing: 6) {
            if nameFirst { name }
            if let date = context.date {
                Text(date, formatter: Self.timeFormatter)
                    .font(.system(size: 11))
                    .foregroundStyle(Color.secondary)
            }
            if !nameFirst { name }
        }
    }
}

// MARK: - Message row

/// The measurements every conversation row shares, so the chat and the transcript line up.
public enum ConversationMetrics {
    /// Diameter of a run's avatar.
    public static let avatarSize: CGFloat = ChatMetrics.avatarSize
    /// Gap between the avatar and the name.
    public static let avatarGap: CGFloat = ChatMetrics.avatarGap
    /// Space between a run's header and its first line.
    public static let headerToBody: CGFloat = ChatMetrics.headerToBody
    /// Tight space between consecutive lines of one run, for transcripts that want it (meet42).
    public static let lineSpacing: CGFloat = 6
    /// Inner padding of my accent card.
    public static let cardHorizontalPadding: CGFloat = ChatMetrics.myCardPadding.leading
    public static let cardVerticalPadding: CGFloat = ChatMetrics.myCardPadding.top
}

/// One message, laid out the same in the agent chat and the meeting transcript (WOR-420):
///
///   • Mine: an accent card on the trailing edge, hugging its text (up to 75% of the row), no header.
///   • Anyone else: on the first line of a run, a small avatar (the agent's provider logo, or
///     coloured initials), the name and the time; the lines start at the leading edge, flush with the avatar.
///   • No actor (a system line): the content as is.
///
/// Deliberately cheap per row: a flat circle instead of glass, no bubble around other people's
/// lines and no per-row measuring, so a long conversation scrolls without per-row overhead.
public struct ConversationMessageRow<Content: View>: View {
    let context: ConversationRowContext
    let logo: Image?
    let detail: AnyView?
    let bubble: Bool
    let onOpenName: (() -> Void)?
    @ViewBuilder let content: () -> Content

    @Environment(\.colorScheme) private var colorScheme
    /// The row width `ConversationView` measured once for the list (0 outside one: no cap).
    @Environment(\.chatBubbleContainerWidth) private var containerWidth

    /// - Parameters:
    ///   - context: Where the item sits (from `ConversationView`'s row builder).
    ///   - logo: Drawn in the avatar instead of the initials (the agent's provider mark).
    ///   - content: The message body. For my card, pad it with the `ConversationMetrics` card padding.
    public init(
        context: ConversationRowContext,
        logo: Image? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.init(context: context, logo: logo, detail: nil, bubble: false, onOpenName: nil, content: content)
    }

    /// A message from another participant, captioned and set apart from this chat's own agent.
    ///
    /// - Parameters:
    ///   - detail: Drawn between the name and the time, in the header: where the message came from (the model,
    ///     and the session when it is another one).
    ///   - bubble: Sets the body in the neutral leading bubble the meeting transcript uses for another speaker.
    ///   - onOpenName: Makes the name a plain button (it opens whatever the participant is).
    public init(
        context: ConversationRowContext,
        logo: Image?,
        detail: AnyView?,
        bubble: Bool,
        onOpenName: (() -> Void)?,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.context = context
        self.logo = logo
        self.detail = detail
        self.bubble = bubble
        self.onOpenName = onOpenName
        self.content = content
    }

    public var body: some View {
        if let actor = context.actor {
            if actor.isMe {
                // My card sits on the trailing edge and hugs its text, up to three quarters of the row.
                content()
                    .foregroundStyle(DT.accentForeground)
                    .environment(\.chatBubbleForegroundColor, DT.accentForeground)
                    .background(
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(DT.systemAccent.opacity(0.15))
                    )
                    .frame(maxWidth: containerWidth > 0 ? containerWidth * 0.75 : nil, alignment: .trailing)
                    .frame(maxWidth: .infinity, alignment: .trailing)
            } else {
                VStack(alignment: .leading, spacing: ConversationMetrics.headerToBody) {
                    if context.isRunStart { header(actor) }
                    if bubble {
                        // The same neutral tint and 12 pt corner as `ChatBubble` (`.neutral`), hugging its
                        // text up to 85% of the row, so another participant reads apart from this chat's agent.
                        content()
                            .padding(.horizontal, ConversationMetrics.cardHorizontalPadding)
                            .padding(.vertical, ConversationMetrics.cardVerticalPadding)
                            .background(
                                RoundedRectangle(cornerRadius: 12, style: .continuous)
                                    .fill(Color.secondary.opacity(0.10))
                            )
                            .frame(maxWidth: containerWidth > 0 ? containerWidth * 0.85 : nil, alignment: .leading)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        content()
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        } else {
            content()
        }
    }

    private func header(_ actor: ConversationActor) -> some View {
        HStack(spacing: ConversationMetrics.avatarGap) {
            ConversationAvatar(actor: actor, logo: logo)
            // The name in the actor's colour, like the avatar (resolved so near-black stays legible).
            nameView(actor)
            if let detail { detail }
            if let date = context.date {
                Text(conversationTimeFormatter.string(from: date))
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
    }

    /// The actor's name; a plain button when the host says what opening it does.
    @ViewBuilder
    private func nameView(_ actor: ConversationActor) -> some View {
        let name = Text(actor.name)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(DT.resolveChipTint(actor.color, colorScheme: colorScheme).foreground)
            .lineLimit(1)
        if let onOpenName {
            Button(action: onOpenName) { name }
                .buttonStyle(.plain)
        } else {
            name
        }
    }
}

/// The avatar of a run's header: the shared `Work42Avatar`, an agent's (the template provider logo in the actor's
/// colour) when there is a logo and no photo, else the person's (photo or initials).
struct ConversationAvatar: View {
    let actor: ConversationActor
    let logo: Image?

    var body: some View {
        let size = Work42AvatarSize.nearest(to: ConversationMetrics.avatarSize)
        if let logo, actor.imageURL == nil {
            Work42Avatar(agentMark: logo, tint: actor.color, size: size)
        } else {
            Work42Avatar(initials: actor.initials, color: actor.color, imageURL: actor.imageURL, size: size)
        }
    }
}

private let conversationTimeFormatter: DateFormatter = {
    let f = DateFormatter()
    f.dateStyle = .none
    f.timeStyle = .short
    return f
}()

// MARK: - Date divider

/// The thin centred divider shown where two items are five or more minutes apart.
public struct ConversationDateDivider: View {
    let label: String

    public init(label: String) { self.label = label }

    /// "5 min. ago", "2 hr. ago": the agent chat's label.
    public nonisolated static func relativeLabel(for date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: date, relativeTo: Date())
    }

    /// "Today · 9:30", "Yesterday · 9:30", "Mon, Oct 26 · 9:30": the day and the clock time, the
    /// default divider of every conversation.
    public nonisolated static func dayClockLabel(for date: Date) -> String {
        dayClockLabel(for: date, now: Date(), calendar: .current)
    }

    nonisolated static func dayClockLabel(for date: Date, now: Date, calendar: Calendar) -> String {
        let clock = DateFormatter()
        clock.calendar = calendar
        clock.timeZone = calendar.timeZone
        clock.dateStyle = .none
        clock.timeStyle = .short
        let day: String
        if calendar.isDate(date, inSameDayAs: now) {
            day = "Today"
        } else if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
                  calendar.isDate(date, inSameDayAs: yesterday) {
            day = "Yesterday"
        } else {
            let f = DateFormatter()
            f.calendar = calendar
            f.timeZone = calendar.timeZone
            f.setLocalizedDateFormatFromTemplate(
                calendar.isDate(date, equalTo: now, toGranularity: .year) ? "EEEMMMd" : "EEEMMMdyyyy"
            )
            day = f.string(from: date)
        }
        return "\(day) \u{00B7} \(clock.string(from: date))"
    }

    /// "10:42 AM": a clock time, for recorded meetings that are read after the fact.
    public nonisolated static func clockLabel(for date: Date) -> String {
        let f = DateFormatter()
        f.dateStyle = .none
        f.timeStyle = .short
        return f.string(from: date)
    }

    public var body: some View {
        HStack(spacing: 10) {
            Rectangle().fill(.primary.opacity(0.07)).frame(height: 1)
            Text(label.uppercased())
                .font(.system(size: DT.f10, weight: .semibold))
                .tracking(0.8)
                .foregroundStyle(.tertiary)
            Rectangle().fill(.primary.opacity(0.07)).frame(height: 1)
        }
    }
}

// MARK: - Scroll probes (lifted from Flow42ChatView)

/// Distance (pt) from the bottom anchor's bottom edge to the viewport's bottom edge. ~0 or
/// negative means pinned. macOS-14 safe: GeometryReader plus PreferenceKey, not
/// `onScrollGeometryChange`. Reducing with `min` coalesces to a single reported frame.
private struct ConversationBottomDistanceKey: PreferenceKey {
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = min(value, nextValue())
    }
}

/// The content top's Y in the scroll viewport's space: 0 at the very top, `-offset` when scrolled.
private struct ConversationTopOffsetKey: PreferenceKey {
    static let defaultValue: CGFloat = .infinity
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = min(value, nextValue())
    }
}

#if canImport(AppKit)
/// Tells the view when the USER is scrolling, as opposed to our own `scrollTo` or content changes
/// shifting the distance: only a real gesture may unpin the view or arm the older-page load.
///
/// Two sources, because macOS posts live-scroll notifications only for gestures with phases
/// (trackpad, Magic Mouse, dragging the scrollbar thumb) and NOT for a plain mouse wheel:
///   • `NSScrollView`'s will-start / did-end live-scroll notifications, for those gestures;
///   • a local `NSEvent` monitor for wheel events that land inside this scroll view, for a mouse
///     wheel (a burst of wheel events counts as one scroll that ends 0.25s after the last).
/// A programmatic scroll posts neither, so "only the user can unpin" still holds. Every historical
/// "jumps off the bottom" bug in the chat traced back to using distance as a proxy for intent.
private struct ConversationLiveScrollProbe: NSViewRepresentable {
    let scroller: ConversationScroller
    let onLiveScrollChange: (Bool) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ProbeView()
        view.scroller = scroller
        view.onLiveScrollChange = onLiveScrollChange
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? ProbeView)?.onLiveScrollChange = onLiveScrollChange
    }

    private final class ProbeView: NSView {
        var onLiveScrollChange: ((Bool) -> Void)?
        var scroller: ConversationScroller?
        // `deinit` is nonisolated, so these tokens are `nonisolated(unsafe)`: removal is thread-safe
        // and they are opaque and never mutated concurrently.
        nonisolated(unsafe) private var observers: [any NSObjectProtocol] = []
        nonisolated(unsafe) private var wheelMonitor: Any?
        private weak var foundScrollView: NSScrollView?
        private var wheelActive = false
        private var wheelEnd: DispatchWorkItem?

        /// How long after the last wheel event the scroll is considered over.
        private static let wheelIdle: TimeInterval = 0.25

        // Observe only: never take part in hit testing.
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil else {
                // Left its window: stop watching, so a torn-down view never keeps a monitor alive.
                removeWheelMonitor()
                endWheel()
                return
            }
            if wheelMonitor == nil {
                wheelMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    MainActor.assumeIsolated { self?.handleWheel(event) }
                    return event
                }
            }
            bindScrollViewIfNeeded()
        }

        // The scroll view may not exist yet when this view first joins the window; try again as
        // layout settles.
        override func layout() {
            super.layout()
            bindScrollViewIfNeeded()
        }

        /// The `NSScrollView` this probe belongs to: the one it is inside. The probe is a background of the scroll CONTENT, so
        /// `enclosingScrollView` is the conversation's own scroller, never a scroller nested in a row (WOR-553).
        private func resolveScrollView() -> NSScrollView? {
            foundScrollView ?? enclosingScrollView
        }

        private func bindScrollViewIfNeeded() {
            guard foundScrollView == nil, let scrollView = resolveScrollView() else { return }
            foundScrollView = scrollView
            scroller?.scrollView = scrollView
            let center = NotificationCenter.default
            observers = [
                center.addObserver(
                    forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onLiveScrollChange?(true) }
                },
                center.addObserver(
                    forName: NSScrollView.didEndLiveScrollNotification, object: scrollView, queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.onLiveScrollChange?(false) }
                },
            ]
        }

        private func handleWheel(_ event: NSEvent) {
            guard event.window === window else { return }
            // Phased events (trackpad, Magic Mouse) already post live-scroll notifications.
            guard event.phase.isEmpty, event.momentumPhase.isEmpty else { return }
            bindScrollViewIfNeeded()
            // Only a wheel over THIS scroll view: scrolling another tile must not unpin this one.
            guard let scrollView = foundScrollView,
                  scrollView.bounds.contains(scrollView.convert(event.locationInWindow, from: nil)) else { return }
            if !wheelActive {
                wheelActive = true
                onLiveScrollChange?(true)
            }
            wheelEnd?.cancel()
            let end = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.endWheel() }
            }
            wheelEnd = end
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.wheelIdle, execute: end)
        }

        private func endWheel() {
            wheelEnd?.cancel()
            wheelEnd = nil
            guard wheelActive else { return }
            wheelActive = false
            onLiveScrollChange?(false)
        }

        private func removeWheelMonitor() {
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
            wheelMonitor = nil
        }

        deinit {
            let center = NotificationCenter.default
            observers.forEach { center.removeObserver($0) }
            if let wheelMonitor { NSEvent.removeMonitor(wheelMonitor) }
        }
    }
}
#else
private struct ConversationLiveScrollProbe: UIViewRepresentable {
    let scroller: ConversationScroller
    let onLiveScrollChange: (Bool) -> Void

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.scroller = scroller
        view.onLiveScrollChange = onLiveScrollChange
        return view
    }

    func updateUIView(_ view: ProbeView, context: Context) {
        view.onLiveScrollChange = onLiveScrollChange
    }

    /// Reports a finger on the conversation's own scroll view (drag, then the fling that follows), and nothing
    /// for our own `scrollTo` or content changes, so only a real gesture can unpin the view.
    final class ProbeView: UIView {
        var onLiveScrollChange: ((Bool) -> Void)?
        var scroller: ConversationScroller?
        private weak var scrollView: UIScrollView?
        private var tracking = false
        private var rest: Task<Void, Never>?

        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { nil }
        override func didMoveToWindow() { super.didMoveToWindow(); bind() }
        override func layoutSubviews() { super.layoutSubviews(); bind() }

        private func bind() {
            guard scrollView == nil else { return }
            var view: UIView? = superview
            while let candidate = view, !(candidate is UIScrollView) { view = candidate.superview }
            guard let scroll = view as? UIScrollView else { return }
            scrollView = scroll
            scroller?.scrollView = scroll
            scroll.panGestureRecognizer.addTarget(self, action: #selector(panChanged(_:)))
        }

        @objc private func panChanged(_ gesture: UIPanGestureRecognizer) {
            switch gesture.state {
            case .began:
                rest?.cancel()
                if !tracking { tracking = true; onLiveScrollChange?(true) }
            case .ended, .cancelled, .failed:
                waitForRest()
            default:
                break
            }
        }

        private func waitForRest() {
            rest?.cancel()
            rest = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, let scroll = self.scrollView else { return }
                    if !(scroll.isDragging || scroll.isDecelerating) { break }
                    try? await Task.sleep(for: .milliseconds(50))
                }
                guard !Task.isCancelled, let self, self.tracking else { return }
                self.tracking = false
                self.onLiveScrollChange?(false)
            }
        }
    }
}
#endif

/// Where the host hears about page loads (the app writes them to its perf log); nil elsewhere.
public enum ConversationDiagnostics {
    nonisolated(unsafe) public static var sink: ((String) -> Void)?
    static func note(_ message: @autoclosure () -> String) { sink?(message()) }

    /// Where the host hears how long the conversation's own main-thread work took, as (name, ms); nil when nobody listens
    /// (the app feeds its chat frame ledger from here while a stretch runs, WOR-555). One nil check otherwise.
    nonisolated(unsafe) public static var timingSink: ((String, Double) -> Void)?

    /// How many rows the conversation has laid out right now, for the hitch record.
    nonisolated(unsafe) public static var windowRows = 0

    static func timed<T>(_ name: String, _ body: () -> T) -> T {
        guard let timingSink else { return body() }
        let start = DispatchTime.now().uptimeNanoseconds
        let result = body()
        timingSink(name, Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        return result
    }
}

#if canImport(AppKit)
/// Holds the reader's place while an older page lands above the viewport (WOR-553).
///
/// The old restore captured AFTER the window had changed, found its scroll view by searching the view tree (it could pick
/// a scroller nested in a row), applied once, and let a timer count a failure as success. This holds the distance from the
/// bottom of the content through EVERY layout of the load: it is captured synchronously, before the window grows, from the
/// scroll view the probe sits in; it is re-applied the moment the document's frame changes (KVO, so in the same pass as the
/// layout, before the next display) and by a per-frame loop for as long as the content keeps changing; it ends only when the
/// content has been still after at least one correction (`ConversationHold`), and it says so in the diagnostics when it
/// could not hold the place.
@MainActor
private final class ConversationScroller {
    weak var scrollView: NSScrollView?
    private var distanceFromBottom: CGFloat?
    private var lastHeight: CGFloat = 0
    private var applied = 0
    private var idleTicks = 0
    private var startedAt: CFTimeInterval = 0
    private var generation = 0
    private var onFinish: ((Int, String) -> Void)?
    private var frameObservation: NSKeyValueObservation?
    private var frameObserver: (any NSObjectProtocol)?
    private var loop: Task<Void, Never>?

    var isHolding: Bool { distanceFromBottom != nil }

    private func offsetFromTop(_ scrollView: NSScrollView, _ doc: NSView) -> CGFloat {
        let clip = scrollView.contentView
        // Flipped documents measure the offset from the top; unflipped ones from the bottom.
        return doc.isFlipped ? clip.bounds.origin.y : doc.frame.height - clip.bounds.maxY
    }

    /// Call synchronously, BEFORE the window grows. False when there is no scroll view to hold the place in.
    @discardableResult
    func begin(generation: Int, onFinish: @escaping (Int, String) -> Void) -> Bool {
        finish(outcome: nil)
        guard let scrollView, let doc = scrollView.documentView else {
            ConversationDiagnostics.note("page load #\(generation): failed: no scroll view to hold the place")
            return false
        }
        let clip = scrollView.contentView
        let top = offsetFromTop(scrollView, doc)
        self.generation = generation
        self.onFinish = onFinish
        distanceFromBottom = doc.frame.height - (top + clip.bounds.height)
        lastHeight = doc.frame.height
        applied = 0
        idleTicks = 0
        startedAt = CACurrentMediaTime()
        doc.postsFrameChangedNotifications = true
        // The document's frame is key-value observable and set synchronously by layout: this runs in the same pass.
        frameObservation = doc.observe(\.frame, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.contentChanged() }
        }
        frameObserver = NotificationCenter.default.addObserver(
            forName: NSView.frameDidChangeNotification, object: doc, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.contentChanged() }
        }
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                if Task.isCancelled { return }
                self?.tick()
            }
        }
        ConversationDiagnostics.note(
            "page load #\(generation): capture doc=\(Int(doc.frame.height)) offset=\(Int(top)) view=\(Int(clip.bounds.height)) "
            + "fromBottom=\(Int(distanceFromBottom ?? 0))")
        return true
    }

    /// The reader started a new gesture: stop holding.
    func readerBegan() {
        guard isHolding else { return }
        finish(outcome: "cancelled: the reader scrolled")
    }

    func cancel() {
        finish(outcome: nil)
    }

    private func contentChanged() {
        guard isHolding, let scrollView, let doc = scrollView.documentView, doc.frame.height != lastHeight else { return }
        apply(scrollView, doc)
    }

    private func apply(_ scrollView: NSScrollView, _ doc: NSView) {
        ConversationDiagnostics.timed("chat.hold.apply") { applyNow(scrollView, doc) }
    }

    private func applyNow(_ scrollView: NSScrollView, _ doc: NSView) {
        guard let distance = distanceFromBottom else { return }
        let clip = scrollView.contentView
        let height = doc.frame.height
        let wanted = ConversationHold.offset(documentHeight: height, viewportHeight: clip.bounds.height, distanceFromBottom: distance)
        let current = offsetFromTop(scrollView, doc)
        let y = doc.isFlipped ? wanted : height - clip.bounds.height - wanted
        if abs(current - wanted) > 0.5 {
            clip.scroll(to: NSPoint(x: clip.bounds.origin.x, y: y))
            scrollView.reflectScrolledClipView(clip)
        }
        applied += 1
        idleTicks = 0
        ConversationDiagnostics.note(
            "page load #\(generation): apply \(applied) doc \(Int(lastHeight))->\(Int(height)) offset \(Int(current))->\(Int(wanted))")
        lastHeight = height
    }

    private func tick() {
        guard isHolding, let scrollView, let doc = scrollView.documentView else { return }
        let changed = doc.frame.height != lastHeight
        if !changed { idleTicks += 1 }
        switch ConversationHold.step(
            contentChanged: changed, applied: applied, idleTicks: idleTicks,
            elapsed: CACurrentMediaTime() - startedAt, readerScrolling: false
        ) {
        case .apply: apply(scrollView, doc)
        case .keepWaiting: break
        case .settled: finish(outcome: "settled after \(applied) apply, error \(Int(abs(currentDistanceError(scrollView, doc))))")
        case .gaveUp: finish(outcome: "failed: no layout change arrived, the place was not held")
        case .cancelled: finish(outcome: "cancelled")
        }
    }

    /// How far the distance from the bottom is from the held one now (0 when the hold is exact).
    private func currentDistanceError(_ scrollView: NSScrollView, _ doc: NSView) -> CGFloat {
        guard let distance = distanceFromBottom else { return 0 }
        let now = doc.frame.height - (offsetFromTop(scrollView, doc) + scrollView.contentView.bounds.height)
        return now - distance
    }

    /// End the hold. `outcome` nil is a silent end (a new hold starts, or the conversation was reset).
    private func finish(outcome: String?) {
        guard isHolding || loop != nil else { return }
        loop?.cancel()
        loop = nil
        frameObservation?.invalidate()
        frameObservation = nil
        if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
        frameObserver = nil
        distanceFromBottom = nil
        let done = onFinish
        onFinish = nil
        if let outcome {
            ConversationDiagnostics.note("page load #\(generation): \(outcome)")
            done?(generation, outcome)
        }
    }
}
#else
@MainActor
private final class ConversationScroller {
    weak var scrollView: UIScrollView?
    private var distanceFromBottom: CGFloat?
    private var lastHeight: CGFloat = 0
    private var applied = 0
    private var idleTicks = 0
    private var startedAt: CFTimeInterval = 0
    private var generation = 0
    private var onFinish: ((Int, String) -> Void)?
    private var observation: NSKeyValueObservation?
    private var loop: Task<Void, Never>?

    var isHolding: Bool { distanceFromBottom != nil }

    @discardableResult
    func begin(generation: Int, onFinish: @escaping (Int, String) -> Void) -> Bool {
        finish(outcome: nil)
        guard let scrollView else {
            ConversationDiagnostics.note("page load #\(generation): failed: no scroll view to hold the place")
            return false
        }
        self.generation = generation
        self.onFinish = onFinish
        distanceFromBottom = scrollView.contentSize.height - (scrollView.contentOffset.y + scrollView.bounds.height)
        lastHeight = scrollView.contentSize.height
        applied = 0
        idleTicks = 0
        startedAt = CACurrentMediaTime()
        observation = scrollView.observe(\.contentSize, options: [.new]) { [weak self] _, _ in
            MainActor.assumeIsolated { self?.contentChanged() }
        }
        loop = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(16))
                if Task.isCancelled { return }
                self?.tick()
            }
        }
        return true
    }

    func readerBegan() {
        guard isHolding else { return }
        finish(outcome: "cancelled: the reader scrolled")
    }

    func cancel() { finish(outcome: nil) }

    private func contentChanged() {
        guard isHolding, let scrollView, scrollView.contentSize.height != lastHeight else { return }
        apply(scrollView)
    }

    private func apply(_ scrollView: UIScrollView) {
        guard let distance = distanceFromBottom else { return }
        let height = scrollView.contentSize.height
        let wanted = ConversationHold.offset(
            documentHeight: height, viewportHeight: scrollView.bounds.height, distanceFromBottom: distance)
        if abs(scrollView.contentOffset.y - wanted) > 0.5 {
            scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x, y: wanted)
        }
        applied += 1
        idleTicks = 0
        lastHeight = height
    }

    private func tick() {
        guard isHolding, let scrollView else { return }
        let changed = scrollView.contentSize.height != lastHeight
        if !changed { idleTicks += 1 }
        switch ConversationHold.step(
            contentChanged: changed, applied: applied, idleTicks: idleTicks,
            elapsed: CACurrentMediaTime() - startedAt, readerScrolling: false
        ) {
        case .apply: apply(scrollView)
        case .keepWaiting: break
        case .settled: finish(outcome: "settled after \(applied) apply")
        case .gaveUp: finish(outcome: "failed: no layout change arrived, the place was not held")
        case .cancelled: finish(outcome: "cancelled")
        }
    }

    private func finish(outcome: String?) {
        guard isHolding || loop != nil else { return }
        loop?.cancel()
        loop = nil
        observation?.invalidate()
        observation = nil
        distanceFromBottom = nil
        let done = onFinish
        onFinish = nil
        if let outcome {
            ConversationDiagnostics.note("page load #\(generation): \(outcome)")
            done?(generation, outcome)
        }
    }
}
#endif

/// Whether the older page the "Loading earlier…" row stands for is on its way: a page being placed, or one due because the top is in
/// view. The row animates its mark only while this holds and draws nothing otherwise (WOR-1082). A page's flag also clears itself
/// once a hold could have run its longest, so a finish that never reports cannot leave the mark going.
@MainActor @Observable
private final class ConversationEarlierState {
    private(set) var fillPending = false
    private(set) var pageGeneration: Int?
    var isLoading: Bool { fillPending || pageGeneration != nil }
    @ObservationIgnored private var guardTask: Task<Void, Never>?

    func setFillPending(_ pending: Bool) {
        if fillPending != pending { fillPending = pending }
    }

    func beginPage(_ generation: Int) {
        pageGeneration = generation
        guardTask?.cancel()
        guardTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(ConversationHold.maxDuration + 1))
            guard !Task.isCancelled, let self, self.pageGeneration == generation else { return }
            self.pageGeneration = nil
        }
    }

    func endPage(_ generation: Int) {
        guard pageGeneration == generation else { return }
        pageGeneration = nil
        guardTask?.cancel()
        guardTask = nil
    }

    func reset() {
        fillPending = false
        pageGeneration = nil
        guardTask?.cancel()
        guardTask = nil
    }
}

/// The row above the oldest rendered item while older ones are held back. It keeps its height whatever it shows, so a page that
/// starts or ends moves nothing; the 42 mark runs only while a page is on its way and is not in the tree otherwise.
private struct ConversationEarlierRow: View {
    let state: ConversationEarlierState

    var body: some View {
        let loading = state.isLoading
        HStack(spacing: 6) {
            ZStack {
                if loading { Loader42(style: .brand) }
            }
            .frame(width: Loader42.minimumSize, height: Loader42.minimumSize)
            Text("Loading earlier\u{2026}")
                .font(.system(size: DT.f11))
                .foregroundStyle(.tertiary)
        }
        .opacity(loading ? 1 : 0)
        .accessibilityHidden(!loading)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
    }
}

/// Latest probe readings, kept off `@State` so a scroll does not re-evaluate the body each frame.
@MainActor
private final class ConversationScrollMetrics {
    let scroller = ConversationScroller()
    var bottomDistance: CGFloat = .infinity
    var topOffset: CGFloat = .infinity
    /// When older pages may load (WOR-554): one per reader arrival at the top.
    var paging = ConversationPaging()
    /// The `renderCount` an append-driven growth is about to set. Growth from appended lines is not a page load.
    var appendGrowthTarget: Int?
    /// The pending trim back to one page after re-pinning; cancelled when the reader scrolls again.
    var trimTask: Task<Void, Never>?
    /// An older page asked of the host (`ConversationLoadMore`) and not yet arrived (WOR-642): what `items` looked like when it
    /// was asked for, so the page is recognised when it lands in front.
    var remote: RemoteRequest?
    /// What the host last offered through `.conversationLoadMore(_:)`, kept here for the paging methods.
    var loadMore: ConversationLoadMore?
    /// Until when our own animated scroll to a new turn runs: the pinned follow does not scroll to the bottom before then.
    var programmaticScrollUntil = Date.distantPast
    /// The wait before a page is loaded because the top is in view (`ConversationFill`); nil when none is due.
    var fillTask: Task<Void, Never>?
    /// Whether the "Loading earlier…" row is loading right now: what the row draws, kept off `@State` so only the row re-evaluates.
    let earlier = ConversationEarlierState()

    struct RemoteRequest {
        var generation: Int
        var firstID: AnyHashable?
        var count: Int
    }
}

// MARK: - Labels

/// When a conversation shows avatars, names and times.
public enum ConversationLabels: Sendable {
    /// Labeled once there are three or more distinct actors (counted over the whole conversation),
    /// and never labeling me: the agent chat.
    case automatic
    /// Every run is labeled whatever the number of actors, mine included: the meeting transcript,
    /// where who spoke is the point.
    case always
}

// MARK: - ConversationView

/// A bottom-anchored, windowed, auto-loading conversation list.
///
/// ```swift
/// ConversationView(
///     items: lines, pageSize: 100,
///     actor: { line in actor(for: line) },
///     date: { $0.date }
/// ) { line, context in
///     ConversationBubble(context: context) { Text(line.text) }
/// }
/// ```
@MainActor
public struct ConversationView<Item: Identifiable, Row: View, Footer: View>: View where Item.ID: Sendable {

    let items: [Item]
    let pageSize: Int
    let resetKey: AnyHashable
    let scrollToBottomTrigger: Int
    let rowSpacing: CGFloat
    let runSpacing: CGFloat?
    let labels: ConversationLabels
    let dividerLabel: (Date) -> String
    let actor: (Item) -> ConversationActor?
    let date: (Item) -> Date?
    let row: (Item, ConversationRowContext) -> Row
    let footer: () -> Footer

    /// - Parameters:
    ///   - items: The whole conversation, oldest first. Pass all of it; the view windows it.
    ///   - pageSize: Items laid out initially and added by each automatic load.
    ///   - resetKey: Changing it (a different session) resets to the newest page at the bottom.
    ///   - scrollToBottomTrigger: Bump to follow to the newest item (the user sent a message, a turn
    ///     finished). Only a reader at the bottom is moved: one who scrolled away keeps their place and
    ///     gets the Latest pill. It also trims the window back to one page.
    ///   - rowSpacing: Space between rows.
    ///   - runSpacing: Tighter space between consecutive items of one actor; nil keeps `rowSpacing`.
    ///   - labels: `.automatic` (labels from three actors, never mine) or `.always` (every run, mine too).
    ///   - dividerLabel: The text of a time divider.
    ///   - actor: The item's actor, or nil for items that are no one's (they neither count towards
    ///     labeled mode nor break a run).
    ///   - date: When the item happened (drives dividers and the label time).
    ///   - row: The row for an item. `ConversationBubble` does the standard placement.
    ///   - footer: Content after the last row and inside the scroll (typing indicator, queued messages).
    ///
    /// History the host keeps (the iPad's, where the Mac holds the older messages) is asked for with the
    /// `.conversationLoadMore(_:)` modifier on this view, not a parameter: a stored property or a changed init would break every
    /// plugin built against this SDK (see `PublicLayoutStabilityTests`).
    public init(
        items: [Item],
        pageSize: Int,
        resetKey: AnyHashable = 0,
        scrollToBottomTrigger: Int = 0,
        rowSpacing: CGFloat = ChatMetrics.turnSpacing,
        runSpacing: CGFloat? = ChatMetrics.blockSpacing,
        labels: ConversationLabels = .automatic,
        dividerLabel: @escaping (Date) -> String = ConversationDateDivider.dayClockLabel(for:),
        actor: @escaping (Item) -> ConversationActor?,
        date: @escaping (Item) -> Date?,
        @ViewBuilder row: @escaping (Item, ConversationRowContext) -> Row,
        @ViewBuilder footer: @escaping () -> Footer
    ) {
        self.items = items
        self.pageSize = max(1, pageSize)
        self.resetKey = resetKey
        self.scrollToBottomTrigger = scrollToBottomTrigger
        self.rowSpacing = rowSpacing
        self.runSpacing = runSpacing
        self.labels = labels
        self.dividerLabel = dividerLabel
        self.actor = actor
        self.date = date
        self.row = row
        self.footer = footer
        _renderCount = State(initialValue: max(1, pageSize))
    }

    // MARK: State

    @State private var renderCount: Int
    @State private var isPinnedToBottom = true
    @State private var isLiveScrolling = false
    @State private var viewportHeight: CGFloat = 0
    @State private var viewportWidth: CGFloat = 0
    @State private var lastItemCount = 0
    /// Item count when the user last was at the bottom; the pill shows `count - seenCount`.
    @State private var seenCount = 0
    /// Items shown when the user started scrolling. Appends are held back while a gesture is live and
    /// land when it ends: inserting rows mid-gesture re-lays out the stack and fights the scroll.
    @State private var heldCount: Int?
    @State private var metrics = ScrollMetrics()
    private var scroller: ConversationScroller { metrics.scroller }

    /// How many items are on screen: all of them, or the count held while the user scrolls.
    private var shownCount: Int { min(items.count, heldCount ?? items.count) }

    private typealias ScrollMetrics = ConversationScrollMetrics

    private static var scrollSpace: String { "conversationScroll" }
    private static var bottomAnchorID: String { "conversation-bottom-anchor" }
    private static var latestTurnAnchorID: String { "conversation-latest-turn-anchor" }
    /// The one ease-out scroll that takes a sent message to the top of the view.
    private static var turnScrollDuration: Double { 0.25 }
    /// The ease-out scroll that follows the host's reserved room appearing or going.
    private static var bottomRoomScrollDuration: Double { 0.3 }

    /// What can ask for a scroll: the host's trigger and the latest turn. Watched together so one update makes one scroll.
    private struct ScrollSignal: Equatable {
        var trigger: Int
        var latestTurn: AnyHashable?
        /// The host's reserved room (`conversationBottomRoom`).
        var room: CGFloat
        /// Another session: `resetKey`'s own handler places the view, with no animation.
        var reset: AnyHashable
    }
    /// Within this many points of the bottom edge counts as "at the bottom".
    private static var bottomPinThreshold: CGFloat { ConversationPinning.threshold }

    // MARK: Layout

    private struct RowKey {
        let index: Int
        let id: Item.ID
    }

    private struct Layout {
        var labeled: Bool
        var runStarts: Set<Item.ID>
        var dividers: Set<Item.ID>
        var actors: [Item.ID: ConversationActor]
    }

    private func layout(windowStart: Int) -> Layout {
        let always = labels == .always
        // Automatic labeled mode counts actors over the WHOLE conversation: it must not flip while
        // the user scrolls through history, and a late third speaker labels the earlier items too.
        // `.always` needs no count, so it only visits the window (the cost that matters on a
        // transcript of thousands of lines, redrawn on every appended line).
        var all: [ConversationEntry<Item.ID>] = []
        var actors: [Item.ID: ConversationActor] = [:]
        if always {
            for item in items[windowStart..<shownCount] {
                if let a = actor(item) { actors[item.id] = a }
            }
        } else {
            for (index, item) in items.prefix(shownCount).enumerated() {
                guard let a = actor(item) else { continue }
                all.append(ConversationEntry(id: item.id, actorID: a.id, isMe: a.isMe, date: nil))
                if index >= windowStart { actors[item.id] = a }
            }
        }
        // Runs and dividers are only needed for the window, plus one item before it so the first
        // rendered row knows whether it continues a run.
        let from = max(0, windowStart - 1)
        var windowActors: [ConversationEntry<Item.ID>] = []
        var windowDated: [ConversationEntry<Item.ID>] = []
        for item in items[from..<shownCount] {
            if let a = actor(item) {
                windowActors.append(ConversationEntry(id: item.id, actorID: a.id, isMe: a.isMe, date: nil))
            }
            windowDated.append(ConversationEntry(id: item.id, actorID: "", isMe: false, date: date(item)))
        }
        return Layout(
            labeled: always || ConversationLayout.labeledMode(entries: all),
            runStarts: ConversationLayout.runStarts(entries: windowActors),
            dividers: ConversationLayout.dividerBefore(entries: windowDated, leading: from == 0),
            actors: actors
        )
    }

    // MARK: Keeping the reader's place

    /// A page may load: hold the reader's place (captured now, before the window grows), then grow the window. With no
    /// scroll view to hold the place in, the paging state treats the page as finished.
    private func loadOlderPage(generation: Int) {
        metrics.earlier.beginPage(generation)
        let started = scroller.begin(generation: generation) { done, outcome in
            metrics.paging.pageDone(
                generation: done, offsetFromTop: max(0, -metrics.topOffset), viewportHeight: viewportHeight,
                placed: outcome.hasPrefix("settled"))
            metrics.earlier.endPage(done)
            // The page may have left the top in view, or the window still short of the view: the next one is due.
            scheduleFill()
        }
        if !started {
            metrics.paging.pageDone(
                generation: generation, offsetFromTop: max(0, -metrics.topOffset), viewportHeight: viewportHeight, placed: false)
            metrics.earlier.endPage(generation)
        }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) {
            renderCount = ConversationLayout.grownRenderCount(current: renderCount, pageSize: pageSize)
        }
    }

    /// The top of the window is in view while older items are held back: load a page, whatever the reader does or cannot do (WOR-1082).
    /// Evaluated on every layout, gesture end and page end; the page waits `ConversationFill.delay` and is checked again, so a
    /// mount that is still settling, or a scroll passing through the top, loads nothing.
    private func scheduleFill() {
        let due = ConversationFill.isDue(
            hiddenOlder: ConversationLayout.renderedStart(itemCount: shownCount, renderCount: renderCount),
            topOffset: metrics.topOffset, viewportHeight: viewportHeight, isLiveScrolling: isLiveScrolling)
        guard due else {
            metrics.fillTask?.cancel()
            metrics.fillTask = nil
            metrics.earlier.setFillPending(false)
            return
        }
        // One wait at a time: a layout while the top stays in view does not restart it.
        guard metrics.fillTask == nil else { return }
        metrics.earlier.setFillPending(true)
        metrics.fillTask = Task { @MainActor in
            try? await Task.sleep(for: ConversationFill.delay)
            guard !Task.isCancelled else { return }
            metrics.fillTask = nil
            metrics.earlier.setFillPending(false)
            let hidden = ConversationLayout.renderedStart(itemCount: shownCount, renderCount: renderCount)
            guard ConversationFill.isDue(
                hiddenOlder: hidden, topOffset: metrics.topOffset, viewportHeight: viewportHeight, isLiveScrolling: isLiveScrolling),
                let generation = metrics.paging.fill() else { return }
            ConversationDiagnostics.note("fill page #\(generation): top in view with \(hidden) older held back")
            loadOlderPage(generation: generation)
        }
    }

    /// The reader reached the top and everything held is shown: ask the host for an older page. Nothing is held yet; the reader's
    /// place is held once the page arrives (`remotePageArrived`), because the host may take longer than a hold runs.
    private func requestRemotePage(generation: Int) {
        metrics.remote = ConversationScrollMetrics.RemoteRequest(
            generation: generation, firstID: items.first.map { AnyHashable($0.id) }, count: items.count)
        metrics.loadMore?.load()
    }

    /// `items` changed at the front or the host finished: a page landed, or the request ended with nothing to show.
    private func remotePageArrived() {
        guard let request = metrics.remote else { return }
        let prepended = ConversationRemoteLoad.prepended(
            firstBefore: request.firstID, countBefore: request.count,
            firstNow: items.first.map { AnyHashable($0.id) }, countNow: items.count)
        guard let added = prepended else {
            // Still waiting: the request is out. Ended with nothing in front (it failed, or the host had nothing): the next
            // upward move may ask again.
            if !(metrics.loadMore?.isLoading ?? false) {
                metrics.remote = nil
                metrics.paging.pageDone(
                    generation: request.generation, offsetFromTop: max(0, -metrics.topOffset), viewportHeight: viewportHeight,
                    placed: false)
            }
            return
        }
        metrics.remote = nil
        // Hold the reader's place before the window grows to take the page in, exactly as for a page of what is held.
        let started = scroller.begin(generation: request.generation) { done, outcome in
            metrics.paging.pageDone(
                generation: done, offsetFromTop: max(0, -metrics.topOffset), viewportHeight: viewportHeight,
                placed: outcome.hasPrefix("settled"))
        }
        if !started {
            metrics.paging.pageDone(
                generation: request.generation, offsetFromTop: max(0, -metrics.topOffset), viewportHeight: viewportHeight,
                placed: false)
        }
        // Lines held back during a gesture are counted from the front: the page moves every index, so the held count moves with it.
        // The window itself grows with `shownCount` below, which keeps the rendered rows a superset (the new page is shown).
        if let held = heldCount { heldCount = held + added }
    }

    // MARK: Body

    /// The environment is read in a nested view, never here: a stored `@Environment` would change this struct's size.
    public var body: some View {
        ConversationLoadMoreReader { loadMore in
            ConversationLatestTurnReader { latestTurn in
                ConversationLatestTurnContextReader { context in
                    ConversationBottomRoomReader { room in
                        content(loadMore: loadMore, latestTurn: latestTurn, context: context, bottomRoom: room)
                    }
                }
            }
        }
    }

    /// One row: its date divider, the host's row, and the gap before it.
    @ViewBuilder
    private func rowView(_ key: RowKey, layout: Layout, windowStart: Int) -> some View {
        let item = items[key.index]
        let offset = key.index - windowStart
        let actor = layout.actors[item.id]
        let isRunStart = actor == nil || layout.runStarts.contains(item.id)
        let isFirst = offset == 0
        if layout.dividers.contains(item.id), let when = date(item) {
            ConversationDateDivider(label: dividerLabel(when))
                .padding(.top, isFirst ? 0 : rowSpacing)
        }
        row(item, ConversationRowContext(
            actor: actor, labeled: layout.labeled, isRunStart: isRunStart, date: date(item),
            labelsMe: labels == .always
        ))
        .id(item.id)
        .padding(.top, isFirst ? 0 : ConversationLayout.gapBefore(
            hasDivider: layout.dividers.contains(item.id), hasActor: actor != nil,
            isRunStart: isRunStart,
            previousIsMe: layout.actors[items[key.index - 1].id]?.isMe ?? false,
            rowSpacing: rowSpacing, runSpacing: runSpacing))
        // Rows land instantly: no insert/remove animation inside the list.
        .transition(.identity)
    }

    private func content(
        loadMore: ConversationLoadMore?, latestTurn: AnyHashable?, context: AnyHashable?, bottomRoom: CGFloat
    ) -> some View {
        // Kept for the paging methods, which are not passed it.
        metrics.loadMore = loadMore
        let shown = shownCount
        let windowStart = ConversationLayout.renderedStart(itemCount: shown, renderCount: renderCount)
        let hiddenOlder = windowStart
        // The ForEach iterates light keys (an index and an id), not `Item` values: SwiftUI copies
        // the data element on every placement pass, and for a multi-word enum that copy plus its
        // ARC traffic dominated a fast scroll in the agent chat. The row looks its item up.
        let rowKeys = (windowStart..<shown).map { RowKey(index: $0, id: items[$0].id) }
        let layout = ConversationDiagnostics.timed("chat.windowLayout") { self.layout(windowStart: windowStart) }
        ConversationDiagnostics.windowRows = rowKeys.count
        // The latest turn (a message the viewer sent and everything after it) gets a container as tall as the view.
        let latestStart = ConversationLatestTurn.start(of: latestTurn, in: rowKeys.map(\.id))
        let hasLatestTurn = latestStart != nil
        let latestRowIndex = latestStart.map { rowKeys[$0].index }
        // The rows kept in view above the latest turn start here: a context row only counts when it is rendered and before the turn.
        let contextRowIndex: Int? = {
            guard let latestRowIndex, let at = ConversationLatestTurn.start(of: context, in: rowKeys.map(\.id)) else { return nil }
            let index = rowKeys[at].index
            return index < latestRowIndex ? index : nil
        }()

        return ScrollViewReader { proxy in
            ScrollView {
                // A PLAIN VStack, deliberately. Under `defaultScrollAnchor(.bottom)` a LazyVStack
                // can place the viewport over unrealized rows (estimated heights) and render
                // nothing until a scroll forces realization: the blank-chat bug. The window keeps
                // this stack bounded (a page, growing only as the user reads history), so eager
                // layout is affordable and the bottom anchor always lands on real content. Do not
                // make this lazy without re-testing the blank-at-mount state.
                VStack(alignment: .leading, spacing: 0) {
                    Color.clear
                        .frame(height: 1)
                        .background(
                            GeometryReader { geo in
                                Color.clear.preference(
                                    key: ConversationTopOffsetKey.self,
                                    value: geo.frame(in: .named(Self.scrollSpace)).minY
                                )
                            }
                        )
                    if hiddenOlder > 0 {
                        ConversationEarlierRow(state: metrics.earlier)
                    }
                    // History the host keeps: its loader while a page is on its way, and why the last request failed.
                    if let loadMore, hiddenOlder == 0 {
                        if loadMore.isLoading {
                            Loader42(style: .brand)
                                .frame(width: 28, height: 28)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 8)
                        } else if let error = loadMore.error {
                            HStack(spacing: 8) {
                                Text(error)
                                    .font(.system(size: DT.f11))
                                    .foregroundStyle(.red)
                                Button("Retry") { loadMore.load() }
                                    .font(.system(size: DT.f11, weight: .semibold))
                                    .buttonStyle(.plain)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                        }
                    }
                    // ONE ForEach, whatever the latest turn is: no row ever changes parent, so a send moves only where the
                    // room starts. The layout adds the latest turn's room after the footer (real content, not padding: it
                    // stays when the reader scrolls up) so the reply grows into space that is already there.
                    ConversationStack(
                        latestMinHeight: hasLatestTurn
                            ? ConversationLatestTurn.minHeight(viewportHeight: viewportHeight, bottomRoom: bottomRoom) : nil,
                        bottomRoom: bottomRoom,
                        maxContext: viewportHeight * ConversationLatestTurn.contextFraction
                    ) {
                        ForEach(rowKeys, id: \.id) { key in
                            VStack(alignment: .leading, spacing: 0) {
                                rowView(key, layout: layout, windowStart: windowStart)
                            }
                            .conversationStackRole(
                                key.index == latestRowIndex ? .latestStart : key.index == contextRowIndex ? .contextStart : .row)
                        }
                        VStack(alignment: .leading, spacing: 0) { footer() }
                            .conversationStackRole(.footer)
                        Color.clear.frame(height: 0).id(Self.latestTurnAnchorID)
                            .conversationStackRole(.anchor)
                    }
                    Color.clear
                        .frame(height: 6)
                        .id(Self.bottomAnchorID)
                        .background(
                            GeometryReader { anchor in
                                Color.clear.preference(
                                    key: ConversationBottomDistanceKey.self,
                                    value: anchor.frame(in: .named(Self.scrollSpace)).maxY - viewportHeight
                                )
                            }
                        )
                }
                // The probe sits INSIDE the scroll content so it finds its own scroll view (WOR-553).
                .background(
                    ConversationLiveScrollProbe(scroller: scroller) { scrolling in
                        isLiveScrolling = scrolling
                        if scrolling {
                            scroller.readerBegan()
                            metrics.trimTask?.cancel()
                            heldCount = items.count
                        } else {
                            heldCount = nil
                            // A re-pin during the gesture left its trim for later.
                            if isPinnedToBottom { scheduleTrim() }
                        }
                        // A gesture that ended with the top in view asks for no move to load: the page is due now.
                        scheduleFill()
                    }
                )
                // The row width every bubble may use, measured once here (the content padding is 18 a
                // side), so bubbles do not each measure and re-layout on every append.
                .environment(\.chatBubbleContainerWidth, max(0, viewportWidth - 36))
                .padding(.horizontal, ChatMetrics.sideMargin)
                .padding(.vertical, 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .coordinateSpace(name: Self.scrollSpace)
            .background(
                GeometryReader { viewport in
                    Color.clear
                        .onAppear {
                            viewportHeight = viewport.size.height
                            viewportWidth = viewport.size.width
                        }
                        .onChange(of: viewport.size.height) { _, h in viewportHeight = h }
                        .onChange(of: viewport.size.width) { _, w in viewportWidth = w }
                }
            )
            // Distance may RE-pin (arriving back at the bottom is unambiguous, whatever the cause)
            // but may UNPIN only during a real gesture: content insertion, an animation settling
            // or our own scrollTo must never take the view away from the bottom.
            .onPreferenceChange(ConversationBottomDistanceKey.self) { distance in ConversationDiagnostics.timed("chat.pref.bottom") {
                guard distance.isFinite else { return }
                metrics.bottomDistance = distance
                let outcome = ConversationPinning.resolve(
                    pinned: isPinnedToBottom, distance: distance, isUserScrolling: isLiveScrolling)
                if outcome.pinned != isPinnedToBottom { isPinnedToBottom = outcome.pinned }
                // The content grew under a pinned reader (a row opened, an image landed, the working
                // indicator appeared): follow it, frame by frame while it animates.
                if outcome.follow, Date() >= metrics.programmaticScrollUntil { scrollToBottom(proxy, animated: false) }
            } }
            // Older pages load only on the reader's own upward scroll into the top threshold, once per arrival (WOR-554):
            // a layout change, one of our own offsets or a downward move never loads anything.
            .onPreferenceChange(ConversationTopOffsetKey.self) { top in ConversationDiagnostics.timed("chat.pref.top") {
                guard top.isFinite else { return }
                let previous = metrics.topOffset
                metrics.topOffset = top
                scheduleFill()
                guard isLiveScrolling, !isPinnedToBottom else { return }
                let direction: ConversationPaging.Direction =
                    !previous.isFinite || top == previous ? .none : (top > previous ? .up : .down)
                let hidden = ConversationLayout.renderedStart(itemCount: shownCount, renderCount: renderCount)
                // Older than the window: a page of what is held, or, once all of it is shown, one the host can send.
                guard let generation = metrics.paging.readerMoved(
                    offsetFromTop: max(0, -top), direction: direction, viewportHeight: viewportHeight,
                    hasOlder: ConversationRemoteLoad.hasOlder(
                        hiddenOlder: hidden, hasMore: loadMore?.hasMore ?? false, isLoading: loadMore?.isLoading ?? false)
                ) else { return }
                if hidden > 0 {
                    loadOlderPage(generation: generation)
                } else {
                    requestRemotePage(generation: generation)
                }
            } }
            // The scroll view starts at the bottom and STAYS there while content grows, as long as
            // the user has not scrolled away: following needs no scrollTo at all.
            .defaultScrollAnchor(.bottom)
            // Back at the bottom: trim the window to one page (rows above the viewport) and mark
            // everything seen. Mid-gesture the trim waits for the gesture to end, so rows never drop
            // while the user is still scrolling. Page loads require being unpinned, so the trimmed,
            // shorter content no longer reads as "near the top" and cascades into a load.
            .onChange(of: isPinnedToBottom) { _, pinned in
                guard pinned else {
                    metrics.trimTask?.cancel()
                    return
                }
                seenCount = items.count
                if !isLiveScrolling { scheduleTrim() }
            }
            // Boundary stability while reading history: when the conversation grows and the user is
            // NOT at the bottom, grow the window by the same delta so the rendered set stays a
            // superset and the oldest visible row never changes under them. Counts what is SHOWN,
            // so lines held during a gesture are applied when it ends.
            .onChange(of: shownCount) { _, count in
                defer { lastItemCount = count }
                if isPinnedToBottom {
                    seenCount = count
                } else if count > lastItemCount {
                    // Appended lines keep the window a superset so the reader's rows do not change;
                    // flag it so the page-load re-anchor below ignores this growth.
                    metrics.appendGrowthTarget = renderCount + (count - lastItemCount)
                    renderCount += count - lastItemCount
                }
            }
            // A page from the host lands in front of `items` (and a request that ended says so by `isLoading` going false).
            .onChange(of: items.first.map { AnyHashable($0.id) }) { _, _ in remotePageArrived() }
            .onChange(of: loadMore?.isLoading ?? false) { _, _ in remotePageArrived() }
            // Appended lines are not a page load. A page's hold was begun before the window grew (`loadOlderPage`).
            .onChange(of: renderCount) { oldCount, newCount in
                scheduleFill()
                guard newCount > oldCount, metrics.appendGrowthTarget == newCount else { return }
                metrics.appendGrowthTarget = nil
            }
            .onChange(of: viewportHeight) { _, _ in scheduleFill() }
            .onChange(of: items.count) { _, _ in scheduleFill() }
            .onChange(of: resetKey) { _, _ in
                metrics.fillTask?.cancel()
                metrics.fillTask = nil
                metrics.earlier.reset()
                metrics.remote = nil
                isPinnedToBottom = true
                heldCount = nil
                renderCount = pageSize
                metrics.scroller.cancel()
                lastItemCount = items.count
                seenCount = items.count
                metrics.paging.reset()
                scrollToNewestTurn(proxy, hasLatestTurn: hasLatestTurn, animated: false)
                // A layout that leaves the top where it was reports nothing: the new conversation's first page may be due.
                scheduleFill()
            }
            // ONE scroll intent per update (WOR-1001). A send moves the new turn to the top with one animated scroll; a finished
            // turn (the trigger alone) returns to the bottom. A typed send bumps both in the same update: the turn wins, and the
            // bottom scroll is not made. Both only when the reader is at the bottom (WOR-1068): one who scrolled away to read
            // keeps their place, and the Latest pill is how they come back.
            .onChange(of: ScrollSignal(trigger: scrollToBottomTrigger, latestTurn: latestTurn, room: bottomRoom, reset: resetKey)) { old, new in
                if new.reset == old.reset, new.latestTurn != nil, new.latestTurn != old.latestTurn, hasLatestTurn {
                    guard isPinnedToBottom else { return }
                    isPinnedToBottom = true
                    heldCount = nil
                    seenCount = items.count
                    // Our own animated scroll: the pinned follow holds off until it has settled, or it fights it every frame.
                    metrics.programmaticScrollUntil = Date().addingTimeInterval(Self.turnScrollDuration + 0.1)
                    scrollToNewestTurn(proxy, hasLatestTurn: true, animated: true)
                    scheduleTrim()
                    return
                }
                // The host reserved or released room (voice mode): a view at the bottom follows it with one animated scroll through
                // the same guard, or the pinned follow would fight it every frame. Scrolled up, the view stays where it is.
                if new.reset == old.reset, new.room != old.room, new.trigger == old.trigger {
                    guard isPinnedToBottom else { return }
                    metrics.programmaticScrollUntil = Date().addingTimeInterval(Self.bottomRoomScrollDuration + 0.1)
                    withAnimation(.easeOut(duration: Self.bottomRoomScrollDuration)) {
                        proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
                    }
                    return
                }
                guard new.trigger != old.trigger, isPinnedToBottom else { return }
                heldCount = nil
                seenCount = items.count
                // At the bottom (a finished turn): the bottom anchor and the pinned follow carry the new content. An animated
                // scroll of our own fought them every frame, and an immediate trim re-laid out the whole window while the new
                // row appeared (WOR-558).
                scrollToBottom(proxy, animated: false)
                scheduleTrim()
            }
            // A turn can finish while the app is in the background, where the scroll cannot apply.
            // Re-pin on return, but only when already pinned so a deliberate scroll-up is kept.
            .onReceive(NotificationCenter.default.publisher(for: PlatformApplication.didBecomeActive)) { _ in
                if isPinnedToBottom { scrollToBottom(proxy, animated: false) }
            }
            .onAppear {
                lastItemCount = shownCount
                seenCount = items.count
                scheduleFill()
            }
            .overlay(alignment: .bottom) {
                ZStack {
                    if !isPinnedToBottom {
                        jumpToLatest(proxy)
                            .modifier(JumpToLatestDimming())
                            .padding(.bottom, 12)
                            .transition(.opacity.combined(with: .offset(y: 6)))
                    }
                }
                // Scoped to the pill. On the whole list it made every row change in the re-pin
                // update an animated one (WOR-420).
                .animation(.easeInOut(duration: 0.18), value: isPinnedToBottom)
            }
        }
    }

    /// Back at the bottom: drop the history rows above the newest page, but only once the reader has
    /// settled there and only when the window has grown past a few pages. Trimming on arrival removed
    /// hundreds of rows in the frame the reader stopped on, and scrolling back up then rebuilt them a
    /// page at a time (WOR-420). Cancelled by the next gesture or by leaving the bottom.
    private func scheduleTrim() {
        metrics.trimTask?.cancel()
        guard renderCount > pageSize * 3 else { return }
        metrics.trimTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, isPinnedToBottom, !isLiveScrolling else { return }
            trimWindow()
        }
    }

    /// Drop the rows above the newest page, without animation. Only call when they are out of view.
    private func trimWindow() {
        guard renderCount != pageSize else { return }
        var tx = Transaction()
        tx.disablesAnimations = true
        withTransaction(tx) { renderCount = pageSize }
    }

    private func jumpToLatest(_ proxy: ScrollViewProxy) -> some View {
        Button {
            // Synchronous button action: a safe scroll site.
            trimWindow()
            isPinnedToBottom = true
            seenCount = items.count
            scrollToBottom(proxy, animated: true)
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "arrow.down")
                    .font(.system(size: DT.f11, weight: .semibold))
                Text("Latest")
                    .font(.system(size: DT.f13, weight: .medium))
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .glassCapsuleSurface()
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .help("Scroll to the newest message")
        .accessibilityLabel("Scroll to latest")
    }

    /// A send or a new session: with a latest turn, scroll its first row to the top of the view (the container below it holds the
    /// room for the reply); without one, to the bottom as before. Same synchronous-context rule as `scrollToBottom`.
    private func scrollToNewestTurn(_ proxy: ScrollViewProxy, hasLatestTurn: Bool, animated: Bool) {
        guard hasLatestTurn else { return scrollToBottom(proxy, animated: animated) }
        if animated {
            withAnimation(.easeOut(duration: Self.turnScrollDuration)) { proxy.scrollTo(Self.latestTurnAnchorID, anchor: .top) }
        } else {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) { proxy.scrollTo(Self.latestTurnAnchorID, anchor: .top) }
        }
    }

    /// Scroll to the bottom anchor. MUST be called from a synchronous SwiftUI context (an
    /// `.onChange`/event handler), never from an async `Task`: `ScrollViewProxy.scrollTo` traps
    /// (`EXC_BREAKPOINT`) when its ScrollView has been torn down, and only the synchronous update
    /// path guarantees a live proxy.
    private func scrollToBottom(_ proxy: ScrollViewProxy, animated: Bool) {
        if animated {
            withAnimation(.easeOut(duration: 0.22)) {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        } else {
            var tx = Transaction()
            tx.disablesAnimations = true
            withTransaction(tx) {
                proxy.scrollTo(Self.bottomAnchorID, anchor: .bottom)
            }
        }
    }
}

private struct ChatJumpToLatestDimmedKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Whether the conversation's "Latest" pill steps back (30% opacity, no clicks) because something floats over the space it sits
    /// in: the voice orb's button row while the pointer is on the orb (WOR-987). A host sets it; the default is false.
    public var chatJumpToLatestDimmed: Bool {
        get { self[ChatJumpToLatestDimmedKey.self] }
        set { self[ChatJumpToLatestDimmedKey.self] = newValue }
    }
}

/// The "Latest" pill's dimming, read in a view of its own (the environment is never read in `ConversationView`'s own struct).
private struct JumpToLatestDimming: ViewModifier {
    @Environment(\.chatJumpToLatestDimmed) private var dimmed

    func body(content: Content) -> some View {
        content
            .opacity(dimmed ? 0.3 : 1)
            .allowsHitTesting(!dimmed)
            .animation(.easeInOut(duration: 0.18), value: dimmed)
    }
}

extension ConversationView where Footer == EmptyView {
    /// A conversation without a footer.
    public init(
        items: [Item],
        pageSize: Int,
        resetKey: AnyHashable = 0,
        scrollToBottomTrigger: Int = 0,
        rowSpacing: CGFloat = ChatMetrics.turnSpacing,
        runSpacing: CGFloat? = ChatMetrics.blockSpacing,
        labels: ConversationLabels = .automatic,
        dividerLabel: @escaping (Date) -> String = ConversationDateDivider.dayClockLabel(for:),
        actor: @escaping (Item) -> ConversationActor?,
        date: @escaping (Item) -> Date?,
        @ViewBuilder row: @escaping (Item, ConversationRowContext) -> Row
    ) {
        self.init(
            items: items, pageSize: pageSize, resetKey: resetKey,
            scrollToBottomTrigger: scrollToBottomTrigger, rowSpacing: rowSpacing, runSpacing: runSpacing,
            labels: labels, dividerLabel: dividerLabel, actor: actor, date: date, row: row, footer: { EmptyView() }
        )
    }
}

// MARK: - Preview

private struct PreviewLine: Identifiable {
    let id: Int
    let who: Int
    let text: String
}

private func previewConversation(speakers: Int, labels: ConversationLabels = .automatic) -> some View {
    let people: [ConversationActor] = [
        ConversationActor(id: "me", name: "You", initials: "Y", color: .blue, isMe: true),
        ConversationActor(id: "ana", name: "Ana L\u{00F3}pez", initials: "AL", color: Color(red: 0.86, green: 0.15, blue: 0.47), isMe: false),
        ConversationActor(id: "s2", name: "Speaker 2", initials: "S2", color: Color(red: 0.02, green: 0.59, blue: 0.41), isMe: false),
        ConversationActor(id: "ai", name: "Work42 agent", initials: "42", color: Color(red: 0.49, green: 0.23, blue: 0.93), isMe: false),
    ]
    let lines = (0..<120).map { i in
        PreviewLine(id: i, who: i % 3 == 0 ? 0 : 1 + (i / 2) % max(1, speakers - 1),
                    text: "Line \(i): " + String(repeating: "the quick brown fox ", count: 1 + i % 4))
    }
    let start = Date().addingTimeInterval(-3600)
    return ConversationView(
        items: lines, pageSize: 40, runSpacing: 4, labels: labels,
        dividerLabel: ConversationDateDivider.clockLabel(for:),
        actor: { people[$0.who] },
        date: { start.addingTimeInterval(Double($0.id) * (($0.id % 40 == 0) ? 400 : 8)) }
    ) { line, context in
        ConversationBubble(context: context) { Text(line.text).padding(12) }
    }
    .frame(width: 520, height: 560)
}

#Preview("2 actors") { previewConversation(speakers: 2) }
#Preview("3 actors") { previewConversation(speakers: 4) }
#Preview("transcript 1:1, everyone labeled") { previewConversation(speakers: 2, labels: .always) }
