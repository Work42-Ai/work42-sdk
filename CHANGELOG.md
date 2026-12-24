# Changelog

## 4.7.2 (unreleased)

No public API change (`scripts/api-baseline.sh check` passes against 4.7.1 and against the frozen 4.7.2 baseline). The artifact kit stylesheet and the live theme push, inside `Work42UI` (work42-sdk#118).

- **One shared kit stylesheet.** `kit/w42-kit-full.css` is now the stylesheet of every artifact page, so it covers the kit's whole vocabulary: `kit/w42-safelist.css` lists, with Tailwind's `@source inline`, the spacing, sizing, type, layout, border, effect and transform scales, the semantic colours on every colour property with opacity steps, and the variants artifacts use (146 KB to about 870 KB, served from loopback). `scripts/build-kit.sh` also writes `kit/w42-kit-classes.txt`, every class the sheet defines, which the host's `artifact_set` checks classes against (a class outside it is refused, so the agent writes an inline `style`). Rebuild with the Tailwind 4.3.3 CLI after changing the safelist, the theme or the recipes. `CanvasTemplate.kitHead` and `composeKit` keep their `hasKitCSS` parameter (the host passes `false`: there is no per-artifact `kit.css` any more).
- **A theme change no longer leaves an open artifact in the wrong mode.** `.work42ThemeDidChange` is posted before the app's appearance settles, so the live push, which resolved "the current appearance" and wrote it as inline custom properties on `<html>`, could pin the page to the previous mode until the widget was reopened. A kit page now takes both palettes (`window.__w42.theme.applyModes(light, dark)`, written as rules in `<style id="w42-live-theme">` after the baked tokens), so its own `.dark` class picks one; nothing is left on `<html style>`; the push is idempotent in the page, so the host keeps no state that can go stale across a reload; a light/dark flip re-renders mermaid from the page's own listener. A pre-kit page still gets the flat `apply(tokens)`; a page with neither is reloaded. `CanvasTheme.currentColorTokens()` is unchanged.
- **Version: 4.7.2** (no public declaration added, changed or removed: patch bump, RELEASING.md). `Work42SDKCompatibility.version` is set; `Fixtures/compat/4.7.2` is frozen from the app built on this SDK, and the app's root `SDK_VERSION` follows in the app's release PR. Both changes are in the host (the artifact page and its theme push), so no plugin needs a rebuild for them.

## 4.7.1 (unreleased)

No public API change (`scripts/api-baseline.sh check` passes against 4.7.0 and against the frozen 4.7.1 baseline). A fix inside `Work42UI`'s conversation view (WOR-1082).

- **"Loading earlier…" no longer gets stuck in a conversation.** A page of older messages is now loaded whenever the top of the list is on screen and older items are held back, not only on an upward scroll, so a short page (one that does not fill the view) no longer leaves "Loading earlier…" on screen with nothing left to trigger the next page. The indicator is the Loader42 mark and is in the view tree only while a page is on its way. `ConversationLoadingEarlierTests` covers short pages and page-after-page loading.
- **Version: 4.7.1** (no public declaration added, changed or removed: patch bump, RELEASING.md). `Work42SDKCompatibility.version` is set; `Fixtures/compat/4.7.1` is frozen from the app built on this SDK, and the app's root `SDK_VERSION` follows in the app's release PR. The change is in the host's conversation view, so no plugin needs a rebuild for it.

## 4.7.0 (unreleased)

Additions only (new public API listed below; nothing removed or changed; `scripts/api-baseline.sh check` passes against 4.6.0 and against the frozen 4.7.0 baseline). One public stored property became computed (`WebSectionLiveView.webView`, below), which the API digester accepts. The new declarations are called from the app package, so they are public and this is a minor release. A released page comes back, and Reload works on it (0.0.50 field report, WOR-1082): switch to another app while a page is shown, come back, and the tile was an empty document with a Reload that did nothing; only closing and reopening the tab helped. Released pages are also really freed, and a silent orb stops drawing (WOR-1082, 0.0.50 field data).

- **A torn-down page's WKWebView is deallocated, not only forgotten.** 0.0.50 on the Air: 35 of 38 hidden pages were `released_retained` (the reaper gave them up, the cache forgot them, `teardown()` ran) and each web view, with its WebContent process, lived on for up to 77 minutes. `leaks --traceTree` on a real-window test names the holders: SwiftUI keeps the values of the views it last rendered (`CachedWebSectionView.live`, the modifiers around it) for as long as their host has not rendered again, and a host that is not in a window never does; each value held the `WebSectionLiveView`, which held the web view in a stored `let`, and the mounted `CachedWebViewContainer` held it too. `teardown()` now blanks the page, takes the web view out of every container that mounts it and drops both strong references (`WebSectionLiveView.webView` is computed: the page's web view while it lives, one shared inert web view afterwards; the container's reference is optional). `BrowserSurfaceRetentionTests` mounts the real `BrowserSurface` (hidden tab with the chrome owned by the host, tile hidden by AppKit, window ordered out, hosting view kept out of its window) and asserts the web view is deallocated.
- **`VoiceOrb` rests after 30 s of quiet listening** (`OrbRestClock`, internal). Listening in a silent room the ribbons redrew at 60 Hz for as long as voice mode lived (the largest part of the Air's 50% main thread while the person was away 31 minutes with the microphone live). After 30 s in which the voice's overall level never reached 0.04 the timeline stops and the orb keeps its last frame; a 4 Hz watcher reads the level feed and the orb draws again the moment the level rises or the phase changes. Speaking, thinking and a person talking never rest.
- **Root cause.** 0.0.50 really frees a hidden page, but the Mac's Browser tile (`BrowserActiveTab`) took its page from `LiveWidgetBackends`, which is not observable: when the reaper released the page no `body` ran again, so the container kept showing the freed web view (an empty document) and `onAppear` never ran again to re-wire it. The model's `drivenLiveView` / `peekLiveView` held the old page weakly, so Reload (header, shortcut, `liveView(drivenBy:)`) built a NEW page nothing mounted, and the tile stayed empty. `BrowserSurface` was not affected on its own (its cache is observable), but its hidden-tab state was the "New Tab" placeholder and its chrome closures held the page weakly.
- **`WebSectionRemountPolicy` (public).** The one place that decides when a page that is shown again is kept, rebuilt or reloaded. One number, `inactivityThreshold` (`UserDefaults` key `work42.pageRemountInactivitySeconds`, **default 0**, `thresholdOverride` for tests and Remote Config), read at decision time. 0 means no waiting beyond the release grace; above 0 the reaper keeps a hidden page until it was unseen for that long and a page that still exists is not reloaded for being shown. A page that no longer exists is always rebuilt. `WebViewIdleReaper` reads it when it asks whether a page may go. Documented in `app/docs/web-section.md`.
- **`WebSectionRemountGovernor` (public).** Bounded automatic retries: a burst of shown-again signals is one attempt (300 ms), then backoff of 2 s, 4 s, 8 s, three attempts in a row at most, then the error state with its working Reload. A page that fails to load never rebuilds in a loop; the person's Reload starts the count again.
- **`BrowserWidgetModel.reloadPage()`, `stopPage()`, `goBackInPage()`, `goForwardInPage()`, `loadInPage(_:)` (public).** The chrome's actions go through the model's driver, which rebuilds a released page at the tab's address, so none is a no-op on a released page. Hosts' headers, shortcuts and the extension surface call these instead of `liveView(drivenBy:)?.…`.
- **`BrowserWorkspace.pageEpoch`, `isReleased(_:url:)`, `drivenLive(for:by:)`, `pageHidden(_:)`, `pageShownAgain(_:)` (public).** A rebuilt page bumps `pageEpoch` so the tile shows the page that exists now. `pageShownAgain` is the automatic remount: call it when the app comes to the front, the window is uncovered, the tab is selected or the tile mounted.
- **`ReleasedPagePlaceholder` (public).** What a shown tile draws while its page is gone, which is only the brief loading state (the remount starts the moment the tile is shown) or the failure state after the bounded retries: the tab's title and address, a Reload button, and a probe that reports when the tile is on screen again. A hidden released tile draws nothing. The chrome (address bar, tabs, Back, Forward, Reload) stays visible and usable.
- **`BrowserSurface`** shows that placeholder for a hidden or released tab that has an address (it showed "New Tab"), wires its drivers by tab key so they need no page, and on app activation reloads a failed page / rebuilds a missing one within the governor's bounds.
- **`WebSectionLiveView.reload()` is never a no-op** on a page that has not committed anything: it loads the address the page was built for.
- **Not done:** the page's back/forward history is not restored after a release (`interactionState` was not captured); a rebuilt page starts at the tab's last address with an empty history.
- **Version: 4.7.0** (any added public declaration is a minor bump, RELEASING.md). `Work42SDKCompatibility.version` is set; `Fixtures/compat/4.7.0` is frozen from the app built on this SDK, and the app's root `SDK_VERSION` follows in the app's release PR.

## 4.6.0 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 4.5.3). Idle wake-ups, and hidden pages that were still alive in 0.0.49 (WOR-1082).

- **`ExtensionHostServer.widgetIsShown`, `widgetShownChanged(widgetId:sessionId:)` and `parkLimit` (public).** A `browser.tabs` or `browser.events` subscription for a widget that is not shown is not served: its reply is held back, with no timer and no polling, until `widgetShownChanged` says the widget is shown, the extension cancels the stream, or the connection ends. A plugin that re-opens those streams for a widget nobody has open no longer costs the app wake-ups all day. A background agent's call, and a host that never sets `widgetIsShown`, are served at once. At most `parkLimit` (16) subscriptions of one kind wait per widget; past it the oldest is refused with an error. `parkedStreamCount` is `@_spi(Telemetry)`.
- **The page-release fixes written up under 4.5.3 below (the three bullets on `WebViewIdleReaper`, `requestMediaPlaybackState` and hold reasons) ship in this release, not in 4.5.3**, which was tagged before they merged. They are host-side changes in `Work42UI` and `Work42PluginKit` with no public API change.

## 4.5.3 (unreleased)

No public API change (`@_spi(Telemetry)` additions only). Fixes a hot loop in the extension's state pusher that came in with 4.5.0 (WOR-1082, reported by HomeServices of America: hsoa42's extension at 230-260% CPU, Work42App at about 130%, `intents` read 74,000 to 155,000 times per 2 s with no writes).

- **A plugin extension no longer spins reading its widgets' `intents` and agents' `headerLabels`.** `ExtensionStatePusher.run` waits on a wake stream and a per-pass timer task. 4.5.0 made the stream one for the loop's life (4.4.1 made a new one each pass), and the timer task still called `wake.yield()` after `timer.cancel()`: a cancelled `Task.sleep` returns at once and `try?` swallowed the cancellation. After the first change that woke the loop before its timer fired, the cancelled timer's wake sat in the shared buffer, the next pass returned from its wait at once and cancelled its own timer, which left another wake, and so on for ever: one read of every closure per task hop (about 75,000 a second) with nothing written. The timer no longer wakes a loop it was cancelled for.
- **The pusher can no longer be driven faster than 20 reads a second.** Two reads are at least 50 ms apart, a change inside the gap is read when it ends (a burst of 500 writes is one read and one push), and a pusher whose reads keep coming back-to-back with the same state (a getter that writes what it reads, or any wake nothing explains) is slowed to one read a second after 100 of them, until the state changes. The trip is counted (`ExtensionPusherTelemetry.counters.trips`, `.reads`) and logged once a minute per pusher (`com.work42.extension`, category `state-pusher`, with the session, widget and plugin bundle).
- Measured on 4.5.2 with a widget whose intents rebuild closures from an `@Observable` and one write at start: 151,908 reads of `intents` in 2 s with no writes; after: at most a few (two a second, the tick). A change still reaches the host within 250 ms (measured, slowest of five).
- A plugin must be rebuilt with 4.5.3 to get the fix: the pusher runs in the plugin's own extension process.
- **A page `WebViewIdleReaper` gave up was still alive (WOR-1082, 0.0.49: 0 `page_release` in 13 samples, ten hidden pages at 120 to 554 s).** The reaper tore the page down and blanked it, but the surface's views kept the `WebSectionLiveView`, and so its WKWebView and its WebContent process: the in-body chrome row's closures, the `onAppear` / `onChange` closures and the page's `popupHandler` (which captured the whole view struct) held it strongly, and `BrowserWidgetModel.bind` used Combine KVO publishers, which retain the page. They are weak now, and `teardown()` clears the handlers a host hung on the page. Telemetry counts a page as released when its web view deallocates, which is why none were counted. A real `BrowserSurface` in a window, hidden by a tab switch: WKWebView alive after 15 s before, gone at 10.8 s after.
- **The release question can no longer hang.** `requestMediaPlaybackState` had no time limit; a busy page that never answered stopped the registry's release pump for good. It is asked for 3 s, then counts as "no answer" like the unsaved-input script.
- **Telemetry names every hidden page's reason, never `none`.** `Work42WebView.holdReasonProvider` codes: `not_registered`, `released_retained` (given up, web view still referenced), `no_owner`, `adopted`, `demand_<kinds>`, `driven_<driver>`, `veto_<reason>`, `not_loaded`, `grace_<N>s`, `asleep_kept`, `attached_hidden`. No public API change.

## 4.5.2 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 4.5.1). Hidden pages were still not released in 0.0.47: no `page_release` in 76 minutes, 12 to 18 pages at 450 to 800 MB each, a new page every 5 to 11 minutes (WOR-1082).

- **A plugin that resubscribes the moment a stream finishes is slowed, not just capped (WOR-1082).** 0.0.48 telemetry showed 124,645 cap hits in 3.5 minutes (about 700 a second, 1.5 million in 20 idle minutes) behind the cap of 16: each eviction finished the oldest stream, whose reader resubscribed at once. Once a widget holds its cap of one stream kind (or opens 32 in a second), Work42 now holds back the reply to each new subscribe by 100 ms, 200, 400 ... up to 5 s (reset after 30 s without a hit), spaces the held opens a delay apart, and answers with a clear error (`too many subscriptions from this widget ...`, with a suggestion) once 8 already wait. The reader of a held open is parked, so the loop stops using CPU in both processes. `ExtensionChannel.subscribe` applies the same backoff before it sends anything, and sends nothing for a reader that stopped while it waited; that part only helps plugins built with this runtime, the host's hold helps every plugin. Measured with 20 retry loops against a cap of 4: 2,371 opens and 2,377 subscribe requests a second before, 0.5 opens and 2.5 requests a second after; host main-thread CPU 0.73 of a core before, 0.0004 after. A widget that holds fewer streams than the cap is never slowed. `@_spi(Telemetry)` only (`SubscriptionThrottle`, `subscriptionThrottle`, `floodReports()`, `ExtensionChannel.subscribeThrottle`), so the public API is unchanged.
- **The release policy: a shown page is always kept, a page nothing shows goes after 10 seconds.** `WebViewIdleReaper.defaultReleaseGrace` (10 s, the one number; `work42.pageReleaseGraceSeconds` tunes it per Mac) counts from when the last window stopped showing the page, not from when it was built. A call, camera or microphone, media, unsaved typed input (the narrow veto) and a drive lease (an agent or device acting on it) still keep it. Only the page (the web view and its process) is released: the extension host, its state, its widget instances and the state pusher are never touched, and a released page is built again when the widget is shown, loading at once.
- **A hidden tab never builds a page.** `BrowserSurface` and the Browser widget read `widgetIsVisible`: hidden, they only look at the page there is. `WebSectionLiveStore.existingLiveView(cacheKey:)` (default: none) and `BrowserWorkspace.existingLive(for:url:)` are the look that never builds.
- **A hidden page says why it is kept.** The hold code now reads `grace` (waiting out the release grace), `no_owner` (no cache can give it up) or `adopted` (a popup), where it was empty; 0.0.48 showed hidden `widget:` pages 11 to 18 minutes old with no reason.
- **A released page is no longer built and loaded again at once.** The reaper gave a page up, which changed the cache; the surface's `body` (which builds a page whenever the cache has none) ran again and made a new one, and the new page's held first load started as soon as its web view had a window, even a covered, minimised or sleeping one, or a tab mounted at zero opacity. So every five minutes a released page came back, loaded, and went hidden again. The held load now starts only while the page is on screen (a container in a window that shows, and a front tab), when it comes on screen; a driver (agent, device) still loads it detached.
- **A page that never loaded is not given up.** It holds no process and no memory, and its held load is the address to come back to; tearing it down only fed the loop above. `BrowserSurfaceCache` and `DefaultWebSectionLiveStore` keep it.
- **A given-up page frees its content at once.** `teardown()` loads an empty document, so a page something still holds (a mounted container, a modifier) no longer keeps 450 to 800 MB.
- **`BrowserSurface` follows a rebuilt page.** The model re-binds to the new web view, so back, forward and find do not stay on the page that went.
- **Who drives a page.** `WebViewIdleReaper.touch(_:by:)` and `driven(_:by:rebuild:)`, `BrowserWidgetModel.drivenLiveView` / `liveView(drivenBy:)` and `BrowserSurfaceCache.drivenLiveView(forKey:building:by:)` take a driver name (`agent`, `device`, `stream`, `user`, `surface`). It is cut to `[a-z0-9_]`, 16 characters, kept with the page, and shows in `heldReasons()` (`driver`, `drivenSecondsAgo`) and in the hold code (`driven_agent`).

## 4.5.1 (unreleased)

No public API change. Fixes a regression in 4.5.0 (WOR-1082, found in 0.0.47: widgets stopped answering, then worked again).

- **A stream a plugin creates and drops, or stops reading, can no longer leave a subscription on Work42.** 0.0.47 telemetry showed an extension host making about 234 subscriptions a second with no widget open (a `BrowserEvent` stream, a `BrowserTabsState` stream, two `AsyncStream<Data>` and a dozen task stacks each, 50 GB in the extension and 75 GB in the app after an hour). `services.browser.tabs` and `.events` are computed properties, and each evaluation subscribed on the host at once. The proxies now subscribe when the stream is first read (`tabs`, `events`, `files.watch`, `collaboration.cursors`, host streams, calendar changes, the comments and collaboration watches), so a stream made and dropped costs nothing. A stream whose reader stops before its subscription reached Work42 sent `stream.cancel` ahead of it, so Work42 opened a stream nobody would ever cancel: the host now remembers such a cancel and refuses the subscription, and the extension says it again once the subscription is answered (for a host that does not remember). Behaviour to know: items a stream would have buffered between its creation and its first read are no longer buffered; `tabs` starts with the current state, so only a `browser.events` item in that gap is affected. Tested against the old code: a reader cancelled while its subscription is in flight left the host's browser subscription alive for ever; a stream created and dropped subscribed.
- **The host caps what one widget may hold.** At most 16 live subscriptions per widget and stream kind (`browser.tabs`, `browser.events`, `files.watch`, `streams.subscribe`, `collaboration.cursors`); the oldest is finished to make room, so a plugin that loops stays bounded. The host counts opens, reads that stopped, subscriptions cancelled before they opened and cap hits per widget and kind, with the opens per second over the last 10 s, and reports a cap hit once a minute per widget and kind (`@_spi(Telemetry)`, so the public API is unchanged).
- **Losing the extension no longer cancels every stream on the main actor.** `ExtensionHostServer.stopStreams()` cancelled each stream task in one pass on the main actor; with hundreds of thousands of leaked tasks that was a multi-second UI stall. More than 256 are cancelled in batches off the main actor.

- **An extension's state pusher no longer waits for its timer to see a change.** 4.5.0 kept one armed observation per widget instance, but a read made while one was armed was not tracked, so objects first read then (intents rebuilt from state nobody observes) had no registration, and a change to them reached the host only on the next timer wake, 1 s or whatever an intent's `livePeriodicTick` says, instead of at once. A read whose result differs from the previous one is now tracked again, so registrations grow with changes, never with time. Tested: 3,000 changes made while the loop was busy, and between its read and its re-arm, are all observed with no timer; a change to an object first read after the arm wakes the loop; wake latency is 0.07 ms against 0.05 ms for the 4.4.1 loop.

## 4.5.0 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 4.4.1). Hidden pages were still alive 11 to 14 minutes after being hidden in the 0.0.46 telemetry (WOR-1082).

- **The unsaved-input veto no longer fires on every web app.** It counted a `<select>` showing its first option, a checkbox or select outside a form, and any editable block with text (a Confluence title, a Jira description) as unsaved, so those pages could never be given up. Only typed text, a chosen file, a changed select or box inside a form, and editable content that has the focus count now.
- **A page that never answers is given up.** A busy page that did not answer the question within 3 s was kept and asked again every `idleLimit`, for ever; after 3 unanswered questions in a row it goes.
- **`BrowserWidgetModel.peekLiveView`.** Reads the current tab's page without driving it. `activeLiveView` counts as use, rebuilds a page the reaper gave up and starts its load, so a header's `webStatus` read in a SwiftUI `body` kept pages alive and reloaded released ones. Hosts read status through `peekLiveView`.
- **`WebViewIdleReaper.heldReasons()` and `setLabel(_:for:)`.** Why each tracked page is alive (visible, demand holders, drive lease, veto, not yet idle) for telemetry; read-only.
- **`WebPageInfo.pageId` / `holdReason` and `Work42WebView.holdReasonProvider`** (WOR-1082, merged from the telemetry branch). The shared reaper now sets the provider, so the page list says why a page is kept (`unsaved_input`, `call`, `media`, `no_answer`, `held`, `driven`).
- **An extension's state pusher no longer leaks observation registrations.** `ExtensionStatePusher.run` registered an `Observation` on every pass of its loop, and a timer wakes the loop every second; a registration is removed only when it fires, so one registration and one `AsyncStream` leaked per second per widget instance and background agent (104,698 of each after 30 hours in an extension host). It keeps one stream and one armed registration (`ArmedObservation`) and re-registers only after it fired. State is still pushed on change and on the heartbeat.

## 4.4.1 (unreleased)

No public API change (`scripts/api-baseline.sh check` passes against 4.4.0). Behaviour of the web page reaper, so hidden pages are let go.

- **A page counts as attached only while it is on screen (WOR-1153).** `WebViewIdleReaper` took a page as attached whenever a container held it in a window, even when the host kept its tab mounted at zero opacity (`Work42View`), or the window was covered, minimised or hidden. Hidden Jira and GitHub pages, and the WebKit process behind each, then lived for hours. A page is attached now only while a container is in a window that shows (not occluded, not hidden) and the host says its tab is visible (`widgetIsVisible`); a host that says nothing counts as visible.
- **Plugin browser pages are pages of the demand registry (WOR-1153).** `BrowserSurface` gives each tab's page the same key a Browser tab's page has (`page/<session>/<tab>`), so whoever looks at the tab (this Mac, an iPad, an agent acting on it) holds it, and it is given up five minutes after the last holder lets go and rebuilt at its address when someone looks again. A surface with no session scope has no key and keeps the reaper's own clock.
- **The reaper's own clock asks before it gives a page up (WOR-1153).** It now asks `canBeGivenUp()`, as the registry's path does: no call, no media playing, no text typed and not sent.

## 4.4.0 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 4.3.0).

- **A page two Browser tabs share is never given up while it is shown (WOR-1145).** `WebViewIdleReaper` moves a page's registration and its window hold to the new key when the cache hands the page to another tab, and a page that loses its key goes back to the reaper's own clock. Before, the second tab's page could be reaped from under the person after five minutes.
- `Work42WebView.livePages()` and `WebPageInfo` (WOR-1147): the live web pages as a host and nothing else of their address, the WebKit process that renders each, whether it is on screen and the widget that owns it. For memory telemetry; a page with no persistent data store reports `private`, and a page with no host `local`.

## 4.3.0 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 4.2.0).

- **One demand foundation (WOR-1131).** Work42 keeps a resource (a web page, a folder's watches, a language server, an extension's caches) awake only while something uses it, and lets it go after a grace period.
  - `DemandRegistry`, `ResourceKey`, `Consumer`, `Demand`, `ResourceState` and `ManualDemandClock` (Work42UI): resources register with a grace period, a `wake`, a `sleep` and an optional `canSleep` veto; anything that uses one holds a `Demand` on it, optionally as a lease that is renewed.
  - `WebViewIdleReaper` decides from the registry: a page nobody holds is given up after five minutes and rebuilt at the same address when it is wanted again. `BrowserWorkspace` no longer keeps its pages alive on its own.
  - `extension.trim` and `extension.restore` (Work42Extension): Work42 asks an extension to release its heavy resources while nothing uses them, and to bring them back. The handshake says `resourceDemandV1` when the extension answers them, and Work42 never sends them otherwise. `Work42WidgetResourceDemand` is the protocol a widget conforms to (`trimResources()`, `restoreResources()`); a widget that does not conform is never asked, and the extension is never stopped for being idle.
  - `SharedSelectionTextSurface` reads its text only when there is something to share, and its poll is coalescible.

- `WidgetStorageService.changes(namespace:)` (WOR-1023): the namespace as `list(namespace:)` answers it now, then again after each change, for as long as the stream is iterated. A widget that draws from storage other devices write reads it instead of asking again and again. The default finishes at once, so a host or a test double that cannot tell when storage changes needs no change; Work42 on a Mac reads the namespace again every second, and on another device the widget's own storage stream carries it.

- `ExtensionPayload.SessionContext.refresh` (WOR-1111): sent with `extension.activate` for a widget that is already activated in a session and has no page yet. The runtime runs the widget's `activate(services:)` again, so a widget that reads the session's data while it activates (the Linear documents) reads it again after the host has attached the session's services or the data was stored. Absent from older hosts, which leave an activated widget alone.

## 4.2.0 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 4.1.1).

- **The glass 42 (WOR-1089).** Every 42 in the SDK is drawn as glass, the look of the app icon: a tinted body that is clearer through the middle, a gloss over the upper half, a specular rim lit from the top-left and a faint cool edge (`Glass42Style.standard`). Plugins get it by rebuilding; nothing in a plugin changes.
  - `Loader42` (and so `LoadingIndicator`, `ThinkingIndicator` and `LoadingGate`) paints the glass under the same pencil masks: the motion, timing and easing are unchanged, the unpainted circuit is a faint glass silhouette, and `.mono` tints the same glass.
  - `VoiceOrb`'s thinking 42 is not glass: it is the ribbons' own surface (a soft glow, a see-through body at solidity 0.6 and a thin bright edge line) and sits inside the ball: it bends toward the rim, casts a soft shadow, catches the orb's bottom light, tilts slowly and splits red and blue at its edges. The listening and speaking waves are drawn exactly as before.
  - The artifact kit's loader (the current kit and the frozen legacy kit) draws the same glass; each loader on a page gets its own ids.
  - New public API: `Mark42` (the still glass 42, with an optional mono `tint`), `Mark42Geometry` (the one source of the 42's outlines), `Glass42Style` (the look and its tints) and `Mark42Renderer` (draw the mark, or one glyph, into a `GraphicsContext`).
  - `Work42CommentCapsule` draws `Mark42`; the `work42-mark42.png` resource is gone (nothing in the public API read it).
- `VoiceOrb`'s thinking 42: the brand colour is a solid, crisp fill painted and erased the way the spinner paints it, with no glow, and the closed 42's strings have no glow either; a string's glow comes in as it becomes a ribbon again. Plugins that draw `VoiceOrb` get the new look. (Superseded by the glass 42 above.)

## 4.1.0 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 4.0.1).

- `EnvironmentValues.activityShowsMark` and `View.activityShowsMark(_:)` (WOR-1080): whether a chat's live activity line draws the 42 mark. `true` (the default) is the chat as it was; a host sets it to `false` while voice mode's orb is on screen, and the line keeps its sentence and its seconds.
- `VoiceOrb` (WOR-1070): the orb listens by pitch (the band response approved in `VoiceOrbLab`), eases in and out with an exponential follow instead of jumping, and draws in three blurred layers instead of about 26. While thinking it is the brand's 42 made of its own waves: the colour loops as soft translucent light, the 42 floats, and the strings let go back into the waves. No API change; plugins that draw `VoiceOrb` get the new look.
- The web view cache gives back a hidden page's WebKit process after two minutes without it being shown or driven (`WebViewIdleReaper`), and rebuilds it at the same URL on demand (WOR-1075).

## 4.0.1 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 4.0.0).

- `conversationLatestTurnContext`: on a send, the messages before the new one stay in view above it, up to a share of the view.
- A send and a finished reply scroll a `ConversationView` only when the reader is at the bottom; a reader who scrolled away keeps their place and gets the Latest pill.

## 4.0.0 (unreleased)

- Removed: pill sizing API (initialSize, birthSize, reportsPillAccessorySize, WidgetPillMetadata.preferredSize); the pill measures content itself.
- Removed `PillAccessoryContentSizeKey`; content measurement is owned by the host. `PillAccessory` retains its content and interaction requirements.
- `WidgetPillMetadata` contains only title and icon. Extension pill scenes report `scene.contentSize` (width and height in points) on first layout and changes of at least 0.5 pt over their own scene channel. The host waits for that measurement before birthing the card.
- Breaking release: rebuild all native plugins with SDK 4.0.0. Remove size arguments and size-report modifiers; retain the content layout. SDK 3.x plugins are not accepted by a 4.x host. The version probe is now 4.

## 3.9.0 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 3.8.0), and an additive wire (frozen in
`Fixtures/compat/3.9.0/extension`). Extension widgets reach parity with in-process ones for inline comments,
highlight-to-comment, dictation, shared highlights, a browser's selection labels and same-page links, and per-person intents
(WOR-936). Plugins change no code; they get it by rebuilding with 3.9.0. A plugin built with 3.8.0 runs unchanged, and a 3.9.0
plugin is refused at load by an older host.

- **Every Dictate/Comment surface publishes its selection (WOR-1004, AC65).** The seam is the only publisher on iPadOS too. New
  public API: `EnvironmentValues.dictateComment` (the host's microphone; the iPad host's own key moves here), `View.textCommentsOnFile(_:)`
  (a file the text surfaces below comment on), `Work42SelectableProse.commentOverride(_:)`; `@_spi(Work42Host)`:
  `TextCommentSeam.makeCommentOverride` and `TextCommentOverride` (a surface's own comment: a file's lines, a chat reply),
  `TextCommentSeam.editMenuActions()` / `dictateSelection()` (iPadOS: "Dictate Work42" and "Comment Work42" on the seam's selection,
  and the Pencil squeeze through `Work42SelectionDictation`), `share(text:polls:)`. A live selection is published again when the
  environment's store changes (voice mode's turn store).
- **`View.voiceOrbThemeAccent(_:)` (WOR-1009).** The orb's ribbons and glass surface take the theme colour from the host when it
  has resolved it (a window that draws another Mac's theme resolves it in that Mac's scope); without it they read
  `DT.systemAccent` as before.
- **`View.voiceOrbPaused(_:)`, `View.voiceOrbLevelFeed(_:)` and `VoiceOrbLevelFeed` (WOR-1010).** The orb's cost, with the same look:
  the ribbons render off the main thread, a host can feed the voice's levels once a frame instead of through observed state,
  say when the orb is out of sight (nothing animates), and the glass's surface stops redrawing once its tint has settled.
- **One comment-target decision (WOR-793).** `CommentTargetResolver.resolve(editableFieldFocused:appIsActive:registry:)` and
  `CommentTarget` (selection, whole widget, text field, none) move from the app into Work42UI, platform-neutral: the Mac passes
  `NSApp.isActive`, the iPad passes `true`. Mac dictation, iPad dictation and voice mode all call it.
- **One text seam (WOR-938).** Every SDK text surface reaches the comment store, dictation, shared highlights and its widget
  through `TextCommentSeam` (`@_spi(Work42Host)`; `Documentation/TextCommentSeam.md`). New public API: `Work42MarkdownText(_:theme:commentKey:)`,
  `CodePanel(title:…, code:, commentKey:, …)`, `CodePanelCode(_:commentKey:)`; for the host, `WidgetCommentContext` and
  `EnvironmentValues.widgetCommentContext`, `PendingCommentsMirroring` (`PendingCommentsStore.mirror`, `applyMirror(_:)`),
  `AnnotationForwarding` (`AnnotationRegistry.forwarder`) and the presenter's `presentComposer`/`presentViewer(…, windowID:)`.
- **Comments, dictation and shared highlights across the boundary (WOR-939).** Extension calls `comments.watch`, `append`,
  `remove`, `update`, `clear`, `presentSelection`, `clearSelection`, `collab.report` and `collab.watch` (rule open), answered by
  `ExtensionHostServer.comments` and `.collaboration`; the host call `extension.commitSelection`
  (`ExtensionHostLink.commitSelection`, bounded by `commitSelectionTimeout`, 10 s); `scene.attach`'s `SessionContext` gains
  `place` and `commentContext`.
- **Per-person intents out of process (WOR-940).** The handshake describes each intent's `audience`, `agentsAllowed`,
  `hasConfirmedTap` and `perViewer`; the host call `extension.viewers` and `widget.state`'s `ExtensionIntentState.viewers`
  give each viewer their own button; `extension.performIntent` carries `actor`, `confirmedTap` and a one-time `invocation`
  token that every call made during the press carries, and `ExtensionHostServer.runAs` runs those calls as the person who
  pressed. Work42PluginKit: `WidgetIntentSpec.hasPerViewerState`.
- **Selection resolver and same-page links (WOR-941).** `BrowserSpot.hasSelectionResolver`; the host calls
  `extension.resolveSelection` and `extension.isSamePage` (`ExtensionHostLink.resolveSelection`, `isSamePage`,
  `selectionResolver(spotId:…)`); `HostBrowserSpotReporter.selectionResolver`. `BrowserSurface` is still 760 bytes.
- **A used-up highlight goes on the Mac too (WOR-984).** `.work42ClearTextSelection` is now observed by the Mac's selectable text
  (`Work42SelectableProse`): its selection collapses, so the pill and the published highlight go with it, in the window the note
  names. No API change.
- **Voice orb ribbons follow frequency bands (WOR-985).** New `VoiceBands` (twelve log-spaced bands, 90 Hz to 7 kHz, from audio;
  `ingest(_:at:)`, `levels(at:)`, `Tuning`, `reset()`), and `VoiceOrb(phase:levels:agent:size:)` / `VoiceOrbView(phase:levels:…)`:
  ribbon 1 follows the lowest band, ribbon 12 the highest. The `level:` initialisers stay and fill the twelve levels equally.
- **A highlight knows its tile (WOR-1014).** New `CommentableSelection.tile` (and `tile:` in its initialiser, default nil): the
  id of the tile the selection is in (`file:<path>`, `<kind>:<id>`), filled by `TextCommentSeam` from the surface's shared place.
  Voice mode glows that tile, not the widget's kind.
- **The "Latest" pill can step back (WOR-987).** New environment value `EnvironmentValues.chatJumpToLatestDimmed` (default
  `false`): `ConversationView`'s jump-to-latest pill fades to 30% and takes no clicks while it is true.
- **Frozen.** `Fixtures/compat/3.9.0/extension` records the request and the reply of every new call, the items of both new
  streams, and the changed payloads (the intent description fields, a call carrying `invocation`, `widget.state` with
  `viewers`, a spot with `hasSelectionResolver`, `scene.attach` with `place` and `commentContext`). `FrozenWireTests` also checks
  this release against the one before it in both directions: each new host call answered "not supported" by an older
  extension falls back, and each new extension call answered "not supported" by an older host fails at once, naming the call.
- **Docs.** `AuthoringPlugins.md` ("Text" and "In an extension, as in process"), `PublicAPI.md`, `Collaboration.md` and the
  work42-plugin-creator skill state the rule: show text with Work42 components, and comments, the resolver, `isSamePage` and
  per-person intents behave in an extension as in process.

### Behaviour changes

- **`CodePanel` and `Work42MarkdownText` are selectable and commentable, in process too.** `Work42MarkdownText(...)` renders as
  selectable prose (a drag selects across paragraphs, ⌘C copies) with the 42 capsule, dictation and shared highlights; its code
  blocks are commentable `CodePanel`s; images and raw HTML still render with MarkdownUI, and links open through `openURL` as
  before. `CodePanel(title:code:commentKey:)` wraps code to the panel's width. The existing `CodePanel(…, content:)` form is
  unchanged. On iPadOS the public `Work42MarkdownText` is MarkdownUI with `.textSelection(.enabled)`.
- **Any `.shared` widget shares highlights**, whatever its cursor kind (also the default `.shared(cursors: .none)`). A
  `.personal` or `.hosted` widget shares none, even when the host sends a place; comments and dictation still work there.
  **Browsers share no highlights**; their comments work as in the Browser.
- **Extension scenes get what an in-process tile gets.** Every scene, browser or not, now has the session's comment store
  (mirrored with Work42's), the widget's `SessionServices` (`\.widgetSessionServices`), a window of its own for dictation
  (`\.windowFocusID`), its place and its widget (`\.widgetCommentContext`). Pushed snapshots and highlights reach the views at
  most once every 50 ms.
- **The selection resolver is bounded.** In an extension, Work42 waits up to 10 s for a browser selection's label; after that,
  or when the extension fails or is older than 3.9.0, the comment is labelled with the page title. (In process there is still
  no bound.)
- **Same-page links fall back to a new tab.** In an extension, Work42 waits up to 300 ms for `isSamePage`; after that, or when
  the extension fails or is older than 3.9.0, the link opens in a new tab.
- **A confirmed tap checks the audience.** In an extension, a press on a confirmed button (`onConfirmedTap`) is refused, like
  any press, when `permits(actor)` fails. In process the revoke path is not checked; this is stricter and only refuses people
  outside the intent's audience.
- **`Work42SelectableProse` takes its real width** (no fixed 600 pt on a nil or zero proposal), and in-process
  `Work42MarkdownDocument` pages share highlights from the page's own reports instead of a 150 ms poll.
- **`.conversationLatestTurn(_:)`, `ConversationLatestTurn`** (WOR-975): a `ConversationView` whose host names the message that
  starts the latest turn lays that message and everything after it, with the footer, in one container as tall as the view, so a
  reply grows into room that is already there, and scrolls the message to the top of the view when the viewer sends a new one.
  The space is content, not padding: it stays when the reader scrolls up. A reply that outgrows the container is followed as
  before while the reader is at the bottom, and a finished turn moves nothing. It is an environment value rather than a
  `ConversationView` parameter: a stored property or a changed init would break every plugin built against an earlier SDK. A
  conversation whose host does not call it is laid out exactly as before.
- **`.conversationBottomRoom(_:)`** (WOR-1003): reserves room below a `ConversationView`'s footer for something the host floats over
  the bottom of the conversation (the voice orb). The room is real content, it comes out of the latest turn's minimum height, and a
  change while the view is at the bottom scrolls with a 0.3 s ease-out. An environment value, additive; 0 (the default) changes nothing.
- **The latest turn is laid out in one list (WOR-793, WOR-1001).** `ConversationView` keeps every row in one `ForEach` inside an
  internal `Layout` that adds the latest turn's room after the footer, instead of moving the rows from the latest message to the
  end into a second container: sending no longer rebuilds the previous turn's rows. A send (the latest turn changing) makes one
  ease-out scroll of about 0.25 s to the new turn, the pinned follow holds off while it runs, and a send that also bumps
  `scrollToBottomTrigger` no longer scrolls twice; a finished turn still returns to the bottom. No API change: no new stored
  property, no new public symbol.
- **`VoiceOrb`, `VoiceOrbView`, `VoiceOrbPhase`** (WOR-977): the voice avatar, in the design system. A glass ball that refracts
  the content behind it (a Metal lens, `Orb/VoiceOrbLens.metal`, in Work42UI's resource bundle), with a neutral ink dome and
  twelve ribbons of light inside it and the glass's surface (reflection, highlight, rim light) over them. Its colours come from
  `DT` and the agent's colour: listening, the theme accent leads and the agent follows; speaking, the agent leads; thinking, only
  the Work42 blue, purple and orange; the glass is tinted the same way, and every change eases from where it is. `VoiceOrb` is the
  ink and ribbons alone; `VoiceOrbView(phase:level:agent:size:showsBackdropOutside:backdrop:)` is the whole orb, a square twice
  the ball's size over `backdrop` (what is behind the ball and one radius around it; AppKit content must come in as an `Image`),
  clear outside the ball but for its faint shadow. The orb is still under Reduce Motion.
- **`VoiceOrbSurface`, `View.voiceOrbInkStrength(_:)`** (WOR-979): the orb's glass surface (rim reflection, highlight, caustic)
  as a view of its own, reading nothing behind it, so it sits on any ball, including the system's Liquid Glass; and a scale for
  `VoiceOrb`'s ink (0 to 1, default 1), an environment value so the initializers are unchanged. While thinking, the glass now has
  no tint (plain, clear glass) instead of the Work42 blue.

## 3.8.0 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 3.7.1), and an additive wire (frozen in
`Fixtures/compat/3.8.0/extension`). Work42 owns and draws every browser-based widget's browser, in an extension as in
process (WOR-931, WOR-933). A plugin built with 3.7.x runs unchanged; a 3.8.0 plugin is refused at load by an older host.

- **`Work42HostBrowserWidget` and `HostBrowserDeclaration`.** A widget says on its type that it is browser-backed
  (`static var hostBrowser`), so Work42 knows before any session or URL exists. `spotIDs` (default `["main"]`) lists the
  `cacheKey`s of its `BrowserSurface`s; `dataStoreKey` (default `"browser"`, `HostBrowserDeclaration.sharedDataStoreKey`)
  shares the Browser widget's login. `ExtensionWidgetDescription.hostBrowser` carries it in the handshake;
  `isBrowserBacked` is kept for 3.7.x widgets.
- **`extension.activate`.** Work42 makes and activates a widget's instance for each session that shows it
  (`activate(services:)` with that session's services); `extension.resolveStartURL` with a session is answered by that
  session's instance; `extension.releaseSession` also drops the session's spots.
- **`BrowserSurface` in an extension is a spot.** When the host attaches a scene with `SessionContext.hostBrowser`, a
  `BrowserSurface` builds no web view: it resolves its URL, then is a transparent spot that reports its frame and page with
  `scene.browserSpot` (`ExtensionPayload.BrowserSpot`, `ExtensionPayload.SpotRect`) on the scene's connection, and Work42
  stacks the instance's own browser over it. The last report of each spot is replayed when the scene is attached again. In
  process, and with a host that does not set `hostBrowser`, `BrowserSurface` is unchanged. Its layout is unchanged too
  (760 bytes): the new state lives in nested views. New in Work42PluginKit for this: `HostBrowserSpotReporter`,
  `HostBrowserSpotSpec`, `EnvironmentValues.hostBrowserSpotReporter` (set by Work42Extension, never by plugins).
- **Host side.** `ExtensionCallName.sceneBrowserSpot` (rule: open), and `ExtensionHostServer.browserSpots`, told each spot
  with its widget and session.
- **Scene pairing.** ExtensionKit gives a scene's view and its connection no shared id, so they are still paired in arrival
  order. `scene.attach` now replies only once the scene's view has taken its model (or after 2 s), so a host that activates
  one scene per extension process at a time, waiting for each `scene.attach` reply, can never cross two scenes. Two scenes
  activated at once are logged (fault) and stop debug builds on an assertion instead of crossing silently.
- **The standard is written down** in `AuthoringPlugins.md` ("Browser-based widgets"), `PublicAPI.md` and the
  work42-plugin-creator skill: standalone tabs per widget instance, login shared with the Browser widget, Work42 owns the
  web view, artifacts excepted, nothing drawn over the browser.

## Xcode 27.2 (after 3.7.1, before 3.8.0)

No API change and no wire change; building with Xcode 27.2 (Swift 6.4.2) is supported (WOR-922).

- **`BrowserSurface` no longer stores a `@State`.** The surface's state lives in an internal view at the root of its body, so the
  struct holds only its five own fields and measures 760 bytes on every toolchain (on the Xcode 27.2 SDK the `@State` made it
  792; 776 had been measured earlier). Behaviour is unchanged, and a plugin built against `Work42PluginKit.swiftinterface` reads
  the struct's size at run time, so it runs unchanged against either layout. `PublicLayoutStabilityTests` pins 760.
- **`scripts/api-baseline.sh check` passes on Xcode 27.2.** It skips three findings the toolchain causes, each matched exactly
  (`TOOLCHAIN_FINDINGS`): SwiftUI's `EnvironmentValues` losing `Sendable` and `SendableMetatype`, and Swift 6.4 emitting the
  synthesized `ViewerContext.$frontURL` as `nonisolated`. Any other finding, including one about our own types, still fails.

## 3.7.1 (2026-11-30)

No API change (`scripts/api-baseline.sh check` passes against 3.7.0) and no wire change: a plugin built with 3.7.0 runs
unchanged. This release freezes more of the extension wire (WOR-909, WOR-916).

- **Replies are frozen.** `Fixtures/compat/3.7.1/extension/extension-replies.json` records what the host answers each call a
  plugin makes, and the items each stream pushes (audio levels, input devices, microphone activity, transcripts, every native
  stream). `FrozenWireTests` fails when a frozen request or reply no longer says what it said (a renamed, removed or retyped
  key), when a frozen reply no longer decodes in the proxies, or when a call, a stream or a reply is left out of a freeze.
- **Every host call is frozen.** `host-calls.json` now also records `extension.callTool`, `extension.cancelTool` and
  `extension.selectMenuOption` with the extension's reply. The runtime answers host calls through an internal
  `ExtensionHostCallName`, so a new one cannot be left out of the next freeze.
- **One freeze command.** `scripts/freeze-compat-fixture.sh` records the extension wire after the native fixture, and removes
  a half-written directory when a step fails.

## 3.7.0 (2026-11-30)

Additions only (`scripts/api-baseline.sh check` passes against 3.6.0). Native macOS services for plugins (WOR-903): Work42
holds the permission and does the work, and every call goes through the one gate (`ExtensionCallName.rule(payload:)`). A plugin
built with 3.6.x runs unchanged; no existing call changes its rule. A 3.7.0 plugin is refused at load by an older host, and a
host that does not implement a service answers its calls with 'host lacks' (the protocol defaults, the host's
`notImplementedYet`, or an older host's "unknown call", which the proxies now map to it).

- **Scaffold (WP0).** `WidgetCapabilities.native` (one carrier for every native service, set by a new initializer overload;
  the old ones keep their signatures and leave it 'host lacks'), `ExtensionNativeProxy`, 43 new `ExtensionCallName` cases with
  their rules and reasons, `ExtensionCallRequirement.folderAccess(path:write:)` (resolved by the host's gate; a host that does
  not resolve it refuses it), the non-idempotent native calls, `PluginPermissionRefusal` (a refusal of any permission id),
  `WidgetServiceError.rateLimited(what:retryAfter:)` and `.needsShownWidget(what:)`, `NativeRect`, and
  `AppleEventLimits.refusedTargets`/`refusedEvents`/`refusal(for:)`, which `automation.send`'s rule checks before the broker.
  Each service below has its protocol, value types and limits; until its package lands, every call answers 'host lacks'.
- **Contacts (WP-A).** `services.contacts`: `contacts.search`, `.get`, `.me`, `.changes` (`contacts`). Implemented: the
  proxy and the host dispatch; `contacts.get` answers `ExtensionPayload.ContactList`, `contacts.me`
  `ExtensionPayload.OptionalContact`. Only the requested `ContactField`s are returned, paged in a stable order.
- **Reminders (WP-A).** `services.reminders`: `reminders.lists`, `.list`, `.changes`; `.add`, `.update`, `.complete`
  (non-idempotent) (`reminders`). Implemented: the proxy and the host dispatch; `reminders.lists` answers
  `ExtensionPayload.ReminderLists`. Added: `reminders.delete` (`delete(id:)` → `ReminderDeletion`, payload
  `ExtensionPayload.ReminderRef`; non-idempotent, gated by `reminders`): destructive and cannot be undone; an unknown id
  or a read-only list is refused.
- **Media library (WP-A).** `services.mediaLibrary`: `mediaLibrary.playlists`, `.tracks` (`media-library`). Implemented:
  the proxy and the host dispatch; `mediaLibrary.playlists` answers `ExtensionPayload.MediaPlaylists`.
- **Camera (WP-B).** `services.camera`: `camera.devices` (open), `.capturePhoto` (non-idempotent), `.scanCodes` (`camera`).
  Implemented: the proxy methods, the `ExtensionPayload.CameraDevices`/`CameraScan`/`CameraCodes` payloads and
  `dispatchCamera`. A still or a scan from a background agent is refused with `needsShownWidget` (a scope rule, after the
  gate); `devices()` works from either. `CameraLimits.minSecondsBetweenCaptures` (2) and `.maxCapturesPerHour` (60) name
  Work42's rate limit.
- **Photos and the picker (WP-B).** `services.photos`: `photos.accessLevel`, `.albums`, `.assets`, `.thumbnail`, `.export`
  (non-idempotent) (`photos`); `services.picker`: `picker.pickPhotos`, `.pickFiles` (open, non-idempotent). Implemented: the
  proxy methods, the `ExtensionPayload.PhotoAccess`/`PhotoAlbums`/`PhotoThumbnail`/`PhotoExported`/`PickPhotos`/`PickFiles`/
  `Picked` payloads and `dispatchPhotos`. A picker call from a background agent is refused with `needsShownWidget`; a picker
  the person closes returns no files.
- **Screen capture (WP-B).** `services.screenCapture`: `screenCapture.windows`, `.capture` (non-idempotent)
  (`screen-recording`); `.pick` (open, non-idempotent). Implemented: the proxy (a `.picker` target travels as
  `screenCapture.pick`; the gated `.capture` refuses a picker target), `ExtensionPayload.ScreenWindows` and
  `dispatchScreenCapture`; every call from a background agent is refused with `needsShownWidget`.
  `ScreenCaptureLimits.minSecondsBetweenCaptures` (5) and `.maxCapturesPerHour` (60), and
  `WidgetServiceError.captureCancelled(what:)` / `isCaptureCancelled` for a picker closed without a choice.
- **Location (WP-C).** `services.location`: `location.current` (`location`). Snapped to a fixed 5 km / 500 m grid, cached for
  `maxAgeSeconds`, a new fix at most once a minute per plugin (`rateLimited`). `LocationLimits` gains `maxMaxAgeSeconds`,
  `minRequestIntervalSeconds` and the cell sizes; a `LocationRequest` with no `precision` decodes as `.city`.
- **Accessibility (WP-C).** `services.accessibility`: `accessibility.focused`, `.tree`, `.focusChanges` (`accessibility`).
  Read-only; secure fields and password managers redacted; `focusChanges` re-checked before every snapshot.
  `AccessibilityLimits.minChangeIntervalSeconds`; an `AXTreeRequest` missing a field takes the initializer's default.
- **Presence (WP-C).** `services.presence`: `presence.state`, `.changes` (open). `PresenceEvent` gains the kind constants
  (`PresenceEvent.snapshot`, `.locked`, …); `PresenceLimits.maxIdleThresholdSeconds`; `ExtensionPayload.PresenceWatch`.
- **Bluetooth (WP-C).** `services.bluetooth`: `bluetooth.state`, `.scan` (`bluetooth`). Filtered scans only, ids salted per
  plugin. `BluetoothLimits.minScanSeconds` / `defaultScanSeconds`; `BluetoothScanRequest(serviceUUIDs:durationSeconds:)`
  defaults the duration; `ExtensionPayload.BluetoothState` / `.BluetoothPeripherals`.
- **Native streams (WP-C).** `accessibility.focusChanges` and `presence.changes` answer the opening call only once the first
  item is on its way, so a refusal or 'host lacks' is the call's error, not an empty stream.
- **Local network and input monitoring (WP-C).** No service, by design: see "Permissions with no service" in
  `Documentation/AuthoringPlugins.md`.
- **Notifications (WP-D).** `services.notifications`: `notifications.post` (non-idempotent), `.responses` (`notifications`);
  `.remove`, `.pending`, `.settings` (open). The extension proxy and `dispatchNotifications` are implemented; wire payloads
  `ExtensionPayload.NotificationId` and `.NotificationIds`. `NotificationLimits.duplicateWindowSeconds` and `.maxIdLength`.
  The subtitle is always the plugin's name, ids are the plugin's own, a tap opens only the plugin's session (never a URL).
- **Files and folders (WP-D).** `services.folders`: `folders.stat`, `.list`, `.read`, `.watch`, `.create` (non-idempotent)
  (`files-and-folders`, per declared target, through `folderAccess`). The extension proxy and `dispatchFolders` are
  implemented; `folders.create` answers `ExtensionPayload.FolderCreated`. `FolderLimits.maxCreatesPerMinute` and
  `.watchDebounceSeconds`. A target declared `access: write` is create-only; `create` never overwrites and is followed by an
  unsuppressable "Saved <name> to <folder> · Show in Finder" line on the plugin's pill. This is how mail42 saves attachments
  to Downloads (WOR-900).
- **Apple Event additions (WP-D).** `AppleEventValue.insertionLocation`, `.examined`, `.comparison` and `.logical`
  (`AppleEventInsertionLocation`, `AppleEventComparison`, `AppleEventLogical`), with `.property(_:of:)`, `.every(_:of:)` and
  `AppleEventObjectSpecifier.whose(_:in:_:)`, for Mail recipients on a new draft and a Message-ID lookup (WOR-900).
  `AppleEventLimits.refusedTargets` (System Events, Terminal, iTerm, Script Editor, Automator, Shortcuts, Finder, System
  Settings, Keychain Access, Passwords, SecurityAgent, loginwindow, Xcode) and `refusedEvents` (`syso/*`, `ascr/*`,
  `misc/dosc`, `core/dosc`) are filled in: `automation.send` refuses them in its rule, before the broker. Neither meet42 nor
  mail42 sends to a refused target. A 3.6.0 host cannot decode the new values, but it refuses a 3.7.0 plugin at load, so
  the case does not arise.
- **Migration.** A `switch` over `ExtensionCallRequirement` (and, after WP-D, `AppleEventValue`) outside the SDK needs
  `@unknown default`.
- **Freeze.** `api-baselines/3.7.0` and `Fixtures/compat/3.7.0`. The frozen extension wire now records every call a plugin
  can make, not only the `SessionServices` ones: the 3.3.0–3.6.0 capability calls (permissions, audio including
  `audio.startRecording`, speech, calendar, disk read, automation; WOR-909) and every 3.7.0 native call. A test fails when a
  plugin-facing `ExtensionCallName` is not driven, and the replay fails when the host can no longer read a frozen payload.

## 3.6.0 (unreleased)

Additions only (`scripts/api-baseline.sh check` passes against 3.5.1). A plugin built with 3.5.x runs unchanged on a 3.6.0 host. A
plugin built with 3.6.0 is refused at load by a host on an older SDK (`Work42SDKCompatibility.accepts` needs the host at the plugin's
version or newer), so it never makes the new calls there. The 'host lacks' error comes from a host whose `audio` service does not
implement the new methods (the protocol extensions throw it) or provides no service, and from a peer that answers a new wire call
with 'not supported by this side'.

- **One permission rule per call (WOR-904).** `ExtensionCallPolicy.swift` adds `ExtensionCallName` (one case per wire call
  the host answers, raw value = wire name), `ExtensionCallRequirement` (`permission`, `permissionForTarget`,
  `fullDiskAccessOutsideSession`), `ExtensionCallRule` (`open`, `requires`), `rule(payload:)` (an exhaustive switch) and
  `ruleReason`. `ExtensionHostServer.handle` refuses a name that is not a case ("unknown call <name>", nothing runs), and for
  a `requires` rule asks the new `authorizeCall` hook once before the call reaches any service; unset, every such call is
  refused. The new `stillAllowed` hook is asked before each item of a stream a `requires` call opened (recording levels,
  live transcript, calendar changes, a started command's output); an error ends the stream with it and stops the
  recording (files kept) or the command. Gated: `audio.startRecording` (`microphone`/`system-audio` per source),
  `speech.transcribe` (`speech-recognition`, plus full disk access for a file outside the session), `speech.liveTranscript`,
  `calendar.*`, `diskRead.*`, `automation.send` (per target), `shell.run`/`shell.start` and `tools.call` to `work42-terminal`
  (`run-commands`); every other call is open. `Work42Extension/Tests/Work42ExtensionTests/Fixtures/call-rules.txt` is the
  checked-in table. The proxies send, and the host dispatches on, `ExtensionCallName`; wire names are unchanged, so a
  3.2–3.5 extension gets the same rule by name. `authorizeShell` and `authorizeToolCall` stay, deprecated and no longer
  called.
- **Input devices.** `AudioInputDevice` (`uid`, `name`, `isDefault`, `transport`, `isConnected`) and, on `WidgetAudioService`,
  `inputDevices()` and `inputDeviceChanges()` (the list now, then on every add, remove or default change). Both have default
  implementations that throw 'host lacks'. Need no permission: macOS does not protect the device list. A device's `uid` is
  what `AudioRecordingRequest.microphoneDevice` takes.
- **Microphone activity.** `WidgetMicrophoneActivityService.microphoneActivity(bundleIds:)`, reached as `services.microphoneActivity`
  (also on `WidgetBackgroundServices`), streams `MicrophoneActivityEvent` (`.snapshot`, `.started`, `.stopped` of a
  `MicrophoneClient`) for the other apps recording from an input device. Needs no permission either. `WidgetCapabilities`
  keeps its initializers: the service is the `audio` object when it conforms, else `UnsupportedWidgetCapability`.
- **Wire.** `audio.inputDevices` (call), `audio.inputDeviceChanges` and `microphoneActivity.watch` (host streams). A peer that
  answers one of them with 'not supported by this side' gets it turned into the 'host lacks' error by the proxy.

## 3.5.1 (unreleased)

Additions only. An extension or host built with 3.5.0 runs unchanged against a 3.5.1 one: the new field is optional and absent
from the JSON a 3.5.0 side writes.

- **Speech stream errors cross the extension bridge.** `ExtensionStreamEvent` gains an optional `error: WidgetServiceError?` and
  `init(streamId:error:)`, which ends stream `streamId` with the error the host's source threw. The extension side rethrows it from
  the stream, where before the stream just finished. A 3.5.0 host never sets it, so the stream ends normally there; errors cross
  only when the host is 3.5.1 or later.

## 3.5.0 (unreleased)

Additions only: an extension built with 3.3.0 or 3.4.0 runs unchanged on a 3.5.0 host (its handshake has no `sessionTypes`, its widgets
describe no `mcps`, and the host never calls `extension.callTool` on it), and a 3.5.0 extension runs on an older host (which never
asks for tools). WOR-894.

- **MCP tools on widgets and session types.** A plugin declares the tools of an MCP server in Swift: `PluginTool` (id, description,
  `input` schema, `changesData`, handler), grouped by `PluginMCPTools(id:)` with the `PluginToolBuilder` result builder (conditionals and
  loops work). A widget lists its servers by conforming to `Work42WidgetMCPs`; a session type through `Work42SessionTypeMCPs`, which an
  extension offers in `Work42PluginExtension.sessionTypes` as `ExtensionSessionTypeFactory` values (default none).
- **Schemas, arguments, results.** `PluginToolSchema` and `PluginToolProperty` (`.string`, `.integer`, `.number`, `.boolean`,
  `.dateTime`, `.oneOf`, `.optional`) write the JSON schema MCP expects, and the extension checks every call's arguments against it before
  the handler runs. `PluginToolArguments` reads typed values; `PluginToolResult` is `.text` or `.structured`; `PluginToolFailure` carries
  a code, a message and a suggestion. Handlers get a `PluginToolContext` (session, widget, invocation id, services, `reportProgress`).
- **Wire.** `extension.callTool` (answers a result or a tool failure, apart from a transport error), `extension.cancelTool` (stops the
  running handler, which answers `cancelled`) and `tool.progress` (extension to host; `ExtensionHost.toolProgress` receives it). A call to a
  `changesData` tool carries a `requestId`, so after an extension crash the caller learns it was interrupted and it is never re-sent. The
  handshake lists session types, and each widget's description lists its MCPs and tools (both absent on the wire when empty).
- **Headless tool calls.** `ExtensionHostServer.attachToolLease(_:sessionId:widgetId:)` and `detachToolLease` give the host a way to
  answer a tool's service calls when the owner has no tile shown (an agent calling a widget's or session type's tool): the
  services are attached for the length of the call, counted so overlapping calls for one session share the lease, and
  `sessionFolder(for:)` falls back to them. A widget's tile services still win when one is attached.
- **`services.diskRead`** (behind `full-disk-access`): `stat(path:)`, `list(path:cursor:limit:)` and `read(path:offset:length:)` read
  files anywhere on disk through Work42, which holds Full Disk Access. Paths are absolute or `~/`; reads are capped at 4 MiB a call,
  listings at 1,000 entries a page (cursor paged, byte order); `stat` describes a link as itself, `list` and `read` follow it;
  sockets, devices and pipes are refused; no file descriptor leaves Work42; macOS errors come back with their errno.
- **`services.automation`** (behind `automation`, one consent per target app): `send(_:)` takes a typed `AppleEventRequest` (target
  bundle id, event class and id, parameters of `AppleEventValue`) and Work42 sends it with the Apple Event APIs. Never `osascript`, a
  shell or a script. `automation.send` is a non-repeatable call: after a crash it is reported interrupted, not sent again.
- `WidgetCapabilities` gains `diskRead` and `automation` (a new initializer; the old one keeps its signature), and
  `ExtensionHostServer.authorizeToolCall` lets Work42 gate a plugin's `tools.call` per MCP server.
- **Long-running tools.** `PluginTool(longRunning: true)` (and `PluginToolDescription.longRunning`, read as false when absent)
  marks a tool that takes minutes. Work42 starts it and answers the agent at once with an operation id; the agent asks for its
  status (latest `reportProgress`, the result when done) or cancels it, and Work42 cancels it when the owning widget leaves the
  session. The handler is unchanged: report progress, honour cancellation, return the result.
- **`services.pluginTools`** (WOR-902): `call(mcp:tool:arguments:requestId:)` runs one of the plugin's own MCP tools on the paired
  Mac, for a widget on an iPad (a Mac widget calls its controller directly, and the service answers "host lacks" there). It is a
  typed call, not a command line. A tool that `changesData` runs once per `requestId`: asking again after a lost connection gets the
  first answer, or `outcome_unknown`. No Mac to reach is `mac_unreachable`. New types: `WidgetPluginToolService`,
  `PluginToolOutcomeWire`, `PluginRemoteFailure`; `WidgetCapabilities` gains `pluginTools` (an optional parameter of the 3.5.0
  initializer).
- **Every permission by id** (WOR-903): `services.permissions.status(id:target:)` and `request(id:target:)` answer for any id in the
  inventory (contacts, reminders, camera, photos, and the rest), through the same broker; `target` names the app or folder of
  `automation` and `files-and-folders`. `PluginPermissionStatus` gains `unsupported` (macOS cannot grant it to an app: nobody is
  asked). A host that predates 3.5.0 answers the four of 3.3.0 by id and throws "host lacks" for the rest. New protocol
  `WidgetPermissionByIDService`.
- **Permissions.** `PluginPermissionID` names the 20 permission ids; `ExtensionHostServer.authorizeShell` lets the app gate
  `services.shell` (WOR-893).
- **API baseline.** `scripts/api-baseline.sh` now covers `Work42Extension`; its first baseline is frozen with this release
  (`api-baselines/3.5.0`).

## 3.4.0 (unreleased)

Additions only, and none of them needs a new `WidgetIntentSpec` or protocol requirement: an extension built with 3.3.0 runs unchanged
on a 3.4.0 host (its buttons stay static, as before), and a 3.4.0 extension runs on a 3.3.0 host (the host answers its new calls
with "not supported", which the extension ignores). Plugin code already written for in-process widgets works as it is: the
extension reads what the host used to read off the widget.

- **Live button state across the process boundary.** An extension widget's `isEnabled`, `isConfirmed`, `actionAreaTitle` and a
  `.menu` intent's choices now reach the host: the extension reads them (observed, and again every `livePeriodicTick` seconds or
  every second) and sends a `widget.state` call when they change. A Record button that hides while recording and a Stop button with a
  running timer work as in process. `extension.selectMenuOption` runs a menu choice. New plain-data types: `ExtensionIntentState`,
  `ExtensionMenuOption`, `ExtensionPayload.WidgetState`, `ExtensionPayload.MenuSelect`.
- **Header labels.** A widget's `Work42WidgetHeaderLabels.headerLabels` and its background agent's `headerLabels` travel in the same
  `widget.state` call (`ExtensionHeaderLabel`, with `tint` as `neutral`/`success`/`warning`/`failure`/`accent`).
- **Pill, custom header and action-area popovers.** `ExtensionWidgetDescription` gains `pillMetadata`, `customHeaderContentPadding` and
  `popoverIntents`, all optional (absent on the wire when unused). The extension draws each in a surface of its one scene:
  `scene.attach` carries `ExtensionPayload.SessionContext.surface` (`pill`, `header`, `popover:<intent>`; absent is the tile).
  `Work42ExtensionRuntime.view(widgetId:sessionId:worktreePath:surface:)` resolves it. A popover closes itself with
  `widget.dismissPopover`. `ExtensionIntentDescription` gains `livePeriodicTick`, and a `.menu` intent is described as `menu`.
- **Host hook.** `ExtensionHostServer.widgetEvents` delivers `ExtensionWidgetEvent` (`state`, `dismissPopover`) to the app.
- **Partial transcript lines.** `TranscriptSegment.isPartial` (nil means final, so every earlier host and consumer is unchanged) and
  `isFinal`. A host that asks its recognizer for volatile results delivers a growing partial line, then the final one.

## 3.3.0

Additions only: a plugin built with 3.0.0, 3.1.0 or 3.2.0 runs unchanged on 3.3.0. Every new protocol requirement has a default
implementation, so an existing host, mock or service still conforms; a widget that calls one on a host that predates it gets a
named `WidgetServiceError` ("this host does not support …", "run inside Work42 3.3 or later").

- **Long-running and timed commands.** `WidgetShellService.start(command:)` starts a command and returns a `WidgetShellProcess`
  at once: `output` streams one `WidgetShellOutput` per line (`stdout`, `stderr`, then `exited(status)` last) and `stop()` ends
  it (SIGTERM, then SIGKILL after 3 s). Work42 stops a started command when its widget's scope ends, when its plugin is
  deactivated or removed, or when an extension's connection is lost. `run(command:timeout:)` takes your own timeout. Both work
  with no worktree (a Home widget): the command runs in the home folder with no session environment. In an extension,
  `shell.start` carries a request id like `shell.run`, so a crash never starts the command twice.
- **Reveal in Finder.** `WidgetPlatformService.reveal(_:)` shows a file or folder in Finder, selected. It acts on this device, like
  `open` and `copy`, so it needs no host call from an extension; on an iPad it does nothing. A conformer that predates it gets a
  default that does nothing.
- **Writable session files.** `WidgetFileService.write(_:data:)` creates the parent folders and writes atomically;
  `remove(_:)` deletes a file or folder (a missing path is not an error). Paths follow the read rule: relative to the session
  folder, never absolute, never leaving it, never through a symbolic link that leaves it.
- On an iPad both are answered by the paired Mac, like every other service.
- **Permissions, audio, speech and calendar.** macOS refuses a privacy permission to an extension on a third-party point,
  however it is signed, so Work42 holds them and does the work for a plugin. A plugin declares what it needs under
  `permissions` in `plugin.yaml` (`microphone`, `system-audio`, `calendars`, `speech-recognition`, each with a `reason`) and
  calls the services; the first use shows Work42's permission pill, then macOS's own prompt (which names Work42). A call that
  cannot go ahead throws `PluginPermissionError` (`notDeclared` or `denied(_, message:)`), which a widget handles like any
  other error. New computed members of `SessionServices` (its layout is unchanged):
  - `services.permissions`: `status(_:)` and `request(_:)` for a permission list such as meet42's; optional to use.
  - `services.audio`: `startRecording(_:)` records `microphone` and/or `systemAudio` to a folder the plugin may write, streams
    `levels`, and `stop()` returns the files. A recording ends with its widget, its extension's connection or Work42; files
    written so far are kept.
  - `services.speech`: `transcribe(file:locale:)` and `liveTranscript(of:)` for a running recording.
  - `services.calendar`: `events(from:to:)` and `changes()`.
  - The same four members on `WidgetBackgroundServices`, because a recording that has to outlive a tile (a meeting) belongs to a
    background agent: a recording ends with the scope that started it, and a tile's scope ends when it leaves the screen, an agent's
    when the session goes away. A `WidgetCapabilityProvider` that predates `capabilities(forBackground:)` answers none.
  - `AudioRecordingRequest.microphoneDevice`: the input device to record (a Core Audio UID); `nil` is the system default.
  - `CalendarEvent` also carries `calendarId`, `calendarColor`, `source`, `organizer`, `attendeeDetails` (`CalendarAttendee`),
    `status`, `url` and `lastModified`, all optional, for a plugin that keeps its own copy of the calendar.
  The `file_access` and `app_groups` keys of `plugin.yaml` become entitlements of the extension at `work42 plugin build`;
  `permissions` add none.

## 3.2.0

Additions only: a plugin built with 3.0.0 or 3.1.0 runs unchanged on 3.2.0.

- **Out-of-process plugins: the `Work42Extension` product.** A plugin can now run in its own process, as an ExtensionKit
  extension inside a container app, instead of as a dylib inside Work42. A crash or hang then takes down only the plugin: the
  widget shows an error card with Restart, and nothing it was doing is run twice. Declare it in `plugin.yaml` with
  `runtime: extension` and `extension_bundle_id: <the extension's bundle id>` (the default stays `runtime: inprocess`), and
  `work42 plugin build` builds the container app. The `@main` type is a `nonisolated final class` conforming to
  `Work42PluginExtension` that lists its widgets (`ExtensionWidgetFactory`, `@MainActor`) and, optionally, its
  `sessionHooks`; widgets are written exactly as they are in process (`Work42Widget`, `SessionServices`,
  `Work42WidgetBackground`, `Work42BrowserBacked`).
  ```swift
  import Work42Extension

  @main
  nonisolated final class TodosExtension: Work42PluginExtension {
      required init() {}
      @MainActor var widgets: [ExtensionWidgetFactory] { [ExtensionWidgetFactory("todos") { TodosWidget() }] }
  }
  ```
  Requires macOS 26.2. The extension binds to the point `com.work42.app.plugin` (`Work42ExtensionPoint.identifier`).
- **How it talks to Work42.** Every `SessionServices` member is a proxy that sends the call to Work42 (`platform` stays local:
  links and the pasteboard are this Mac's either way). Calls travel as JSON in one generic XPC method
  (`Work42ExtensionXPC`, `Work42HostXPC`; envelope `ExtensionCall` / `ExtensionReply`, stamped with the sender's SDK version),
  so a method added later never changes the XPC protocol, and a method one side does not know comes back as a named
  `WidgetServiceError` instead of an XPC failure. Calls that must not run twice (`shell.run`, `intents.execute`, `tools.call`,
  hooks, intents Work42 asks the extension to perform) carry a `requestId`. When the connection is lost the caller gets
  `WidgetServiceError.extensionInterrupted` ("interrupted: the extension stopped", suggestion "retry the action") or, inside the
  extension, `.hostInterrupted`; nothing is re-sent automatically.
- **What Work42 reads up front.** The handshake describes every widget as data (`ExtensionWidgetDescription`: title, icon,
  minimum size, storage namespace, collaboration, scopes, intents, link matchers, background agent, browser-backed), so
  Work42 registers the widgets before any session uses them; a link a widget claims is opened with `extension.openLink`.
  Out of process, an intent's live state (`isEnabled`, `isConfirmed`, `actionAreaTitle`, `.menu` choices) is not read: its
  action-area button is always enabled and shows its static title. Custom headers, header labels and item kinds stay
  in-process features.
- New types: `Work42PluginExtension`, `ExtensionWidgetDescription`, `ExtensionIntentDescription`,
  `ExtensionLinkMatcherDescription`, `ExtensionWidgetFactory`, `Work42ExtensionPoint`, `Work42ExtensionRuntime`,
  `ExtensionCall`, `ExtensionReply`, `ExtensionStreamEvent`, `ExtensionPayload`, `ExtensionChannel`, `ExtensionTransport`,
  `ClosureExtensionTransport`, `ExtensionSubscription`, `ExtensionServices`, the `Extension…Proxy` service proxies, and the XPC
  protocols above. Nothing in `Work42UI` or `Work42PluginKit` changed.

## 3.1.0

Additions only: a plugin built with 3.0.0 runs unchanged on 3.1.0.

- **`services.browser`: a browser widget drives its own tabs.** `SessionServices.browser` returns a `BrowserTabsService` bound
  to the calling widget: `setTabs(_:)`, `selectTab(_:)`, `updateTab(_:title:url:icon:)`, and the streams `tabs` (the widget's
  tabs now and after every change) and `events` (`BrowserEvent.newTabRequested` for the "+" button, `.tabClosed(id)` for a
  "×"). Nothing takes a widget id, so a widget cannot read or change another widget's tabs. On a host that cannot provide it
  every call throws a `WidgetServiceError` saying to run inside Work42 3.1 or later. New types: `BrowserTabsState`,
  `BrowserEvent`, `BrowserTabsService`, `UnavailableBrowserTabsService`, `BrowserTabsRegistry` (`resolve` and `attach`, both set
  by the host: `attach` runs after a surface has wired a model's own hooks, so the host's listeners for `events` sit on top of
  the defaults and are re-installed whenever the surface wires again). Plugins never touch it.
  `updateTab(_:url:)` shows the new address: the tab's page navigates there (a tab with no page yet starts on it).
  `BrowserTabsState.address` is what the address bar shows for the tab in front: the page's live address (it follows links,
  redirects and in-page routes; a tab's `url` changes only through `updateTab`). Read it to know which page is showing.
- **A browser surface needs no closure.** `BrowserSurfaceDeclaration(spec:cacheKey:)` and `BrowserSurface(spec:cacheKey:...)`
  have forms without `configure:`. Declare the surface, then drive it through `services.browser`.
- **Deprecated, with the replacement named in the message:** the `configure:` forms of `BrowserSurfaceDeclaration.init` and
  `BrowserSurface.init`, and `BrowserSurface.model(forKey:)` / `model(forKey:scope:)`. They still compile and still work; new
  plugins should not use them, and `BrowserWidgetModel` is no longer the way for a plugin to reach its tabs. A call that
  passes no `configure:` resolves to the new forms, so it does not warn.
- **Intent ids** the host registers for the same purpose (they act on the browser of the widget whose `services.intents` made
  the call, never take a widget id): `browser.tabs.set {tabs}`, `browser.tabs.select {id}`,
  `browser.tabs.update {id, title?, url?, icon?}`.

## 3.0.0

- **Compatibility is one number: the SDK version.** The ABI generation counter (`Work42SDKCompatibility.abiGeneration`, last
  value `17`) is removed, and so is the `sdk_abi` manifest field. A plugin records the SDK it was built with as `sdk_version`,
  and the host runs it when the plugin's **major version matches its own and its own version is the same or newer**:
  `Work42SDKCompatibility.accepts(pluginSDK:)`. A plugin built with 3.0.0 runs on 3.2.0; one built with 3.2.0 does not run
  on 3.0.0; one built with 2.x does not run on 3.x until it is rebuilt. From 3.0 on, minor and patch releases only add to
  the public API, and a breaking change is a new major version with a migration note here.
- **The one forced rebuild.** Every plugin built for SDK 2.x (ABI 17 or older) **must be rebuilt once**. No source changes are
  needed. To migrate a plugin: delete `sdk_abi:` from `plugin.yaml` (it is read and ignored with a warning if left), set
  `sdk_version: 3.0.0`, and rebuild with `work42 plugin build` or reinstall it. `work42 plugin build` and `work42 widget build`
  now write `sdk_version` for you: the exact SDK version the binary was built against, as a full `MAJOR.MINOR.PATCH` string.
  Before this, `widget.yaml` held the ABI integer in `sdk_version`; an integer there, or a missing value, now means "built for
  an older SDK".
- **New API:** `Work42SDKCompatibility.accepts(pluginSDK:)`, `accepts(pluginSDK:hostSDK:)` (a pre-release or build suffix such
  as `-beta.1` is ignored; anything that is not `MAJOR.MINOR.PATCH` is never accepted), `requiredMajor(_:)` and
  `versionProbeValue`.
- **Deprecated:** `WidgetSDK.abiVersion` still compiles and returns `3` in every 3.x SDK, with a deprecation warning that names
  the replacement. It no longer decides anything: a widget or plugin dylib's `work42_widget_sdk_version` /
  `work42_plugin_sdk_version` function only answers the loader's probe, so return
  `Work42SDKCompatibility.versionProbeValue` from it. The scaffolds and the plugin template already do.
- **History of the removed counter.** The ABI generations 2 through 17, and what changed in each, are in the entries below
  and in the git history of `WidgetSDK.abiVersion`.

## 2.16.0

- **ABI generation `17`.** `SessionServices` and `WidgetBackgroundServices` gained stored members, which changes their
  size (`SessionServices` 384 -> 464 bytes, `WidgetBackgroundServices` 232 -> 272, and `BrowserSurface`, which holds an
  optional `SessionServices`, 536 -> 616). Every plugin built for SDK 2.15.x or earlier (ABI 16 or older) **must be
  rebuilt**: a host on ABI 16 refuses it with "requires SDK ABI 16, but the installed app ships ABI 17" before calling its
  entry point. **No source changes are needed:** the new initializer parameters have defaults, so a plugin that rebuilds
  against 2.16.0 compiles as it is. Bump `sdk_version` to `2.16.0` and `sdk_abi` to `17` in `plugin.yaml`.
- **Session files and device actions for widgets.** `SessionServices.files` is a `WidgetFileService` (`read`, `list`, `watch`)
  over the session folder, and `SessionServices.platform` is a `WidgetPlatformService` (`open(_:)`, `copy(_:)`) that acts on
  the device the widget runs on. `WidgetBackgroundServices.files` is the same file service for a background agent. All paths
  are relative to the session folder; `WidgetFilePath.validate(_:)` refuses an empty path, an absolute or `~` path, a NUL
  byte and any `..` component. On the Mac the host reads the folder itself; on an iPad the paired Mac answers, so a widget
  never uses `FileManager`, `NSWorkspace` or `NSPasteboard` for these. Defaults: `NoopWidgetFileService` (`read` throws, `list`
  is empty, `watch` finishes) and `SystemWidgetPlatformService` (`NSWorkspace`/`NSPasteboard` on macOS, `UIApplication`/
  `UIPasteboard` on iOS).
- **Host streams for widgets.** `SessionServices.stream(_:widget:)` returns an `AsyncStream<Data>` of a stream the host pushes
  (its current state, then each change), served by a `WidgetStreamService` the host registers in `WidgetStreamRegistry.service`.
  An iPad uses it to read what a widget reads from files on the Mac (a recording's transcript), the way it reads a chat; on the
  Mac the stream is empty and the widget keeps reading its files. Like `account`, it is a registry plus a computed property,
  so `SessionServices`' layout is unchanged. Default: `NoopWidgetStreamService` (finishes at once).
- **Refusals are recognizable.** `WidgetServiceError.notPermitted(_:suggestion:)` builds an error whose message starts with
  `WidgetServiceError.notPermittedPrefix`, and `isNotPermitted` tells it from any other failure. `WidgetServiceError`'s layout
  is unchanged (no stored code was added), so the prefix is what survives a trip over the device link.
- **New public types:** `WidgetFileEntry` (40 bytes), `WidgetFileService`, `NoopWidgetFileService`, `WidgetFilePath`,
  `WidgetPlatformService`, `SystemWidgetPlatformService`. `PublicLayoutStabilityTests` pins the new sizes.

## 2.15.0

- **ABI generation stays `16`.** Item kinds are purely additive: a new optional protocol, new value types in `Work42UI`, and one new
  optional field on the host-built `WidgetChrome`. Nothing in `SessionServices`, `Work42Widget` or any struct a widget embeds by value
  changed, so plugins built for ABI 16 load and behave unchanged and **no rebuild is needed**. A widget that adopts `Work42ItemWidget`
  still loads in an older host, which ignores it.
- **Item kinds.** A collection widget (a gallery, a list of terminals, a chat strip) can describe its items, and the host lets any one of
  them stand alone as its own tile. `WidgetItemKind` (id, `collection`, symbol, `viewers` `.many` or `.one`, `detachable`, missing wording),
  `WidgetItemRef` (`<kind>:<id>`, parsed by `init?(key:)`), `WidgetItemPhase` (`ready`, `working`, `ended`, `missing`), `WidgetItemInfo`,
  `WidgetItemSurface` (one per tile) and `WidgetItemProvider` (`kinds`, `currentItem`, `items(of:)`, `info(for:)`, `makeViewer(for:surface:)`,
  `release(_:)`, `tilesChanged(_:)`). `WidgetItemKind.isPluginKind(_:ownedBy:)` says whether a plugin may declare a kind id: its widget's slug,
  or the slug plus `-` and a suffix.
- **`Work42ItemWidget`** (`Work42PluginKit`) is the session-scoped form of `WidgetItemProvider`, found with a conditional cast like
  `Work42WidgetHeaderLabels`. To open or focus an item's tile from the widget's own UI, call `widget_open` with the item key through
  `services.tools`.
- **`WidgetChrome.itemAction`** and **`WidgetItemAction`**: the host sets the "Open as its own widget" entry of a widget's `···` menu while
  the widget shows a detachable item. A widget never sets it.
- **`AnnotationRegistry.present(_:in:owner:)` and `clear(in:owner:)`.** A window still has one highlight, but a surface can now name itself
  as its owner, and `clear(in:owner:)` removes only a highlight that owner presented. Two surfaces of one window showing the same page (an
  artifact in a gallery and as a tile) no longer clear each other's highlight on a late deselect. `present(_:in:)` and `clear(in:)` behave
  as before.
- **`ArtifactPreviewCard.inWidgetMark(_:)`** adds an "In a widget" mark after the card's kind and time, for an artifact that also has a
  widget of its own. A modifier, not an initializer parameter, so the initializer plugins already call is unchanged; off by default.

## 2.14.0

- **ABI generation `16`.** Collaboration is part of the SDK: `SessionServices` gained `actor` and `collaboration`, `WidgetIntentSpec` its
  audience, scope and per-viewer fields, `WidgetStorageService` the per-person requirements, and `Work42Widget` `collaboration` and
  `scopes`. Plugins built for ABI 15 or older must be rebuilt; **no source changes are needed**, every addition has a default.
- **`WidgetCollaboration`**: `.shared(conflict:cursors:)` (the default), `.personal(agentControl:)`, `.hosted(input:)`.
  **`WidgetScopeSpec`** names what a collaborator can be allowed to do (`Work42Widget.scopes`, default one `use` scope).
- **Intents:** `requiring(_:)`, `forAudience(_:)` (`WidgetAudience`: owners, members, workflow roles, `.primaryDeviceOnly`),
  `allowingAgents()` (agents cannot press an intent unless it says so) and `perViewer(title:isEnabled:isConfirmed:)`, so a button reads
  differently for each person. `permits(_:)`, `title(for:)`, `isEnabled(for:)` and `isConfirmed(for:)` read them.
- **`WidgetCollaborator`**, **`WidgetCollaborationService`** (`members()`, `cursors()`, `report(_:)`), `WidgetAnchor` and
  `WidgetCursorReport`; `storage.person`, `setPerson`, `deletePerson` and `people` keep a value per person.
- **Instances (WOR-798).** `InstanceKey` (session, widget, and the device for a personal widget; `cacheKey`) keeps one instance's tabs,
  history and page state apart from every other. `WidgetInstanceID` makes the one id agents and people use for an instance: `w_<kind>`
  for a shared or hosted widget, `w_<kind>_<person>_<device>` for one device's instance of a personal widget (`runtimeID(kindID:owner:)`,
  `names(_:instanceOf:)`, `slug(_:)`). `Work42Widget.hostCollaboration` is what the host treats a widget as (a browser-backed widget
  that declares nothing is personal), `WidgetCollaboration.isPersonal`, and `InstanceKey.runtimeID(owner:)`.
- **Follow mode (WOR-796).** `Work42Widget.followSummary(services:)` returns a `FollowSummary` (its tabs and the one in front) for the
  devices that follow this one; `FollowModeView` and `FollowModeHeaderModel` draw the read-only header ("Following <name> · <device>")
  over the followed device's live picture.
- **Shared selections (WOR-773 §6).** Everyone's highlight is shown to everyone in the session. `SharedSelectionHub` is the one place
  highlights go through (`report`, `setActivity`, `connect`, `update`, `remote(in:)`, `observe`); `SharedSelectionPlace` and
  `EnvironmentValues.sharedSelectionPlace` say which widget a surface is in. `SharedSelectionTextSurface` (with `SharedSelectionTextHost`)
  and `SharedSelectionWebSurface` (through `SharedPageSelections`) report a person's highlight and draw the others'; `SharedSelectionText`
  quotes and finds a highlight in text the way the page script does. The library's selectable views do this on their own.
- **`PersonDart`** and `PersonDartView`: the one dart every person's pointer and highlight end is drawn with, their colour and name, with
  typing dots while they write or dictate a comment.
- **The supported agents are defined once (WOR-773).** `SupportedAgents` (`claude`, `codex`, `identity(for:)`, `isSupported(_:)`) and
  `AgentIdentity` (id, name, brand `color`, `pointer` colour, `markAsset`, `markKeepsColor`, `symbol`, `tagGlyph`, `markTile`) say
  who an agent is, with `AgentColor` for the colours (Foundation only, so a model layer can name an agent). `AgentMarks` finds the
  bundled mark files, `AgentMark` draws one and `AgentAvatarView` draws an agent's avatar, ringed while it acts. A
  `WidgetCollaborator` that is an agent carries its `agent` identity, so a plugin draws an agent exactly as the app does. Every
  place in the app that names or draws an agent reads it from here; no other definition of an agent's name, colour or mark remains.
- **Comments name their instance.** `PendingComment.instance` (whose instance, on what device) and `PendingComment.widget` (the widget
  kind, over `widgetType`) make `widgetId` an id the device and widget tools take; `PendingCommentsStore.instanceOwner` and
  `defaultInstanceOwner` stamp it when a comment is added.

## 2.13.0

- **ABI generation `15`.** A window of the app is now a first-class thing: theme, focus, the highlight and the composer target are kept
  per window, not once for the process. That changes the binary contract of existing symbols (below), so plugins built for SDK 2.0.0 to
  2.12.x (ABI 14 or older) must be rebuilt; a host on ABI 15 rejects them before calling their entry point. **No source changes are
  needed:** every changed signature keeps its old call form (`defaults:`, `window:` and `in:` take defaults), so a plugin that rebuilds
  against 2.13.0 compiles as it is.
- **Changed binary contract (source compatible).** `BrowserTabsStore.save(tabs:activeTabId:forKey:)` and `load(forKey:)` gain
  `defaults: UserDefaults = .standard`; `Work42SelectionDictation.register(_:dictate:)` gains `window:` (default `{ nil }`) and
  `dictateHighlight()` gains `in:` (default `nil`); `AnnotationRegistry.active` is computed from the focused window's selection, and
  `present(_:)` / `clear()` call the new `present(_:in:)` / `clear(in:)` with `nil`.
- **Per-window theme (WOR-758).** `ThemeRuntime` keeps a theme per scope next to the global one (`update(_:scope:)`, `current(scope:)`,
  `generation(scope:)`, `withScope(_:_:)`, `Notification.isThemeChange(for:)`); a window's views read their scope through
  `ThemeScopeTrait` / `EnvironmentValues.themeScope`, so each window draws with its own colours. Markdown, artifact and auto-height
  web views follow their scope. `BrowserWorkspace.scoped(_:scope:)`, `SignInCookieStore.install(_:onlyInto:)`, `WebSectionLiveView.dataStoreKey`
  and `WebSectionView.stableIdentifier(forKey:)` serve the same per-window use.
- **Shared window rules (WOR-759 to WOR-761).** `WindowFocus` (the key window, the last focused window kept while the app is in the
  background, the fallback on close), `ComposerTargets` (the target is the focused window's composer; registering never retargets), a
  per-window `AnnotationRegistry` (`activeWindow`, `focus`, `highlightUsedUp(in:)`) and `View.providesWindowFocusID()` /
  `EnvironmentValues.windowFocusID`, so Return, dictation, the Pencil and a comment on a highlight act only in the window the user is
  in. The Mac and the iPad follow the same rules.
- **Release builds compile on Swift 6.3 (WOR-763).** The optimizer crashed (signal 11, `EarlyPerfInliner`) on `ComposerTargets`'s
  implicit deinit in a Release build; it now has its own `@_optimize(none) deinit {}`.

## 2.12.1

- **ABI generation stays `14`.** No public symbol, type or init changed; plugins built for 2.12.0 and earlier 2.x releases need no
  rebuild.
- **`glassIconButton()` is one fixed circle** (WOR-729, WOR-739): the glass is drawn at `GlassMetrics.iconButtonDiameter` by a private
  button style, so every round icon button is the same size whatever its glyph (before, `.buttonStyle(.glass)` sized the glass from the
  label and its padding, and `sidebar.left` drew wider than `chevron.left`). The circle is 34 pt on iPad and 40 pt on the Mac, with a
  0.94 press scale. Systems before macOS / iPadOS 26 are unchanged.

## 2.12.0

- **ABI generation stays `14`.** Additions only: no stored property was added to an existing public type and no existing init or
  symbol changed, so plugins built for 2.11.x need no rebuild.
- **`Work42BrowserBacked`, `BrowserSurfaceDeclaration`, `BrowserSurface.resolveHeadless`, `BrowserSurface.releaseHeadless`**
  (WOR-644): a widget built on `BrowserSurface` can declare its surface (`browserSurface`), build its view from the declaration
  (`BrowserSurface(declaration)`), and let the host read its tabs without a view: while a device watches a session, the host
  builds the model from the declaration, caches it under the same scoped key a mounted surface uses, and lets go of it when no
  device watches and no view shows it. A widget that does not conform behaves exactly as before.
- **`ViewerContext.frontURL`, `BrowserWidgetModel.currentAddress`** (WOR-680): a browser widget's buttons are worked out for the
  person asking. While the Mac works a button out for another device, or runs one that device pressed, `frontURL` is that device's
  page; `currentAddress` is it when set and the Mac's own address otherwise. A widget that reads `currentAddress` where it read
  `urlDraft` answers for the right page with nothing else to do (linear42, github, jira do).
- **`BrowserTabViewer`, `BrowserWidgetModel.tabViewers`, `.onFrontTabChanged`, `.onTabsMutated`, `openTab(…activate:)`** (WOR-679):
  every browser-based widget's tab bar shows the others on each tab, and a host can share the tab list. The three properties
  are kept beside the model, not in it, so `BrowserWidgetModel` gains no stored property and the ABI generation stays `14`.
- **`.conversationLoadMore(_:)`, `ConversationLoadMore`, `ConversationRemoteLoad`** (WOR-642): a `ConversationView` whose older
  messages are kept by the host (the iPad's, where the Mac holds them) asks for the next page when the reader reaches the top,
  and the reader keeps their place when it arrives in front. It is an environment value rather than a `ConversationView`
  parameter: a stored property or a changed init would break every plugin built against an earlier SDK.

## 2.11.0

- **ABI generation stays `14`.** Additions only: no public symbol was removed and no stored property was added to an
  existing public type, so plugins built for 2.10.x need no rebuild. `ArtifactPreviewCard.SizeMode` keeps its place;
  `PreviewTileSizeMode` is a second name for it.
- **`PreviewTileCard`** (WOR-535): the artifact card's tile made general (a tilted slab with an SF Symbol, title,
  subtitle with an optional `subtitleColor`, an accessory and one primary glass button). `ArtifactPreviewCard` now draws it.
- **`ChatMetrics`** (WOR-470): one spacing system for a chat (side margin, turn and block gaps, reply line height,
  composer and card insets). `ConversationMetrics` reads from it; `avatarGap` is now 10 pt (was 8).
- **`CodePanel`, `CodePanelAction`, `ChangeCountsText`** (WOR-516, WOR-517): the design system's code card, with a header,
  accent-tinted buttons and green and red change counts.
- **Selectable tables** (WOR-478): Markdown tables render as selectable text in the prose run, and
  `ProseCopyText.plainText(of:range:)` copies them tab-separated.
- **`ConversationView`**: follows content growth while pinned, with a Latest pill (WOR-473); older pages keep the reader's
  place, measured from the bottom, and load one page per arrival at the top (WOR-553, WOR-554: `ConversationPaging`,
  `ConversationHold`, `ConversationPinning`); rows without a participant sit at the block gap inside a turn
  (`ConversationLayout.gapBefore`, WOR-557); a send while pinned follows without an animated scroll (WOR-558).
  `ConversationDiagnostics.timingSink` reports its own layout and scroll timings.
- **`ConversationMessageRow`** can caption another participant (WOR-545).

## 2.10.1

- **ABI generation stays `14`.** Documentation only; no API changed.
- **Plugin-creator skill documents `start_hook`** (WOR-433): a session type can set a setup command that runs once in a
  "Setup" terminal when a session starts, with its environment, failure handling and exit-code rules.

## 2.10.0

- **ABI generation stays `14`.** Additions only: no stored property was added to an existing public type, so plugins
  built for 2.9.0 need no rebuild.
- **`ConversationMessageRow`** (WOR-420): one message row for agent chat and meeting transcripts. Your own messages are
  a trailing accent card (up to 75% of the row); others get a chip-tinted 28 pt avatar, their name in their colour and
  the time on a run's first line. `ConversationMetrics` holds its measurements; day dividers read "Today · 9:30" and
  appear after 15-minute gaps.
- **`ConversationView` window**: page loads drop new triggers while one is in flight, and re-pin trims only after
  settling, which removes the bottom jitter and the hitches when scrolling back to the latest lines.
- **`Work42ActionButtonGroup` / `Work42ActionSegment`**: related action-area buttons share one extra-large glass
  capsule with circle (icon) or capsule (text) highlights.
- **Action-area menus open an `NSMenu`** (`Work42ActionMenuPresenter`), so a redraw mid-click no longer resets them.
- **`Work42WidgetActionPopovers`** (opt-in, found by conditional cast): a widget anchors a popover to one of its own
  action-area buttons. Hosts older than 2.10.0 ignore it.

## 2.9.0

- **ABI generation `14`.** Web popups open as tabs.

## 2.8.0

- **ABI generation `13`.** `SessionServices` and `WidgetBackgroundServices` gain a `tools` field, which grows each
  struct by one 40-byte existential (`WidgetBackgroundServices` 192 → 232 bytes, `SessionServices` 232 → 272, and
  `BrowserSurface`, which holds an optional `SessionServices`, 384 → 424) and changes both memberwise initializers. Plugins built for SDK 2.0.0 to 2.7.0 (ABI 12 or older) must be rebuilt; a host
  on ABI 13 rejects them before calling their entry point.
- **`WidgetToolService`.** `services.tools` (in a widget and in a background agent) calls Work42's own tools
  in-process: `listTools()` returns `[WidgetToolInfo]` (`server`, `name`, `description`, `inputSchema`) and
  `call(server:tool:arguments:session:)` runs one and returns its result as a `WidgetJSONValue`. Every Work42 tool is
  callable (`work42-session`, `work42-artifact`, `work42-terminal` and `work42-device`). `session` targets another
  session by id; `nil` runs the tool for the widget's own session, so a session-less surface such as Home must pass
  `session`. Plugin calls are not stage-gated: the workflow gate governs agent calls only. A failure throws
  `WidgetServiceError` with the tool's message and suggestion.
- **`SessionCreateContext.tools`.** An `onCreate` hook gets the same `WidgetToolService` (`SessionCreateContext` 136 → 176 bytes),
  so a plugin can seed another namespace or post an event without shelling out.
- **`UnavailableWidgetToolService`.** The default for hosts without tool support (previews, tests); every call throws a
  `WidgetServiceError` with a suggestion rather than returning data. Both initializers take `tools:` with this default,
  so existing construction sites keep compiling.
- **Browser widgets always show their state (WOR-400).** A browser widget with a single tab could stay on an endless
  loading wash. The first load of a view built off-screen is now started as soon as the view has a window and is
  visible (a single tab has no tab switch to retry it), and the 30 s "taking too long" notice covers that first load
  too. The loading indicator names the page ("Loading github.com…"). `BrowserSurface` shows "Opening …" while its URL
  provider or first tab is pending and, after 10 s, "Couldn't open …" with Retry; a provider that answers after a
  Retry no longer overrides it. A cached web view now sits in its own container per mount, so SwiftUI mounting the
  same cached view twice no longer lets the older mount's teardown empty the visible one (the cause of tiles that
  never loaded). `WebSectionLiveView.isHeld` is new (read-only). No stored property was added to a public
  struct: `BrowserSurface` stays 424 bytes and the ABI generation stays `13`, so plugins built for 2.8.0 need no rebuild.

## 2.7.0

- Retain ABI generation `12`; plugins built for SDK 2.0.0 to 2.6.4 remain binary-compatible. One additive public API.
- **`FindBar.accessory`.** `FindBar` takes an optional extra control, set with `.accessory { … }`, shown between the
  next-match chevron and the close button at the chevrons' 20 × 20 pt size. Work42's Terminal uses it for its
  "matching lines" filter toggle. Bars without an accessory render exactly as before.
- **Browser widgets, highlight-to-comment.** `BrowserSurface` shows the 42 `Work42CommentCapsule`, centred on the
  selection, instead of the accent `plus.bubble.fill` button that 2.4.0 replaced everywhere else. Plugin browser widgets
  now match the built-in Browser and markdown views once rebuilt; no widget code changes.

## 2.6.4

- Retain ABI generation `12`; plugins built for SDK 2.0.0 to 2.6.3 remain binary-compatible. No public API changes.
- **HTML artifact kit, offline exports.** The kit scripts draw their icons (the diagram toolbar and tile, the code card)
  from `_w42/sf/<name>.png`, which does not exist in an exported file. `sfURL(name)` in `w42-kit.js` and `w42-diagram.js`
  now reads `window.__w42SfData[name]` (a data URI the exporter injects) before any URL.
- **HTML artifact kit, print and PDF.** A printed page cannot scroll, so the diagram's minimum width and the sideways
  scroll of code blocks cut the page off (a wide diagram lost its right half in a PDF). `@media print` rules shrink a
  diagram to the page width, wrap code, and keep cards from splitting.

## 2.6.3

- Retain ABI generation `12`; plugins built for SDK 2.0.0 to 2.6.2 remain binary-compatible. No public API changes.
- **HTML artifact kit, diagrams.** A wide diagram is no longer scaled below 80% of its natural size. Mermaid draws labels
  at 16px, so a graph fitted into a narrow column had labels at about 9px beside 16.5px text; they now stay at about 12.8px
  or more and the diagram body scrolls sideways past that (Fit still shows the whole graph). Small diagrams are unchanged.
- **HTML artifact kit, code.** Code inside a card an author composed (a `wk-card` with a header div, or a bare `wk-card`)
  uses the code card's 14.5px mono instead of the 16.5px body size.
- **HTML artifact kit, rows.** In a flex row, a `wk-badge` or `wk-btn` next to taller content is vertically centred by
  default. An `items-*` utility on the row still wins, and a column (`flex-col`) is unchanged.

## 2.6.2

- Retain ABI generation `12`; plugins built for SDK 2.0.0 to 2.6.1 remain binary-compatible. No public API changes.
- **HTML artifact kit, page spacing.** Fragment artifacts are served as `<body><main id="w42-canvas-content">…</main>`, so
  the 2.6.1 page-level rhythm rules (`body > * + *`) only matched `<main>` itself and top-level blocks had no gap. They now
  match the children of both `body` and `#w42-canvas-content`: 16px between top-level blocks and cards, 8px after a
  heading. Still zero-specificity `:where()` rules, so any spacing utility wins.
- **Plugin template.** `skills/work42-plugin-creator/assets/plugin-template/plugin.yaml` declares `sdk_version: 2.6.2`
  (it was left at 2.5.0 by the 2.6.0 and 2.6.1 releases).

## 2.6.1

- Retain ABI generation `12`; plugins built for SDK 2.0.0 to 2.6.0 remain binary-compatible. No public API changes.
- **HTML artifact kit, icons.** The diagram toolbar and tile, the error card and toasts drew blank icons because the kit
  set `--sf` to a relative URL, which a stylesheet resolves against itself (`_w42/kit/_w42/sf/…`, a 404). The URL is now
  resolved against the page. A host's `window.__w42SfBase` still takes priority.
- **HTML artifact kit, code card.** A plain `<pre><code class="language-x">` becomes a card (icon tile, title from
  `data-title` or the language, language badge, copy button, padded body that scrolls sideways) that shares the diagram
  card's frame and header. A block inside an author's own card, a diagram, a document's prose or Mermaid is left alone.
- **HTML artifact kit, default spacing.** Cards are padded 20px, blocks in them 12px apart, a heading 8px from what
  follows, cards and page blocks 16px apart, and plain lists show markers with 6px between items. The rules are
  zero-specificity `:where()` rules, so any spacing utility an author writes wins; flush (`overflow-clip`) cards, flex and
  grid children and lists with a class are left alone.
- **HTML artifacts render at 110%.** `CanvasTheme.tokensCSS()` emits the type tokens (`--w42-f9`…`--w42-f32`), the control
  sizes (`--w42-h-*`) and the radii (`--w42-r-*`) at 110% of the native scale as plain values (body 16.5px), every fixed
  pixel size in the kit CSS is written at 110% (rounded to 0.5px), and the kit sets `html { font-size: 17.6px }` so
  rem-based Tailwind spacing follows. Nothing is computed at runtime. The native `DesignTokens` scale, the frozen legacy
  stylesheet, the spacing tokens, hairlines, shadows, blur radii and the device-mockup hardware are unchanged.

## 2.6.0

- Retain ABI generation `12`; plugins built for SDK 2.0.0 to 2.5.0 remain binary-compatible. Everything below is
  additive public API; the one changed declaration, `ChatBubble`, keeps its previous initializer.
- **`ConversationView`**: one scrolling conversation for the agent chat and the meeting transcript. It windows long
  conversations (only the newest page is laid out and older pages load automatically near the top, keeping the reader's
  place), follows new items only while the user is at the bottom, and shows a "Jump to latest" pill with the count of
  unseen items when they are not. Rows are built per item with a `ConversationRowContext`; `ConversationBubble` places
  a `ChatBubble` for it; `ConversationDateDivider` is the shared time divider.
- **Labels by actor count.** With one other actor a conversation is sides only. With three or more distinct actors
  (counted over the whole conversation) every run from a non-me actor shows a 32pt avatar, a coloured name and a time.
  The pure rules live in `ConversationLayout` and are unit tested.
- **`GlassAvatar`**: the one avatar look, a liquid-glass circle tinted with a single plain colour and the initials in
  that colour (a material fallback before macOS 26). `ChatBubble` now draws its header avatar with it, and gains an
  `avatarSize` initializer parameter (default 22, unchanged footprint).
- **Profile photos and who is signed in.** `GlassAvatar` gains an `imageURL` initializer: the photo is clipped to a
  circle inside the glass ring, loaded once per URL through the shared `GlassAvatarImageCache` (a failed URL is
  remembered and not retried), with the initials shown until it arrives or if it never does. `ConversationActor` gains
  an `imageURL`. In Work42PluginKit, `SessionServices.account` (computed, backed by `WidgetAccountRegistry`, which the
  host sets at startup; `WidgetAccountService.currentUser()` returns a `WidgetAccountUser` with display name, email and
  photo URL) lets a widget show "you". It is `nil` on hosts without it. `SessionServices` gets no stored property, so its
  layout (and every plugin built against an earlier SDK) is unchanged. **Privacy:** every installed plugin can now read
  the signed-in user's display name, email and profile photo URL. Plugins already run shell commands as the user, so
  this adds no new capability, but it is a new, explicit data surface.
- **`ConversationLabels`.** `ConversationView` takes `labels: .automatic` (default: avatars and names from three actors,
  never on my lines, as in the agent chat) or `.always` (every run labeled whatever the number of actors, mine included,
  with my label and avatar on the trailing side: the meeting transcript). `ConversationRowContext` gains `labelsMe`,
  with its previous initializer kept.
- **A mouse wheel now counts as the user scrolling.** The scroll probe also watches wheel events that land inside its
  scroll view (trackpad and scrollbar gestures keep using the live-scroll notifications), so a wheel scroll can unpin the
  view and load older pages.

## 2.5.0

- Retain ABI generation `12`; plugins built for SDK 2.0.0 to 2.4.1 remain binary-compatible. The source-level changes
  below affect only hosts that call the artifact, markdown or card APIs directly; no plugin, template or Work42 host
  code used the removed declarations.
- **A new design kit for artifacts and documents.** Preline UI 4.2 and Tailwind v4 replace the hand-built Web Kit.
  `Resources/kit/` carries vendored Preline, a Work42 theme that maps the type scale (`text-2xs` to `text-4xl`), the
  semantic colours, radii and shadows onto the app's `--w42-*` tokens (so light, dark and the system accent drive
  everything), the `wk-*` recipe layer (liquid-glass buttons, segmented control, fields, badges, cards, menus, toasts),
  a precompiled `w42-kit-full.css` and a reference gallery (`kit/w42-gallery.html`). Agents write Tailwind and Preline
  markup and `<i data-sf="…">` SF Symbols; the three kept components are `<w42-diagram>`, `<w42-mockup>` and
  `<w42-flutter-mockup>`, rebuilt on the kit. Artifacts saved before the kit keep rendering with a frozen copy of the
  old Web Kit (`kit/legacy/`).
- **Token-only theme.** `CanvasTheme.tokensCSS()` emits the `--w42-*` tokens (light on `:root`, dark on `.dark`, live
  accent, and a readable `--w42-on-accent`). `CanvasTemplate.composeKit` and `composeLegacy` build the artifact page;
  `ArtifactShellAssets` serves the kit files (`_w42/kit/*`, `_w42/legacy/*`) and `SFSymbolRenderer` (moved here from the
  app) draws SF Symbols as PNGs for `_w42/sf/<name>.png`.
- **Markdown documents on the kit**, with the comment capsule now the native SwiftUI `Work42CommentCapsule`, placed
  over the web view from the page's selection rect.
- **Artifact tiles.** `ArtifactPreviewCard` no longer previews the content: it is a tile (a tilted 3D object in the
  artifact's colour carrying its type icon, the title, and "Kind · age") on the design system's liquid-glass card
  surface, with a glass Open button and, when the host supplies `onExport`, an export button. New:
  `ArtifactCardAppearance`, `ArtifactExportFormat` (HTML, Markdown, PDF), `ArtifactExportButton` and
  `ArtifactExportPopover`. The host does the exporting.
- **The glass logo loader on web content.** The native web view loading and stalled overlays and the browser toolbar
  use `LoadingIndicator`; the kit's `.wk-loader` is its web twin, used by the device mockup.
- **Removed or changed public API** (none used by plugins or templates): `ArtifactPreviewCard.PreviewState`,
  `.state`, `.reloadToken` and `SizeMode.narrowThreshold` (the card takes an `ArtifactCardAppearance`);
  `CanvasTheme.css()` (use `tokensCSS()`, or `legacyCSS()` for the old output);
  `CanvasTemplate.compose(content:themeCSS:)` (use `composeKit` or `composeLegacy`). The old `w42-components.css/js`
  and `w42-gallery.html` resources are gone from the bundle root (the frozen copies live under `kit/legacy/`).
  `MarkdownResources.init` gained an optional `symbolPNG` parameter (source-compatible).

## 2.4.1

- Retain ABI generation `12`; no API changes.
- **The web view on screen is always the live view the host hands to `CachedWebSectionView`.** A host that rebuilt a
  cached view for the same tab used to leave the old web view showing while the new one, which the host's Refresh,
  Stop and address bar drive, never got a window; a view without a window holds loads back, so a page could appear
  never to load. The view is now identified by the live view it shows.
- Torn-down view actions, loads held for want of a window and their replay are logged at `notice` level (subsystem
  `com.work42.browser`, host names only) so a recurrence can be read from the system log.

## 2.4.0

- Retain ABI generation `12`; plugins built for SDK 2.0.0 to 2.3.1 remain binary-compatible. Every change below is
  additive, except that `CanvasTemplate.componentsJS` is deprecated and now empty (see the last item).
- **The Web Kit, rebuilt on Liquid Glass.** Artifacts and markdown surfaces share one stylesheet and one tag
  runtime. New `<w42-*>` tags cover controls (button, tabs, toolbar, chip, field, progress, spinner, disclosure,
  empty state), containers (card, group, list, metric, callout), overlays (popover, menu, dialog, sheet, toast,
  tooltip), spec and document pages (hero, table of contents, numbered section, acceptance criteria) and layout
  (`w42-stack`, `w42-cluster`), with automatic vertical rhythm. An invalid attribute value logs
  `w42 component error [<tag>]` and falls back to the tag's default instead of failing. `w42-gallery.html`, bundled
  as a resource, renders every family.
- **Plain HTML renders on the kit.** Unclassed buttons, inputs, tables, code, quotes and the rest take the kit's
  look through zero-specificity element defaults, so agent markup needs no styling of its own. Type now mirrors the
  native chat text: primary-colour paragraphs, a 16 px body at about 1.55 line height, the chat heading scale and
  system font smoothing.
- **Tokens.** `CanvasTheme.css()` emits 34 new colour tokens (labels, fills, table, field, glass, materials, chip
  and the 42 capsule tint), fixed metrics, and a shared motion set (`--w42-spring`, `--w42-ease`,
  `--w42-dur-fast|base|slow`, collapsed under `prefers-reduced-motion`). Translucent colours are written as
  `#rrggbbaa`, and `currentColorTokens()` carries every colour token into a live theme push.
- **One tag runtime.** `w42-components.js` now registers every tag, including `w42-code`, `w42-table`,
  `w42-mockup`, `w42-flutter-mockup` and the new `w42-diagram`, replacing the inline script the shell used to carry.
  `window.__w42.theme.apply` and `window.__w42FlutterMockup` behave as before. New `ArtifactShellAssets`
  accessors: `componentJSData()`, `componentJSAssetPath` and `galleryPath()`, plus
  `CanvasTemplate.componentLibraryJS()`.
- **A native comment capsule.** New `Work42CommentCapsule` (SwiftUI) is the 42 brand mark on tinted Liquid Glass,
  with a label that opens on hover and stays open, a spring pop-in and a press squish. It replaces the accent
  `plus.bubble.fill` button for highlight-to-comment, and `View.work42CentredOnSelection(_:gap:)` centres it above
  a selection. Matching `<w42-capsule label size>` tag for web content. The brand mark ships as the bundled
  resource `work42-mark42.png`.
- **Deprecated: `CanvasTemplate.componentsJS`.** The tag runtime moved into `w42-components.js`, so this
  constant is now an empty string kept only so existing references still link. Use `componentLibraryJS()`.

## 2.3.1

- Retain ABI generation `12`; no API changes.
- **A browser page that comes back on screen is checked and repainted.** When a cached page becomes visible again,
  or its view is hosted again (the Home page re-mounts its widgets when you return to it), a view whose state says
  the page is loaded but which holds no page loads its last address again, and a loaded page is repainted so it
  does not read blank. The repaint keeps the scroll position of the page's own scroll panes. Each return is
  logged to the unified log (subsystem `com.work42.browser`), with host names only.

## 2.3.0

- Retain ABI generation `12`; plugins built for SDK 2.0.0 to 2.2.0 remain binary-compatible. Every change below is
  additive.
- **Open in New Tab from the right-click menu.** Right-clicking a link in a widget's web view, when that widget
  owns the link, retitles WebKit's "Open Link in New Window" item to "Open in New Tab in <widget>" and puts it
  first. Choosing it opens the link through the widget's own link handler as a tab of its own, never as a popup
  window, so a link that stays in the current tab (see `isSamePage` in 2.2.0) can still be split off. Other
  popups, such as sign-in windows, behave as before. `WebLinkHandler` gains an overload with `ownsHere` and
  `title` (the existing initializer is unchanged); a host that does not supply them gets WebKit's menu.

## 2.2.0

- Retain ABI generation `12`; plugins built for SDK 2.0.0 and 2.1.0 remain binary-compatible. Every change below is
  additive.
- **Same-page links.** New optional `Work42Widget.isSamePage(_:as:)` (default `false`). When a link is clicked in a
  widget that owns it and the widget says it is the same page as the one shown, Open Link keeps it in the current tab
  instead of calling the widget's `linkIntents`.
- **A browser widget can no longer get stuck on the loader.**
  - `BrowserSurface` rebuilds its model and web views when its cache entry is torn down while it is on screen (a
    widget `deactivate()` around a session visit), and runs `configure` again for the rebuilt model. Before, it
    showed a spinner forever with no Refresh.
  - `WebSectionLiveView` gains `isTornDown` and ignores load, reload, retry, stop and keep-waiting once torn down;
    `BrowserSurfaceCache` never hands back a torn-down view.
  - One second after WebKit goes idle with the status still loading, the status is corrected from what the view
    shows (loaded with a page, failed with Retry without). A load waiting for a hidden view to get a window, and a
    slow load WebKit is still running, are left alone.

## 2.1.0

- Retain ABI generation `12`; plugins built for SDK 2.0.0 remain binary-compatible. Every change below is additive.
- **Web app compatibility.** Web-app views and the sign-in popups they open send Safari's own `Version/x Safari/605.1.15`
  user-agent token (the installed Safari's version), so providers that require a supported Safari (Atlassian Cloud)
  stop reporting an unsupported browser. Ephemeral and offscreen web views are unchanged.
- **Deterministic loading and recovery.** `WebSectionLiveView` ignores callbacks from superseded navigations, never
  shows a cancellation as a failure, offers "This page is taking too long" with Retry / Keep waiting after 30 seconds,
  and makes one bounded reload after a web content process crash. A POST is never replayed. New:
  `retry()`, `stopLoading()`, `keepWaiting()`, `isStalled`, `isUnresponsive`, `dismissUnresponsiveNotice()`,
  `didRecoverFromProcessTermination`. `reload()` loads the intended address when nothing is committed yet.
  `WebSectionStatus` is unchanged.
- **Cached state on return.** A cached web section probes responsiveness once when it becomes visible again (five-second
  timeout) and otherwise leaves the page alone; nothing runs while hidden.
- **Address bar search.** New public `BrowserAddressResolver.resolve(_:)`: addresses load directly (http for
  localhost and loopback, https otherwise), phrases become an encoded Google search, unsupported schemes resolve to
  nil. `BrowserWidgetModel.navigateToDraft()` uses it, so every widget on the shared chrome gets it.
- **History.** App web sections enable the native back/forward swipe; the address field keeps an unsubmitted draft
  across page URL changes and shows the right tab's address and history state when rebound.
- `BrowserChromeRow` gains `onStop` (Refresh becomes Stop while loading); `makeWebWidgetChrome` gains `onStop` and
  `webStatus`. All have defaults.

## 2.0.0

- **ABI generation `12`.** `Work42UI` and `Work42PluginKit` are built with Swift library evolution and ship a
  compiler-independent `.swiftinterface`, so a plugin builds with the Swift compiler that built the app **or any
  newer one** (the app used to ship only binary `.swiftmodule`s, which only the exact same compiler could import,
  so plugins failed to build on Macs with a newer Xcode). Plugins built for ABI `11` do not load: reinstall them
  (`work42 plugin install <source>`).
- **Breaking:** `Work42UI` no longer re-exports MarkdownUI or Yams, and `MarkdownUI.Theme.work42` / `.flow42` are
  no longer public, so the plugin contract holds only Work42 types and MarkdownUI/Yams can be upgraded without
  breaking built plugins. Migration:
  - `Markdown(text).markdownTheme(.work42)` → `Work42MarkdownText(text)` (`theme: .flow42` for the alias).
  - `YAMLDecoder().decode(T.self, from: yaml)` → `Work42YAML.decode(T.self, from: yaml)`.
  - `YAMLEncoder().encode(value)` → `Work42YAML.encode(value)`.
  - `Yams.load(yaml: text)` → `Work42YAML.load(text)`.
  - Plugins that need other MarkdownUI or Yams API should render through `MarkdownPreview` /
    `Work42MarkdownDocument`, or open an issue for the missing capability.
- Add `Work42MarkdownText`, `Work42MarkdownTheme` and `Work42YAML`. The host app additionally uses
  `@_spi(Work42Host)` `Work42ParsedMarkdown` and the `init(parsed:theme:bodyFontSize:resolvesLocalFileImages:)`
  initializer; they are not part of the plugin contract.
- The minimum plugin compiler is Swift 6.2 (it must know `-default-isolation`); the interface also records the Swift that
  built the app in its `// swift-compiler-version:` header. Older compilers fail up front with a message naming both.
- Add a `Work42UITests` test target.

## 1.3.0

- Retain ABI generation `11`; plugins built for SDK 1.0.0, 1.1.0 and 1.2.0 remain binary-compatible. This
  release adds documentation, fixes and pinned layouts; it changes no public symbol's layout.
- Document the manifest field `requires` (plugin dependencies), the session-type field `widgets` (the widgets
  its sessions have), `work42 plugin install --path <subdir>`, the `## Prerequisites` skill convention with
  `~/.work42/bin` as the install target for plugin CLIs, the `<plugin>-setup` skill convention for installing them, and
  deregister-then-remove semantics.
- The plugin template and the plugin-creator example widget skill gain `requires: []` and a Prerequisites stub.
- Artifact web views (`WebAppCatalog.artifact(url:)`) no longer paint a background of their own. The canvas
  theme still paints the page background of ordinary artifacts, so they look the same; a page whose `html` and
  `body` are transparent (the meet42 brief and summary) now shows the pane behind it. Other web views (browser,
  Jira, GitHub) are unchanged. No public API change.
- `LinkPolicyProxy` implements every delegate method itself: it forwards while the caller is alive and applies
  WebKit's defaults otherwise (default handling for authentication challenges, allow for navigation responses,
  cancel answers for JavaScript panels and the file picker, no-op for notifications). This fixes
  `doesNotRecognizeSelector` aborts when SwiftUI released the caller during a page load.
- `PublicLayoutStabilityTests` pins the layout of every public struct widgets receive or embed
  (`WidgetBackgroundServices`, `SessionServices` and others), so a stored property added by accident fails the
  test instead of crashing widgets built against another SDK.

## 1.2.0

- Retain ABI generation `11`; plugins built for SDK 1.0.0 and 1.1.0 remain binary-compatible. This
  release only adds symbols.

- Add `WebSectionLiveView.setInterceptAllLinks(_:)`. `BrowserSurface` turns it on whenever the host provides a
  link router, so every web link click (`http`, `https`, `work42`; not `mailto:` or fragments in the current
  document) is offered to the router, including in-page single-page-app clicks, and the host's Open Link
  decides where it opens. A click the router declines is replayed in the page, so the app routes in place as
  before. Option-click always navigates in place. `WidgetLinkRouter.patterns` is kept but no longer used.
  Adds symbols only.

- Add `EnvironmentValues.widgetSessionServices`, set by the host around every plugin widget.
  `BrowserSurface` falls back to it when no `services:` is passed, so highlight-to-comment works
  in every browser widget without per-widget wiring. An explicit `services:` still wins. The
  environment is read inside an internal view, so the public `BrowserSurface` keeps its 384-byte layout
  and widgets built against SDK 1.0/1.1 keep working. (A first version stored the `@Environment` on
  `BrowserSurface` itself, growing it to 624 bytes; widgets built against either SDK crashed when loaded
  by an app with the other.)
- Add `EnvironmentValues.widgetLinkRouter` (`WidgetLinkRouter`) and `WebSectionLiveView.setLinkRouter(_:)`
  / `load(_:)`. A browser widget's web views offer a clicked link (and `target=_blank` / `window.open`
  popups, but never same-document anchors, redirects or script navigations) to the host before
  navigating in place; returning true cancels the navigation. `BrowserSurface` installs the
  environment router on every web view it shows. Content hosts that set `onOpenLink` are unchanged.
  Adds symbols only.
- `ArtifactSnapshotRenderer.render(url:coalescingKey:options:)` takes `Options` (width, height cap,
  `trimsToContentEdge`). The default, `.preview`, is the existing 760pt / 600pt-capped look;
  `.fullPage(width:)` captures the whole page, cropped to where its content ends.
  `render(url:coalescingKey:)` remains as its own overload (a defaulted parameter would have removed
  that symbol).
- Add `PublicLayoutStabilityTests`, pinning the in-memory size of the public structs widgets embed by
  value. Work42PluginKit is not built with library evolution, so changing one is an ABI break.

## 1.1.0

- Add the canonical `work42-plugin-creator` skill, references, and plugin
  template for agent-driven plugin creation and maintenance.
- Align generated plugin manifests with manifest schema v2.
- Retain ABI generation `11`; plugins built for SDK 1.0.0 remain
  binary-compatible.

## 1.0.0

- Initial public `Work42PluginKit` and `Work42UI` release.
- Establish ABI generation `11`.
