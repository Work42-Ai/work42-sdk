// ExtensionNativeGateTests.swift — the 3.7.0 native service calls go through the one gate (WOR-903 WP0).
//
// Every native call has a rule; a gated one is refused by the gate before it reaches its service (the scaffold's
// `notImplementedYet` stub, later the real service), and an open one never asks the gate. Each package keeps these green
// when it fills its `dispatch<Name>`: the test host's native object is `UnsupportedWidgetCapability`, so an allowed call ends
// in a 'host lacks' error either way.

import Foundation
import Testing
import Work42PluginKit

@testable import Work42Extension

nonisolated private let nativeSession = "s1", nativeWidget = "rec"

/// The 44 wire calls SDK 3.7.0 adds.
nonisolated let nativeCallNames: [ExtensionCallName] = Array(ExtensionCallName.allCases.drop { $0 != .contactsSearch }.prefix { $0 != .streamCancel })

/// A payload each native rule resolves: the path-reading folder calls get `path`; every other rule reads nothing.
nonisolated func nativePayload(_ name: ExtensionCallName, path: String) throws -> Data {
    let stream = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
    switch name {
    case .foldersStat: return try ExtensionJSON.encode(ExtensionPayload.Path(path: path))
    case .foldersList: return try ExtensionJSON.encode(ExtensionPayload.DiskList(path: path, cursor: nil, limit: 10))
    case .foldersRead: return try ExtensionJSON.encode(ExtensionPayload.DiskRead(path: path, offset: 0, length: 10))
    case .foldersWatch: return try ExtensionJSON.encode(ExtensionSubscription(streamId: stream, arguments: ExtensionPayload.Path(path: path)))
    case .foldersCreate:
        return try ExtensionJSON.encode(FolderCreateRequest(folder: path, name: "Invoice.pdf", source: .data(Data("x".utf8))))
    case .contactsChanges, .remindersChanges, .notificationsResponses, .accessibilityFocusChanges, .presenceChanges:
        return try ExtensionJSON.encode(ExtensionSubscription(streamId: stream, arguments: ExtensionEmpty()))
    default: return try ExtensionJSON.encode(ExtensionEmpty())
    }
}

struct NativeGatedCase: CustomTestStringConvertible, Sendable {
    let name: ExtensionCallName
    let needs: [ExtensionCallRequirement]
    var path = "~/Documents/Notes/a.md"
    var testDescription: String { name.rawValue }
}

nonisolated private func gated(_ names: [ExtensionCallName], _ id: PluginPermissionID) -> [NativeGatedCase] {
    names.map { NativeGatedCase(name: $0, needs: [.permission(id)]) }
}

/// Every gated native call and what the gate must be asked for.
nonisolated let nativeGatedCases: [NativeGatedCase] =
    gated([.contactsSearch, .contactsGet, .contactsMe, .contactsChanges], .contacts)
    + gated([.remindersLists, .remindersList, .remindersAdd, .remindersUpdate, .remindersComplete, .remindersDelete,
             .remindersChanges], .reminders)
    + gated([.cameraCapturePhoto, .cameraScanCodes], .camera)
    + gated([.photosAccessLevel, .photosAlbums, .photosAssets, .photosThumbnail, .photosExport], .photos)
    + gated([.locationCurrent], .location)
    + gated([.bluetoothState, .bluetoothScan], .bluetooth)
    + gated([.mediaLibraryPlaylists, .mediaLibraryTracks], .mediaLibrary)
    + gated([.notificationsPost, .notificationsResponses], .notifications)
    + gated([.screenCaptureWindows, .screenCaptureCapture], .screenRecording)
    + gated([.accessibilityFocused, .accessibilityTree, .accessibilityFocusChanges], .accessibility)
    + [.foldersStat, .foldersList, .foldersRead, .foldersWatch].map {
        NativeGatedCase(name: $0, needs: [.folderAccess(path: "~/Documents/Notes/a.md", write: false)])
    }
    + [NativeGatedCase(name: .foldersCreate, needs: [.folderAccess(path: "~/Downloads", write: true)], path: "~/Downloads")]

/// The native calls that need nothing: what macOS does not protect, the person's own pick, the plugin's own notifications.
nonisolated let nativeOpenNames: Set<ExtensionCallName> = [
    .cameraDevices, .pickerPickPhotos, .pickerPickFiles, .screenCapturePick,
    .notificationsRemove, .notificationsPending, .notificationsSettings, .presenceState, .presenceChanges,
]

/// The native calls that change something and so carry a request id and never run twice.
nonisolated let nativeMutatingNames: Set<ExtensionCallName> = [
    .remindersAdd, .remindersUpdate, .remindersComplete, .remindersDelete, .photosExport, .pickerPickPhotos, .pickerPickFiles,
    .notificationsPost, .foldersCreate, .cameraCapturePhoto, .screenCaptureCapture, .screenCapturePick,
]

nonisolated private func nativeCall(_ name: ExtensionCallName, path: String = "~/Documents/Notes/a.md") throws -> ExtensionCall {
    ExtensionCall(service: name.service, method: name.method, sessionId: nativeSession, widgetId: nativeWidget,
                  requestId: ExtensionCall.nonIdempotentMethods.contains(name.rawValue) ? UUID() : nil,
                  payload: try nativePayload(name, path: path))
}

@Suite("SDK 3.7.0 native service calls through the gate", .serialized)
@MainActor
struct ExtensionNativeGateTests {

    @Test("the native calls are exactly the gated cases plus the open ones, and each rule is what the case says")
    func rulesAreExact() throws {
        #expect(nativeCallNames.first == .contactsSearch && nativeCallNames.last == .presenceChanges)
        #expect(Set(nativeGatedCases.map(\.name)).union(nativeOpenNames) == Set(nativeCallNames))
        #expect(Set(nativeGatedCases.map(\.name)).isDisjoint(with: nativeOpenNames))
        for gated in nativeGatedCases {
            #expect(try gated.name.rule(payload: nativePayload(gated.name, path: gated.path)) == .requires(gated.needs), "\(gated.name.rawValue)")
        }
        for open in nativeOpenNames {
            #expect(try open.rule(payload: nativePayload(open, path: "~/x")) == .open, "\(open.rawValue)")
        }
    }

    @Test("a folder rule whose payload does not decode throws, so a malformed call never runs")
    func malformedFolderPayload() {
        for name in [ExtensionCallName.foldersStat, .foldersList, .foldersRead, .foldersWatch, .foldersCreate] {
            #expect(throws: (any Error).self, "\(name.rawValue)") { try name.rule(payload: Data("{}".utf8)) }
        }
    }

    @Test("every native call that changes something is non-idempotent: it carries a request id and is never run twice")
    func mutatingCallsAreTracked() async throws {
        for name in nativeCallNames {
            #expect(ExtensionCall.nonIdempotentMethods.contains(name.rawValue) == nativeMutatingNames.contains(name), "\(name.rawValue)")
        }
        let host = ExtensionCallPolicyTests.Host()
        host.gate()
        for name in nativeMutatingNames {
            var call = try nativeCall(name, path: "~/Downloads")
            call.requestId = nil
            #expect(await host.server.handle(call).error?.message == "\(name.rawValue) needs a requestId")
        }
        #expect(host.asked.isEmpty)
    }

    @Test("denied: a refused native call returns the gate's refusal and never reaches its service", arguments: nativeGatedCases)
    func denied(_ gated: NativeGatedCase) async throws {
        let host = ExtensionCallPolicyTests.Host()
        host.gate(deny: [gated.name.rawValue])
        let reply = await host.server.handle(try nativeCall(gated.name, path: gated.path))
        let error = try #require(reply.error)
        #expect(PluginPermissionError(error) != nil, "\(error.message)")
        #expect(!error.message.contains("not implemented yet"), "\(gated.name.rawValue) reached its service")
        #expect(host.asked.count == 1)
        #expect(host.asked.last?.needs == gated.needs)
        #expect(host.server.openStreamCount == 0)
    }

    @Test("allowed: the gate is asked once with the call's requirements, then the call reaches its service", arguments: nativeGatedCases)
    func allowed(_ gated: NativeGatedCase) async throws {
        let host = ExtensionCallPolicyTests.Host()
        host.gate()
        let call = try nativeCall(gated.name, path: gated.path)
        let reply = await host.server.handle(call)
        #expect(host.asked.filter { $0.name == call.name }.count == 1)
        #expect(host.asked.last?.needs == gated.needs)
        // The test host has no native services: the service answers 'host lacks' (the scaffold's stub says so by name).
        #expect(reply.error?.message.hasPrefix("this host does not support") == true, "\(reply.error?.message ?? "no error")")
        #expect(reply.error.flatMap(PluginPermissionError.init) == nil)
    }

    @Test("with no authorizeCall set every gated native call is refused, and open native calls run without asking")
    func unsetGateFailsClosed() async throws {
        let host = ExtensionCallPolicyTests.Host()
        for gated in nativeGatedCases {
            let reply = await host.server.handle(try nativeCall(gated.name, path: gated.path))
            #expect(reply.error?.message.contains("no permission gate") == true, "\(gated.name.rawValue)")
        }
        for open in nativeOpenNames {
            let reply = await host.server.handle(try nativeCall(open))
            #expect(reply.error?.message.contains("no permission gate") != true, "\(open.rawValue)")
            #expect(reply.error?.message.hasPrefix("this host does not support") == true, "\(reply.error?.message ?? "no error")")
        }
        #expect(host.asked.isEmpty)
    }

    @Test("a 3.6.0 host's 'unknown call' answer to a native call reads as 'host lacks' on the plugin's side")
    func oldHostReadsAsHostLacks() {
        let old = WidgetServiceError(message: "unknown call contacts.search",
                                     suggestion: "update Work42 or rebuild the plugin so both use the same SDK version")
        let mapped = lackingHost(old, call: .contactsSearch, what: "contacts.search(_:)") as? WidgetServiceError
        #expect(mapped == WidgetServiceError.hostLacks("contacts.search(_:)"))
        let other = WidgetServiceError(message: "unknown call contacts.get")
        #expect(lackingHost(other, call: .contactsSearch, what: "contacts.search(_:)") as? WidgetServiceError == other)
    }

    @Test("the extension's native proxy answers 'host lacks' for every service until the service's file fills it in")
    func proxyDefaults() async throws {
        let capabilities = WidgetCapabilities(
            permissions: UnsupportedWidgetCapability(), audio: UnsupportedWidgetCapability(), speech: UnsupportedWidgetCapability(),
            calendar: UnsupportedWidgetCapability(), diskRead: UnsupportedWidgetCapability(),
            automation: UnsupportedWidgetCapability(), pluginTools: UnsupportedWidgetCapability(),
            native: ExtensionNativeProxy(scope: ExtensionServiceScope(
                channel: ExtensionChannel(transport: ClosureExtensionTransport { _, reply in reply(nil) }),
                sessionId: nativeSession, widgetId: nativeWidget)))
        #expect(capabilities.native is ExtensionNativeProxy)
        // Filled in (WP-A): the contacts proxy sends its call to Work42, which this transport never answers.
        do {
            _ = try await capabilities.contacts.search(ContactQuery())
            Issue.record("a search over a dead transport answered")
        } catch {
            #expect((error as? WidgetServiceError)?.message.hasPrefix("interrupted") == true, "\(error)")
        }
        // Filled in (WP-D): the folders proxy sends its call too; its 'host lacks' over a 3.6.0 host is
        // ExtensionFilesAndOutputTests.oldHostLacks.
        do {
            _ = try await capabilities.folders.item(at: "~/Downloads")
            Issue.record("a stat over a dead transport answered")
        } catch {
            #expect((error as? WidgetServiceError)?.message.hasPrefix("interrupted") == true, "\(error)")
        }
        // presence (WP-C) is filled in: its 'host lacks' over a 3.6.0 host is ExtensionCapabilityTests.contextOldHost.
        // The old initializers leave native unset: every native service answers 'host lacks'.
        #expect(WidgetCapabilities().native is UnsupportedWidgetCapability)
    }
}
