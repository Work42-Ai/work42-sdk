// ExtensionDescription.swift — what the host needs to know about an extension's widgets before any session uses them
// (SDK 3.2.0).
//
// In process the host reads a widget's title, icon, size and intents straight off the object. Out of process it reads
// them once, from the handshake: every value here is plain data. What a widget computes live (`isEnabled`,
// `isConfirmed`, `actionAreaTitle`, `.menu` choices, header labels) cannot be read synchronously across a process boundary:
// since 3.4.0 the extension reads it and sends it when it changes (`ExtensionSurfaces.swift`); an extension built with 3.2.0
// or 3.3.0 never does, so its action-area buttons stay enabled and show their static title. A pill, a custom header and
// action-area popovers are described here (3.4.0) and drawn by the extension in a surface of its scene. Item kinds stay
// in-process features.

import Foundation
import Work42PluginKit

/// One intent's static metadata. Its handler stays in the extension; the host calls `extension.performIntent`.
nonisolated public struct ExtensionIntentDescription: Codable, Sendable, Equatable {
    public var name: String
    public var title: String
    public var icon: String
    public var iconImageData: Data?
    public var brandColorHex: String?
    public var keywords: [String]
    /// `palette`, `actionArea`, `header`.
    public var placement: [String]
    /// `labeled`, `icon`, `pill` or (3.4.0) `menu`. A `menu`'s choices are live: they arrive in `widget.state`. A host that
    /// does not know `menu` draws it as `labeled`.
    public var actionAreaStyle: String
    public var requires: String?
    /// `WidgetIntentSpec.livePeriodicTick` (3.4.0): the host re-reads this intent's state every this many seconds.
    public var livePeriodicTick: Double?
    /// `WidgetIntentSpec.audience` (3.9.0): who may press it. Nil: everyone (also every older extension).
    public var audience: WidgetAudience?
    /// True when `WidgetIntentSpec.allowingAgents()` was set (3.9.0). Nil: agents may not press it.
    public var agentsAllowed: Bool?
    /// True when the intent has `onConfirmedTap` (3.9.0): the confirmed button can be pressed, and the host sends
    /// `extension.performIntent` with `confirmedTap`. Nil: a confirmed button is inert.
    public var hasConfirmedTap: Bool?
    /// True when the intent reads differently per viewer (`WidgetIntentSpec.perViewer`, 3.9.0): its state in `widget.state` has
    /// one entry per viewer the host sent with `extension.viewers`. Nil: the same for everyone.
    public var perViewer: Bool?

    public init(name: String, title: String, icon: String, iconImageData: Data? = nil, brandColorHex: String? = nil,
                keywords: [String] = [], placement: [String] = ["palette"], actionAreaStyle: String = "labeled",
                requires: String? = nil) {
        self.name = name; self.title = title; self.icon = icon; self.iconImageData = iconImageData
        self.brandColorHex = brandColorHex; self.keywords = keywords; self.placement = placement
        self.actionAreaStyle = actionAreaStyle; self.requires = requires
    }
}

/// One link matcher (`WidgetLinkMatcher`) as data.
nonisolated public struct ExtensionLinkMatcherDescription: Codable, Sendable, Equatable {
    /// `regex`, `scheme` or `wildcard`.
    public var kind: String
    public var value: String?

    public init(kind: String, value: String? = nil) { self.kind = kind; self.value = value }
}

/// One widget's static metadata.
nonisolated public struct ExtensionWidgetDescription: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var icon: String
    public var iconImageData: Data?
    public var minSize: WidgetMinSize
    public var storageNamespace: String?
    public var collaboration: WidgetCollaboration
    public var scopes: [WidgetScopeSpec]
    public var intents: [ExtensionIntentDescription]
    /// One entry per `linkIntents` element, in order: the host sends `extension.openLink` with that index.
    public var linkIntents: [[ExtensionLinkMatcherDescription]]
    /// The widget conforms to `Work42WidgetBackground`.
    public var hasBackgroundAgent: Bool
    /// The widget conforms to `Work42BrowserBacked` with a surface: the host draws its browser and needs no scene. Read from a
    /// fresh, session-less instance (3.2.0); kept for 3.7.x widgets. A 3.8.0 host prefers `hostBrowser` when it is set.
    public var isBrowserBacked: Bool
    /// `Work42BrowserWidgetOptions.prefersDefaultWidgetHeader` (false when the widget does not conform).
    public var prefersDefaultWidgetHeader: Bool
    /// The widget conforms to `Work42WidgetPill` (3.4.0): its metadata. The host draws the pill from the `pill` surface of
    /// the widget's scene. Nil: no pill.
    public var pillMetadata: WidgetPillMetadata?
    /// The widget conforms to `Work42WidgetCustomHeader` (3.4.0): `contentPadding`. The host draws the header from the
    /// `header` surface. Nil: the default header.
    public var customHeaderContentPadding: Double?
    /// The action-area intents (by name) that open a popover instead of running (`Work42WidgetActionPopovers`, 3.4.0); the
    /// host draws it from the `popover:<name>` surface. Nil or empty: none.
    public var popoverIntents: [String]?
    /// The MCP servers whose tools this widget brings into every session it is in (`Work42WidgetMCPs`, 3.5.0). Nil: none.
    public var mcps: [PluginMCPDescription]?
    /// The widget conforms to `Work42HostBrowserWidget` (3.8.0): read from its type, so it is known before any session or URL.
    /// Work42 activates the widget per session (`extension.activate`), attaches its scene with `hostBrowser`, and draws each
    /// instance's own browser over the spots the scene reports (`scene.browserSpot`). Nil: as before (`isBrowserBacked`).
    public var hostBrowser: HostBrowserDeclaration?

    public init(id: String, title: String, icon: String, iconImageData: Data? = nil, minSize: WidgetMinSize = .zero,
                storageNamespace: String? = nil, collaboration: WidgetCollaboration = .default,
                scopes: [WidgetScopeSpec] = [.use], intents: [ExtensionIntentDescription] = [],
                linkIntents: [[ExtensionLinkMatcherDescription]] = [], hasBackgroundAgent: Bool = false,
                isBrowserBacked: Bool = false, prefersDefaultWidgetHeader: Bool = false) {
        self.id = id; self.title = title; self.icon = icon; self.iconImageData = iconImageData; self.minSize = minSize
        self.storageNamespace = storageNamespace; self.collaboration = collaboration; self.scopes = scopes
        self.intents = intents; self.linkIntents = linkIntents; self.hasBackgroundAgent = hasBackgroundAgent
        self.isBrowserBacked = isBrowserBacked; self.prefersDefaultWidgetHeader = prefersDefaultWidgetHeader
    }
}

extension ExtensionPayload {
    /// `extension.openLink` arguments: which of the widget's `linkIntents` claimed the URL.
    nonisolated public struct OpenLink: Codable, Sendable {
        public var index: Int, url: URL, worktreePath: String?
        public init(index: Int, url: URL, worktreePath: String?) {
            self.index = index; self.url = url; self.worktreePath = worktreePath
        }
    }
}

@MainActor
extension ExtensionWidgetDescription {
    /// Reads `widget`'s metadata. Never activates it.
    public init(describing widget: any Work42Widget) {
        self.init(
            id: widget.id, title: widget.title, icon: widget.icon, iconImageData: widget.iconImageData,
            minSize: widget.minSize, storageNamespace: widget.storageNamespace, collaboration: widget.collaboration,
            scopes: widget.scopes,
            intents: widget.intents.map(ExtensionIntentDescription.init(describing:)),
            linkIntents: widget.linkIntents.map { $0.matchers.map(ExtensionLinkMatcherDescription.init(describing:)) },
            hasBackgroundAgent: widget is any Work42WidgetBackground,
            isBrowserBacked: (widget as? any Work42BrowserBacked)?.browserSurface != nil,
            prefersDefaultWidgetHeader: (widget as? any Work42BrowserWidgetOptions)?.prefersDefaultWidgetHeader ?? false)
        self.pillMetadata = (widget as? any Work42WidgetPill)?.pillMetadata
        self.customHeaderContentPadding = (widget as? any Work42WidgetCustomHeader)?.contentPadding
        if let popovers = widget as? any Work42WidgetActionPopovers {
            // Which intents open a popover is a property of the widget's code, not of a flag: ask it, with a dismiss that does
            // nothing (the view it returns is built and thrown away; nothing is drawn).
            let names = widget.intents.map(\.name).filter { popovers.actionAreaPopover(for: $0, dismiss: {}) != nil }
            self.popoverIntents = names.isEmpty ? nil : names
        }
        if let declared = (widget as? any Work42WidgetMCPs)?.mcpTools, !declared.isEmpty {
            self.mcps = declared.map(PluginMCPDescription.init(describing:))
        }
        self.hostBrowser = (type(of: widget) as? any Work42HostBrowserWidget.Type)?.hostBrowser
    }
}

extension ExtensionIntentDescription {
    @MainActor public init(describing spec: WidgetIntentSpec) {
        let style: String
        switch spec.actionAreaStyle {
        case .icon: style = "icon"
        case .pill: style = "pill"
        case .menu: style = "menu"
        default: style = "labeled"
        }
        self.init(
            name: spec.name, title: spec.title, icon: spec.icon, iconImageData: spec.iconImageData,
            brandColorHex: spec.brandColorHex, keywords: spec.keywords,
            placement: spec.placement.map { placement -> String in
                switch placement {
                case .palette: "palette"
                case .actionArea: "actionArea"
                case .header: "header"
                @unknown default: "palette"
                }
            }.sorted(),
            actionAreaStyle: style, requires: spec.requires)
        self.livePeriodicTick = spec.livePeriodicTick
        // Only what differs from the default goes on the wire, so a plain intent is described exactly as before.
        self.audience = spec.audience == .everyone ? nil : spec.audience
        self.agentsAllowed = spec.agents == .allowed ? true : nil
        self.hasConfirmedTap = spec.onConfirmedTap != nil ? true : nil
        self.perViewer = spec.hasPerViewerState ? true : nil
    }
}

extension ExtensionLinkMatcherDescription {
    @MainActor public init(describing matcher: WidgetLinkMatcher) {
        switch matcher {
        case .regex(let pattern): self.init(kind: "regex", value: pattern)
        case .scheme(let scheme): self.init(kind: "scheme", value: scheme)
        case .wildcard: self.init(kind: "wildcard")
        @unknown default: self.init(kind: "wildcard")
        }
    }

    /// The matcher, or nil for a kind this SDK does not know (the host skips it).
    @MainActor public var matcher: WidgetLinkMatcher? {
        switch kind {
        case "regex": value.map(WidgetLinkMatcher.regex)
        case "scheme": value.map(WidgetLinkMatcher.scheme)
        case "wildcard": .wildcard
        default: nil
        }
    }
}
