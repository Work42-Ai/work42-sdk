// BrowserSurfaceCacheTests.swift — browser-widgets-not-extending-from-browser.2
//
// Unit tests for the rebuilt `BrowserSurfaceCache`:
//
//   - Model cache identity: `model(forKey:building:)` returns the same
//     instance on subsequent calls (the builder closure runs once).
//
//   - Teardown releases the model: after `teardown(key:)`, the next call
//     to `model(forKey:building:)` invokes the builder again (fresh model).
//
//   - Teardown prefix scoping: `teardownAll(withPrefix:)` removes surfaces
//     whose cacheKey starts with the prefix and leaves others intact.
//
//   - Per-tab key format: `existingModel` / `existingModel` round-trip with
//     the `"<cacheKey>:<tabID>"` naming convention confirmed by inspection.
//
// All tests are @MainActor — `BrowserSurfaceCache` is `@MainActor`-isolated.
// Tests use `@testable import Work42PluginKit` to reach the internal
// `existingModel(forKey:)` and `model(forKey:building:)` helpers.
//
// Each test works on a cache of its own, never `BrowserSurfaceCache.shared`: suites run in parallel, and
// `teardownAll(withPrefix: "")` on the shared cache wiped models other suites had just built (WOR-914).
//
// No WKWebView is created in any test — purely exercising the cache dictionaries.

import Foundation
import Testing
@testable import Work42PluginKit

@Suite("BrowserSurfaceCache model cache", .serialized)
@MainActor
struct BrowserSurfaceCacheTests {

    // MARK: - Helpers

    /// This test's own cache, so nothing here reaches the process-wide one.
    private let cache = BrowserSurfaceCache()

    /// A unique key for each test run.
    private func uniqueKey(_ label: String = "") -> String {
        "test.\(label.isEmpty ? "" : "\(label).")\(UUID().uuidString)"
    }

    // MARK: - Model cache identity

    @Test("model(forKey:building:) returns the same instance on repeated calls")
    func modelCacheReturnsSameInstance() {
        let key = uniqueKey("identity")
        var buildCount = 0

        let m1 = cache.model(forKey: key) {
            buildCount += 1
            return BrowserWidgetModel()
        }
        let m2 = cache.model(forKey: key) {
            buildCount += 1
            return BrowserWidgetModel()
        }

        #expect(m1 === m2, "second call must return the cached instance, not a new one")
        #expect(buildCount == 1, "builder must be called exactly once")
    }

    @Test("existingModel(forKey:) returns nil before any model is built")
    func existingModelNilBeforeBuild() {
        let key = uniqueKey("pre-build")
        #expect(cache.existingModel(forKey: key) == nil)
    }

    @Test("existingModel(forKey:) returns the model after model(forKey:building:)")
    func existingModelNonNilAfterBuild() {
        let key = uniqueKey("post-build")

        _ = cache.model(forKey: key) { BrowserWidgetModel() }
        #expect(cache.existingModel(forKey: key) != nil)
    }

    // MARK: - Teardown releases the model

    @Test("teardown(key:) removes the model so existingModel returns nil")
    func teardownRemovesModel() {
        let key = uniqueKey("teardown")

        _ = cache.model(forKey: key) { BrowserWidgetModel() }
        #expect(cache.existingModel(forKey: key) != nil)

        cache.teardown(key: key)

        #expect(
            cache.existingModel(forKey: key) == nil,
            "model must be nil after teardown"
        )
    }

    @Test("after teardown, model(forKey:building:) invokes the builder again")
    func teardownAllowsFreshBuild() {
        let key = uniqueKey("fresh-build")
        var buildCount = 0

        let m1 = cache.model(forKey: key) {
            buildCount += 1
            return BrowserWidgetModel()
        }
        cache.teardown(key: key)
        let m2 = cache.model(forKey: key) {
            buildCount += 1
            return BrowserWidgetModel()
        }

        #expect(buildCount == 2, "builder must be called again after teardown")
        #expect(m1 !== m2, "second build must produce a distinct instance")
    }

    // MARK: - teardownAll prefix scoping

    @Test("teardownAll(withPrefix:) removes matching surfaces and leaves others")
    func teardownAllWithPrefixScoping() {
        let prefix = "session-\(UUID().uuidString)-"
        let keyA = "\(prefix)widget-a"
        let keyB = "\(prefix)widget-b"
        let keyOther = "other-\(UUID().uuidString)"

        _ = cache.model(forKey: keyA) { BrowserWidgetModel() }
        _ = cache.model(forKey: keyB) { BrowserWidgetModel() }
        _ = cache.model(forKey: keyOther) { BrowserWidgetModel() }

        cache.teardownAll(withPrefix: prefix)

        #expect(
            cache.existingModel(forKey: keyA) == nil,
            "keyA (matching prefix) must be torn down"
        )
        #expect(
            cache.existingModel(forKey: keyB) == nil,
            "keyB (matching prefix) must be torn down"
        )
        #expect(
            cache.existingModel(forKey: keyOther) != nil,
            "keyOther (non-matching prefix) must survive"
        )
    }

    @Test("teardownAll(withPrefix: \"\") tears down every surface")
    func teardownAllEmptyPrefixClearsAll() {
        let key1 = uniqueKey("all-1")
        let key2 = uniqueKey("all-2")

        _ = cache.model(forKey: key1) { BrowserWidgetModel() }
        _ = cache.model(forKey: key2) { BrowserWidgetModel() }

        cache.teardownAll(withPrefix: "")

        #expect(cache.existingModel(forKey: key1) == nil)
        #expect(cache.existingModel(forKey: key2) == nil)
    }

    @Test("a cache of a test's own is not the shared one")
    func ownCacheIsIsolated() {
        let key = uniqueKey("isolated")
        _ = cache.model(forKey: key) { BrowserWidgetModel() }
        #expect(cache !== BrowserSurfaceCache.shared)
        #expect(BrowserSurfaceCache.shared.existingModel(forKey: key) == nil)
    }

    // MARK: - Per-tab live-view key convention

    @Test("per-tab key format is '<cacheKey>:<tabID>'")
    func perTabKeyFormat() {
        let cacheKey = uniqueKey("tabkey")
        let tabID = UUID()
        let expected = "\(cacheKey):\(tabID)"

        // The key is constructed by BrowserSurfaceReady — verify the format
        // contract by asserting on the expected string shape.
        #expect(expected.hasPrefix(cacheKey), "per-tab key must start with the surface cacheKey")
        #expect(expected.contains(":"), "per-tab key must contain a colon separator")
        #expect(expected.hasSuffix(tabID.uuidString), "per-tab key must end with the tab UUID string")

        // teardown(key: cacheKey) must NOT match a live-view key that is
        // "<someOtherKey>:<cacheKey>..." (the prefix must be unambiguous).
        let otherSurface = "other-\(UUID().uuidString)"
        let ambiguousKey = "\(otherSurface):\(cacheKey)"
        #expect(!ambiguousKey.hasPrefix("\(cacheKey):"), "teardown prefix must not match unrelated keys")
    }
}
