// PublicLayoutStabilityTests.swift — the in-memory size of every public struct a widget embeds BY VALUE.
//
// Before SDK 2.0.0 (ABI generation 12) Work42PluginKit was not built with library evolution, so the size and layout of a
// public struct were compiled into every widget that used it (the widget allocated, copied and destroyed it itself). Adding or
// removing a stored property then silently broke every widget built against the old SDK, and every widget built against the
// new one broke in an app that shipped the old: the host loaded the dylib, the widget released memory at the wrong offset,
// and the app died with a bad release.
//
// That is exactly what happened when `BrowserSurface` gained an `@Environment` stored property
// (384 -> 624 bytes): Work42 and Work42 QA share ~/.work42/widgets but embed different SDKs, and both crashed in
// `outlined destroy of BrowserSurface`.
//
// The module is built with library evolution now and none of these structs is `@frozen`, so a plugin built against the
// `.swiftinterface` reads each size from the type's value witness at run time. The pins stay as a tripwire for accidental
// growth, and they are only stable when the struct holds nothing whose storage SwiftUI decides (`@State`, `@Environment`).
// If one fails, do NOT just update the number: find what changed, and move state SwiftUI sizes somewhere widgets don't embed
// (an internal view, a class, the environment). `BrowserSurface`'s 3.0.0 pin was reset to 760 for that reason (see below).

import SwiftUI
import Testing
@testable import Work42PluginKit

@Suite("Public struct layout is ABI (ABI generation 11)")
struct PublicLayoutStabilityTests {

    // ABI generation 13 (SDK 2.8.0): `BrowserSurface` holds an optional `SessionServices`, which grew by the 40-byte
    // `tools` existential: 384 -> 424. Widgets built for ABI 12 or older are rejected by the loader.
    // ABI generation 16 (SDK 2.14.0): `SessionServices` gained `actor` and `collaboration`: 424 -> 536.
    // ABI generation 17 (SDK 2.16.0): `SessionServices` gained `files` and `platform` (two 40-byte existentials): 536 -> 616.
    // Widgets built for ABI 16 or older are rejected by the loader.
    // SDK 3.0.0: `SessionServices` had grown to 624 after that pin (WOR-825 added `stream` and the host-pushed stream
    // service), so this assertion was red; 3.0.0 is the deliberate break (every 2.x plugin is rebuilt once), so the
    // pins are reset to what 3.0.0 ships: 616 -> 776. From here on a 3.x release must not change them.
    //
    // Xcode 27.2: 776 -> 760. `BrowserSurface` held a `@State`; in this library-evolution module that `@State` takes 32 bytes
    // on the Xcode 27.2 SDK (a look-alike struct without it measures 760, with it 792), where 776 was measured earlier, so the
    // pin depended on the toolchain. The `@State` now lives in the internal `BrowserSurfaceStateReader`, so the struct holds
    // only its five own fields (88 + 16 + 16 + 624 + 16 = 760) and measures the same on every toolchain. A widget does not
    // read this number: it gets the size from `BrowserSurface`'s value witness at run time (the module is built with library
    // evolution and the struct is not `@frozen`).
    @Test("BrowserSurface keeps the layout widgets built against this ABI generation expect")
    func browserSurface() {
        #expect(MemoryLayout<BrowserSurface>.size == 760)
        #expect(MemoryLayout<BrowserSurface>.alignment == 8)
    }

    @Test("the other public structs widgets embed are unchanged")
    func otherPublicStructs() {
        #expect(MemoryLayout<BrowserSurfaceSpec>.size == 88)
        #expect(MemoryLayout<WebSelection>.size == 88)
        #expect(MemoryLayout<WidgetHeaderLabel>.size == 120)
        // ABI generation 16 (SDK 2.14.0): `WidgetIntentSpec` gained `requires`, `audience`, `agents` and the three per-viewer closures: 240 -> 320.
        #expect(MemoryLayout<WidgetIntentSpec>.size == 320)
        #expect(MemoryLayout<WidgetLinkIntentSpec>.size == 24)
        #expect(MemoryLayout<ResolvedAnnotation>.size == 32)
        #expect(MemoryLayout<WidgetPillAppIcon>.size == 32)
        #expect(MemoryLayout<WidgetPillActionButtonStyle>.size == 16)
        // ABI generation 16 (SDK 2.14.0): `InstanceKey` is two strings and an optional string.
        #expect(MemoryLayout<InstanceKey>.size == 48)
    }

    // Added with WOR-70, measured at SDK 1.2.0 (ABI generation 11). `WidgetBackgroundServices` is what a widget's
    // background agent is handed and keeps (the Oct 3 `CalendarDetectionAgent` crash was in its copy), and
    // `SessionServices` is what every widget keeps for its session.
    @Test("the services and value types widgets receive and keep are unchanged")
    func servicesAndValueTypes() {
        // ABI generation 13 (SDK 2.8.0): each gained `tools` (one 40-byte existential): 192 -> 232, 232 -> 272.
        #expect(MemoryLayout<WidgetBackgroundServices>.size == 272)
        // ABI generation 16 (SDK 2.14.0): `SessionServices` gained `actor` (a struct) and `collaboration` (an existential): 272 -> 384.
        // ABI generation 17 (SDK 2.16.0): `SessionServices` gained `files` and `platform` (two 40-byte existentials): 384 -> 464.
        // `WidgetBackgroundServices` gained `files` (one): 232 -> 272.
        // SDK 3.0.0: reset to the shipped layout (see `browserSurface`): 464 -> 624. Frozen for every 3.x release.
        #expect(MemoryLayout<SessionServices>.size == 624)
        #expect(MemoryLayout<WidgetFileEntry>.size == 40)
        #expect(MemoryLayout<NoopWidgetFileService>.size == 0)
        #expect(MemoryLayout<SystemWidgetPlatformService>.size == 0)
        #expect(MemoryLayout<UnavailableWidgetToolService>.size == 0)
        #expect(MemoryLayout<NoopWidgetSessionActivityService>.size == 0)
        #expect(MemoryLayout<WidgetServiceError>.size == 32)
        #expect(MemoryLayout<WidgetShellResult>.size == 36)
        #expect(MemoryLayout<WidgetLinkRouter>.size == 32)
        #expect(MemoryLayout<WidgetMinSize>.size == 16)
        #expect(MemoryLayout<WidgetIntentMenuOption>.size == 49)
        #expect(MemoryLayout<WidgetPillMetadata>.size == 48)
        // ABI generation 13 (SDK 2.8.0): `SessionCreateContext` gained `tools` (one 40-byte existential): 136 -> 176.
        #expect(MemoryLayout<SessionCreateContext>.size == 176)
    }

    // A generic view is embedded with the widget's own type arguments; `EmptyView` pins the shell's own storage.
    @Test("the pill accessory shell keeps its own storage")
    func pillAccessoryShell() {
        #expect(MemoryLayout<WidgetPillAccessoryShell<EmptyView, EmptyView>>.size == 64)
    }

    // Not pinned, on purpose: `WidgetSessionServicesKey`, `WidgetCacheScopeKey` and `WidgetLinkRouterKey` are
    // `EnvironmentKey` namespaces with only static members. A widget never holds one, so they have no stored layout.
}
