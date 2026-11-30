// ExtensionNativeProxy.swift — the native macOS services inside an extension process (SDK 3.7.0, WOR-903).
//
// One object carries every native service (`WidgetCapabilities.native`): each service's file adds its conformance
// (`extension ExtensionNativeProxy: WidgetContactsService`), its payloads (`extension ExtensionPayload`) and the host's answer
// (`extension ExtensionHostServer { func dispatchContacts(...) }`), so no two services share a file. Until a service's file
// is filled in, the proxy answers its calls with the protocol's 'host lacks' default and the host refuses them with
// `notImplementedYet`, after the gate.

import Foundation
import Work42PluginKit

/// Sends the native services' calls to Work42 over the extension's channel, for the widget and session of `scope`.
nonisolated public struct ExtensionNativeProxy: Sendable {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
}

extension ExtensionHostServer {
    /// What a native service call answers until the service's file implements it: a named 'host lacks' error. The gate has
    /// already run by then, so a refused call never gets here.
    nonisolated static func notImplementedYet(_ name: ExtensionCallName) -> WidgetServiceError {
        WidgetServiceError.hostLacks("\(name.rawValue) (not implemented yet in this Work42)")
    }
}
