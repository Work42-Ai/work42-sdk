// ExtensionChannel.swift — request/reply and streams over one connection (SDK 3.2.0).
//
// The channel knows nothing about XPC: it sends encoded `ExtensionCall`s through an `ExtensionTransport` and decodes the
// `ExtensionReply`. The extension wires the transport to its NSXPC connection to Work42; tests wire it to an in-memory
// dispatcher. A reply of `nil` means the connection was lost, which every waiting call turns into `interruption`, never
// a retry.

import Foundation
import Work42PluginKit

/// Sends one encoded `ExtensionCall` and hands back the encoded `ExtensionReply`, or `nil` when the connection is gone.
nonisolated public protocol ExtensionTransport: Sendable {
    func send(_ call: Data, reply: @escaping @Sendable (Data?) -> Void)
}

/// A transport backed by a closure, for an NSXPC proxy or a test double.
nonisolated public struct ClosureExtensionTransport: ExtensionTransport {
    private let body: @Sendable (Data, @escaping @Sendable (Data?) -> Void) -> Void

    public init(_ body: @escaping @Sendable (Data, @escaping @Sendable (Data?) -> Void) -> Void) {
        self.body = body
    }

    public func send(_ call: Data, reply: @escaping @Sendable (Data?) -> Void) { body(call, reply) }
}

/// The arguments of a call that opens a stream: the subscriber picks the stream id, so the other side can push items the
/// moment it has them, before the call's reply arrives.
nonisolated public struct ExtensionSubscription<Arguments: Codable & Sendable>: Codable, Sendable {
    public var streamId: UUID
    public var arguments: Arguments

    public init(streamId: UUID, arguments: Arguments) {
        self.streamId = streamId
        self.arguments = arguments
    }
}

/// One side's end of the wire: typed calls, and the streams the other side pushes into.
nonisolated public final class ExtensionChannel: @unchecked Sendable {
    private let transport: any ExtensionTransport
    private let interruption: WidgetServiceError
    private let lock = NSLock()
    private var streams: [UUID: AsyncStream<Data>.Continuation] = [:]
    private var streamErrors: [UUID: WidgetServiceError] = [:]
    private var closed = false

    /// The backoff in front of `subscribe` in this process (WOR-1082): a plugin that subscribes again the moment its stream finishes
    /// is slowed here, before anything is sent, with the same escalation the host applies to the reply (100 ms, 200 ... 5 s, reset after
    /// 30 s). Work42 also holds the reply, which protects every plugin; this one protects the plugin's own process and only plugins
    /// built with this runtime have it.
    @_spi(Telemetry) public var subscribeThrottle = SubscriptionThrottle()
    /// Live streams per gate (service, method, session, widget) above which a new open counts as over the cap.
    static let gateCap = 16
    private struct OpenGate { var throttle: SubscriptionThrottle; var recent: [ContinuousClock.Instant] = [] }
    private var gates: [String: OpenGate] = [:]
    private var liveByGate: [String: Int] = [:]
    private var streamGates: [UUID: String] = [:]

    /// - Parameter interruption: what a waiting call throws when the connection is lost (`hostInterrupted` inside an
    ///   extension, `extensionInterrupted` in the host).
    public init(transport: any ExtensionTransport, interruption: WidgetServiceError = .hostInterrupted) {
        self.transport = transport
        self.interruption = interruption
    }

    /// Sends `call` and returns the decoded reply payload. Throws the callee's `WidgetServiceError`, or `interruption`
    /// when the connection is lost before the reply.
    public func send<Result: Decodable>(_ call: ExtensionCall, as type: Result.Type) async throws -> Result {
        let data = try await sendRaw(call)
        return try ExtensionJSON.decode(type, from: data)
    }

    /// Sends `call` and returns the raw reply payload (an empty object when the callee returned none).
    public func sendRaw(_ call: ExtensionCall) async throws -> Data {
        if isClosed { throw interruption }
        var call = call
        // A call made while an intent runs carries that press's token (3.9.0); after it, none.
        if call.invocation == nil { call.invocation = ExtensionInvocation.current?.liveId }
        let encoded = try ExtensionJSON.encode(call)
        let interruption = self.interruption
        let replyData: Data? = await withCheckedContinuation { continuation in
            transport.send(encoded) { continuation.resume(returning: $0) }
        }
        guard let replyData else { throw interruption }
        let reply = try ExtensionJSON.decode(ExtensionReply.self, from: replyData)
        if let error = reply.error { throw error }
        return reply.payload ?? Data("{}".utf8)
    }

    /// Builds the call (adding a `requestId` when the method is non-idempotent), sends it and decodes the reply.
    public func call<Payload: Encodable, Result: Decodable>(
        _ service: String, _ method: String, sessionId: String?, widgetId: String?, agent: Bool? = nil,
        payload: Payload, as type: Result.Type
    ) async throws -> Result {
        try await send(ExtensionCall.make(service: service, method: method, sessionId: sessionId,
                                          widgetId: widgetId, agent: agent, payload: payload), as: type)
    }

    /// The same, for a call with no result.
    public func call<Payload: Encodable>(_ service: String, _ method: String, sessionId: String?, widgetId: String?,
                                         agent: Bool? = nil, payload: Payload) async throws {
        _ = try await sendRaw(ExtensionCall.make(service: service, method: method, sessionId: sessionId,
                                                 widgetId: widgetId, agent: agent, payload: payload))
    }

    /// Opens a stream: registers it, then asks the other side to start pushing into it. The stream finishes when the other
    /// side ends it, when the call fails, when the connection is lost, or when the consumer stops iterating (which tells the
    /// other side to stop with `stream.cancel`).
    public func subscribe<Arguments: Codable & Sendable>(
        _ service: String, _ method: String, sessionId: String?, widgetId: String?, agent: Bool? = nil, arguments: Arguments
    ) -> AsyncStream<Data> {
        let streamId = UUID()
        let gate = "\(service).\(method)|\(sessionId ?? "-")|\(widgetId ?? "-")|\(agent == true)"
        let stream = register(streamId, sessionId: sessionId, widgetId: widgetId, agent: agent, gate: gate)
        Task {
            do {
                // Slowed first when this widget subscribes in a loop; a reader that stopped meanwhile sends nothing at all.
                guard try await self.admitOpen(gate, streamId) else { return }
                try await self.call(service, method, sessionId: sessionId, widgetId: widgetId, agent: agent,
                                    payload: ExtensionSubscription(streamId: streamId, arguments: arguments))
                // A consumer that stopped before this call was answered sent its `stream.cancel` ahead of the subscription (the two
                // travel as separate requests), so Work42 opened a stream nobody will ever cancel. Say it again now it exists.
                if !self.isRegistered(streamId) {
                    let cancel = ExtensionCallName.streamCancel
                    try? await self.call(cancel.service, cancel.method, sessionId: sessionId, widgetId: widgetId, agent: agent,
                                         payload: ExtensionSubscription(streamId: streamId, arguments: ExtensionEmpty()))
                }
            } catch {
                ExtensionLog.channel.error("subscribe-failed stream=\(ExtensionLog.short(streamId), privacy: .public) call=\(service, privacy: .public).\(method, privacy: .public) error=\(String(describing: error), privacy: .public)")
                self.finishStream(streamId)
            }
        }
        return stream
    }

    /// Opens a stream like `subscribe`, but waits for the other side to accept it, so a refusal (a command that cannot
    /// start, a path that is not allowed) is thrown to the caller instead of ending the stream silently. Returns the
    /// stream's id, which later calls about it (`shell.stop`) name, and the stream. The call carries a `requestId` when
    /// `service.method` is non-idempotent, so a crash never opens it twice.
    public func openStream<Arguments: Codable & Sendable>(
        _ service: String, _ method: String, sessionId: String?, widgetId: String?, agent: Bool? = nil, arguments: Arguments
    ) async throws -> (id: UUID, stream: AsyncStream<Data>) {
        let streamId = UUID()
        let stream = register(streamId, sessionId: sessionId, widgetId: widgetId, agent: agent)
        do {
            try await call(service, method, sessionId: sessionId, widgetId: widgetId, agent: agent,
                           payload: ExtensionSubscription(streamId: streamId, arguments: arguments))
        } catch {
            ExtensionLog.channel.error("open-stream-failed stream=\(ExtensionLog.short(streamId), privacy: .public) call=\(service, privacy: .public).\(method, privacy: .public) error=\(String(describing: error), privacy: .public)")
            finishStream(streamId)
            throw error
        }
        ExtensionLog.channel.info("open-stream-ok stream=\(ExtensionLog.short(streamId), privacy: .public) call=\(service, privacy: .public).\(method, privacy: .public)")
        return (streamId, stream)
    }

    /// Registers stream `streamId` so pushed items reach the returned stream. A closed channel gives a finished stream.
    private func register(_ streamId: UUID, sessionId: String?, widgetId: String?, agent: Bool?, gate: String? = nil) -> AsyncStream<Data> {
        let (stream, continuation) = AsyncStream<Data>.makeStream()
        lock.lock()
        let wasClosed = closed
        if !wasClosed {
            streams[streamId] = continuation
            if let gate { streamGates[streamId] = gate; liveByGate[gate, default: 0] += 1 }
        }
        lock.unlock()
        if wasClosed {
            ExtensionLog.channel.notice("stream-register-refused stream=\(ExtensionLog.short(streamId), privacy: .public) reason=channel-closed")
            continuation.finish()
            return stream
        }
        ExtensionLog.channel.info("stream-register stream=\(ExtensionLog.short(streamId), privacy: .public) session=\(sessionId ?? "-", privacy: .public) widget=\(widgetId ?? "-", privacy: .public)")
        continuation.onTermination = { [weak self] reason in
            guard let self else { return }
            let stillOpen = self.removeStream(streamId)
            ExtensionLog.channel.info("stream-terminated stream=\(ExtensionLog.short(streamId), privacy: .public) reason=\(Self.describe(reason), privacy: .public) byConsumer=\(stillOpen, privacy: .public)")
            // Only a consumer that stopped iterating needs to tell the other side; a finish from the other side does not.
            if stillOpen, case .cancelled = reason {
                let cancel = ExtensionCallName.streamCancel
                Task { try? await self.call(cancel.service, cancel.method, sessionId: sessionId, widgetId: widgetId, agent: agent,
                                            payload: ExtensionSubscription(streamId: streamId, arguments: ExtensionEmpty())) }
            }
        }
        return stream
    }

    /// Hands a pushed item (or the end of a stream) to the stream it belongs to. Unknown stream ids are ignored: the
    /// consumer already stopped.
    public func deliver(_ event: ExtensionStreamEvent) {
        lock.lock()
        let continuation = streams[event.streamId]
        lock.unlock()
        guard let continuation else { return }
        if let item = event.item { continuation.yield(item) }
        if event.finished {
            // Recorded before the stream finishes, so a consumer whose loop just ended finds it.
            if let error = event.error {
                ExtensionLog.channel.error("stream-end-error stream=\(ExtensionLog.short(event.streamId), privacy: .public) message=\(error.message, privacy: .public) suggestion=\(error.suggestion ?? "-", privacy: .public)")
                lock.withLock { streamErrors[event.streamId] = error }
            } else {
                ExtensionLog.channel.info("stream-end stream=\(ExtensionLog.short(event.streamId), privacy: .public)")
            }
            finishStream(event.streamId)
        }
    }

    /// The error stream `streamId` ended with, if the other side ended it with one. Taken once, after the stream finished.
    func takeStreamError(_ streamId: UUID) -> WidgetServiceError? {
        lock.withLock { streamErrors.removeValue(forKey: streamId) }
    }

    /// The connection is gone: every open stream finishes and every later call throws the interruption error.
    public func close() {
        lock.lock()
        closed = true
        let open = streams
        streams.removeAll()
        streamGates.removeAll()
        liveByGate.removeAll()
        gates.removeAll()
        lock.unlock()
        ExtensionLog.channel.error("channel-closed openStreams=\(open.count, privacy: .public) streams=\(open.keys.map(ExtensionLog.short).joined(separator: ","), privacy: .public)")
        for continuation in open.values { continuation.finish() }
    }

    private static func describe(_ reason: AsyncStream<Data>.Continuation.Termination) -> String {
        switch reason {
        case .finished: "finished"
        case .cancelled: "cancelled"
        @unknown default: "unknown"
        }
    }

    public var isClosed: Bool {
        lock.lock(); defer { lock.unlock() }
        return closed
    }

    /// The number of streams still open, for tests.
    public var openStreamCount: Int {
        lock.lock(); defer { lock.unlock() }
        return streams.count
    }

    private func finishStream(_ streamId: UUID) {
        lock.lock()
        let continuation = streams.removeValue(forKey: streamId)
        forgetGate(streamId)
        lock.unlock()
        continuation?.finish()
    }

    private func isRegistered(_ streamId: UUID) -> Bool {
        lock.withLock { streams[streamId] != nil }
    }

    /// Removes the stream and reports whether it was still registered.
    private func removeStream(_ streamId: UUID) -> Bool {
        lock.lock(); defer { lock.unlock() }
        forgetGate(streamId)
        return streams.removeValue(forKey: streamId) != nil
    }

    /// With `lock` held.
    private func forgetGate(_ streamId: UUID) {
        guard let gate = streamGates.removeValue(forKey: streamId) else { return }
        liveByGate[gate, default: 1] -= 1
        if liveByGate[gate] ?? 0 <= 0 { liveByGate[gate] = nil }
    }

    /// The backoff in front of one subscribe. Cheap on the quiet path: one lock, no allocation beyond the gate's few instants.
    /// Returns false when the reader stopped while the open was held back (nothing to send).
    private func admitOpen(_ gate: String, _ streamId: UUID) async throws -> Bool {
        let now = ContinuousClock.now
        let verdict: SubscriptionThrottle.Verdict = lock.withLock {
            var state = gates[gate] ?? OpenGate(throttle: subscribeThrottle)
            state.throttle.baseDelay = subscribeThrottle.baseDelay
            state.throttle.maxDelay = subscribeThrottle.maxDelay
            state.throttle.resetAfter = subscribeThrottle.resetAfter
            state.throttle.burstLimit = subscribeThrottle.burstLimit
            state.throttle.burstWindow = subscribeThrottle.burstWindow
            state.throttle.maxPending = subscribeThrottle.maxPending
            let window = state.throttle.burstWindow
            state.recent.removeAll { now - $0 > window }
            let recentOpens = state.recent.count
            state.recent.append(now)
            let result = state.throttle.admit(overCap: (liveByGate[gate] ?? 0) > Self.gateCap, recentOpens: recentOpens, now: now)
            gates[gate] = state
            return result
        }
        switch verdict {
        case .open:
            return true
        case .wait(let delay):
            defer { lock.withLock { gates[gate]?.throttle.finish() } }
            try await Task.sleep(for: delay)
            return isRegistered(streamId)
        case .refuse(let delay):
            try await Task.sleep(for: delay)
            guard isRegistered(streamId) else { return false }
            throw WidgetServiceError(
                message: "too many subscriptions from this widget, and opens are being slowed down",
                suggestion: "open the stream once and keep reading it; do not subscribe again each time it finishes, and wait before retrying")
        }
    }
}
