import OhMyDockCore
import SwiftUI

/// Grouped form for the selected profile's Dock preferences, with capture, reset and live preview.
/// The Dock settings the selected profile changes, as a list the user adds to and removes from.
/// Only listed settings change when the profile is applied; everything else stays as it is.
struct PrefsPanelView: View {
    @Bindable var panel: PrefsPanelViewModel
    /// Where controls sit for a key with no value. Display only, never saved.
    private let shown = DockPrefs.displayDefaults

    /// The settings, grouped as the Add menu lists them.
    private static let groups: [(String, [DockPrefs.Key])] = [
        ("Size", [.tileSize, .magnification, .largeSize]),
        ("Position & Hiding", [.orientation, .autohide, .autohideDelay, .autohideTimeModifier]),
        ("Behavior", [.minimizeEffect, .minimizeToApplication, .launchAnimation, .showProcessIndicators, .showRecents, .staticOnly, .scrollToOpen]),
    ]

    var body: some View {
        Form {
            if let message = panel.message {
                Section { MessageRow(message: message) { panel.dismissMessage() } }
            }

            Section {
                if panel.setKeys.isEmpty {
                    Text("Nothing yet. Add a setting to change it when this profile is applied.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(panel.setKeys, id: \.self) { key in
                        HStack(spacing: 8) {
                            control(for: key)
                            Button {
                                withAnimation(.snappy) { panel.setIncluded(key, false) }
                            } label: {
                                Image(systemName: "minus.circle.fill")
                                    .foregroundStyle(.secondary)
                            }
                            .buttonStyle(.borderless)
                            .help("Remove. Applying the profile leaves this as it is on your Mac.")
                            .accessibilityLabel("Remove \(DockPrefsSummary.title(key))")
                        }
                    }
                }
                addMenu
            } header: {
                Text("When applied, this profile changes")
            } footer: {
                Text("Everything else stays as it is on your Mac.")
            }

            toolsSection
        }
        .formStyle(.grouped)
        .animation(.snappy, value: panel.setKeys)
        .onAppear { panel.refreshCurrentDock() }
    }

    private var addMenu: some View {
        Menu {
            ForEach(Self.groups, id: \.0) { group in
                let available = group.1.filter { !panel.isSet($0) }
                if !available.isEmpty {
                    Section(group.0) {
                        ForEach(available, id: \.self) { key in
                            Button(DockPrefsSummary.title(key)) { panel.setIncluded(key, true) }
                        }
                    }
                }
            }
            Divider()
            Button("Add All, as the Dock Is Now") { panel.captureFromDock() }
                .disabled(panel.isPreviewing)
        } label: {
            Label("Add Setting", systemImage: "plus")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .disabled(panel.setKeys.count == DockPrefs.Key.allCases.count)
        .help("Pick a setting this profile should change. It starts at the value your Dock uses now.")
    }

    // MARK: - Controls

    @ViewBuilder
    private func control(for key: DockPrefs.Key) -> some View {
        switch key {
        case .tileSize:
            slider(key, \.tileSize, title: "Icon size", help: "Size of Dock icons.", step: 1) { "\(Int($0)) pt" }
        case .largeSize:
            slider(key, \.largeSize, title: "Magnified size", help: "Icon size under the pointer. Used when magnification is on.", step: 1) { "\(Int($0)) pt" }
        case .autohideDelay:
            slider(key, \.autohideDelay, title: "Show delay", help: "How long the pointer rests at the edge before the Dock appears. Used when auto-hide is on.", step: 0.05) {
                $0.formatted(.number.precision(.fractionLength(2))) + " s"
            }
        case .autohideTimeModifier:
            slider(key, \.autohideTimeModifier, title: "Animation time", help: "How long the Dock takes to slide in and out. Lower is faster. Used when auto-hide is on.", step: 0.05) {
                $0.formatted(.number.precision(.fractionLength(2))) + " s"
            }
        case .orientation:
            Picker("Position on screen", selection: Binding(
                get: { value(\.orientation) },
                set: { panel.set(\.orientation, to: $0) }
            )) {
                Text("Left").tag(DockPrefs.Orientation.left)
                Text("Bottom").tag(DockPrefs.Orientation.bottom)
                Text("Right").tag(DockPrefs.Orientation.right)
            }
            .pickerStyle(.segmented)
            .systemDefaultNote(isReset(key))
        case .minimizeEffect:
            Picker("Minimize windows using", selection: Binding(
                get: { value(\.minimizeEffect) },
                set: { panel.set(\.minimizeEffect, to: $0) }
            )) {
                Text("Genie effect").tag(DockPrefs.MinimizeEffect.genie)
                Text("Scale effect").tag(DockPrefs.MinimizeEffect.scale)
                Text("Suck effect").tag(DockPrefs.MinimizeEffect.suck)
            }
            .systemDefaultNote(isReset(key))
        case .magnification:
            toggle(key, \.magnification, "Magnification", help: "Enlarge icons under the pointer.")
        case .autohide:
            toggle(key, \.autohide, "Automatically hide and show the Dock")
        case .minimizeToApplication:
            toggle(key, \.minimizeToApplication, "Minimize windows into application icon")
        case .launchAnimation:
            toggle(key, \.launchAnimation, "Animate opening applications")
        case .showProcessIndicators:
            toggle(key, \.showProcessIndicators, "Show indicators for open applications")
        case .showRecents:
            toggle(key, \.showRecents, "Show suggested and recent apps")
        case .staticOnly:
            toggle(key, \.staticOnly, "Show only running applications", help: "Hides every icon that isn't open. Useful for presentations.")
        case .scrollToOpen:
            toggle(key, \.scrollToOpen, "Scroll to open stacks and windows", help: "Scrolling up over an icon opens its stack or shows its windows.")
        }
    }

    private func slider(
        _ key: DockPrefs.Key,
        _ keyPath: WritableKeyPath<DockPrefs, Double?>,
        title: String,
        help: String,
        step: Double,
        format: @escaping (Double) -> String
    ) -> some View {
        PrefSlider(
            title: title, help: help,
            value: value(keyPath), isSystemDefault: isReset(key), range: key.allowedRange!, step: step,
            format: format
        ) { panel.set(keyPath, to: $0) }
    }

    private func toggle(_ key: DockPrefs.Key, _ keyPath: WritableKeyPath<DockPrefs, Bool?>, _ title: String, help: String? = nil) -> some View {
        Toggle(title, isOn: flag(keyPath))
            .systemDefaultNote(isReset(key))
            .help(help ?? "")
    }

    private var toolsSection: some View {
        Section {
            HStack {
                Menu("More") {
                    Button("Set Listed Settings to macOS Defaults") { panel.resetListedToDefaults() }
                        .disabled(panel.setKeys.isEmpty)
                    Button("Remove All", role: .destructive) { panel.removeAll() }
                        .disabled(panel.setKeys.isEmpty)
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                Spacer()
                Button(panel.isPreviewing ? "Update Preview" : "Preview on Dock", systemImage: "eye") {
                    Task { await panel.preview() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(panel.isBusy || panel.setKeys.isEmpty)
            }
            if let busy = panel.gate.current, panel.isWorking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("\(busy)…").font(.callout).foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("Preview puts only the listed settings on your Dock (it restarts once). You can revert it at any time.")
        }
    }

    // MARK: - Helpers

    /// The profile's value, else the Dock's current one, else where macOS starts.
    private func value<T>(_ keyPath: KeyPath<DockPrefs, T?>) -> T {
        panel.prefs?[keyPath: keyPath] ?? panel.currentDock?[keyPath: keyPath] ?? shown[keyPath: keyPath]!
    }

    private func isReset(_ key: DockPrefs.Key) -> Bool {
        panel.prefs?.resetKeys.contains(key) ?? false
    }

    private func flag(_ keyPath: WritableKeyPath<DockPrefs, Bool?>) -> Binding<Bool> {
        Binding(get: { value(keyPath) }, set: { panel.set(keyPath, to: $0) })
    }
}

/// Slider that shows the value live while dragging but saves only when the drag ends, so a drag
/// is one write instead of dozens.
private struct PrefSlider: View {
    let title: String
    let help: String
    let value: Double
    var isSystemDefault = false
    let range: ClosedRange<Double>
    let step: Double
    let format: (Double) -> String
    let commit: (Double) -> Void

    @State private var draft: Double?

    var body: some View {
        LabeledContent {
            HStack {
                Slider(
                    value: Binding(get: { draft ?? value }, set: { draft = $0 }),
                    in: range,
                    step: step
                ) { editing in
                    if !editing, let draft {
                        commit(draft)
                        self.draft = nil
                    }
                }
                .frame(minWidth: 140)
                Text(isSystemDefault && draft == nil ? "System default" : format(draft ?? value))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(minWidth: isSystemDefault ? 92 : 56, alignment: .trailing)
            }
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                Text(help).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .contain)
    }
}

private extension View {
    /// Marks a control whose key is reset: applying the profile removes it from the Dock's domain.
    func systemDefaultNote(_ isReset: Bool) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            self
            if isReset {
                Text("System default").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct MessageRow: View {
    let message: PrefsPanelViewModel.Message
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: symbol).foregroundStyle(tint)
            Text(message.text).textSelection(.enabled)
            Spacer()
            Button("Dismiss", systemImage: "xmark.circle.fill", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
        }
    }

    private var symbol: String {
        switch message.kind {
        case .info: "info.circle.fill"
        case .success: "checkmark.circle.fill"
        case .error: "exclamationmark.triangle.fill"
        }
    }

    private var tint: Color {
        switch message.kind {
        case .info: .secondary
        case .success: .green
        case .error: .orange
        }
    }
}

/// Persistent strip shown while preview values are on the Dock.
struct PreviewBanner: View {
    @Bindable var panel: PrefsPanelViewModel

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "eye.fill").foregroundStyle(.tint)
            VStack(alignment: .leading, spacing: 1) {
                Text("Previewing on your Dock").font(.headline)
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Keep") { panel.keepPreview() }
                .disabled(panel.isBusy)
            Button("Revert") { Task { await panel.revert() } }
                .buttonStyle(.borderedProminent)
                .disabled(panel.isBusy)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(.regularMaterial)
        .overlay(alignment: .bottom) { Divider() }
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    private var subtitle: String {
        if let name = panel.previewedProfileName { "Preferences of “\(name)” are temporarily applied. Revert restores your previous settings." }
        else { "These preferences are temporarily applied. Revert restores your previous settings." }
    }
}
