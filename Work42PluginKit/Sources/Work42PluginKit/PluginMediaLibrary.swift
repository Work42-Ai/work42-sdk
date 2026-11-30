// PluginMediaLibrary.swift — song and playlist names from the Music library, through Work42 (SDK 3.7.0, WOR-903), behind
// `media-library`.
//
// Metadata only: never file locations, play counts, ratings, skip counts or last-played dates (listening behaviour), no
// artwork, no write, no "now playing". Reached as `services.mediaLibrary`; a host without it (or Work42 before 3.7.0)
// answers 'host lacks'. Mac only: an iPad answers 'host lacks'.

import Foundation

nonisolated public enum MediaLibraryLimits {
    public static let maxPlaylists = 1000
    public static let defaultPageSize = 100
    public static let maxPageSize = 500
}

nonisolated public struct MediaTrack: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var artist: String?
    public var album: String?
    public var genre: String?
    public var durationSeconds: Double
    public var year: Int?

    public init(id: String, title: String, artist: String? = nil, album: String? = nil, genre: String? = nil,
                durationSeconds: Double, year: Int? = nil) {
        self.id = id
        self.title = title
        self.artist = artist
        self.album = album
        self.genre = genre
        self.durationSeconds = durationSeconds
        self.year = year
    }
}

nonisolated public struct MediaPlaylist: Codable, Sendable, Equatable {
    public var id: String
    public var name: String
    public var trackCount: Int
    public var isSmart: Bool

    public init(id: String, name: String, trackCount: Int, isSmart: Bool) {
        self.id = id
        self.name = name
        self.trackCount = trackCount
        self.isSmart = isSmart
    }
}

nonisolated public struct MediaTrackQuery: Codable, Sendable, Equatable {
    public var text: String?
    public var playlistId: String?
    public var cursor: String?
    public var limit: Int?

    public init(text: String? = nil, playlistId: String? = nil, cursor: String? = nil, limit: Int? = nil) {
        self.text = text
        self.playlistId = playlistId
        self.cursor = cursor
        self.limit = limit
    }
}

nonisolated public struct MediaTrackPage: Codable, Sendable, Equatable {
    public var tracks: [MediaTrack]
    public var nextCursor: String?

    public init(tracks: [MediaTrack], nextCursor: String? = nil) {
        self.tracks = tracks
        self.nextCursor = nextCursor
    }
}

/// Reads names from the Music library. Needs the `media-library` permission on every call.
nonisolated public protocol WidgetMediaLibraryService: Sendable {
    func playlists() async throws -> [MediaPlaylist]
    func tracks(_ query: MediaTrackQuery) async throws -> MediaTrackPage
}

nonisolated public extension WidgetMediaLibraryService {
    func playlists() async throws -> [MediaPlaylist] {
        throw WidgetServiceError.hostLacks("mediaLibrary.playlists()")
    }

    func tracks(_ query: MediaTrackQuery) async throws -> MediaTrackPage {
        throw WidgetServiceError.hostLacks("mediaLibrary.tracks(_:)")
    }
}

extension UnsupportedWidgetCapability: WidgetMediaLibraryService {}

extension WidgetCapabilities {
    /// The media library service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var mediaLibrary: any WidgetMediaLibraryService {
        (native as? any WidgetMediaLibraryService) ?? UnsupportedWidgetCapability()
    }
}

extension SessionServices {
    /// Song and playlist names from the Music library, behind the `media-library` permission (SDK 3.7.0).
    @MainActor public var mediaLibrary: any WidgetMediaLibraryService { capabilities.mediaLibrary }
}

extension WidgetBackgroundServices {
    @MainActor public var mediaLibrary: any WidgetMediaLibraryService { capabilities.mediaLibrary }
}
