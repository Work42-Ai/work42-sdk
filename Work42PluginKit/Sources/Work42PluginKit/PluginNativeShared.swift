// PluginNativeShared.swift — what every native macOS service shares (SDK 3.7.0, WOR-903).
//
// `PluginPermissionError` has cases only for the four permissions of 3.3.0, and every native service refuses with another id
// (contacts, reminders, files-and-folders, ...). `PluginPermissionRefusal` reads a refusal of any id back from the wire. The
// rate-limit and shown-widget errors are named so a widget can tell them apart and say what to do. `NativeRect` is a frame
// on screen, for the screen capture and accessibility services.

import Foundation

/// A rectangle in screen points, top-left origin (a `CGRect` that encodes the same on every platform).
nonisolated public struct NativeRect: Codable, Sendable, Equatable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = width
        self.height = height
    }
}

/// A refusal of any permission, read from the error it crossed the wire as (SDK 3.7.0). The four 3.3.0 permissions still
/// read as `PluginPermissionError` too; this covers every id.
nonisolated public struct PluginPermissionRefusal: Equatable, Sendable {
    /// Why the call did not go ahead.
    nonisolated public struct Kind: RawRepresentable, Hashable, Sendable {
        public let rawValue: String
        public init(rawValue: String) { self.rawValue = rawValue }

        /// plugin.yaml does not declare the permission (or, for a per-target one, no declared target covers the call).
        public static let notDeclared = Kind(rawValue: "notDeclared")
        /// The person or macOS said no; `message` says what to do.
        public static let denied = Kind(rawValue: "denied")
    }

    public let id: PluginPermissionID
    public let kind: Kind
    /// What to do about it; empty for `notDeclared`, whose suggestion is on the error.
    public let message: String

    public init(id: PluginPermissionID, kind: Kind, message: String) {
        self.id = id
        self.kind = kind
        self.message = message
    }

    /// The refusal `error` carries, or nil when it is any other failure.
    public init?(_ error: WidgetServiceError) {
        if error.message.hasPrefix(PluginPermissionError.notDeclaredPrefix) {
            let id = String(error.message.dropFirst(PluginPermissionError.notDeclaredPrefix.count))
            guard !id.isEmpty else { return nil }
            self.init(id: PluginPermissionID(rawValue: id), kind: .notDeclared, message: "")
        } else if error.message.hasPrefix(PluginPermissionError.deniedPrefix) {
            let rest = error.message.dropFirst(PluginPermissionError.deniedPrefix.count)
            guard let colon = rest.range(of: ": "), colon.lowerBound > rest.startIndex else { return nil }
            self.init(id: PluginPermissionID(rawValue: String(rest[..<colon.lowerBound])), kind: .denied,
                      message: String(rest[colon.upperBound...]))
        } else {
            return nil
        }
    }

    /// The refusal `error` carries: a `PluginPermissionError` or a `WidgetServiceError` with a refusal's prefix.
    public init?(_ error: any Error) {
        if let typed = error as? PluginPermissionError {
            self.init(typed.serviceError)
        } else if let service = error as? WidgetServiceError {
            self.init(service)
        } else {
            return nil
        }
    }
}

public extension WidgetServiceError {
    nonisolated static let rateLimitedPrefix = "rate limited: "
    nonisolated static let needsShownWidgetPrefix = "needs a shown widget: "

    /// `what` was called more often than Work42 allows (SDK 3.7.0); it may be tried again after `retryAfter` seconds.
    static func rateLimited(what: String, retryAfter: Int) -> WidgetServiceError {
        WidgetServiceError(message: rateLimitedPrefix + "\(what) was called too often; try again in \(retryAfter) s",
                           suggestion: "call it less often")
    }

    /// `what` runs only from a widget shown on screen, never from a background agent or a tool (SDK 3.7.0).
    static func needsShownWidget(what: String) -> WidgetServiceError {
        WidgetServiceError(message: needsShownWidgetPrefix + "\(what) runs only from a widget on screen",
                           suggestion: "call it from the widget's view or an intent the person triggered")
    }

    var isRateLimited: Bool { message.hasPrefix(Self.rateLimitedPrefix) }
    var needsShownWidget: Bool { message.hasPrefix(Self.needsShownWidgetPrefix) }
}
