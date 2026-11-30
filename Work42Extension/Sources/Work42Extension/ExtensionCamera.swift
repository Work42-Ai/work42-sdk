// ExtensionCamera.swift — `services.camera` over the extension wire (SDK 3.7.0, WOR-903).
//
// Scaffold (WP0): the proxy answers with the protocol's 'host lacks' defaults and the host refuses every call with
// `notImplementedYet`, after the gate. WP-B fills in the payloads, the proxy methods and `dispatchCamera`.

import Foundation
import Work42PluginKit

extension ExtensionNativeProxy: WidgetCameraService {}

extension ExtensionHostServer {
    /// Answers the `camera.*` calls. The gate has already checked them.
    func dispatchCamera(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        throw Self.notImplementedYet(name)
    }
}
