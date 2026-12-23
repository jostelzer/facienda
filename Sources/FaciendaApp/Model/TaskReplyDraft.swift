import Foundation
import Observation

/// The field observes every edit. The task's actions only need to know if there are words or the suggestion is selected.
@MainActor @Observable final class TaskReplyDraft {
    var text = "" {
        didSet {
            hasWords = text.unicodeScalars.contains { !CharacterSet.whitespacesAndNewlines.contains($0) }
            selectedSuggestion = text == insertedSuggestion ? insertedSuggestion : nil
        }
    }
    private(set) var hasWords = false
    private(set) var selectedSuggestion: String?
    @ObservationIgnored private var insertedSuggestion: String?

    /// Returns whether the field should take focus for editing the suggestion.
    func toggleSuggestion(_ words: String) -> Bool {
        if selectedSuggestion == words {
            clearSuggestion()
            text = ""
            return false
        }
        insertedSuggestion = words
        text = words
        // The user may already have typed these words, leaving the text setter with nothing to change.
        selectedSuggestion = words
        return true
    }

    func clearSuggestion() {
        insertedSuggestion = nil
        selectedSuggestion = nil
    }

    /// The sent text is already trimmed. Ignore surrounding whitespace when attributing the reply.
    func isUserAuthored(_ trimmedText: String) -> Bool {
        trimmedText != insertedSuggestion?.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
