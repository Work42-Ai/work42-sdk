// PluginContacts.swift — the person's contacts, read through Work42 (SDK 3.7.0, WOR-903), behind the `contacts` permission.
//
// Read-only and minimal: a call names the fields it wants and gets only those. Never notes, images, relations, social
// profiles, groups or any write. Paged, at most `ContactLimits.maxPageSize` a call, in a stable order. Reached as
// `services.contacts`; a host without it (or Work42 before 3.7.0) answers every call with the 'host lacks' error. On an iPad,
// `search`, `contacts(ids:fields:)` and `me` are answered by the Mac with its Always allow decision; `contactChanges` is not
// (poll instead).

import Foundation

/// A field a contacts call may fetch. A plugin asks for what it shows; everything else stays nil.
nonisolated public struct ContactField: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public static let name: ContactField = "name"
    public static let organization: ContactField = "organization"
    public static let jobTitle: ContactField = "jobTitle"
    public static let emails: ContactField = "emails"
    public static let phones: ContactField = "phones"
    public static let postalAddresses: ContactField = "postalAddresses"
    public static let birthday: ContactField = "birthday"
}

nonisolated public enum ContactLimits {
    public static let defaultPageSize = 25
    public static let maxPageSize = 100
    /// The most ids `contacts(ids:fields:)` takes.
    public static let maxIds = 100
    /// The most emails and phones returned per contact.
    public static let maxValuesPerField = 20
}

nonisolated public struct ContactQuery: Codable, Sendable, Equatable {
    /// Matches the name.
    public var text: String?
    /// Matches an email address exactly.
    public var email: String?
    /// Matches a phone number.
    public var phone: String?
    public var fields: Set<ContactField>
    public var cursor: String?
    public var limit: Int?

    public init(text: String? = nil, email: String? = nil, phone: String? = nil, fields: Set<ContactField> = [.name, .emails],
                cursor: String? = nil, limit: Int? = nil) {
        self.text = text
        self.email = email
        self.phone = phone
        self.fields = fields
        self.cursor = cursor
        self.limit = limit
    }
}

nonisolated public struct ContactLabeledValue: Codable, Sendable, Equatable {
    public var label: String?
    public var value: String

    public init(label: String? = nil, value: String) {
        self.label = label
        self.value = value
    }
}

nonisolated public struct Contact: Codable, Sendable, Equatable {
    /// Opaque; pass it to `contacts(ids:fields:)`.
    public var id: String
    public var givenName: String?
    public var familyName: String?
    public var organization: String?
    public var jobTitle: String?
    public var emails: [ContactLabeledValue]
    public var phones: [ContactLabeledValue]
    /// Formatted, only when asked for.
    public var postalAddresses: [ContactLabeledValue]?
    /// Only when asked for.
    public var birthday: DateComponents?
    /// The person's own card.
    public var isMe: Bool

    public init(id: String, givenName: String? = nil, familyName: String? = nil, organization: String? = nil,
                jobTitle: String? = nil, emails: [ContactLabeledValue] = [], phones: [ContactLabeledValue] = [],
                postalAddresses: [ContactLabeledValue]? = nil, birthday: DateComponents? = nil, isMe: Bool = false) {
        self.id = id
        self.givenName = givenName
        self.familyName = familyName
        self.organization = organization
        self.jobTitle = jobTitle
        self.emails = emails
        self.phones = phones
        self.postalAddresses = postalAddresses
        self.birthday = birthday
        self.isMe = isMe
    }
}

nonisolated public struct ContactPage: Codable, Sendable, Equatable {
    public var contacts: [Contact]
    public var nextCursor: String?
    /// True when the person shared only some of their contacts with Work42.
    public var limited: Bool

    public init(contacts: [Contact], nextCursor: String? = nil, limited: Bool = false) {
        self.contacts = contacts
        self.nextCursor = nextCursor
        self.limited = limited
    }
}

/// Reads the person's contacts. Needs the `contacts` permission on every call.
nonisolated public protocol WidgetContactsService: Sendable {
    func search(_ query: ContactQuery) async throws -> ContactPage
    /// At most `ContactLimits.maxIds` ids; an id that is gone is left out.
    func contacts(ids: [String], fields: Set<ContactField>) async throws -> [Contact]
    /// The person's own card, or nil when none is set.
    func me(fields: Set<ContactField>) async throws -> Contact?
    /// Yields when the contacts change (debounced). Named apart from the other services' change streams, which the same
    /// host object may serve.
    func contactChanges() -> AsyncThrowingStream<Void, any Error>
}

nonisolated public extension WidgetContactsService {
    func search(_ query: ContactQuery) async throws -> ContactPage {
        throw WidgetServiceError.hostLacks("contacts.search(_:)")
    }

    func contacts(ids: [String], fields: Set<ContactField>) async throws -> [Contact] {
        throw WidgetServiceError.hostLacks("contacts.contacts(ids:fields:)")
    }

    func me(fields: Set<ContactField>) async throws -> Contact? {
        throw WidgetServiceError.hostLacks("contacts.me(fields:)")
    }

    func contactChanges() -> AsyncThrowingStream<Void, any Error> {
        AsyncThrowingStream { $0.finish(throwing: WidgetServiceError.hostLacks("contacts.contactChanges()")) }
    }
}

extension UnsupportedWidgetCapability: WidgetContactsService {}

extension WidgetCapabilities {
    /// The contacts service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var contacts: any WidgetContactsService { (native as? any WidgetContactsService) ?? UnsupportedWidgetCapability() }
}

extension SessionServices {
    /// Reads the person's contacts through Work42, behind the `contacts` permission (SDK 3.7.0).
    @MainActor public var contacts: any WidgetContactsService { capabilities.contacts }
}

extension WidgetBackgroundServices {
    @MainActor public var contacts: any WidgetContactsService { capabilities.contacts }
}
