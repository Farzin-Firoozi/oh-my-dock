import AppKit

/// Runs the launch work, and before the app quits (Cmd-Q or any other quit path) lets a running
/// Dock change settle and reverts an active Dock preferences preview. The decisions live in
/// `StartupSequence`, `TerminationGuard` and `PreviewQuitCoordinator`; this only adapts them to
/// AppKit's launch callback and its `.terminateLater` / reply handshake.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// Set once by `OhMyDockApp` before the first quit can happen.
    static var quitCoordinator: PreviewQuitCoordinator?
    /// Handles `ohmydock://` URLs once the menu bar has finished starting.
    static var urlRouter: OhMyDockURLRouter?

    /// Lets a running Dock change finish or roll back before the app exits.
    static var terminationGuard: TerminationGuard?
    /// Launch work, set once by `OhMyDockApp`: loading profiles (with the first-launch capture),
    /// then whatever needs them (settings and hotkeys, the update check).
    static var startup: (@MainActor () async -> Void)?
    static var afterStartup: (@MainActor () async -> Void)?

    private var pendingURLs: [URL] = []
    private let startupSequence = StartupSequence()
    private let dockIcon = DockIconPolicy()

    func applicationDidFinishLaunching(_ notification: Notification) {
        dockIcon.start()
        startupSequence.begin(
            start: { await Self.startup?() },
            didStart: { [weak self] in
                guard let self else { return }
                Task { await self.drainPendingURLs() }
            },
            then: { await Self.afterStartup?() }
        )
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingURLs.append(contentsOf: urls)
        Task { await drainPendingURLs() }
    }

    /// URLs wait until `MenuBarViewModel.start()` has finished (including first-launch capture).
    private func drainPendingURLs() async {
        guard startupSequence.isComplete, let router = Self.urlRouter else { return }
        let batch = pendingURLs
        pendingURLs.removeAll()
        for url in batch {
            await router.handle(url)
        }
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        let guardian = Self.terminationGuard
        let mustWait = guardian?.mustWait ?? false
        let hasPreview = Self.quitCoordinator?.hasActivePreview ?? false
        guard mustWait || hasPreview else { return .terminateNow }
        Task { @MainActor in
            // A Dock change first: it must not be cut off between its writes and its rollback.
            await guardian?.settle()
            guard let coordinator = Self.quitCoordinator, coordinator.hasActivePreview else {
                sender.reply(toApplicationShouldTerminate: true)
                return
            }
            let outcome = await coordinator.revertForQuit()
            sender.reply(toApplicationShouldTerminate: outcome.leavesDockRestored || Self.confirmQuitAnyway(outcome))
        }
        return .terminateLater
    }

    /// The preview is still on the Dock; let the user choose between quitting anyway and staying.
    private static func confirmQuitAnyway(_ outcome: PreviewQuitCoordinator.Outcome) -> Bool {
        let alert = NSAlert()
        alert.messageText = "The Dock preview couldn't be reverted"
        alert.informativeText = (outcome == .timedOut ? "Reverting took too long. " : "")
            + "Your Dock may still show previewed preferences. After quitting, restore “Before previewing Dock preferences” from History."
        alert.addButton(withTitle: "Quit Anyway")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }
}
