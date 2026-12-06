import AppKit
import OhMyDockCore
import SwiftUI

/// The `.window`-style popover: one card per profile with a miniature of its Dock, on a plain
/// white (dark in Dark Mode) background. Hovering a card shows its Apply and Edit buttons; Apply
/// asks once more on the card itself. A strip of icon buttons and the right-click menus cover
/// everything else. Editing and settings happen in the one window those open.
struct MenuBarContentView: View {
    @Bindable var model: MenuBarViewModel
    var updates: UpdateViewModel
    var navigation: EditorNavigation
    @Environment(\.openWindow) private var openWindow
    /// The profile whose card is asking "apply?". One at a time.
    @State private var confirmingProfileID: UUID?
    /// The popover's own window, so opening another window can put the popover away.
    @State private var popoverWindow: NSWindow?
    @FocusState private var nameFieldFocused: Bool
    /// What the diff sheet shows. Built when the sheet opens and kept until it has closed, so the
    /// content doesn't vanish mid-dismissal when applying clears the model's confirmation. It wraps
    /// the question's shared `SwitchConfirmationViewModel`, so exclusions made here carry over.
    @State private var sheetModel: DiffSheetViewModel?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            if let confirmation = model.confirmation {
                ConfirmationCard(
                    confirmation: confirmation,
                    // Apps the user chose to keep running (in the panel or the diff sheet) drop off the list.
                    quitApps: model.confirmationModel.map { $0.willQuitApps.map(\.name) } ?? confirmation.quitApps,
                    onReviewDiff: {
                        sheetModel = confirmation.preview.map {
                            DiffSheetViewModel(preview: $0, switchConfirmation: model.confirmationModel)
                        }
                        model.showsDiffSheet = true
                    },
                    onApply: { model.confirmationModel?.switchAction() },
                    onCancel: { model.resolveConfirmation(.cancelled) }
                )
            } else if let activity = model.activity {
                ActivityCard(activity: activity, canCancel: model.confirmation == nil) {
                    model.cancelOperation()
                }
            } else if let external = model.externalActivity {
                Card {
                    HStack(spacing: 10) {
                        ProgressView().controlSize(.small)
                        Text("\(external)…").font(.callout)
                        Spacer()
                    }
                    .padding(10)
                }
            }

            if let banner = model.banner {
                BannerCard(banner: banner) { model.dismissBanner() }
            }

            if let update = updates.availableUpdate {
                UpdateCard(version: update.version.description) { updates.openReleasePage() }
            }

            profilesList
            if model.isNamingProfile {
                Card { namePrompt }
            }
            toolbar
        }
        .padding(14)
        .frame(width: Self.width)
        .background(Color(nsColor: .textBackgroundColor))
        .background { HostWindowReader { popoverWindow = $0 } }
        .contextMenu { popoverMenu }
        .onChange(of: model.isBusy) { if model.isBusy { confirmingProfileID = nil } }
        // One question at a time: naming a new profile takes the Return key.
        .onChange(of: model.isNamingProfile) { if model.isNamingProfile { confirmingProfileID = nil } }
        .sheet(isPresented: $model.showsDiffSheet, onDismiss: { sheetModel = nil }) {
            if let sheetModel {
                DiffSheetView(
                    model: sheetModel,
                    onApply: { (result: ApplyConfirmResult) in model.resolveConfirmation(result) },
                    // Back to the confirmation card; declining happens only on the card's Cancel.
                    onCancel: { model.cancelDiffSheet() }
                )
            }
        }
        .sheet(isPresented: $model.showsOutcomeSheet) {
            if let outcomeVM = model.outcomeViewModel {
                SwitchOutcomeView(model: outcomeVM)
            }
        }
        .task {
            await model.refresh()
            await updates.checkIfDue()
        }
    }

    private var header: some View {
        HStack(spacing: 8) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text("Oh My Dock")
                .font(.headline)
            Spacer()
        }
        .padding(.horizontal, 2)
    }

    // MARK: Profiles

    static let width: CGFloat = 340
    /// More profiles than this scroll instead of growing the popover off the screen.
    private static let visibleProfiles = 5

    @ViewBuilder
    private var profilesList: some View {
        if model.profiles.isEmpty {
            VStack(spacing: 6) {
                Image(systemName: "dock.rectangle")
                    .font(.title2)
                    .foregroundStyle(.tertiary)
                Text("No profiles yet")
                    .font(.callout.weight(.medium))
                Text("Save the current Dock with the + button, or build one in the editor.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Open Editor") { openEditor() }
                    .controlSize(.small)
                    .padding(.top, 4)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 18)
        } else if model.profiles.count > Self.visibleProfiles {
            ScrollView { profileCards }
                .frame(height: CGFloat(Self.visibleProfiles) * (ProfileCard.height + 8))
        } else {
            profileCards
        }
    }

    private var profileCards: some View {
        VStack(spacing: 8) {
            ForEach(model.profiles) { profile in
                ProfileCard(
                    profile: profile,
                    isActive: profile.id == model.activeProfileID,
                    isDisabled: model.isBusy,
                    isConfirming: confirmingProfileID == profile.id,
                    onRequestApply: { confirmingProfileID = profile.id },
                    onConfirmApply: {
                        confirmingProfileID = nil
                        model.apply(profile)
                    },
                    onCancelApply: { confirmingProfileID = nil },
                    onEdit: { openEditor(profile) }
                )
                .contextMenu {
                    Button("Apply…", systemImage: "play") { confirmingProfileID = profile.id }
                        .disabled(model.isBusy)
                    Button("Edit…", systemImage: "pencil") { openEditor(profile) }
                    Divider()
                    windowMenuItems
                }
            }
        }
    }

    // MARK: Windows and menus

    /// Opens the one window on `profile`, or on the profile it showed last.
    private func openEditor(_ profile: Profile? = nil) {
        if let profile { navigation.showProfile(profile.id) } else { navigation.showProfiles() }
        open(window: "editor")
    }

    private func openSettings() {
        navigation.showSettings()
        open(window: "editor")
    }

    private func openHistory() {
        open(window: "history")
    }

    /// Brings up an app window and puts the popover away: work continues in the window, and an
    /// open popover would sit on top of it.
    private func open(window id: String) {
        NSApp.activate(ignoringOtherApps: true)
        openWindow(id: id)
        popoverWindow?.close()
    }

    @ViewBuilder
    private var windowMenuItems: some View {
        Button("History…", systemImage: "clock.arrow.circlepath") { openHistory() }
        Button("Settings…", systemImage: "gearshape") { openSettings() }
    }

    /// Right-click anywhere outside a profile card.
    @ViewBuilder
    private var popoverMenu: some View {
        Button("Save Current Dock as Profile…", systemImage: "plus") {
            model.beginSavingCurrentDock()
            nameFieldFocused = true
        }
        .disabled(model.isBusy)
        Button("Undo Last Dock Change", systemImage: "arrow.uturn.backward") { model.undoLastChange() }
            .disabled(!model.canUndo)
        Divider()
        Button("Edit Profiles…", systemImage: "pencil") { openEditor() }
        windowMenuItems
        Divider()
        Button("Quit Oh My Dock", systemImage: "power") { NSApplication.shared.terminate(nil) }
    }

    // MARK: Toolbar

    /// The two quick Dock actions on the left; the window for profiles and settings, and Quit, on
    /// the right. History is in the right-click menu.
    private var toolbar: some View {
        HStack(spacing: 2) {
            IconButton("Save current Dock as a new profile", systemImage: "plus", isDisabled: model.isBusy) {
                model.beginSavingCurrentDock()
                nameFieldFocused = true
            }
            IconButton(
                undoHelp,
                systemImage: "arrow.uturn.backward",
                isDisabled: !model.canUndo
            ) { model.undoLastChange() }

            Spacer(minLength: 8)

            IconButton("Profiles and settings", systemImage: "gearshape") { openSettings() }
            IconButton("Quit Oh My Dock", systemImage: "power") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
    }

    private var undoHelp: String {
        guard let target = model.undoTarget else { return "Undo last Dock change" }
        let when = target.createdAt.formatted(.relative(presentation: .named))
        return "Undo last Dock change (\(when)). Apps that were quit are not reopened."
    }

    private var namePrompt: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Name this Dock")
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField("Profile name", text: $model.newProfileName)
                .textFieldStyle(.roundedBorder)
                .focused($nameFieldFocused)
                .onSubmit { model.saveNamedProfile() }
            HStack {
                Button("Cancel") { model.cancelSavingCurrentDock() }
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { model.saveNamedProfile() }
                    .keyboardShortcut(.defaultAction)
                    .disabled(model.newProfileName.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(10)
        .onAppear { nameFieldFocused = true }
    }

}

// MARK: - Building blocks

private struct Card<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title {
                Text(title)
                    .font(.caption)
                    .fontWeight(.medium)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.top, 8)
                    .padding(.bottom, 2)
            }
            content
        }
        .padding(4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

/// One profile: its name and a miniature of its Dock. The card itself does nothing when clicked;
/// hovering it shows Apply and Edit, and Apply turns the title row into an "Apply?" question.
private struct ProfileCard: View {
    /// Fixed, so the scrolling list can size itself to a whole number of cards.
    static let height: CGFloat = 72
    /// How many tiles fit the card's width at `MiniDock.iconSize`, with room left for the
    /// divider and the "+12" count.
    static let tileLimit = 9

    let profile: Profile
    let isActive: Bool
    let isDisabled: Bool
    let isConfirming: Bool
    let onRequestApply: () -> Void
    let onConfirmApply: () -> Void
    let onCancelApply: () -> Void
    let onEdit: () -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Group {
                if isConfirming { confirmRow } else { titleRow }
            }
            .frame(height: Self.rowHeight)
            if isConfirming, let line = DockPrefsSummary.line(profile.prefs, limit: 3) {
                // Said before the click that commits, not only in the editor.
                Label("Also sets \(line)", systemImage: "slider.horizontal.3")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: MiniDock.iconSize + 8, alignment: .leading)
            } else {
                MiniDock(layout: ProfilePreviewLayout(profile: profile, limit: Self.tileLimit))
            }
        }
        .padding(.horizontal, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .frame(height: Self.height)
        .background(fill, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(border, lineWidth: isActive || isConfirming ? 1.5 : 1)
        }
        .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .opacity(isDisabled ? 0.6 : 1)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
        .animation(.easeOut(duration: 0.12), value: isConfirming)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(isActive ? "\(profile.name), active" : profile.name)
        // The buttons only exist while the pointer is over the card.
        .accessibilityAction(named: "Apply") { if !isDisabled { onRequestApply() } }
        .accessibilityAction(named: "Edit") { onEdit() }
    }

    /// Tall enough for the small buttons, so the card does not jump when they appear.
    private static let rowHeight: CGFloat = 22

    private var titleRow: some View {
        HStack(spacing: 6) {
            Text(profile.name)
                .font(.callout.weight(.semibold))
                .lineLimit(1)
            LookBadge(prefs: profile.prefs)
            if isActive {
                Label("Active", systemImage: "checkmark")
                    .font(.caption2.weight(.semibold))
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.tint.opacity(0.15), in: Capsule())
                    .foregroundStyle(.tint)
                    .fixedSize()
            }
            Spacer(minLength: 8)
            if hovering {
                Button("Edit", action: onEdit)
                    .help("Open “\(profile.name)” in the editor")
                Button("Apply", action: onRequestApply)
                    .buttonStyle(.borderedProminent)
                    .disabled(isDisabled)
                    .help("Switch the Dock to “\(profile.name)”")
            }
        }
        .controlSize(.small)
    }

    private var confirmRow: some View {
        HStack(spacing: 6) {
            Text("Apply “\(profile.name)”?")
                .font(.callout.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 8)
            Button("Cancel", action: onCancelApply)
                .keyboardShortcut(.cancelAction)
            Button("Confirm", action: onConfirmApply)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut(.defaultAction)
                .help("Switch the Dock to “\(profile.name)”")
                .disabled(isDisabled)
        }
        .controlSize(.small)
    }

    private var border: AnyShapeStyle {
        isActive || isConfirming ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary.opacity(0.08))
    }

    private var fill: AnyShapeStyle {
        if isConfirming { return AnyShapeStyle(.tint.opacity(0.10)) }
        if hovering && !isDisabled { return AnyShapeStyle(.primary.opacity(0.07)) }
        return AnyShapeStyle(.primary.opacity(isActive ? 0.05 : 0.03))
    }
}

/// A small, static picture of a profile's Dock: app icons, a divider, then folders and links.
private struct MiniDock: View {
    static let iconSize: CGFloat = 22

    let layout: ProfilePreviewLayout

    var body: some View {
        HStack(spacing: 3) {
            if layout.isEmpty {
                Text("Empty Dock")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .frame(height: Self.iconSize)
            } else {
                tiles(layout.apps)
                if layout.showsDivider {
                    RoundedRectangle(cornerRadius: 0.5)
                        .fill(.primary.opacity(0.2))
                        .frame(width: 1, height: Self.iconSize - 6)
                        .padding(.horizontal, 2)
                }
                tiles(layout.others)
                if layout.hiddenCount > 0 {
                    Text("+\(layout.hiddenCount)")
                        .font(.caption2.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .padding(.leading, 2)
                }
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
        .accessibilityHidden(true)
    }

    private func tiles(_ items: [DockItem]) -> some View {
        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
            switch item {
            case .spacer:
                Color.clear.frame(width: Self.iconSize / 3, height: Self.iconSize)
            case .url:
                symbol("globe", tint: .blue)
            case .unknown:
                symbol("questionmark.square.dashed", tint: .secondary)
            default:
                TileIcon(item: item).frame(width: Self.iconSize, height: Self.iconSize)
            }
        }
    }

    /// `TileIcon` draws these two at editor size; here they have to fit a 22-point tile.
    private func symbol(_ name: String, tint: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: Self.iconSize * 0.6))
            .foregroundStyle(tint)
            .frame(width: Self.iconSize, height: Self.iconSize)
    }
}

/// A small icon-only button with a tooltip, highlighted on hover.
private struct IconButton: View {
    let title: String
    let systemImage: String
    var isDisabled = false
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, systemImage: String, isDisabled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isDisabled = isDisabled
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 28, height: 26)
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(.plain)
        .foregroundStyle(isDisabled ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.secondary))
        .background(
            hovering && !isDisabled ? AnyShapeStyle(.primary.opacity(0.08)) : AnyShapeStyle(.clear),
            in: RoundedRectangle(cornerRadius: 7, style: .continuous)
        )
        .disabled(isDisabled)
        .onHover { hovering = $0 }
        .help(title)
        .accessibilityLabel(title)
    }
}

private struct ActivityCard: View {
    let activity: MenuBarViewModel.Activity
    let canCancel: Bool
    let cancel: () -> Void

    var body: some View {
        Card {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(title).font(.callout)
                Spacer()
                if canCancel, case .applying = activity {
                    Button("Cancel", action: cancel)
                        .controlSize(.small)
                }
            }
            .padding(10)
        }
    }

    private var title: String {
        switch activity {
        case let .applying(name): "Applying “\(name)”…"
        case .undoing: "Restoring the previous Dock…"
        case .saving: "Saving the current Dock…"
        }
    }
}

private struct ConfirmationCard: View {
    let confirmation: MenuBarViewModel.Confirmation
    /// The apps that will still be quit once the user's exclusions are applied.
    let quitApps: [String]
    var onReviewDiff: () -> Void = {}
    let onApply: () -> Void
    let onCancel: () -> Void

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: 8) {
                Label(
                    confirmation.skippedApps.isEmpty ? "Apps will be quit" : "Some apps are missing",
                    systemImage: "exclamationmark.triangle.fill"
                )
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.orange)
                if !confirmation.skippedApps.isEmpty {
                    Text("“\(confirmation.profileName)” can still be applied without: \(confirmation.skippedApps.joined(separator: ", ")).")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !quitApps.isEmpty {
                    Text("Will quit: \(quitApps.joined(separator: ", ")). Apps with unsaved work may ask to save; Undo will not reopen them.")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !confirmation.launchApps.isEmpty {
                    Text("Will open: \(confirmation.launchApps.joined(separator: ", ")).")
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if confirmation.clearsRecentApps {
                    Text("This also clears the Dock's recent apps.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                HStack {
                    Button("Cancel", action: onCancel)
                        .keyboardShortcut(.cancelAction)
                    Spacer()
                    if confirmation.preview != nil {
                        Button("Review Changes…") { onReviewDiff() }
                            .controlSize(.small)
                    }
                    Button(confirmation.skippedApps.isEmpty ? "Apply" : "Apply Anyway", action: onApply)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .padding(10)
        }
    }
}

private struct UpdateCard: View {
    let version: String
    let open: () -> Void

    var body: some View {
        Card {
            HStack(spacing: 8) {
                Image(systemName: "arrow.down.circle.fill")
                    .foregroundStyle(.tint)
                Text("Update available: v\(version)")
                    .font(.callout.weight(.medium))
                Spacer(minLength: 4)
                Button("View Release", action: open)
                    .controlSize(.small)
            }
            .padding(10)
        }
    }
}

private struct BannerCard: View {
    let banner: MenuBarViewModel.Banner
    let dismiss: () -> Void

    var body: some View {
        Card {
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: banner.kind == .success ? "checkmark.circle.fill" : "xmark.octagon.fill")
                    .foregroundStyle(banner.kind == .success ? Color.green : Color.red)
                Text(banner.message)
                    .font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                Spacer(minLength: 4)
                Button(action: dismiss) {
                    Image(systemName: "xmark")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Dismiss")
            }
            .padding(10)
        }
    }
}

/// Hands its hosting window to `found` whenever it moves into one. Reports only on that move,
/// not on every update, so setting state from `found` cannot loop.
private struct HostWindowReader: NSViewRepresentable {
    let found: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowReportingView()
        view.found = found
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {}

    private final class WindowReportingView: NSView {
        var found: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let window = window
            DispatchQueue.main.async { [found] in found?(window) }
        }
    }
}
