import Observation
import Synchronization
import Testing

@MainActor @Test func ordinaryReplyEditsKeepTaskActionsStable() {
    let draft = TaskReplyDraft()
    let changes = Mutex(0)
    let observeActions = {
        withObservationTracking {
            _ = draft.hasWords
            _ = draft.selectedSuggestion
        } onChange: {
            changes.withLock { $0 += 1 }
        }
    }

    observeActions()
    draft.text = " \n\t"
    #expect(changes.withLock { $0 } == 0)
    draft.text = "F"
    #expect(draft.hasWords && changes.withLock { $0 } == 1)

    observeActions()
    for text in ["Fo", "Fol", "Follow up", "Follow up\n"] { draft.text = text }
    #expect(draft.text == "Follow up\n" && changes.withLock { $0 } == 1)
    draft.text = ""
    #expect(!draft.hasWords && changes.withLock { $0 } == 2)
}

@MainActor @Test func anEditedReplyOnlySelectsTheSuggestionWhenItMatches() {
    let draft = TaskReplyDraft()
    let words = "Follow up"
    draft.text = words
    #expect(draft.selectedSuggestion == nil)
    #expect(draft.toggleSuggestion(words))
    #expect(draft.selectedSuggestion == words)
    #expect(!draft.isUserAuthored(words))

    draft.text += " "
    #expect(draft.selectedSuggestion == nil)
    #expect(!draft.isUserAuthored(words))
    draft.text = "Edited reply"
    #expect(draft.isUserAuthored(draft.text))
    draft.text = words
    #expect(draft.selectedSuggestion == words)
    #expect(!draft.toggleSuggestion(words))
    #expect(draft.text.isEmpty && draft.selectedSuggestion == nil)
}
