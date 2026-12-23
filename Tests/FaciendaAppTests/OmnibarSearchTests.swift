import Foundation
import Testing
import FaciendaCore

private func searchStore() throws -> FaciendaStore {
    let library = try FaciendaStore(url: FileManager.default.temporaryDirectory.appending(path: "OmnibarSearchTests/\(UUID().uuidString)/tasks.sqlite"))
    return library.scoped(to: try library.defaultWorkspace().id)
}

@MainActor @Test func omnibarSearchSharesAllBoardMatchesAndLoadsPlaces() async throws {
    let store = try searchStore(), search = OmnibarSearch()
    let group = try store.createGroup(name: "Search work")
    var tasks: [FaciendaTask] = []
    for index in 0..<12 {
        let task = try store.create(FaciendaTask(title: "Omnibar search \(index)"))
        try store.assignGroup(taskId: task.id, groupId: group.id)
        tasks.append(task)
    }
    var partial = FaciendaTask(title: "Omnibar colors")
    partial.updatedAt = Date(timeIntervalSince1970: 0)
    partial = try store.create(partial)
    let elsewhere = store.library.scoped(to: try store.library.createWorkspace(name: "Elsewhere").id)
    let duplicate = try elsewhere.create(FaciendaTask(title: "Omnibar search"))
    let found = try #require(await search.find("omnibar search", in: store, debounce: false))
    #expect(found.hits.count == 8 && found.matchesHere)
    #expect(found.boardMatches == Set(tasks.map(\.id)))
    #expect(!found.boardMatches.contains(partial.id))
    #expect(found.hits.allSatisfy { $0.task.workspaceId == store.workspaceID })
    #expect(found.hits.allSatisfy { found.places[$0.task.id]?.groupID == group.id })
    // An exact open task still guards Return even when workspace priority leaves it outside the visible eight.
    #expect(found.duplicate?.id == duplicate.id)
    #expect(found.places[duplicate.id]?.workspaceID == elsewhere.workspaceID)

    let model = try AppModel(demo: true, seed: false, store: store)
    model.filterBoard("omnibar search", matching: found.boardMatches)
    #expect(Set(model.boardTasks(in: group.id).map(\.id)) == Set(tasks.map(\.id)))
    // A changed query invalidates only the lists, retaining the status lookups each visible row uses.
    _ = model.tasksByID
    model.filterBoard("colors", matching: [partial.id])
    #expect(model.derived.tasks != nil)
    #expect(model.boardTasks(in: nil).map(\.id) == [partial.id])
    model.search = ""
    #expect(model.boardTasks(in: group.id).count == tasks.count)
}

@MainActor @Test func omnibarSearchDiscardsSupersededAndCancelledQueries() async throws {
    let store = try searchStore(), search = OmnibarSearch()
    _ = try store.create(FaciendaTask(title: "Omnibar colors"))
    let latest = try store.create(FaciendaTask(title: "Keyboard focus"))
    let old = Task { await search.find("omnibar", in: store) }
    try await Task.sleep(for: .milliseconds(10))
    let found = await search.find("keyboard", in: store, debounce: false)
    #expect(found?.hits.map(\.task.id) == [latest.id])
    #expect(await old.value == nil)

    let cancelled = Task { await search.find("omnibar", in: store) }
    try await Task.sleep(for: .milliseconds(10))
    cancelled.cancel()
    #expect(await cancelled.value == nil)

    let cleared = Task { await search.find("keyboard", in: store) }
    try await Task.sleep(for: .milliseconds(10))
    search.cancel()
    #expect(await cleared.value == nil)
    #expect(await search.find("?!", in: store, debounce: false)?.hits.isEmpty == true)
}

/// Words left in the bar search again when a group's sheet folds. They must not hide the task just added there.
@MainActor @Test func wordsLeftInTheBarNeverHideTasksAddedSince() async throws {
    let store = try searchStore(), search = OmnibarSearch()
    let group = try store.createGroup(name: "Lanterns")
    func add(_ title: String) throws -> FaciendaTask {
        let task = try store.create(FaciendaTask(title: title))
        try store.assignGroup(taskId: task.id, groupId: group.id)
        return task
    }
    let match = try add("Lantern colors"), other = try add("Rope lengths")
    let model = try AppModel(demo: true, seed: false, store: store)
    model.refresh()
    func shown() -> Set<String> { Set(model.boardTasks(in: group.id).map(\.id)) }
    func find(_ words: String) async throws {
        model.startSearch(words)
        let found = try #require(await search.find(words, in: store, debounce: false))
        model.filterBoard(model.narrowsBoard(words, matching: found.boardMatches) ? words : "", matching: found.boardMatches)
    }

    try await find("colors")
    #expect(shown() == [match.id])
    // The sheet lets the search go while it is up, and the same words come back when it folds.
    model.startSearch("colors"); model.search = ""
    let added = try add("Sail repairs")
    model.refresh()
    try await find("colors")
    #expect(model.search == "colors" && shown() == [match.id, added.id])
    // One that arrives while the board is narrowed shows too.
    let arrived = try add("Anchor chain")
    model.refresh()
    #expect(shown() == [match.id, added.id, arrived.id])

    // Other words are a new search, over everything that is here by then.
    try await find("lengths")
    #expect(shown() == [other.id])
    // So are the same words, once the bar has been emptied.
    try await find("colors")
    model.startSearch(""); model.search = ""
    try await find("colors")
    #expect(shown() == [match.id])

    // Words that found nothing don't narrow the board to the one new task that has them.
    try await find("zebra")
    #expect(model.search.isEmpty)
    let zebra = try add("Zebra chat")
    model.refresh()
    try await find("zebra")
    #expect(model.search.isEmpty && shown() == [match.id, other.id, added.id, arrived.id, zebra.id])

    // Words brought along from another workspace leave the board whole, and end what narrowed it, until they change.
    try await find("colors")
    #expect(shown() == [match.id])
    model.setSearchAside("lengths")
    #expect(model.search.isEmpty && shown().count == 5)
    try await find("lengths")
    #expect(model.search.isEmpty && shown().count == 5)
    try await find("colors")
    #expect(shown() == [match.id])
}
