// ExtensionNotifications.swift — `services.notifications` over the extension wire (SDK 3.7.0, WOR-903).
//
// Scaffold (WP0): the proxy answers with the protocol's 'host lacks' defaults and the host refuses every call with
// `notImplementedYet`, after the gate. WP-D fills in the payloads, the proxy methods and `dispatchNotifications`.

import Foundation
import Work42PluginKit

extension ExtensionNativeProxy: WidgetNotificationService {}

extension ExtensionHostServer {
    /// Answers the `notifications.*` calls. The gate has already checked them.
    func dispatchNotifications(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        throw Self.notImplementedYet(name)
    }
}
