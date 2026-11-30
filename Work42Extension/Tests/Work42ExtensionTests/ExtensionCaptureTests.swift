// ExtensionCaptureTests.swift — the 3.7.0 capture services (camera, screen capture, photos, picker) over the in-memory wire
// (WOR-903 WP-B): each proxy method round-trips to the host's native object, a gate refusal reaches the widget as a typed
// `PluginPermissionRefusal`, an old host reads as 'host lacks', a background agent's capture is refused before any service
// runs, and the picker target travels on its own open call.

import Foundation
import Testing
import Work42PluginKit
@testable import Work42Extension

// MARK: - Host-side fake

/// The host's native object for the capture services, recording which method ran with what.
nonisolated final class FakeCapture: WidgetCameraService, WidgetScreenCaptureService, WidgetPhotosService, WidgetPickerService,
                                     @unchecked Sendable {
    private let lock = NSLock()
    private var log: [String] = []
    private var screenRequests: [ScreenCaptureRequest] = []

    static let device = CameraDevice(id: "c-1", name: "FaceTime HD Camera", position: "front", isDefault: true)
    static let shot = CameraPhoto(data: Data([0xFF, 0xD8, 0xFF]), width: 640, height: 480,
                                  capturedAt: Date(timeIntervalSinceReferenceDate: 1000))
    static let window = ScreenWindow(id: 42, appBundleId: "com.apple.Safari", appName: "Safari", title: "Docs",
                                     frame: NativeRect(x: 0, y: 0, width: 800, height: 600), displayId: 1)
    static let image = CapturedImage(file: URL(fileURLWithPath: "/tmp/s1/shot.jpg"), width: 1280, height: 960,
                                     capturedAt: Date(timeIntervalSinceReferenceDate: 2000))
    static let asset = PhotoAsset(id: "a-1", mediaType: "image", createdAt: Date(timeIntervalSinceReferenceDate: 3000),
                                  pixelWidth: 4032, pixelHeight: 3024, isFavorite: true)

    var invoked: [String] { lock.withLock { log } }
    var screens: [ScreenCaptureRequest] { lock.withLock { screenRequests } }
    var capabilities: WidgetCapabilities {
        WidgetCapabilities(permissions: UnsupportedWidgetCapability(), audio: UnsupportedWidgetCapability(),
                           speech: UnsupportedWidgetCapability(), calendar: UnsupportedWidgetCapability(),
                           diskRead: UnsupportedWidgetCapability(), automation: UnsupportedWidgetCapability(),
                           pluginTools: UnsupportedWidgetCapability(), native: self)
    }

    private func note(_ what: String) { lock.withLock { log.append(what) } }

    func devices() async throws -> [CameraDevice] { note("camera.devices"); return [Self.device] }
    func capturePhoto(_ request: CameraPhotoRequest) async throws -> CameraPhoto {
        note("camera.capturePhoto \(request.device ?? "-") \(request.maxDimension ?? 0)"); return Self.shot
    }
    func scanCodes(device: String?, timeoutSeconds: Int) async throws -> [CodeScanResult] {
        note("camera.scanCodes \(timeoutSeconds)"); return [CodeScanResult(symbology: "qr", payload: "https://work42.ai")]
    }

    func windows() async throws -> [ScreenWindow] { note("screenCapture.windows"); return [Self.window] }
    func capture(_ request: ScreenCaptureRequest) async throws -> CapturedImage {
        note("screenCapture.capture \(request.target.kind)")
        lock.withLock { screenRequests.append(request) }
        return Self.image
    }

    func accessLevel() async throws -> PhotoAccessLevel { note("photos.accessLevel"); return .limited }
    func albums() async throws -> [PhotoAlbum] { note("photos.albums"); return [PhotoAlbum(id: "al-1", title: "Trip", count: 3)] }
    func assets(_ query: PhotoQuery) async throws -> PhotoPage {
        note("photos.assets \(query.limit ?? 0)"); return PhotoPage(assets: [Self.asset], nextCursor: "50")
    }
    func thumbnail(id: String, maxDimension: Int) async throws -> Data { note("photos.thumbnail \(id) \(maxDimension)"); return Data([1, 2]) }
    func export(_ request: PhotoExportRequest) async throws -> URL {
        note("photos.export \(request.id)"); return URL(fileURLWithPath: "/tmp/s1/\(request.directory)/a-1.jpg")
    }

    func pickPhotos(limit: Int, directory: String) async throws -> [URL] {
        note("picker.pickPhotos \(limit)"); return [URL(fileURLWithPath: "/tmp/s1/\(directory)/IMG_1.jpg")]
    }
    func pickFiles(types: [String], limit: Int, directory: String) async throws -> [URL] {
        note("picker.pickFiles \(types.joined(separator: ","))"); return [URL(fileURLWithPath: "/tmp/s1/\(directory)/a.pdf")]
    }
}

/// The services of a tile shown in session `s1`, for a host that must see a shown widget.
nonisolated private func captureTile() -> SessionServices {
    let shell = GateFake()
    return SessionServices(composer: NullComposer(), shell: shell, intents: NullIntents(), storage: MemoryStore(),
                           pill: NullPill(), tools: shell, sessionId: "s1", worktreePath: "/tmp/s1")
}

/// A host server for the capture calls, with the widget's tile attached unless `tile` is false.
@MainActor
private func captureServer(_ fake: FakeCapture, tile: Bool = true) -> ExtensionHostServer {
    let server = ExtensionHostServer(ledger: ExtensionRequestLedger())
    if tile { server.attach(captureTile(), widgetId: "rec", sessionId: "s1") }
    server.capabilityProvider = { _ in fake.capabilities }
    server.authorizeCall = { _, _ in }
    return server
}

@MainActor
private final class CaptureGate {
    var asked: [String] = []
}

// Part of `ExtensionCapabilityTests`, so these run serialized with the other tests that set the global capability registry.
extension ExtensionCapabilityTests {

    private func connectCapture(_ fake: FakeCapture, refuse: Set<String> = []) throws
        -> (pair: Pair, services: SessionServices, gate: CaptureGate) {
        let pair = Pair(widgets: [])
        let gate = CaptureGate()
        // The widget's tile is on screen: captures and pickers run only for a shown tile.
        pair.link.server.attach(captureTile(), widgetId: "rec", sessionId: "s1")
        pair.link.server.capabilityProvider = { _ in fake.capabilities }
        pair.link.server.authorizeCall = { call, needs in
            gate.asked.append(call.name)
            if refuse.contains(call.name), case .permission(let id)? = needs.first {
                throw PluginPermissionError.deniedServiceError(permission: id, message: "Don't allow is set")
            }
        }
        let channel = try #require(pair.runtime.channel)
        WidgetCapabilityRegistry.provider = ExtensionCapabilityProvider(channel: channel)
        return (pair, ExtensionServices.session(channel: channel, sessionId: "s1", widgetId: "rec", worktreePath: nil), gate)
    }

    private func captureCleanUp() { WidgetCapabilityRegistry.provider = nil }

    @Test("camera: devices, a still and a code scan round-trip to the host's camera with their arguments")
    func cameraRoundTrip() async throws {
        defer { captureCleanUp() }
        let fake = FakeCapture()
        let (pair, services, gate) = try connectCapture(fake); withExtendedLifetime(pair) {}

        #expect(try await services.camera.devices() == [FakeCapture.device])
        #expect(try await services.camera.capturePhoto(CameraPhotoRequest(device: "c-1", maxDimension: 800)) == FakeCapture.shot)
        #expect(try await services.camera.scanCodes(device: nil, timeoutSeconds: 5)
                == [CodeScanResult(symbology: "qr", payload: "https://work42.ai")])
        #expect(fake.invoked == ["camera.devices", "camera.capturePhoto c-1 800", "camera.scanCodes 5"])
        // The device list is open; the still and the scan went through the gate.
        #expect(gate.asked == ["camera.capturePhoto", "camera.scanCodes"])
    }

    @Test("screen capture: the window list and a window still go through the gate; the picker target travels as the open pick call")
    func screenCaptureRoundTrip() async throws {
        defer { captureCleanUp() }
        let fake = FakeCapture()
        let (pair, services, gate) = try connectCapture(fake); withExtendedLifetime(pair) {}

        #expect(try await services.screenCapture.windows() == [FakeCapture.window])
        #expect(try await services.screenCapture.capture(ScreenCaptureRequest(target: .window(42), maxDimension: 1000)) == FakeCapture.image)
        #expect(try await services.screenCapture.capture(ScreenCaptureRequest(target: .picker)) == FakeCapture.image)
        #expect(fake.invoked == ["screenCapture.windows", "screenCapture.capture window", "screenCapture.capture picker"])
        #expect(gate.asked == ["screenCapture.windows", "screenCapture.capture"])
        #expect(fake.screens.first?.target == .window(42) && fake.screens.first?.maxDimension == 1000)
    }

    @Test("photos and picker: every method round-trips with its arguments; only photos.* asks the gate")
    func photosRoundTrip() async throws {
        defer { captureCleanUp() }
        let fake = FakeCapture()
        let (pair, services, gate) = try connectCapture(fake); withExtendedLifetime(pair) {}

        #expect(try await services.photos.accessLevel() == .limited)
        #expect(try await services.photos.albums() == [PhotoAlbum(id: "al-1", title: "Trip", count: 3)])
        #expect(try await services.photos.assets(PhotoQuery(limit: 20)) == PhotoPage(assets: [FakeCapture.asset], nextCursor: "50"))
        #expect(try await services.photos.thumbnail(id: "a-1", maxDimension: 256) == Data([1, 2]))
        #expect(try await services.photos.export(PhotoExportRequest(id: "a-1", directory: "out")).path == "/tmp/s1/out/a-1.jpg")
        #expect(try await services.picker.pickPhotos(limit: 3, directory: "in").map(\.lastPathComponent) == ["IMG_1.jpg"])
        #expect(try await services.picker.pickFiles(types: ["public.pdf"], limit: 1, directory: "in").map(\.lastPathComponent) == ["a.pdf"])
        #expect(fake.invoked == ["photos.accessLevel", "photos.albums", "photos.assets 20", "photos.thumbnail a-1 256",
                                 "photos.export a-1", "picker.pickPhotos 3", "picker.pickFiles public.pdf"])
        #expect(gate.asked == ["photos.accessLevel", "photos.albums", "photos.assets", "photos.thumbnail", "photos.export"])
    }

    @Test("a gate refusal reaches the widget as a typed PluginPermissionRefusal naming the permission, and the host never runs")
    func refusalIsTyped() async throws {
        defer { captureCleanUp() }
        let fake = FakeCapture()
        let (pair, services, _) = try connectCapture(
            fake, refuse: ["camera.capturePhoto", "screenCapture.capture", "photos.assets"]); withExtendedLifetime(pair) {}

        func expectRefusal(_ expected: PluginPermissionID, _ error: (any Error)?) {
            let refusal = error.flatMap { PluginPermissionRefusal($0) }
            #expect(refusal == PluginPermissionRefusal(id: expected, kind: .denied, message: "Don't allow is set"),
                    "\(expected.rawValue): \(String(describing: error))")
        }
        do { _ = try await services.camera.capturePhoto(CameraPhotoRequest()); expectRefusal(.camera, nil) } catch {
            expectRefusal(.camera, error)
        }
        do { _ = try await services.screenCapture.capture(ScreenCaptureRequest(target: .display(1))); expectRefusal(.screenRecording, nil) } catch {
            expectRefusal(.screenRecording, error)
        }
        do { _ = try await services.photos.assets(PhotoQuery()); expectRefusal(.photos, nil) } catch {
            expectRefusal(.photos, error)
        }
        #expect(fake.invoked.isEmpty)
    }

    @Test("a host that predates the capture services answers every method with 'host lacks'")
    func oldHostReadsAsHostLacks() async throws {
        // A 3.6.0 host refuses any name it has no ExtensionCallName for with "unknown call <name>".
        let transport = ClosureExtensionTransport { data, reply in
            let call = try? ExtensionJSON.decode(ExtensionCall.self, from: data)
            let failure = ExtensionReply.failure(WidgetServiceError(message: "unknown call \(call?.name ?? "")"))
            reply(try? ExtensionJSON.encode(failure))
        }
        let proxy = ExtensionNativeProxy(scope: ExtensionServiceScope(channel: ExtensionChannel(transport: transport),
                                                                      sessionId: "s1", widgetId: "rec"))
        let cases: [(String, @Sendable () async throws -> Void)] = [
            ("camera.devices()", { _ = try await proxy.devices() }),
            ("camera.capturePhoto(_:)", { _ = try await proxy.capturePhoto(CameraPhotoRequest()) }),
            ("camera.scanCodes(device:timeoutSeconds:)", { _ = try await proxy.scanCodes(device: nil, timeoutSeconds: 3) }),
            ("screenCapture.windows()", { _ = try await proxy.windows() }),
            ("screenCapture.capture(_:)", { _ = try await proxy.capture(ScreenCaptureRequest(target: .window(1))) }),
            ("screenCapture.capture(_:)", { _ = try await proxy.capture(ScreenCaptureRequest(target: .picker)) }),
            ("photos.accessLevel()", { _ = try await proxy.accessLevel() }),
            ("photos.albums()", { _ = try await proxy.albums() }),
            ("photos.assets(_:)", { _ = try await proxy.assets(PhotoQuery()) }),
            ("photos.thumbnail(id:maxDimension:)", { _ = try await proxy.thumbnail(id: "a", maxDimension: 10) }),
            ("photos.export(_:)", { _ = try await proxy.export(PhotoExportRequest(id: "a", directory: "x")) }),
            ("picker.pickPhotos(limit:directory:)", { _ = try await proxy.pickPhotos(limit: 1, directory: "x") }),
            ("picker.pickFiles(types:limit:directory:)", { _ = try await proxy.pickFiles(types: [], limit: 1, directory: "x") }),
        ]
        for (what, body) in cases {
            await #expect(throws: WidgetServiceError.hostLacks(what), "\(what)") { try await body() }
        }
    }

    @Test("a background agent's capture and picker calls are refused by name before any service runs; its camera list works")
    func agentIsRefused() async throws {
        let fake = FakeCapture()
        // The tile is attached too: an agent's call is refused even while its widget's tile is on screen.
        let server = captureServer(fake)
        let refused: [(ExtensionCallName, any Encodable & Sendable)] = [
            (.cameraCapturePhoto, CameraPhotoRequest()),
            (.cameraScanCodes, ExtensionPayload.CameraScan(device: nil, timeoutSeconds: 2)),
            (.screenCaptureWindows, ExtensionEmpty()),
            (.screenCaptureCapture, ScreenCaptureRequest(target: .display(1))),
            (.screenCapturePick, ScreenCaptureRequest(target: .picker)),
            (.pickerPickPhotos, ExtensionPayload.PickPhotos(limit: 1, directory: "x")),
            (.pickerPickFiles, ExtensionPayload.PickFiles(types: [], limit: 1, directory: "x")),
        ]
        for (name, payload) in refused {
            let call = try ExtensionCall.make(service: name.service, method: name.method, sessionId: "s1", widgetId: "rec",
                                              agent: true, payload: payload)
            let error = try #require(await server.handle(call).error, "\(name.rawValue)")
            #expect(error.needsShownWidget, "\(name.rawValue): \(error.message)")
        }
        #expect(fake.invoked.isEmpty)
        let list = try ExtensionCall.make(service: "camera", method: "devices", sessionId: "s1", widgetId: "rec", agent: true,
                                          payload: ExtensionEmpty())
        #expect(await server.handle(list).error == nil)
        #expect(fake.invoked == ["camera.devices"])
    }

    @Test("a tool call answered while no tile is shown (a lease, no agent flag) is refused by name for every capture and picker call")
    func toolCallWithNoTileIsRefused() async throws {
        let fake = FakeCapture()
        let server = captureServer(fake, tile: false)
        // What an agent's MCP tool call of the widget runs with when the widget is not on screen.
        server.attachToolLease(captureTile(), sessionId: "s1", widgetId: "rec")
        defer { server.detachToolLease(sessionId: "s1", widgetId: "rec") }
        let refused: [(ExtensionCallName, any Encodable & Sendable)] = [
            (.cameraCapturePhoto, CameraPhotoRequest()),
            (.cameraScanCodes, ExtensionPayload.CameraScan(device: nil, timeoutSeconds: 2)),
            (.screenCaptureWindows, ExtensionEmpty()),
            (.screenCaptureCapture, ScreenCaptureRequest(target: .display(1))),
            (.screenCapturePick, ScreenCaptureRequest(target: .picker)),
            (.pickerPickPhotos, ExtensionPayload.PickPhotos(limit: 1, directory: "x")),
            (.pickerPickFiles, ExtensionPayload.PickFiles(types: [], limit: 1, directory: "x")),
        ]
        for (name, payload) in refused {
            let call = try ExtensionCall.make(service: name.service, method: name.method, sessionId: "s1", widgetId: "rec",
                                              payload: payload)
            #expect(call.agent == nil)
            let error = try #require(await server.handle(call).error, "\(name.rawValue)")
            #expect(error.needsShownWidget && error.message.contains(name.rawValue), "\(name.rawValue): \(error.message)")
        }
        // A call that names no widget at all is refused the same way.
        let anonymous = try ExtensionCall.make(service: "camera", method: "capturePhoto", sessionId: "s1", widgetId: nil,
                                               payload: CameraPhotoRequest())
        #expect(await server.handle(anonymous).error?.needsShownWidget == true)
        #expect(fake.invoked.isEmpty)
        // The camera list is not a capture: it still answers.
        let list = try ExtensionCall.make(service: "camera", method: "devices", sessionId: "s1", widgetId: "rec", payload: ExtensionEmpty())
        #expect(await server.handle(list).error == nil)
        #expect(fake.invoked == ["camera.devices"])
    }

    @Test("with the widget's tile attached, the same capture and picker calls pass and reach the host's service once each")
    func shownTilePasses() async throws {
        let fake = FakeCapture()
        let server = captureServer(fake)
        let calls: [(ExtensionCallName, any Encodable & Sendable)] = [
            (.cameraCapturePhoto, CameraPhotoRequest()),
            (.cameraScanCodes, ExtensionPayload.CameraScan(device: nil, timeoutSeconds: 2)),
            (.screenCaptureWindows, ExtensionEmpty()),
            (.screenCaptureCapture, ScreenCaptureRequest(target: .display(1))),
            (.screenCapturePick, ScreenCaptureRequest(target: .picker)),
            (.pickerPickPhotos, ExtensionPayload.PickPhotos(limit: 1, directory: "x")),
            (.pickerPickFiles, ExtensionPayload.PickFiles(types: [], limit: 1, directory: "x")),
        ]
        for (name, payload) in calls {
            let call = try ExtensionCall.make(service: name.service, method: name.method, sessionId: "s1", widgetId: "rec",
                                              payload: payload)
            #expect(await server.handle(call).error == nil, "\(name.rawValue)")
        }
        #expect(fake.invoked == ["camera.capturePhoto - 0", "camera.scanCodes 2", "screenCapture.windows", "screenCapture.capture display",
                                 "screenCapture.capture picker", "picker.pickPhotos 1", "picker.pickFiles "])
        // Another widget's tile does not count for this one.
        let other = try ExtensionCall.make(service: "camera", method: "capturePhoto", sessionId: "s1", widgetId: "other",
                                           payload: CameraPhotoRequest())
        #expect(await server.handle(other).error?.needsShownWidget == true)
    }

    @Test("the gated screenCapture.capture refuses a picker target; screenCapture.pick only ever shows the picker")
    func pickerTargetStaysOnTheOpenCall() async throws {
        let fake = FakeCapture()
        let server = captureServer(fake)
        let sneaky = try ExtensionCall.make(service: "screenCapture", method: "capture", sessionId: "s1", widgetId: "rec",
                                            payload: ScreenCaptureRequest(target: .picker))
        #expect(await server.handle(sneaky).error?.message.contains("cannot take the picker target") == true)
        let pick = try ExtensionCall.make(service: "screenCapture", method: "pick", sessionId: "s1", widgetId: "rec",
                                          payload: ScreenCaptureRequest(target: .window(7)))
        #expect(await server.handle(pick).error == nil)
        #expect(fake.screens.map(\.target) == [.picker])
    }

    @Test("a malformed capture payload is refused with a decode error, after the gate, and no service runs")
    func malformedPayload() async throws {
        let fake = FakeCapture()
        let server = captureServer(fake)
        for name in [ExtensionCallName.photosExport, .photosThumbnail, .pickerPickFiles, .screenCaptureCapture, .cameraScanCodes] {
            let call = ExtensionCall(service: name.service, method: name.method, sessionId: "s1", widgetId: "rec",
                                     requestId: UUID(), payload: Data("{}".utf8))
            #expect(await server.handle(call).error?.message.contains("could not be read") == true, "\(name.rawValue)")
        }
        #expect(fake.invoked.isEmpty)
    }

    @Test("the capture limits and the named errors are what the docs promise")
    func limitsAndErrors() {
        #expect(CameraLimits.minSecondsBetweenCaptures == 2 && CameraLimits.maxCapturesPerHour == 60)
        #expect(ScreenCaptureLimits.minSecondsBetweenCaptures == 5 && ScreenCaptureLimits.maxCapturesPerHour == 60)
        let cancelled = WidgetServiceError.captureCancelled(what: "screenCapture.pick")
        #expect(cancelled.isCaptureCancelled && !cancelled.isRateLimited && !cancelled.needsShownWidget)
        #expect(!WidgetServiceError.hostLacks("x").isCaptureCancelled)
    }
}
