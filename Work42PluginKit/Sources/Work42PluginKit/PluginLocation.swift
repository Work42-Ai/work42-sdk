// PluginLocation.swift — where the Mac is, to a city or neighbourhood, through Work42 (SDK 3.7.0, WOR-903), behind `location`.
//
// Never the exact point: the fix is snapped to a fixed grid (so repeated calls cannot be averaged back to the true point),
// cached for `maxAgeSeconds`, and rate limited. A place name, when asked for, is the locality, region, country and time
// zone of the snapped point; never a street or postcode. One-shot only: no updates stream. Reached as `services.location`;
// a host without it answers 'host lacks'.

import Foundation

nonisolated public enum LocationLimits {
    public static let defaultMaxAgeSeconds = 600
    /// The oldest cached fix a request may accept.
    public static let maxMaxAgeSeconds = 3600
    public static let defaultTimeoutSeconds = 15
    public static let maxTimeoutSeconds = 30
    /// A plugin gets a new fix at most once per this many seconds; an answer from the cache is not counted.
    public static let minRequestIntervalSeconds = 60
    /// The side of a grid cell, in metres, for each precision.
    public static let cityCellMeters = 5000.0
    public static let neighbourhoodCellMeters = 500.0
}

/// How coarse the answer is.
nonisolated public struct LocationPrecision: RawRepresentable, Hashable, Codable, Sendable, ExpressibleByStringLiteral {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(stringLiteral value: String) { self.rawValue = value }

    /// About a 5 km grid.
    public static let city: LocationPrecision = "city"
    /// About a 500 m grid.
    public static let neighbourhood: LocationPrecision = "neighbourhood"
}

nonisolated public struct LocationRequest: Codable, Sendable, Equatable {
    public var precision: LocationPrecision
    public var maxAgeSeconds: Int?
    public var timeoutSeconds: Int?
    public var includePlace: Bool?

    public init(precision: LocationPrecision = .city, maxAgeSeconds: Int? = nil, timeoutSeconds: Int? = nil,
                includePlace: Bool? = nil) {
        self.precision = precision
        self.maxAgeSeconds = maxAgeSeconds
        self.timeoutSeconds = timeoutSeconds
        self.includePlace = includePlace
    }

    /// A request with no `precision` asks for `.city`, the coarser one.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        precision = try container.decodeIfPresent(LocationPrecision.self, forKey: .precision) ?? .city
        maxAgeSeconds = try container.decodeIfPresent(Int.self, forKey: .maxAgeSeconds)
        timeoutSeconds = try container.decodeIfPresent(Int.self, forKey: .timeoutSeconds)
        includePlace = try container.decodeIfPresent(Bool.self, forKey: .includePlace)
    }

    private enum CodingKeys: String, CodingKey { case precision, maxAgeSeconds, timeoutSeconds, includePlace }
}

nonisolated public struct LocationPlace: Codable, Sendable, Equatable {
    public var locality: String?
    public var administrativeArea: String?
    public var country: String?
    public var isoCountryCode: String?
    /// An IANA time zone id (`Europe/Madrid`).
    public var timeZone: String?

    public init(locality: String? = nil, administrativeArea: String? = nil, country: String? = nil,
                isoCountryCode: String? = nil, timeZone: String? = nil) {
        self.locality = locality
        self.administrativeArea = administrativeArea
        self.country = country
        self.isoCountryCode = isoCountryCode
        self.timeZone = timeZone
    }
}

nonisolated public struct LocationFix: Codable, Sendable, Equatable {
    /// The centre of the grid cell, not the true point.
    public var latitude: Double
    public var longitude: Double
    /// At least the grid size.
    public var accuracyMeters: Double
    public var timestamp: Date
    public var place: LocationPlace?

    public init(latitude: Double, longitude: Double, accuracyMeters: Double, timestamp: Date, place: LocationPlace? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracyMeters = accuracyMeters
        self.timestamp = timestamp
        self.place = place
    }
}

/// Where the Mac is, coarsely. Needs the `location` permission.
nonisolated public protocol WidgetLocationService: Sendable {
    func current(_ request: LocationRequest) async throws -> LocationFix
}

nonisolated public extension WidgetLocationService {
    func current(_ request: LocationRequest) async throws -> LocationFix {
        throw WidgetServiceError.hostLacks("location.current(_:)")
    }
}

extension UnsupportedWidgetCapability: WidgetLocationService {}

extension WidgetCapabilities {
    /// The location service (SDK 3.7.0): the `native` object when it implements it, else one that answers 'host lacks'.
    public var location: any WidgetLocationService { (native as? any WidgetLocationService) ?? UnsupportedWidgetCapability() }
}

extension SessionServices {
    /// Where the Mac is, to a city or neighbourhood, behind the `location` permission (SDK 3.7.0).
    @MainActor public var location: any WidgetLocationService { capabilities.location }
}

extension WidgetBackgroundServices {
    @MainActor public var location: any WidgetLocationService { capabilities.location }
}
