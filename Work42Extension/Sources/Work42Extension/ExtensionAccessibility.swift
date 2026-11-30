// ExtensionAccessibility.swift — `services.accessibility` over the extension wire (SDK 3.7.0, WOR-903).
//
// `accessibility.focused` answers an `AXSnapshot`, `accessibility.tree` carries an `AXTreeRequest` and answers an `AXNode`,
// and `accessibility.focusChanges` is a host stream of `AXSnapshot`s that starts with the current one. The gate checks
// `accessibility` before each runs, and the stream is re-checked before every snapshot, so turning the permission off ends
// it. A 3.6.0 host answers "unknown call", which the proxy turns into 'host lacks'.

import Foundation
import Work42PluginKit

extension ExtensionNativeProxy: WidgetAccessibilityService {
    nonisolated public func focused() async throws -> AXSnapshot {
        let scope = self.scope
        return try await typedFailure {
            do {
                return try await scope.call(.accessibilityFocused, ExtensionEmpty(), as: AXSnapshot.self)
            } catch {
                throw lackingHost(error, call: .accessibilityFocused, what: "accessibility.focused()")
            }
        }
    }

    nonisolated public func focusedWindowTree(_ request: AXTreeRequest) async throws -> AXNode {
        let scope = self.scope
        return try await typedFailure {
            do {
                return try await scope.call(.accessibilityTree, request, as: AXNode.self)
            } catch {
                throw lackingHost(error, call: .accessibilityTree, what: "accessibility.focusedWindowTree(_:)")
            }
        }
    }

    nonisolated public func focusChanges() -> AsyncThrowingStream<AXSnapshot, any Error> {
        hostItems(scope, .accessibilityFocusChanges, ExtensionEmpty(), what: "accessibility.focusChanges()", as: AXSnapshot.self)
    }
}

extension ExtensionHostServer {
    /// Answers the `accessibility.*` calls. The gate has already checked them; `recheck` re-checks the focus stream.
    func dispatchAccessibility(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        switch name {
        case .accessibilityFocused:
            return try .success(try await capabilities(call).accessibility.focused())
        case .accessibilityTree:
            let request = try ExtensionJSON.decode(AXTreeRequest.self, from: call.payload)
            return try .success(try await capabilities(call).accessibility.focusedWindowTree(request))
        case .accessibilityFocusChanges:
            let sub = try ExtensionJSON.decode(ExtensionSubscription<ExtensionEmpty>.self, from: call.payload)
            let source = try capabilities(call).accessibility.focusChanges()
            try await openAfterFirstItem(sub.streamId, call, recheck: recheck, source)
            return try .success(ExtensionEmpty())
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
