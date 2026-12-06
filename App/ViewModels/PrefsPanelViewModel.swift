import Foundation
import Observation
import OhMyDockCore

extension DockPrefs {
    /// DISPLAY ONLY: where a control sits when its key is untouched (`nil`). These are never
    /// written to the Dock or stored in a profile; “Reset to Defaults” removes keys instead.
    static let displayDefaults = DockPrefs(
        tileSize: 48,
        magnification: false,
        largeSize: 128,
        orientation: .bottom,
        autohide: false,
        autohideDelay: 0.5,
        autohideTimeModifier: 0.5,
        showRecents: true,
        staticOnly: false,
        minimizeEffect: .genie,
        minimizeToApplication: false,
        showProcessIndicators: true,
        launchAnimation: true,
        scrollToOpen: false
    )

    /// What the Dock holds: keys it stores keep their value, keys it doesn't store are reset to the
    /// system default (no value is invented for them).
    func resettingAbsentKeys() -> DockPrefs {
        var copy = self
        copy.resetKeys = Set(Key.allCases).subtracting(values.keys)
        return copy
    }

    /// Whether applying these preferences changes `key`: to a value, or back to the system default.
    func sets(_ key: Key) -> Bool {
        values[key] != nil || resetKeys.contains(key)
    }

    /// Copies `key` (its value, or its reset) from `source`; a key `source` leaves alone is left
    /// alone here too.
    mutating func take(_ key: Key, from source: DockPrefs) {
        switch key {
        case .tileSize: tileSize = source.tileSize
        case .magnification: magnification = source.magnification
        case .largeSize: largeSize = source.largeSize
        case .orientation: orientation = source.orientation
        case .autohide: autohide = source.autohide
        case .autohideDelay: autohideDelay = source.autohideDelay
        case .autohideTimeModifier: autohideTimeModifier = source.autohideTimeModifier
        case .showRecents: showRecents = source.showRecents
        case .staticOnly: staticOnly = source.staticOnly
        case .minimizeEffect: minimizeEffect = source.minimizeEffect
        case .minimizeToApplication: minimizeToApplication = source.minimizeToApplication
        case .showProcessIndicators: showProcessIndicators = source.showProcessIndicators
        case .launchAnimation: launchAnimation = source.launchAnimation
        case .scrollToOpen: scrollToOpen = source.scrollToOpen
        }
        if source.resetKeys.contains(key) { resetKeys.insert(key) } else { resetKeys.remove(key) }
    }

    /// Drops a key from `resetKeys` once it has a value again.
    func normalizingResets() -> DockPrefs {
        var copy = self
        copy.resetKeys.subtract(values.keys)
        return copy
    }

    /// Numeric fields pulled into their allowed ranges (non-finite values become the lower bound).
    func clamped() -> DockPrefs {
        func clamp(_ key: Key, _ value: Double?) -> Double? {
            guard let value, let range = key.allowedRange else { return value }
            guard value.isFinite else { return range.lowerBound }
            return min(max(value, range.lowerBound), range.upperBound)
        }
        var copy = self
        copy.tileSize = clamp(.tileSize, tileSize)
        copy.largeSize = clamp(.largeSize, largeSize)
        copy.autohideDelay = clamp(.autohideDelay, autohideDelay)
        copy.autohideTimeModifier = clamp(.autohideTimeModifier, autohideTimeModifier)
        return copy
    }
}

/// State of the “Dock preferences” panel for the profile selected in the editor. Edits are
/// clamped, handed to `persist` (the editor's store write) and, on request, previewed on the Dock
/// through `DockOperationGate` with a revert path. Nothing here knows about views.
@MainActor
@Observable
final class PrefsPanelViewModel: PreviewReverting {
    struct Message: Equatable {
        enum Kind: Equatable { case info, success, error }
        var kind: Kind
        var text: String
    }

    /// The selected profile's preferences; nil means the profile changes only the Dock's icons.
    /// Within them, each key the profile does not set is left as it is on the Dock.
    private(set) var prefs: DockPrefs?
    /// What the Dock uses now, for the settings the profile leaves alone. Nil when unreadable.
    private(set) var currentDock: DockPrefs?
    private(set) var profileID: UUID?
    private(set) var session: PrefsPreviewSession?
    /// Name of the profile whose values are on the Dock now, for the banner.
    private(set) var previewedProfileName: String?
    /// True while a capture-free Dock operation (preview or revert) is queued or running.
    private(set) var isWorking = false
    /// Set before the first preference is written and cleared once the write has either produced a
    /// session, changed nothing, or been taken back. It stays set when taking the write back
    /// failed: the Dock may hold previewed values that no session can revert.
    private(set) var mayHavePreviewedValues = false
    private(set) var message: Message?

    @ObservationIgnored private let previewer: any DockPrefsPreviewing
    @ObservationIgnored private let persist: @MainActor (UUID, DockPrefs?) -> Bool
    let gate: DockOperationGate
    @ObservationIgnored private var profileName: String?
    @ObservationIgnored private var idleWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var previewFileLockHeld = false
    /// The settings a profile had before "Icons only" was picked, so picking "Icons + Dock look"
    /// again in the same session brings them back.
    @ObservationIgnored private var setAside: [UUID: DockPrefs] = [:]

    /// `persist` writes the profile's preferences through the editor and returns false if it refused.
    init(
        previewer: any DockPrefsPreviewing,
        gate: DockOperationGate,
        persist: @escaping @MainActor (UUID, DockPrefs?) -> Bool
    ) {
        self.previewer = previewer
        self.gate = gate
        self.persist = persist
    }

    /// A preview is on the Dock, or is being written to it right now (or its write could not be undone).
    var isPreviewing: Bool { session != nil || mayHavePreviewedValues }
    var canEdit: Bool { profileID != nil }
    /// Waiting on another Dock operation (or running ours): previews and reverts are disabled.
    var isBusy: Bool { isWorking || gate.isBusy }

    func dismissMessage() { message = nil }

    /// Follows the editor's selection. Does not touch an active preview: the Dock keeps showing it
    /// until the user reverts or keeps it.
    func bind(profileID: UUID?, name: String?, prefs: DockPrefs?) {
        self.profileID = profileID
        profileName = name
        self.prefs = prefs
    }

    /// Reads the Dock again, for the values shown next to settings the profile leaves alone.
    func refreshCurrentDock() {
        currentDock = try? previewer.captureCurrent()
    }

    // MARK: - Editing

    /// Whether applying the profile changes the Dock's look at all (rather than only its icons).
    var changesLook: Bool { prefs != nil }

    /// Applying the profile changes these settings; empty while the profile changes only icons.
    var setKeys: [DockPrefs.Key] {
        guard let prefs else { return [] }
        return DockPrefs.Key.allCases.filter { prefs.sets($0) }
    }

    func isSet(_ key: DockPrefs.Key) -> Bool { prefs?.sets(key) ?? false }

    /// "Icons only" (false) or "Icons + Dock look" (true). Going back to icons only keeps the chosen
    /// settings aside, so switching back in the same session restores them.
    func setChangesLook(_ changes: Bool) {
        guard canEdit, let profileID, changes != changesLook else { return }
        if changes {
            commit(setAside.removeValue(forKey: profileID) ?? DockPrefs())
        } else {
            if let prefs, !prefs.isEmpty { setAside[profileID] = prefs }
            commit(nil)
        }
    }

    /// Starts or stops setting one key when the profile is applied. A key that starts being set
    /// takes the Dock's current value (or the system default, when the Dock does not store it), so
    /// nothing changes until the user picks another value.
    func setIncluded(_ key: DockPrefs.Key, _ include: Bool) {
        guard canEdit, include != isSet(key) else { return }
        var next = prefs ?? DockPrefs()
        if include {
            do {
                let dock = try previewer.captureCurrent().resettingAbsentKeys()
                currentDock = dock
                next.take(key, from: dock)
            } catch {
                next.resetKeys.insert(key)
                message = Message(kind: .error, text: "Couldn't read the Dock, so this setting starts at the system default: \(Self.describe(error))")
            }
        } else {
            next.take(key, from: DockPrefs())
        }
        commit(next)
    }

    /// Applies `edit` to the preferences, clamps the result into the valid ranges and saves it.
    /// Changing a setting the profile left alone starts setting it.
    func update(_ edit: (inout DockPrefs) -> Void) {
        guard canEdit else { return }
        var next = prefs ?? DockPrefs()
        edit(&next)
        commit(next.clamped().normalizingResets())
    }

    func set<Value>(_ keyPath: WritableKeyPath<DockPrefs, Value?>, to value: Value) {
        update { $0[keyPath: keyPath] = value }
    }

    func captureFromDock() {
        guard canEdit, !isPreviewing else { return }
        do {
            // Keys the Dock doesn't store are at the system default, so they stay reset.
            commit(try previewer.captureCurrent().resettingAbsentKeys().clamped())
            message = Message(kind: .success, text: "Captured the current Dock preferences.")
        } catch {
            message = Message(kind: .error, text: "Couldn't read the Dock preferences: \(Self.describe(error))")
        }
    }

    /// Resets every key to the system default: applying the profile removes them from the Dock's
    /// domain and macOS uses its own values.
    func resetToDefaults() {
        guard canEdit else { return }
        commit(.allSystemDefaults)
    }

    /// Sets the listed settings back to the system default; settings not listed stay unlisted.
    func resetListedToDefaults() {
        guard canEdit, var next = prefs else { return }
        for key in setKeys { next.take(key, from: DockPrefs(resetKeys: [key])) }
        commit(next)
    }

    /// Empties the list: applying the profile changes no Dock setting, but "Icons + Dock look"
    /// stays picked.
    func removeAll() {
        guard canEdit, prefs != nil else { return }
        commit(DockPrefs())
    }

    private func commit(_ next: DockPrefs?) {
        guard let profileID else { return }
        guard next != prefs else { return }
        if persist(profileID, next) {
            prefs = next
        } else {
            message = Message(kind: .error, text: "Couldn't save the Dock preferences.")
        }
    }

    // MARK: - Preview

    /// Puts this profile's preferences (and only those) on the Dock. Pressed again while a preview
    /// is active it takes the old one back first so the revert target stays the real pre-preview Dock.
    func preview() async {
        guard let target = prefs, !isWorking else { return }
        guard session != nil || !mayHavePreviewedValues else {
            message = Message(kind: .error, text: Self.unrevertableText)
            return
        }
        startWork()
        defer { endWork() }
        message = nil
        do {
            if !previewFileLockHeld {
                try await gate.acquirePreviewFileLock()
                previewFileLockHeld = true
            }
            gate.isPreviewActive = true
            let started = try await gate.run("Previewing Dock preferences") { () async throws -> PrefsPreviewSession? in
                if let old = session {
                    try await previewer.revert(old)
                    setSession(nil)
                    previewedProfileName = nil
                }
                setMayHavePreviewedValues(true)
                let began: PrefsPreviewSession?
                do {
                    began = try await previewer.begin(target)
                } catch let error as PrefsPreviewError {
                    throw error
                } catch {
                    setMayHavePreviewedValues(false)
                    throw error
                }
                setSession(began)
                setMayHavePreviewedValues(false)
                return began
            }
            if started == nil {
                endPreviewFileLockIfNeeded()
            } else {
                gate.isPreviewActive = true
            }
            previewedProfileName = started == nil ? nil : profileName
            message = started == nil
                ? Message(kind: .info, text: "The Dock already uses these preferences.")
                : nil
        } catch OperationLockError.busy {
            endPreviewFileLockUnlessPreviewing()
            message = Message(kind: .error, text: DockOperationGate.previewActiveMessage)
        } catch {
            endPreviewFileLockUnlessPreviewing()
            message = Message(kind: .error, text: Self.describe(error))
        }
    }

    /// Restores the values from before the preview. Keeps the preview open on failure so the user can retry.
    @discardableResult
    func revert() async -> Bool {
        // A revert that arrives while a preview is still being written (quit, mostly) waits for it
        // to land, then takes it back, rather than giving up on a Dock that is about to change.
        await waitUntilIdle()
        guard let active = session else {
            guard mayHavePreviewedValues else { return true }
            message = Message(kind: .error, text: Self.unrevertableText)
            return false
        }
        startWork()
        defer { endWork() }
        do {
            try await gate.run("Reverting Dock preferences") { try await previewer.revert(active) }
            setSession(nil)
            previewedProfileName = nil
            endPreviewFileLockIfNeeded()
            message = Message(kind: .success, text: "Dock preferences reverted.")
            return true
        } catch {
            message = Message(kind: .error, text: Self.describe(error))
            return false
        }
    }

    /// Leaves the previewed values on the Dock and ends the preview.
    func keepPreview() {
        setSession(nil)
        setMayHavePreviewedValues(false)
        previewedProfileName = nil
        endPreviewFileLockIfNeeded()
    }

    /// The editor is closing or the user is leaving the panel with a preview active: revert it
    /// (`revert == true`) or keep it. Returns false when the revert failed and the preview is still active.
    @discardableResult
    func resolvePreview(revert shouldRevert: Bool) async -> Bool {
        guard isPreviewing else { return true }
        if shouldRevert { return await revert() }
        keepPreview()
        return true
    }

    /// Where `session` changes, so the gate's shared preview flag never drifts from it.
    private func setSession(_ next: PrefsPreviewSession?) {
        session = next
        gate.isPreviewActive = isPreviewing || previewFileLockHeld
    }

    private func setMayHavePreviewedValues(_ next: Bool) {
        mayHavePreviewedValues = next
        gate.isPreviewActive = isPreviewing || previewFileLockHeld
    }

    /// After a failed preview. When previewed values are (or may be) still on the Dock, because
    /// taking the old preview back failed or the new one could not be rolled back, the file lock
    /// stays: it is what keeps the CLI from applying over a Dock that is still to be reverted.
    private func endPreviewFileLockUnlessPreviewing() {
        guard !isPreviewing else {
            gate.isPreviewActive = true
            return
        }
        endPreviewFileLockIfNeeded()
    }

    private func endPreviewFileLockIfNeeded() {
        guard previewFileLockHeld else { return }
        gate.releasePreviewFileLock()
        previewFileLockHeld = false
        gate.isPreviewActive = isPreviewing
    }

    private func startWork() { isWorking = true }

    private func endWork() {
        isWorking = false
        let waiters = idleWaiters
        idleWaiters = []
        for waiter in waiters { waiter.resume() }
    }

    private func waitUntilIdle() async {
        while isWorking {
            await withCheckedContinuation { idleWaiters.append($0) }
        }
    }

    private static let unrevertableText = "The Dock may still hold previewed preferences that can't be reverted from here. Restore “Before previewing Dock preferences” from History, then press Keep."

    private static func describe(_ error: any Error) -> String {
        (error as? LocalizedError)?.errorDescription ?? String(describing: error)
    }
}
