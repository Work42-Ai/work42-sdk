// PluginReminders.swift — the person's reminders through Work42 (SDK 3.7.0, WOR-903), behind the `reminders` permission.
//
// Reads lists and reminders, adds a reminder, edits one, marks one done or not done, and deletes one: what macOS's full
// Reminders access allows. `delete` is destructive and cannot be undone. Every call that changes a reminder carries a
// request id and never runs twice. Never alarms,
// locations of reminders (geofences reveal places) or attachments. Reached as `services.reminders`; a host without it (or
// Work42 before 3.7.0) answers every call with the 'host lacks' error. On an iPad every call but `reminderChanges` is
// answered by the Mac with its Always allow decision.

import Foundation

nonisolated public enum ReminderLimits {
    public static let defaultPageSize = 100
    public static let maxPageSize = 500
    public static let maxTitleLength = 500
    /// Notes longer than this are cut, and `notesTruncated` says so.
    public static let maxNotesLength = 2000
}

nonisolated public struct ReminderList: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var color: String?
    /// The account the list lives in (iCloud, Exchange, On My Mac).
    public var source: String?

    public init(id: String, title: String, color: String? = nil, source: String? = nil) {
        self.id = id
        self.title = title
        self.color = color
        self.source = source
    }
}

nonisolated public struct Reminder: Codable, Sendable, Equatable {
    public var id: String
    public var listId: String
    public var title: String
    public var notes: String?
    public var notesTruncated: Bool
    public var due: DateComponents?
    /// 0 none, 1 high … 9 low, as Reminders stores it.
    public var priority: Int
    public var isCompleted: Bool
    public var completedAt: Date?
    public var url: String?
    public var lastModified: Date?

    public init(id: String, listId: String, title: String, notes: String? = nil, notesTruncated: Bool = false,
                due: DateComponents? = nil, priority: Int = 0, isCompleted: Bool = false, completedAt: Date? = nil,
                url: String? = nil, lastModified: Date? = nil) {
        self.id = id
        self.listId = listId
        self.title = title
        self.notes = notes
        self.notesTruncated = notesTruncated
        self.due = due
        self.priority = priority
        self.isCompleted = isCompleted
        self.completedAt = completedAt
        self.url = url
        self.lastModified = lastModified
    }
}

nonisolated public struct ReminderQuery: Codable, Sendable, Equatable {
    /// nil: every list.
    public var listIds: [String]?
    /// nil: both completed and open reminders.
    public var completed: Bool?
    public var dueFrom: Date?
    public var dueTo: Date?
    public var cursor: String?
    public var limit: Int?

    public init(listIds: [String]? = nil, completed: Bool? = nil, dueFrom: Date? = nil, dueTo: Date? = nil,
                cursor: String? = nil, limit: Int? = nil) {
        self.listIds = listIds
        self.completed = completed
        self.dueFrom = dueFrom
        self.dueTo = dueTo
        self.cursor = cursor
        self.limit = limit
    }
}

nonisolated public struct ReminderPage: Codable, Sendable, Equatable {
    public var reminders: [Reminder]
    public var nextCursor: String?

    public init(reminders: [Reminder], nextCursor: String? = nil) {
        self.reminders = reminders
        self.nextCursor = nextCursor
    }
}

/// A new reminder.
nonisolated public struct ReminderDraft: Codable, Sendable, Equatable {
    /// nil: the default list.
    public var listId: String?
    public var title: String
    public var notes: String?
    public var due: DateComponents?
    public var priority: Int?
    public var url: String?

    public init(listId: String? = nil, title: String, notes: String? = nil, due: DateComponents? = nil, priority: Int? = nil,
                url: String? = nil) {
        self.listId = listId
        self.title = title
        self.notes = notes
        self.due = due
        self.priority = priority
        self.url = url
    }
}

/// What to change on an existing reminder: a nil field stays as it is; `clearDue` removes the due date.
nonisolated public struct ReminderUpdate: Codable, Sendable, Equatable {
    public var listId: String?
    public var title: String?
    public var notes: String?
    public var due: DateComponents?
    public var clearDue: Bool?
    public var priority: Int?
    public var url: String?

    public init(listId: String? = nil, title: String? = nil, notes: String? = nil, due: DateComponents? = nil,
                clearDue: Bool? = nil, priority: Int? = nil, url: String? = nil) {
        self.listId = listId
        self.title = title
        self.notes = notes
        self.due = due
        self.clearDue = clearDue
        self.priority = priority
        self.url = url
    }
}

/// What `delete(id:)` removed: the reminder as it was just before, so a widget can say what is gone.
nonisolated public struct ReminderDeletion: Codable, Sendable, Equatable {
    public var id: String
    public var listId: String
    public var title: String

    public init(id: String, listId: String, title: String) {
        self.id = id
        self.listId = listId
        self.title = title
    }
}

/// Reads, adds, edits, completes and deletes the person's reminders. Needs the `reminders` permission on every call.
nonisolated public protocol WidgetRemindersService: Sendable {
    func lists() async throws -> [ReminderList]
    func reminders(_ query: ReminderQuery) async throws -> ReminderPage
    func add(_ draft: ReminderDraft) async throws -> Reminder
    func update(id: String, _ changes: ReminderUpdate) async throws -> Reminder
    /// Marks the reminder done (`completed` true) or not done.
    func complete(id: String, completed: Bool) async throws -> Reminder
    /// Deletes exactly the reminder `id` from Reminders. Destructive and cannot be undone: it leaves Reminders on every
    /// device the list syncs to. An unknown id, or a reminder in a list the person cannot change, is refused and nothing
    /// is deleted. Carries a request id, so it never runs twice.
    func delete(id: String) async throws -> ReminderDeletion
    /// Yields when reminders change (debounced; calendar-only changes are left out).
    func reminderChanges() -> AsyncThrowingStream<Void, any Error>
}

nonisolated public extension WidgetRemindersService {
    func lists() async throws -> [ReminderList] {
        throw WidgetServiceError.hostLacks("reminders.lists()")
    }

    func reminders(_ query: ReminderQuery) async throws -> ReminderPage {
        throw WidgetServiceError.hostLacks("reminders.reminders(_:)")
    }

    func add(_ draft: ReminderDraft) async throws -> Reminder {
        throw WidgetServiceError.hostLacks("reminders.add(_:)")
    }

    func update(id: String, _ changes: ReminderUpdate) async throws -> Reminder {
        throw WidgetServiceError.hostLacks("reminders.update(id:_:)")
    }

    func complete(id: String, completed: Bool) async throws -> Reminder {
        throw WidgetServiceError.hostLacks("reminders.complete(id:completed:)")
    }

    func delete(id: String) async throws -> ReminderDeletion {
        throw WidgetServiceError.hostLacks("reminders.delete(id:)")
    }

    func reminderChanges() -> AsyncThrowingStream<Void, any Error> {
        AsyncThrowingStream { $0.finish(throwing: WidgetServiceError.hostLacks("reminders.reminderChanges()")) }
    }
}

extension UnsupportedWidgetCapability: WidgetRemindersService {}

extension WidgetCapabilities {
    /// The reminders service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var reminders: any WidgetRemindersService { (native as? any WidgetRemindersService) ?? UnsupportedWidgetCapability() }
}

extension SessionServices {
    /// Reads and changes the person's reminders through Work42, behind the `reminders` permission (SDK 3.7.0).
    @MainActor public var reminders: any WidgetRemindersService { capabilities.reminders }
}

extension WidgetBackgroundServices {
    @MainActor public var reminders: any WidgetRemindersService { capabilities.reminders }
}
