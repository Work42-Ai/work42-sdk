// WebSectionRemountPolicyTests.swift — the one number that turns the time-based remount logic back on, and the retry bounds.

import Foundation
import Testing
@testable import Work42UI

@Suite("WebSectionRemountPolicy and its retry governor", .serialized)
struct WebSectionRemountPolicyTests {

    @Test("the default threshold is 0 and the defaults key is documented")
    func defaultIsZero() {
        let saved = WebSectionRemountPolicy.thresholdOverride
        WebSectionRemountPolicy.thresholdOverride = nil
        defer { WebSectionRemountPolicy.thresholdOverride = saved }
        UserDefaults.standard.removeObject(forKey: WebSectionRemountPolicy.inactivityDefaultsKey)
        #expect(WebSectionRemountPolicy.inactivityDefaultsKey == "work42.pageRemountInactivitySeconds")
        #expect(WebSectionRemountPolicy.inactivityThreshold == .zero)
        UserDefaults.standard.set(45.0, forKey: WebSectionRemountPolicy.inactivityDefaultsKey)
        defer { UserDefaults.standard.removeObject(forKey: WebSectionRemountPolicy.inactivityDefaultsKey) }
        #expect(WebSectionRemountPolicy.inactivityThreshold == .seconds(45), "read at decision time, never cached")
        WebSectionRemountPolicy.thresholdOverride = .seconds(7)
        #expect(WebSectionRemountPolicy.inactivityThreshold == .seconds(7))
    }

    @Test("a page that is gone is always rebuilt, whatever the threshold")
    func goneIsRebuilt() {
        for threshold in [Duration.zero, .seconds(30), .seconds(3600)] {
            #expect(WebSectionRemountPolicy.decide(pageExists: false, looksBroken: false, unseenFor: .zero, threshold: threshold) == .remount)
        }
    }

    @Test("threshold 0: a page that exists and looks broken is rebuilt at once; a healthy one is kept")
    func zeroThreshold() {
        #expect(WebSectionRemountPolicy.decide(pageExists: true, looksBroken: true, unseenFor: .zero, threshold: .zero) == .remount)
        #expect(WebSectionRemountPolicy.decide(pageExists: true, looksBroken: false, unseenFor: .seconds(999), threshold: .zero) == .reshow)
    }

    @Test("threshold above 0: a short absence keeps the page as it is, a long one rebuilds a broken one")
    func positiveThreshold() {
        #expect(WebSectionRemountPolicy.decide(pageExists: true, looksBroken: true, unseenFor: .seconds(5), threshold: .seconds(30)) == .reshow)
        #expect(WebSectionRemountPolicy.decide(pageExists: true, looksBroken: true, unseenFor: .seconds(30), threshold: .seconds(30)) == .remount)
        #expect(WebSectionRemountPolicy.decide(pageExists: true, looksBroken: false, unseenFor: .seconds(300), threshold: .seconds(30)) == .reshow)
    }

    @Test("the reaper waits for the longer of the grace and the threshold")
    func releaseWait() {
        #expect(WebSectionRemountPolicy.remainingBeforeRelease(unseenFor: .seconds(4), grace: .seconds(10), threshold: .zero) == .seconds(6))
        #expect(WebSectionRemountPolicy.remainingBeforeRelease(unseenFor: .seconds(4), grace: .seconds(10), threshold: .seconds(60)) == .seconds(56))
        #expect(WebSectionRemountPolicy.remainingBeforeRelease(unseenFor: .seconds(61), grace: .seconds(10), threshold: .seconds(60)) == .zero)
    }

    @Test("the governor debounces a burst, backs off, stops after the bound, and starts over on reset")
    func governorBounds() {
        var governor = WebSectionRemountGovernor()
        let t0 = ContinuousClock.now
        #expect(governor.requestAutomatic(now: t0) == .allow)
        // The burst of shown-again signals right after: one attempt, not several.
        if case .wait = governor.requestAutomatic(now: t0 + .milliseconds(50)) {} else { Issue.record("a signal inside the debounce must wait") }
        #expect(governor.attempts == 1)
        // The next attempt waits out the backoff (2 s) after the first.
        #expect(governor.requestAutomatic(now: t0 + .seconds(2)) == .allow)
        if case .wait = governor.requestAutomatic(now: t0 + .seconds(3)) {} else { Issue.record("inside the 2nd backoff (4 s) it must wait") }
        #expect(governor.requestAutomatic(now: t0 + .seconds(6)) == .allow)
        #expect(governor.attempts == WebSectionRemountGovernor.maxAutomaticAttempts)
        #expect(governor.requestAutomatic(now: t0 + .seconds(3600)) == .exhausted, "never a fourth, however late")
        governor.reset()
        #expect(governor.requestAutomatic(now: t0 + .seconds(3601)) == .allow, "the person's Reload starts the count again")
    }
}
