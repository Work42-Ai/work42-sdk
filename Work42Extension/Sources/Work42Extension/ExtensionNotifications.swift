// ExtensionNotifications.swift — `services.notifications` over the extension wire (SDK 3.7.0, WOR-903).
//
// Wire: `notifications.post` takes a `PluginNotificationRequest` (with a request id: it never runs twice) and answers an
// `ExtensionPayload.NotificationId`; `notifications.remove` takes `ExtensionPayload.NotificationIds`; `notifications.pending`
// answers one; `notifications.settings` answers `PluginNotificationSettings`; `notifications.responses` is a host stream of
// `PluginNotificationResponse`. Ids on the wire are the plugin's own: Work42 namespaces them and strips the namespace again.
// A host that predates a call answers it as 'host lacks'.

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    /// The id `notifications.post` answers.
    nonisolated public struct NotificationId: Codable, Sendable {
        public var id: String
        public init(id: String) { self.id = id }
    }

    /// The ids `notifications.remove` takes and `notifications.pending` answers.
    nonisolated public struct NotificationIds: Codable, Sendable {
        public var ids: [String]
        public init(ids: [String]) { self.ids = ids }
    }
}

nonisolated extension ExtensionNativeProxy: WidgetNotificationService {
    public func post(_ request: PluginNotificationRequest) async throws -> String {
        try await notificationCall(.notificationsPost, request, what: "notifications.post(_:)",
                                   as: ExtensionPayload.NotificationId.self).id
    }

    public func remove(ids: [String]) async throws {
        _ = try await notificationCall(.notificationsRemove, ExtensionPayload.NotificationIds(ids: ids),
                                       what: "notifications.remove(ids:)", as: ExtensionEmpty.self)
    }

    public func pending() async throws -> [String] {
        try await notificationCall(.notificationsPending, ExtensionEmpty(), what: "notifications.pending()",
                                   as: ExtensionPayload.NotificationIds.self).ids
    }

    public func settings() async throws -> PluginNotificationSettings {
        try await notificationCall(.notificationsSettings, ExtensionEmpty(), what: "notifications.settings()",
                                   as: PluginNotificationSettings.self)
    }

    public func responses() -> AsyncThrowingStream<PluginNotificationResponse, any Error> {
        hostItems(scope, .notificationsResponses, ExtensionEmpty(), what: "notifications.responses()",
                  as: PluginNotificationResponse.self)
    }

    private func notificationCall<Payload: Encodable & Sendable, Result: Decodable & Sendable>(
        _ name: ExtensionCallName, _ payload: Payload, what: String, as type: Result.Type
    ) async throws -> Result {
        let scope = self.scope
        return try await typedFailure {
            do { return try await scope.call(name, payload, as: type) } catch { throw lackingHost(error, call: name, what: what) }
        }
    }
}

extension ExtensionHostServer {
    /// Answers the `notifications.*` calls. The gate has already checked `post` and `responses`; `responses` asks
    /// `stillAllowed` again before each tap it delivers.
    func dispatchNotifications(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        func args<T: Decodable>(_ type: T.Type) throws -> T { try ExtensionJSON.decode(type, from: call.payload) }
        // A host whose native object has no notification service answers 'host lacks' before anything is decoded or opened.
        let native = try capabilities(call).native
        guard !(native is UnsupportedWidgetCapability), let notifications = native as? any WidgetNotificationService else {
            throw WidgetServiceError.hostLacks("\(name.rawValue)")
        }
        switch name {
        case .notificationsPost:
            let id = try await notifications.post(try args(PluginNotificationRequest.self))
            return try .success(ExtensionPayload.NotificationId(id: id))
        case .notificationsRemove:
            try await notifications.remove(ids: try args(ExtensionPayload.NotificationIds.self).ids)
            return try .success(ExtensionEmpty())
        case .notificationsPending:
            return try .success(ExtensionPayload.NotificationIds(ids: try await notifications.pending()))
        case .notificationsSettings:
            return try .success(try await notifications.settings())
        case .notificationsResponses:
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            let source = notifications.responses()
            open(sub.streamId, scope: scope(call), recheck: recheck) { yield in
                for try await response in source { yield(try ExtensionJSON.encode(response)) }
            }
            return try .success(ExtensionEmpty())
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
