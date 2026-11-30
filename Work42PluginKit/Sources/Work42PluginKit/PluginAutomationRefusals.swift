// PluginAutomationRefusals.swift — Apple Event targets and events no plugin may use (SDK 3.7.0, WOR-903 §4.3).
//
// Some targets turn `automation` into something bigger than "control another app" (keystrokes into any app, running shell
// commands or scripts, moving any file). `ExtensionCallName.rule(payload:)` for `automation.send` refuses them, so the refusal
// is part of the single gate, before the broker or any service. Scaffold: the lists are empty until WP-D fills them.

import Foundation

nonisolated public extension AppleEventLimits {
    /// Bundle ids no plugin may send an Apple Event to, lowercased (compared case-insensitively).
    static let refusedTargets: Set<String> = []

    /// Events no plugin may send to any target, as `"<class>/<id>"` (`"syso/exec"`), or `"<class>/*"` for a whole class.
    static let refusedEvents: Set<String> = []

    /// Why `request` may never be sent, or nil when nothing refuses it.
    static func refusal(for request: AppleEventRequest) -> String? {
        if refusedTargets.contains(request.target.lowercased()) {
            return "no plugin may send Apple Events to \(request.target)"
        }
        let event = "\(request.eventClass.rawValue)/\(request.eventID.rawValue)"
        if refusedEvents.contains(event) || refusedEvents.contains("\(request.eventClass.rawValue)/*") {
            return "no plugin may send the Apple Event \(event)"
        }
        return nil
    }
}
