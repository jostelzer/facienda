import Foundation
import ServiceManagement
import Darwin
import FaciendaCore
import FaciendaBridge

/// Where the Codex dispatcher runs: one for the library, however many of its workspaces are open. The installed app
/// hands it to a launch agent, so tasks, replies and due checks reach Codex while Facienda is closed. Any other build
/// runs it inside the app instead, so a development build never registers itself. Both at once is harmless: only
/// one dispatcher holds the queue at a time.
@MainActor @Observable final class DispatcherHost {
    static let shared = DispatcherHost()
    enum Mode: Equatable, Sendable { case stopped, inApp, agent, needsApproval }
    private(set) var mode: Mode = .stopped
    private(set) var problem: String?
    @ObservationIgnored private var inApp: (library: URL, task: Task<Void, Never>)?
    @ObservationIgnored private var agentCheck: Task<Void, Never>?
    @ObservationIgnored private var lastRepair = Date.distantPast

    static var isInstalledApp: Bool { Bundle.main.bundleURL.standardizedFileURL.path == "/Applications/Facienda.app" }

    /// Starts the dispatcher for the model's library, or keeps the one that runs. Safe to call often.
    func start(for model: AppModel) {
        let library = model.store.url.standardizedFileURL
        // The agent follows the library the app uses; a test or experiment library never gets it.
        if Self.isInstalledApp, library.path == LibraryHome.databaseURL.standardizedFileURL.path {
            checkInstalledAgent(for: model)
        } else {
            // Only a lease on this library counts. The installed agent may be serving a different library.
            agentCheck?.cancel()
            agentCheck = nil
            use(Self.anotherDispatcherHolds(model.nativeRunner) ? .agent : .inApp, for: model)
        }
    }

    struct AgentCheck: Sendable {
        let mode: Mode
        var problem: String?
        var repair = false
    }

    /// Service Management waits synchronously for launchd. Share one off-main check across workspace ticks.
    @discardableResult func checkInstalledAgent(for model: AppModel,
        inspect: @escaping @Sendable (NativeRunnerState?, Date) -> AgentCheck = DispatcherHost.inspectAgent
    ) -> Task<Void, Never> {
        if let agentCheck { return agentCheck }
        let runner = model.nativeRunner, lastRepair = lastRepair
        let check = Task {
            let result = await Task.detached(priority: .utility) { inspect(runner, lastRepair) }.value
            guard !Task.isCancelled else { return }
            problem = result.problem
            use(result.mode, for: model)
            if result.repair {
                self.lastRepair = Date()
                let failure = await Task.detached(priority: .utility) {
                    let agent = Self.dispatchAgent
                    do { try await agent.unregister(); try agent.register(); return nil as String? }
                    catch { return error.localizedDescription }
                }.value
                guard !Task.isCancelled else { return }
                if let failure { problem = failure }
            }
            agentCheck = nil
        }
        agentCheck = check
        return check
    }

    private nonisolated static var dispatchAgent: SMAppService { SMAppService.agent(plistName: "org.facienda.dispatch.plist") }

    private nonisolated static func inspectAgent(runner: NativeRunnerState?, lastRepair: Date) -> AgentCheck {
        let agent = dispatchAgent
        var status = agent.status, problem: String?
        if status != .enabled {
            do { try agent.register(); UserDefaults.standard.set(agentStamp, forKey: stampKey) }
            catch { problem = error.localizedDescription }
            status = agent.status
        }
        guard status == .enabled else {
            return AgentCheck(mode: status == .requiresApproval ? .needsApproval : .inApp, problem: problem)
        }
        // A registered agent still has to be running before the app gives up the queue.
        let running = anotherDispatcherHolds(runner) || agentRuns
        let stamp = agentStamp
        let changed = UserDefaults.standard.string(forKey: stampKey) != stamp
        if changed { UserDefaults.standard.set(stamp, forKey: stampKey) }
        return AgentCheck(mode: running ? .agent : .inApp, problem: problem,
                          repair: changed || (!running && Date().timeIntervalSince(lastRepair) > 600))
    }

    private func use(_ mode: Mode, for model: AppModel) {
        self.mode = mode
        if mode == .agent { stopInApp(); return }
        let library = model.store.url.standardizedFileURL
        // Until the agent may run, the app delivers while it is open.
        guard inApp?.library != library else { return }
        stopInApp()
        let helper = model.mcpHelperPath, executable = model.executable
        // Not utility: the dispatcher holds the library's write lock, and throttled it held it for seconds.
        inApp = (library, Task.detached(priority: .medium) {
            guard let store = try? LibraryHome.open(at: library) else { return }
            await CodexDispatcher(store: store, helper: helper, executable: executable, log: { NSLog("%@", $0) }).run()
        })
    }

    private nonisolated static let stampKey = "dispatchAgentStamp"
    /// Which agent binary is registered: its size and modification date change with every build.
    private nonisolated static var agentStamp: String {
        let path = Bundle.main.bundleURL.appending(path: "Contents/Helpers/facienda-dispatch").path
        let info = try? FileManager.default.attributesOfItem(atPath: path)
        return "\((info?[.size] as? Int) ?? 0)-\((info?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0)"
    }

    /// The agent waits for the user's approval in System Settings › General › Login Items.
    func openLoginItems() { SMAppService.openSystemSettingsLoginItems() }

    /// The installed app's agent process is running, whichever build asks.
    private nonisolated static var agentRuns: Bool {
        let agentPath = "/Applications/Facienda.app/Contents/Helpers/facienda-dispatch"
        var pids = [pid_t](repeating: 0, count: Int(proc_listallpids(nil, 0)) + 64)
        let count = Int(proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size)))
        var path = [CChar](repeating: 0, count: 4096)
        return pids.prefix(max(0, count)).contains { pid in
            pid > 0 && proc_pidpath(pid, &path, UInt32(path.count)) > 0 && String(cString: path) == agentPath
        }
    }

    /// Another living dispatcher holds the queue, such as the agent. One that stopped cleanly gave it back, and one
    /// that is gone has its hold taken over, so neither counts.
    private nonisolated static func anotherDispatcherHolds(_ runner: NativeRunnerState?) -> Bool {
        guard let runner, let holder = runner.leaseHolder, holder != CodexDispatcher.processHolder,
              (runner.leaseUntil ?? .distantPast) > Date() else { return false }
        return !FaciendaStore.holderIsGone(holder)
    }

    /// The app is quitting: its dispatcher gives the queue back, so the agent takes it at once instead of waiting
    /// out the lease.
    func stopForQuit() {
        agentCheck?.cancel()
        agentCheck = nil
        guard let library = inApp?.library else { return }
        stopInApp()
        try? LibraryHome.open(at: library).endRunnerTurn(runnerId: CodexDispatcher.runnerId, holder: CodexDispatcher.processHolder)
    }

    private func stopInApp() { inApp?.task.cancel(); inApp = nil }
}
