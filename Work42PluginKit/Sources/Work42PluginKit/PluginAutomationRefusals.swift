// PluginAutomationRefusals.swift — Apple Event targets and events no plugin may use (SDK 3.7.0, WOR-903 §4.3).
//
// Some targets turn `automation` into something bigger than "control another app" (keystrokes into any app, running shell
// commands or scripts, moving any file). `ExtensionCallName.rule(payload:)` for `automation.send` refuses them, so the refusal
// is part of the single gate, before the broker or any service. Work42's builder checks them again, and packaging refuses a
// plugin.yaml that declares one as an `automation` target.

import Foundation

nonisolated public extension AppleEventLimits {
    /// Bundle ids no plugin may send an Apple Event to, lowercased (compared case-insensitively). Work42's own bundle id is
    /// refused by Work42 too.
    static let refusedTargets: Set<String> = [
        // keystrokes and clicks into any app (an Accessibility bypass), and `do shell script`
        "com.apple.systemevents",
        // `do script` runs commands (a Run commands bypass)
        "com.apple.terminal", "com.googlecode.iterm2",
        // run arbitrary scripts, workflows and shortcuts
        "com.apple.scripteditor2", "com.apple.automator", "com.apple.shortcuts", "com.apple.shortcuts.events",
        // moves, copies and deletes any file Finder can reach (a files-and-folders and Full Disk Access bypass)
        "com.apple.finder",
        // changes system settings, including the privacy panes
        "com.apple.systempreferences",
        // credentials and the login session
        "com.apple.keychainaccess", "com.apple.passwords", "com.apple.securityagent", "com.apple.loginwindow",
        // builds and runs code
        "com.apple.dt.xcode",
    ]

    /// Events no plugin may send to any target, as `"<class>/<id>"` (`"misc/dosc"`), or `"<class>/*"` for a whole class.
    /// Four-character codes are case-sensitive.
    static let refusedEvents: Set<String> = [
        // Standard Additions, including `do shell script` ('syso'/'exec')
        "syso/*",
        // the scripting component's own events (compile, run a script)
        "ascr/*",
        // do script
        "misc/dosc", "core/dosc",
    ]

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
