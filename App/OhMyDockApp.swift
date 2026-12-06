import OhMyDockCore
import SwiftUI

@main
struct OhMyDockApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var shell: AppEnvironment.Shell
    /// What the one window shows: a profile or the settings.
    @State private var navigation = EditorNavigation()

    init() {
        let shell = AppEnvironment.makeShell()
        _shell = State(initialValue: shell)
        AppDelegate.quitCoordinator = shell.previewQuit
        AppDelegate.urlRouter = shell.urlRouter
        AppDelegate.terminationGuard = TerminationGuard(
            gate: shell.gate,
            cancelRunningOperation: { shell.menuBar.cancelOperation() }
        )
        // The popover's content is not built until it is first opened, so the launch work
        // (first-launch capture, profile list, hotkeys, queued URLs) cannot live in its `.task`:
        // the app delegate runs it when the app has finished launching.
        AppDelegate.startup = { await shell.menuBar.start() }
        AppDelegate.afterStartup = {
            await shell.settings.load()
            await shell.updates.checkIfDue()
        }
        // Hotkeys follow the profile list whether or not the popover was ever opened.
        let hotkeys = shell.hotkeys
        shell.menuBar.onProfilesChanged = { hotkeys.sync(profiles: $0) }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(model: shell.menuBar, updates: shell.updates, navigation: navigation)
                .background { URLWindowObserver(navigation: navigation) }
        } label: {
            Image("MenuBarIcon")
                .accessibilityLabel("Oh My Dock")
        }
        .menuBarExtraStyle(.window)

        // Profiles and settings share this window; there is no separate Settings scene.
        Window("Oh My Dock", id: "editor") {
            EditorWindow(
                store: shell.profiles,
                previewer: shell.prefsPreviewer,
                gate: shell.gate,
                profileStoreChanges: shell.profileStoreChanges,
                quit: shell.previewQuit,
                navigation: navigation,
                settingsPane: { AnyView(SettingsView(model: shell.settings, updates: shell.updates)) },
                activate: { shell.menuBar.applyFromEditor(profileID: $0) },
                activationBlocked: { shell.menuBar.reportEditorActivationBlocked($0) }
            )
        }
        .defaultSize(width: 900, height: 600)

        Window("History", id: "history") { HistoryWindow(model: shell.history) }
        .defaultSize(width: 700, height: 420)
    }
}
