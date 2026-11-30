// ExtensionPresence.swift — `services.presence` over the extension wire (SDK 3.7.0, WOR-903).
//
// `presence.state` answers a `PresenceState`; `presence.changes` is a host stream of `PresenceEvent`s that starts with a
// snapshot. Both are open (macOS does not protect idle time or lock state), so the gate never asks. A 3.6.0 host answers
// "unknown call", which the proxy turns into 'host lacks'.

import Foundation
import Work42PluginKit

extension ExtensionPayload {
    /// `presence.changes`: absent asks for `PresenceLimits.minIdleThresholdSeconds`.
    nonisolated public struct PresenceWatch: Codable, Sendable {
        public var idleThresholdSeconds: Int?
        public init(idleThresholdSeconds: Int?) { self.idleThresholdSeconds = idleThresholdSeconds }
    }
}

extension ExtensionNativeProxy: WidgetPresenceService {
    nonisolated public func state() async throws -> PresenceState {
        let scope = self.scope
        return try await typedFailure {
            do {
                return try await scope.call(.presenceState, ExtensionEmpty(), as: PresenceState.self)
            } catch {
                throw lackingHost(error, call: .presenceState, what: "presence.state()")
            }
        }
    }

    nonisolated public func changes(idleThresholdSeconds: Int) -> AsyncThrowingStream<PresenceEvent, any Error> {
        hostItems(scope, .presenceChanges, ExtensionPayload.PresenceWatch(idleThresholdSeconds: idleThresholdSeconds),
                  what: "presence.changes(idleThresholdSeconds:)", as: PresenceEvent.self)
    }
}

extension ExtensionHostServer {
    /// Answers the `presence.*` calls. Both are open: the gate did not ask.
    func dispatchPresence(_ name: ExtensionCallName, _ call: ExtensionCall, recheck: Recheck?) async throws -> ExtensionReply {
        switch name {
        case .presenceState:
            return try .success(try await capabilities(call).presence.state())
        case .presenceChanges:
            let sub = try ExtensionJSON.decode(ExtensionSubscription<ExtensionPayload.PresenceWatch>.self, from: call.payload)
            let threshold = sub.arguments.idleThresholdSeconds ?? PresenceLimits.minIdleThresholdSeconds
            let source = try capabilities(call).presence.changes(idleThresholdSeconds: threshold)
            try await openAfterFirstItem(sub.streamId, call, recheck: recheck, source)
            return try .success(ExtensionEmpty())
        default:
            throw Self.notImplementedYet(name)
        }
    }

    /// Opens `source` as stream `streamId` and returns once its first item is on the way, so a failure before it (a host
    /// without the service, a refusal) is thrown to the caller as the call's error rather than ending an empty stream. Every
    /// native stream starts with a snapshot, so the first item comes at once. With `recheck`, `stillAllowed` is asked before
    /// every item, the first included.
    func openAfterFirstItem<Item: Encodable & Sendable>(_ streamId: UUID, _ call: ExtensionCall, recheck: Recheck?,
                                                         _ source: AsyncThrowingStream<Item, any Error>) async throws {
        let failure: (any Error)? = await withCheckedContinuation { started in
            var signalled = false
            func signal(_ error: (any Error)?) {
                guard !signalled else { return }
                signalled = true
                started.resume(returning: error)
            }
            open(streamId, scope: scope(call), recheck: recheck) { yield in
                do {
                    for try await item in source {
                        signal(nil)
                        yield(try ExtensionJSON.encode(item))
                    }
                } catch {
                    // Before the first item the call fails instead; after it, the stream ends with the error.
                    guard signalled else { signal(error); return }
                    throw error
                }
                signal(nil)
            }
        }
        if let failure { throw failure }
    }
}
