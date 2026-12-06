import AppKit
import OhMyDockCore
import SwiftUI

/// The app's one window: the profile editor (profile sidebar, Dock canvas, the profile's Dock
/// preferences in a popover from the toolbar)
/// and, from the toolbar's Settings button, the app settings in place of a profile.
/// Host it in a `Window(…, id: "editor")` scene.
struct EditorWindow: View {
    @State private var model: EditorViewModel
    @State private var panel: PrefsPanelViewModel
    @State private var showsDockPrefs = false
    /// Another profile was picked while a Dock preview is up: ask what to do with the preview.
    @State private var asksAboutPreview = false
    private let quit: PreviewQuitCoordinator
    private let activate: (UUID) -> Void
    private let activationBlocked: (String) -> Void
    private let navigation: EditorNavigation
    private let settingsPane: () -> AnyView
    @AppStorage(MockupSettingsStore.plainStripKey) private var plainStrip = false

    /// The store is the app-wide `ProfileStore`, so editor edits and other writers see the same files.
    /// `gate` is the app-wide Dock operation gate; previews run through it.
    init(
        store: any EditorProfileStore,
        previewer: any DockPrefsPreviewing,
        gate: DockOperationGate,
        profileStoreChanges: DockChangeSignal,
        quit: PreviewQuitCoordinator,
        navigation: EditorNavigation? = nil,
        settingsPane: @escaping () -> AnyView = { AnyView(EmptyView()) },
        activate: @escaping (UUID) -> Void,
        activationBlocked: @escaping (String) -> Void = { _ in }
    ) {
        self.navigation = navigation ?? EditorNavigation()
        self.settingsPane = settingsPane
        self.quit = quit
        self.activate = activate
        self.activationBlocked = activationBlocked
        let editor = EditorViewModel(store: store, gate: gate, storeChanges: profileStoreChanges)
        _model = State(initialValue: editor)
        _panel = State(initialValue: PrefsPanelViewModel(
            previewer: previewer,
            gate: gate,
            persist: { [weak editor] id, prefs in editor?.setPrefs(prefs, for: id) ?? false }
        ))
    }

    var body: some View {
        NavigationSplitView {
            ProfileSidebar(model: model, navigation: navigation)
                .navigationSplitViewColumnWidth(min: 190, ideal: 230, max: 320)
        } detail: {
            detail
        }
        .frame(minWidth: 760, minHeight: 440)
        .toolbar {
            // Window-wide, so it is there on the settings page too (to leave it).
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: Binding(
                    get: { navigation.showsSettings },
                    set: { $0 ? navigation.showSettings() : navigation.showProfiles() }
                )) {
                    Label("Settings", systemImage: "gearshape")
                }
                .keyboardShortcut(",")
                .help("Hotkeys, launch at login, updates and URL control")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            if panel.isPreviewing { PreviewBanner(panel: panel) }
        }
        .animation(.snappy, value: panel.isPreviewing)
        .background(WindowCloseGuard { window in confirmClose(window) })
        .onChange(of: model.selectedProfile?.prefs, initial: true) { syncPanel() }
        .onChange(of: model.selectedProfileID) {
            syncPanel()
            if panel.isPreviewing { asksAboutPreview = true }
        }
        .onChange(of: navigation.requestedProfileID) { selectRequestedProfile() }
        .confirmationDialog(
            "Dock preview is active",
            isPresented: $asksAboutPreview
        ) {
            Button("Revert Preview") { Task { _ = await panel.resolvePreview(revert: true) } }
            Button("Keep Dock Changes") { Task { _ = await panel.resolvePreview(revert: false) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Your Dock currently shows previewed preferences. Revert them, or keep what's on the Dock now?")
        }
        .task {
            quit.register(panel)
            await model.load()
            selectRequestedProfile()
            NSApp.activate()
        }
        .alert("Can’t Make That Change", isPresented: errorBinding) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.error?.errorDescription ?? "")
        }
        .alert(
            "Profile changed on disk",
            isPresented: Binding(
                get: { model.storeConflict != nil },
                set: { if !$0 { model.dismissStoreConflict() } }
            )
        ) {
            Button("Reload") { Task { await model.reloadOpenProfileFromDisk() } }
            Button("Keep mine") { Task { await model.keepLocalProfileDespiteConflict() } }
            Button("Cancel", role: .cancel) { model.dismissStoreConflict() }
        } message: {
            Text(model.storeConflict ?? "")
        }
    }

    @ViewBuilder
    private var detail: some View {
        if navigation.showsSettings {
            settingsPane()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle("Settings")
                .navigationSubtitle("")
        } else if let profile = model.selectedProfile {
            DockCanvas(model: model, profile: profile, panel: panel, openDockPrefs: { showsDockPrefs = true })
                .frame(minWidth: 0, maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle(profile.name)
            .navigationSubtitle(subtitle(for: profile))
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        let id = profile.id
                        Task {
                            // Activate applies the stored profile: wait for the edits on screen
                            // to be saved, and refuse when they could not be.
                            if let reason = await model.readinessToActivate() {
                                activationBlocked(reason)
                            } else {
                                activate(id)
                            }
                        }
                    } label: {
                        Label("Activate", systemImage: "play.fill")
                    }
                    .help("Apply this profile to your Dock")
                }
                ToolbarItem(placement: .primaryAction) {
                    Toggle(isOn: $plainStrip) {
                        Label("Plain Strip", systemImage: "rectangle.split.3x1")
                    }
                    .help("Show the Dock as a flat strip instead of inside a MacBook")
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        showsDockPrefs.toggle()
                    } label: {
                        Label("Dock Preferences", systemImage: "dock.rectangle")
                    }
                    .help("Size, position and hiding of the Dock for this profile")
                    // A popover, not a sheet: the mockup stays in view and shows each change.
                    .popover(isPresented: $showsDockPrefs, arrowEdge: .bottom) {
                        dockPrefsPopover
                    }
                }
            }
        } else {
            ContentUnavailableView(
                "No Profile Selected",
                systemImage: "dock.rectangle",
                description: Text("Choose a profile in the sidebar, or add one with the + button.")
            )
        }
    }

    /// The profile's Dock preferences. Tiles are edited on the mockup itself (drag, Delete,
    /// right-click).
    private var dockPrefsPopover: some View {
        PrefsPanelView(panel: panel)
            .frame(width: 340, height: 480)
    }

    /// The popover's Edit button asked for a profile: select it once the list has it.
    private func selectRequestedProfile() {
        guard model.isLoaded, let id = navigation.takeRequestedProfile() else { return }
        if model.profiles.contains(where: { $0.id == id }) { model.selectedProfileID = id }
    }

    private func syncPanel() {
        let profile = model.selectedProfile
        panel.bind(profileID: profile?.id, name: profile?.name, prefs: profile?.prefs)
    }

    /// Offers to revert a Dock preview before the window closes. Holds the close while asking.
    private func confirmClose(_ window: NSWindow) -> Bool {
        guard panel.isPreviewing else { return true }
        let alert = NSAlert()
        alert.messageText = "Revert the Dock preview?"
        alert.informativeText = "Your Dock currently shows previewed preferences. Revert them, or keep what's on the Dock now?"
        alert.addButton(withTitle: "Revert and Close")
        alert.addButton(withTitle: "Keep and Close")
        alert.addButton(withTitle: "Cancel")
        alert.beginSheetModal(for: window) { response in
            let revert = response == .alertFirstButtonReturn
            guard revert || response == .alertSecondButtonReturn else { return }
            Task { @MainActor in
                if await panel.resolvePreview(revert: revert) { window.close() }
            }
        }
        return false
    }

    private func subtitle(for profile: Profile) -> String {
        let count = profile.apps.count + profile.others.count
        return count == 1 ? "1 tile" : "\(count) tiles"
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.error != nil },
            set: { if !$0 { model.dismissError() } }
        )
    }
}
