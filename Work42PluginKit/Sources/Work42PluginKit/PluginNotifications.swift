// PluginNotifications.swift — Mac notifications from a plugin, through Work42 (SDK 3.7.0, WOR-903), behind `notifications`.
//
// Work42 always puts the plugin's name in the subtitle, which the plugin cannot set, so a plugin can never pose as Work42 or
// as another plugin. Ids are the plugin's own: `remove` and `pending` only ever see its notifications. A tap opens the
// plugin's widget or one of its sessions, never a URL. No time-sensitive or critical alerts, no badge. Rate limited.
// Reached as `services.notifications`; a host without it answers 'host lacks'.

import Foundation

nonisolated public enum NotificationLimits {
    public static let maxTitleLength = 120
    public static let maxBodyLength = 1000
    public static let maxActions = 2
    public static let maxActionTitleLength = 30
    /// How far ahead `deliverAt` may be.
    public static let maxScheduleSeconds = 7 * 24 * 3600
    public static let maxPerMinute = 10
    public static let maxPerDay = 100
    /// A notification with the same title and body as one posted this many seconds ago is dropped (its id is returned).
    public static let duplicateWindowSeconds = 60
    /// The longest id, thread id or action id a plugin may give.
    public static let maxIdLength = 200
}

nonisolated public struct PluginNotificationAction: Codable, Sendable, Equatable {
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

nonisolated public struct PluginNotificationRequest: Codable, Sendable, Equatable {
    /// The plugin's own key; posting again with the same id replaces the earlier one.
    public var id: String?
    public var title: String
    public var body: String?
    /// Groups the plugin's notifications.
    public var threadId: String?
    /// Default false.
    public var sound: Bool?
    /// nil: now.
    public var deliverAt: Date?
    public var actions: [PluginNotificationAction]?
    /// One of this plugin's session ids to open on a tap; nil opens the plugin's widget.
    public var openSession: String?

    public init(id: String? = nil, title: String, body: String? = nil, threadId: String? = nil, sound: Bool? = nil,
                deliverAt: Date? = nil, actions: [PluginNotificationAction]? = nil, openSession: String? = nil) {
        self.id = id
        self.title = title
        self.body = body
        self.threadId = threadId
        self.sound = sound
        self.deliverAt = deliverAt
        self.actions = actions
        self.openSession = openSession
    }
}

nonisolated public struct PluginNotificationResponse: Codable, Sendable, Equatable {
    public var notificationId: String
    /// The button tapped; nil when the notification itself was clicked.
    public var actionId: String?
    public var at: Date

    public init(notificationId: String, actionId: String? = nil, at: Date) {
        self.notificationId = notificationId
        self.actionId = actionId
        self.at = at
    }
}

nonisolated public struct PluginNotificationSettings: Codable, Sendable, Equatable {
    public var allowed: Bool
    /// `none`, `banner` or `alert`.
    public var alertStyle: String
    public var sound: Bool
    public var badge: Bool

    public init(allowed: Bool, alertStyle: String, sound: Bool, badge: Bool) {
        self.allowed = allowed
        self.alertStyle = alertStyle
        self.sound = sound
        self.badge = badge
    }
}

/// Posts Mac notifications. `post` and `responses` need the `notifications` permission; the rest reach only the plugin's own.
nonisolated public protocol WidgetNotificationService: Sendable {
    /// Returns the notification's id (the request's, or a new one).
    func post(_ request: PluginNotificationRequest) async throws -> String
    /// Removes the plugin's own pending and delivered notifications with these ids.
    func remove(ids: [String]) async throws
    /// The ids of the plugin's own notifications still waiting to be delivered.
    func pending() async throws -> [String]
    func settings() async throws -> PluginNotificationSettings
    /// Taps on this plugin's notifications.
    func responses() -> AsyncThrowingStream<PluginNotificationResponse, any Error>
}

nonisolated public extension WidgetNotificationService {
    func post(_ request: PluginNotificationRequest) async throws -> String {
        throw WidgetServiceError.hostLacks("notifications.post(_:)")
    }

    func remove(ids: [String]) async throws {
        throw WidgetServiceError.hostLacks("notifications.remove(ids:)")
    }

    func pending() async throws -> [String] {
        throw WidgetServiceError.hostLacks("notifications.pending()")
    }

    func settings() async throws -> PluginNotificationSettings {
        throw WidgetServiceError.hostLacks("notifications.settings()")
    }

    func responses() -> AsyncThrowingStream<PluginNotificationResponse, any Error> {
        AsyncThrowingStream { $0.finish(throwing: WidgetServiceError.hostLacks("notifications.responses()")) }
    }
}

extension UnsupportedWidgetCapability: WidgetNotificationService {}

extension WidgetCapabilities {
    /// The notification service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var notifications: any WidgetNotificationService {
        (native as? any WidgetNotificationService) ?? UnsupportedWidgetCapability()
    }
}

extension SessionServices {
    /// Mac notifications under the plugin's name, behind the `notifications` permission (SDK 3.7.0).
    @MainActor public var notifications: any WidgetNotificationService { capabilities.notifications }
}

extension WidgetBackgroundServices {
    @MainActor public var notifications: any WidgetNotificationService { capabilities.notifications }
}
