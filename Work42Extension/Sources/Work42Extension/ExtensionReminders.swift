// ExtensionReminders.swift — `services.reminders` over the extension wire (SDK 3.7.0, WOR-903).
//
// Wire: `reminders.lists` takes `ExtensionEmpty`, `reminders.list` a `ReminderQuery`, `reminders.add` a `ReminderDraft`,
// `reminders.update` an `ExtensionPayload.ReminderChange`, `reminders.complete` an `ExtensionPayload.ReminderCompletion`;
// `reminders.changes` is a host stream. The three that change a reminder carry a request id and never run twice. Scaffold
// (WP0): the payloads are final (the iPad route encodes them); the proxy answers with the protocol's 'host lacks' defaults and
// the host refuses every call with `notImplementedYet`, after the gate. WP-A fills in the proxy methods and `dispatchReminders`.

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    nonisolated public struct ReminderChange: Codable, Sendable, Equatable {
        public var id: String
        public var changes: ReminderUpdate
        public init(id: String, changes: ReminderUpdate) {
            self.id = id
            self.changes = changes
        }
    }

    nonisolated public struct ReminderCompletion: Codable, Sendable, Equatable {
        public var id: String
        public var completed: Bool
        public init(id: String, completed: Bool) {
            self.id = id
            self.completed = completed
        }
    }
}

extension ExtensionNativeProxy: WidgetRemindersService {}

extension ExtensionHostServer {
    /// Answers the `reminders.*` calls. The gate has already checked them.
    func dispatchReminders(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        throw Self.notImplementedYet(name)
    }
}
