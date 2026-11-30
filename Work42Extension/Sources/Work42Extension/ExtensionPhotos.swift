// ExtensionPhotos.swift — `services.photos` and `services.picker` over the extension wire (SDK 3.7.0, WOR-903).
//
// Every `photos.*` call is gated (`photos`). The picker calls are open, because the person's pick is the consent, and run
// only from a widget shown on screen (a background agent's call is refused here, a scope rule). `photos.export` and both
// picker calls write files, so they carry a request id and never run twice.

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    nonisolated public struct PhotoAccess: Codable, Sendable {
        public var level: PhotoAccessLevel
        public init(level: PhotoAccessLevel) { self.level = level }
    }
    nonisolated public struct PhotoAlbums: Codable, Sendable {
        public var albums: [PhotoAlbum]
        public init(albums: [PhotoAlbum]) { self.albums = albums }
    }
    nonisolated public struct PhotoThumbnail: Codable, Sendable {
        public var id: String
        public var maxDimension: Int
        public init(id: String, maxDimension: Int) {
            self.id = id
            self.maxDimension = maxDimension
        }
    }
    nonisolated public struct PhotoExported: Codable, Sendable {
        public var file: URL
        public init(file: URL) { self.file = file }
    }
    nonisolated public struct PickPhotos: Codable, Sendable {
        public var limit: Int
        public var directory: String
        public init(limit: Int, directory: String) {
            self.limit = limit
            self.directory = directory
        }
    }
    nonisolated public struct PickFiles: Codable, Sendable {
        public var types: [String]
        public var limit: Int
        public var directory: String
        public init(types: [String], limit: Int, directory: String) {
            self.types = types
            self.limit = limit
            self.directory = directory
        }
    }
    nonisolated public struct Picked: Codable, Sendable {
        public var files: [URL]
        public init(files: [URL]) { self.files = files }
    }
}

extension ExtensionNativeProxy: WidgetPhotosService, WidgetPickerService {
    public func accessLevel() async throws -> PhotoAccessLevel {
        try await captureCall(.photosAccessLevel, ExtensionEmpty(), as: ExtensionPayload.PhotoAccess.self,
                              what: "photos.accessLevel()").level
    }

    public func albums() async throws -> [PhotoAlbum] {
        try await captureCall(.photosAlbums, ExtensionEmpty(), as: ExtensionPayload.PhotoAlbums.self, what: "photos.albums()").albums
    }

    public func assets(_ query: PhotoQuery) async throws -> PhotoPage {
        try await captureCall(.photosAssets, query, as: PhotoPage.self, what: "photos.assets(_:)")
    }

    public func thumbnail(id: String, maxDimension: Int) async throws -> Data {
        try await captureCall(.photosThumbnail, ExtensionPayload.PhotoThumbnail(id: id, maxDimension: maxDimension),
                              as: ExtensionPayload.Bytes.self, what: "photos.thumbnail(id:maxDimension:)").data
    }

    public func export(_ request: PhotoExportRequest) async throws -> URL {
        try await captureCall(.photosExport, request, as: ExtensionPayload.PhotoExported.self, what: "photos.export(_:)").file
    }

    public func pickPhotos(limit: Int, directory: String) async throws -> [URL] {
        try await captureCall(.pickerPickPhotos, ExtensionPayload.PickPhotos(limit: limit, directory: directory),
                              as: ExtensionPayload.Picked.self, what: "picker.pickPhotos(limit:directory:)").files
    }

    public func pickFiles(types: [String], limit: Int, directory: String) async throws -> [URL] {
        try await captureCall(.pickerPickFiles, ExtensionPayload.PickFiles(types: types, limit: limit, directory: directory),
                              as: ExtensionPayload.Picked.self, what: "picker.pickFiles(types:limit:directory:)").files
    }
}

extension ExtensionHostServer {
    /// Answers the `photos.*` and `picker.*` calls. The gate has already checked them.
    func dispatchPhotos(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        func args<T: Decodable>(_ type: T.Type) throws -> T { try ExtensionJSON.decode(type, from: call.payload) }
        if name == .pickerPickPhotos || name == .pickerPickFiles { try Self.requireShownWidget(call) }
        let capabilities = try captureCapabilities(call, what: name.rawValue)
        switch name {
        case .photosAccessLevel:
            return try .success(ExtensionPayload.PhotoAccess(level: try await capabilities.photos.accessLevel()))
        case .photosAlbums:
            return try .success(ExtensionPayload.PhotoAlbums(albums: try await capabilities.photos.albums()))
        case .photosAssets:
            return try .success(try await capabilities.photos.assets(try args(PhotoQuery.self)))
        case .photosThumbnail:
            let a = try args(ExtensionPayload.PhotoThumbnail.self)
            return try .success(ExtensionPayload.Bytes(data: try await capabilities.photos.thumbnail(id: a.id, maxDimension: a.maxDimension)))
        case .photosExport:
            return try .success(ExtensionPayload.PhotoExported(file: try await capabilities.photos.export(try args(PhotoExportRequest.self))))
        case .pickerPickPhotos:
            let a = try args(ExtensionPayload.PickPhotos.self)
            return try .success(ExtensionPayload.Picked(files: try await capabilities.picker.pickPhotos(limit: a.limit, directory: a.directory)))
        case .pickerPickFiles:
            let a = try args(ExtensionPayload.PickFiles.self)
            let files = try await capabilities.picker.pickFiles(types: a.types, limit: a.limit, directory: a.directory)
            return try .success(ExtensionPayload.Picked(files: files))
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
