// ExtensionMediaLibrary.swift — `services.mediaLibrary` over the extension wire (SDK 3.7.0, WOR-903).
//
// Scaffold (WP0): the proxy answers with the protocol's 'host lacks' defaults and the host refuses every call with
// `notImplementedYet`, after the gate. WP-A fills in the payloads, the proxy methods and `dispatchMediaLibrary`.

import Foundation
import Work42PluginKit

extension ExtensionNativeProxy: WidgetMediaLibraryService {}

extension ExtensionHostServer {
    /// Answers the `mediaLibrary.*` calls. The gate has already checked them.
    func dispatchMediaLibrary(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        throw Self.notImplementedYet(name)
    }
}
