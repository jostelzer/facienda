import AppKit
import UserNotifications
import FaciendaCore
import FaciendaBridge

/// Built-in memory talks to one warm, hidden Luna for the life of the app.
let memoryLuna = LunaMemoryInference()

extension AppModel {
    func start() {
        if !started {
            started = true
            serviceTask = Task { await runServices() }
            if !demo { Task { await offerAutomaticSources() } }
            readOlderChatEnds()
        }
    }
    func stop() async {
        serviceTask?.cancel(); serviceTask = nil
        cancelRefresh()
        memoryTask?.cancel(); memoryTask = nil
        deliveryTask?.cancel(); deliveryTask = nil
        indexTask?.cancel(); indexTask = nil
        // The Codex connection is shared with the other workspaces, so it stays up.
        started = false
        CFNotificationCenterRemoveObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(), nil, nil)
    }
    func runServices() async {
        // The window listens for library changes. Claude turn endings still wake each workspace's session watcher.
        CFNotificationCenterAddObserver(CFNotificationCenterGetDarwinNotifyCenter(), Unmanaged.passUnretained(self).toOpaque(), { _, pointer, _, _, _ in
            guard let pointer else { return }
            let address = UInt(bitPattern: pointer)
            Task { @MainActor in
                guard let pointer = UnsafeRawPointer(bitPattern: address) else { return }
                Unmanaged<AppModel>.fromOpaque(pointer).takeUnretainedValue().readClaudeSoon()
            }
        }, FaciendaStore.claudeTurnEndedNotification as CFString, nil, .deliverImmediately)
        if !demo, !connected { await codex.connectOnLaunch(); if connected { await pollThreads() } }
        while !Task.isCancelled {
            if !demo {
                await ClaudeUsage.shared.refreshIfDue()
                if memoryTask == nil {
                    memoryTask = Task { [weak self] in
                        await self?.syncMemory()
                        self?.memoryTask = nil
                    }
                }
                await sweep()
                let folder = store.workFolder
                freeDiskSpace = await Task.detached(priority: .utility) { DiskUsage.available(at: folder) }.value
                guard !Task.isCancelled else { return }
                if let today = Calendar.current.ordinality(of: .day, in: .era, for: Date()), backedUpDay != today {
                    backedUpDay = today
                    let library = store.library
                    Task.detached(priority: .utility) { LibraryHome.backUp(library) }
                }
                // Codex work goes out through Facienda's dispatcher, which needs no Codex connection here.
                if workspaceReady, nativeRunner?.isDispatcher == true { startDispatcher(self) }
                // Claude sessions are read from their transcripts, with or without a Codex connection.
                await refreshClaudeSessions()
                // A connection that survived a whole tick is stable, so reset the backoff.
                if connected {
                    codex.confirmStable(); await pollThreads(); indexChats()
                    await confirmPendingProjectName()
                    await archiveRunnerRuns()
                    if codex.usageIsStale { await refreshUsage() }
                    if deliveryTask == nil {
                        deliveryTask = Task { [weak self] in
                            await self?.findParkedDeliveries()
                            self?.deliveryTask = nil
                        }
                    }
                }
                else if codex.reconnectIsDue { await connect() }
                await markChatsRead()
                if !Task.isCancelled { refreshSoon() }
            }
            do { try await Task.sleep(for: .seconds(30)) } catch { return }
        }
    }
    func syncMemory() async {
        guard !demo, !memorySyncing, (try? store.memorySettings().enabled) == true else { return }
        memorySyncing = true
        defer {
            memorySyncing = false
            if !Task.isCancelled { refreshSoon() }
        }
        do {
            memoryError = nil
            if connected {
                let ids = Array(Set(links.map(\.codexThreadId))).sorted()
                for _ in 0..<min(2, ids.count) {
                    let id = ids[memoryCursor % ids.count]
                    memoryCursor += 1
                    do {
                        let response = try await bridge.readThread(id), store = store
                        try await Task.detached(priority: .utility) { try ThreadMemory.capture(response, threadId: id, store: store) }.value
                    }
                    catch { memoryError = "Chat capture: " + error.localizedDescription }
                }
            }
            try await WorkspaceMemoryService(store: store, inference: memoryLuna).synchronize()
        } catch { memoryError = error.localizedDescription }
    }

    func enableNotifications() async {
        do { notificationEnabled = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]); UserDefaults.standard.set(notificationEnabled, forKey: "notificationsEnabled") }
        catch { self.error = error.localizedDescription }
    }
    func sweep() async {
        do {
            try store.surfaceStaleApprovals()
            let due = try store.claimDue()
            for task in due where notificationEnabled { try await notify(task.id, identifier: "followup-\(task.id)") }
            // Waits that ended since the last sweep, whichever process noticed first.
            for wait in try store.claimWaitNotices() where wait.state != "cancelled" && notificationEnabled {
                try await notify(wait.taskId, identifier: "wait-\(wait.taskId)")
            }
        } catch { backgroundFailed(error) }
    }
    /// A pass of the 30-second loop failed. Another process holding the library a moment too long is not worth an alert:
    /// the next pass tries again. Every workspace visited since launch runs this loop, and an alert kept by one off
    /// screen only appeared when the user next opened it, as if switching workspace had failed.
    func backgroundFailed(_ error: any Error) {
        if !FaciendaStore.isBusy(error) { self.error = error.localizedDescription }
    }
    /// Shows the task's next step as a notification. A failure is recorded on the task.
    private func notify(_ taskID: String, identifier: String) async throws {
        guard let task = try store.taskForNotification(taskID) else { return }
        let content = UNMutableNotificationContent(); content.title = task.displayName; content.body = task.nextAction; content.sound = .default; content.userInfo = ["taskId": task.id]
        do { try await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil)) }
        catch { try store.record(TaskEvent(taskId: task.id, source: .app, kind: "notification.failed", payload: error.localizedDescription)) }
    }
}
