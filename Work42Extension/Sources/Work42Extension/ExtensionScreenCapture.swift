// ExtensionScreenCapture.swift — `services.screenCapture` over the extension wire (SDK 3.7.0, WOR-903).
//
// Scaffold (WP0): the proxy answers with the protocol's 'host lacks' defaults and the host refuses every call with
// `notImplementedYet`, after the gate. WP-B fills in the payloads, the proxy methods and `dispatchScreenCapture`.

import Foundation
import Work42PluginKit

extension ExtensionNativeProxy: WidgetScreenCaptureService {}

extension ExtensionHostServer {
    /// Answers the `screenCapture.*` calls. The gate has already checked them.
    func dispatchScreenCapture(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        throw Self.notImplementedYet(name)
    }
}
