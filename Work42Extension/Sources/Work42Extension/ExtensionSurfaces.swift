// ExtensionSurfaces.swift — what a widget computes live, and the surfaces it draws besides its tile, carried across the
// process boundary (SDK 3.4.0).
//
// In process the host reads `isEnabled`, `actionAreaTitle`, a `.menu`'s choices and `headerLabels` straight off the widget on
// every render, and asks it for a pill, a custom header and an action-area popover. Out of process none of that can be read
// synchronously, so the extension reads it for the host: whenever it changes it sends one `widget.state` call (the intents'
// live state and the header labels), and the host applies it to the stand-in it keeps for the widget. The pill, the header and
// a popover are drawn by the extension in the same scene as the tile: `scene.attach` carries a `surface` that says which.
//
// Everything here is additive and optional on the wire: an extension built with 3.3.0 never sends `widget.state` (its buttons
// stay static, as before), and a 3.3.0 host answers it with a named "not supported" error the extension ignores.

import Foundation
import Observation
import os
import SwiftUI
import Work42PluginKit

// MARK: - Plain data

/// One choice of an action-area menu (`WidgetIntentMenuOption`).
nonisolated public struct ExtensionMenuOption: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var icon: String?
    public var isSelected: Bool

    public init(id: String, title: String, icon: String? = nil, isSelected: Bool = false) {
        self.id = id; self.title = title; self.icon = icon; self.isSelected = isSelected
    }

    public init(_ option: WidgetIntentMenuOption) {
        self.init(id: option.id, title: option.title, icon: option.icon, isSelected: option.isSelected)
    }

    public var option: WidgetIntentMenuOption {
        WidgetIntentMenuOption(id: id, title: title, icon: icon, isSelected: isSelected)
    }
}

/// What one intent's closures answered the last time the extension asked: `isEnabled`, `isConfirmed`, `actionAreaTitle` and,
/// for a `.menu` intent, the live choices.
nonisolated public struct ExtensionIntentState: Codable, Sendable, Equatable {
    public var name: String
    public var enabled: Bool
    public var confirmed: Bool
    /// `actionAreaTitle()`, or nil when the intent has none (the static title stays).
    public var title: String?
    /// The live choices of a `.menu` intent, or nil.
    public var menu: [ExtensionMenuOption]?
    /// A per-viewer intent's state for each person the host sent with `extension.viewers` (3.9.0). Nil: the intent is the same
    /// for everyone, or no viewers were sent; the host then uses the fields above.
    public var viewers: [ExtensionViewerIntentState]?

    public init(name: String, enabled: Bool = true, confirmed: Bool = false, title: String? = nil,
                menu: [ExtensionMenuOption]? = nil) {
        self.name = name; self.enabled = enabled; self.confirmed = confirmed; self.title = title; self.menu = menu
    }

    /// Reads `spec`'s closures now.
    @MainActor
    public init(reading spec: WidgetIntentSpec) {
        var menu: [ExtensionMenuOption]?
        if case .menu(let options, _) = spec.actionAreaStyle { menu = options().map(ExtensionMenuOption.init) }
        self.init(name: spec.name, enabled: spec.isEnabled?() ?? true, confirmed: spec.isConfirmed?() ?? false,
                  title: spec.actionAreaTitle?(), menu: menu)
    }

    /// Reads `spec`'s closures now, and for a per-viewer intent its state for each of `viewers` (3.9.0).
    @MainActor
    public init(reading spec: WidgetIntentSpec, viewers: [WidgetCollaborator]?) {
        self.init(reading: spec)
        if spec.hasPerViewerState, let viewers {
            self.viewers = viewers.map { ExtensionViewerIntentState(reading: spec, for: $0) }
        }
    }
}

/// One header label (`WidgetHeaderLabel`) as data.
nonisolated public struct ExtensionHeaderLabel: Codable, Sendable, Equatable {
    public var text: String
    public var systemIcon: String?
    public var iconURL: URL?
    public var iconImageData: Data?
    public var brandColorHex: String?
    /// `neutral`, `success`, `warning`, `failure` or `accent`.
    public var tint: String
    public var url: URL?
    public var groupId: String?

    public init(text: String, systemIcon: String? = nil, iconURL: URL? = nil, iconImageData: Data? = nil,
                brandColorHex: String? = nil, tint: String = "neutral", url: URL? = nil, groupId: String? = nil) {
        self.text = text; self.systemIcon = systemIcon; self.iconURL = iconURL; self.iconImageData = iconImageData
        self.brandColorHex = brandColorHex; self.tint = tint; self.url = url; self.groupId = groupId
    }

    @MainActor
    public init(_ label: WidgetHeaderLabel) {
        let tint: String
        switch label.tint {
        case .neutral: tint = "neutral"
        case .success: tint = "success"
        case .warning: tint = "warning"
        case .failure: tint = "failure"
        case .accent: tint = "accent"
        @unknown default: tint = "neutral"
        }
        self.init(text: label.text, systemIcon: label.systemIcon, iconURL: label.iconURL,
                  iconImageData: label.iconImageData, brandColorHex: label.brandColorHex, tint: tint, url: label.url,
                  groupId: label.groupId)
    }

    @MainActor
    public var label: WidgetHeaderLabel {
        let role: WidgetHeaderLabelTint
        switch tint {
        case "success": role = .success
        case "warning": role = .warning
        case "failure": role = .failure
        case "accent": role = .accent
        default: role = .neutral
        }
        return WidgetHeaderLabel(text: text, systemIcon: systemIcon, iconURL: iconURL, iconImageData: iconImageData,
                                 brandColorHex: brandColorHex, tint: role, url: url, groupId: groupId)
    }
}

extension ExtensionPayload {
    /// `scene.contentSize` (extension to host, on the pill scene's own connection): measured content dimensions in points.
    /// This is a measurement, never a preferred size or an initial-size hint.
    nonisolated public struct ContentSize: Codable, Sendable, Equatable {
        public var width: Double
        public var height: Double

        public init(width: Double, height: Double) {
            self.width = width
            self.height = height
        }
    }


    /// `widget.state` (extension to host): a widget's, or its background agent's, live state. A widget's carries its intents'
    /// state and its header labels; an agent's (the call says `agent`) only its header labels.
    nonisolated public struct WidgetState: Codable, Sendable, Equatable {
        public var intents: [ExtensionIntentState]
        public var headerLabels: [ExtensionHeaderLabel]

        public init(intents: [ExtensionIntentState] = [], headerLabels: [ExtensionHeaderLabel] = []) {
            self.intents = intents; self.headerLabels = headerLabels
        }
    }

    /// `extension.selectMenuOption` (host to extension): the person chose `optionId` in the menu of intent `name`.
    nonisolated public struct MenuSelect: Codable, Sendable, Equatable {
        public var name: String, optionId: String
        public init(name: String, optionId: String) { self.name = name; self.optionId = optionId }
    }

    /// `widget.dismissPopover` (extension to host): the popover of action-area intent `intent` asked to close.
    nonisolated public struct PopoverClosed: Codable, Sendable, Equatable {
        public var intent: String
        public init(intent: String) { self.intent = intent }
    }
}

/// What the host learns from an extension about one of its widgets, other than through a service.
nonisolated public enum ExtensionWidgetEvent: Sendable, Equatable {
    /// The widget's (or, with `agent`, its agent's) live state changed.
    case state(widgetId: String, sessionId: String, agent: Bool, ExtensionPayload.WidgetState)
    /// The widget's popover for `intent` asked to close.
    case dismissPopover(widgetId: String, sessionId: String, intent: String)
}

/// The surface names `scene.attach` carries (`ExtensionPayload.SessionContext.surface`). Absent means the tile.
nonisolated public enum ExtensionSurface {
    public static let tile = "widget"
    public static let pill = "pill"
    public static let header = "header"
    /// `popover:<intent name>`.
    public static func popover(_ intent: String) -> String { "popover:\(intent)" }
    public static let popoverPrefix = "popover:"
}

// MARK: - Pushing live state (extension side)

/// Reads a widget's, or an agent's, live state and sends it to Work42 whenever it changes. The reading is observed (an
/// `@Observable` widget that changes what `isEnabled` or `headerLabels` read wakes it at once) and is repeated every
/// `tick` seconds (the smallest `livePeriodicTick` of the intents, else one second) for what no observation covers, such
/// as a timer in `actionAreaTitle`. Only a changed state is sent.
///
/// The loop is driven by real changes and the tick only (WOR-1082): a read never follows a wake that nothing caused, two reads
/// are never closer than `PushGovernor.minGap` (a change inside the gap is read on its trailing edge, so bursts coalesce), and a
/// pusher whose observation keeps firing without the state changing is slowed to one read a second and reported once a minute
/// (`PushGovernor`), so a plugin can never spin the bridge.
@MainActor
final class ExtensionStatePusher {
    /// How long an unchanged state goes unsent.
    static let heartbeat: TimeInterval = 5

    private var task: Task<Void, Never>?

    /// A pusher for a widget instance (its intents and header labels). `viewers` are the people the host draws the session's
    /// per-viewer buttons for (3.9.0); they are read inside the observation, so new viewers push at once too.
    static func widget(_ widget: any Work42Widget, channel: ExtensionChannel, sessionId: String, widgetId: String,
                       viewers: @escaping @MainActor () -> [WidgetCollaborator]? = { nil }) -> ExtensionStatePusher {
        self.widget(widget, label: "session=\(sessionId) widget=\(widgetId)", viewers: viewers,
                    send: { state in
                        try await channel.call("widget", "state", sessionId: sessionId, widgetId: widgetId, agent: nil, payload: state)
                    })
    }

    /// A pusher for a background agent (its header labels).
    static func agent(_ agent: any WidgetBackgroundAgent, channel: ExtensionChannel, sessionId: String, widgetId: String)
        -> ExtensionStatePusher {
        self.agent(agent, label: "session=\(sessionId) widget=\(widgetId) agent=true",
                   send: { state in
                       try await channel.call("widget", "state", sessionId: sessionId, widgetId: widgetId, agent: true, payload: state)
                   })
    }

    /// The widget pusher with its transport given (tests pass a recorder).
    static func widget(_ widget: any Work42Widget, label: String,
                       viewers: @escaping @MainActor () -> [WidgetCollaborator]? = { nil },
                       send: @escaping @MainActor (ExtensionPayload.WidgetState) async throws -> Void) -> ExtensionStatePusher {
        let pusher = ExtensionStatePusher()
        pusher.run(label: label, send: send,
                   tick: { [weak widget] in widget?.intents.compactMap(\.livePeriodicTick).min() },
                   read: { [weak widget] in
                       guard let widget else { return nil }
                       // `headerLabels` is an opt-in protocol (`Work42WidgetHeaderLabels`): a widget without it has none.
                       let labels = (widget as? any Work42WidgetHeaderLabels)?.headerLabels ?? []
                       let people = viewers()
                       return ExtensionPayload.WidgetState(
                           intents: widget.intents.map { ExtensionIntentState(reading: $0, viewers: people) },
                           headerLabels: labels.map(ExtensionHeaderLabel.init))
                   })
        return pusher
    }

    /// A pusher for a background agent (its header labels).
    static func agent(_ agent: any WidgetBackgroundAgent, label: String,
                      send: @escaping @MainActor (ExtensionPayload.WidgetState) async throws -> Void) -> ExtensionStatePusher {
        let pusher = ExtensionStatePusher()
        pusher.run(label: label, send: send, tick: { nil },
                   read: { [weak agent] in
                       guard let agent else { return nil }
                       return ExtensionPayload.WidgetState(headerLabels: agent.headerLabels.map(ExtensionHeaderLabel.init))
                   })
        return pusher
    }

    private func run(label: String, send: @escaping @MainActor (ExtensionPayload.WidgetState) async throws -> Void,
                     tick: @escaping @MainActor () -> TimeInterval?,
                     read: @escaping @MainActor () -> ExtensionPayload.WidgetState?) {
        task = Task { @MainActor in
            var last: ExtensionPayload.WidgetState?
            var lastSent = Date.distantPast
            // One stream and at most one armed observation for the loop's life (WOR-1082): an observation is removed only when it
            // fires, so registering again on every timer wake leaked one registration and one stream per second per instance.
            let observation = ArmedObservation()
            let wakes = observation.wakes
            let wake = observation.wake
            var lastRead: ExtensionPayload.WidgetState??
            var governor = PushGovernor()
            let clock = ContinuousClock()
            while !Task.isCancelled {
                let readAt = clock.now
                ExtensionPusherTelemetry.countRead()
                // The closures are read inside the observation, so a change of anything they read wakes the loop.
                guard let state = observation.read({ read() }, previous: &lastRead) else { return }
                // `WidgetState` is plain `Equatable` data (strings, numbers, URLs), so this compares what would go on the wire and
                // is stable across rebuilt intents; a changed state is the only thing that resets the governor's streak.
                let changed = state != last
                if governor.record(changed: changed, now: readAt) {
                    ExtensionLog.pusher.error("""
                        state pusher tripped: \(PushGovernor.tripAfter, privacy: .public) reads in a row came back-to-back with \
                        no change, reads slowed to 1/s; \(label, privacy: .public) \
                        bundle=\(Bundle.main.bundleIdentifier ?? "?", privacy: .public)
                        """)
                }
                // A state is also resent every few seconds when it has not changed: the host's stand-in for the widget may have
                // been made after the first push (the extension makes its instance before the tile attaches), and a push that
                // nobody received must not leave the buttons wrong until the next change.
                if changed || Date().timeIntervalSince(lastSent) >= Self.heartbeat {
                    last = state
                    lastSent = Date()
                    // A host that predates `widget.state` answers "not supported": the buttons stay static there.
                    do {
                        try await send(state)
                    } catch let error as WidgetServiceError where error.message.contains("not supported") {
                        return
                    } catch {
                        // The connection is gone or the host is busy: the next change sends it again.
                        last = nil
                    }
                }
                let interval = max(0.25, tick() ?? 1)
                // The timer must not wake the loop once it is cancelled: a cancelled `Task.sleep` returns at once, and a wake from
                // it landed in the stream's buffer and made the next pass return at once, which cancelled its own timer in turn
                // (WOR-1082: the hot loop of 4.5.1, one read per task hop with no change at all).
                let timer = Task {
                    do { try await Task.sleep(for: .seconds(interval)) } catch { return }
                    wake.yield()
                }
                for await _ in wakes { break }
                timer.cancel()
                // At most one read per gap; a change inside the gap is read when it ends (trailing edge), so a burst of writes is
                // one read and one push, and the latest value always goes out.
                let wait = governor.gap - (clock.now - readAt)
                if wait > .zero, !Task.isCancelled { try? await Task.sleep(for: wait) }
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

/// How often the state pushers read and how often the governor stepped in, since this process started: telemetry reads it.
@_spi(Telemetry) nonisolated public enum ExtensionPusherTelemetry {
    public struct Counters: Sendable, Equatable {
        /// Passes of every state pusher (each reads the widget's or agent's closures once).
        public var reads = 0
        /// Times a pusher's reads came back-to-back with no change and the governor slowed it down.
        public var trips = 0
    }

    private static let state = OSAllocatedUnfairLock(initialState: Counters())

    public static var counters: Counters { state.withLock { $0 } }
    static func countRead() { state.withLock { $0.reads += 1 } }
    static func countTrip() { state.withLock { $0.trips += 1 } }
}

/// Rate limits one state pusher (WOR-1082). Two reads are never closer than `gap` (`minGap`, 20 per second), so a burst of
/// changes costs one read and one push, and no plugin can make the bridge spin. A read that came back within `quickPass` of the
/// last one with the same state is one that nothing explains (a legitimate tick is at least 0.25 s apart, a change changes the
/// state); `tripAfter` of them in a row trip the governor, which slows the pusher to one read a second until the state changes
/// again, counts it in telemetry and reports it in the log at most once a minute.
nonisolated struct PushGovernor {
    static let minGap: Duration = .milliseconds(50)
    static let trippedGap: Duration = .seconds(1)
    static let quickPass: Duration = .milliseconds(200)
    static let tripAfter = 100
    static let logEvery: Duration = .seconds(60)

    private(set) var tripped = false
    private var streak = 0
    private var lastPass: ContinuousClock.Instant?
    private var lastLog: ContinuousClock.Instant?

    var gap: Duration { tripped ? Self.trippedGap : Self.minGap }

    /// Notes one pass; true when the caller should log (the governor tripped and a minute passed since the last log).
    mutating func record(changed: Bool, now: ContinuousClock.Instant) -> Bool {
        defer { lastPass = now }
        if changed { streak = 0; tripped = false; return false }
        guard let lastPass, now - lastPass < Self.quickPass else { return false }
        streak += 1
        guard streak >= Self.tripAfter, !tripped else { return false }
        tripped = true
        ExtensionPusherTelemetry.countTrip()
        if let lastLog, now - lastLog < Self.logEvery { return false }
        lastLog = now
        return true
    }
}

/// Reads state under Observation with at most one registration armed at a time. A registration lives until a change fires it; a
/// loop that registers on every pass (a timer also wakes it) piles up registrations that never fire. This registers when none is
/// armed, and `onChange` (which may run on any thread) clears the flag so the next read arms again.
@MainActor
final class ArmedObservation {
    let wakes: AsyncStream<Void>
    let wake: AsyncStream<Void>.Continuation
    private let armed = OSAllocatedUnfairLock(initialState: false)
    /// How many registrations were made (for tests).
    private(set) var registrations = 0

    init() {
        (wakes, wake) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    }

    /// Reads `body` under observation. A registration covers only what the read that made it touched, so a read that returns
    /// something different from `previous` (it may now touch other objects, e.g. intents rebuilt from state nobody observes) is
    /// tracked again at once, or a change to those objects would wait for the next timer wake. A change of what is read is
    /// bounded by the changes, never by time, so this does not bring the leak back. `previous` is updated.
    func read<T: Equatable>(_ body: () -> T, previous: inout T?) -> T {
        let arming = armed.withLock { isArmed -> Bool in
            defer { isArmed = true }
            return !isArmed
        }
        var result = arming ? track(body) : body()
        if !arming, previous != nil, result != previous { result = track(body) }
        previous = result
        return result
    }

    /// Reads `body` under observation, arming only when no registration is armed.
    func read<T>(_ body: () -> T) -> T {
        let arming = armed.withLock { isArmed -> Bool in
            defer { isArmed = true }
            return !isArmed
        }
        return arming ? track(body) : body()
    }

    private func track<T>(_ body: () -> T) -> T {
        registrations += 1
        let flag = armed
        let wake = wake
        return withObservationTracking(body, onChange: {
            flag.withLock { $0 = false }
            wake.yield()
        })
    }
}
