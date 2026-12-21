// ExtensionServiceProxies.swift — `SessionServices` inside an extension process (SDK 3.2.0).
//
// A widget running out of process gets the same `SessionServices` it gets in process; each member is a proxy that sends the
// call to Work42 over the extension's channel, carrying the session and widget the host assigned. `platform` is the one
// exception: opening a link and copying text happen on this Mac either way, so it stays local.
//
// Wire names: `<service>.<method>`, with the payload structs below. The host implements the same names (WOR-863).

import Foundation
import Work42PluginKit

/// Where a proxy sends its calls: the channel plus the session and widget it acts for.
nonisolated public struct ExtensionServiceScope: Sendable {
    public let channel: ExtensionChannel
    public let sessionId: String?
    public let widgetId: String?
    /// True for a background agent's services: its calls are a different scope from the same widget's tile (see
    /// `ExtensionCall.agent`).
    public let agent: Bool

    public init(channel: ExtensionChannel, sessionId: String?, widgetId: String?, agent: Bool = false) {
        self.channel = channel
        self.sessionId = sessionId
        self.widgetId = widgetId
        self.agent = agent
    }

    /// What goes on the wire: absent for a tile, so its calls are byte for byte what they were.
    private var wireAgent: Bool? { agent ? true : nil }

    func call<Payload: Encodable, Result: Decodable>(_ name: ExtensionCallName, _ payload: Payload,
                                                     as type: Result.Type) async throws -> Result {
        try await channel.call(name.service, name.method, sessionId: sessionId, widgetId: widgetId, agent: wireAgent,
                               payload: payload, as: type)
    }

    func call<Payload: Encodable>(_ name: ExtensionCallName, _ payload: Payload) async throws {
        try await channel.call(name.service, name.method, sessionId: sessionId, widgetId: widgetId, agent: wireAgent,
                               payload: payload)
    }

    func subscribe<Arguments: Codable & Sendable>(_ name: ExtensionCallName, _ arguments: Arguments) -> AsyncStream<Data> {
        channel.subscribe(name.service, name.method, sessionId: sessionId, widgetId: widgetId, agent: wireAgent,
                          arguments: arguments)
    }

    func openStream<Arguments: Codable & Sendable>(_ name: ExtensionCallName,
                                                   _ arguments: Arguments) async throws -> (id: UUID, stream: AsyncStream<Data>) {
        try await channel.openStream(name.service, name.method, sessionId: sessionId, widgetId: widgetId, agent: wireAgent,
                                     arguments: arguments)
    }
}

/// The raw stream behind a stream a plugin was handed, opened when the plugin first reads it (WOR-1082).
///
/// `services.browser.tabs` is a computed property, so a plugin that evaluates it in a view body or a loop creates a stream every
/// time, usually without reading it. Subscribing at creation made each of those a round trip to Work42, a subscription there and a
/// task on this side, all torn down again (or, when the cancel overtook the subscribe call, never). Nothing here is created until the
/// first `next()`: a stream that is created and dropped costs nothing, and one that is read ends the subscription when the reader stops
/// (cancels, breaks out of its loop or lets go of the stream), because the box holds the only reference to the raw stream.
nonisolated final class LazyHostStream: @unchecked Sendable {
    private let lock = NSLock()
    private var open: (@Sendable () -> AsyncStream<Data>)?
    /// The raw stream itself, kept next to its iterator: an `AsyncStream` tells its producer the consumer is gone when the stream and
    /// every iterator of it are let go of, and an iterator alone does not hold the stream.
    private var raw: AsyncStream<Data>?
    private var iterator: AsyncStream<Data>.Iterator?
    private var finished = false

    private let kind: String
    private var wasRead = false

    init(kind: String, open: @escaping @Sendable () -> AsyncStream<Data>) {
        self.kind = kind
        self.open = open
        Self.count(kind) { $0.created += 1 }
    }

    deinit {
        // Created and let go of without a single read: the call pattern of a plugin that evaluates the property in a loop or a view
        // body. Costs nothing now; the count says which kind it is, in the log of the extension's process (WOR-1082).
        if !wasRead { Self.count(kind) { $0.neverRead += 1 } }
    }

    /// How many streams of each kind this process created, read and dropped unread. Identifiers only.
    struct Counts: Equatable { var created = 0, neverRead = 0 }
    private static let statsLock = NSLock()
    nonisolated(unsafe) private static var byKind: [String: Counts] = [:]
    nonisolated(unsafe) private static var lastLog: [String: ContinuousClock.Instant] = [:]

    static func count(_ kind: String, _ change: (inout Counts) -> Void) {
        statsLock.lock()
        change(&byKind[kind, default: Counts()])
        let snapshot = byKind[kind] ?? Counts()
        let now = ContinuousClock.now
        let due = snapshot.neverRead >= 100 && (lastLog[kind].map { now - $0 >= .seconds(60) } ?? true)
        if due { lastLog[kind] = now }
        statsLock.unlock()
        if due {
            ExtensionLog.proxy.error("streams-dropped-unread kind=\(kind, privacy: .public) created=\(snapshot.created, privacy: .public) neverRead=\(snapshot.neverRead, privacy: .public)")
        }
    }

    static func counts(for kind: String) -> Counts {
        statsLock.lock(); defer { statsLock.unlock() }
        return byKind[kind] ?? Counts()
    }

    /// The next item, decoded by `transform`. Nil ends the stream: the host ended it, the reader was cancelled, or `transform` gave
    /// up on an item (which also drops the subscription).
    func next<Element: Sendable>(_ transform: @Sendable (Data) async -> Element?) async -> Element? {
        guard var iterator = takeIterator() else { return nil }
        guard let data = await iterator.next(), !Task.isCancelled, let element = await transform(data) else {
            cancel()
            return nil
        }
        giveBack(iterator)
        return element
    }

    /// Stops the subscription now (the raw stream is let go of, which tells the host).
    func cancel() {
        lock.withLock {
            finished = true
            open = nil
            iterator = nil
            raw = nil
        }
    }

    private func takeIterator() -> AsyncStream<Data>.Iterator? {
        lock.withLock {
            guard !finished else { return nil }
            if iterator == nil, let open {
                wasRead = true
                let stream = open()
                raw = stream
                iterator = stream.makeAsyncIterator()
                self.open = nil
            }
            defer { iterator = nil }
            return iterator
        }
    }

    private func giveBack(_ taken: AsyncStream<Data>.Iterator) {
        lock.withLock { if !finished { iterator = taken } }
    }
}

extension ExtensionServiceScope {
    /// A stream of `transform`ed items of host stream `name`, subscribed on first read (see `LazyHostStream`). `transform` returning
    /// nil ends it.
    nonisolated func lazyStream<Element: Sendable, Arguments: Codable & Sendable>(
        _ name: ExtensionCallName, _ arguments: Arguments, transform: @escaping @Sendable (Data) async -> Element?
    ) -> AsyncStream<Element> {
        let scope = self
        let box = LazyHostStream(kind: name.rawValue) { scope.subscribe(name, arguments) }
        return AsyncStream(unfolding: { await box.next(transform) }, onCancel: { box.cancel() })
    }

    /// The same, with each item decoded as `Item` (an item that does not decode ends the stream, and the log says why).
    nonisolated func lazyStream<Item: Decodable & Sendable, Arguments: Codable & Sendable>(
        _ name: ExtensionCallName, _ arguments: Arguments, as type: Item.Type
    ) -> AsyncStream<Item> {
        lazyStream(name, arguments) { data in decodeOrLog(type, from: data) }
    }
}

/// `data` as `Item`, or nil with the failure logged: the stream it came from ends there.
nonisolated func decodeOrLog<Item: Decodable>(_ type: Item.Type, from data: Data) -> Item? {
    do {
        return try ExtensionJSON.decode(type, from: data)
    } catch {
        ExtensionLog.proxy.error("stream-decode-failed type=\(String(describing: type), privacy: .public) bytes=\(data.count, privacy: .public) error=\(String(describing: error), privacy: .public)")
        return nil
    }
}

/// Decodes each item of `raw` as `Item`, dropping (and ending on) an item that does not decode.
nonisolated func decodedStream<Item: Decodable & Sendable>(_ raw: AsyncStream<Data>, as type: Item.Type) -> AsyncStream<Item> {
    AsyncStream { continuation in
        let task = Task {
            for await data in raw {
                do {
                    continuation.yield(try ExtensionJSON.decode(type, from: data))
                } catch {
                    // The stream ends here (an `AsyncStream` cannot throw); the log says why.
                    ExtensionLog.proxy.error("stream-decode-failed type=\(String(describing: type), privacy: .public) bytes=\(data.count, privacy: .public) error=\(String(describing: error), privacy: .public)")
                    break
                }
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

// MARK: - Payloads

/// The argument and result shapes of the proxied calls. Public so the host decodes exactly what the extension encodes.
public enum ExtensionPayload {
    nonisolated public struct Text: Codable, Sendable { public var text: String; public init(text: String) { self.text = text } }
    nonisolated public struct Attach: Codable, Sendable {
        public var sourceLabel: String, excerpt: String, body: String
        public init(sourceLabel: String, excerpt: String, body: String) {
            self.sourceLabel = sourceLabel; self.excerpt = excerpt; self.body = body
        }
    }
    nonisolated public struct Selection: Codable, Sendable {
        public var sourceLabel: String, excerpt: String
        public init(sourceLabel: String, excerpt: String) { self.sourceLabel = sourceLabel; self.excerpt = excerpt }
    }
    /// A shell command; `timeoutSeconds` is set by `run(command:timeout:)` (3.3.0) and absent for the 10 s default.
    nonisolated public struct Command: Codable, Sendable {
        public var command: String
        public var timeoutSeconds: Double?
        public init(command: String, timeoutSeconds: Double? = nil) {
            self.command = command
            self.timeoutSeconds = timeoutSeconds
        }
    }
    /// A stream the host opened for the extension, named by the id the extension chose when it opened it (3.3.0).
    nonisolated public struct StreamRef: Codable, Sendable { public var streamId: UUID; public init(streamId: UUID) { self.streamId = streamId } }
    /// `files.write` (3.3.0): the bytes travel as base64 in JSON like `Bytes`.
    nonisolated public struct FileWrite: Codable, Sendable {
        public var path: String, data: Data
        public init(path: String, data: Data) { self.path = path; self.data = data }
    }
    nonisolated public struct Intent: Codable, Sendable {
        public var id: String, params: [String: WidgetJSONValue]
        public init(id: String, params: [String: WidgetJSONValue]) { self.id = id; self.params = params }
    }
    nonisolated public struct NamespacedKey: Codable, Sendable {
        public var namespace: String, key: String
        public init(namespace: String, key: String) { self.namespace = namespace; self.key = key }
    }
    nonisolated public struct Namespace: Codable, Sendable { public var namespace: String; public init(namespace: String) { self.namespace = namespace } }
    nonisolated public struct Key: Codable, Sendable { public var key: String; public init(key: String) { self.key = key } }
    nonisolated public struct KeyValue: Codable, Sendable {
        public var key: String, value: WidgetJSONValue
        public init(key: String, value: WidgetJSONValue) { self.key = key; self.value = value }
    }
    nonisolated public struct OptionalValue: Codable, Sendable { public var value: WidgetJSONValue?; public init(value: WidgetJSONValue?) { self.value = value } }
    nonisolated public struct Pill: Codable, Sendable {
        public var widgetId: String, sessionId: String?
        public init(widgetId: String, sessionId: String?) { self.widgetId = widgetId; self.sessionId = sessionId }
    }
    nonisolated public struct Flag: Codable, Sendable { public var value: Bool; public init(value: Bool) { self.value = value } }
    nonisolated public struct ToolCall: Codable, Sendable {
        public var server: String, tool: String, arguments: [String: WidgetJSONValue], session: String?
        public init(server: String, tool: String, arguments: [String: WidgetJSONValue], session: String?) {
            self.server = server; self.tool = tool; self.arguments = arguments; self.session = session
        }
    }
    nonisolated public struct Path: Codable, Sendable { public var path: String; public init(path: String) { self.path = path } }
    nonisolated public struct Bytes: Codable, Sendable { public var data: Data; public init(data: Data) { self.data = data } }
    nonisolated public struct AccountUser: Codable, Sendable {
        public var displayName: String?, email: String?, photoURL: URL?
        public init(displayName: String?, email: String?, photoURL: URL?) {
            self.displayName = displayName; self.email = email; self.photoURL = photoURL
        }
    }
    nonisolated public struct OptionalAccountUser: Codable, Sendable { public var user: AccountUser?; public init(user: AccountUser?) { self.user = user } }
    nonisolated public struct CursorReport: Codable, Sendable { public var cursor: WidgetCursorReport?; public init(cursor: WidgetCursorReport?) { self.cursor = cursor } }
    public struct Tabs: Codable, Sendable { public var tabs: [BrowserTab]; public init(tabs: [BrowserTab]) { self.tabs = tabs } }
    nonisolated public struct TabId: Codable, Sendable { public var id: UUID; public init(id: UUID) { self.id = id } }
    nonisolated public struct TabUpdate: Codable, Sendable {
        public var id: UUID, title: String?, url: URL?, icon: String?
        public init(id: UUID, title: String?, url: URL?, icon: String?) { self.id = id; self.title = title; self.url = url; self.icon = icon }
    }
    nonisolated public struct HostStream: Codable, Sendable {
        public var session: String, widget: String, stream: String
        public init(session: String, widget: String, stream: String) { self.session = session; self.widget = widget; self.stream = stream }
    }

    // Capability services (3.3.0): permissions, audio, speech, calendar.
    nonisolated public struct PermissionArg: Codable, Sendable {
        public var permission: PluginPermission
        public init(permission: PluginPermission) { self.permission = permission }
    }
    nonisolated public struct PermissionState: Codable, Sendable {
        public var status: PluginPermissionStatus
        public init(status: PluginPermissionStatus) { self.status = status }
    }
    nonisolated public struct AudioStart: Codable, Sendable {
        public var request: AudioRecordingRequest
        public init(request: AudioRecordingRequest) { self.request = request }
    }
    nonisolated public struct AudioStopped: Codable, Sendable {
        public var files: [URL]
        public init(files: [URL]) { self.files = files }
    }
    nonisolated public struct Transcribe: Codable, Sendable {
        public var file: URL, locale: String?
        public init(file: URL, locale: String?) { self.file = file; self.locale = locale }
    }
    nonisolated public struct Segments: Codable, Sendable {
        public var segments: [TranscriptSegment]
        public init(segments: [TranscriptSegment]) { self.segments = segments }
    }
    /// The recording a live transcript follows, named by the id the extension has for it (`AudioRecording.id`).
    nonisolated public struct LiveTranscript: Codable, Sendable {
        public var recording: UUID
        /// Ask for partial lines too (3.4.0). Absent on the wire when false, so a 3.3.0 host sees what it always saw.
        public var partialResults: Bool?
        public init(recording: UUID) { self.recording = recording }
        public init(recording: UUID, partialResults: Bool) {
            self.recording = recording
            self.partialResults = partialResults ? true : nil
        }
    }
    /// `audio.inputDevices` (3.6.0).
    nonisolated public struct InputDevices: Codable, Sendable {
        public var devices: [AudioInputDevice]
        public init(devices: [AudioInputDevice]) { self.devices = devices }
    }
    /// `microphoneActivity.watch` (3.6.0): `bundleIds` is absent for every app.
    nonisolated public struct MicrophoneWatch: Codable, Sendable {
        public var bundleIds: [String]?
        public init(bundleIds: [String]?) { self.bundleIds = bundleIds }
    }
    nonisolated public struct DateRange: Codable, Sendable {
        public var from: Date, to: Date
        public init(from: Date, to: Date) { self.from = from; self.to = to }
    }
    nonisolated public struct Events: Codable, Sendable {
        public var events: [CalendarEvent]
        public init(events: [CalendarEvent]) { self.events = events }
    }
    /// `diskRead.list` (3.5.0).
    nonisolated public struct DiskList: Codable, Sendable {
        public var path: String
        public var cursor: String?
        public var limit: Int?
        public init(path: String, cursor: String?, limit: Int?) { self.path = path; self.cursor = cursor; self.limit = limit }
    }
    /// `diskRead.read` (3.5.0).
    nonisolated public struct DiskRead: Codable, Sendable {
        public var path: String
        public var offset: Int64
        public var length: Int
        public init(path: String, offset: Int64, length: Int) { self.path = path; self.offset = offset; self.length = length }
    }
}

// MARK: - Proxies

nonisolated public struct ExtensionComposerProxy: WidgetComposerService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func insert(text: String) async throws { try await scope.call(.composerInsert, ExtensionPayload.Text(text: text)) }
    public func attach(sourceLabel: String, excerpt: String, body: String) async throws {
        try await scope.call(.composerAttach, ExtensionPayload.Attach(sourceLabel: sourceLabel, excerpt: excerpt, body: body))
    }
    public func presentCommentableSelection(sourceLabel: String, excerpt: String) async throws {
        try await scope.call(.composerPresentCommentableSelection, ExtensionPayload.Selection(sourceLabel: sourceLabel, excerpt: excerpt))
    }
    public func clearCommentableSelection() async throws { try await scope.call(.composerClearCommentableSelection, ExtensionEmpty()) }
}

nonisolated public struct ExtensionShellProxy: WidgetShellService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func run(command: String) async throws -> WidgetShellResult {
        try await scope.call(.shellRun, ExtensionPayload.Command(command: command), as: WidgetShellResult.self)
    }

    public func run(command: String, timeout: Duration) async throws -> WidgetShellResult {
        try await scope.call(.shellRun, ExtensionPayload.Command(command: command, timeoutSeconds: timeout.wireSeconds),
                             as: WidgetShellResult.self)
    }

    /// Opens the command as a host stream (so a refusal is thrown here), decodes its lines, and stops it with `shell.stop`.
    /// A consumer that stops reading also ends the command: the channel's `stream.cancel` makes the host stop it.
    public func start(command: String) async throws -> WidgetShellProcess {
        let (id, raw) = try await scope.openStream(.shellStart, ExtensionPayload.Command(command: command))
        let scope = self.scope
        return WidgetShellProcess(
            id: id, output: decodedStream(raw, as: WidgetShellOutput.self),
            stop: { try? await scope.call(.shellStop, ExtensionPayload.StreamRef(streamId: id)) })
    }
}

// MARK: - Capability proxies (3.3.0)

/// A permission refusal comes back as a `WidgetServiceError` with a prefix; the widget gets it as `PluginPermissionError`.
/// Internal (3.7.0) so each native service's proxy file uses it.
nonisolated func typedFailure<T>(_ body: () async throws -> T) async throws -> T {
    do { return try await body() } catch { throw PluginPermissionError.typed(error) }
}

nonisolated public struct ExtensionPermissionProxy: WidgetPermissionService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }

    public func status(_ permission: PluginPermission) async throws -> PluginPermissionStatus {
        try await typedFailure {
            try await scope.call(.permissionsStatus, ExtensionPayload.PermissionArg(permission: permission),
                                 as: ExtensionPayload.PermissionState.self).status
        }
    }

    public func request(_ permission: PluginPermission) async throws -> PluginPermissionStatus {
        try await typedFailure {
            try await scope.call(.permissionsRequest, ExtensionPayload.PermissionArg(permission: permission),
                                 as: ExtensionPayload.PermissionState.self).status
        }
    }
}

/// A host that predates a method answers its call with `unsupported`; the widget gets the same 'host lacks' error a service's
/// default throws, so one `catch` covers both an old host and a host with no such service. A 3.6.0 host refuses a name it has
/// no `ExtensionCallName` for with "unknown call <name>" before anything runs, which reads as 'host lacks' too (3.7.0).
nonisolated func lackingHost(_ error: any Error, call: ExtensionCallName, what: String) -> any Error {
    if let failure = error as? WidgetServiceError,
       failure.message.hasPrefix("\(call.rawValue) is not supported by this side") || failure.message == "unknown call \(call.rawValue)" {
        return WidgetServiceError.hostLacks(what)
    }
    return error
}

/// Opens host stream `name` and decodes its items as `Item`, for a stream of plain values (device lists, microphone
/// events). A failure thrown when the stream opens, and the one that ends it, reach the consumer typed (a
/// `PluginPermissionError` when it is one); the consumer's cancellation closes the host's stream.
nonisolated func hostItems<Item: Decodable & Sendable, Arguments: Codable & Sendable>(
    _ scope: ExtensionServiceScope, _ name: ExtensionCallName, _ arguments: Arguments, what: String, as type: Item.Type
) -> AsyncThrowingStream<Item, any Error> {
    AsyncThrowingStream { continuation in
        let task = Task {
            do {
                let (id, raw) = try await typedFailure {
                    do { return try await scope.openStream(name, arguments) } catch {
                        throw lackingHost(error, call: name, what: what)
                    }
                }
                for await data in raw {
                    continuation.yield(try ExtensionJSON.decode(type, from: data))
                }
                if let failure = scope.channel.takeStreamError(id) { throw PluginPermissionError.typed(failure) }
                continuation.finish()
            } catch {
                continuation.finish(throwing: error)
            }
        }
        continuation.onTermination = { _ in task.cancel() }
    }
}

nonisolated public struct ExtensionAudioProxy: WidgetAudioService, WidgetMicrophoneActivityService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }

    public func inputDevices() async throws -> [AudioInputDevice] {
        let scope = self.scope
        return try await typedFailure {
            do {
                return try await scope.call(.audioInputDevices, ExtensionEmpty(), as: ExtensionPayload.InputDevices.self).devices
            } catch {
                throw lackingHost(error, call: .audioInputDevices, what: "audio.inputDevices()")
            }
        }
    }

    public func inputDeviceChanges() -> AsyncThrowingStream<[AudioInputDevice], any Error> {
        hostItems(scope, .audioInputDeviceChanges, ExtensionEmpty(), what: "audio.inputDeviceChanges()", as: [AudioInputDevice].self)
    }

    public func microphoneActivity(bundleIds: [String]?) -> AsyncThrowingStream<MicrophoneActivityEvent, any Error> {
        hostItems(scope, .microphoneActivityWatch, ExtensionPayload.MicrophoneWatch(bundleIds: bundleIds),
                  what: "microphoneActivity(bundleIds:)", as: MicrophoneActivityEvent.self)
    }

    /// Opens the recording as a host stream (so a permission refusal is thrown here); its levels are the stream. The stream's
    /// id is the recording's id on this side. `stop` asks the host to end it and returns the files; a consumer that stops
    /// reading the levels also ends the recording (the channel's `stream.cancel`).
    public func startRecording(_ request: AudioRecordingRequest) async throws -> AudioRecording {
        let scope = self.scope
        let (id, raw) = try await typedFailure {
            try await scope.openStream(.audioStartRecording, ExtensionPayload.AudioStart(request: request))
        }
        return AudioRecording(id: id, levels: decodedStream(raw, as: AudioLevels.self), stop: {
            try await typedFailure {
                try await scope.call(.audioStop, ExtensionPayload.StreamRef(streamId: id), as: ExtensionPayload.AudioStopped.self).files
            }
        })
    }
}

nonisolated public struct ExtensionSpeechProxy: WidgetSpeechService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }

    public func transcribe(file: URL, locale: Locale?) async throws -> [TranscriptSegment] {
        try await typedFailure {
            try await scope.call(.speechTranscribe, ExtensionPayload.Transcribe(file: file, locale: locale?.identifier),
                                 as: ExtensionPayload.Segments.self).segments
        }
    }

    public func liveTranscript(of recording: UUID) -> AsyncThrowingStream<TranscriptSegment, any Error> {
        liveTranscript(of: recording, partialResults: false)
    }

    public func liveTranscript(of recording: UUID, partialResults: Bool) -> AsyncThrowingStream<TranscriptSegment, any Error> {
        let scope = self.scope
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let request = partialResults ? ExtensionPayload.LiveTranscript(recording: recording, partialResults: true)
                                                 : ExtensionPayload.LiveTranscript(recording: recording)
                    let (id, raw) = try await typedFailure {
                        try await scope.openStream(.speechLiveTranscript, request)
                    }
                    ExtensionLog.proxy.info("speech-live-open stream=\(ExtensionLog.short(id), privacy: .public) recording=\(ExtensionLog.short(recording), privacy: .public) partial=\(partialResults, privacy: .public)")
                    var segments = 0
                    for await data in raw {
                        // A segment that does not decode is an error the consumer sees, not the end of the transcript.
                        do {
                            continuation.yield(try ExtensionJSON.decode(TranscriptSegment.self, from: data))
                            segments += 1
                        } catch {
                            ExtensionLog.proxy.error("speech-live-decode-failed stream=\(ExtensionLog.short(id), privacy: .public) segments=\(segments, privacy: .public) bytes=\(data.count, privacy: .public) error=\(String(describing: error), privacy: .public)")
                            throw error
                        }
                    }
                    // The host's stream ended with the failure its source threw (a refused permission, a missing speech model).
                    if let failure = scope.channel.takeStreamError(id) {
                        ExtensionLog.proxy.error("speech-live-failed stream=\(ExtensionLog.short(id), privacy: .public) segments=\(segments, privacy: .public) message=\(failure.message, privacy: .public)")
                        throw PluginPermissionError.typed(failure)
                    }
                    ExtensionLog.proxy.info("speech-live-finished stream=\(ExtensionLog.short(id), privacy: .public) segments=\(segments, privacy: .public)")
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

nonisolated public struct ExtensionCalendarProxy: WidgetCalendarService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }

    public func events(from: Date, to: Date) async throws -> [CalendarEvent] {
        try await typedFailure {
            try await scope.call(.calendarEvents, ExtensionPayload.DateRange(from: from, to: to),
                                 as: ExtensionPayload.Events.self).events
        }
    }

    public func changes() -> AsyncStream<Void> {
        scope.lazyStream(.calendarChanges, ExtensionEmpty()) { data in decodeOrLog(ExtensionEmpty.self, from: data).map { _ in () } }
    }
}

nonisolated public struct ExtensionDiskReadProxy: WidgetDiskReadService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }

    public func stat(path: String) async throws -> DiskEntry {
        try await typedFailure {
            try await scope.call(.diskReadStat, ExtensionPayload.Path(path: path), as: DiskEntry.self)
        }
    }

    public func list(path: String, cursor: String?, limit: Int?) async throws -> DiskListing {
        try await typedFailure {
            try await scope.call(.diskReadList, ExtensionPayload.DiskList(path: path, cursor: cursor, limit: limit),
                                 as: DiskListing.self)
        }
    }

    public func read(path: String, offset: Int64, length: Int) async throws -> DiskChunk {
        try await typedFailure {
            try await scope.call(.diskReadRead, ExtensionPayload.DiskRead(path: path, offset: offset, length: length),
                                 as: DiskChunk.self)
        }
    }
}

nonisolated public struct ExtensionAutomationProxy: WidgetAutomationService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }

    public func send(_ request: AppleEventRequest) async throws -> AppleEventReply {
        try await typedFailure {
            try await scope.call(.automationSend, request, as: AppleEventReply.self)
        }
    }
}

/// Hands a widget's services proxies for the widget and session they were built for.
nonisolated public struct ExtensionCapabilityProvider: WidgetCapabilityProvider {
    let channel: ExtensionChannel
    public init(channel: ExtensionChannel) { self.channel = channel }

    public func capabilities(for services: SessionServices) -> WidgetCapabilities {
        // Every `SessionServices` an extension builds carries its widget and session in its proxies' scope.
        let scope = (services.shell as? ExtensionShellProxy)?.scope
            ?? ExtensionServiceScope(channel: channel, sessionId: services.sessionId, widgetId: nil)
        return Self.capabilities(in: scope)
    }

    public func capabilities(forBackground services: WidgetBackgroundServices) -> WidgetCapabilities {
        let scope = (services.shell as? ExtensionShellProxy)?.scope
            ?? ExtensionServiceScope(channel: channel, sessionId: services.sessionId, widgetId: nil, agent: true)
        return Self.capabilities(in: scope)
    }

    private static func capabilities(in scope: ExtensionServiceScope) -> WidgetCapabilities {
        WidgetCapabilities(
            permissions: ExtensionPermissionProxy(scope: scope), audio: ExtensionAudioProxy(scope: scope),
            speech: ExtensionSpeechProxy(scope: scope), calendar: ExtensionCalendarProxy(scope: scope),
            diskRead: ExtensionDiskReadProxy(scope: scope), automation: ExtensionAutomationProxy(scope: scope),
            pluginTools: UnsupportedWidgetCapability(), native: ExtensionNativeProxy(scope: scope))
    }
}

extension Duration {
    /// Whole and fractional seconds, for the wire.
    nonisolated var wireSeconds: Double {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}

nonisolated public struct ExtensionIntentsProxy: WidgetIntentsService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func execute(id: String, params: [String: WidgetJSONValue]) async throws {
        try await scope.call(.intentsExecute, ExtensionPayload.Intent(id: id, params: params))
    }
}

nonisolated public struct ExtensionStorageProxy: WidgetStorageService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func get(namespace: String, key: String) async throws -> WidgetJSONValue? {
        try await scope.call(.storageGet, ExtensionPayload.NamespacedKey(namespace: namespace, key: key),
                             as: ExtensionPayload.OptionalValue.self).value
    }
    public func list(namespace: String) async throws -> [String: WidgetJSONValue] {
        try await scope.call(.storageList, ExtensionPayload.Namespace(namespace: namespace), as: [String: WidgetJSONValue].self)
    }
    public func set(key: String, value: WidgetJSONValue) async throws {
        try await scope.call(.storageSet, ExtensionPayload.KeyValue(key: key, value: value))
    }
    public func delete(key: String) async throws { try await scope.call(.storageDelete, ExtensionPayload.Key(key: key)) }
    public func person(key: String) async throws -> WidgetJSONValue? {
        try await scope.call(.storagePerson, ExtensionPayload.Key(key: key), as: ExtensionPayload.OptionalValue.self).value
    }
    public func setPerson(key: String, value: WidgetJSONValue) async throws {
        try await scope.call(.storageSetPerson, ExtensionPayload.KeyValue(key: key, value: value))
    }
    public func deletePerson(key: String) async throws { try await scope.call(.storageDeletePerson, ExtensionPayload.Key(key: key)) }
    public func people(key: String) async throws -> [String: WidgetJSONValue] {
        try await scope.call(.storagePeople, ExtensionPayload.Key(key: key), as: [String: WidgetJSONValue].self)
    }
}

nonisolated public struct ExtensionPillProxy: WidgetPillService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func present(widgetId: String, sessionId: String) async throws {
        try await scope.call(.pillPresent, ExtensionPayload.Pill(widgetId: widgetId, sessionId: sessionId))
    }
    public func dismiss(widgetId: String) async throws {
        try await scope.call(.pillDismiss, ExtensionPayload.Pill(widgetId: widgetId, sessionId: nil))
    }
    public func isPresented(widgetId: String) async throws -> Bool {
        try await scope.call(.pillIsPresented, ExtensionPayload.Pill(widgetId: widgetId, sessionId: nil),
                             as: ExtensionPayload.Flag.self).value
    }
}

nonisolated public struct ExtensionToolProxy: WidgetToolService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func listTools() async throws -> [WidgetToolInfo] {
        try await scope.call(.toolsListTools, ExtensionEmpty(), as: [WidgetToolInfo].self)
    }
    public func call(server: String, tool: String, arguments: [String: WidgetJSONValue],
                     session: String?) async throws -> WidgetJSONValue {
        try await scope.call(.toolsCall, ExtensionPayload.ToolCall(server: server, tool: tool, arguments: arguments, session: session),
                             as: WidgetJSONValue.self)
    }
}

nonisolated public struct ExtensionFileProxy: WidgetFileService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func read(_ relativePath: String) async throws -> Data {
        try WidgetFilePath.validate(relativePath)
        return try await scope.call(.filesRead, ExtensionPayload.Path(path: relativePath), as: ExtensionPayload.Bytes.self).data
    }
    public func list(_ relativeDir: String) async throws -> [WidgetFileEntry] {
        try WidgetFilePath.validate(relativeDir)
        return try await scope.call(.filesList, ExtensionPayload.Path(path: relativeDir), as: [WidgetFileEntry].self)
    }
    public func write(_ relativePath: String, data: Data) async throws {
        try WidgetFilePath.validate(relativePath)
        try await scope.call(.filesWrite, ExtensionPayload.FileWrite(path: relativePath, data: data))
    }

    public func remove(_ relativePath: String) async throws {
        try WidgetFilePath.validate(relativePath)
        try await scope.call(.filesRemove, ExtensionPayload.Path(path: relativePath))
    }

    public func watch(_ relativePath: String) -> AsyncStream<Void> {
        // A refused path finishes at once, as it does in process.
        guard (try? WidgetFilePath.validate(relativePath)) != nil else { return AsyncStream { $0.finish() } }
        return scope.lazyStream(.filesWatch, ExtensionPayload.Path(path: relativePath)) { _ in () }
    }
}

nonisolated public struct ExtensionAccountProxy: WidgetAccountService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func currentUser() async -> WidgetAccountUser? {
        guard let user = try? await scope.call(.accountCurrentUser, ExtensionEmpty(),
                                               as: ExtensionPayload.OptionalAccountUser.self).user else { return nil }
        return WidgetAccountUser(displayName: user.displayName, email: user.email, photoURL: user.photoURL)
    }
}

nonisolated public struct ExtensionCollaborationProxy: WidgetCollaborationService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func members() async throws -> [WidgetCollaborator] {
        try await scope.call(.collaborationMembers, ExtensionEmpty(), as: [WidgetCollaborator].self)
    }
    public func cursors() -> AsyncStream<[WidgetCursor]> {
        scope.lazyStream(.collaborationCursors, ExtensionEmpty(), as: [WidgetCursor].self)
    }
    public func report(_ cursor: WidgetCursorReport?) async throws {
        try await scope.call(.collaborationReport, ExtensionPayload.CursorReport(cursor: cursor))
    }
}

nonisolated public struct ExtensionActivityProxy: WidgetSessionActivityService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func ping() async { try? await scope.call(.activityPing, ExtensionEmpty()) }
}

nonisolated public struct ExtensionStreamProxy: WidgetStreamService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func subscribe(session: String, widget: String, stream: String) -> AsyncStream<Data> {
        scope.lazyStream(.streamsSubscribe, ExtensionPayload.HostStream(session: session, widget: widget, stream: stream)) { data in
            decodeOrLog(ExtensionPayload.Bytes.self, from: data)?.data
        }
    }
}

nonisolated public struct ExtensionBrowserTabsProxy: BrowserTabsService {
    let scope: ExtensionServiceScope
    public init(scope: ExtensionServiceScope) { self.scope = scope }
    public func setTabs(_ tabs: [BrowserTab]) async throws {
        // `BrowserTab`'s Codable conformance is main-actor isolated, so the call is encoded there.
        let scope = self.scope
        let call = try await MainActor.run {
            try ExtensionCall.make(service: ExtensionCallName.browserSetTabs.service,
                                   method: ExtensionCallName.browserSetTabs.method, sessionId: scope.sessionId,
                                   widgetId: scope.widgetId, payload: ExtensionPayload.Tabs(tabs: tabs))
        }
        _ = try await scope.channel.sendRaw(call)
    }
    public func selectTab(_ id: UUID) async throws {
        try await scope.call(.browserSelectTab, ExtensionPayload.TabId(id: id))
    }
    public func updateTab(_ id: UUID, title: String?, url: URL?, icon: String?) async throws {
        try await scope.call(.browserUpdateTab, ExtensionPayload.TabUpdate(id: id, title: title, url: url, icon: icon))
    }
    /// Subscribed when first read, not when this property is evaluated (see `LazyHostStream`); the state is decoded on the main actor.
    public var tabs: AsyncStream<BrowserTabsState> {
        scope.lazyStream(.browserTabs, ExtensionEmpty()) { data in
            await MainActor.run { decodeOrLog(BrowserTabsState.self, from: data) }
        }
    }
    public var events: AsyncStream<BrowserEvent> {
        scope.lazyStream(.browserEvents, ExtensionEmpty()) { data in
            await MainActor.run { decodeOrLog(BrowserEvent.self, from: data) }
        }
    }
}

// MARK: - Assembled services

/// The service bundles an extension hands its widgets, every member a proxy (except `platform`).
public enum ExtensionServices {

    /// What a widget gets in a scene, an intent or its lifecycle: the session's `SessionServices`.
    nonisolated public static func session(channel: ExtensionChannel, sessionId: String?, widgetId: String?, worktreePath: String?,
                               actor: WidgetCollaborator = .solo) -> SessionServices {
        let scope = ExtensionServiceScope(channel: channel, sessionId: sessionId, widgetId: widgetId)
        return SessionServices(
            composer: ExtensionComposerProxy(scope: scope),
            shell: ExtensionShellProxy(scope: scope),
            intents: ExtensionIntentsProxy(scope: scope),
            storage: ExtensionStorageProxy(scope: scope),
            pill: ExtensionPillProxy(scope: scope),
            tools: ExtensionToolProxy(scope: scope),
            files: ExtensionFileProxy(scope: scope),
            platform: SystemWidgetPlatformService(),
            sessionId: sessionId,
            worktreePath: worktreePath,
            actor: actor,
            collaboration: ExtensionCollaborationProxy(scope: scope))
    }

    /// What a background agent gets.
    nonisolated public static func background(channel: ExtensionChannel, sessionId: String, widgetId: String,
                                  taskId: String?) -> WidgetBackgroundServices {
        let scope = ExtensionServiceScope(channel: channel, sessionId: sessionId, widgetId: widgetId, agent: true)
        return WidgetBackgroundServices(
            shell: ExtensionShellProxy(scope: scope),
            storage: ExtensionStorageProxy(scope: scope),
            pill: ExtensionPillProxy(scope: scope),
            activity: ExtensionActivityProxy(scope: scope),
            tools: ExtensionToolProxy(scope: scope),
            files: ExtensionFileProxy(scope: scope),
            sessionId: sessionId,
            taskId: taskId)
    }

    /// What a session hook gets.
    nonisolated public static func createContext(channel: ExtensionChannel, sessionId: String, name: String, worktreePath: String,
                                     params: [String: WidgetJSONValue]) -> SessionCreateContext {
        let scope = ExtensionServiceScope(channel: channel, sessionId: sessionId, widgetId: nil)
        return SessionCreateContext(
            sessionId: sessionId, name: name, worktreePath: worktreePath, params: params,
            storage: ExtensionStorageProxy(scope: scope),
            shell: ExtensionShellProxy(scope: scope),
            tools: ExtensionToolProxy(scope: scope))
    }

    /// Points the SDK's process-wide registries (account, host streams, browser tabs) at proxies on `channel`, so the
    /// computed `SessionServices` members a widget reads (`account`, `stream(_:widget:)`, `browser`) reach Work42 too.
    @MainActor
    public static func installRegistries(channel: ExtensionChannel) {
        WidgetAccountRegistry.service = ExtensionAccountProxy(scope: ExtensionServiceScope(channel: channel, sessionId: nil, widgetId: nil))
        WidgetStreamRegistry.service = ExtensionStreamProxy(scope: ExtensionServiceScope(channel: channel, sessionId: nil, widgetId: nil))
        WidgetCapabilityRegistry.provider = ExtensionCapabilityProvider(channel: channel)
        // Every `SessionServices` an extension builds is for one widget in one session, and its proxies carry both, so the
        // browser service is scoped by reading them back. Services the extension did not build get no browser.
        BrowserTabsRegistry.resolve = { services in
            guard let scope = (services.shell as? ExtensionShellProxy)?.scope, scope.widgetId != nil else { return nil }
            return ExtensionBrowserTabsProxy(scope: scope)
        }
    }
}
