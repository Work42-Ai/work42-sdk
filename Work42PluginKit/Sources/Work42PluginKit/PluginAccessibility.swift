// PluginAccessibility.swift — the focused app, window and selected text, through Work42 (SDK 3.7.0, WOR-903), behind
// `accessibility`.
//
// Read-only: no pressing, typing, setting values or posting events. Secure text fields never give a value or a selection;
// password managers and the login window answer an empty, redacted snapshot; Work42's own windows are left out; only the
// frontmost window is read. `focusChanges` carries no selected text. Reached as `services.accessibility`; a host without it
// answers 'host lacks'.

import Foundation

nonisolated public enum AccessibilityLimits {
    public static let maxSelectedTextLength = 10_000
    public static let maxDepth = 8
    public static let maxNodes = 500
    public static let maxValueLength = 1000
    /// `focusChanges` yields at most one snapshot per this many seconds.
    public static let minChangeIntervalSeconds = 1
}

nonisolated public struct AXSnapshot: Codable, Sendable, Equatable {
    public var appBundleId: String?
    public var appName: String?
    public var windowTitle: String?
    public var focusedRole: String?
    public var focusedSubrole: String?
    public var focusedTitle: String?
    /// nil inside a secure field and in `focusChanges`.
    public var selectedText: String?
    /// The document's `file://` URL, when the app exposes it.
    public var documentURL: String?
    /// True when the app is one Work42 never reads (a password manager); every other field is then nil.
    public var redacted: Bool

    public init(appBundleId: String? = nil, appName: String? = nil, windowTitle: String? = nil, focusedRole: String? = nil,
                focusedSubrole: String? = nil, focusedTitle: String? = nil, selectedText: String? = nil,
                documentURL: String? = nil, redacted: Bool = false) {
        self.appBundleId = appBundleId
        self.appName = appName
        self.windowTitle = windowTitle
        self.focusedRole = focusedRole
        self.focusedSubrole = focusedSubrole
        self.focusedTitle = focusedTitle
        self.selectedText = selectedText
        self.documentURL = documentURL
        self.redacted = redacted
    }
}

nonisolated public struct AXNode: Codable, Sendable, Equatable {
    public var role: String
    public var subrole: String?
    public var title: String?
    public var label: String?
    public var value: String?
    public var frame: NativeRect?
    public var isEnabled: Bool
    public var children: [AXNode]

    public init(role: String, subrole: String? = nil, title: String? = nil, label: String? = nil, value: String? = nil,
                frame: NativeRect? = nil, isEnabled: Bool = true, children: [AXNode] = []) {
        self.role = role
        self.subrole = subrole
        self.title = title
        self.label = label
        self.value = value
        self.frame = frame
        self.isEnabled = isEnabled
        self.children = children
    }
}

nonisolated public struct AXTreeRequest: Codable, Sendable, Equatable {
    public var maxDepth: Int
    public var maxNodes: Int
    /// Values are left out unless asked for, and cut to `AccessibilityLimits.maxValueLength`.
    public var includeValues: Bool

    public init(maxDepth: Int = 4, maxNodes: Int = 200, includeValues: Bool = false) {
        self.maxDepth = maxDepth
        self.maxNodes = maxNodes
        self.includeValues = includeValues
    }

    /// A missing field takes the initializer's default.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        maxDepth = try container.decodeIfPresent(Int.self, forKey: .maxDepth) ?? 4
        maxNodes = try container.decodeIfPresent(Int.self, forKey: .maxNodes) ?? 200
        includeValues = try container.decodeIfPresent(Bool.self, forKey: .includeValues) ?? false
    }

    private enum CodingKeys: String, CodingKey { case maxDepth, maxNodes, includeValues }
}

/// Reads what the person is focused on. Needs the `accessibility` permission on every call.
nonisolated public protocol WidgetAccessibilityService: Sendable {
    func focused() async throws -> AXSnapshot
    /// The frontmost window's elements, bounded by `request`.
    func focusedWindowTree(_ request: AXTreeRequest) async throws -> AXNode
    /// App, window and focus changes, at least a second apart, with no selected text.
    func focusChanges() -> AsyncThrowingStream<AXSnapshot, any Error>
}

nonisolated public extension WidgetAccessibilityService {
    func focused() async throws -> AXSnapshot {
        throw WidgetServiceError.hostLacks("accessibility.focused()")
    }

    func focusedWindowTree(_ request: AXTreeRequest) async throws -> AXNode {
        throw WidgetServiceError.hostLacks("accessibility.focusedWindowTree(_:)")
    }

    func focusChanges() -> AsyncThrowingStream<AXSnapshot, any Error> {
        AsyncThrowingStream { $0.finish(throwing: WidgetServiceError.hostLacks("accessibility.focusChanges()")) }
    }
}

extension UnsupportedWidgetCapability: WidgetAccessibilityService {}

extension WidgetCapabilities {
    /// The accessibility service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var accessibility: any WidgetAccessibilityService {
        (native as? any WidgetAccessibilityService) ?? UnsupportedWidgetCapability()
    }
}

extension SessionServices {
    /// The focused app, window and selected text, behind the `accessibility` permission (SDK 3.7.0).
    @MainActor public var accessibility: any WidgetAccessibilityService { capabilities.accessibility }
}

extension WidgetBackgroundServices {
    @MainActor public var accessibility: any WidgetAccessibilityService { capabilities.accessibility }
}
