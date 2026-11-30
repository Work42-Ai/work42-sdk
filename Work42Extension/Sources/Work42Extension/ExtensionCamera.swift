// ExtensionCamera.swift — `services.camera` over the extension wire (SDK 3.7.0, WOR-903).
//
// `camera.devices` is open; `camera.capturePhoto` and `camera.scanCodes` are gated (`camera`) and run only from a widget
// shown on screen: a background agent's call is refused here with `needsShownWidget`, which is a scope rule, not a permission
// check (the gate has already run). Work42 rate-limits captures and shows the camera line on the plugin's pill.

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    nonisolated public struct CameraDevices: Codable, Sendable {
        public var devices: [CameraDevice]
        public init(devices: [CameraDevice]) { self.devices = devices }
    }
    nonisolated public struct CameraScan: Codable, Sendable {
        public var device: String?
        public var timeoutSeconds: Int
        public init(device: String?, timeoutSeconds: Int) {
            self.device = device
            self.timeoutSeconds = timeoutSeconds
        }
    }
    nonisolated public struct CameraCodes: Codable, Sendable {
        public var results: [CodeScanResult]
        public init(results: [CodeScanResult]) { self.results = results }
    }
}

extension ExtensionNativeProxy: WidgetCameraService {
    public func devices() async throws -> [CameraDevice] {
        try await captureCall(.cameraDevices, ExtensionEmpty(), as: ExtensionPayload.CameraDevices.self,
                              what: "camera.devices()").devices
    }

    public func capturePhoto(_ request: CameraPhotoRequest) async throws -> CameraPhoto {
        try await captureCall(.cameraCapturePhoto, request, as: CameraPhoto.self, what: "camera.capturePhoto(_:)")
    }

    public func scanCodes(device: String?, timeoutSeconds: Int) async throws -> [CodeScanResult] {
        try await captureCall(.cameraScanCodes, ExtensionPayload.CameraScan(device: device, timeoutSeconds: timeoutSeconds),
                              as: ExtensionPayload.CameraCodes.self, what: "camera.scanCodes(device:timeoutSeconds:)").results
    }

    /// One call of a capture service (camera, screen capture, photos, picker): a refusal arrives typed, an old host's
    /// "unknown call" as 'host lacks' `what`.
    func captureCall<Payload: Encodable & Sendable, Result: Decodable & Sendable>(
        _ name: ExtensionCallName, _ payload: Payload, as type: Result.Type, what: String
    ) async throws -> Result {
        do {
            return try await scope.call(name, payload, as: type)
        } catch {
            throw PluginPermissionError.typed(lackingHost(error, call: name, what: what))
        }
    }
}

extension ExtensionHostServer {
    /// Answers the `camera.*` calls. The gate has already checked them.
    func dispatchCamera(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        func args<T: Decodable>(_ type: T.Type) throws -> T { try ExtensionJSON.decode(type, from: call.payload) }
        if name != .cameraDevices { try requireShownWidget(call) }
        let camera = try captureCapabilities(call, what: name.rawValue).camera
        switch name {
        case .cameraDevices:
            return try .success(ExtensionPayload.CameraDevices(devices: try await camera.devices()))
        case .cameraCapturePhoto:
            return try .success(try await camera.capturePhoto(try args(CameraPhotoRequest.self)))
        case .cameraScanCodes:
            let a = try args(ExtensionPayload.CameraScan.self)
            let results = try await camera.scanCodes(device: a.device, timeoutSeconds: a.timeoutSeconds)
            return try .success(ExtensionPayload.CameraCodes(results: results))
        default:
            throw Self.notImplementedYet(name)
        }
    }

    /// A capture or a picker runs only for a widget's tile shown right now, never for its background agent or a tool call
    /// answered while no tile is shown (SDK 3.7.0): a scope rule, not a permission check.
    func requireShownWidget(_ call: ExtensionCall) throws {
        if !hasShownWidget(call) { throw WidgetServiceError.needsShownWidget(what: call.name) }
    }

    /// The plugin's services for a capture call. A host with no native services answers 'host lacks' before the payload is
    /// read, the same answer the service's default gives.
    func captureCapabilities(_ call: ExtensionCall, what: String) throws -> WidgetCapabilities {
        let capabilities = try capabilities(call)
        if capabilities.native is UnsupportedWidgetCapability { throw WidgetServiceError.hostLacks(what) }
        return capabilities
    }
}
