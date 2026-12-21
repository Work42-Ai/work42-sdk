// WebSectionRemountPolicy.swift — when a page that was given up comes back, and how often it may try (0.0.50 follow-up).
//
// `WebViewIdleReaper` frees a page nobody shows (its WKWebView is deallocated, its tab and address stay). Coming back to the app, or
// to the tab, must bring the page back by itself, and Reload must rebuild it: a released page is never an empty tile with a dead
// Reload. This file is the one place that decides WHEN, so the time-based logic can be turned back on by changing one number.
//
// THE ONE NUMBER: `inactivityThreshold`, seconds, `work42.pageRemountInactivitySeconds` in `UserDefaults`, default 0.
//   * It is how long a page must have gone unseen before the app lets go of it and, with it, before a page that is on screen again
//     and looks blank or failed is rebuilt on its own: "the automatic release / remount only applies after this much inactivity".
//   * 0 (today): no waiting beyond the release grace (`WebViewIdleReaper.defaultReleaseGrace`, 10 s). Hidden pages go after the
//     grace and every page that is gone or failed is rebuilt the moment it is shown again.
//   * Above 0: the reaper keeps a hidden page until it has been unseen for at least that long (the release grace still applies; the
//     longer of the two wins), and a page that still exists when its tile is shown again is kept as it is and never reloaded for
//     being shown, unless it was unseen for that long. A page that no longer exists is always rebuilt (there is nothing to keep).
//
// The value is read at the moment of each decision, never cached, so a change of the default (or a test's override) applies at once.

import Foundation
#if canImport(AppKit)
import AppKit
#else
import UIKit
#endif

/// Decides whether a page that is shown again is kept, rebuilt or reloaded, and for how long the reaper must wait. Pure: every input is
/// a parameter, so it is tested without a window.
public enum WebSectionRemountPolicy {

    /// The `UserDefaults` key (seconds, 0 or more) of the inactivity threshold. Unset or negative means 0.
    public static let inactivityDefaultsKey = "work42.pageRemountInactivitySeconds"

    /// Today's value: no inactivity needed. Change THIS (or set the defaults key) to bring the time-based behaviour back.
    public static let defaultInactivityThreshold: Duration = .zero

    /// A value that stands in for the defaults key; tests and a Remote Config hook set it. Nil: read `UserDefaults.standard`.
    nonisolated(unsafe) public static var thresholdOverride: Duration?

    /// The threshold in force now: the override, else the defaults key, else `defaultInactivityThreshold`. Read at decision time.
    public static var inactivityThreshold: Duration {
        if let thresholdOverride { return max(.zero, thresholdOverride) }
        let seconds = UserDefaults.standard.double(forKey: inactivityDefaultsKey)
        return seconds > 0 ? .seconds(seconds) : defaultInactivityThreshold
    }

    /// Posted when the app comes to the front (macOS `didBecomeActive`, iPadOS `didBecomeActive`): one of the "shown again" signals.
    public static var appBecameActive: Notification.Name {
        #if canImport(AppKit)
        NSApplication.didBecomeActiveNotification
        #else
        UIApplication.didBecomeActiveNotification
        #endif
    }

    /// What to do with a tile that is shown again.
    public enum Decision: Equatable, Sendable {
        /// The page is there and fine: show it as it is.
        case reshow
        /// Build the page again (or reload it) at its address now.
        case remount
    }

    /// The decision for a tile shown again. `pageExists`: a live page is mounted for it. `looksBroken`: that page failed to load, is
    /// torn down or reads blank. `unseenFor`: how long no window showed it.
    /// - A page that does not exist is always rebuilt: there is nothing to keep.
    /// - A page that exists is rebuilt only when it looks broken AND it was unseen for at least the threshold (0: always).
    public static func decide(
        pageExists: Bool, looksBroken: Bool, unseenFor: Duration, threshold: Duration = inactivityThreshold
    ) -> Decision {
        guard pageExists else { return .remount }
        return looksBroken && unseenFor >= threshold ? .remount : .reshow
    }

    /// How long the reaper must wait before it may give up a page that has been unseen for `unseenFor`: the release grace, or until
    /// the page has been unseen for the threshold, whichever is later. Zero when the page may go now.
    public static func remainingBeforeRelease(
        unseenFor: Duration, grace: Duration, threshold: Duration = inactivityThreshold
    ) -> Duration {
        max(.zero, max(grace, threshold) - unseenFor)
    }
}

/// Bounded, backed-off automatic retries for ONE page: a page that fails to load is retried a few times with growing delays, shows its
/// error with a working Reload, and is never rebuilt in a tight loop. A person's own Reload always runs and starts the count again.
public struct WebSectionRemountGovernor: Sendable, Equatable {

    /// Automatic attempts in a row before it stops and leaves the error to Reload.
    public static let maxAutomaticAttempts = 3
    /// The wait before attempt n (1-based): 2 s, 4 s, 8 s.
    public static func backoff(forAttempt attempt: Int) -> Duration { .seconds(2 << max(0, min(attempt, 10) - 1)) }
    /// Two requests this close together are one (the shown-again signals come in bursts: app active, window un-occluded, tile mounted).
    public static let debounce: Duration = .milliseconds(300)

    public private(set) var attempts = 0
    private var lastAttempt: ContinuousClock.Instant?

    public init() {}

    public enum Verdict: Equatable, Sendable {
        /// Go ahead.
        case allow
        /// Too soon after the last attempt (a burst of signals, or still backing off): ask again after `wait`.
        case wait(Duration)
        /// Enough automatic attempts: leave it to the person's Reload.
        case exhausted
    }

    /// Asks to make an automatic attempt now. `allow` counts it.
    public mutating func requestAutomatic(now: ContinuousClock.Instant = .now) -> Verdict {
        guard attempts < Self.maxAutomaticAttempts else { return .exhausted }
        if let lastAttempt {
            let required = attempts == 0 ? Self.debounce : Self.backoff(forAttempt: attempts)
            let waited = now - lastAttempt
            if waited < required { return .wait(required - waited) }
        }
        attempts += 1
        lastAttempt = now
        return .allow
    }

    /// The page loaded, or the person pressed Reload: the count starts again.
    public mutating func reset() {
        attempts = 0
        lastAttempt = nil
    }
}
