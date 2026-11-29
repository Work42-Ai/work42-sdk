// ShellAuthorizationTests.swift — Work42 gates `shell.run` and `shell.start` per link (SDK 3.5.0, WOR-893; through
// `authorizeCall` since 3.6.0, WOR-904).
//
// `ExtensionHostServer.authorizeCall` runs before a command starts, asked for `run-commands`. When it throws, the command never
// runs and the caller gets the error; when it is unset the command is refused (the gate fails closed).

import Foundation
import Testing
import Work42PluginKit

@testable import Work42Extension

@Suite("Shell authorization", .serialized)
@MainActor
struct ShellAuthorizationTests {

    private func pair(_ shell: CountingShell) -> Pair {
        let pair = Pair(widgets: [ExtensionWidgetFactory("todos") { ShellWidget() }])
        pair.link.server.attach(hostServices(shell: shell, storage: MemoryStore(), sessionId: "s1"), widgetId: "todos", sessionId: "s1")
        return pair
    }

    @Test("with no gate a command is refused, by name, and never runs")
    func ungated() async throws {
        let shell = CountingShell()
        let pair = pair(shell)
        pair.link.server.authorizeCall = nil
        let error = await #expect(throws: WidgetServiceError.self) {
            _ = try await pair.link.send(try performIntentCall("sync", session: "s1"), kind: .ui)
        }
        #expect(error?.message.contains("shell.run needs a permission") == true)
        #expect(shell.ran.isEmpty)
    }

    @Test("a gate that allows lets the command run, and sees the call's session, widget and run-commands")
    func allowed() async throws {
        let shell = CountingShell()
        let pair = pair(shell)
        var seen: [(String?, String?, String, [ExtensionCallRequirement])] = []
        pair.link.server.authorizeCall = { call, needs in seen.append((call.sessionId, call.widgetId, call.name, needs)) }
        _ = try await pair.link.send(try performIntentCall("sync", session: "s1"), kind: .ui)
        #expect(shell.ran == ["git pull"])
        let shellCalls = seen.filter { $0.2 == "shell.run" }
        #expect(shellCalls.count == 1 && shellCalls.first?.0 == "s1" && shellCalls.first?.1 == "todos")
        #expect(shellCalls.first?.3 == [.permission(.runCommands)])
    }

    @Test("a gate that throws stops the command, and the caller gets the gate's error")
    func refused() async throws {
        let shell = CountingShell()
        let pair = pair(shell)
        pair.link.server.authorizeCall = { _, _ in
            throw WidgetServiceError(message: PluginPermissionError.deniedPrefix + "run-commands: not allowed to run commands")
        }
        let error = await #expect(throws: WidgetServiceError.self) {
            _ = try await pair.link.send(try performIntentCall("sync", session: "s1"), kind: .ui)
        }
        #expect(error?.message.contains("run-commands") == true)
        #expect(shell.ran.isEmpty, "the command never ran")
    }
}

private func performIntentCall(_ name: String, session: String) throws -> ExtensionCall {
    try ExtensionCall.make(service: "extension", method: "performIntent", sessionId: session, widgetId: "todos",
                           payload: ExtensionPayload.PerformIntent(name: name, params: [:], worktreePath: "/tmp/\(session)"))
}
