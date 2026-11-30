// PluginCamera.swift — one still or one code scan from a camera, through Work42 (SDK 3.7.0, WOR-903), behind `camera`.
//
// Narrowed on purpose: one frame per call, from a widget shown on screen only (a background agent's call is refused), with
// macOS's camera indicator on while it captures. No video, no preview stream, no background capture. `scanCodes` decodes
// QR and bar codes in Work42 and hands back only their text. The device list needs no permission. Reached as
// `services.camera`; a host without it answers 'host lacks'. Work42 shows "<Plugin> used the camera" on the plugin's pill after
// every capture, which the plugin cannot word or suppress.

import Foundation

nonisolated public enum CameraLimits {
    public static let defaultMaxDimension = 1280
    public static let maxDimension = 2048
    /// The most bytes a capture returns inline (with no `directory`).
    public static let maxInlineBytes = 4 * 1024 * 1024
    public static let maxScanSeconds = 15
    /// Work42 allows one capture or scan per plugin this often, and at most `maxCapturesPerHour` an hour; more is refused
    /// with `WidgetServiceError.rateLimited`.
    public static let minSecondsBetweenCaptures = 2
    public static let maxCapturesPerHour = 60
}

nonisolated public struct CameraDevice: Codable, Sendable, Equatable {
    /// Opaque and different for every plugin, so two plugins cannot match up the same camera.
    public var id: String
    public var name: String
    /// `front`, `external`, `continuity` or `deskView`.
    public var position: String
    public var isDefault: Bool

    public init(id: String, name: String, position: String, isDefault: Bool) {
        self.id = id
        self.name = name
        self.position = position
        self.isDefault = isDefault
    }
}

nonisolated public struct CameraPhotoRequest: Codable, Sendable, Equatable {
    /// A `CameraDevice.id`; nil for the default camera.
    public var device: String?
    public var maxDimension: Int?
    /// `jpeg` (the default) or `heic`.
    public var format: String?
    /// Relative to the session folder, or a declared read-write folder; nil returns the bytes.
    public var directory: String?

    public init(device: String? = nil, maxDimension: Int? = nil, format: String? = nil, directory: String? = nil) {
        self.device = device
        self.maxDimension = maxDimension
        self.format = format
        self.directory = directory
    }
}

nonisolated public struct CameraPhoto: Codable, Sendable, Equatable {
    /// The image, when no `directory` was given.
    public var data: Data?
    /// Where it was written, when a `directory` was given.
    public var file: URL?
    public var width: Int
    public var height: Int
    public var capturedAt: Date

    public init(data: Data? = nil, file: URL? = nil, width: Int, height: Int, capturedAt: Date) {
        self.data = data
        self.file = file
        self.width = width
        self.height = height
        self.capturedAt = capturedAt
    }
}

nonisolated public struct CodeScanResult: Codable, Sendable, Equatable {
    /// `qr`, `ean13`, `code128`, …
    public var symbology: String
    public var payload: String

    public init(symbology: String, payload: String) {
        self.symbology = symbology
        self.payload = payload
    }
}

/// One still or one code scan. `devices()` needs nothing; the others need the `camera` permission.
nonisolated public protocol WidgetCameraService: Sendable {
    func devices() async throws -> [CameraDevice]
    func capturePhoto(_ request: CameraPhotoRequest) async throws -> CameraPhoto
    /// Looks for codes for at most `timeoutSeconds` (up to `CameraLimits.maxScanSeconds`); returns their text, no image.
    func scanCodes(device: String?, timeoutSeconds: Int) async throws -> [CodeScanResult]
}

nonisolated public extension WidgetCameraService {
    func devices() async throws -> [CameraDevice] {
        throw WidgetServiceError.hostLacks("camera.devices()")
    }

    func capturePhoto(_ request: CameraPhotoRequest) async throws -> CameraPhoto {
        throw WidgetServiceError.hostLacks("camera.capturePhoto(_:)")
    }

    func scanCodes(device: String?, timeoutSeconds: Int) async throws -> [CodeScanResult] {
        throw WidgetServiceError.hostLacks("camera.scanCodes(device:timeoutSeconds:)")
    }
}

extension UnsupportedWidgetCapability: WidgetCameraService {}

extension WidgetCapabilities {
    /// The camera service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var camera: any WidgetCameraService { (native as? any WidgetCameraService) ?? UnsupportedWidgetCapability() }
}

extension SessionServices {
    /// One still or one code scan from a camera through Work42, behind the `camera` permission (SDK 3.7.0).
    @MainActor public var camera: any WidgetCameraService { capabilities.camera }
}

extension WidgetBackgroundServices {
    /// A background agent's capture and scan calls are refused (a shown widget only); `devices()` works.
    @MainActor public var camera: any WidgetCameraService { capabilities.camera }
}
