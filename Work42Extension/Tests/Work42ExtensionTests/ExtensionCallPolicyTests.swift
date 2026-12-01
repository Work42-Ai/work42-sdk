// ExtensionCallPolicyTests.swift — one permission rule per wire call, enforced once in `ExtensionHostServer.handle` (SDK 3.6.0,
// WOR-904).
//
// `Fixtures/call-rules.txt` is every call's resolved rule and reason, one sorted line each; a rule change shows up as a line in
// review. Rewrite it after an intended change with:
//
//   WORK42_UPDATE_CALL_RULES=1 swift test --filter ExtensionCallPolicy

import Foundation
import Testing
import Work42PluginKit

@testable import Work42Extension

// MARK: - Host-side fake

/// Every host service a gated call reaches, recording each invocation; started commands, recordings and calendar changes
/// are driven by the test.
nonisolated final class GateFake: WidgetShellService, WidgetToolService, WidgetAudioService, WidgetMicrophoneActivityService,
                                  WidgetSpeechService, WidgetCalendarService, WidgetDiskReadService, WidgetAutomationService,
                                  @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var stops: [String] = []
    private var levels: AsyncStream<AudioLevels>.Continuation?
    private var output: AsyncStream<WidgetShellOutput>.Continuation?
    private var calendarChanges: AsyncStream<Void>.Continuation?

    /// The wire names of the calls that reached a service, in order.
    var invoked: [String] { lock.withLock { log } }
    /// What was stopped: `audio` for a recording, `shell` for a command.
    var stopped: [String] { lock.withLock { stops } }

    var capabilities: WidgetCapabilities {
        WidgetCapabilities(permissions: UnsupportedWidgetCapability(), audio: self, speech: self, calendar: self,
                           diskRead: self, automation: self)
    }

    private func note(_ name: String) { lock.withLock { log.append(name) } }
    private func noteStop(_ what: String) { lock.withLock { stops.append(what) } }

    func emitLevel() { lock.withLock { levels }?.yield(AudioLevels(source: .microphone, level: 0.4)) }
    func emitLine(_ line: String) { lock.withLock { output }?.yield(.stdout(line)) }
    func emitCalendarChange() { lock.withLock { calendarChanges }?.yield() }

    // shell
    func run(command: String) async throws -> WidgetShellResult {
        note("shell.run")
        return WidgetShellResult(stdout: "ran \(command)\n", stderr: "", exitCode: 0)
    }

    func run(command: String, timeout: Duration) async throws -> WidgetShellResult { try await run(command: command) }

    func start(command: String) async throws -> WidgetShellProcess {
        note("shell.start")
        let (stream, continuation) = AsyncStream<WidgetShellOutput>.makeStream()
        lock.withLock { output = continuation }
        return WidgetShellProcess(id: UUID(), output: stream, stop: { [weak self] in
            self?.noteStop("shell")
            continuation.yield(.exited(143))
            continuation.finish()
        })
    }

    // tools
    func listTools() async throws -> [WidgetToolInfo] { note("tools.listTools"); return [] }

    func call(server: String, tool: String, arguments: [String: WidgetJSONValue], session: String?) async throws -> WidgetJSONValue {
        note("tools.call")
        return .string("\(server).\(tool)")
    }

    // audio
    func startRecording(_ request: AudioRecordingRequest) async throws -> AudioRecording {
        note("audio.startRecording")
        let (stream, continuation) = AsyncStream<AudioLevels>.makeStream()
        lock.withLock { levels = continuation }
        return AudioRecording(id: UUID(), levels: stream, stop: { [weak self] in
            self?.noteStop("audio")
            continuation.finish()
            return [URL(fileURLWithPath: "/tmp/s1/microphone.m4a")]
        })
    }

    func inputDevices() async throws -> [AudioInputDevice] {
        note("audio.inputDevices")
        return [AudioInputDevice(uid: "BuiltInMicrophoneDevice", name: "MacBook Pro Microphone", isDefault: true, transport: "builtIn")]
    }

    func inputDeviceChanges() -> AsyncThrowingStream<[AudioInputDevice], any Error> {
        note("audio.inputDeviceChanges")
        return AsyncThrowingStream { $0.yield([]); $0.finish() }
    }

    func microphoneActivity(bundleIds: [String]?) -> AsyncThrowingStream<MicrophoneActivityEvent, any Error> {
        note("microphoneActivity.watch")
        return AsyncThrowingStream { $0.yield(.snapshot([])); $0.finish() }
    }

    // speech
    func transcribe(file: URL, locale: Locale?) async throws -> [TranscriptSegment] {
        note("speech.transcribe")
        return [TranscriptSegment(start: 0, end: 1, text: "hello")]
    }

    func liveTranscript(of recording: UUID) -> AsyncThrowingStream<TranscriptSegment, any Error> {
        note("speech.liveTranscript")
        return AsyncThrowingStream { $0.yield(TranscriptSegment(start: 0, end: 1, text: "live")); $0.finish() }
    }

    // calendar
    func events(from: Date, to: Date) async throws -> [CalendarEvent] { note("calendar.events"); return [] }

    func changes() -> AsyncStream<Void> {
        note("calendar.changes")
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        lock.withLock { calendarChanges = continuation }
        return stream
    }

    // disk read, automation
    func stat(path: String) async throws -> DiskEntry { note("diskRead.stat"); return DiskEntry(name: "a", kind: .file) }

    func list(path: String, cursor: String?, limit: Int?) async throws -> DiskListing {
        note("diskRead.list")
        return DiskListing(entries: [], nextCursor: nil)
    }

    func read(path: String, offset: Int64, length: Int) async throws -> DiskChunk {
        note("diskRead.read")
        return DiskChunk(data: Data(), offset: offset, size: 0, isEnd: true)
    }

    func send(_ request: AppleEventRequest) async throws -> AppleEventReply { note("automation.send"); return AppleEventReply() }
}

// MARK: - Calls

private let session = "s1", widget = "rec"

private func call(_ name: ExtensionCallName, _ payload: some Encodable) throws -> ExtensionCall {
    try ExtensionCall.make(service: name.service, method: name.method, sessionId: session, widgetId: widget, payload: payload)
}

private func subscription<Arguments: Codable & Sendable>(_ name: ExtensionCallName, _ arguments: Arguments,
                                                         stream: UUID = UUID()) throws -> ExtensionCall {
    try call(name, ExtensionSubscription(streamId: stream, arguments: arguments))
}

private func recording(_ sources: [AudioSource], stream: UUID = UUID()) throws -> ExtensionCall {
    try subscription(.audioStartRecording, ExtensionPayload.AudioStart(request: AudioRecordingRequest(sources: sources, directory: "a")),
                     stream: stream)
}

private let mailEvent = AppleEventRequest(target: "com.apple.mail", eventClass: AppleEventCode("core"), eventID: AppleEventCode("getd"))

/// One call whose rule is `requires`, what the gate must be asked for, and the host service it reaches when allowed.
struct GatedCase: CustomTestStringConvertible, Sendable {
    let label: String
    let needs: [ExtensionCallRequirement]
    let reaches: String
    /// Builds the call; a live transcript needs a recording the test started first, named by its stream id.
    let make: @MainActor @Sendable (_ recordingStream: UUID) throws -> ExtensionCall
    var testDescription: String { label }
}

nonisolated private let gatedCases: [GatedCase] = [
    GatedCase(label: "shell.run", needs: [.permission(.runCommands)], reaches: "shell.run") { _ in
        try call(.shellRun, ExtensionPayload.Command(command: "git status"))
    },
    GatedCase(label: "shell.start", needs: [.permission(.runCommands)], reaches: "shell.start") { _ in
        try subscription(.shellStart, ExtensionPayload.Command(command: "tail -f log"))
    },
    GatedCase(label: "tools.call work42-terminal", needs: [.permission(.runCommands)], reaches: "tools.call") { _ in
        try call(.toolsCall, ExtensionPayload.ToolCall(server: "work42-terminal", tool: "terminal_start", arguments: [:], session: nil))
    },
    GatedCase(label: "audio.startRecording microphone", needs: [.permission(.microphone)], reaches: "audio.startRecording") { _ in
        try recording([.microphone])
    },
    GatedCase(label: "audio.startRecording system-audio", needs: [.permission(.systemAudio)],
              reaches: "audio.startRecording") { _ in try recording([.systemAudio]) },
    GatedCase(label: "audio.startRecording both", needs: [.permission(.microphone), .permission(.systemAudio)],
              reaches: "audio.startRecording") { _ in try recording([.microphone, .systemAudio]) },
    GatedCase(label: "speech.transcribe",
              needs: [.permission(.speechRecognition), .fullDiskAccessOutsideSession(path: "/Users/ada/Downloads/call.m4a")],
              reaches: "speech.transcribe") { _ in
        try call(.speechTranscribe, ExtensionPayload.Transcribe(file: URL(fileURLWithPath: "/Users/ada/Downloads/call.m4a"), locale: nil))
    },
    GatedCase(label: "speech.liveTranscript", needs: [.permission(.speechRecognition)], reaches: "speech.liveTranscript") { stream in
        try subscription(.speechLiveTranscript, ExtensionPayload.LiveTranscript(recording: stream))
    },
    GatedCase(label: "calendar.events", needs: [.permission(.calendars)], reaches: "calendar.events") { _ in
        try call(.calendarEvents, ExtensionPayload.DateRange(from: Date(), to: Date()))
    },
    GatedCase(label: "calendar.changes", needs: [.permission(.calendars)], reaches: "calendar.changes") { _ in
        try subscription(.calendarChanges, ExtensionEmpty())
    },
    GatedCase(label: "diskRead.stat", needs: [.permission(.fullDiskAccess)], reaches: "diskRead.stat") { _ in
        try call(.diskReadStat, ExtensionPayload.Path(path: "/Users/ada/Library/Mail"))
    },
    GatedCase(label: "diskRead.list", needs: [.permission(.fullDiskAccess)], reaches: "diskRead.list") { _ in
        try call(.diskReadList, ExtensionPayload.DiskList(path: "/Users/ada/Library/Mail", cursor: nil, limit: 10))
    },
    GatedCase(label: "diskRead.read", needs: [.permission(.fullDiskAccess)], reaches: "diskRead.read") { _ in
        try call(.diskReadRead, ExtensionPayload.DiskRead(path: "/Users/ada/Library/Mail/x", offset: 0, length: 10))
    },
    GatedCase(label: "automation.send", needs: [.permissionForTarget(.automation, target: "com.apple.mail")],
              reaches: "automation.send") { _ in try call(.automationSend, mailEvent) },
]

// MARK: - Snapshot

/// The payloads a rule is resolved with for the snapshot: one per distinct rule a call can have.
private func snapshotPayloads(_ name: ExtensionCallName) throws -> [(label: String?, payload: Data)] {
    func encoded(_ value: some Encodable) throws -> Data { try ExtensionJSON.encode(value) }
    func sub(_ arguments: some Codable & Sendable) throws -> Data {
        try encoded(ExtensionSubscription(streamId: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!, arguments: arguments))
    }
    switch name {
    case .audioStartRecording:
        return try [[AudioSource.microphone], [.systemAudio], [.microphone, .systemAudio]].map { sources in
            (sources.map(\.rawValue).joined(separator: "+"),
             try sub(ExtensionPayload.AudioStart(request: AudioRecordingRequest(sources: sources, directory: "a"))))
        }
    case .speechTranscribe:
        return [("file", try encoded(ExtensionPayload.Transcribe(file: URL(fileURLWithPath: "/path/to/file.m4a"), locale: nil)))]
    case .automationSend:
        return [("target", try encoded(AppleEventRequest(target: "<target>", eventClass: AppleEventCode("core"),
                                                        eventID: AppleEventCode("getd"))))]
    case .toolsCall:
        return try ["work42-terminal", "<other server>"].map { server in
            (server, try encoded(ExtensionPayload.ToolCall(server: server, tool: "t", arguments: [:], session: nil)))
        }
    case .foldersStat, .foldersList, .foldersRead, .foldersWatch, .foldersCreate:
        return [("path", try nativePayload(name, path: "<path>"))]
    default:
        return [(nil, Data("{}".utf8))]
    }
}

private func describe(_ requirement: ExtensionCallRequirement) -> String {
    switch requirement {
    case .permission(let id): id.rawValue
    case .permissionForTarget(let id, let target): "\(id.rawValue)(\(target))"
    case .fullDiskAccessOutsideSession(let path): "full-disk-access if outside the session folder (\(path))"
    case .folderAccess(let path, let write): "files-and-folders for the declared target containing \(path) (\(write ? "write" : "read"))"
    }
}

private func describe(_ rule: ExtensionCallRule) -> String {
    switch rule {
    case .open: "open"
    case .requires(let needs): "requires " + needs.map(describe).joined(separator: ", ")
    }
}

/// Every call's resolved rule and reason, one sorted line each.
func callRulesSnapshot() throws -> String {
    var lines: [String] = []
    for name in ExtensionCallName.allCases {
        for sample in try snapshotPayloads(name) {
            let label = sample.label.map { " [\($0)]" } ?? ""
            lines.append("\(name.rawValue)\(label) | \(describe(try name.rule(payload: sample.payload))) | \(name.ruleReason)")
        }
    }
    return lines.sorted().joined(separator: "\n") + "\n"
}

private let callRulesFile = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .appendingPathComponent("Fixtures/call-rules.txt")

// MARK: - Tests

@Suite("Per-call permission rules and the gate (SDK 3.6.0)", .serialized)
@MainActor
struct ExtensionCallPolicyTests {

    /// A host with every gated service attached, recording the stream events it pushes.
    final class Host {
        let server = ExtensionHostServer(ledger: ExtensionRequestLedger())
        let fake = GateFake()
        var events: [ExtensionStreamEvent] = []
        /// What the gate was asked, by call name.
        var asked: [(name: String, needs: [ExtensionCallRequirement])] = []

        init() {
            server.attach(SessionServices(composer: NullComposer(), shell: fake, intents: NullIntents(), storage: MemoryStore(),
                                          pill: NullPill(), tools: fake, sessionId: session, worktreePath: "/tmp/s1"),
                          widgetId: widget, sessionId: session)
            let fake = self.fake
            server.capabilityProvider = { _ in fake.capabilities }
            server.push = { [weak self] event in self?.events.append(event) }
        }

        /// A gate that refuses the calls named in `deny` (with a permission error) and allows the rest.
        func gate(deny: Set<String> = []) {
            server.authorizeCall = { [weak self] call, needs in
                self?.asked.append((call.name, needs))
                if deny.contains(call.name) { throw PluginPermissionError.denied(.microphone, message: "Don't allow is set for \(call.name)") }
            }
        }

        var lastEnd: ExtensionStreamEvent? { events.last { $0.finished } }
    }

    private func eventually(_ condition: @MainActor () -> Bool) async -> Bool {
        for _ in 0..<80 {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    // MARK: The table

    @Test("one ExtensionCallName per wire call the host answers: 53 of 3.5.1, three 3.6.0 audio calls, 44 3.7.0 native calls, scene.browserSpot (3.8.0), seven comments.* and two collab.* (3.9.0)")
    func everyCallHasAName() {
        #expect(ExtensionCallName.allCases.count == 110)
        #expect(nativeCallNames.count == 44)
        for name in ExtensionCallName.allCases {
            #expect("\(name.service).\(name.method)" == name.rawValue)
            #expect(!name.ruleReason.isEmpty)
        }
    }

    @Test("the resolved rule of every call matches Fixtures/call-rules.txt")
    func snapshot() throws {
        let current = try callRulesSnapshot()
        if ProcessInfo.processInfo.environment["WORK42_UPDATE_CALL_RULES"] == "1" {
            try FileManager.default.createDirectory(at: callRulesFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try current.write(to: callRulesFile, atomically: true, encoding: .utf8)
            return
        }
        let checkedIn = try String(contentsOf: callRulesFile, encoding: .utf8)
        #expect(current == checkedIn, "the call rules changed; review, then WORK42_UPDATE_CALL_RULES=1 swift test --filter ExtensionCallPolicy")
    }

    @Test("AC36: the gated calls are exactly the ones macOS protects plus Run commands")
    func gatedSetIsExact() throws {
        var gated: Set<String> = []
        for name in ExtensionCallName.allCases {
            for sample in try snapshotPayloads(name) {
                if case .requires = try name.rule(payload: sample.payload) { gated.insert(name.rawValue) }
            }
        }
        let native = Set(nativeGatedCases.map(\.name.rawValue))
        #expect(gated == Set(["audio.startRecording", "speech.transcribe", "speech.liveTranscript", "calendar.events",
                              "calendar.changes", "diskRead.stat", "diskRead.list", "diskRead.read", "automation.send",
                              "shell.run", "shell.start", "tools.call"]).union(native))
        // Every gated call has a denied and an allowed test: below, and the native ones in ExtensionNativeGateTests.
        #expect(Set(gatedCases.map { $0.label.components(separatedBy: " ")[0] }) == gated.subtracting(native))
        #expect(native.count == 35)
    }

    @Test("AC39/AC45: the documentation's permission table names every gated call and the open audio calls")
    func documentationTable() throws {
        let doc = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Documentation/AuthoringPlugins.md")
        let text = try String(contentsOf: doc, encoding: .utf8)
        let table = try #require(text.components(separatedBy: "### What needs a permission").last)
        for name in ExtensionCallName.allCases {
            for sample in try snapshotPayloads(name) where try name.rule(payload: sample.payload) != .open {
                #expect(table.contains("`\(name.rawValue)`"), "\(name.rawValue) is gated but missing from the table")
            }
        }
        for open in ["audio.inputDevices", "audio.inputDeviceChanges", "microphoneActivity.watch"] {
            #expect(table.contains("`\(open)`"))
        }
    }

    @Test("AC36: a recording needs one permission per requested source, and none of the 3.6.0 audio calls needs any")
    func payloadDependentRules() throws {
        func rule(_ c: ExtensionCall) throws -> ExtensionCallRule {
            try #require(ExtensionCallName(rawValue: c.name)).rule(payload: c.payload)
        }
        #expect(try rule(recording([.microphone, .microphone])) == .requires([.permission(.microphone)]))
        #expect(try rule(recording([.systemAudio, .microphone])) == .requires([.permission(.systemAudio), .permission(.microphone)]))
        #expect(throws: WidgetServiceError.self) { try rule(recording([])) }
        #expect(try rule(call(.toolsCall, ExtensionPayload.ToolCall(server: "work42-session", tool: "storage_get", arguments: [:],
                                                                   session: nil))) == .open)
        #expect(try ExtensionCallName.audioInputDevices.rule(payload: Data()) == .open)
        #expect(try ExtensionCallName.audioInputDeviceChanges.rule(payload: Data()) == .open)
        #expect(try ExtensionCallName.microphoneActivityWatch.rule(payload: Data()) == .open)
        #expect(try ExtensionCallName.shellStop.rule(payload: Data()) == .open)
        #expect(try ExtensionCallName.streamCancel.rule(payload: Data()) == .open)
        #expect(try ExtensionCallName.permissionsRequest.rule(payload: Data()) == .open)
    }

    // MARK: Unknown calls

    @Test("AC34: a call with no ExtensionCallName is refused by name and nothing runs, not even the gate")
    func unknownCallRefused() async throws {
        let host = Host()
        host.gate()
        for unknown in [ExtensionCall(service: "shell", method: "runAll", sessionId: session, widgetId: widget),
                        ExtensionCall(service: "files", method: "nuke", sessionId: session, widgetId: widget),
                        ExtensionCall(service: "extension", method: "hook", sessionId: session, widgetId: widget)] {
            let reply = await host.server.handle(unknown)
            #expect(reply.error?.message == "unknown call \(unknown.name)")
        }
        #expect(host.fake.invoked.isEmpty)
        #expect(host.asked.isEmpty)
        #expect(host.server.ledger.entries(forSession: session).isEmpty)
    }

    // MARK: Denied and allowed, per gated call

    @Test("AC35/AC42: a refused requirement returns the error and the host service is never invoked", arguments: gatedCases)
    func denied(_ gated: GatedCase) async throws {
        let host = Host()
        host.gate(deny: [gated.label.components(separatedBy: " ")[0]])
        let stream = UUID()
        if gated.reaches == "speech.liveTranscript" {
            #expect(await host.server.handle(try recording([.microphone], stream: stream)).error == nil)
        }
        let before = host.fake.invoked
        let reply = await host.server.handle(try gated.make(stream))
        #expect(reply.error.flatMap(PluginPermissionError.init) != nil, "\(reply.error?.message ?? "no error")")
        #expect(host.fake.invoked == before, "\(gated.label) reached the host service")
        #expect(host.asked.last?.needs == gated.needs)
        #expect(host.server.openStreamCount == (gated.reaches == "speech.liveTranscript" ? 1 : 0))
    }

    @Test("AC35/AC42: allowed, the gate is asked once with the call's requirements and the host service runs", arguments: gatedCases)
    func allowed(_ gated: GatedCase) async throws {
        let host = Host()
        host.gate()
        let stream = UUID()
        if gated.reaches == "speech.liveTranscript" {
            #expect(await host.server.handle(try recording([.microphone], stream: stream)).error == nil)
        }
        let call = try gated.make(stream)
        let reply = await host.server.handle(call)
        #expect(reply.error == nil, "\(reply.error?.message ?? "")")
        #expect(host.fake.invoked.last == gated.reaches)
        #expect(host.asked.filter { $0.name == call.name }.count == 1)
        #expect(host.asked.last?.needs == gated.needs)
    }

    @Test("AC35: with no authorizeCall set every gated call is refused, and open calls still run")
    func unsetGateFailsClosed() async throws {
        let host = Host()
        for gated in gatedCases where gated.reaches != "speech.liveTranscript" {
            let reply = await host.server.handle(try gated.make(UUID()))
            #expect(reply.error?.message.contains("no permission gate") == true, "\(gated.label)")
        }
        let live = await host.server.handle(try subscription(.speechLiveTranscript, ExtensionPayload.LiveTranscript(recording: UUID())))
        #expect(live.error?.message.contains("no permission gate") == true)
        #expect(host.fake.invoked.isEmpty)

        // AC39: the device list and microphone activity need nothing.
        #expect(await host.server.handle(try call(.audioInputDevices, ExtensionEmpty())).error == nil)
        #expect(await host.server.handle(try subscription(.audioInputDeviceChanges, ExtensionEmpty())).error == nil)
        #expect(await host.server.handle(try subscription(.microphoneActivityWatch,
                                                          ExtensionPayload.MicrophoneWatch(bundleIds: nil))).error == nil)
        #expect(await host.server.handle(try call(.toolsCall, ExtensionPayload.ToolCall(
            server: "work42-session", tool: "storage_get", arguments: [:], session: nil))).error == nil)
        #expect(await eventually {
            Set(host.fake.invoked) == ["audio.inputDevices", "audio.inputDeviceChanges", "microphoneActivity.watch", "tools.call"]
        })
    }

    @Test("the 3.5.0 shell and tool hooks are no longer asked")
    @available(*, deprecated)
    func deprecatedHooksUnused() async throws {
        let host = Host()
        host.gate()
        var asked = 0
        host.server.authorizeShell = { _ in asked += 1; throw WidgetServiceError(message: "old hook") }
        host.server.authorizeToolCall = { _, _, _ in asked += 1; throw WidgetServiceError(message: "old hook") }
        #expect(await host.server.handle(try call(.shellRun, ExtensionPayload.Command(command: "ls"))).error == nil)
        #expect(await host.server.handle(try call(.toolsCall, ExtensionPayload.ToolCall(
            server: "work42-terminal", tool: "terminal_start", arguments: [:], session: nil))).error == nil)
        #expect(asked == 0)
    }

    // MARK: Streams re-checked

    /// A `stillAllowed` that answers nil until `revoke`, then refuses the call's first requirement by its real id.
    private func revocable(_ host: Host) -> (revoke: () -> Void, checks: () -> Int) {
        var revoked = false
        var checks = 0
        host.server.stillAllowed = { _, needs in
            checks += 1
            guard revoked, case .permission(let id)? = needs.first else { return nil }
            return PluginPermissionError.deniedServiceError(permission: id, message: "Don't allow was chosen in Settings")
        }
        return ({ revoked = true }, { checks })
    }

    @Test("a refusal of any permission id crosses the wire; the four 3.3.0 ones read back as PluginPermissionError.denied")
    func deniedServiceErrorRoundTrip() {
        for legacy in PluginPermission.allCases {
            let wire = PluginPermissionError.deniedServiceError(permission: PluginPermissionID(legacy), message: "off: in Settings")
            #expect(PluginPermissionError(wire) == .denied(legacy, message: "off: in Settings"))
            #expect(wire == PluginPermissionError.denied(legacy, message: "off: in Settings").serviceError)
        }
        for id in [PluginPermissionID.runCommands, .fullDiskAccess, .automation] {
            let wire = PluginPermissionError.deniedServiceError(permission: id, message: "Don't allow")
            #expect(PluginPermissionError(wire) == nil)
            #expect(wire.message == PluginPermissionError.deniedPrefix + id.rawValue + ": Don't allow")
        }
    }

    @Test("AC38: a recording whose permission is revoked ends with .denied and stops, keeping its files")
    func recordingRevoked() async throws {
        let host = Host()
        host.gate()
        let (revoke, checks) = revocable(host)
        let stream = UUID()
        #expect(await host.server.handle(try recording([.microphone], stream: stream)).error == nil)
        host.fake.emitLevel()
        #expect(await eventually { host.events.contains { $0.item != nil } })
        #expect(checks() == 1)

        revoke()
        host.fake.emitLevel()
        #expect(await eventually { host.lastEnd != nil })
        let end = try #require(host.lastEnd)
        #expect(end.streamId == stream)
        #expect(end.error.flatMap(PluginPermissionError.init) == .denied(.microphone, message: "Don't allow was chosen in Settings"))
        #expect(host.events.filter { $0.item != nil }.count == 1, "the level after the revoke was not sent")
        #expect(await eventually { host.fake.stopped == ["audio"] })
        #expect(host.server.runningRecordingCount == 0)
        #expect(host.server.openStreamCount == 0)
    }

    @Test("AC38: a started command whose permission is revoked ends with .denied and is stopped")
    func commandRevoked() async throws {
        let host = Host()
        host.gate()
        let (revoke, _) = revocable(host)
        let stream = UUID()
        #expect(await host.server.handle(try subscription(.shellStart, ExtensionPayload.Command(command: "tail -f log"),
                                                          stream: stream)).error == nil)
        host.fake.emitLine("one")
        #expect(await eventually { host.events.contains { $0.item != nil } })
        revoke()
        host.fake.emitLine("two")
        #expect(await eventually { host.lastEnd != nil })
        #expect(host.lastEnd?.error?.message.hasPrefix(PluginPermissionError.deniedPrefix + "run-commands: ") == true,
                "\(host.lastEnd?.error?.message ?? "no error")")
        #expect(host.events.filter { $0.item != nil }.count == 1)
        #expect(await eventually { host.fake.stopped == ["shell"] })
        #expect(host.server.runningProcessCount == 0)
    }

    @Test("AC38: calendar changes stop with .denied once calendars are revoked")
    func calendarChangesRevoked() async throws {
        let host = Host()
        host.gate()
        let (revoke, _) = revocable(host)
        #expect(await host.server.handle(try subscription(.calendarChanges, ExtensionEmpty())).error == nil)
        host.fake.emitCalendarChange()
        #expect(await eventually { host.events.contains { $0.item != nil } })
        revoke()
        host.fake.emitCalendarChange()
        #expect(await eventually { host.lastEnd != nil })
        #expect(host.lastEnd?.error.flatMap(PluginPermissionError.init) == .denied(.calendars, message: "Don't allow was chosen in Settings"))
        #expect(host.server.openStreamCount == 0)
    }

    @Test("AC38: open streams are never re-checked")
    func openStreamsNotRechecked() async throws {
        let host = Host()
        var checks = 0
        host.server.stillAllowed = { _, _ in
            checks += 1
            return PluginPermissionError.deniedServiceError(permission: .microphone, message: "no")
        }
        #expect(await host.server.handle(try subscription(.audioInputDeviceChanges, ExtensionEmpty())).error == nil)
        #expect(await eventually { host.lastEnd != nil })
        #expect(host.lastEnd?.error == nil)
        #expect(host.events.contains { $0.item != nil })
        #expect(checks == 0)
    }

    // MARK: Old plugins

    @Test("AC43: every call the frozen 3.2–3.5 extensions send is still an ExtensionCallName and routes")
    func frozenWireNamesRoute() async throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Fixtures/compat")
        var versions = 0
        for dir in try FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) {
            let file = dir.appendingPathComponent("extension/extension-calls.json")
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            versions += 1
            let calls = try JSONDecoder().decode([ExtensionCall].self, from: Data(contentsOf: file))
            let host = Host()
            host.gate()
            for frozen in calls {
                let name = try #require(ExtensionCallName(rawValue: frozen.name), "\(dir.lastPathComponent): \(frozen.name)")
                // The old payload resolves to a rule; a gated call reaches the gate with that rule's requirements. (Open calls
                // are not dispatched: `account.currentUser` goes through the process-wide account registry, which a `Pair`
                // running in parallel points back at its own host.)
                guard case .requires(let needs) = try name.rule(payload: frozen.payload) else { continue }
                let message = await host.server.handle(frozen).error?.message ?? ""
                // ... and its payload still decodes on the host (WOR-909: a changed request encoding fails here).
                #expect(!message.hasPrefix("unknown call") && !message.contains("no permission gate")
                        && !message.contains("could not be read"),
                        "\(dir.lastPathComponent): \(frozen.name) → \(message)")
                #expect(host.asked.last?.name == frozen.name && host.asked.last?.needs == needs, "\(frozen.name)")
            }
        }
        #expect(versions >= 4, "3.2.0, 3.3.0, 3.5.0 and 3.5.1 freeze an extension wire")
    }
}
