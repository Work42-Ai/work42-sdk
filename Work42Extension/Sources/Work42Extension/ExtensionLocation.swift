// ExtensionLocation.swift — `services.location` over the extension wire (SDK 3.7.0, WOR-903).
//
// `location.current` carries a `LocationRequest` and answers a `LocationFix`. The gate checks `location` before it runs; a
// 3.6.0 host answers "unknown call", which the proxy turns into 'host lacks'.

import Foundation
import Work42PluginKit

extension ExtensionNativeProxy: WidgetLocationService {
    nonisolated public func current(_ request: LocationRequest) async throws -> LocationFix {
        let scope = self.scope
        return try await typedFailure {
            do {
                return try await scope.call(.locationCurrent, request, as: LocationFix.self)
            } catch {
                throw lackingHost(error, call: .locationCurrent, what: "location.current(_:)")
            }
        }
    }
}

extension ExtensionHostServer {
    /// Answers the `location.*` calls. The gate has already checked them.
    func dispatchLocation(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        switch name {
        case .locationCurrent:
            let request = try ExtensionJSON.decode(LocationRequest.self, from: call.payload)
            return try .success(try await capabilities(call).location.current(request))
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
