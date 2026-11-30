// ExtensionReminders.swift — `services.reminders` over the extension wire (SDK 3.7.0, WOR-903).
//
// Wire: `reminders.lists` takes `ExtensionEmpty` and answers `ExtensionPayload.ReminderLists`; `reminders.list` takes a
// `ReminderQuery` and answers a `ReminderPage`; `reminders.add` a `ReminderDraft`, `reminders.update` an
// `ExtensionPayload.ReminderChange` and `reminders.complete` an `ExtensionPayload.ReminderCompletion`, each answering the
// `Reminder` as it now is; `reminders.delete` takes an `ExtensionPayload.ReminderRef` and answers the `ReminderDeletion`
// (destructive, cannot be undone); `reminders.changes` is a host stream of `ExtensionEmpty`, opened with `recheck`. The four
// that change a reminder carry a request id and never run twice (`ExtensionCall.nonIdempotentMethods`). The gate checks
// `reminders` before any of them runs. A host with no reminders service, or a 3.6.0 host, answers 'host lacks'.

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

    /// The reminder `reminders.delete` deletes.
    nonisolated public struct ReminderRef: Codable, Sendable, Equatable {
        public var id: String
        public init(id: String) { self.id = id }
    }

    /// The answer of `reminders.lists`.
    nonisolated public struct ReminderLists: Codable, Sendable, Equatable {
        public var lists: [ReminderList]
        public init(lists: [ReminderList]) { self.lists = lists }
    }
}

nonisolated extension ExtensionNativeProxy: WidgetRemindersService {
    public func lists() async throws -> [ReminderList] {
        try await callNativeService(.remindersLists, ExtensionEmpty(), what: "reminders.lists()",
                                    as: ExtensionPayload.ReminderLists.self).lists
    }

    public func reminders(_ query: ReminderQuery) async throws -> ReminderPage {
        try await callNativeService(.remindersList, query, what: "reminders.reminders(_:)", as: ReminderPage.self)
    }

    public func add(_ draft: ReminderDraft) async throws -> Reminder {
        try await callNativeService(.remindersAdd, draft, what: "reminders.add(_:)", as: Reminder.self)
    }

    public func update(id: String, _ changes: ReminderUpdate) async throws -> Reminder {
        try await callNativeService(.remindersUpdate, ExtensionPayload.ReminderChange(id: id, changes: changes),
                                    what: "reminders.update(id:_:)", as: Reminder.self)
    }

    public func complete(id: String, completed: Bool) async throws -> Reminder {
        try await callNativeService(.remindersComplete, ExtensionPayload.ReminderCompletion(id: id, completed: completed),
                                    what: "reminders.complete(id:completed:)", as: Reminder.self)
    }

    public func delete(id: String) async throws -> ReminderDeletion {
        try await callNativeService(.remindersDelete, ExtensionPayload.ReminderRef(id: id), what: "reminders.delete(id:)",
                                    as: ReminderDeletion.self)
    }

    public func reminderChanges() -> AsyncThrowingStream<Void, any Error> {
        changeSignals(hostItems(scope, .remindersChanges, ExtensionEmpty(), what: "reminders.reminderChanges()",
                                as: ExtensionEmpty.self))
    }
}

extension ExtensionHostServer {
    /// Answers the `reminders.*` calls. The gate has already checked them, and the request ledger has already refused a
    /// change it saw before.
    func dispatchReminders(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        func args<T: Decodable>(_ type: T.Type) throws -> T { try ExtensionJSON.decode(type, from: call.payload) }
        guard let service = try attachedNativeService(call, name, as: (any WidgetRemindersService).self) else {
            throw WidgetServiceError.hostLacks(name.rawValue)
        }
        switch name {
        case .remindersLists:
            return try .success(ExtensionPayload.ReminderLists(lists: try await service.lists()))
        case .remindersList:
            return try .success(try await service.reminders(try args(ReminderQuery.self)))
        case .remindersAdd:
            return try .success(try await service.add(try args(ReminderDraft.self)))
        case .remindersUpdate:
            let a = try args(ExtensionPayload.ReminderChange.self)
            return try .success(try await service.update(id: a.id, a.changes))
        case .remindersComplete:
            let a = try args(ExtensionPayload.ReminderCompletion.self)
            return try .success(try await service.complete(id: a.id, completed: a.completed))
        case .remindersDelete:
            return try .success(try await service.delete(id: try args(ExtensionPayload.ReminderRef.self).id))
        case .remindersChanges:
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            let source = service.reminderChanges()
            open(sub.streamId, scope: scope(call), recheck: recheck) { yield in
                for try await _ in source { yield(try ExtensionJSON.encode(ExtensionEmpty())) }
            }
            return try .success(ExtensionEmpty())
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
