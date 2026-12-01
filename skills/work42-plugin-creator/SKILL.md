---
name: work42-plugin-creator
description: Create, fork, modify, build, test, install, update, troubleshoot, or publish Work42 plugins using the public Work42 SDK and the `work42 plugin` CLI. Use for plugin manifests, widgets, session types, workflows, skills, MCP declarations, intents, hooks, Git-based customization, local signing, and release packaging. Do not use a GUI customization flow or require a marketplace account.
---

# Work42 plugin creator

Build plugins as ordinary Git repositories. Use whatever Git-provider tools are already available to clone, fork, create repositories, push branches, tag releases, or publish assets. Keep Work42-specific work in the public manifest and CLI; never invent a marketplace account or a GUI “Customize a Copy” flow.

## Choose the path

- New plugin: run `work42 plugin new <slug> [--path <directory>]`.
- Existing local plugin: inspect the repository before changing its identity or contributions.
- Remote customization: fork or clone with the available provider tooling, preserve the upstream remote, then install the fork explicitly.
- Installed plugin: use `work42 plugin list --json` to recover provenance. Tags and commits are pinned; branches can report manual updates.

Read [references/manifest-and-layout.md](references/manifest-and-layout.md) before creating or changing `plugin.yaml`. Read [references/contributions.md](references/contributions.md) only for the contribution types involved. For Git/release work, read [references/git-and-releases.md](references/git-and-releases.md). For failures, read [references/troubleshooting.md](references/troubleshooting.md).

## Authoring workflow

1. Confirm the installed tools and compatibility contract:

   ```bash
   work42 sdk
   work42 plugin --help
   ```

2. Create or acquire the repository. For a new plugin:

   ```bash
   work42 plugin new my-plugin --path ./my-plugin
   cd ./my-plugin
   git init
   ```

   `plugin new` writes an extension plugin, the only kind Work42 installs. `assets/plugin-template/` is a legacy in-process example kept for its widget code; Work42 refuses to install it as it is, so use it to read widget code and start new plugins with `plugin new`.

3. Add only the contribution folders needed. Keep cross-references self-contained: a plugin session type may refer only to workflows, skills, MCPs, and intents in the same bundle. Two things cross the bundle boundary on purpose: a session type's `widgets` list may name another plugin's widgets, and then the manifest must say `requires: [that-plugin]`. If the plugin needs a command-line tool or configuration, its skill says so in a `## Prerequisites` section (see `references/contributions.md`).

4. Validate before building:

   ```bash
   work42 plugin inspect . --json
   ```

5. Build and test against the SDK embedded in the installed Work42 app:

   ```bash
   work42 plugin build .
   work42 plugin test .
   ```

   If Work42 is not in its standard application location, pass `--app /path/to/Work42.app`. Local native code uses the first usable Apple Development or Developer ID identity and otherwise falls back to ad-hoc signing.

6. Install only after validation succeeds:

   ```bash
   work42 plugin install .
   # or
   work42 plugin install https://github.com/OWNER/REPOSITORY.git --ref main
   # a plugin kept in a subfolder of a larger (tool) repository:
   work42 plugin install https://github.com/OWNER/TOOL.git --path work42-plugin
   ```

   A built package also installs from an https link: `work42 plugin install https://example.com/my-plugin-1.0.0.zip` (Settings → Plugins → Install from URL). Only extension plugins (`runtime: extension`) install; a `runtime: inprocess` plugin is refused from every source, and one already installed keeps loading with a "Deprecated runtime" badge. A first-party id from a link must be signed by Work42's team and notarized. `work42 plugin deactivate <name>` stops an extension plugin without removing it and `work42 plugin activate <name>` starts it again.

   Install fails, naming the plugin, when anything listed in `requires` is not installed yet; install that first. Nothing is installed automatically, and Work42 itself ships with no plugins. A new plugin's widgets are in the catalog but on no session type's widget list until the plugin's own session types (or the user, in Session Lab) name them.

   Installing the same plugin identity replaces its package-owned definitions. Work42 preserves existing sessions, storage, artifacts, transcripts, recordings, and files.

7. Inspect update state and apply updates explicitly:

   ```bash
   work42 plugin list --outdated
   work42 plugin update my-plugin
   ```

   Never enable automatic plugin updates. To move a pinned tag or commit, run `plugin install` again with the new `--ref`.

8. Before removal, tell the user what will happen: the plugin is deregistered first, then deleted. Its sessions become plain chat sessions (keeping transcript, artifacts, storage and their own layout minus the plugin's widgets); its widgets leave every session; its session types, workflows, widgets and skills are deleted. Removal is refused while another installed plugin `requires` it.

   ```bash
   work42 plugin remove my-plugin
   ```

9. A plugin ships no command-line tool and no setup skill that installs one. What a CLI used to do is done by Work42 services the extension calls (`services.calendar`, `audio`, `speech`, `diskRead`, `automation`, `permissions`, and `pluginTools` on an iPad) and by MCP tools written in Swift in the extension (see "MCPs" in contributions). The person is asked for what the plugin needs through Work42's permission pill, never through a skill. A skill is for teaching an agent how to use the plugin's tools; if something needs configuration, say so in the skill's `## Prerequisites`, with steps the agent can check.

## Browser-based widgets

A widget that shows web pages in tabs uses three things and nothing else: `Work42HostBrowserWidget` (SDK 3.8.0) to say so on its type, a `BrowserSurface` placed in its own SwiftUI, and `services.browser` for its tabs. `assets/plugin-template/widgets/example-browser/` is a complete example; copy it.

**The standard (3.8.0).** Work42 owns and draws every widget browser, in process and in an extension alike:

- **Standalone tabs per widget instance.** Each widget, in each session, has its own tabs, never shared with Work42's Browser widget, another widget or another session.
- **One login.** Widget browsers use the `"browser"` data store, the Browser widget's: signed in there means signed in in every widget, and the reverse. Use `dataStoreKey: "browser"` (`HostBrowserDeclaration.sharedDataStoreKey`) unless the site must stay isolated.
- **Work42 draws the web view.** In an extension the plugin never builds one: its `BrowserSurface` is an empty spot, and Work42 stacks the instance's browser over it at exactly that frame. So agents, the iPad mirror and snapshots see it as they see an in-process one. Artifacts are the one exception: Work42 draws them in their own isolated store.
- **Nothing over the browser.** SwiftUI drawn over the `BrowserSurface` (a `ZStack` overlay, a banner, a toast) is hidden under Work42's browser. Put notices, attach bars and footers around it (above, below, beside), or present them as a popover, sheet or confirmation dialog (separate windows, drawn above it).

```swift
final class MyBrowserWidget: Work42HostBrowserWidget {
    static var hostBrowser: HostBrowserDeclaration { HostBrowserDeclaration() }   // spot "main", the "browser" login
    // ... id, title, icon, linkIntents; activate(services:) keeps services ...
    var browserSurface: BrowserSurfaceDeclaration? {                               // nil while the session has no page yet
        guard let url = pageURL else { return nil }                                // e.g. read from session storage
        return BrowserSurfaceDeclaration(spec: BrowserSurfaceSpec(url: url, dataStoreKey: "browser", title: "My page"),
                                         cacheKey: "main")
    }
    func makeView(services: SessionServices) -> AnyView {
        AnyView(VStack(spacing: 0) {
            NoticeBar()                                                            // the widget's own SwiftUI, around the browser
            if let surface = browserSurface {
                BrowserSurface(spec: surface.spec, cacheKey: surface.cacheKey, services: services)
            } else {
                Text("No page yet")
            }
        })
    }
}

try await services.browser.setTabs([BrowserTab(url: url, title: "Page")])   // show these tabs
try await services.browser.selectTab(tab.id)                                // bring one to the front
for await event in services.browser.events { /* .newTabRequested (+), .tabClosed(id) (x) */ }
```

`hostBrowser` is read from the type, so Work42 knows the widget is browser-backed before any session exists; it activates the widget for each session that shows it (`activate(services:)` runs with that session's services), so the page may come from session storage. `spotIDs` lists the `cacheKey` of every `BrowserSurface` the widget places (`"main"` for one). `services.browser` is already scoped to this widget in this session; it takes no widget id, and a widget cannot reach another widget's tabs. Switch over `BrowserEvent` with `@unknown default`, because a later 3.x release may add events. `work42 plugin build` stamps `sdk_version`; `Work42HostBrowserWidget` needs 3.8.0, `services.browser` 3.1.0. A widget that only conforms to `Work42BrowserBacked` (3.1.0–3.7.x) keeps working: Work42 draws its browser when its session-less `browserSurface` is set.

**Do not use `configure:` or `BrowserWidgetModel`** (and not `BrowserSurface.model(forKey:)`): they are deprecated and compile with a warning that names the replacement call. **Do not build a `WKWebView`** (or `WebSectionView`) yourself in a widget: in an extension it would have its own empty login and be invisible to agents and the iPad.

## Text, comments and per-person intents (SDK 3.9.0)

**Show text with Work42 components:** `Work42MarkdownDocument`, `MarkdownPreview`, `Work42MarkdownText`, `CodePanel` (`CodePanel(title:code:commentKey:)` or `CodePanelCode`) and `BrowserSurface`. They get highlight-to-comment, the comment in the session's strip, dictation-to-comment and, in a `.shared` widget, the others' highlights, in process and in an extension alike, with no code in the plugin. Pass `commentKey:` (a stable, session-scoped key such as `"qa/report"`) to anchor comments to lines. **Do not** show text the person may comment on with plain `Text` + `.textSelection(.enabled)`, a `WebSectionView` or your own `WKWebView`: they get none of it. Browsers share no highlights; their comments work as in the Browser.

In an extension, everything behaves as in process: comments and dictation, a `BrowserSurface(…, selectionResolver:)`'s labels, `isSamePage(_:as:)` keeping links in the widget's tab, and per-person intents (`forAudience`, `allowingAgents()`, `perViewer(…)`, `onConfirmedTap`, with `services.actor` set to whoever pressed; see `Documentation/Collaboration.md`). These need the plugin built with 3.9.0: a plugin built with 3.8.0 keeps working but shows the page title as a browser label, opens links in a new tab and one button state for everyone until it is rebuilt.

## Guardrails

- Keep `manifest_version: 2` and semantic plugin and SDK versions. There is no `sdk_abi`; do not write one.
- Do not copy private Work42 app types into a plugin. Import `Work42PluginKit` and supported `Work42UI` APIs only.
- Write new plugins with `runtime: extension` (the default of `work42 plugin new`); Work42 no longer installs in-process plugins. An extension runs in its own sandboxed process and reaches only what `plugin.yaml` declares (`file_access`, `app_groups`, `permissions`). Privacy permissions are held by Work42, which asks macOS the first time the plugin needs one; handle `PluginPermissionError`. Declare every permission in `plugin.yaml` `permissions` with a `reason` (and a `target` for the per-target ones, `automation` and `files-and-folders`): the ids are `microphone`, `system-audio`, `speech-recognition`, `calendars`, `reminders`, `contacts`, `photos`, `camera`, `location`, `bluetooth`, `local-network`, `media-library`, `notifications`, `files-and-folders`, `automation`, `full-disk-access`, `accessibility`, `input-monitoring`, `screen-recording` and `run-commands`. `services.permissions.status(id:target:)` / `request(id:target:)` (SDK 3.5.0) read or ask for any of them in a widget Work42 runs itself (an undeclared one reads `notDeclared`, one macOS cannot grant to an app reads `unsupported`), but an extension's `services.permissions` (3.7.1) carries only `microphone`, `system-audio`, `speech-recognition` and `calendars`: any other id throws 'host lacks'. In an extension, call the capability you need and handle its refusal instead.
- Reach the Mac in this order: Work42's typed services (`services.calendar`, `audio`, `speech`, `diskRead`, `automation`, `files`, `storage`), then web APIs called from Swift in the extension, then MCP tools. Use `services.shell` only as a last resort: it needs `run-commands`, runs as Work42 outside the plugin's sandbox (so the person's pill warns it can reach everything Work42 can), and depends on a tool installed on the Mac.
- Since SDK 3.6.0 Work42 checks each call's permission once, from the rule the SDK writes for it (`ExtensionCallName.rule(payload:)`; table in `Documentation/AuthoringPlugins.md`, "What needs a permission"): recording needs `microphone`/`system-audio` per source, transcription `speech-recognition`, calendars `calendars`, `diskRead` `full-disk-access`, `automation.send` `automation` for its target, `shell.run`/`shell.start` and `work42-terminal` tools `run-commands`. `services.audio.inputDevices()`, `inputDeviceChanges()` and `services.microphoneActivity` need no permission (macOS does not protect them): do not declare `microphone` just for them. A stream stops with `PluginPermissionError.denied` when its permission is revoked; handle it like any other error.
- Context services (SDK 3.7.0, Mac only, not from an iPad): `services.location` (`location`: `current(LocationRequest(precision: .city, includePlace: true))`, a grid-snapped point, at most one new fix a minute, never the exact point or a stream), `services.bluetooth` (`bluetooth`: `state()`, `scan(BluetoothScanRequest(serviceUUIDs:durationSeconds:))` naming 1 to 8 services, no connecting), `services.accessibility` (`accessibility`, read-only: `focused()`, `focusedWindowTree(_:)`, `focusChanges()`; password apps answer `redacted`) and `services.presence` (nothing to declare: `state()` and `changes(idleThresholdSeconds:)` for idle time, screen lock and display sleep). Use presence, never `input-monitoring`, for "is the person at the Mac".
- Every other call is open (`files` in the session folder, `storage`, `composer`, `browser`, `pill`, `permissions`, ...). The registry ids with no service (`local-network`, `input-monitoring`) can be declared, but nothing uses them: do not document or call a service for them, because none exists.
- People data (SDK 3.7.0; declare the permission, handle `WidgetServiceError.hostLacks` on an older Work42 and `PluginPermissionRefusal` on a refusal): `services.contacts` (`contacts`: `search(ContactQuery(email:fields:))`, `contacts(ids:fields:)`, `me(fields:)`, `contactChanges()`; ask only for the `ContactField`s you show, pages of at most 100, no notes or writes), `services.reminders` (`reminders`: `lists()`, `reminders(ReminderQuery)`, `add(ReminderDraft)`, `update(id:_:)`, `complete(id:completed:)`, `delete(id:)`, `reminderChanges()`; changes never run twice; `delete` is destructive and cannot be undone, so ask the person first and prefer `complete` when they mean "done") and `services.mediaLibrary` (`media-library`: `playlists()`, `tracks(MediaTrackQuery)`; names only, Mac only). On an iPad contacts and reminders work with Always allow on the Mac; their change streams do not, so poll.
- Files, notifications and Apple Events (SDK 3.7.0). `services.folders` reads, or only saves into, a folder declared as a `files-and-folders` target (`target: ~/Documents/Notes`, `access: read` | `write` | `read-write`); `write` is create-only and cannot list what is there. Save to Downloads like this: declare `- name: files-and-folders` / `target: ~/Downloads` / `access: write` / `reason: Saves the attachments you choose to Downloads.`, then `try await services.folders.create(FolderCreateRequest(folder: "~/Downloads", name: fileName, source: .copy(path: fileInYourSessionOrFileAccessFolder), reveal: true))`; Work42 never overwrites (it picks "name (2).ext"), quarantines the file and shows "Saved … to Downloads · Show in Finder" itself; on 'host lacks' keep your own folder. `services.notifications.post(PluginNotificationRequest(title:body:actions:openSession:))` needs `notifications`; Work42 labels it with the plugin's name, and taps come back on `responses()`. Never declare `input-monitoring` (no service uses it) and never target System Events, Terminal, Finder, Shortcuts, Script Editor, System Settings or Keychain Access with `automation`: Work42 refuses them and `plugin.yaml` validation rejects them. Mail recipients on a new draft are an Apple Event example: `core/crel` with `kocl = .type(<to recipient>)`, `insh = .insertionLocation(.init(object: .every(<to recipient>, of: message), position: AppleEventInsertionLocation.end))` and the address in `prdt`, with the codes taken from `sdef /System/Applications/Mail.app`.
- Capture (SDK 3.7.0, `Documentation/AuthoringPlugins.md` "Camera, screen capture, photos and the picker"): prefer `services.picker.pickPhotos` / `pickFiles` (no permission; the person picks, Work42 copies the picks into the session folder) over declaring `photos` or `files-and-folders`, and `services.screenCapture.capture(ScreenCaptureRequest(target: .picker))` (no permission) over `.window(id)` / `.display(id)` (`screen-recording`). `services.camera.capturePhoto` and `scanCodes` need `camera`; `camera.devices()` needs nothing. All of them are stills only and run only from the widget's view or an intent the person triggered: a background agent's call throws `needsShownWidget`. Handle `error.isRateLimited` (wait the seconds it names), `error.isCaptureCancelled` (the person closed the picker) and a picker returning `[]`. Never loop captures; Work42 shows the person each one.
- The person decides per plugin. The first gated call shows Work42's pill with the declared `reason`: **Don't allow** (stored), **Allow once** (this call only) or **Always allow** (stored), then macOS's own dialog, or System Settings for a manual permission. They change it later in Settings → Plugins → the plugin → Permissions (**Always allow**, **Ask every time**, **Don't allow**). Write the `reason` for that pill: one sentence on what the plugin does with it. `status` returns `granted` only for Always allow plus macOS's grant; `notAsked` means the next use asks. An iPad call never asks: it needs Always allow on the Mac.
- A missing on-device speech model is not a permission. `services.speech` throws a `WidgetServiceError` starting `speech model not installed: ` (Work42 started the download; tell the person to try again later) or `speech model not available: ` (no model for that language or Mac). Do not present either as a refusal or ask for `speech-recognition` again.
- Treat an in-process (legacy) plugin's native code as full local access. Do not claim granular sandbox permissions for it.
- Do not change plugin identity accidentally when customizing a fork. Same identity means replacement; a new identity installs separately.
- Do not delete user/session storage during update or removal.
- Do not retain or promise rollback packages; replacement is transactional, but only the active version remains after success.
