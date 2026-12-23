#if DEBUG
import FaciendaBridge
import FaciendaCore
import Foundation
import Observation

@MainActor @Observable final class AntigravityLabModel {
    struct Message: Codable, Identifiable {
        var id = UUID()
        let fromUser: Bool
        var text: String
    }

    struct Permission: Identifiable {
        let id = UUID()
        let requestID: JSONValue
        let tool: JSONValue
        let allowOnce: String?
        let rejectOnce: String?
        var details: String {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            guard let data = try? encoder.encode(tool) else { return tool.json }
            return String(decoding: data, as: UTF8.self)
        }

        init(id: JSONValue, params: JSONValue) {
            requestID = id
            tool = params["toolCall"]
            let options = params["options"].array ?? []
            allowOnce = options.first { $0["kind"].string == "allow_once" }?["optionId"].string
            rejectOnce = options.first { $0["kind"].string == "reject_once" }?["optionId"].string
        }
    }

    private struct SavedSession: Codable {
        let taskID: String
        var sessionID: String?
        var messages: [Message] = []
    }

    static let argument = "--antigravity-lab"
    private static let executable = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/agy")
    private let workspace = AntigravityTaskTools.folder.appending(path: "Scratch", directoryHint: .isDirectory)
    private let sessionFile = AntigravityTaskTools.folder.appending(path: "conversation.json")
    @ObservationIgnored private let session = AntigravitySession()
    @ObservationIgnored private var store: FaciendaStore?
    @ObservationIgnored private var turnID: UUID?
    private var saved: SavedSession?
    private var connected = false
    private(set) var connecting = false
    private(set) var running = false
    private(set) var stopping = false
    private(set) var permissions: [Permission] = []
    private(set) var taskLine: String?
    private(set) var status = "Disconnected"
    private(set) var error: String?
    var draft = ""

    var messages: [Message] { saved?.messages ?? [] }
    var canCompose: Bool { connected && !running }
    var canConnect: Bool { !connected && !connecting && !running }

    func listen() async {
        for await message in session.messages {
            await receive(message)
        }
    }

    func connect() async {
        guard canConnect else { return }
        connecting = true
        error = nil
        defer { connecting = false }
        do {
            guard FileManager.default.isExecutableFile(atPath: Self.executable.path) else {
                throw StoreError.invalid("Antigravity CLI was not found at ~/.local/bin/agy.")
            }
            let store = try FaciendaStore(url: AntigravityTaskTools.database)
            self.store = store
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let scratch = workspace.appending(path: "scratch.txt")
            if !FileManager.default.fileExists(atPath: scratch.path) {
                try Data("Original scratch text\n".utf8).write(to: scratch, options: .withoutOverwriting)
            }
            if FileManager.default.fileExists(atPath: sessionFile.path) {
                saved = try JSONDecoder().decode(SavedSession.self, from: Data(contentsOf: sessionFile))
            } else {
                let task = try store.create(FaciendaTask(title: "Antigravity experiment", cwd: workspace.path))
                saved = SavedSession(taskID: task.id)
                try persist()
            }
            guard let saved else { throw StoreError.notFound }
            _ = try store.task(saved.taskID)
            let helper = Bundle.main.bundleURL.appending(path: "Contents/Helpers/facienda-mcp")
            guard FileManager.default.isExecutableFile(atPath: helper.path) else {
                throw StoreError.invalid("The development app is missing its Facienda helper.")
            }
            let id = try await session.connect(executable: Self.executable, workspace: workspace, helper: helper,
                                               taskID: saved.taskID, resume: saved.sessionID)
            self.saved?.sessionID = id
            try persist()
            refreshTask()
            connected = true
            status = saved.sessionID == nil ? "Session ready" : "Session resumed"
        } catch {
            await session.disconnect()
            self.error = error.localizedDescription
        }
    }

    func send() async {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard canCompose, !text.isEmpty, let id = saved?.sessionID else { return }
        running = true
        turnID = UUID()
        error = nil
        status = "Running"
        draft = ""
        saved?.messages.append(Message(fromUser: true, text: text))
        saveTranscript()
        await session.prompt(text, sessionID: id)
    }

    func stop() async {
        guard running, !stopping, let id = saved?.sessionID else { return }
        let turn = turnID
        stopping = true
        status = "Stopping"
        let openPermissions = permissions
        permissions = []
        do {
            try await session.cancel(sessionID: id)
            for permission in openPermissions {
                try await session.permission(id: permission.requestID, optionID: nil)
            }
            try await Task.sleep(for: .seconds(8))
            if stopping, turnID == turn {
                await session.disconnect()
                resetConnection()
                status = "Stopped · Reconnect to continue"
            }
        } catch {
            self.error = error.localizedDescription
            await session.disconnect()
            resetConnection()
        }
    }

    func decide(_ permission: Permission, allow: Bool) async {
        guard running, !stopping, permissions.contains(where: { $0.id == permission.id }) else { return }
        permissions.removeAll { $0.id == permission.id }
        do {
            try await session.permission(id: permission.requestID, optionID: allow ? permission.allowOnce : permission.rejectOnce)
        } catch {
            self.error = error.localizedDescription
            await session.disconnect()
            resetConnection()
        }
    }

    func disconnect() async {
        await session.disconnect()
        resetConnection()
    }

    private func receive(_ message: BridgeMessage) async {
        if let requestID = message.requestID {
            if message.method == "session/request_permission" {
                guard running, !stopping, message.params["sessionId"].string == saved?.sessionID else {
                    try? await session.permission(id: requestID, optionID: nil)
                    return
                }
                permissions.append(Permission(id: requestID, params: message.params))
            } else {
                // The lab does not act as a filesystem or terminal on the agent's behalf.
                try? await session.reject(id: requestID)
            }
            return
        }
        switch message.method {
        case "session/update":
            guard running, message.params["sessionId"].string == saved?.sessionID else { return }
            let update = message.params["update"]
            if update["sessionUpdate"].string == "agent_message_chunk", let text = update["content"]["text"].string {
                if saved?.messages.last?.fromUser == false, let index = saved?.messages.indices.last {
                    saved?.messages[index].text += text
                } else {
                    saved?.messages.append(Message(fromUser: false, text: text))
                }
            }
        case "facienda/antigravityTurnEnded":
            guard running else { return }
            running = false
            turnID = nil
            stopping = false
            permissions = []
            if let failure = message.params["error"].string {
                connected = false
                status = "Disconnected"
                error = failure
            } else {
                status = message.params["stopReason"].string == "cancelled" ? "Stopped" : "Ready"
            }
            saveTranscript()
            refreshTask()
        case "facienda/disconnected":
            if !running { resetConnection() }
        default: break
        }
    }

    private func resetConnection() {
        connected = false
        running = false
        turnID = nil
        stopping = false
        permissions = []
        status = "Disconnected"
        saveTranscript()
    }

    private func refreshTask() {
        guard let id = saved?.taskID else { return }
        do { taskLine = try store?.handover(taskId: id)?.line }
        catch { self.error = error.localizedDescription }
    }

    private func saveTranscript() {
        do { try persist() }
        catch { self.error = error.localizedDescription }
    }

    private func persist() throws {
        guard let saved else { return }
        try JSONEncoder().encode(saved).write(to: sessionFile, options: .atomic)
    }
}
#endif
