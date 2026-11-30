// PluginPhotos.swift — the photo library behind `photos`, and the picker, which needs no permission (SDK 3.7.0, WOR-903).
//
// The picker is the better default: the person picks, Work42 copies what was picked into the session folder (or a declared
// read-write folder), and the pick is the consent. Library reads are the bounded second path: paged metadata with no
// location, faces or camera EXIF, thumbnails at most 512 px, exports re-encoded with every metadata dictionary stripped. An
// asset only in iCloud is never downloaded silently. Reached as `services.photos` and `services.picker`; a host without them
// answers 'host lacks'.

import Foundation

nonisolated public enum PhotoLimits {
    public static let defaultPageSize = 50
    public static let maxPageSize = 200
    public static let maxThumbnailDimension = 512
    public static let maxThumbnailBytes = 256 * 1024
    public static let defaultExportDimension = 2048
    public static let maxExportDimension = 4096
    public static let maxExportBytes = 50 * 1024 * 1024
    public static let maxPicks = 50
}

/// How much of the library the person shared with Work42.
nonisolated public struct PhotoAccessLevel: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    public static let full: PhotoAccessLevel = "full"
    public static let limited: PhotoAccessLevel = "limited"
    public static let none: PhotoAccessLevel = "none"
}

nonisolated public struct PhotoAlbum: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var count: Int

    public init(id: String, title: String, count: Int) {
        self.id = id
        self.title = title
        self.count = count
    }
}

/// One photo or video, described without its location, faces or camera data.
nonisolated public struct PhotoAsset: Codable, Sendable, Equatable {
    public var id: String
    /// `image`, `video` or `livePhoto`.
    public var mediaType: String
    public var createdAt: Date?
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var duration: Double?
    public var isFavorite: Bool

    public init(id: String, mediaType: String, createdAt: Date? = nil, pixelWidth: Int, pixelHeight: Int,
                duration: Double? = nil, isFavorite: Bool = false) {
        self.id = id
        self.mediaType = mediaType
        self.createdAt = createdAt
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.duration = duration
        self.isFavorite = isFavorite
    }
}

nonisolated public struct PhotoQuery: Codable, Sendable, Equatable {
    public var albumId: String?
    public var mediaTypes: [String]?
    public var from: Date?
    public var to: Date?
    public var favoritesOnly: Bool?
    public var cursor: String?
    public var limit: Int?

    public init(albumId: String? = nil, mediaTypes: [String]? = nil, from: Date? = nil, to: Date? = nil,
                favoritesOnly: Bool? = nil, cursor: String? = nil, limit: Int? = nil) {
        self.albumId = albumId
        self.mediaTypes = mediaTypes
        self.from = from
        self.to = to
        self.favoritesOnly = favoritesOnly
        self.cursor = cursor
        self.limit = limit
    }
}

nonisolated public struct PhotoPage: Codable, Sendable, Equatable {
    public var assets: [PhotoAsset]
    public var nextCursor: String?

    public init(assets: [PhotoAsset], nextCursor: String? = nil) {
        self.assets = assets
        self.nextCursor = nextCursor
    }
}

nonisolated public struct PhotoExportRequest: Codable, Sendable, Equatable {
    public var id: String
    public var maxDimension: Int?
    /// Relative to the session folder, or a declared read-write folder.
    public var directory: String

    public init(id: String, maxDimension: Int? = nil, directory: String) {
        self.id = id
        self.maxDimension = maxDimension
        self.directory = directory
    }
}

/// Reads the photo library. Needs the `photos` permission on every call.
nonisolated public protocol WidgetPhotosService: Sendable {
    func accessLevel() async throws -> PhotoAccessLevel
    /// The person's own albums.
    func albums() async throws -> [PhotoAlbum]
    func assets(_ query: PhotoQuery) async throws -> PhotoPage
    /// A JPEG at most `maxDimension` (≤ `PhotoLimits.maxThumbnailDimension`) on its longer side.
    func thumbnail(id: String, maxDimension: Int) async throws -> Data
    /// A re-encoded JPEG with no metadata, written into `request.directory`.
    func export(_ request: PhotoExportRequest) async throws -> URL
}

nonisolated public extension WidgetPhotosService {
    func accessLevel() async throws -> PhotoAccessLevel {
        throw WidgetServiceError.hostLacks("photos.accessLevel()")
    }

    func albums() async throws -> [PhotoAlbum] {
        throw WidgetServiceError.hostLacks("photos.albums()")
    }

    func assets(_ query: PhotoQuery) async throws -> PhotoPage {
        throw WidgetServiceError.hostLacks("photos.assets(_:)")
    }

    func thumbnail(id: String, maxDimension: Int) async throws -> Data {
        throw WidgetServiceError.hostLacks("photos.thumbnail(id:maxDimension:)")
    }

    func export(_ request: PhotoExportRequest) async throws -> URL {
        throw WidgetServiceError.hostLacks("photos.export(_:)")
    }
}

/// The system picker: the person picks, Work42 copies the picks into `directory` (the session folder or a declared
/// read-write folder) and returns the copies. Needs no permission; runs from a widget shown on screen, one at a time per
/// plugin. A picker the person closes without choosing returns no files. `limit` is clamped to `PhotoLimits.maxPicks`.
nonisolated public protocol WidgetPickerService: Sendable {
    func pickPhotos(limit: Int, directory: String) async throws -> [URL]
    /// `types` are uniform type identifiers (`public.pdf`); empty allows any file.
    func pickFiles(types: [String], limit: Int, directory: String) async throws -> [URL]
}

nonisolated public extension WidgetPickerService {
    func pickPhotos(limit: Int, directory: String) async throws -> [URL] {
        throw WidgetServiceError.hostLacks("picker.pickPhotos(limit:directory:)")
    }

    func pickFiles(types: [String], limit: Int, directory: String) async throws -> [URL] {
        throw WidgetServiceError.hostLacks("picker.pickFiles(types:limit:directory:)")
    }
}

extension UnsupportedWidgetCapability: WidgetPhotosService, WidgetPickerService {}

extension WidgetCapabilities {
    /// The photos service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var photos: any WidgetPhotosService { (native as? any WidgetPhotosService) ?? UnsupportedWidgetCapability() }
    /// The picker (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var picker: any WidgetPickerService { (native as? any WidgetPickerService) ?? UnsupportedWidgetCapability() }
}

extension SessionServices {
    /// Reads the photo library through Work42, behind the `photos` permission (SDK 3.7.0).
    @MainActor public var photos: any WidgetPhotosService { capabilities.photos }
    /// The system photo and file picker, which needs no permission (SDK 3.7.0).
    @MainActor public var picker: any WidgetPickerService { capabilities.picker }
}

extension WidgetBackgroundServices {
    @MainActor public var photos: any WidgetPhotosService { capabilities.photos }
}
