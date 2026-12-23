import AppKit
import FaciendaCore
import FaciendaBridge


/// One look through Codex for the chat that received a parked delivery.
struct DeliverySearch: Equatable {
    var searching = true
    var chats: [CodexThread] = []
    var complete = false
    var error: String?
    var at = Date()
    /// Every chat since the delivery was read and none held its marker.
    var provedMissing: Bool { !searching && error == nil && complete && chats.isEmpty }
}

extension AppModel {
    func dispatch(_ task: FaciendaTask, reveal: Bool = true) async {
        guard !demo, !dispatching else { return }
        // Handing a Claude task to the Claude app can take seconds; the next task may start meanwhile and joins the line.
        guard let item = await enqueue(task, reveal: reveal) else { return }
        // An awake runner starts the session without a click; otherwise the task waits here until it wakes.
        if waitsForClaudeRunner(item) { await startWaitingClaudeTasks() }
    }
    private func enqueue(_ task: FaciendaTask, reveal: Bool) async -> NativeDispatch? {
        dispatching = true; startingTaskID = task.id
        defer { dispatching = false; startingTaskID = nil }
        do {
            let provider = agent(for: task), claude = provider == .claude
            // A task the agent cannot take now is kept, not queued: it would only sit there without saying why.
            rereadCheckIns()
            if let reason = whyDown(provider) {
                error = reason + " Your task is saved: once \(provider.name) is back, click it and choose Start."
                if !claude && !workspaceReady { showSettings = true }
                return nil
            }
            let task = try store.prepareWorkingFolder(taskId: task.id)
            if !claude, let folders = task.folders, !folders.isEmpty {
                if let group = groupMembers[task.id] { await syncCodexProject(group) } else { await syncWorkspaceProject(folders) }
            }
            let item = try store.enqueueDispatch(taskId: task.id)
            if reveal { destination = .dashboard; selection = task.id }
            refresh()
            return item
        } catch { self.error = error.localizedDescription; return nil }
    }
    func pendingDispatch(for taskID: String) -> NativeDispatch? {
        dispatches(for: taskID).first { item in
            if ["queued", "claimed", "dispatching"].contains(item.state) { return true }
            return item.kind == "check" && item.state == "started" && (checkPlansByTask[taskID] ?? []).contains { !$0.paused && $0.revision == item.checkRevision }
        }
    }
    /// Why the dispatcher last put this entry off, such as the chat being open in the Codex app.
    func deferReason(_ item: NativeDispatch) -> String? {
        guard item.availableAt != nil, let event = try? store.latestEvent(taskId: item.taskId, kind: "dispatch.deferred"), event.at >= item.requestedAt else { return nil }
        return event.payload
    }
    func recoveryDispatch(for taskID: String) -> NativeDispatch? {
        // Claude deliveries are retried by the Claude runner, which checks the session before sending again.
        dispatches(for: taskID).first { $0.state == "dispatching" && $0.availableAt != nil && $0.agent != .claude }
    }
    func retryUndelivered(_ item: NativeDispatch) {
        let evidence = deliverySearches[item.id]?.provedMissing == true
            ? "Facienda read every Codex chat active since this delivery was requested and none held its marker; the user selected Send again."
            : "User inspected native delivery and confirmed no chat/message was created, then selected Retry delivery in Facienda."
        perform {
            try store.retryUndeliveredDispatch(item.id, evidence: evidence)
            deliverySearches[item.id] = nil
            refresh()
            // On the board the task stays where it is; its dot shows it queued again.
            if destination != .dashboard { showTask(try store.task(item.taskId)) }
        }
    }
    /// Sends at once when every chat was read and none had it; otherwise asks first.
    func sendAgain(_ item: NativeDispatch) {
        if deliverySearches[item.id]?.provedMissing == true { retryUndelivered(item) } else { resendConfirmation = item }
    }
    /// What the last look for a parked delivery found, in one line.
    func deliverySummary(_ item: NativeDispatch) -> String {
        let checkNote = item.kind == "check" ? " Scheduled checks are not resent: drop it, then resume the check from its plan." : ""
        guard let search = deliverySearches[item.id] else {
            return (connected ? "Waiting to look through your Codex chats." : "Connect Codex so Facienda can look for the chat that received this.") + checkNote
        }
        if search.searching { return "Looking for this delivery in your Codex chats…" }
        if let error = search.error { return "Facienda could not look through your chats. " + error + checkNote }
        if search.chats.count > 1 { return "This delivery reached more than one chat. Keep the one that should carry on the task." }
        if search.provedMissing { return "Facienda checked every chat since this was sent and none received it." + checkNote }
        return "Facienda could not read every chat since this was sent, and found it in none it could read." + checkNote
    }
    /// Look again after ten minutes, or sooner if the user continued a blocked check's chat.
    func findParkedDeliveries() async {
        for item in nativeDispatches where item.state == "dispatching" && item.availableAt != nil && item.agent != .claude {
            if let last = deliverySearches[item.id] {
                let continued = item.kind == "check" && (chatEnds[item.taskId]?.saidAt ?? .distantPast) > last.at
                if last.searching || (!continued && Date().timeIntervalSince(last.at) < 600) { continue }
            }
            await findDelivery(item)
        }
    }
    /// One exact marker match proves the delivery happened. A paused check the user has since written past
    /// can step aside without claiming it arrived. Everything else waits for the user.
    func findDelivery(_ item: NativeDispatch) async {
        guard connected, !demo, deliverySearches[item.id]?.searching != true else { return }
        deliverySearches[item.id] = DeliverySearch()
        do {
            let result = try await DeliveryFinder.find(item, runnerThreadId: nativeRunner?.threadId, bridge: bridge)
            if result.chats.count == 1, let chat = result.chats.first {
                try store.acknowledgeRecoveredDispatch(item.id, threadId: chat.id, status: status(of: chat), source: .app)
            } else {
                guard let at = result.userMessageAt, try store.withdrawOvertakenCheck(item, userMessageAt: at) else {
                    deliverySearches[item.id] = DeliverySearch(searching: false, chats: result.chats, complete: result.complete)
                    return
                }
            }
            deliverySearches[item.id] = nil
            refresh()
        } catch is CancellationError { deliverySearches[item.id] = nil }
        catch { deliverySearches[item.id] = DeliverySearch(searching: false, error: error.localizedDescription) }
    }
    func useDeliveryChat(_ item: NativeDispatch, _ chat: CodexThread) {
        perform {
            try store.acknowledgeRecoveredDispatch(item.id, threadId: chat.id, status: status(of: chat), source: .user)
            deliverySearches[item.id] = nil
            refresh()
        }
    }
    private func status(of chat: CodexThread) -> String {
        (threads.first { $0.id == chat.id } ?? chat).statusLabel
    }
    func cancelStart(_ id: String) {
        perform {
            let cancelled = nativeDispatches.first { $0.id == id }
            let taskID = cancelled?.taskId
            if let taskID, let message = cancelled?.message { replyDrafts[taskID] = message }
            try store.cancelDispatch(id); refresh()
            if destination != .dashboard, let taskID, let task = tasks.first(where: { $0.id == taskID }) { showTask(task) }
        }
    }
    func reply(to task: FaciendaTask, text: String, reveal: Bool = true, userAuthored: Bool = true, attachments: [TaskAttachment] = []) -> Bool {
        guard !demo, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
        do {
            let provider = agent(for: task)
            rereadCheckIns()
            if let reason = whyDown(provider) { throw StoreError.invalid(reason + " Your reply is still here.") }
            guard pendingDispatch(for: task.id) == nil else { throw StoreError.invalid("A message is already queued for this task.") }
            _ = try store.enqueueDispatch(taskId: task.id, message: text, userAuthored: userAuthored, attachments: attachments)
            replyDrafts[task.id] = ""
            refresh(); if reveal { showTask(task) }; return true
        } catch { self.error = error.localizedDescription; return false }
    }

    /// A reply with pictures or files. They are copied into the task's folder first, as a new task's are, and the
    /// agent is told where the copies lie. Files alone go with a line naming them, which is not the user's wording.
    func reply(to task: FaciendaTask, text: String, files: [URL], userAuthored: Bool = true) async -> Bool {
        guard !demo, !files.isEmpty else { return false }
        let directory = store.taskFolder(task.id).appending(path: "Attachments")
        do {
            let copies = try await Task.detached(priority: .userInitiated) { try Self.copyAttachments(files, into: directory) }.value
            let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
            let sent = reply(to: task, text: words.isEmpty ? "Attached: " + copies.map(\.name).joined(separator: ", ") : words, reveal: false,
                             userAuthored: userAuthored && !words.isEmpty, attachments: copies)
            // Not sent, as when a message is already on its way: the copies would lie in the task's folder unexplained.
            if !sent { Self.discardCopies(copies) }
            return sent
        } catch { self.error = error.localizedDescription; return false }
    }
}
