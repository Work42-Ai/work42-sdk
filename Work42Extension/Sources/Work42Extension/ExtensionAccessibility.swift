// ExtensionAccessibility.swift — `services.accessibility` over the extension wire (SDK 3.7.0, WOR-903).
//
// Scaffold (WP0): the proxy answers with the protocol's 'host lacks' defaults and the host refuses every call with
// `notImplementedYet`, after the gate. WP-C fills in the payloads, the proxy methods and `dispatchAccessibility`.

import Foundation
import Work42PluginKit

extension ExtensionNativeProxy: WidgetAccessibilityService {}

extension ExtensionHostServer {
    /// Answers the `accessibility.*` calls. The gate has already checked them.
    func dispatchAccessibility(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        throw Self.notImplementedYet(name)
    }
}
