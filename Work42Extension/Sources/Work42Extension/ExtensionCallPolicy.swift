// ExtensionCallPolicy.swift — which permission each wire call needs, written once (SDK 3.6.0, WOR-904).
//
// Every call an extension makes to Work42 is named `<service>.<method>` on the wire. `ExtensionCallName` has one case per
// name `ExtensionHostServer` answers, and `rule(payload:)` says, in one exhaustive switch, what each needs before it runs.
// The host's `handle(_:)` refuses a name that is not a case, and asks Work42's gate (`authorizeCall`) for every `requires`
// rule before the call reaches a service; the proxies send these names and the host dispatches on them, so a call with no
// rule or no handler does not compile.
//
// Work42 gates what macOS protects plus Run commands (a command runs as Work42, outside the plugin's sandbox). Everything
// a sandboxed plugin could read by itself (the input-device list, which apps use the microphone) is `open`: asking would
// protect nothing. The rule is computed from the payload only; what only the host knows (the session folder and the
// plugin's declared folders, for `fullDiskAccessOutsideSession`) is resolved by the host's gate.

import Foundation
import Work42PluginKit

/// A call an extension makes to Work42, by its wire name (`<service>.<method>`).
nonisolated public enum ExtensionCallName: String, CaseIterable, Sendable {
    // composer
    case composerInsert = "composer.insert"
    case composerAttach = "composer.attach"
    case composerPresentCommentableSelection = "composer.presentCommentableSelection"
    case composerClearCommentableSelection = "composer.clearCommentableSelection"
    // shell, intents
    case shellRun = "shell.run"
    case shellStart = "shell.start"
    case shellStop = "shell.stop"
    case intentsExecute = "intents.execute"
    // storage
    case storageGet = "storage.get"
    case storageList = "storage.list"
    case storageSet = "storage.set"
    case storageDelete = "storage.delete"
    case storagePerson = "storage.person"
    case storageSetPerson = "storage.setPerson"
    case storageDeletePerson = "storage.deletePerson"
    case storagePeople = "storage.people"
    // a widget's live state, popovers and tool progress (3.4.0, 3.5.0)
    case widgetState = "widget.state"
    case widgetDismissPopover = "widget.dismissPopover"
    case toolProgress = "tool.progress"
    // pill
    case pillPresent = "pill.present"
    case pillDismiss = "pill.dismiss"
    case pillIsPresented = "pill.isPresented"
    // tools
    case toolsListTools = "tools.listTools"
    case toolsCall = "tools.call"
    // files
    case filesRead = "files.read"
    case filesList = "files.list"
    case filesWrite = "files.write"
    case filesRemove = "files.remove"
    case filesWatch = "files.watch"
    // account, collaboration, activity
    case accountCurrentUser = "account.currentUser"
    case collaborationMembers = "collaboration.members"
    case collaborationReport = "collaboration.report"
    case collaborationCursors = "collaboration.cursors"
    case activityPing = "activity.ping"
    // host streams
    case streamsSubscribe = "streams.subscribe"
    // browser
    case browserSetTabs = "browser.setTabs"
    case browserSelectTab = "browser.selectTab"
    case browserUpdateTab = "browser.updateTab"
    case browserTabs = "browser.tabs"
    case browserEvents = "browser.events"
    // where a scene's BrowserSurface is, so Work42 draws the browser over it (3.8.0; sent on the scene's connection)
    case sceneBrowserSpot = "scene.browserSpot"
    // comments, dictation and shared highlights across the boundary (3.9.0, WOR-939)
    case commentsWatch = "comments.watch"
    case commentsAppend = "comments.append"
    case commentsRemove = "comments.remove"
    case commentsUpdate = "comments.update"
    case commentsClear = "comments.clear"
    case commentsPresentSelection = "comments.presentSelection"
    case commentsClearSelection = "comments.clearSelection"
    case collabReport = "collab.report"
    case collabWatch = "collab.watch"
    // permissions, audio, speech, calendar (3.3.0); input devices and microphone activity (3.6.0)
    case permissionsStatus = "permissions.status"
    case permissionsRequest = "permissions.request"
    case audioStartRecording = "audio.startRecording"
    case audioStop = "audio.stop"
    case audioInputDevices = "audio.inputDevices"
    case audioInputDeviceChanges = "audio.inputDeviceChanges"
    case microphoneActivityWatch = "microphoneActivity.watch"
    case speechTranscribe = "speech.transcribe"
    case speechLiveTranscript = "speech.liveTranscript"
    case calendarEvents = "calendar.events"
    case calendarChanges = "calendar.changes"
    // disk read and automation (3.5.0)
    case diskReadStat = "diskRead.stat"
    case diskReadList = "diskRead.list"
    case diskReadRead = "diskRead.read"
    case automationSend = "automation.send"
    // native macOS services (3.7.0, WOR-903): contacts
    case contactsSearch = "contacts.search"
    case contactsGet = "contacts.get"
    case contactsMe = "contacts.me"
    case contactsChanges = "contacts.changes"
    // reminders
    case remindersLists = "reminders.lists"
    case remindersList = "reminders.list"
    case remindersAdd = "reminders.add"
    case remindersUpdate = "reminders.update"
    case remindersComplete = "reminders.complete"
    case remindersDelete = "reminders.delete"
    case remindersChanges = "reminders.changes"
    // camera
    case cameraDevices = "camera.devices"
    case cameraCapturePhoto = "camera.capturePhoto"
    case cameraScanCodes = "camera.scanCodes"
    // photos, and the picker (the person's pick is the consent)
    case photosAccessLevel = "photos.accessLevel"
    case photosAlbums = "photos.albums"
    case photosAssets = "photos.assets"
    case photosThumbnail = "photos.thumbnail"
    case photosExport = "photos.export"
    case pickerPickPhotos = "picker.pickPhotos"
    case pickerPickFiles = "picker.pickFiles"
    // location
    case locationCurrent = "location.current"
    // bluetooth
    case bluetoothState = "bluetooth.state"
    case bluetoothScan = "bluetooth.scan"
    // media library
    case mediaLibraryPlaylists = "mediaLibrary.playlists"
    case mediaLibraryTracks = "mediaLibrary.tracks"
    // notifications
    case notificationsPost = "notifications.post"
    case notificationsRemove = "notifications.remove"
    case notificationsPending = "notifications.pending"
    case notificationsSettings = "notifications.settings"
    case notificationsResponses = "notifications.responses"
    // files and folders, per declared target
    case foldersStat = "folders.stat"
    case foldersList = "folders.list"
    case foldersRead = "folders.read"
    case foldersCreate = "folders.create"
    case foldersWatch = "folders.watch"
    // screen capture
    case screenCaptureWindows = "screenCapture.windows"
    case screenCaptureCapture = "screenCapture.capture"
    case screenCapturePick = "screenCapture.pick"
    // accessibility, read-only
    case accessibilityFocused = "accessibility.focused"
    case accessibilityTree = "accessibility.tree"
    case accessibilityFocusChanges = "accessibility.focusChanges"
    // presence: idle time and lock state
    case presenceState = "presence.state"
    case presenceChanges = "presence.changes"
    // the consumer of a stream stopped reading
    case streamCancel = "stream.cancel"

    /// The service half of the wire name (`shell` in `shell.run`).
    var service: String { String(rawValue[..<dotIndex]) }

    /// The method half of the wire name (`run` in `shell.run`).
    var method: String { String(rawValue[rawValue.index(after: dotIndex)...]) }

    private var dotIndex: String.Index { rawValue.firstIndex(of: ".") ?? rawValue.endIndex }
}

/// One thing a call needs before it runs.
nonisolated public enum ExtensionCallRequirement: Sendable, Equatable {
    /// The plugin declared the permission, the person allowed it for this plugin, and macOS allows Work42.
    case permission(PluginPermissionID)
    /// The same, for one target of a per-target permission (`automation` to `com.apple.mail`).
    case permissionForTarget(PluginPermissionID, target: String)
    /// `full-disk-access`, but only when `path` is outside the session folder and the plugin's declared readable folders,
    /// which only the host knows: the host's gate resolves it.
    case fullDiskAccessOutsideSession(path: String)
    /// `files-and-folders` for the declared target that contains `path` (3.7.0). Only the host knows the plugin's declared
    /// targets and their `access`, so the host's gate resolves it to `.permissionForTarget(.filesAndFolders, target:)`, or
    /// refuses it when no declared target with enough access contains the path. `write` is true for a call that creates a
    /// file. A host that does not resolve it must refuse it (an older broker meets it as an unknown requirement).
    case folderAccess(path: String, write: Bool)
}

/// What a call needs before it runs.
nonisolated public enum ExtensionCallRule: Sendable, Equatable {
    /// Nothing: it reaches nothing macOS protects, and runs no command.
    case open
    /// Every requirement, checked once by the host's gate before the call runs.
    case requires([ExtensionCallRequirement])
}

nonisolated extension ExtensionCallName {

    /// Work42's MCP server whose tools run commands in a session's terminal: calling it is Run commands.
    static let terminalServer = "work42-terminal"

    /// What this call needs, from its payload (the recording's sources, the transcribed file, the Apple Event's target, the
    /// tool's server). Throws when the payload a rule reads does not decode, so a malformed gated call never runs.
    ///
    /// No `default`: a new case does not compile until it has a rule here.
    // swiftlint:disable:next cyclomatic_complexity
    public func rule(payload: Data) throws -> ExtensionCallRule {
        switch self {
        case .audioStartRecording:
            let request = try ExtensionJSON.decode(ExtensionSubscription<ExtensionPayload.AudioStart>.self, from: payload)
                .arguments.request
            var needs: [ExtensionCallRequirement] = []
            for source in request.sources {
                let need = ExtensionCallRequirement.permission(PluginPermissionID(source.permission))
                if !needs.contains(need) { needs.append(need) }
            }
            guard !needs.isEmpty else {
                throw WidgetServiceError(message: "audio.startRecording needs at least one source",
                                         suggestion: "pass .microphone, .systemAudio or both in AudioRecordingRequest.sources")
            }
            return .requires(needs)
        case .speechTranscribe:
            let file = try ExtensionJSON.decode(ExtensionPayload.Transcribe.self, from: payload).file
            return .requires([.permission(.speechRecognition), .fullDiskAccessOutsideSession(path: file.path)])
        case .speechLiveTranscript:
            return .requires([.permission(.speechRecognition)])
        case .calendarEvents, .calendarChanges:
            return .requires([.permission(.calendars)])
        case .diskReadStat, .diskReadList, .diskReadRead:
            return .requires([.permission(.fullDiskAccess)])
        case .automationSend:
            let request = try ExtensionJSON.decode(AppleEventRequest.self, from: payload)
            // A target or event that would get around every other permission is refused here, before the broker (3.7.0).
            if let refusal = AppleEventLimits.refusal(for: request) { throw WidgetServiceError.notPermitted(refusal) }
            return .requires([.permissionForTarget(.automation, target: request.target)])
        case .contactsSearch, .contactsGet, .contactsMe, .contactsChanges:
            return .requires([.permission(.contacts)])
        case .remindersLists, .remindersList, .remindersAdd, .remindersUpdate, .remindersComplete, .remindersDelete,
             .remindersChanges:
            return .requires([.permission(.reminders)])
        case .cameraCapturePhoto, .cameraScanCodes:
            return .requires([.permission(.camera)])
        case .photosAccessLevel, .photosAlbums, .photosAssets, .photosThumbnail, .photosExport:
            return .requires([.permission(.photos)])
        case .locationCurrent:
            return .requires([.permission(.location)])
        case .bluetoothState, .bluetoothScan:
            return .requires([.permission(.bluetooth)])
        case .mediaLibraryPlaylists, .mediaLibraryTracks:
            return .requires([.permission(.mediaLibrary)])
        case .notificationsPost, .notificationsResponses:
            return .requires([.permission(.notifications)])
        case .foldersStat, .foldersList, .foldersRead:
            let path = try ExtensionJSON.decode(ExtensionPayload.Path.self, from: payload).path
            return .requires([.folderAccess(path: path, write: false)])
        case .foldersWatch:
            let path = try ExtensionJSON.decode(ExtensionSubscription<ExtensionPayload.Path>.self, from: payload).arguments.path
            return .requires([.folderAccess(path: path, write: false)])
        case .foldersCreate:
            let folder = try ExtensionJSON.decode(FolderCreateRequest.self, from: payload).folder
            return .requires([.folderAccess(path: folder, write: true)])
        case .screenCaptureWindows, .screenCaptureCapture:
            return .requires([.permission(.screenRecording)])
        case .accessibilityFocused, .accessibilityTree, .accessibilityFocusChanges:
            return .requires([.permission(.accessibility)])
        case .shellRun, .shellStart:
            return .requires([.permission(.runCommands)])
        case .toolsCall:
            let server = try ExtensionJSON.decode(ExtensionPayload.ToolCall.self, from: payload).server
            return server == Self.terminalServer ? .requires([.permission(.runCommands)]) : .open
        case .composerInsert, .composerAttach, .composerPresentCommentableSelection, .composerClearCommentableSelection,
             .shellStop, .intentsExecute,
             .storageGet, .storageList, .storageSet, .storageDelete, .storagePerson, .storageSetPerson,
             .storageDeletePerson, .storagePeople,
             .widgetState, .widgetDismissPopover, .toolProgress,
             .pillPresent, .pillDismiss, .pillIsPresented,
             .toolsListTools,
             .filesRead, .filesList, .filesWrite, .filesRemove, .filesWatch,
             .accountCurrentUser, .collaborationMembers, .collaborationReport, .collaborationCursors, .activityPing,
             .streamsSubscribe,
             .browserSetTabs, .browserSelectTab, .browserUpdateTab, .browserTabs, .browserEvents, .sceneBrowserSpot,
             .commentsWatch, .commentsAppend, .commentsRemove, .commentsUpdate, .commentsClear,
             .commentsPresentSelection, .commentsClearSelection, .collabReport, .collabWatch,
             .permissionsStatus, .permissionsRequest,
             .audioStop, .audioInputDevices, .audioInputDeviceChanges, .microphoneActivityWatch,
             .cameraDevices, .pickerPickPhotos, .pickerPickFiles, .screenCapturePick,
             .notificationsRemove, .notificationsPending, .notificationsSettings,
             .presenceState, .presenceChanges,
             .streamCancel:
            return .open
        }
    }

    /// Why the call has its rule, in one line: what the call-rules snapshot and the documentation's table show.
    // swiftlint:disable:next cyclomatic_complexity function_body_length
    public var ruleReason: String {
        switch self {
        case .composerInsert, .composerAttach, .composerPresentCommentableSelection, .composerClearCommentableSelection:
            "writes into the session's own composer"
        case .shellRun, .shellStart:
            "runs a command as Work42, outside the plugin's sandbox"
        case .shellStop:
            "stops a command the plugin started"
        case .intentsExecute:
            "runs one of the session's widget intents"
        case .storageGet, .storageList, .storageSet, .storageDelete, .storagePerson, .storageSetPerson,
             .storageDeletePerson, .storagePeople:
            "the plugin's own session storage"
        case .widgetState, .widgetDismissPopover:
            "the widget's own state and popovers"
        case .toolProgress:
            "reports progress of the plugin's own tool"
        case .pillPresent, .pillDismiss, .pillIsPresented:
            "the widget's own pill"
        case .toolsListTools:
            "lists the session's tools"
        case .toolsCall:
            "a work42-terminal tool runs a command as Work42; other tools are open"
        case .filesRead, .filesList, .filesWrite, .filesRemove, .filesWatch:
            "files inside the session folder only"
        case .accountCurrentUser:
            "the signed-in Work42 account's name"
        case .collaborationMembers, .collaborationReport, .collaborationCursors:
            "the session's own collaborators"
        case .activityPing:
            "keeps the plugin's background agent alive"
        case .streamsSubscribe:
            "a stream another widget publishes in Work42"
        case .browserSetTabs, .browserSelectTab, .browserUpdateTab, .browserTabs, .browserEvents:
            "the widget's own browser tabs"
        case .sceneBrowserSpot:
            "where the widget's own browser goes in its scene"
        case .commentsWatch, .commentsAppend, .commentsRemove, .commentsUpdate, .commentsClear:
            "the session's comments on the plugin's own documents"
        case .commentsPresentSelection, .commentsClearSelection:
            "offers the person's selection in the widget to Work42's dictation"
        case .collabReport, .collabWatch:
            "highlights in the plugin's own widgets; Work42 says who, never the plugin"
        case .permissionsStatus, .permissionsRequest:
            "reads or asks through the same broker; grants nothing by itself"
        case .audioStartRecording:
            "records the microphone and/or system audio, per requested source"
        case .audioStop:
            "stops a recording the plugin started"
        case .audioInputDevices, .audioInputDeviceChanges:
            "the input-device list, which macOS does not protect"
        case .microphoneActivityWatch:
            "which apps use the microphone, which macOS does not protect"
        case .speechTranscribe:
            "speech recognition, plus Full Disk Access for a file outside the session and declared folders"
        case .speechLiveTranscript:
            "speech recognition of a running recording"
        case .calendarEvents, .calendarChanges:
            "reads the person's calendars"
        case .diskReadStat, .diskReadList, .diskReadRead:
            "reads any path on the Mac"
        case .automationSend:
            "sends an Apple Event to the request's target app"
        case .contactsSearch, .contactsGet, .contactsMe, .contactsChanges:
            "reads the person's contacts"
        case .remindersLists, .remindersList, .remindersChanges:
            "reads the person's reminders"
        case .remindersAdd, .remindersUpdate, .remindersComplete:
            "adds, edits or completes the person's reminders"
        case .remindersDelete:
            "deletes one of the person's reminders, which cannot be undone"
        case .cameraDevices:
            "the camera list, which macOS does not protect"
        case .cameraCapturePhoto, .cameraScanCodes:
            "takes one still or reads codes from a camera, from a shown widget"
        case .photosAccessLevel, .photosAlbums, .photosAssets, .photosThumbnail, .photosExport:
            "reads the person's photo library, without locations or faces"
        case .pickerPickPhotos, .pickerPickFiles:
            "the person picks what to share; the pick is the consent"
        case .locationCurrent:
            "the Mac's location, snapped to a city or neighbourhood grid"
        case .bluetoothState, .bluetoothScan:
            "scans for nearby Bluetooth devices of named services"
        case .mediaLibraryPlaylists, .mediaLibraryTracks:
            "reads the names in the person's music library"
        case .notificationsPost, .notificationsResponses:
            "posts Mac notifications under the plugin's name, and reads taps on them"
        case .notificationsRemove, .notificationsPending, .notificationsSettings:
            "the plugin's own notifications"
        case .foldersStat, .foldersList, .foldersRead, .foldersWatch:
            "reads a folder the plugin declared under files-and-folders"
        case .foldersCreate:
            "creates a file in a folder the plugin declared under files-and-folders for writing"
        case .screenCaptureWindows, .screenCaptureCapture:
            "lists windows and captures a still of a window or display"
        case .screenCapturePick:
            "the person picks the window to capture; the pick is the consent"
        case .accessibilityFocused, .accessibilityTree, .accessibilityFocusChanges:
            "reads the focused app, window and selected text; never acts"
        case .presenceState, .presenceChanges:
            "idle time and lock state, which macOS does not protect"
        case .streamCancel:
            "stops a stream the plugin opened"
        }
    }
}
