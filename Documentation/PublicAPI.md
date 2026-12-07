# Supported public API

Work42 SDK compatibility covers the plugin-facing contracts in
`Work42PluginKit` and the reusable visual language in `Work42UI`.

## Work42PluginKit

Supported contracts include:

- `Work42Widget`, `Work42WidgetPill`, and `Work42WidgetBackground`
- `WidgetPillMetadata(title:icon:)`: display metadata only; pill sizes are measured by the host or extension scene (4.0.0)
- `SessionServices` and its storage, artifact, command, activity, and tool services
  (`WidgetToolService` calls every Work42 tool in-process; plugin calls are not stage-gated and `session`
  targets another session)
- widget intents, link intents, header labels, and browser-surface hooks
- `PluginEntryPoint`, `Work42SessionHooks`, and the exported entry-point ABI
- `WidgetSDK` and `Work42SDKCompatibility`
- collaboration (2.14.0): `WidgetCollaboration`, `WidgetScopeSpec`, `WidgetAudience`,
  the intent access fields (`requiring`, `forAudience`, `allowingAgents`, `perViewer`),
  `SessionServices.actor` and `collaboration` (`WidgetCollaborator`,
  `WidgetCollaborationService`, `WidgetAnchor`, `WidgetCursorReport`), per-person
  storage, `InstanceKey`, `hostCollaboration`, and `FollowSummary` /
  `Work42Widget.followSummary(services:)`
- item kinds (2.15.0): the optional `Work42ItemWidget`, the session-scoped form of
  `WidgetItemProvider`, with `WidgetItemKind`, `WidgetItemRef`, `WidgetItemPhase`,
  `WidgetItemInfo` and `WidgetItemSurface` from `Work42UI`
- people data (3.7.0): `services.contacts` (`WidgetContactsService`, `ContactField`, `ContactQuery`, `Contact`,
  `ContactLabeledValue`, `ContactPage`, `ContactLimits`), `services.reminders` (`WidgetRemindersService`, `ReminderList`,
  `Reminder`, `ReminderQuery`, `ReminderPage`, `ReminderDraft`, `ReminderUpdate`, `ReminderDeletion`, `ReminderLimits`) and
  `services.mediaLibrary` (`WidgetMediaLibraryService`, `MediaTrack`, `MediaPlaylist`, `MediaTrackQuery`,
  `MediaTrackPage`, `MediaLibraryLimits`)
- files and folders (3.7.0): `WidgetFolderService` (`SessionServices.folders`), `FolderCreateRequest`,
  `FolderCreateSource`, `FolderLimits`
- notifications (3.7.0): `WidgetNotificationService` (`SessionServices.notifications`),
  `PluginNotificationRequest`, `PluginNotificationAction`, `PluginNotificationResponse`,
  `PluginNotificationSettings`, `NotificationLimits`
- Apple Events (3.7.0): `AppleEventValue.insertionLocation`, `.examined`, `.comparison`, `.logical` with
  `AppleEventInsertionLocation`, `AppleEventComparison`, `AppleEventLogical`, the helpers
  `AppleEventValue.property(_:of:)`, `.every(_:of:)` and `AppleEventObjectSpecifier.whose(_:in:_:)`, and
  `AppleEventLimits.refusedTargets`, `refusedEvents` and `refusal(for:)`
- capture (3.7.0): `services.camera` (`WidgetCameraService`, `CameraDevice`, `CameraPhotoRequest`, `CameraPhoto`,
  `CodeScanResult`, `CameraLimits`), `services.screenCapture` (`WidgetScreenCaptureService`, `ScreenWindow`,
  `ScreenCaptureTarget`, `ScreenCaptureRequest`, `CapturedImage`, `ScreenCaptureLimits`, `NativeRect`),
  `services.photos` (`WidgetPhotosService`, `PhotoAccessLevel`, `PhotoAlbum`, `PhotoAsset`, `PhotoQuery`, `PhotoPage`,
  `PhotoExportRequest`, `PhotoLimits`) and `services.picker` (`WidgetPickerService`); the errors
  `WidgetServiceError.needsShownWidget(what:)`, `.rateLimited(what:retryAfter:)` and `.captureCancelled(what:)`
- context (3.7.0): `services.location` (`WidgetLocationService`, `LocationRequest`, `LocationPrecision`, `LocationFix`,
  `LocationPlace`, `LocationLimits`), `services.bluetooth` (`WidgetBluetoothService`, `BluetoothScanRequest`,
  `BluetoothPeripheral`, `BluetoothLimits`), `services.accessibility` (`WidgetAccessibilityService`, `AXSnapshot`,
  `AXNode`, `AXTreeRequest`, `AccessibilityLimits`) and `services.presence` (`WidgetPresenceService`, `PresenceState`,
  `PresenceEvent`, `PresenceLimits`)
- browser-based widgets (3.8.0): `Work42HostBrowserWidget` and `HostBrowserDeclaration` (with
  `HostBrowserDeclaration.sharedDataStoreKey`). The standard: Work42 owns and draws every widget browser, in process and in
  an extension; each widget instance (widget, session) has standalone tabs; widget browsers share the Browser widget's login
  (`"browser"`); artifacts are excepted (Work42 draws them in their own isolated store); SwiftUI drawn over a
  `BrowserSurface` is hidden under Work42's browser, so widgets put notices around it or use popovers, sheets and dialogs.
  `HostBrowserSpotReporter`, `HostBrowserSpotSpec` and `EnvironmentValues.hostBrowserSpotReporter` are set by
  `Work42Extension` in a scene whose host draws its browsers; plugins never set them. See "Browser-based widgets" in
  `AuthoringPlugins.md`.
- per-person intents in an extension (3.9.0): `WidgetIntentSpec.hasPerViewerState`. `forAudience`, `allowingAgents`,
  `perViewer`, `onConfirmedTap` and `services.actor` behave in an extension as in process.

The rule for text (3.9.0): show text with Work42 components (`Work42MarkdownDocument`, `MarkdownPreview`,
`Work42MarkdownText`, `CodePanel`, `BrowserSurface`). They get comments, dictation and, in a `.shared` widget, shared
highlights, in process and in an extension alike. Plain `Text` selection and raw web views get none of it. Browsers share no
highlights. Comments, the browser's selection resolver, `isSamePage` and per-person intents behave in an extension as in
process; see "In an extension, as in process" in `AuthoringPlugins.md`.

## Work42Extension

The wire between Work42 and an extension plugin is frozen per release (`Fixtures/compat/<version>/extension`). From 3.8.0
it includes, additively: `ExtensionWidgetDescription.hostBrowser`; the host call `extension.activate` (`SessionContext`
payload, `ExtensionEmpty` reply); `extension.resolveStartURL` answered per session; `SessionContext.hostBrowser` on
`scene.attach`; and the extension call `scene.browserSpot` (`ExtensionCallName.sceneBrowserSpot`, payload
`ExtensionPayload.BrowserSpot` with `ExtensionPayload.SpotRect`, reply `ExtensionEmpty`), sent on the scene's connection
and handed to the host by `ExtensionHostServer.browserSpots`.

From 3.9.0, additively (WOR-941): `ExtensionPayload.BrowserSpot.hasSelectionResolver`; the host calls
`extension.resolveSelection` (`ExtensionPayload.ResolveSelection` → `ExtensionPayload.OptionalResolvedAnnotation`) and
`extension.isSamePage` (`ExtensionPayload.SamePageQuery` → `ExtensionPayload.SamePageAnswer`), which Work42 sends through
`ExtensionHostLink.selectionResolver(spotId:surface:widgetId:sessionId:)`, `resolveSelection(…)` and `isSamePage(_:as:widgetId:sessionId:)`,
bounded by `ExtensionHostLink.selectionResolveTimeout` (10 s) and `samePageDeadline` (300 ms). In Work42PluginKit,
`HostBrowserSpotReporter.selectionResolver` and `init(report:selectionResolver:)` (set by `Work42Extension`, never by plugins).

From 3.9.0, additively (WOR-939): comments, dictation and shared highlights cross the boundary with no plugin change. The
extension calls `comments.watch|append|remove|update|clear|presentSelection|clearSelection` and `collab.report|watch`
(`ExtensionCallName`, rule open; payloads `ExtensionDocumentComment`, `ExtensionPayload.CommentAppend`, `CommentId`,
`CommentUpdate`, `CommentIds`, `CommentSnapshot`, `SelectionPresent`, `SelectionToken`, `CollabReport`, and
`ExtensionSharedSelection`, `ExtensionSharedPlace`, `ExtensionQuote`, `ExtensionRemoteSelections`, `ExtensionRemoteSelection`)
are answered by `ExtensionHostServer.comments` (`ExtensionCommentHost`) and `ExtensionHostServer.collaboration`
(`ExtensionCollaborationHost`), which Work42 sets per link. The host call `extension.commitSelection`
(`ExtensionPayload.SelectionCommit` → `ExtensionEmpty`) is sent with `ExtensionHostLink.commitSelection(token:body:widgetId:sessionId:timeout:)`,
bounded by `commitSelectionTimeout` (10 s); false means Work42 adds the comment on the widget instead. `scene.attach`'s
`SessionContext` gains `place` and `commentContext` (`WidgetCommentContext`, now `Codable`).

From 3.9.0, additively (WOR-940): per-person intents. The handshake's `ExtensionIntentDescription` carries `audience`,
`agentsAllowed`, `hasConfirmedTap` and `perViewer` (each only when it differs from the default). The host call
`extension.viewers` (`ExtensionPayload.Viewers` → `ExtensionEmpty`, sent with `ExtensionHostLink.sendViewers(_:sessionId:)`)
names the people Work42 draws a session's buttons for, and `widget.state` then carries `ExtensionIntentState.viewers`
(`ExtensionViewerIntentState`). `extension.performIntent` carries `actor`, `confirmedTap` and a one-time `invocation` token
(`ExtensionHostLink.performIntent(_:widgetId:sessionId:invocation:kind:)`); every call the extension makes while the press
runs carries it as `ExtensionCall.invocation`, and `ExtensionHostServer.runAs` runs such a call as the person who pressed only
when the server issued the token for that widget and session and the press is still running
(`beginInvocation`/`endInvocation`).

An extension built before 3.9.0 answers each 3.9.0 host call with "not supported"; the host link then falls back to the
in-process default (no label, a new tab, the comment added on the widget, one state for everyone).

## Work42UI

Supported UI includes design tokens, theme values, cards, toolbars, loading
states, widget chrome, browser chrome, annotation controls, Markdown views, and
the `WebSection` surface used by plugin widgets.

From 2.14.0 it also includes the collaboration visuals and ids: `WidgetInstanceID`,
`PersonDart` / `PersonDartView`, `FollowModeView` / `FollowModeHeaderModel`, the
shared selections (`SharedSelectionHub`, `SharedSelectionPlace`,
`SharedSelectionTextSurface`, `SharedSelectionTextHost`, `SharedSelectionWebSurface`,
`SharedPageSelections`, `SharedSelectionText`), `PendingComment.instance` /
`widget` with `PendingCommentsStore.instanceOwner`, and the supported agents
(`SupportedAgents`, `AgentIdentity`, `AgentColor`, `AgentMarks`, `AgentMark`,
`AgentAvatarView`; `WidgetCollaborator.agent` in `Work42PluginKit`).

From 2.15.0 it includes the item-kind contract: `WidgetItemViewers`, `WidgetItemKind`,
`WidgetItemRef`, `WidgetItemPhase`, `WidgetItemInfo`, `WidgetItemSurface`,
`WidgetItemProvider`, and `WidgetItemAction` with `WidgetChrome.itemAction`.

From 3.9.0 (WOR-938): `Work42MarkdownText(_:theme:commentKey:)`, `CodePanel(title:…, code:, commentKey:, …)` and
`CodePanelCode(_:commentKey:)`, selectable and commentable in process and in an extension; and, for the host,
`WidgetCommentContext` with `EnvironmentValues.widgetCommentContext`, `PendingCommentsMirroring` with
`PendingCommentsStore.mirror` and `applyMirror(_:)`, `AnnotationForwarding` with `AnnotationRegistry.forwarder`, and
`MarkdownPreviewCommentPresenter.presentComposer(…, windowID:)` and `presentViewer(…, windowID:)`. `TextCommentSeam` and its
types are `@_spi(Work42Host)`, not part of the promise (`Documentation/TextCommentSeam.md`).

See `Collaboration.md` for how a widget uses the collaboration types.

App-shell coordination types, Work42 database models, Settings screens,
session navigation, capture/recording services, and process-management types
are intentionally absent from the SDK contract. A public declaration used by
the host to implement one of the supported components is not independently a
compatibility promise unless it is documented above.

Semantic SDK releases may add supported declarations without changing the ABI
generation. Removing or changing an existing binary contract requires a new
ABI generation.
