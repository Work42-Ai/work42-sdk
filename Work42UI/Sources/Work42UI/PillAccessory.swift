// PillAccessory.swift — content and interaction requirements for a pill accessory.
// The host measures the content and owns its surface and motion.

import SwiftUI

@MainActor
public protocol PillAccessory {
    /// Whether the hosting panel should take keyboard focus (composer: true).
    var acceptsKeyboard: Bool { get }
    /// Auto-dismiss after this interval once shown (composer: nil = manual).
    var autoDismiss: TimeInterval? { get }
    /// The content to reveal — no motion, no positioning; the system owns those.
    associatedtype Body: View
    @ViewBuilder func makeBody() -> Body
}

/// The max height (points) any `PillAccessory`'s content should ever grow
/// to before switching to internal scrolling — a system-level rule, defined
/// ONCE here, that both the hosting panel (`PillAccessoryPanelController.
/// cappedContentSize`, Work42App) and an accessory's own content (e.g.
/// `PendingCommentsAccessoryList`) read, instead of each independently
/// guessing a number (bug/pill-push-to-talk dogfooding: "our system should
/// tell the accessories what's the area that they can occupy... they can't
/// go lower or higher than certain thresholds" — a prior mismatch between a
/// window-computed cap and the content's own uncapped rendered height was
/// the root cause of the pill "drift" bug this task started from). An
/// accessory whose content might exceed this MUST supply its own internal
/// `ScrollView` — the ceiling is enforced, but the rest of the content must
/// always stay reachable ("we should never prevent the accessory from
/// scrolling or functioning").
public let pillAccessoryMaxContentHeight: CGFloat = 460
