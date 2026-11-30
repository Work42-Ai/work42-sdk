// PluginFolders.swift — a folder the person approved, through Work42 (SDK 3.7.0, WOR-903), behind `files-and-folders`.
//
// A plugin declares each folder as a target of `files-and-folders` in plugin.yaml, with `access: read` (the default),
// `write` (create new files only) or `read-write`; a target is at or under ~/Desktop, ~/Documents or ~/Downloads. Every call is
// confined to a declared target, even through a symbolic link, and needs the permission for that target. Never delete,
// rename, move, overwrite or change attributes; a created file gets a new name on a clash and is quarantined. The shapes and
// limits are the diskRead ones (`DiskEntry`, `DiskListing`, `DiskChunk`, `DiskReadLimits`); the method labels differ from
// diskRead's so one object can serve both. Reached as `services.folders`; a host without it answers 'host lacks'.
//
// A target declared `access: write` is create-only: `create` works, `item`, `list`, `read` and `watch` are refused, so a
// permission to save into ~/Downloads never reads what else is there. After every `create` Work42 shows "Saved <name> to
// <folder> · Show in Finder" on the plugin's pill, which the plugin cannot suppress.

import Foundation

nonisolated public enum FolderLimits {
    /// The most bytes `FolderCreateSource.data` carries.
    public static let maxDataBytes = 16 * 1024 * 1024
    /// The largest file `FolderCreateSource.copy` copies.
    public static let maxCopyBytes: Int64 = 2 * 1024 * 1024 * 1024
    public static let maxNameBytes = 255
    /// How many files one plugin may create in a minute.
    public static let maxCreatesPerMinute = 30
    /// The fewest seconds between two batches of `watch` changes.
    public static let watchDebounceSeconds = 1.0
}

/// What a created file holds: bytes, or a copy of a file in the session folder or a declared `file_access` folder.
nonisolated public struct FolderCreateSource: Codable, Sendable, Equatable {
    public var data: Data?
    public var copyPath: String?

    public init(data: Data? = nil, copyPath: String? = nil) {
        self.data = data
        self.copyPath = copyPath
    }

    public static func data(_ data: Data) -> FolderCreateSource { FolderCreateSource(data: data) }
    public static func copy(path: String) -> FolderCreateSource { FolderCreateSource(copyPath: path) }
}

nonisolated public struct FolderCreateRequest: Codable, Sendable, Equatable {
    /// A declared target, or a folder under one (`~/Downloads`).
    public var folder: String
    /// Sanitised; "name (2).ext" on a clash.
    public var name: String
    public var source: FolderCreateSource
    /// Select the new file in Finder afterwards.
    public var reveal: Bool?

    public init(folder: String, name: String, source: FolderCreateSource, reveal: Bool? = nil) {
        self.folder = folder
        self.name = name
        self.source = source
        self.reveal = reveal
    }
}

/// A folder the plugin declared under `files-and-folders`. Paths are `~/…` or absolute, inside a declared target.
nonisolated public protocol WidgetFolderService: Sendable {
    func item(at path: String) async throws -> DiskEntry
    func list(folder path: String, cursor: String?, limit: Int?) async throws -> DiskListing
    func read(file path: String, offset: Int64, length: Int) async throws -> DiskChunk
    /// Creates a new file (never overwrites); needs a target declared with `access: write` or `read-write`.
    func create(_ request: FolderCreateRequest) async throws -> URL
    /// The names that changed in the folder (debounced).
    func watch(folder path: String) -> AsyncThrowingStream<[String], any Error>
}

nonisolated public extension WidgetFolderService {
    func item(at path: String) async throws -> DiskEntry {
        throw WidgetServiceError.hostLacks("folders.item(at:)")
    }

    func list(folder path: String, cursor: String?, limit: Int?) async throws -> DiskListing {
        throw WidgetServiceError.hostLacks("folders.list(folder:cursor:limit:)")
    }

    func read(file path: String, offset: Int64, length: Int) async throws -> DiskChunk {
        throw WidgetServiceError.hostLacks("folders.read(file:offset:length:)")
    }

    func create(_ request: FolderCreateRequest) async throws -> URL {
        throw WidgetServiceError.hostLacks("folders.create(_:)")
    }

    func watch(folder path: String) -> AsyncThrowingStream<[String], any Error> {
        AsyncThrowingStream { $0.finish(throwing: WidgetServiceError.hostLacks("folders.watch(folder:)")) }
    }
}

extension UnsupportedWidgetCapability: WidgetFolderService {}

extension WidgetCapabilities {
    /// The folder service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var folders: any WidgetFolderService { (native as? any WidgetFolderService) ?? UnsupportedWidgetCapability() }
}

extension SessionServices {
    /// Folders the plugin declared under `files-and-folders`, per target (SDK 3.7.0).
    @MainActor public var folders: any WidgetFolderService { capabilities.folders }
}

extension WidgetBackgroundServices {
    @MainActor public var folders: any WidgetFolderService { capabilities.folders }
}
