// DemandTypes.swift — the vocabulary of the demand registry (WOR-1133).
//
// A *resource* is anything that costs memory, CPU or a process while it is alive and can be rebuilt: a web page,
// a file watcher, a language server. A *consumer* is whoever needs it: a view on screen, a remote device, an agent
// tool call, a recording, a background agent. The registry keeps a resource awake while any consumer holds a
// `Demand` on it and puts it to sleep, after a grace period, when none does.

import Foundation

/// Names a resource. `namespace` is its kind (`page`, `files`, `lsp`), `scope` the session or plugin it belongs
/// to, `id` the instance. Two keys are the same resource when all three match.
public nonisolated struct ResourceKey: Hashable, Sendable, CustomStringConvertible {
    public let namespace: String
    public let scope: String
    public let id: String

    public init(namespace: String, scope: String, id: String) {
        self.namespace = namespace
        self.scope = scope
        self.id = id
    }

    public var description: String { "\(namespace)/\(scope)/\(id)" }
}

/// Why a consumer wants a resource. The kind is what a debug view and telemetry group by.
public nonisolated enum ConsumerKind: String, Sendable, CaseIterable {
    /// A person looking at it on this Mac.
    case view
    /// A person looking at it on another device (iPad, phone, web).
    case remote
    /// An agent's tool call acting on it, with its linger.
    case agentTool
    /// A recording or capture is running against it.
    case recording
    /// A background agent of a widget or plugin.
    case background
    /// A scheduled routine run.
    case routine
    /// A one-off request in flight (a preview, a render, a state it cannot lose).
    case request
    /// A search in flight.
    case search
    /// An editor with unsaved or live state on it.
    case editor
}

/// One holder of a resource. `connection` ties the holder to a remote device's connection so a disconnect can
/// revoke everything it held at once.
public nonisolated struct Consumer: Hashable, Sendable {
    public let id: String
    public let kind: ConsumerKind
    public let label: String
    public let connection: UUID?

    public init(id: String, kind: ConsumerKind, label: String, connection: UUID? = nil) {
        self.id = id
        self.kind = kind
        self.label = label
        self.connection = connection
    }
}

/// Where a resource is in its life.
public nonisolated enum ResourceState: String, Sendable {
    /// In use (or just built) and fully alive.
    case awake
    /// Nobody holds it; it stays alive until the grace period ends.
    case grace
    /// Being rebuilt for a new holder.
    case waking
    /// Being released after its grace ended.
    case sleeping
    /// Released. Costs nothing; wakes when someone asks.
    case asleep
}

public nonisolated struct HolderStatus: Sendable, Equatable {
    public let kind: ConsumerKind
    public let label: String
    public let ageSeconds: Double
    /// Seconds until the holder's lease runs out; nil for a holder with no lease.
    public let leaseRemainingSeconds: Double?
}

public nonisolated struct DemandStatus: Sendable, Equatable {
    public let key: ResourceKey
    public let state: ResourceState
    public let holders: [HolderStatus]
    /// Seconds until a resource in `grace` goes to sleep.
    public let graceRemainingSeconds: Double?
}

public nonisolated enum DemandError: Error, Equatable, Sendable {
    /// The demand was released, revoked or its lease ran out before the resource was ready.
    case released
    /// The resource was unregistered while a caller waited for it.
    case unregistered
    /// The resource's wake handler threw.
    case wakeFailed(String)
}

/// How many registered resources are not asleep, by namespace. Readable from any thread, so telemetry on a
/// utility queue can read it without hopping to the main actor.
public nonisolated final class DemandCounts: @unchecked Sendable {
    private let lock = NSLock()
    private var counts: [String: Int] = [:]

    public init() {}

    public func awakeByNamespace() -> [String: Int] {
        lock.lock()
        defer { lock.unlock() }
        return counts
    }

    func set(_ new: [String: Int]) {
        lock.lock()
        counts = new
        lock.unlock()
    }
}
