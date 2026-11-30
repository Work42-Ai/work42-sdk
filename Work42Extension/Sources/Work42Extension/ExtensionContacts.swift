// ExtensionContacts.swift — `services.contacts` over the extension wire (SDK 3.7.0, WOR-903).
//
// Wire: `contacts.search` takes a `ContactQuery` and answers a `ContactPage`; `contacts.get` takes an
// `ExtensionPayload.ContactIds` and answers `ExtensionPayload.ContactList`; `contacts.me` takes an
// `ExtensionPayload.ContactFields` and answers `ExtensionPayload.OptionalContact`; `contacts.changes` is a host stream of
// `ExtensionEmpty`, opened with `recheck` so revoking the permission ends it. The gate checks `contacts` before any of them
// runs. A host with no contacts service answers 'host lacks', as does a 3.6.0 host (it has no such call).

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    nonisolated public struct ContactIds: Codable, Sendable, Equatable {
        public var ids: [String]
        public var fields: Set<ContactField>
        public init(ids: [String], fields: Set<ContactField>) {
            self.ids = ids
            self.fields = fields
        }
    }

    nonisolated public struct ContactFields: Codable, Sendable, Equatable {
        public var fields: Set<ContactField>
        public init(fields: Set<ContactField>) { self.fields = fields }
    }

    /// The answer of `contacts.get`.
    nonisolated public struct ContactList: Codable, Sendable, Equatable {
        public var contacts: [Contact]
        public init(contacts: [Contact]) { self.contacts = contacts }
    }

    /// The answer of `contacts.me`: nil when the person has no card of their own.
    nonisolated public struct OptionalContact: Codable, Sendable, Equatable {
        public var contact: Contact?
        public init(contact: Contact?) { self.contact = contact }
    }
}

nonisolated extension ExtensionNativeProxy: WidgetContactsService {
    public func search(_ query: ContactQuery) async throws -> ContactPage {
        try await callNativeService(.contactsSearch, query, what: "contacts.search(_:)", as: ContactPage.self)
    }

    public func contacts(ids: [String], fields: Set<ContactField>) async throws -> [Contact] {
        try await callNativeService(.contactsGet, ExtensionPayload.ContactIds(ids: ids, fields: fields),
                             what: "contacts.contacts(ids:fields:)", as: ExtensionPayload.ContactList.self).contacts
    }

    public func me(fields: Set<ContactField>) async throws -> Contact? {
        try await callNativeService(.contactsMe, ExtensionPayload.ContactFields(fields: fields), what: "contacts.me(fields:)",
                             as: ExtensionPayload.OptionalContact.self).contact
    }

    public func contactChanges() -> AsyncThrowingStream<Void, any Error> {
        changeSignals(hostItems(scope, .contactsChanges, ExtensionEmpty(), what: "contacts.contactChanges()", as: ExtensionEmpty.self))
    }
}

nonisolated extension ExtensionNativeProxy {
    /// One native call: a refusal arrives typed, and an old host or one with no such service as 'host lacks' `what`.
    /// Shared by the native services' proxy files.
    func callNativeService<Payload: Encodable & Sendable, Result: Decodable & Sendable>(
        _ name: ExtensionCallName, _ payload: Payload, what: String, as type: Result.Type
    ) async throws -> Result {
        let scope = self.scope
        return try await typedFailure {
            do { return try await scope.call(name, payload, as: type) } catch {
                throw lackingHost(error, call: name, what: what)
            }
        }
    }

    /// A change stream whose items carry nothing: each item is one "something changed".
    func changeSignals<Item: Sendable>(_ items: AsyncThrowingStream<Item, any Error>) -> AsyncThrowingStream<Void, any Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    for try await _ in items { continuation.yield() }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

extension ExtensionHostServer {
    /// The native service `call` reaches, or nil when Work42 attached none (`UnsupportedWidgetCapability` answers every
    /// service with 'host lacks'). Shared by the native services' dispatch files.
    func attachedNativeService<Service>(_ call: ExtensionCall, _ name: ExtensionCallName, as type: Service.Type) throws -> Service? {
        let native = try capabilities(call).native
        guard !(native is UnsupportedWidgetCapability) else { return nil }
        return native as? Service
    }

    /// Answers the `contacts.*` calls. The gate has already checked them.
    func dispatchContacts(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        func args<T: Decodable>(_ type: T.Type) throws -> T { try ExtensionJSON.decode(type, from: call.payload) }
        // A host with no contacts service says so before reading the payload.
        guard let service = try attachedNativeService(call, name, as: (any WidgetContactsService).self) else {
            throw WidgetServiceError.hostLacks(name.rawValue)
        }
        switch name {
        case .contactsSearch:
            return try .success(try await service.search(try args(ContactQuery.self)))
        case .contactsGet:
            let a = try args(ExtensionPayload.ContactIds.self)
            return try .success(ExtensionPayload.ContactList(contacts: try await service.contacts(ids: a.ids, fields: a.fields)))
        case .contactsMe:
            return try .success(ExtensionPayload.OptionalContact(contact: try await service.me(fields: try args(ExtensionPayload.ContactFields.self).fields)))
        case .contactsChanges:
            let sub = try args(ExtensionSubscription<ExtensionEmpty>.self)
            let source = service.contactChanges()
            open(sub.streamId, scope: scope(call), recheck: recheck) { yield in
                for try await _ in source { yield(try ExtensionJSON.encode(ExtensionEmpty())) }
            }
            return try .success(ExtensionEmpty())
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
