// PluginScreenCapture.swift — a still of a window or a display, through Work42 (SDK 3.7.0, WOR-903), behind `screen-recording`.
//
// Still images only, bounded in size, rate limited, from a widget shown on screen. Work42's own windows, windows that refuse
// sharing and password managers are never captured. `ScreenCaptureTarget.picker` lets the person pick the window (macOS's
// picker) and needs no permission: it travels as its own wire call, `screenCapture.pick`. Reached as
// `services.screenCapture`; a host without it answers 'host lacks'. Closing the picker without a choice throws
// `WidgetServiceError.captureCancelled`. Work42 shows "<Plugin> captured your screen" on the plugin's pill after every capture.

import Foundation

nonisolated public enum ScreenCaptureLimits {
    public static let defaultMaxDimension = 1280
    public static let maxDimension = 1920
    public static let maxInlineBytes = 8 * 1024 * 1024
    public static let maxWindows = 200
    /// Work42 allows one capture per plugin this often, and at most `maxCapturesPerHour` an hour; more is refused with
    /// `WidgetServiceError.rateLimited`.
    public static let minSecondsBetweenCaptures = 5
    public static let maxCapturesPerHour = 60
}

public extension WidgetServiceError {
    nonisolated static let captureCancelledPrefix = "cancelled: "

    /// The person closed macOS's picker without choosing anything (SDK 3.7.0).
    static func captureCancelled(what: String) -> WidgetServiceError {
        WidgetServiceError(message: captureCancelledPrefix + "nothing was picked for \(what)",
                           suggestion: "ask again when the person wants to share something")
    }

    var isCaptureCancelled: Bool { message.hasPrefix(Self.captureCancelledPrefix) }
}

nonisolated public struct ScreenWindow: Codable, Sendable, Equatable {
    public var id: UInt32
    public var appBundleId: String?
    public var appName: String?
    public var title: String?
    public var frame: NativeRect
    public var displayId: UInt32

    public init(id: UInt32, appBundleId: String? = nil, appName: String? = nil, title: String? = nil, frame: NativeRect,
                displayId: UInt32) {
        self.id = id
        self.appBundleId = appBundleId
        self.appName = appName
        self.title = title
        self.frame = frame
        self.displayId = displayId
    }
}

/// What to capture: a window, a display, or what the person picks.
nonisolated public struct ScreenCaptureTarget: Codable, Sendable, Equatable {
    /// `window`, `display` or `picker`.
    public var kind: String
    public var id: UInt32?

    public init(kind: String, id: UInt32? = nil) {
        self.kind = kind
        self.id = id
    }

    public static func window(_ id: UInt32) -> ScreenCaptureTarget { ScreenCaptureTarget(kind: "window", id: id) }
    public static func display(_ id: UInt32) -> ScreenCaptureTarget { ScreenCaptureTarget(kind: "display", id: id) }
    /// The person picks the window; needs no permission.
    public static let picker = ScreenCaptureTarget(kind: "picker")
}

nonisolated public struct ScreenCaptureRequest: Codable, Sendable, Equatable {
    public var target: ScreenCaptureTarget
    public var maxDimension: Int?
    /// `jpeg` (the default) or `png`.
    public var format: String?
    /// Relative to the session folder, or a declared read-write folder; nil returns the bytes.
    public var directory: String?

    public init(target: ScreenCaptureTarget, maxDimension: Int? = nil, format: String? = nil, directory: String? = nil) {
        self.target = target
        self.maxDimension = maxDimension
        self.format = format
        self.directory = directory
    }
}

nonisolated public struct CapturedImage: Codable, Sendable, Equatable {
    public var data: Data?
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

/// Window list and stills. Needs the `screen-recording` permission, except a capture whose target is `.picker`.
nonisolated public protocol WidgetScreenCaptureService: Sendable {
    func windows() async throws -> [ScreenWindow]
    func capture(_ request: ScreenCaptureRequest) async throws -> CapturedImage
}

nonisolated public extension WidgetScreenCaptureService {
    func windows() async throws -> [ScreenWindow] {
        throw WidgetServiceError.hostLacks("screenCapture.windows()")
    }

    func capture(_ request: ScreenCaptureRequest) async throws -> CapturedImage {
        throw WidgetServiceError.hostLacks("screenCapture.capture(_:)")
    }
}

extension UnsupportedWidgetCapability: WidgetScreenCaptureService {}

extension WidgetCapabilities {
    /// The screen capture service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var screenCapture: any WidgetScreenCaptureService {
        (native as? any WidgetScreenCaptureService) ?? UnsupportedWidgetCapability()
    }
}

extension SessionServices {
    /// Stills of a window or display through Work42, behind the `screen-recording` permission (SDK 3.7.0).
    @MainActor public var screenCapture: any WidgetScreenCaptureService { capabilities.screenCapture }
}
