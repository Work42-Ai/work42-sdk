// PluginPresence.swift — idle time and lock state, which need no permission (SDK 3.7.0, WOR-903).
//
// What plugins want from "input monitoring" without the keylogger: how long the person has been away, whether the screen is
// locked or asleep, whether this login session is the active one. Idle time is in whole seconds, no finer than 5 s steps, so
// keystroke timing cannot be inferred. No key or modifier state. Work42 offers no service behind `input-monitoring`.
// Reached as `services.presence`; a host without it answers 'host lacks'.

import Foundation

nonisolated public enum PresenceLimits {
    /// The smallest idle threshold `changes(idleThresholdSeconds:)` takes; a smaller one is raised to it.
    public static let minIdleThresholdSeconds = 60
    /// The largest idle threshold; a larger one is lowered to it.
    public static let maxIdleThresholdSeconds = 86_400
    /// Idle time is reported in steps of this many seconds.
    public static let idleStepSeconds = 5
}

nonisolated public struct PresenceState: Codable, Sendable, Equatable {
    public var idleSeconds: Int
    public var isScreenLocked: Bool
    public var isDisplayAsleep: Bool
    /// False while another user is switched in (fast user switching).
    public var isSessionActive: Bool

    public init(idleSeconds: Int, isScreenLocked: Bool, isDisplayAsleep: Bool, isSessionActive: Bool) {
        self.idleSeconds = idleSeconds
        self.isScreenLocked = isScreenLocked
        self.isDisplayAsleep = isDisplayAsleep
        self.isSessionActive = isSessionActive
    }
}

/// One change of presence: the state when the stream opens, then each change.
nonisolated public struct PresenceEvent: Codable, Sendable, Equatable {
    public static let snapshot = "snapshot", locked = "locked", unlocked = "unlocked", displaySlept = "displaySlept",
                      displayWoke = "displayWoke", becameIdle = "becameIdle", becameActive = "becameActive"

    /// `snapshot`, `locked`, `unlocked`, `displaySlept`, `displayWoke`, `becameIdle` or `becameActive`. A later host may
    /// send a kind this SDK does not name; treat it like a `snapshot` you cannot read. A switch to or from another login
    /// session (fast user switching) arrives as a `snapshot` with the new state.
    public var kind: String
    /// The whole state, on `snapshot`.
    public var state: PresenceState?
    /// The threshold that was crossed, on `becameIdle`.
    public var thresholdSeconds: Int?
    public var at: Date

    public init(kind: String, state: PresenceState? = nil, thresholdSeconds: Int? = nil, at: Date) {
        self.kind = kind
        self.state = state
        self.thresholdSeconds = thresholdSeconds
        self.at = at
    }
}

/// Idle time and lock state. Needs no permission.
nonisolated public protocol WidgetPresenceService: Sendable {
    func state() async throws -> PresenceState
    /// A snapshot, then each change; `becameIdle` after `idleThresholdSeconds` (at least
    /// `PresenceLimits.minIdleThresholdSeconds`) without input.
    func changes(idleThresholdSeconds: Int) -> AsyncThrowingStream<PresenceEvent, any Error>
}

nonisolated public extension WidgetPresenceService {
    func state() async throws -> PresenceState {
        throw WidgetServiceError.hostLacks("presence.state()")
    }

    func changes(idleThresholdSeconds: Int) -> AsyncThrowingStream<PresenceEvent, any Error> {
        AsyncThrowingStream { $0.finish(throwing: WidgetServiceError.hostLacks("presence.changes(idleThresholdSeconds:)")) }
    }
}

extension UnsupportedWidgetCapability: WidgetPresenceService {}

extension WidgetCapabilities {
    /// The presence service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var presence: any WidgetPresenceService { (native as? any WidgetPresenceService) ?? UnsupportedWidgetCapability() }
}

extension SessionServices {
    /// Idle time and lock state, with no permission (SDK 3.7.0).
    @MainActor public var presence: any WidgetPresenceService { capabilities.presence }
}

extension WidgetBackgroundServices {
    @MainActor public var presence: any WidgetPresenceService { capabilities.presence }
}
