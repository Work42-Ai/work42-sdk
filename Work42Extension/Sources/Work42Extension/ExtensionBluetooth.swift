// ExtensionBluetooth.swift — `services.bluetooth` over the extension wire (SDK 3.7.0, WOR-903).
//
// `bluetooth.state` answers `ExtensionPayload.BluetoothState`; `bluetooth.scan` carries a `BluetoothScanRequest` and answers
// `ExtensionPayload.BluetoothPeripherals`. The gate checks `bluetooth` before either runs; a 3.6.0 host answers "unknown
// call", which the proxy turns into 'host lacks'.

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    nonisolated public struct BluetoothState: Codable, Sendable {
        public var state: String
        public init(state: String) { self.state = state }
    }

    nonisolated public struct BluetoothPeripherals: Codable, Sendable {
        public var peripherals: [BluetoothPeripheral]
        public init(peripherals: [BluetoothPeripheral]) { self.peripherals = peripherals }
    }
}

extension ExtensionNativeProxy: WidgetBluetoothService {
    nonisolated public func state() async throws -> String {
        let scope = self.scope
        return try await typedFailure {
            do {
                return try await scope.call(.bluetoothState, ExtensionEmpty(), as: ExtensionPayload.BluetoothState.self).state
            } catch {
                throw lackingHost(error, call: .bluetoothState, what: "bluetooth.state()")
            }
        }
    }

    nonisolated public func scan(_ request: BluetoothScanRequest) async throws -> [BluetoothPeripheral] {
        let scope = self.scope
        return try await typedFailure {
            do {
                return try await scope.call(.bluetoothScan, request, as: ExtensionPayload.BluetoothPeripherals.self).peripherals
            } catch {
                throw lackingHost(error, call: .bluetoothScan, what: "bluetooth.scan(_:)")
            }
        }
    }
}

extension ExtensionHostServer {
    /// Answers the `bluetooth.*` calls. The gate has already checked them.
    func dispatchBluetooth(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        switch name {
        case .bluetoothState:
            return try .success(ExtensionPayload.BluetoothState(state: try await capabilities(call).bluetooth.state()))
        case .bluetoothScan:
            let request = try ExtensionJSON.decode(BluetoothScanRequest.self, from: call.payload)
            return try .success(ExtensionPayload.BluetoothPeripherals(peripherals: try await capabilities(call).bluetooth.scan(request)))
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
