// ExtensionFolders.swift — `services.folders` over the extension wire (SDK 3.7.0, WOR-903).
//
// Wire, the diskRead shapes: `folders.stat` takes an `ExtensionPayload.Path`, `folders.list` an `ExtensionPayload.DiskList`,
// `folders.read` an `ExtensionPayload.DiskRead`, `folders.create` a `FolderCreateRequest` (with a request id: it never runs
// twice) and answers an `ExtensionPayload.FolderCreated`, `folders.watch` a host stream of `ExtensionPayload.Path` whose items
// are `[String]`. The rule reads the path (`folderAccess`), so these shapes are fixed by `ExtensionCallPolicy.swift`. A host
// that predates a call answers it as 'host lacks'.

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    /// What `folders.create` answers: where the new file is.
    nonisolated public struct FolderCreated: Codable, Sendable {
        public var path: String
        public init(path: String) { self.path = path }
    }
}

nonisolated extension ExtensionNativeProxy: WidgetFolderService {
    public func item(at path: String) async throws -> DiskEntry {
        try await folderCall(.foldersStat, ExtensionPayload.Path(path: path), what: "folders.item(at:)", as: DiskEntry.self)
    }

    public func list(folder path: String, cursor: String?, limit: Int?) async throws -> DiskListing {
        try await folderCall(.foldersList, ExtensionPayload.DiskList(path: path, cursor: cursor, limit: limit),
                             what: "folders.list(folder:cursor:limit:)", as: DiskListing.self)
    }

    public func read(file path: String, offset: Int64, length: Int) async throws -> DiskChunk {
        try await folderCall(.foldersRead, ExtensionPayload.DiskRead(path: path, offset: offset, length: length),
                             what: "folders.read(file:offset:length:)", as: DiskChunk.self)
    }

    public func create(_ request: FolderCreateRequest) async throws -> URL {
        let created = try await folderCall(.foldersCreate, request, what: "folders.create(_:)", as: ExtensionPayload.FolderCreated.self)
        return URL(fileURLWithPath: created.path)
    }

    public func watch(folder path: String) -> AsyncThrowingStream<[String], any Error> {
        hostItems(scope, .foldersWatch, ExtensionPayload.Path(path: path), what: "folders.watch(folder:)", as: [String].self)
    }

    private func folderCall<Payload: Encodable & Sendable, Result: Decodable & Sendable>(
        _ name: ExtensionCallName, _ payload: Payload, what: String, as type: Result.Type
    ) async throws -> Result {
        let scope = self.scope
        return try await typedFailure {
            do { return try await scope.call(name, payload, as: type) } catch { throw lackingHost(error, call: name, what: what) }
        }
    }
}

extension ExtensionHostServer {
    /// Answers the `folders.*` calls. The gate has already checked (and the host resolved) the folder's target; `watch` asks
    /// `stillAllowed` again before each batch of names.
    func dispatchFolders(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        func args<T: Decodable>(_ type: T.Type) throws -> T { try ExtensionJSON.decode(type, from: call.payload) }
        // A host whose native object has no folder service answers 'host lacks' before anything is decoded or opened.
        let native = try capabilities(call).native
        guard !(native is UnsupportedWidgetCapability), let folders = native as? any WidgetFolderService else {
            throw WidgetServiceError.hostLacks("\(name.rawValue)")
        }
        switch name {
        case .foldersStat:
            return try .success(try await folders.item(at: try args(ExtensionPayload.Path.self).path))
        case .foldersList:
            let a = try args(ExtensionPayload.DiskList.self)
            return try .success(try await folders.list(folder: a.path, cursor: a.cursor, limit: a.limit))
        case .foldersRead:
            let a = try args(ExtensionPayload.DiskRead.self)
            return try .success(try await folders.read(file: a.path, offset: a.offset, length: a.length))
        case .foldersCreate:
            let url = try await folders.create(try args(FolderCreateRequest.self))
            return try .success(ExtensionPayload.FolderCreated(path: url.path))
        case .foldersWatch:
            let sub = try args(ExtensionSubscription<ExtensionPayload.Path>.self)
            let source = folders.watch(folder: sub.arguments.path)
            open(sub.streamId, scope: scope(call), recheck: recheck) { yield in
                for try await names in source { yield(try ExtensionJSON.encode(names)) }
            }
            return try .success(ExtensionEmpty())
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
