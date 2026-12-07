# Authoring Work42 plugins

A Work42 plugin is an ordinary Git repository containing a versioned manifest
and any session, workflow, widget, or skill contributions it provides. Build
native sources against `Work42PluginKit.framework` and `Work42UI.framework`
inside the installed Work42 app so the host and plugin share one runtime copy.

The current public contract is SDK `2.15.0`, ABI `16`. A plugin package must
declare both values. ABI mismatches are rejected before a Swift entry point is
called, so a plugin built for an older ABI must be rebuilt. A plugin built for
SDK `2.13.0` or `2.14.0` has the same ABI and keeps loading; only a widget that
adopts `Work42ItemWidget` (item kinds, `2.15.0`) needs a host that has them to
get item tiles.

Every widget is collaborative: a session can hold several people, on several
devices, and agents. A widget that declares nothing is shared. See
`Collaboration.md` for the three kinds of widget, scopes, who may press an
intent, per-person storage, instance ids, follow mode and shared highlights.

Use the `work42 plugin` commands to scaffold, inspect, build, test, install, and
remove plugins. The complete agent workflow is delivered by the
`work42-plugin-creator` skill in this repository.

## Distribution, dependencies and setup

Work42 ships with **no plugins** and installs none at launch. A user adds a plugin with
`work42 plugin install <git-url|path> [--ref <ref>] [--path <subdir>]` (or Settings → Plugins);
`--path` installs a plugin that lives in a folder of a larger repository, such as a command-line tool that
also ships its Work42 plugin.

- **`requires`** in `plugin.yaml` lists plugins this one depends on. Install fails, naming the missing plugin,
  until they are installed; nothing is installed automatically. `work42 plugin remove` refuses to remove a
  plugin another installed plugin requires.
- **`widgets`** in a session type lists the widget kind ids its sessions have (`chat`, `files`,
  `widget:<slug>`). Only those exist in its sessions. A `widget:` entry must belong to this plugin or to a
  plugin in `requires`. Installing a plugin never adds its widgets to any session type that does not name them.
- **A plugin ships no command-line tool.** An extension plugin reaches the Mac through Work42's services
  (`services.calendar`, `audio`, `speech`, `diskRead`, `automation`, `permissions`) and offers agents MCP tools
  written in Swift (`source: extension` in `widgets/<id>/widget.yaml` `mcps`, or in `session_mcps` on a session type),
  or points them at a hosted server (`url:`, `https://` or `http://localhost`; no headers, no Swift and no Work42
  permissions; the agent signs in when it needs OAuth). A `command` or stdio MCP is refused. See the plugin-creator skill. On an
  iPad a widget runs its own plugin's tools on the paired Mac with `services.pluginTools`. The person is asked for
  what the plugin needs through Work42's permission pill, declared in `plugin.yaml` `permissions`.
- **Reaching the Mac: in this order.** Use (1) Work42's typed services (`services.calendar`, `audio`, `speech`,
  `diskRead`, `automation`, `files`, `storage`), then (2) web APIs called from Swift in the extension (`URLSession`), then
  (3) MCP tools. Use `services.shell` only as a last resort: a command runs as Work42, outside the plugin's sandbox, so it
  needs `run-commands` declared and allowed by the person (Work42's pill says it can reach everything Work42 can), and it
  ties the plugin to a tool being installed on the Mac.
- **Input devices and microphone activity (SDK 3.6.0)** need no permission: nothing to declare, no Work42 question and no
  macOS prompt, because macOS does not protect the input-device list or which apps use the microphone (only recording
  is protected). A plugin built with 3.6.0 is not loaded by a host on an older SDK; a host whose audio service does not implement
  these calls throws the 'host lacks' `WidgetServiceError`.
  `services.audio.inputDevices()` lists the connected input devices (`AudioInputDevice`: `uid`, `name`, `isDefault`,
  `transport`, `isConnected`), and `inputDeviceChanges()` yields that list now and again on every add, remove or default
  change. Pass a device's `uid` as `AudioRecordingRequest.microphoneDevice` to record from it.
  `services.microphoneActivity.microphoneActivity(bundleIds:)` reports the *other* apps recording from any input device: a
  `.snapshot` first, then `.started` and `.stopped` (`MicrophoneClient`: `bundleId`, `name`, `pid`, `isWork42`). `bundleIds`
  limits it to those apps, and Work42's own processes are left out unless named. Stop reading a stream and the host removes
  its listeners.

  ```swift
  let meeting = ["us.zoom.xos", "com.microsoft.teams2", "com.google.Chrome"]
  for try await event in services.microphoneActivity.microphoneActivity(bundleIds: meeting) {
      switch event {
      case .snapshot(let clients): if let first = clients.first { await offerToRecord(first.name) }
      case .started(let client): await offerToRecord(client.name)
      case .stopped: await stopIfNobodyIsLeft()
      }
  }
  ```

### What needs a permission (SDK 3.6.0)

Each service call's rule is written once, in the SDK (`ExtensionCallName.rule(payload:)`), and Work42 checks it in one
place before the call reaches any service, for widgets, background agents, hooks and tools alike. Work42 gates what
macOS protects, plus Run commands; every call not listed here is open. Declare each permission under `permissions` in
`plugin.yaml`; the first use asks the person (Work42's pill, then macOS when it has not allowed Work42 yet), and a refusal
throws `PluginPermissionError`. A stream (recording levels, a live transcript, calendar changes, a started command's
output) is checked again before each item: when the person turns the permission off in Settings, or macOS revokes it
from Work42, the stream ends with `PluginPermissionError.denied` and the work stops (a recording keeps the files written
so far; a command is stopped). This table is generated from the SDK's checked-in snapshot,
`Work42Extension/Tests/Work42ExtensionTests/Fixtures/call-rules.txt`.

| Call | Needs | Why |
| -- | -- | -- |
| `audio.startRecording` | `microphone` and/or `system-audio`, one per requested source | records the microphone and/or system audio |
| `speech.transcribe` | `speech-recognition`, plus `full-disk-access` for a file outside the session folder and the plugin's declared folders | speech recognition |
| `speech.liveTranscript` | `speech-recognition` | speech recognition of a running recording |
| `calendar.events`, `calendar.changes` | `calendars` | reads the person's calendars |
| `diskRead.stat`, `diskRead.list`, `diskRead.read` | `full-disk-access` | reads any path on the Mac |
| `automation.send` | `automation` for the request's `target` app | sends an Apple Event to that app |
| `shell.run`, `shell.start` | `run-commands` | runs a command as Work42, outside the plugin's sandbox |
| `tools.call` to the `work42-terminal` server | `run-commands` | its tools run commands as Work42; every other server is open |
| `audio.inputDevices`, `audio.inputDeviceChanges`, `microphoneActivity.watch` | nothing | macOS does not protect this information |
| `contacts.search`, `contacts.get`, `contacts.me`, `contacts.changes` (3.7.0) | `contacts` | reads the person's contacts |
| `reminders.lists`, `reminders.list`, `reminders.changes` (3.7.0) | `reminders` | reads the person's reminders |
| `reminders.add`, `reminders.update`, `reminders.complete` (3.7.0) | `reminders` | adds, edits or completes the person's reminders |
| `reminders.delete` (3.7.0) | `reminders` | deletes one of the person's reminders, which cannot be undone |
| `camera.capturePhoto`, `camera.scanCodes` (3.7.0) | `camera` | one still or a code scan, from a shown widget |
| `photos.accessLevel`, `photos.albums`, `photos.assets`, `photos.thumbnail`, `photos.export` (3.7.0) | `photos` | reads the photo library, without locations or faces |
| `location.current` (3.7.0) | `location` | the Mac's location, snapped to a city or neighbourhood grid |
| `bluetooth.state`, `bluetooth.scan` (3.7.0) | `bluetooth` | scans for nearby devices of named services |
| `mediaLibrary.playlists`, `mediaLibrary.tracks` (3.7.0) | `media-library` | reads the names in the music library |
| `notifications.post`, `notifications.responses` (3.7.0) | `notifications` | posts notifications under the plugin's name, reads taps on them |
| `folders.stat`, `folders.list`, `folders.read`, `folders.watch` (3.7.0) | `files-and-folders` for the declared target that contains the path | reads a folder the plugin declared |
| `folders.create` (3.7.0) | `files-and-folders` for a declared target with `access: write` or `read-write` | creates a file there |
| `screenCapture.windows`, `screenCapture.capture` (3.7.0) | `screen-recording` | lists windows, captures a still |
| `accessibility.focused`, `accessibility.tree`, `accessibility.focusChanges` (3.7.0) | `accessibility` | reads the focused app, window and selected text; never acts |
| `camera.devices`, `picker.pickPhotos`, `picker.pickFiles`, `screenCapture.pick`, `notifications.remove`, `notifications.pending`, `notifications.settings`, `presence.state`, `presence.changes` (3.7.0) | nothing | not protected by macOS, the person's own pick, or the plugin's own notifications |
| everything else (`files.*`, `storage.*`, `composer.*`, `browser.*`, `shell.stop`, `audio.stop`, `permissions.*`, ...) | nothing | the plugin's own session, widget and storage |

**The person's decisions.** The first gated call shows Work42's pill, "<Plugin> wants to <what>" with the `reason` from
`plugin.yaml`, and three answers: **Don't allow** (stored; later calls are refused without asking), **Allow once** (this
call only; the next one asks again) and **Always allow** (stored; no pill again). The pill shows even when macOS already
allows Work42, because a grant for one plugin never covers another. Then macOS is asked when it has not allowed Work42 yet:
Apple's own dialog for a prompted permission, or a second pill with **Open System Settings** for a manual one (Full Disk
Access, Accessibility, Input Monitoring, Screen Recording); the call waits until it is switched on, or fails naming the pane
on **Not now**. The person changes a decision later in Work42's Settings → Plugins → the plugin → Permissions: **Always
allow**, **Ask every time** or **Don't allow**. Decisions are kept per plugin, permission and target (the app for
`automation`, the folder for `files-and-folders`). A call from an iPad never asks: it runs only with Always allow and
macOS's grant on the paired Mac, and is otherwise refused with a message saying where to allow it.

**Reading where a permission stands.** `services.permissions.status(id:target:)` asks no one and returns `granted` (Always
allow and macOS allows Work42), `notAsked` (the next use asks), `denied`, `notDeclared` (not in `plugin.yaml`; it can never
be used) or `unsupported` (macOS cannot give it to an app like Work42 on this Mac; nobody is asked).
`request(id:target:)` asks as a first use would and returns the result. Any id of the registry can be declared, read and
requested, but only the calls in the table above use one. Since 3.7.0 every id has a service except `local-network` and
`input-monitoring`: no call needs those two (use `services.presence` for idle time). macOS has no way to read Local Network access: it shows its own dialog the first time Work42 reaches a device,
so for `local-network` Work42's decision is the whole answer.

In an extension (3.7.1), `services.permissions` carries only the four permissions of 3.3.0 (`microphone`,
`system-audio`, `speech-recognition`, `calendars`) over XPC: `status(id:target:)` and `request(id:target:)` for any
other id throw "host lacks permissions.status(id:)" (or `request(id:)`). The capability call itself is still checked and
refused as `notDeclared` or with a denied message, so an extension learns where another permission stands from the call
that needs it. A built-in widget on an iPad reads every id, with its target, from the paired Mac.

**Speech: a permission, and a model.** `speech-recognition` is the permission (Work42's decision and macOS's Speech
Recognition authorization). Whether the on-device speech model for the language is on the Mac is not a permission, and
nothing the person allows changes it: `services.speech` throws a `WidgetServiceError` whose message starts with
`speech model not installed: ` (Work42 has started the download; try again when it finishes) or `speech model not
available: ` (macOS has no model for that language, or the Mac cannot run one). Neither starts with
`PluginPermissionError.deniedPrefix` (`plugin permission denied: `), so do not show them as a refusal.

### Native services (3.7.0)

Work42 holds the Mac's privacy permissions and does the work; a plugin declares the permission and calls the service. Every
call goes through the gate above. A refusal of any permission reads back with `PluginPermissionRefusal(error)` (its `id`
and `kind`). A host without the service, and Work42 before 3.7.0, answers `WidgetServiceError.hostLacks`: catch it and
hide the feature.

#### Contacts (`services.contacts`)

For "who is this attendee or sender", recipient autocomplete, "email this person". Read-only and minimal: a call names the
`ContactField`s it shows (`name`, `organization`, `jobTitle`, `emails`, `phones`, `postalAddresses`, `birthday`; default
`[.name, .emails]`), and only those are read from Contacts and returned.

```yaml
permissions:
  - name: contacts
    reason: Shows who the people in your meetings are.
```
```swift
let page = try await services.contacts.search(ContactQuery(email: sender, fields: [.name, .organization]))
if let person = page.contacts.first { title = [person.givenName, person.familyName].compactMap { $0 }.joined(separator: " ") }
// Whole book, a page at a time (stable order). `page.limited` is for a share of the contacts, which macOS does not
// have (it is iOS's), so on the Mac it is false.
var cursor: String?
repeat {
    let page = try await services.contacts.search(ContactQuery(fields: [.name, .emails], cursor: cursor, limit: 100))
    index(page.contacts); cursor = page.nextCursor
} while cursor != nil
```
Limits: a query matches one of `text` (name), `email` or `phone` (none pages the whole book); 25 a page by default, at most
100; `contacts(ids:fields:)` takes at most 100 ids and leaves out the ones that are gone; at most 20 emails and 20 phones a
contact. `me(fields:)` is the person's own card (`isMe`). `contactChanges()` yields once per burst of changes (2 s) and
ends with the refusal when the permission is turned off. Never: notes, images, relations, social profiles, groups or
containers, any write. On an iPad `search`, `contacts` and `me` are answered by the Mac (Always allow only);
`contactChanges` is not, so poll.

#### Reminders (`services.reminders`)

For turning action items into reminders and showing today's. Reads lists and reminders, adds, edits, marks done or not
done, and deletes: what macOS's full Reminders access allows.

```yaml
permissions:
  - name: reminders
    reason: Turns the meeting's action items into reminders.
```
```swift
let added = try await services.reminders.add(ReminderDraft(title: "Send the notes", due: DateComponents(year: 2026, month: 12, day: 1, hour: 9)))
let today = try await services.reminders.reminders(ReminderQuery(completed: false, dueFrom: startOfDay, dueTo: endOfDay))
_ = try await services.reminders.complete(id: added.id, completed: true)
_ = try await services.reminders.update(id: added.id, ReminderUpdate(title: "Send the notes to Ada", clearDue: true))
```
Limits: pages sorted by due date (none last), 100 by default, at most 500; a due range leaves out reminders with no due
date. A title is 1…500 characters (trimmed), notes at most 2,000 (longer notes read back cut, with `notesTruncated`), a
priority 0 (none) or 1 (high) … 9 (low), a link `http`, `https`, `mailto` or `tel`. `listId` nil adds to the default list;
an unknown list or one the person cannot change is refused. In `ReminderUpdate` a nil field stays, `clearDue` removes the
due date, and an empty `notes` or `url` clears it. `add`, `update`, `complete` and `delete` carry a request id and never
run twice.

**`delete(id:)` is destructive and cannot be undone.** It removes exactly that reminder from Reminders, on every device the
list syncs to; there is no trash and no undo. An unknown id, or a reminder in a list the person cannot change, is refused
and nothing is deleted. It returns a `ReminderDeletion` (the id, list and title of what is gone), so the widget can tell
the person. Ask the person before deleting, and prefer `complete` when "done" is what they mean.

`reminderChanges()` yields once per burst of changes to reminders (calendar-only changes are left out). Never: alarms,
locations (geofences reveal places), attachments. On an iPad everything but `reminderChanges` is answered by the
Mac (Always allow only).

#### Media library (`services.mediaLibrary`)

Song and playlist names from the Music library, for a music widget. Playback control is `automation` to `com.apple.Music`.

```yaml
permissions:
  - name: media-library
    reason: Shows your playlists.
```
```swift
let playlists = try await services.mediaLibrary.playlists()
let page = try await services.mediaLibrary.tracks(MediaTrackQuery(text: "debussy", playlistId: playlists.first?.id, limit: 50))
```
Limits: at most 1,000 playlists (the person's own, by name); tracks by title (or in the playlist's order), 100 a page,
at most 500; `text` matches title, artist or album ignoring case and accents. Work42 reads the library at most once every
10 minutes, so a change can take that long to show. Never: file locations, play counts, ratings, skip counts or
last-played dates (listening behaviour), artwork, writes, what is playing. Mac only.

#### Context services: location, Bluetooth, accessibility, presence

Work42 holds the macOS permission and does the reading; a refusal of any of these ids reads back with
`PluginPermissionRefusal(error)` (`id`, `kind: .notDeclared | .denied`, `message`). A Work42 older than 3.7.0, or one without the
service, answers 'host lacks' (`WidgetServiceError.hostLacks`). None of them can be reached from an iPad.

**Location** (`services.location`, declare `location`). Where the Mac is, coarsely: a travel or weather widget's city and
time zone. Never the exact point.

```yaml
permissions:
  - name: location
    reason: Shows the weather where you are.
```
```swift
let fix = try await services.location.current(LocationRequest(precision: .city, includePlace: true))
title = fix.place?.locality ?? "Here"
zone = fix.place?.timeZone.flatMap(TimeZone.init(identifier:)) ?? .current
```
The answer is the centre of a fixed grid cell (`.city` about 5 km, `.neighbourhood` about 500 m), so repeated calls give the
same point and cannot be averaged back to the true one; `accuracyMeters` is at least the cell. Work42 reuses its fix for
`maxAgeSeconds` (default 600, at most 3,600) and takes a new one at most once a minute per plugin: a call that would need a
new fix sooner throws `WidgetServiceError.rateLimited` (`isRateLimited`), an answer from the cache is free.
`timeoutSeconds` is 1 to 30 (default 15). `place` (when `includePlace` is true) is the locality, country and time zone of the
snapped point (and, before macOS 26, the region and country code); a failed lookup leaves it nil. Never: the exact point, a
street or postcode, an updates stream, background tracking.

**Bluetooth** (`services.bluetooth`, declare `bluetooth`). "Is a device of this kind nearby": a heart-rate strap, a room
beacon, a device of the plugin's own vendor service.

```swift
let straps = try await services.bluetooth.scan(BluetoothScanRequest(serviceUUIDs: ["180D"], durationSeconds: 5))
heartRateNearby = straps.contains { $0.rssi > -70 }
```
A scan must name 1 to 8 service UUIDs (16-bit `180D`, 32-bit or 128-bit); there is no wildcard scan. It runs 1 to 10 s, one at
a time per plugin, and returns at most 50 peripherals, strongest first, each once (its strongest signal), naming only the
services you asked for. `id` is opaque and different for every plugin, so two plugins cannot match up their sightings.
`state()` is `poweredOn`, `poweredOff`, `unsupported` or `unauthorized` (it needs the permission too: reading it is what
shows macOS's Bluetooth dialog). Never: manufacturer or service data, connecting, GATT reads or writes, background scans.

**Accessibility** (`services.accessibility`, declare `accessibility`). "Explain, translate or reply to what I selected", and
which app and document the person is in.

```swift
let focus = try await services.accessibility.focused()
guard !focus.redacted, let text = focus.selectedText else { return }
try await services.composer.attach(sourceLabel: focus.appName ?? "Selection", excerpt: String(text.prefix(80)), body: text)
```
Read-only: Work42 never presses, types, sets a value or posts an event for a plugin. `focused()` gives the frontmost app,
its focused window's title and `file://` document, the focused element's role and title, and the selected text (at most
10,000 characters). A secure text field never gives a value or a selection. Password managers, Keychain Access, the login
window, SecurityAgent, the Passwords pane of System Settings and Work42's own windows answer `AXSnapshot(redacted: true)`
with nothing else. `focusedWindowTree(_:)` walks the frontmost window only, at most 8 levels and 500 nodes, with values
(at most 1,000 characters) only when `includeValues` is true; a redacted app throws. `focusChanges()` yields the current
snapshot, then one per change of app, window or focused element, at most one a second, never with `selectedText` (ask
`focused()` when you need it); turning the permission off ends it with the refusal. An app that does not answer within
0.5 s throws "the focused app did not answer Accessibility in time".

**Presence** (`services.presence`, nothing to declare). How long the person has been away and whether the screen is
locked: pause a recording when they walk away, hold a notification while the screen is locked.

```swift
for try await event in services.presence.changes(idleThresholdSeconds: 300) {
    if event.kind == PresenceEvent.becameIdle || event.kind == PresenceEvent.locked { await recorder.pause() }
    if event.kind == PresenceEvent.becameActive || event.kind == PresenceEvent.unlocked { await recorder.resume() }
}
```
`state()` gives `idleSeconds` (whole seconds, in 5 s steps), `isScreenLocked`, `isDisplayAsleep` and `isSessionActive` (false
while another user is switched in). `changes` starts with a `snapshot`, then `locked`, `unlocked`, `displaySlept`,
`displayWoke`, `becameIdle` (with the threshold, 60 s to 24 h) and `becameActive`, each once per change; a fast user switch
arrives as a new `snapshot`. Never: key, mouse or modifier state, or anything finer than 5 s.

#### Permissions with no service: local network and input monitoring

A plugin may declare these ids (a widget Work42 runs reads and requests them with `services.permissions`; an extension
cannot, see "Reading where a permission stands"), but no Work42 call uses either, and
`work42 plugin package` warns when one is declared.

- **`local-network`.** macOS has no API that reads Local Network access: it is learnt only by trying (a connection to a LAN
  address, or a Bonjour browse, which fails with `NWPath.UnsatisfiedReason.localNetworkDenied` once denied), and the first try
  shows macOS's dialog. A Work42 proxy that talked to LAN devices for a plugin would let any plugin send requests to the
  person's router, NAS and printers, far more than "reach devices on your network" says, and a browse-only service is no use
  without the connection. A plugin extension is sandboxed with `com.apple.security.network.client`, so it opens its own
  connections; macOS then asks for Local Network access itself the first time. Not verified yet: whether macOS attributes an
  extension's LAN access to the extension or to Work42 (WOR-903 spike, see the PR). Until then, talk to your own LAN service
  from the extension, and do not rely on Work42's `local-network` decision.
- **`input-monitoring`.** Input Monitoring lets a process read every key and mouse event; any service over it is a
  keylogger, so Work42 offers none. For "is the person at the Mac", use `services.presence`.

#### Files and folders (`services.folders`)

For a folder the person approved, at or under `~/Desktop`, `~/Documents` or `~/Downloads` (never `~` itself or `~/Library`):
a notes plugin reading `~/Documents/Notes`, mail42 saving an attachment to Downloads. Declare each folder as a target:

```yaml
permissions:
  - name: files-and-folders
    target: ~/Downloads
    access: write          # read (the default) | write (create new files only) | read-write
    reason: Saves the attachments you choose to Downloads.
```

`item(at:)`, `list(folder:cursor:limit:)`, `read(file:offset:length:)` and `watch(folder:)` need `access: read` or
`read-write`; `create(_:)` needs `write` or `read-write`. A `write` target is create-only: nothing already in it can be
listed, read or watched. Each call needs the permission for the most specific declared target that contains its path
(Work42's pill asks per target, then macOS asks Work42 for the folder once); a path no target covers is refused as not
declared. The shapes and limits are `diskRead`'s (`DiskEntry`, `DiskListing`, `DiskChunk`, `DiskReadLimits`).

```swift
// Save a file the plugin already has (in its session folder or a declared file_access folder) to Downloads.
let saved = try await services.folders.create(FolderCreateRequest(
    folder: "~/Downloads", name: "Invoice.pdf",
    source: .copy(path: "~/.work42/mail42/attachments/Invoice.pdf"), reveal: true))
// saved is ~/Downloads/Invoice.pdf, or ~/Downloads/Invoice (2).pdf when that name was taken.
```

What Work42 does and never does:
- Every path stays inside its target: each name is opened with `O_NOFOLLOW` from the target's folder, so a symbolic link in
  the target is described (`item`) but never followed, and `..` is refused.
- `create` never overwrites, renames, moves or deletes: it writes `.<uuid>.work42-partial` next to the final name, marks it
  `com.apple.quarantine` (so Gatekeeper checks an app or script before it runs), then renames it without replacing anything,
  to "name (2).ext" and so on on a clash. A failed write leaves nothing. The name loses `/`, `:`, control characters and a
  leading dot, and is cut to 255 bytes with its extension kept. `.data` carries at most 16 MiB (`FolderLimits.maxDataBytes`);
  `.copy` copies up to 2 GiB from the session folder or a declared `file_access` folder only. 30 creates a minute per plugin
  (`WidgetServiceError.rateLimited`).
- After every save Work42 shows "Saved Invoice.pdf to Downloads · Show in Finder" on the plugin's pill. The plugin cannot
  word or suppress it.
- `watch` sends the names that were added, removed or changed, at most once a second; it ends with the refusal when the
  person turns the permission off.
- From an iPad, a built-in widget can `item`, `list` and `read` (Always allow only, never asking); `create` and `watch` are
  Mac-only. A host without the service, or older than 3.7.0, answers 'host lacks' (`folders.create(_:)` and so on): keep
  your old path for that case (mail42 saves to its own attachments folder and reveals it).

#### Notifications (`services.notifications`)

Mac notifications from the plugin: "Meeting starts in 2 minutes · Join", "New mail from a VIP". Declare `notifications`.

```swift
let id = try await services.notifications.post(PluginNotificationRequest(
    id: "standup", title: "Meeting in 2 min", body: "Standup with the team",
    actions: [PluginNotificationAction(id: "join", title: "Join")], openSession: services.sessionId))
for try await tap in services.notifications.responses() where tap.notificationId == "standup" {
    if tap.actionId == "join" { await join() }
}
```

- The subtitle is always the plugin's name ("Work 42 · Mail42"); a plugin cannot set it, so it can never pose as Work42 or
  another plugin. Ids are the plugin's own: `remove(ids:)` and `pending()` never see another plugin's.
- A tap opens the session the plugin is in (`openSession` must be that session's id, or nil to bring Work42 forward); a
  notification never opens a URL. No time-sensitive or critical alerts, no badge.
- Title 1 to 120 characters, body up to 1,000, at most 2 buttons (titles up to 30), `deliverAt` at most 7 days ahead
  (`NotificationLimits`). 10 a minute and 100 a day per plugin; the same title and body within a minute is not posted again
  and answers the earlier id.
- `post` and `responses` need `notifications`; `remove`, `pending` and `settings` are open (the plugin's own data). A tap
  that launched Work42 waits for the plugin's first `responses()` listener. Not available from an iPad.

#### Apple Events: insertion locations, `whose` clauses, refused targets

`AppleEventValue` gains `.insertionLocation`, `.examined` ("it"), `.comparison` and `.logical`, with the helpers
`.property(_:of:)`, `.every(_:of:)` and `AppleEventObjectSpecifier.whose(_:in:_:)`. Work42 builds them as the Apple Event
Manager expects (`'insl'`, `'exmn'`, `'cmpd'`, `'logi'`; `every` is an index form with the absolute ordinal `'all '`). Take
the class and property codes from the target's scripting dictionary (`sdef /System/Applications/Mail.app`). A `switch` over
`AppleEventValue` outside the SDK needs `@unknown default`.

```swift
// "make new to recipient at end of to recipients of <message> with properties {address: …}" (codes from Mail's sdef)
let add = AppleEventRequest(target: "com.apple.mail", eventClass: "core", eventID: "crel", parameters: [
    AppleEventField("kocl", .type(toRecipient)),
    AppleEventField("insh", .insertionLocation(AppleEventInsertionLocation(object: .every(toRecipient, of: message),
                                                                           position: AppleEventInsertionLocation.end))),
    AppleEventField("prdt", .record([AppleEventField(address, .string("ada@example.com"))])),
])
// "messages of <mailbox> whose message id is <id>"
let find = AppleEventValue.object(.whose(messageClass, in: mailbox, .comparison(AppleEventComparison(
    op: AppleEventComparison.equals, lhs: .property(messageIdProperty, of: .examined), rhs: .string(messageId)))))
```

Some targets would get around every other permission, so `automation.send` refuses them before anything is asked, and
`work42 plugin package` refuses a `plugin.yaml` that declares one (`AppleEventLimits.refusedTargets`, compared
case-insensitively): System Events, Terminal, iTerm, Script Editor, Automator, Shortcuts, Finder, System Settings, Keychain
Access, Passwords, SecurityAgent, loginwindow, Xcode, and Work42 itself. Refused to every target: Standard Additions
(`'syso'`, including `do shell script`), the scripting component's events (`'ascr'`) and `do script` (`'misc'/'dosc'`,
`'core'/'dosc'`) (`AppleEventLimits.refusedEvents`). Reveal a file you saved with `folders.create(reveal: true)` instead of
driving Finder.

#### Camera, screen capture, photos and the picker (`services.camera`, `services.screenCapture`, `services.photos`, `services.picker`)

Stills only, from a widget shown on screen. A background agent's capture or picker call is refused with
`WidgetServiceError.needsShownWidget` (check `error.needsShownWidget`); `camera.devices()` works from either. After every
capture Work42 shows "<Plugin> used the camera" or "<Plugin> captured your screen" on the plugin's pill for 5 s (with Show in
Finder when it wrote a file); the plugin cannot word or hide it. Too many captures throw `WidgetServiceError.rateLimited`,
which says when to try again (`error.isRateLimited`). A refusal of the permission reads with `PluginPermissionRefusal(error)`.

**Prefer the picker.** `services.picker` needs no permission: the person picks, and Work42 copies the picks into
`directory` (relative to the session folder, or a `~/…` folder declared `read-write` under `file_access`) and returns the
copies. One picker at a time per plugin, never over a Work42 question; closing it returns `[]`.

```swift
let photos = try await services.picker.pickPhotos(limit: 3, directory: "attachments")   // [URL] in the session folder
let pdfs = try await services.picker.pickFiles(types: ["com.adobe.pdf"], limit: 1, directory: "attachments")
let shot = try await services.screenCapture.capture(ScreenCaptureRequest(target: .picker))  // the person picks the window
```

**Camera** (`camera`). `capturePhoto` takes one still (JPEG or HEIC, longer side `CameraLimits.defaultMaxDimension` 1280, at
most 2048), returned as bytes (at most 4 MiB) or written into `directory`. `scanCodes(device:timeoutSeconds:)` looks for QR
and bar codes for at most 15 s and returns only their text. Device ids differ per plugin. At most one capture or scan every
2 s and 60 an hour. Never video, a preview stream, background capture or Desk View. No camera connected throws "no camera is
connected" (one can be plugged in), not `unsupported`.

**Screen capture** (`screen-recording`, except the picker). `windows()` lists on-screen app windows (at most 200);
`capture(_:)` takes a still of `.window(id)`, `.display(id)` or `.picker` (JPEG or PNG, 1280 px by default, at most 1920;
bytes at most 8 MiB, or a file in `directory`). Work42's own windows and password managers (1Password, Bitwarden, Keychain
Access, Passwords, the login window) are never listed or captured, and a display still leaves them out. Closing the picker
throws `WidgetServiceError.captureCancelled` (`error.isCaptureCancelled`). At most one capture every 5 s and 60 an hour.
Never video or continuous capture; a plugin that wants text runs OCR on the image it was given.

**Photos** (`photos`). `accessLevel()` says whether the person shared the whole library or some of it. `albums()` lists the
person's own albums; `assets(_:)` pages metadata, newest first (50 by default, at most 200, `nextCursor`), with no location,
faces or camera data. `thumbnail(id:maxDimension:)` is a JPEG of at most 512 px and 256 KiB; `export(_:)` writes a re-encoded
JPEG (2048 px by default, at most 4096, at most 50 MB) with every metadata dictionary left out into `directory`, never over an
existing file. A photo only in iCloud is refused as "not on this Mac" (Work42 never downloads it silently; the picker does,
with the person's pick). No video export, no writes or deletes.

```yaml
permissions:
  - name: camera
    reason: Scans the QR code on a conference badge.
  - name: screen-recording
    reason: Attaches a still of the window you are talking about.
```

- **`## Prerequisites`** in a skill is for configuration, not installation: exact, checkable steps the agent can
  verify; the skill is composed into every session that uses the plugin.
- **Removal** deregisters first: the plugin's sessions become plain chat sessions (transcript, artifacts,
  storage and layout kept, minus the plugin's widgets), its widgets leave every session, and only then are its
  session types, workflows, widgets and skills deleted.

## Text: comments, dictation and shared highlights (SDK 3.9.0)

Show text with Work42 components: `Work42MarkdownDocument`, `MarkdownPreview`, `Work42MarkdownText`, `CodePanel`
(`CodePanel(title:code:commentKey:)` or `CodePanelCode`) and `BrowserSurface`. They get highlight-to-comment (the 42
capsule and its composer), the comment in the session's strip, dictation-to-comment and, where the widget is shared, the
others' highlights, identically in process and in an extension. Plain `Text` selection (`.textSelection(.enabled)`) and raw
web views (`WebSectionView`, your own `WKWebView`) get none of it.

- `Work42MarkdownText` and `CodePanel`'s code are selectable and commentable everywhere. Pass `commentKey:` (a stable,
  session-scoped key such as `"qa/report"`) to anchor comments to the selected lines and mark the lines that have one;
  without it a selection comments on the widget. Links in `Work42MarkdownText` stay clickable.
- Browser-based widgets share no highlights between people; their comments work as in the Browser.
- A personal widget's text shares no highlights either (what each person sees in it is their own).
- **In an extension** (WOR-939) every scene gets the session's comment store (mirrored with Work42's, so a mark appears at once
  and the card shows in the strip), the widget's `SessionServices`, a window of its own for dictation, its place and its widget,
  with no code in the plugin. Only a `.shared` widget shares highlights: a `.personal` or `.hosted` one shares none, whatever
  the host sends. If the extension stops while a comment is being dictated, Work42 adds it on the widget instead (it loses its
  line anchor, never its text); a restarted extension gets the session's comments back from Work42.

### What `work42 plugin build` warns about

`work42 plugin build` scans the Swift files under each `Sources` folder of the plugin (not `Tests`, not `.build`) and prints
`warning: <file>:<line>: …` with a `suggestion:` for each of these. A warning never fails the build. Comments and string
literals are skipped, so mentioning a type in either does not warn.

| Rule | Warns on | Use instead |
|------|----------|-------------|
| text selection | `.textSelection(.enabled)` | `Work42MarkdownText` for prose, `CodePanel` (or `CodePanelCode`) for code |
| web view | a `WKWebView` used directly | `BrowserSurface` for a page; `Work42MarkdownDocument` or `MarkdownPreview` for a Markdown document |
| web section | `WebSectionView` or `CachedWebSectionView` used directly | `BrowserSurface` |
| text view | `NSTextView` or `UITextView` | `Work42MarkdownText` or `CodePanel`. A file that sets `isEditable = true` is an editor, and its text views do not warn |
| network.client | an extension that shows a web view but is not signed with `com.apple.security.network.client` | keep the entitlement in the extension template's `Extension/Extension.entitlements` (the SDK's template has it) |

A plain label that is selectable only so it can be copied (a fixed setup message with a command in it) may keep
`.textSelection(.enabled)`. Say why in a code comment next to it; the warning stays.

### Web views in an extension (WOR-937)

- **network.client, or the page stays blank.** A web view inside a plugin extension needs the
  `com.apple.security.network.client` entitlement, even for a page it loads with `loadHTMLString`. Without it the web view
  stays at `about:blank`. Every surface that builds a web view in the extension counts: `MarkdownPreview`,
  `Work42MarkdownDocument`, your own `WKWebView`, and `BrowserSurface` when the host does not draw the browser for it. The
  SDK's extension template sets the entitlement. The network.client rule above warns when the extension's entitlements lack
  it (today it counts every `BrowserSurface`, host-drawn or not).
- **Never poll a web view with `evaluateJavaScript`.** Calls a few milliseconds apart (2 ms in the WOR-937 spike) take down
  the extension's web content, and with it the extension process and every scene it shows. Have the page report what changed
  (a script message handler) instead of reading it on a timer. When you push into a page, coalesce the pushes: at most one
  every 50 ms, and the latest value wins. Work42Extension paces its own pushes into a scene this way.

## In an extension, as in process (SDK 3.9.0)

Comments, dictation, shared highlights, a browser's selection labels and same-page links, and per-person intents behave in
an extension exactly as in process. The plugin writes the same code; the SDK carries each of them across the boundary.

- **Text.** The rule above: show text with Work42 components and every scene gets comments, dictation and (in a `.shared`
  widget) shared highlights.
- **Browsers.** A `BrowserSurface(…, selectionResolver:)` labels comments with the plugin's resolver, and
  `isSamePage(_:as:)` keeps the widget's own links in its tab (see "Browser-based widgets"). Browsers share no highlights.
- **Per-person intents.** `forAudience`, `allowingAgents()`, `perViewer(title:isEnabled:isConfirmed:)` and `onConfirmedTap`
  work as in process (`Collaboration.md`, "Who may press an intent"): each viewer sees their own title, enabled and
  confirmed state; a press runs with `services.actor` set to whoever pressed, and the per-person storage and tool calls it
  makes are theirs. The extension checks the audience again before it runs a press, including a confirmed tap.
- **Rebuild to get it.** All of this lives in the runtime linked into the extension. A plugin built with 3.8.0 keeps working on
  a 3.9.0 Work42 as it did before; it needs a rebuild with 3.9.0 for comments and dictation in its scenes, the resolver's
  labels, same-page links and per-person intents (until then: the page title as a label, links in a new tab, one button state
  for everyone). A 3.9.0 plugin is refused by an older Work42.

## Browser-based widgets (SDK 3.8.0)

A widget that shows web pages conforms to `Work42HostBrowserWidget`, places a `BrowserSurface` in its own SwiftUI, and
drives its tabs with `services.browser`. The code is the same in process and in an extension.

### The standard

- **Work42 owns and draws the web view.** In process the surface builds its web view in Work42's process, as always. In an
  extension the plugin never builds one: its `BrowserSurface` is an empty spot in the widget's scene, and Work42 stacks the
  widget instance's own browser over the scene at exactly that frame. Agents, the iPad mirror and snapshots therefore reach
  an extension widget's browser exactly as an in-process one's.
- **Standalone tabs per widget instance.** Each widget instance (one widget in one session) has its own tabs. They are
  never shared with Work42's Browser widget, with another widget, or with the same widget in another session.
- **One login, shared with the Browser widget.** Widget browsers use the `"browser"` data store
  (`HostBrowserDeclaration.sharedDataStoreKey`, the default `dataStoreKey`): signed in to a site in the Browser widget means
  signed in in every widget browser, and the reverse. Use the same key in the `BrowserSurfaceSpec`.
- **Artifacts are the exception.** Work42 draws artifact surfaces itself, in their own isolated store; they are not plugin
  code and do not share this login.
- **Nothing over the browser (the "over" layout, WOR-932).** Work42's browser is stacked above the widget's scene, so SwiftUI
  drawn over the `BrowserSurface` (a `ZStack` overlay, an in-scene banner or toast) is hidden under it. Put notices, attach
  bars, footers and side columns around the surface, or present them as a popover, sheet or confirmation dialog: those
  are separate windows and show above the browser. Everything around the spot stays the widget's and stays interactive.

```swift
final class IssueWidget: Work42HostBrowserWidget {
    static var hostBrowser: HostBrowserDeclaration { HostBrowserDeclaration() }      // spot "main", the "browser" login
    private var services: SessionServices?
    private var pageURL: URL?                                                          // read from session storage

    func activate(services: SessionServices) {
        self.services = services
        Task { pageURL = await IssueStore.url(services.storage) }
    }

    var browserSurface: BrowserSurfaceDeclaration? {
        guard let pageURL else { return nil }                                          // no page yet: say so around it
        return BrowserSurfaceDeclaration(spec: BrowserSurfaceSpec(url: pageURL, dataStoreKey: "browser", title: "Issue"),
                                         cacheKey: "main")
    }

    func makeView(services: SessionServices) -> AnyView {
        AnyView(VStack(spacing: 0) {
            AttachBar(services: services)                                              // above the browser, never over it
            if let surface = browserSurface {
                BrowserSurface(spec: surface.spec, cacheKey: surface.cacheKey, services: services)
            } else {
                Text("No page yet").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        })
    }
}
```

### How it works

- **The declaration is static.** `Work42HostBrowserWidget.hostBrowser` is read from the widget's type
  (`ExtensionWidgetDescription.hostBrowser` in the handshake), so Work42 knows the widget is browser-backed before any
  session exists or any URL is known. `spotIDs` lists the `cacheKey` of every `BrowserSurface` the widget places (`"main"`
  for one surface); `dataStoreKey` is the login store (default `"browser"`).
- **Activation per session.** For each session that shows the widget, Work42 sends `extension.activate` (widget and session
  in the envelope, `{worktreePath}` as payload; reply `{}`): the extension makes that session's instance and runs
  `activate(services:)` with that session's services. `extension.resolveStartURL` with a session is answered by that
  session's instance, so the page may come from session data. `extension.releaseSession` deactivates the session's instances
  and drops their spots, without touching other sessions.
- **The spot.** Work42 attaches the scene with `hostBrowser: true` in `scene.attach`. Every `BrowserSurface` in the scene then
  resolves its URL (a provider runs in the extension, with the opening indicator and the error card as in process), and
  becomes a transparent spot that sends `scene.browserSpot` on the scene's connection whenever its frame changes:
  `{spotId, surface?, frame?, spec?}`, with `frame` in the scene's points (top-left origin; nil when the spot left the view)
  and `spec` the page (`url`, `selector`, `dataStoreKey`, `title`, `icon`, `cacheKey`). The scene replays the last report of
  each spot when it is attached again. It never builds a `WKWebView`.
- **Tabs.** `services.browser` reaches the widget instance's own browser in Work42 (scoped by widget and session), so
  `setTabs`, `selectTab`, `updateTab`, `tabs` and `events` act on the browser on screen.
- **Selection labels and same-page links (3.9.0).** They behave as in process, with no change to the widget. A
  `BrowserSurface(…, selectionResolver:)` spot reports `hasSelectionResolver: true`. Work42 then asks
  `extension.resolveSelection` for a comment's label, and the resolver runs in the extension with its own `services`. A
  link the widget claims asks `extension.isSamePage`, which runs the widget's `isSamePage(_:as:)`. Work42 waits up to 10 s
  for a label and up to 300 ms for a link. After that, or when the extension fails or is older than 3.9.0, it uses the
  page-title label and opens the link in a new tab.
- **Older hosts and widgets.** A host older than 3.8.0 never sends `hostBrowser`, so a 3.8.0 extension's surfaces keep
  building their own web view there (and such a host does not load a 3.8.0 plugin anyway). A widget that only conforms to
  `Work42BrowserBacked` (3.1.0–3.7.x) keeps `isBrowserBacked`: Work42 draws its browser when its session-less
  `browserSurface` is set, as before.
- **Scenes activate one at a time.** ExtensionKit gives a scene's view and its connection no shared id, so the extension
  pairs them in arrival order. Work42 activates one scene per extension process at a time and configures the next only
  after the previous `scene.attach` replied; from 3.8.0 that reply comes once the scene's view has met its connection.
  Two scenes activated at once are logged (and stop debug builds) instead of silently crossing.

## Pill content (SDK 4.0.0)

Return content from `makePillView(services:)` and use `WidgetPillMetadata(title:icon:)`
for its display metadata. The host owns the glass surface and measures the content;
extension scenes send their measured size over the scene channel. Keep the content
layout, but remove `preferredSize`, `initialSize`, `birthSize` and
`.reportsPillAccessorySize()` when migrating from SDK 3.x. Rebuild the plugin with
SDK 4.0.0 so its stamped `sdk_version` matches the host’s major version.
