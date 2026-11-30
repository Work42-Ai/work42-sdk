// ExtensionContacts.swift — `services.contacts` over the extension wire (SDK 3.7.0, WOR-903).
//
// Wire: `contacts.search` takes a `ContactQuery`, `contacts.get` an `ExtensionPayload.ContactIds`, `contacts.me` an
// `ExtensionPayload.ContactFields`, `contacts.changes` is a host stream. Scaffold (WP0): the payloads are final (the iPad
// route encodes them); the proxy answers with the protocol's 'host lacks' defaults and the host refuses every call with
// `notImplementedYet`, after the gate. WP-A fills in the proxy methods and `dispatchContacts`.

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
}

extension ExtensionNativeProxy: WidgetContactsService {}

extension ExtensionHostServer {
    /// Answers the `contacts.*` calls. The gate has already checked them.
    func dispatchContacts(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        throw Self.notImplementedYet(name)
    }
}
