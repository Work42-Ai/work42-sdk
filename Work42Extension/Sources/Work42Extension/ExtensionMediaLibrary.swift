// ExtensionMediaLibrary.swift — `services.mediaLibrary` over the extension wire (SDK 3.7.0, WOR-903).
//
// Wire: `mediaLibrary.playlists` takes `ExtensionEmpty` and answers `ExtensionPayload.MediaPlaylists`;
// `mediaLibrary.tracks` takes a `MediaTrackQuery` and answers a `MediaTrackPage`. The gate checks `media-library` before
// either runs. A host with no media library service, or a 3.6.0 host, answers 'host lacks'.

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    /// The answer of `mediaLibrary.playlists`.
    nonisolated public struct MediaPlaylists: Codable, Sendable, Equatable {
        public var playlists: [MediaPlaylist]
        public init(playlists: [MediaPlaylist]) { self.playlists = playlists }
    }
}

nonisolated extension ExtensionNativeProxy: WidgetMediaLibraryService {
    public func playlists() async throws -> [MediaPlaylist] {
        try await callNativeService(.mediaLibraryPlaylists, ExtensionEmpty(), what: "mediaLibrary.playlists()",
                                    as: ExtensionPayload.MediaPlaylists.self).playlists
    }

    public func tracks(_ query: MediaTrackQuery) async throws -> MediaTrackPage {
        try await callNativeService(.mediaLibraryTracks, query, what: "mediaLibrary.tracks(_:)", as: MediaTrackPage.self)
    }
}

extension ExtensionHostServer {
    /// Answers the `mediaLibrary.*` calls. The gate has already checked them.
    func dispatchMediaLibrary(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        guard let service = try attachedNativeService(call, name, as: (any WidgetMediaLibraryService).self) else {
            throw WidgetServiceError.hostLacks(name.rawValue)
        }
        switch name {
        case .mediaLibraryPlaylists:
            return try .success(ExtensionPayload.MediaPlaylists(playlists: try await service.playlists()))
        case .mediaLibraryTracks:
            return try .success(try await service.tracks(try ExtensionJSON.decode(MediaTrackQuery.self, from: call.payload)))
        default:
            throw Self.notImplementedYet(name)
        }
    }
}
