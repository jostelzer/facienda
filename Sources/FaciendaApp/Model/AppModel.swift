import AppKit
import Observation
import FaciendaCore
import FaciendaBridge

/// One workspace of the library: its tasks, groups and memory. Other workspaces have their own models.
/// The model's behaviour lives in the `AppModel+…` extensions next to this file, one concern each.
@MainActor @Observable final class AppModel {
    // MARK: Workspace

    /// Scoped to this model's workspace. `store.library` sees every workspace.
    let store: FaciendaStore
    var workspaceID: String { store.workspaceID ?? "" }
    var workspace: Workspace?
    /// Names this workspace's preferences on this Mac. Workspaces combined from separate folders keep their earlier key.
    let storageKey: String
    let demo: Bool
    /// Workspaces a group or task can move to.
    var otherWorkspaces: [Workspace] = []
    /// Their groups, keyed by workspace, for a task to move into.
    var otherGroups: [String: [TaskGroup]] = [:]
    /// Every task in the library, for prerequisites and waits that name a task in another workspace.
    var libraryTasks: [FaciendaTask] = [] { didSet { derived = Derived() } }
    /// The last change, while the toast offering to undo it is up.
    var undoOffer: UndoOffer?
    /// The window's undo stack, shared with its text fields. Set by the dashboard.
    @ObservationIgnored weak var undoManager: UndoManager?
    /// The newest change on the undo stack, for a toast offered once a view knows what to call it.
    @ObservationIgnored var latestUndo: UndoEntry?
    var error: String?
    var notice: String?

    // MARK: Navigation

    var destination: Destination = .dashboard { didSet { derived = Derived() } }
    /// The task opened over the board. Each workspace keeps its own between launches, so coming back to it, after a
    /// switch or a restart, lands on the task that was left open rather than on the board.
    var selection: String? {
        didSet { if !demo, selection != oldValue { Self.saveOpenedTask(selection, for: storageKey) } }
    }
    /// A task list asked for (⌘2, Go to Done…), until the board has turned on its chips.
    var requestedList: Destination?
    var search = "" { didSet { derived.search = nil; derived.board = nil } }
    /// The bar's words, and the tasks that were here when they were typed.
    @ObservationIgnored var searchStart: (query: String, ids: Set<String>) = ("", [])
    var showCapture = false
    var showSettings = false
    /// The pane Settings opens on; back to General once it closes.
    var settingsPane: SettingsPane = .general
    var showShortcuts = false
    /// How many task composers are on screen. The mic shortcut goes to one of them before the top bar.
    var composersOnScreen = 0
    /// Set by the voice hotkey: the New task sheet starts listening as soon as it opens.
    var listenOnCompose = false
    var composerFocusRequest = 0
    /// Bumped to move the keyboard to the top bar.
    var omnibarFocusRequest = 0
    /// Bumped to start or stop dictating into the top bar.
    var dictationRequest = 0
    /// The group a task started from the top bar joins, set by a card's + and lit up on the board until let go.
    /// Nil lets the runner file it; `unsortedGroup` keeps it in "Unsorted"; `newGroupSheet` makes a group for it first.
    var omnibarGroup: String?
    /// The task the top bar's reading acts on, which the board rings so the place is seen rather than read.
    var readingTarget: String?
    /// The task made last from the top bar or the composer, so the Feed can point to it.
    @ObservationIgnored var lastCaptured: String?
    static let unsortedGroup = ""
    /// The board's own +: a sheet for a group that does not exist yet, named together with its first task.
    static let newGroupSheet = "new-group"
    /// The group just made in the new group's sheet, which the sheet folds into instead of back into the +.
    var sheetLanding: String?
    /// The group in the spotlight. It only shows on the board.
    var spotlitGroup: String? { destination == .dashboard ? omnibarGroup : nil }
    /// Set by the menu, shortcut and command bar; the board presses its + and clears it.
    var newGroupRequested = false
    /// A task the board should scroll to and open, as when its row is clicked. Set when the top bar brings one back.
    var boardOpenRequest: String?
    /// Where in the window the opened task's row is, so its view grows out of that row and folds back into it.
    /// Nil for a task opened from anywhere else.
    @ObservationIgnored var openedFrom: CGRect?
    /// A row, planned row or group the board should bring into view and light, without opening anything: a task's
    /// picture in Goals leads here.
    var boardLandRequest: String?

    // MARK: Tasks and what hangs off them

    var tasks: [FaciendaTask] = [] { didSet { derived = Derived() } }
    var links: [ThreadLink] = [] { didSet { derived = Derived() } }
    /// Every chat in the library and the task it carries. A chat carries one task, in whichever workspace it is.
    var chatOwners: [String: String] = [:]
    var decisions: [Decision] = [] { didSet { derived = Derived() } }
    var nativeDispatches: [NativeDispatch] = [] { didSet { derived = Derived() } }
    /// The model for Facienda's background work, in Codex or Claude.
    var serviceModel: ServiceModelChoice = .luna
    /// What running Codex turns ask, by task, for the user to answer here.
    var codexApprovals: [String: [CodexApproval]] = [:]
    var checkPlans: [CheckPlan] = [] { didSet { derived = Derived() } }
    var blockers: [TaskBlocker] = [] { didSet { derived = Derived() } }
    var readinessPlans: [TaskReadiness] = []
    /// The latest wait of each task, keyed by task ID.
    var waits: [String: TaskWait] = [:]
    /// Each task's latest result and the one-line headline written from it, keyed by task ID.
    var latestResults: [String: LatestResult] = [:]
    var headlines: [String: TaskHeadline] = [:]
    /// What a new row shows under its name: the path to what is open now, the user's last words and the answer.
    var recaps: [String: TaskRecap] = [:]
    /// The agent's own end-of-turn words per task: the row's line, the thread's tail, and the recommendation the
    /// task's card keeps. Written by the agent, never shown unasked.
    var handovers: [String: TaskHandover] = [:]
    /// When each task's chat last moved, by task ID, for the age under a row's glyph.
    var lastMessages: [String: Date] = [:]
    /// The user's last words and the agent's last answer in each task's chat, by task ID, for its row.
    var chatEnds: [String: ChatEnd] = [:]
    /// Waits to offer in the composer, read from each task's chat when its turn finished.
    var waitOptions: [String: StoredWaitOptions] = [:]
    /// What a reviewed task offers when its row is clicked: a continuation for the agent and a guess at the user's own step.
    var nextSteps: [String: StoredNextSteps] = [:]
    /// Steps the user took on themselves, keyed by task ID.
    var ownSteps: [String: OwnStep] = [:]
    private var readMarks: [String: TaskReadMark] = [:]
    var replyDrafts: [String: String] = [:]
    /// Tasks whose new name is being written right now.
    var namingTasks: Set<String> = []
    @ObservationIgnored var headlineTask: Task<Void, Never>?
    @ObservationIgnored var headlineAttempts: Set<String> = []
    /// Tries at a recap since a task's work came back, keyed by task and that moment.
    @ObservationIgnored var recapTries: [String: (count: Int, last: Date)] = [:]

    // MARK: The selected task

    var taskContext: DispatchContext?
    var result: String?
    var resultReportedAt: Date?
    var resultErrors: [String: String] = [:]
    var loadingResults: Set<String> = []
    @ObservationIgnored var snapshotCache: (key: String, snapshot: CodexConversationSnapshot?)?
    /// Titles of chats that answers link to, as their app names them, by chat ID.
    var linkedChatTitles: [String: String] = [:]
    /// Tasks the user already moved to another chat, which offer no more chats to continue in.
    var handedOver: Set<String> = []
    @ObservationIgnored var linkedChatsCache: [String: (key: String, chats: [ChatLinks.Found])] = [:]
    @ObservationIgnored var claudeSessionLookups: [String: ClaudeDesktop.Session?] = [:]

    // MARK: Groups

    var groups: [TaskGroup] = [] { didSet { derived = Derived() } }
    /// Groups put away with their tasks, latest first, for the workspace's menu to restore.
    var archivedGroups: [TaskGroup] = []
    /// Task ID to group ID. Tasks without an entry are ungrouped.
    var groupMembers: [String: String] = [:] { didSet { derived = Derived() } }
    /// Where the user put each task on the board. Tasks without an entry sort by when they were made, newest first.
    var taskPlaces: [String: Double] = [:] { didSet { derived = Derived() } }
    /// Where each group's tasks work, primary first. Groups whose tasks work in their own folders are absent.
    var groupFolders: [String: [String]] = [:]
    /// The folders linked to this workspace for its tasks to work in, primary first.
    var workspaceFolders: [String] = []
    /// Every line of this workspace's group plans. The Plan view shows one group's lines as an outline.
    var planLines: [PlanLine] = []
    /// Folders of the user's Codex projects, most recently active first, offered when linking a folder.
    var codexProjectFolders: [String] = []
    /// Paints group covers through Codex. nil until the running app installs it, so tests and the demo never reach Codex.
    @ObservationIgnored var coverPainter: (any CoverPainting)?
    /// What a cover looked like before its last change, so the change can be undone.
    var coverUndo: [String: CoverSnapshot] = [:]
    /// Painted covers by group ID.
    var coverImages: [String: NSImage] = [:]
    /// Groups whose cover is being painted right now.
    var paintingCovers: Set<String> = []
    @ObservationIgnored var coverStamps: [String: Date] = [:]
    /// Groups whose automatic painting failed since launch; they wait for the user to ask again.
    @ObservationIgnored var coverFailures: Set<String> = []
    var coversEnabled: Bool { UserDefaults.standard.object(forKey: "groupCovers") as? Bool ?? true }

    // MARK: Memory

    /// This workspace's own memory, which it learns into and recalls from.
    var memorySpace: MemorySpace?
    /// Its notes and rules.
    var memories: [MemoryFact] = []
    /// What every task in the workspace may read, linked or proposed.
    var workspaceSources: [WorkspaceSource] = []
    var memoryStatus: WorkspaceMemoryStatus?
    /// Built-in memory progress for this workspace's memory.
    var learnedStatus: NativeMemoryStatus?
    var memorySettings: WorkspaceMemorySettings?
    var memoryError: String?
    var memorySyncing = false
    @ObservationIgnored var memoryCursor = 0
    @ObservationIgnored var memoryTask: Task<Void, Never>?

    // MARK: Composer

    var capturing = false
    var dispatching = false
    var startingTaskID: String?
    var composerRequest = "" {
        didSet { composerHasWords = composerRequest.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) } }
    }
    private(set) var composerHasWords = false
    var composerAttachments: [URL] = []
    /// The model for the next task. The last choice is remembered across launches.
    var composerModel = AppModel.savedComposerModel() {
        didSet {
            modelSettings[composerModel.model] = composerModel
            guard !demo else { return }
            if let data = try? JSONEncoder().encode(composerModel) { UserDefaults.standard.set(data, forKey: "composerModel") }
            if let data = try? JSONEncoder().encode(modelSettings) { UserDefaults.standard.set(data, forKey: "composerModelSettings") }
        }
    }
    /// The reasoning and Fast each model last had, so switching back to a model brings them back. Fast lasts until a task starts.
    @ObservationIgnored var modelSettings = AppModel.savedModelSettings()

    func chooseComposerModel(_ id: String) { composerModel = composerChoice(id) }
    /// What a model would start the next task with if picked now: the chosen one as it is, any other as it last was.
    func composerChoice(_ id: String) -> TaskModelChoice {
        id == composerModel.model ? composerModel : composerModel.choosing(id, remembered: modelSettings)
    }
    /// Picks a model and its reasoning in one go.
    func chooseComposerModel(_ id: String, effort: String) {
        var next = composerChoice(id)
        if TaskModelChoice.efforts(for: next.provider).contains(effort) { next.effort = effort }
        composerModel = next
    }
    /// Steps a model's speed (off, Fast, Ultrafast where it has it), picking the model if it isn't the chosen one yet.
    func toggleComposerFast(_ id: String) {
        let next = composerChoice(id)
        guard next.offersFast else { return }
        composerModel = next.nextSpeed()
    }

    // MARK: Codex

    /// The Codex connection every workspace shares.
    let codex: CodexConnection
    var bridge: CodexBridge { codex.bridge }
    let installer = ConnectionInstaller()
    /// Starts Facienda's Codex dispatcher once the library is connected. Tests pass one that does nothing.
    @ObservationIgnored let startDispatcher: @MainActor (AppModel) -> Void
    var connection: String { get { codex.connection } set { codex.connection = newValue } }
    var connected: Bool { get { codex.connected } set { codex.connected = newValue } }
    var accountReady: Bool { get { codex.accountReady } set { codex.accountReady = newValue } }
    var executable: String { get { codex.executable } set { codex.executable = newValue } }
    /// Plan limits for each signed-in agent, shown at the foot of the sidebar.
    var usage: [PlanUsage] { snapshotUsage ?? codex.usage + (demo ? [] : [ClaudeUsage.shared.usage].compactMap { $0 }) }
    /// Sample limits for `--snapshot --usage`, so a picture of the sidebar shows its meters.
    var snapshotUsage: [PlanUsage]?
    var signInID: String? { codex.signInID }
    var signingIn: Bool { codex.signingIn }
    var signInError: String? { codex.signInError }
    var connecting: Bool { codex.connecting }
    var connectionPlan: ConnectionPlan?
    var nativeRunner: NativeRunnerState?
    var workspaceSetup: WorkspaceSetup?
    var connectingWorkspace = false
    var workspaceSetupError: String?
    var threads: [CodexThread] = []
    var nextCursor: String?
    var importingThreadID: String?
    /// Codex chat update times from the last poll and the last read, by thread ID, and chats
    /// already read during their current burst of activity.
    @ObservationIgnored var threadStamps: [String: Double] = [:]
    @ObservationIgnored var settledThreadStamps: [String: Double] = [:]
    @ObservationIgnored var quietlyHeldThreads: Set<String> = []
    /// What Facienda found when it looked for a parked delivery's chat, keyed by dispatch ID.
    var deliverySearches: [String: DeliverySearch] = [:]
    /// A parked delivery the user asked to send again before Facienda proved it never arrived.
    var resendConfirmation: NativeDispatch?
    @ObservationIgnored var deliveryTask: Task<Void, Never>?

    // MARK: Claude

    var claudeRunner: ClaudeRunnerState?
    /// Claude sessions carrying this workspace's tasks, by session ID.
    var claudeSessions: [String: ClaudeSession] = [:]
    var connectingClaude = false
    var claudeSetupOpened = false
    var claudeSetupError: String?
    /// Starts the Claude app did not pick up. They wait for the user instead of being handed over again.
    var claudeStartsHeld: Set<String> = []
    @ObservationIgnored var startingWaitingClaude = false
    /// The one question Facienda asks before adding its permission hook to the Claude settings, once for all sessions.
    var askingClaudeAccess = false
    @ObservationIgnored var claudeAccessNext: (connect: Bool, repair: Bool) = (true, false)
    /// Transcript modification dates already read, whether a turn ran then, and when a background job the session
    /// waits on stops counting, by session ID.
    @ObservationIgnored var transcriptStamps: [String: (modified: Date, running: Bool, waitingUntil: Date?)] = [:]
    /// Opens Claude links. Tests replace it so they never launch the Claude app.
    @ObservationIgnored var openURL: @MainActor (URL) -> Bool = { NSWorkspace.shared.open($0) }
    /// Whether the Claude app adopted a session Facienda handed it, waiting briefly for it to appear.
    @ObservationIgnored var claudeSessionAdopted: @MainActor (String) async -> Bool = { await ClaudeDesktop.waitForSession(cliSessionId: $0, seconds: 12) }
    @ObservationIgnored var claudeAppAvailable: @MainActor () -> Bool = { NSWorkspace.shared.urlForApplication(withBundleIdentifier: AppModel.claudeBundleID) != nil }
    /// Where the Codex runner lives instead of the user's choice. Tests set it so they never write into ~/facienda.
    var claudeInstalled: Bool { claudeAppAvailable() }

    // MARK: Chat search

    /// Whether every Codex chat on this Mac is indexed for search. Nil until the user decides.
    var chatSearchEnabled = UserDefaults.standard.object(forKey: "chatSearchEnabled") as? Bool
    var chatIndexProgress: ChatIndexProgress?
    var chatIndexError: String?
    @ObservationIgnored var openedChatIndex: ChatIndex?
    @ObservationIgnored var indexTask: Task<Void, Never>?

    // MARK: Background services

    var notificationEnabled = UserDefaults.standard.bool(forKey: "notificationsEnabled")
    /// Free space where tasks work. Below `DiskUsage.lowSpaceThreshold` the runner holds new work and the board says why.
    var freeDiskSpace: Int64?
    /// The day the library was last copied outside the data folder, so the copy runs once a day while the app stays open.
    @ObservationIgnored var backedUpDay: Int?
    /// Set once setup registered Facienda's MCP server and hooks in Codex this session.
    var codexToolsConnected = false
    var codexToolsError: String?
    /// Whether Codex trusts Facienda's hooks, as `hooks/list` reports; nil until read.
    var codexHooksTrusted: Bool?
    var diskNearlyFull: Bool { freeDiskSpace.map { $0 < DiskUsage.lowSpaceThreshold } ?? false }
    @ObservationIgnored var started = false
    @ObservationIgnored var serviceTask: Task<Void, Never>?
    @ObservationIgnored private var refreshTask: Task<Void, Never>?
    @ObservationIgnored private var refreshRequested = false
    @ObservationIgnored private var refreshRevision = 0
    @ObservationIgnored var claudeReadQueued = false
    @ObservationIgnored var derived = Derived()
    @ObservationIgnored var folderLookups = FolderLookups()

    init(demo: Bool = false, seed: Bool = true, store: FaciendaStore? = nil, codex: CodexConnection? = nil,
         initialBoard: BoardSnapshot? = nil, startDispatcher: @escaping @MainActor (AppModel) -> Void = { DispatcherHost.shared.start(for: $0) }) throws {
        self.demo = demo
        self.codex = codex ?? CodexConnection(demo: demo)
        self.startDispatcher = startDispatcher
        let opened = try store ?? (demo ? FaciendaStore(url: FileManager.default.temporaryDirectory.appending(path: "FaciendaDemo/\(UUID().uuidString)/Library/facienda.sqlite")) : LibraryHome.open())
        // A whole-library store shows its first workspace.
        let scoped = try opened.workspaceID == nil ? opened.scoped(to: opened.defaultWorkspace().id) : opened
        if initialBoard == nil { _ = try scoped.workspace(scoped.workspaceID ?? "") }
        self.store = scoped
        storageKey = Self.boardStorageKey(for: scoped)
        if demo && seed { try seedDemo() }
        let kept = demo ? nil : Self.openedTask(for: storageKey)
        perform {
            let board = try initialBoard ?? BoardSnapshot(store: scoped, selection: kept, restoringSelection: true)
            selection = board.selection
            if kept != nil, board.selection == nil { Self.saveOpenedTask(nil, for: storageKey) }
            apply(board)
        }
    }

    static func boardStorageKey(for store: FaciendaStore) -> String { store.url.path + "#" + (store.workspaceID ?? "") }
    static func openedTaskKey(_ storageKey: String) -> String { "openedTask:" + storageKey }
    static func openedTask(for storageKey: String) -> String? { UserDefaults.standard.string(forKey: openedTaskKey(storageKey)) }
    static func saveOpenedTask(_ id: String?, for storageKey: String) {
        if let id { UserDefaults.standard.set(id, forKey: openedTaskKey(storageKey)) } else { UserDefaults.standard.removeObject(forKey: openedTaskKey(storageKey)) }
    }

    /// Fast is chosen for one task at a time, so it never comes back on by itself.
    static func savedComposerModel() -> TaskModelChoice {
        guard let data = UserDefaults.standard.data(forKey: "composerModel"),
              var choice = try? JSONDecoder().decode(TaskModelChoice.self, from: data).current, choice.details != nil else { return .standard }
        choice.fast = false
        return choice
    }

    static func savedModelSettings() -> [String: TaskModelChoice] {
        guard let data = UserDefaults.standard.data(forKey: "composerModelSettings"),
              let settings = try? JSONDecoder().decode([String: TaskModelChoice].self, from: data) else { return [:] }
        return TaskModelChoice.current(settings).mapValues { var choice = $0; choice.fast = false; return choice }
    }

    var selectedTask: FaciendaTask? { selection.flatMap { tasksByID[$0] } }
    var areas: [String] { Array(Set(tasks.filter(\.state.isOpen).map(\.area))).sorted() }
    /// Search and answers only use chats that belong here.
    var chatScope: ChatScope {
        ChatScope(threadIds: Set(links.map(\.codexThreadId)), directories: tasks.map { store.taskFolder($0.id).path })
    }
    var attentionCount: Int { tasks.filter { $0.state == .needsMe }.count }
    var newCount: Int { tasks.filter(isUnread).count }
    var runningCount: Int { tasks.filter { $0.state == .running }.count }
    var violations: [FaciendaTask] { tasks.filter { !$0.ruleViolations.isEmpty } }

    func refresh() {
        refreshRevision += 1
        perform { apply(try BoardSnapshot(store: store, selection: selection)) }
    }

    private func apply(_ board: BoardSnapshot) {
        snapshotCache = nil; folderLookups = FolderLookups()
        workspace = board.workspace
        otherWorkspaces = board.workspaces.filter { $0.id != workspaceID }
        otherGroups = board.otherGroups
        memorySpace = board.memorySpace
        if tasks != board.tasks { tasks = board.tasks }
        if libraryTasks != board.libraryTasks { libraryTasks = board.libraryTasks }
        if nativeDispatches != board.nativeDispatches { nativeDispatches = board.nativeDispatches }
        nativeRunner = board.nativeRunner; workspaceSetup = board.workspaceSetup
        applyServiceModel(board.serviceModel)
        codexApprovals = board.codexApprovals
        claudeRunner = board.claudeRunner; claudeSessions = board.claudeSessions
        if claudeRunner?.isAwake() == true, !startingWaitingClaude,
           board.queuedClaudeStarts.contains(where: { !claudeStartsHeld.contains($0.id) }) {
            Task { await startWaitingClaudeTasks() }
        }
        memoryStatus = board.memoryStatus; learnedStatus = board.learnedStatus; memorySettings = board.memorySettings
        if checkPlans != board.checkPlans { checkPlans = board.checkPlans }
        if blockers != board.blockers { blockers = board.blockers }
        readinessPlans = board.readinessPlans
        waits = board.waits; latestResults = board.latestResults; headlines = board.headlines
        recaps = board.recaps; handovers = board.handovers
        lastMessages = board.lastMessages; chatEnds = board.chatEnds
        waitOptions = board.waitOptions; nextSteps = board.nextSteps; ownSteps = board.ownSteps
        handedOver = board.handedOver
        if links != board.links { links = board.links }
        chatOwners = board.chatOwners
        if decisions != board.decisions { decisions = board.decisions }
        memories = board.memories; workspaceSources = board.workspaceSources
        if groups != board.groups { groups = board.groups }
        archivedGroups = board.archivedGroups
        if groupMembers != board.groupMembers { groupMembers = board.groupMembers }
        if taskPlaces != board.taskPlaces { taskPlaces = board.taskPlaces }
        groupFolders = board.groupFolders; workspaceFolders = board.workspaceFolders
        planLines = board.planLines; readMarks = board.readMarks
        taskContext = board.taskContext
        result = board.result?.payload; resultReportedAt = board.result?.at
        writeHeadlines()
        loadCovers(); paintMissingCovers()
    }

    func perform(_ action: () throws -> Void) { do { try action() } catch { self.error = error.localizedDescription } }

    /// Batch nearby writes. A write that arrives during a read gets a second pass.
    @discardableResult func refreshSoon() -> Task<Void, Never> {
        refreshRequested = true
        if let refreshTask { return refreshTask }
        let task = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                guard let self else { return }
                self.refreshRequested = false
                await self.refreshInBackground()
                guard !Task.isCancelled else { return }
                if !self.refreshRequested { self.refreshTask = nil; return }
            }
        }
        refreshTask = task
        return task
    }

    func cancelRefresh() {
        refreshTask?.cancel()
        refreshTask = nil
        refreshRequested = false
    }

    private func refreshInBackground() async {
        let store = store, selection = selection, revision = refreshRevision
        let reader = Task.detached(priority: .utility) { try BoardSnapshot(store: store, selection: selection) }
        let result = await reader.result
        // An edit or task selection can finish its own refresh while the read is in flight.
        guard !Task.isCancelled, refreshRevision == revision, self.selection == selection else { return }
        do { apply(try result.get()) } catch { backgroundFailed(error) }
    }

    func select(_ id: String?, reviewed: Bool = false) {
        selection = id
        if reviewed, let id { markReviewed(id) }
        // Some callers open a just-created task that is not on the current Board yet.
        if let id, tasksByID[id] == nil { refresh(); return }
        refreshRevision += 1
        snapshotCache = nil
        taskContext = nil; result = nil; resultReportedAt = nil
        if let id {
            perform {
                taskContext = try store.latestDispatchContext(taskId: id)
                let report = try store.latestEvent(taskId: id, kind: "codex.result")
                result = report?.payload; resultReportedAt = report?.at
            }
        }
        refreshSoon()
    }
    func markReviewed(_ id: String) {
        refreshRevision += 1
        if refreshTask != nil { refreshRequested = true }
        let now = Date()
        readMarks[id, default: TaskReadMark()].seenAt = now
        perform { try store.markSeen([id: now]) }
    }
    /// Only work coming back finished makes a task new again; renames, moves and other edits do not.
    func hasReviewed(_ task: FaciendaTask) -> Bool { readMarks[task.id]?.isNew != true }
    /// New means finished since the user last opened it. Work underway and closed tasks never count.
    func isUnread(_ task: FaciendaTask) -> Bool {
        task.state.isOpen && !hasReviewed(task) && !belongs(task, to: .processing)
    }
    /// When the task's work last came back finished.
    func cameBack(_ task: FaciendaTask) -> Date? { readMarks[task.id]?.finishedAt }
    /// Steps to the next (+1) or previous (-1) task that has a decision waiting, wrapping around.
    func stepDecision(_ step: Int) {
        guard !decisions.isEmpty else { return }
        let ids = decisions.map(\.taskId)
        let index = ids.firstIndex(of: selection ?? "") ?? (step > 0 ? -1 : 0)
        guard let task = tasksByID[ids[((index + step) % ids.count + ids.count) % ids.count]] else { return }
        showTask(task)
    }
    /// ⇧⌘↩: the decision card the open task panel shows, only when it is the one thing there to answer. A permission is
    /// always answered by hand, and with several cards or a Codex request beside it the shortcut could answer one the user is not reading.
    var acceptableDecision: Decision? {
        guard destination != .inbox, let task = selectedTask, codexApprovals[task.id]?.isEmpty != false else { return nil }
        return Self.acceptable(decisions(for: task.id))
    }
    static func acceptable(_ decisions: [Decision]) -> Decision? {
        let cards = decisions.filter { $0.kind != "completion" }
        guard cards.count == 1, let card = cards.first, card.kind != "permission",
              !card.recommendation.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return card
    }
    func acceptRecommendation() {
        guard let decision = acceptableDecision else { return }
        answer(decision, text: decision.recommendation)
    }
    /// ⇧⌘E: finishes the selected task, if it is open.
    func completeSelection() {
        guard let task = tasks.first(where: { $0.id == selection }), task.state.isOpen else { return }
        complete(task)
    }
    func compose() {
        search = ""; destination = .inbox; selection = nil; composerFocusRequest += 1
    }
    /// ⌘N: Unsorted's sheet, as its + opens it. The task joins no group unless it is moved into one.
    func composeUnsorted() {
        search = ""; destination = .dashboard; selection = nil
        omnibarGroup = Self.unsortedGroup
    }
    /// The task lists are the board with only their state's chip on; the board turns them on and clears the request.
    /// The dashboard itself keeps the chips as they are.
    func showBoard(_ list: Destination) {
        search = ""; destination = .dashboard; selection = nil
        if list != .dashboard { requestedList = list }
    }
    /// Settings on one pane, such as Memory, which lives there rather than on a page of its own.
    func openSettings(_ pane: SettingsPane = .general) {
        settingsPane = pane; showSettings = true
    }
    /// A task opens over the board. With the frame of its row, it grows out of that row.
    func showTask(_ task: FaciendaTask, from row: CGRect? = nil) {
        search = ""; destination = .dashboard
        openedFrom = row
        select(task.id)
    }
    /// Ends the spotlight; the group's sheet folds back into its card.
    func releaseSpotlight() { omnibarGroup = nil }
}
