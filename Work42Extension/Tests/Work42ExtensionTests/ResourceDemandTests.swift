// ResourceDemandTests.swift — `extension.trim` / `extension.restore` (WOR-1137).
//
// Work42 asks an extension to release its heavy resources while nothing uses them and to bring them back. The runtime answers
// once per change, ignores a request older than one it has answered, and only widgets that opt in are asked.

import Foundation
import SwiftUI
import Testing
import Work42PluginKit
@testable import Work42Extension

@MainActor
private final class TrimmableWidget: Work42Widget, Work42WidgetResourceDemand {
    let id = "heavy"
    let title = "Heavy"
    let icon = "memorychip"
    let linkIntents: [WidgetLinkIntentSpec] = []
    var trims = 0
    var restores = 0
    func makeView(services: SessionServices) -> AnyView { AnyView(EmptyView()) }
    func trimResources() async { trims += 1 }
    func restoreResources() async { restores += 1 }
}

@MainActor
@Suite("Extension resource demand")
struct ResourceDemandTests {

    private func call(_ method: String, epoch: Int) throws -> ExtensionCall {
        try ExtensionCall.make(service: "extension", method: method, sessionId: nil, widgetId: nil,
                               payload: ExtensionPayload.ResourceDemand(epoch: epoch))
    }

    @Test("the handshake says the runtime answers trim and restore")
    func handshakeAdvertises() async throws {
        let runtime = Work42ExtensionRuntime(widgets: [ExtensionWidgetFactory("counter") { CountingWidget() }], sessionHooks: nil)
        let reply = await runtime.handle(try ExtensionCall.make(service: "extension", method: "handshake", sessionId: nil,
                                                                widgetId: nil, payload: ExtensionEmpty()))
        let handshake = try ExtensionJSON.decode(ExtensionPayload.Handshake.self, from: reply.payload ?? Data())
        #expect(handshake.resourceDemandV1 == true)
    }

    @Test("trim reaches an opted-in widget once, restore brings it back, a late older request is ignored")
    func trimAndRestore() async throws {
        let host = FakeHost()
        let widget = TrimmableWidget()
        let plain = CountingWidget()
        let runtime = Work42ExtensionRuntime(
            widgets: [ExtensionWidgetFactory("heavy") { widget }, ExtensionWidgetFactory("counter") { plain }], sessionHooks: nil)
        runtime.connect(host.channel)
        _ = try runtime.instance(widgetId: "heavy", sessionId: "s", worktreePath: nil)
        _ = try runtime.instance(widgetId: "counter", sessionId: "s", worktreePath: nil)

        #expect(await runtime.handle(try call("trim", epoch: 1)).error == nil)
        #expect(await runtime.handle(try call("trim", epoch: 2)).error == nil)      // already trimmed: nothing again
        #expect(widget.trims == 1 && widget.restores == 0)

        #expect(await runtime.handle(try call("restore", epoch: 3)).error == nil)
        #expect(await runtime.handle(try call("trim", epoch: 2)).error == nil)      // late: ignored
        #expect(widget.trims == 1 && widget.restores == 1)
    }
}
