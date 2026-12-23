#if DEBUG
import Foundation
import FaciendaCore

public struct AntigravitySession: Sendable {
    private let bridge = CodexBridge(acp: true)
    public var messages: AsyncStream<BridgeMessage> { bridge.messages }

    public init() {}

    public func connect(executable: URL, workspace: URL, helper: URL, taskID: String, resume id: String?) async throws -> String {
        var environment = ProcessInfo.processInfo.environment
        // The lab uses the user's existing Antigravity sign-in, without pulling in API credentials from the shell.
        for key in ["GEMINI_API_KEY", "GOOGLE_API_KEY", "GOOGLE_APPLICATION_CREDENTIALS"] { environment[key] = nil }
        try await bridge.connectProcess(executable: executable.path, arguments: ["acp", "--sandbox"], directory: workspace, environment: environment)
        do {
            let server: JSONValue = .object([
                "name": .string("facienda"), "command": .string(helper.path),
                "args": .array([.string("--antigravity-task"), .string(taskID)]), "env": .array([])
            ])
            var params: [String: JSONValue] = ["cwd": .string(workspace.path), "mcpServers": .array([server])]
            if let id { params["sessionId"] = .string(id) }
            let result = try await bridge.request(id == nil ? "session/new" : "session/resume", params: .object(params), timeout: .seconds(45))
            guard let sessionID = id ?? result["sessionId"].string, !sessionID.isEmpty else {
                throw BridgeError.server("Antigravity did not return a session ID.")
            }
            return sessionID
        } catch {
            await bridge.disconnect()
            throw error
        }
    }

    public func prompt(_ text: String, sessionID: String) async {
        let result: JSONValue
        do {
            result = try await bridge.request("session/prompt", params: .object([
                "sessionId": .string(sessionID),
                "prompt": .array([.object(["type": .string("text"), "text": .string(text)])])
            ]), timeout: .seconds(600))
        } catch {
            result = .object(["error": .string(error.localizedDescription)])
            await bridge.disconnect()
        }
        // The view consumes this marker after every streamed chunk, including the last one.
        await bridge.markMessages("facienda/antigravityTurnEnded", params: result)
    }

    public func cancel(sessionID: String) async throws {
        try await bridge.notify("session/cancel", params: .object(["sessionId": .string(sessionID)]))
    }

    public func permission(id: JSONValue, optionID: String?) async throws {
        let outcome: JSONValue
        if let optionID {
            outcome = .object(["outcome": .string("selected"), "optionId": .string(optionID)])
        } else {
            outcome = .object(["outcome": .string("cancelled")])
        }
        try await bridge.respond(id: id, result: .object(["outcome": outcome]))
    }

    public func reject(id: JSONValue) async throws { try await bridge.rejectUnsupported(id: id) }
    public func disconnect() async { await bridge.disconnectAndWait() }
}
#endif
