import Foundation
import Testing

@testable import Work42PluginKit

@Suite("Native services: shared errors and 'host lacks' defaults (SDK 3.7.0)")
struct PluginNativeSharedTests {

    @Test("a refusal of any permission id reads back with its id, kind and message")
    func refusalRoundTrip() {
        let denied = PluginPermissionError.deniedServiceError(permission: .contacts, message: "Don't allow is set: change it")
        #expect(PluginPermissionRefusal(denied) == PluginPermissionRefusal(id: .contacts, kind: .denied, message: "Don't allow is set: change it"))
        let notDeclared = WidgetServiceError(message: PluginPermissionError.notDeclaredPrefix + "files-and-folders")
        #expect(PluginPermissionRefusal(notDeclared) == PluginPermissionRefusal(id: .filesAndFolders, kind: .notDeclared, message: ""))
        // The four 3.3.0 permissions read back through the typed error too.
        #expect(PluginPermissionRefusal(PluginPermissionError.notDeclared(.microphone) as any Error)?.id == .microphone)
        #expect(PluginPermissionRefusal(WidgetServiceError(message: "something else")) == nil)
        #expect(PluginPermissionRefusal(WidgetServiceError(message: PluginPermissionError.deniedPrefix + "no colon")) == nil)
        #expect(PluginPermissionRefusal(CancellationError() as any Error) == nil)
    }

    @Test("rate-limit and shown-widget errors are named")
    func namedErrors() {
        let limited = WidgetServiceError.rateLimited(what: "camera.capturePhoto", retryAfter: 2)
        #expect(limited.isRateLimited && !limited.needsShownWidget)
        #expect(limited.message.contains("camera.capturePhoto") && limited.message.contains("2 s"))
        let tile = WidgetServiceError.needsShownWidget(what: "picker.pickFiles")
        #expect(tile.needsShownWidget && !tile.isRateLimited)
    }

    @Test("a host with no native object answers 'host lacks' for every native service")
    func hostLacksDefaults() async {
        let capabilities = WidgetCapabilities()
        #expect(capabilities.native is UnsupportedWidgetCapability)
        await #expect(throws: WidgetServiceError.hostLacks("contacts.search(_:)")) { _ = try await capabilities.contacts.search(ContactQuery()) }
        await #expect(throws: WidgetServiceError.hostLacks("reminders.add(_:)")) {
            _ = try await capabilities.reminders.add(ReminderDraft(title: "Call Ada"))
        }
        await #expect(throws: WidgetServiceError.hostLacks("camera.devices()")) { _ = try await capabilities.camera.devices() }
        await #expect(throws: WidgetServiceError.hostLacks("photos.albums()")) { _ = try await capabilities.photos.albums() }
        await #expect(throws: WidgetServiceError.hostLacks("picker.pickFiles(types:limit:directory:)")) {
            _ = try await capabilities.picker.pickFiles(types: [], limit: 1, directory: "a")
        }
        await #expect(throws: WidgetServiceError.hostLacks("location.current(_:)")) { _ = try await capabilities.location.current(LocationRequest()) }
        await #expect(throws: WidgetServiceError.hostLacks("bluetooth.state()")) { _ = try await capabilities.bluetooth.state() }
        await #expect(throws: WidgetServiceError.hostLacks("mediaLibrary.playlists()")) { _ = try await capabilities.mediaLibrary.playlists() }
        await #expect(throws: WidgetServiceError.hostLacks("notifications.post(_:)")) {
            _ = try await capabilities.notifications.post(PluginNotificationRequest(title: "Meeting in 2 min"))
        }
        await #expect(throws: WidgetServiceError.hostLacks("folders.create(_:)")) {
            _ = try await capabilities.folders.create(FolderCreateRequest(folder: "~/Downloads", name: "a.pdf", source: .data(Data())))
        }
        await #expect(throws: WidgetServiceError.hostLacks("screenCapture.windows()")) { _ = try await capabilities.screenCapture.windows() }
        await #expect(throws: WidgetServiceError.hostLacks("accessibility.focused()")) { _ = try await capabilities.accessibility.focused() }
        await #expect(throws: WidgetServiceError.hostLacks("presence.state()")) { _ = try await capabilities.presence.state() }
        var ended: (any Error)?
        do { for try await _ in capabilities.contacts.contactChanges() {} } catch { ended = error }
        #expect(ended as? WidgetServiceError == WidgetServiceError.hostLacks("contacts.contactChanges()"))
    }

    @Test("a native object that implements one service serves only that one")
    func castPerService() async throws {
        let capabilities = WidgetCapabilities(
            permissions: UnsupportedWidgetCapability(), audio: UnsupportedWidgetCapability(), speech: UnsupportedWidgetCapability(),
            calendar: UnsupportedWidgetCapability(), diskRead: UnsupportedWidgetCapability(),
            automation: UnsupportedWidgetCapability(), pluginTools: UnsupportedWidgetCapability(), native: OnlyPresence())
        #expect(try await capabilities.presence.state().idleSeconds == 5)
        await #expect(throws: WidgetServiceError.hostLacks("contacts.me(fields:)")) { _ = try await capabilities.contacts.me(fields: [.name]) }
    }

    @Test("an Apple Event to Mail (what mail42 sends) is not refused")
    func automationRefusalsEmpty() {
        let mail = AppleEventRequest(target: "com.apple.mail", eventClass: "core", eventID: "getd")
        #expect(AppleEventLimits.refusal(for: mail) == nil)
    }
}

private struct OnlyPresence: WidgetPresenceService {
    func state() async throws -> PresenceState {
        PresenceState(idleSeconds: 5, isScreenLocked: false, isDisplayAsleep: false, isSessionActive: true)
    }
}
