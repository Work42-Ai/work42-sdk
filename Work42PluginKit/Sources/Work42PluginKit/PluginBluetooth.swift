// PluginBluetooth.swift — is a device of a named kind nearby, through Work42 (SDK 3.7.0, WOR-903), behind `bluetooth`.
//
// A scan must name the service UUIDs it looks for (no wildcard scan: an unfiltered scan is a location fingerprint), runs for at
// most `BluetoothLimits.maxScanSeconds`, and returns no manufacturer data. Peripheral ids differ per plugin, so two plugins
// cannot match up their sightings. No connect, no GATT, no background scan. Reached as `services.bluetooth`; a host without it
// answers 'host lacks'.

import Foundation

nonisolated public enum BluetoothLimits {
    public static let maxServiceUUIDs = 8
    public static let minScanSeconds = 1
    public static let defaultScanSeconds = 5
    public static let maxScanSeconds = 10
    public static let maxPeripherals = 50
}

nonisolated public struct BluetoothScanRequest: Codable, Sendable, Equatable {
    /// 1 to `BluetoothLimits.maxServiceUUIDs` service UUIDs (16-bit `180D`, 32-bit or full 128-bit); required.
    public var serviceUUIDs: [String]
    /// Clamped to `BluetoothLimits.minScanSeconds ... maxScanSeconds`.
    public var durationSeconds: Int

    public init(serviceUUIDs: [String], durationSeconds: Int = BluetoothLimits.defaultScanSeconds) {
        self.serviceUUIDs = serviceUUIDs
        self.durationSeconds = durationSeconds
    }

    /// A request with no service UUIDs decodes, and Work42 refuses it by name; one with no duration scans for the default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        serviceUUIDs = try container.decodeIfPresent([String].self, forKey: .serviceUUIDs) ?? []
        durationSeconds = try container.decodeIfPresent(Int.self, forKey: .durationSeconds) ?? BluetoothLimits.defaultScanSeconds
    }

    private enum CodingKeys: String, CodingKey { case serviceUUIDs, durationSeconds }
}

nonisolated public struct BluetoothPeripheral: Codable, Sendable, Equatable {
    /// Opaque and different for every plugin.
    public var id: String
    public var name: String?
    public var rssi: Int
    public var serviceUUIDs: [String]

    public init(id: String, name: String? = nil, rssi: Int, serviceUUIDs: [String]) {
        self.id = id
        self.name = name
        self.rssi = rssi
        self.serviceUUIDs = serviceUUIDs
    }
}

/// Filtered Bluetooth LE scans. Needs the `bluetooth` permission on every call.
nonisolated public protocol WidgetBluetoothService: Sendable {
    /// `poweredOn`, `poweredOff`, `unsupported` or `unauthorized`.
    func state() async throws -> String
    func scan(_ request: BluetoothScanRequest) async throws -> [BluetoothPeripheral]
}

nonisolated public extension WidgetBluetoothService {
    func state() async throws -> String {
        throw WidgetServiceError.hostLacks("bluetooth.state()")
    }

    func scan(_ request: BluetoothScanRequest) async throws -> [BluetoothPeripheral] {
        throw WidgetServiceError.hostLacks("bluetooth.scan(_:)")
    }
}

extension UnsupportedWidgetCapability: WidgetBluetoothService {}

extension WidgetCapabilities {
    /// The Bluetooth service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var bluetooth: any WidgetBluetoothService { (native as? any WidgetBluetoothService) ?? UnsupportedWidgetCapability() }
}

extension SessionServices {
    /// Filtered Bluetooth LE scans through Work42, behind the `bluetooth` permission (SDK 3.7.0).
    @MainActor public var bluetooth: any WidgetBluetoothService { capabilities.bluetooth }
}

extension WidgetBackgroundServices {
    @MainActor public var bluetooth: any WidgetBluetoothService { capabilities.bluetooth }
}
