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
            let target = try ExtensionJSON.decode(AppleEventRequest.self, from: payload).target
            return .requires([.permissionForTarget(.automation, target: target)])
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
             .browserSetTabs, .browserSelectTab, .browserUpdateTab, .browserTabs, .browserEvents,
             .permissionsStatus, .permissionsRequest,
             .audioStop, .audioInputDevices, .audioInputDeviceChanges, .microphoneActivityWatch,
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
        case .streamCancel:
            "stops a stream the plugin opened"
        }
    }
}
