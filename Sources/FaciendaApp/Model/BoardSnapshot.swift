import Foundation
import FaciendaCore

/// The library reads behind a Board refresh. Automatic refreshes build this value away from the main actor.
struct BoardSnapshot: Sendable {
    let workspace: Workspace
    let workspaces: [Workspace]
    let otherGroups: [String: [TaskGroup]]
    let memorySpace: MemorySpace
    let tasks: [FaciendaTask]
    let libraryTasks: [FaciendaTask]
    let queuedClaudeStarts: [NativeDispatch]
    let nativeDispatches: [NativeDispatch]
    let nativeRunner: NativeRunnerState?
    let workspaceSetup: WorkspaceSetup?
    let serviceModel: ServiceModelChoice?
    let codexApprovals: [String: [CodexApproval]]
    let claudeRunner: ClaudeRunnerState?
    let claudeSessions: [String: ClaudeSession]
    let memoryStatus: WorkspaceMemoryStatus
    let learnedStatus: NativeMemoryStatus?
    let memorySettings: WorkspaceMemorySettings
    let checkPlans: [CheckPlan]
    let blockers: [TaskBlocker]
    let readinessPlans: [TaskReadiness]
    let waits: [String: TaskWait]
    let latestResults: [String: LatestResult]
    let headlines: [String: TaskHeadline]
    let recaps: [String: TaskRecap]
    let handovers: [String: TaskHandover]
    let lastMessages: [String: Date]
    let chatEnds: [String: ChatEnd]
    let waitOptions: [String: StoredWaitOptions]
    let nextSteps: [String: StoredNextSteps]
    let ownSteps: [String: OwnStep]
    let handedOver: Set<String>
    let links: [ThreadLink]
    let chatOwners: [String: String]
    let decisions: [Decision]
    let memories: [MemoryFact]
    let workspaceSources: [WorkspaceSource]
    let groups: [TaskGroup]
    let archivedGroups: [TaskGroup]
    let groupMembers: [String: String]
    let taskPlaces: [String: Double]
    let groupFolders: [String: [String]]
    let workspaceFolders: [String]
    let planLines: [PlanLine]
    let readMarks: [String: TaskReadMark]
    let selection: String?
    let taskContext: DispatchContext?
    let result: TaskEvent?

    init(store: FaciendaStore, selection: String?, restoringSelection: Bool = false) throws {
        let workspaceID = store.workspaceID ?? ""
        workspace = try store.workspace(workspaceID)
        workspaces = try store.library.workspaces()
        otherGroups = Dictionary(grouping: try store.library.groups().filter { $0.workspaceId != workspaceID }, by: { $0.workspaceId ?? "" })
        memorySpace = try store.memorySpace(workspace.memorySpaceId)
        let archived = try store.archivedGroupTasks()
        libraryTasks = try store.library.tasks()
        let boardTasks = libraryTasks.filter { $0.workspaceId == workspaceID && !archived.contains($0.id) }
        tasks = boardTasks
        let ids = Set(boardTasks.map(\.id))
        nativeDispatches = try store.dispatches(inWorkspace: workspaceID).filter { ids.contains($0.taskId) }
        nativeRunner = try store.runnerState()
        workspaceSetup = try store.workspaceSetup()
        serviceModel = try? store.serviceModel()
        codexApprovals = Dictionary(grouping: try store.openCodexApprovals().filter { $0.taskId.map(ids.contains) == true }, by: { $0.taskId ?? "" })
        claudeRunner = try store.claudeRunner()
        queuedClaudeStarts = claudeRunner?.isAwake() == true ? try store.queuedClaudeStarts() : []
        claudeSessions = Dictionary(try store.claudeSessions().filter { ids.contains($0.taskId) }.map { ($0.threadId, $0) }, uniquingKeysWith: { _, last in last })
        memoryStatus = try store.workspaceMemoryStatus()
        learnedStatus = try? store.nativeMemoryStatus(spaceID: store.resolvedMemorySpace(nil).id)
        memorySettings = try store.memorySettings()
        checkPlans = try store.checkPlans().filter { ids.contains($0.taskId) }
        blockers = try store.blockers().filter { ids.contains($0.taskId) }
        readinessPlans = try store.readinessPlans().filter { ids.contains($0.taskId) }
        waits = Self.byTask(try store.waits(), \.taskId, in: ids)
        latestResults = Self.byTask(try store.latestResults(), \.taskId, in: ids)
        headlines = Self.byTask(try store.headlines(), \.taskId, in: ids)
        recaps = Self.byTask(try store.recaps(), \.taskId, in: ids)
        handovers = Self.byTask(try store.handovers(), \.taskId, in: ids)
        lastMessages = try store.lastMessages().filter { ids.contains($0.key) }
        chatEnds = try store.chatEnds().filter { ids.contains($0.key) }
        waitOptions = Self.byTask(try store.waitOptions(), \.taskId, in: ids)
        nextSteps = Self.byTask(try store.nextSteps(), \.taskId, in: ids)
        ownSteps = Self.byTask(try store.ownSteps(), \.taskId, in: ids)
        handedOver = try store.handedOverTasks().intersection(ids)
        let allLinks = try store.links()
        links = allLinks.filter { ids.contains($0.taskId) }
        chatOwners = Dictionary(allLinks.map { ($0.codexThreadId, $0.taskId) }, uniquingKeysWith: { _, last in last })
        decisions = try store.decisions().filter { ids.contains($0.taskId) }
        memories = try store.allMemory()
        workspaceSources = try store.workspaceSources()
        groups = try store.groups()
        archivedGroups = try store.archivedGroups()
        groupMembers = Dictionary(try store.groupMembers().map { ($0.taskId, $0.groupId) }, uniquingKeysWith: { first, _ in first })
        taskPlaces = try store.boardPlaces()
        groupFolders = try store.groupFolders()
        workspaceFolders = try store.workspaceFolders()
        planLines = try store.planLines()
        readMarks = try store.readMarks()
        let selected = restoringSelection ? selection.flatMap { id in boardTasks.first { $0.id == id && $0.state.isOpen }?.id } : selection
        self.selection = selected
        taskContext = try selected.flatMap { try store.latestDispatchContext(taskId: $0) }
        result = try selected.flatMap { try store.latestEvent(taskId: $0, kind: "codex.result") }
    }

    /// One record per task of this workspace, the first one each task has.
    private static func byTask<Record>(_ records: [Record], _ taskID: KeyPath<Record, String>, in ids: Set<String>) -> [String: Record] {
        Dictionary(records.filter { ids.contains($0[keyPath: taskID]) }.map { ($0[keyPath: taskID], $0) }, uniquingKeysWith: { first, _ in first })
    }
}
