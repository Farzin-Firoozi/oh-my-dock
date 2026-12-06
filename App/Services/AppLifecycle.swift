import Foundation

/// The work the app does once at launch: load profiles (with the first-launch capture), then
/// everything that depends on them (hotkey registration, queued URLs, the update check).
///
/// It runs from `applicationDidFinishLaunching`, not from the popover: a menu bar app's popover
/// content is not built until the icon is first clicked, and hotkeys, Shortcuts and `ohmydock://`
/// URLs must work for someone who never clicks it.
@MainActor
final class StartupSequence {
    private(set) var isComplete = false
    private var task: Task<Void, Never>?

    /// Starts the sequence the first time it is called and returns its task; later calls return
    /// the same task and start nothing.
    ///
    /// - Parameters:
    ///   - start: loads the profiles. Everything else waits for it.
    ///   - didStart: runs right after `start`, once `isComplete` is true (drain queued URLs).
    ///   - then: the rest of the launch work, which may be slow (settings, update check).
    @discardableResult
    func begin(
        start: @escaping @MainActor () async -> Void,
        didStart: @escaping @MainActor () -> Void = {},
        then: @escaping @MainActor () async -> Void = {}
    ) -> Task<Void, Never> {
        if let task { return task }
        let task = Task { @MainActor in
            await start()
            self.isComplete = true
            didStart()
            await then()
        }
        self.task = task
        return task
    }
}

/// Keeps the app from quitting in the middle of a Dock change. Quitting while tiles are being
/// written would end the process before `ProfileApplier` can finish or roll back, leaving the Dock
/// half-written with its snapshot unrestored.
@MainActor
struct TerminationGuard {
    let gate: DockOperationGate
    /// Stops the menu bar's running operation (declines an open question, cancels the apply). The
    /// applier then either completes a change that was already verified or rolls it back.
    let cancelRunningOperation: @MainActor () -> Void

    /// A Dock operation is running: the quit has to wait for `settle()`.
    var mustWait: Bool { gate.isBusy }

    /// How long a quit waits for running operations. Writing and rolling back a Dock change takes
    /// a few seconds; an operation of a Shortcut or an `ohmydock://` URL that is still waiting for
    /// an answer or for another process's lock cannot be cancelled from here and may sit for
    /// minutes, and the quit must not hang on it.
    var patience: Duration = .seconds(20)
    var pollInterval: Duration = .milliseconds(50)

    /// Cancels what can be cancelled and resolves once no operation is running or queued, so the
    /// Dock is in a known state (the new one or the previous one) when the app exits. Gives up
    /// after `patience`.
    func settle() async {
        guard gate.isBusy else { return }
        cancelRunningOperation()
        let deadline = ContinuousClock.now + patience
        while gate.isBusy, ContinuousClock.now < deadline {
            try? await Task.sleep(for: pollInterval)
        }
    }
}
