import AppKit
import Testing

@MainActor @Test func typingContinuesWhileWorkspacesShareASlowDispatcherCheck() async throws {
    let host = DispatcherHost()
    let model = try AppModel(demo: true, seed: false)
    let input = NSTextView()
    let (started, signal) = AsyncStream<Void>.makeStream()
    let release = DispatchSemaphore(value: 0)

    let check = host.checkInstalledAgent(for: model) { _, _ in
        #expect(!Thread.isMainThread)
        signal.yield(())
        signal.finish()
        #expect(release.wait(timeout: .now() + 5) == .success)
        return .init(mode: .agent)
    }
    for await _ in started { break }

    let repeated = host.checkInstalledAgent(for: model) { _, _ in
        Issue.record("A second workspace started another dispatcher check")
        return .init(mode: .agent)
    }
    #expect(check == repeated)
    input.insertText("Still typing", replacementRange: input.selectedRange())
    #expect(input.string == "Still typing")
    #expect(host.mode == .stopped)
    release.signal()
    await check.value
    #expect(host.mode == .agent)
}
