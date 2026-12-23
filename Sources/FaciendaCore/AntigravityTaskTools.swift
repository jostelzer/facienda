#if DEBUG
import Foundation

/// An experimental ACP session may report to exactly one task in a throwaway development library.
public struct AntigravityTaskTools: Sendable {
    public static let folder = LibraryHome.supportDirectory.appending(path: "Antigravity Lab", directoryHint: .isDirectory)
    public static let database = LibraryHome.libraryFolder(in: folder).appending(path: LibraryHome.databaseName)
    public static let toolName = "facienda_task_update"
    public static let tools: [ToolDefinition] = ToolService.listed.filter { $0.name == toolName }.map { tool in
        var schema = tool.schema.object ?? [:]
        var properties = tool.schema["properties"].object ?? [:]
        properties["taskId"] = nil
        schema["properties"] = .object(properties)
        schema["required"] = .array([])
        return ToolDefinition(name: tool.name, description: tool.description, schema: .object(schema), readOnly: tool.readOnly)
    }

    private let service: ToolService
    private let handle: String

    public init(store: FaciendaStore, taskID: String) throws {
        service = ToolService(store: store)
        handle = try store.taskHandle(taskID)
    }

    public func call(_ name: String, arguments: JSONValue) throws -> JSONValue {
        guard name == Self.toolName, var fields = arguments.object, fields["taskId"] == nil else {
            throw StoreError.invalid("This Antigravity session can only update its own task.")
        }
        fields["taskId"] = .string(handle)
        let result = try service.call(name, arguments: .object(fields))
        return .object(["updated": .bool(result["id"].string != nil)])
    }
}
#endif
