import Foundation
import OhMyDockCore
import Testing

actor FakeStore: EditorProfileStore {
    var saved: [UUID: Profile]
    var deleted: [UUID] = []
    var saveCount = 0
    var failNextSave = false
    private var modificationDates: [UUID: Date] = [:]

    /// Counts up, so every write is strictly newer than the one before, like a file's date.
    private var clock = Date(timeIntervalSinceReferenceDate: 1_000)

    init(_ profiles: [Profile] = []) {
        saved = Dictionary(uniqueKeysWithValues: profiles.map { ($0.id, $0) })
        // Like files on disk, stored profiles have a modification date from the start.
        for profile in profiles { modificationDates[profile.id] = clock }
    }

    private func tick() -> Date {
        clock.addTimeInterval(1)
        return clock
    }

    struct Boom: Error {}

    func list() -> ProfileStore.ListResult {
        ProfileStore.ListResult(profiles: Array(saved.values), failures: [])
    }

    func save(_ profile: Profile) throws {
        if failNextSave {
            failNextSave = false
            throw Boom()
        }
        saveCount += 1
        saved[profile.id] = profile
        modificationDates[profile.id] = tick()
    }

    func profileFileModificationDate(for id: UUID) async throws -> Date? {
        modificationDates[id]
    }

    func update(id: UUID, _ transform: @Sendable (inout Profile) throws -> Void) throws -> Profile {
        if failNextSave {
            failNextSave = false
            throw Boom()
        }
        guard var profile = saved[id] else { throw ProfileStoreError.profileNotFound(id) }
        try transform(&profile)
        saveCount += 1
        saved[id] = profile
        modificationDates[id] = tick()
        return profile
    }

    /// Changes a stored profile without going through the editor, like another writer would.
    func setStoredHotkey(_ id: UUID, _ hotkey: Hotkey?) {
        saved[id]?.hotkey = hotkey
    }

    func overwriteTiles(id: UUID, apps: [DockItem], others: [DockItem]) {
        saved[id]?.apps = apps
        saved[id]?.others = others
        modificationDates[id] = tick()
    }

    func delete(id: UUID) throws {
        deleted.append(id)
        saved[id] = nil
    }

    func failOnNextSave() { failNextSave = true }
}

private func app(_ name: String) -> DockItem {
    .app(AppRef(bundleId: "com.test.\(name)", name: name, path: "/Applications/\(name).app"))
}

@MainActor
private func makeModel(_ profiles: [Profile] = []) async -> (EditorViewModel, FakeStore) {
    let store = FakeStore(profiles)
    let model = EditorViewModel(store: store)
    await model.load()
    return (model, store)
}

@MainActor
@Suite struct EditorViewModelTests {
    @Test func loadSortsAndSelectsFirst() async {
        let (model, _) = await makeModel([Profile(name: "work"), Profile(name: "Alpha")])
        #expect(model.profiles.map(\.name) == ["Alpha", "work"])
        #expect(model.selectedProfile?.name == "Alpha")
    }

    @Test func addProfilePersistsAndSelects() async {
        let (model, store) = await makeModel()
        let id = model.addProfile()
        await model.flush()
        #expect(model.selectedProfileID == id)
        #expect(await store.saved[id!]?.name == "New Profile")
        let second = model.addProfile()
        #expect(model.profiles.first { $0.id == second }?.name == "New Profile 2")
    }

    @Test func renameValidatesAndPersists() async {
        let a = Profile(name: "A")
        let b = Profile(name: "B")
        let (model, store) = await makeModel([a, b])
        #expect(model.renameProfile(id: a.id, to: "  Zed "))
        await model.flush()
        #expect(await store.saved[a.id]?.name == "Zed")
        #expect(model.profiles.map(\.name) == ["B", "Zed"])

        #expect(!model.renameProfile(id: a.id, to: "b"))
        #expect(model.error == .nameInUse("b"))
        #expect(!model.renameProfile(id: a.id, to: "   "))
        #expect(model.error == .validation(.emptyName))
        #expect(!model.renameProfile(id: a.id, to: String(repeating: "x", count: 101)))
        #expect(model.profiles.first { $0.id == a.id }?.name == "Zed")
    }

    @Test func duplicateCopiesItemsWithNewIdentity() async {
        let source = Profile(name: "Work", apps: [app("Safari")], others: [.spacer(.small)])
        let (model, store) = await makeModel([source])
        let copyID = model.duplicateProfile(id: source.id)
        await model.flush()
        #expect(copyID != nil && copyID != source.id)
        let copy = await store.saved[copyID!]
        #expect(copy?.name == "Work copy")
        #expect(copy?.apps == source.apps)
        #expect(copy?.others == source.others)
        #expect(model.selectedProfileID == copyID)
    }

    @Test func deleteRemovesAndSelectsNeighbor() async {
        let a = Profile(name: "A")
        let b = Profile(name: "B")
        let (model, store) = await makeModel([a, b])
        model.deleteProfile(id: a.id)
        await model.flush()
        #expect(await store.deleted == [a.id])
        #expect(model.selectedProfileID == b.id)
        model.deleteProfile(id: b.id)
        #expect(model.selectedProfileID == nil)
    }

    @Test func insertRemoveAndSelection() async {
        let (model, store) = await makeModel([Profile(name: "P")])
        let safari = model.insert(app("Safari"), in: .apps)
        model.insert(app("Mail"), in: .apps, at: 0)
        await model.flush()
        #expect(await store.saved[model.selectedProfileID!]?.apps.count == 2)
        #expect(model.itemIDs(in: .apps).count == 2)
        model.removeItem(safari!)
        await model.flush()
        #expect(model.selectedProfile?.apps == [app("Mail")])
    }

    @Test func moveWithinSectionUsesPreRemovalSlots() async {
        let (model, _) = await makeModel([Profile(name: "P", apps: [app("A"), app("B"), app("C")])])
        let ids = model.itemIDs(in: .apps)
        model.moveItem(ids[0], to: .apps, before: 3)   // to end
        #expect(model.selectedProfile?.apps == [app("B"), app("C"), app("A")])
        model.moveItem(ids[2], to: .apps, before: 0)   // C to front
        #expect(model.selectedProfile?.apps == [app("C"), app("B"), app("A")])
        model.moveItem(ids[1], to: .apps, before: 1)   // B already there
        #expect(model.selectedProfile?.apps == [app("C"), app("B"), app("A")])
    }

    @Test func moveAcrossSections() async {
        let folder = DockItem.folder(FolderItem(path: "/tmp"))
        let (model, _) = await makeModel([Profile(name: "P", apps: [app("A")], others: [folder])])
        model.moveItem(model.itemIDs(in: .apps)[0], to: .others, before: 0)
        #expect(model.selectedProfile?.apps == [])
        #expect(model.selectedProfile?.others == [app("A"), folder])
        #expect(model.selectedItemID?.section == .others)
    }

    @Test func spacersGetDistinctHandles() async {
        let (model, _) = await makeModel([Profile(name: "P", apps: [.spacer(.normal), .spacer(.normal), app("A")])])
        let ids = model.itemIDs(in: .apps)
        #expect(Set(ids).count == 3)
        model.removeItem(ids[1])
        #expect(model.selectedProfile?.apps == [.spacer(.normal), app("A")])
    }

    @Test func duplicateAppIsRejectedWithoutChangingState() async {
        let (model, store) = await makeModel([Profile(name: "P", apps: [app("A")])])
        #expect(model.insert(app("A"), in: .apps) == nil)
        #expect(model.error == .validation(.duplicateLabel(.apps, index: 1, label: "A")))
        await model.flush()
        #expect(model.selectedProfile?.apps.count == 1)
        #expect(await store.saveCount == 0)
    }

    @Test func invalidURLLabelEditsAreRefused() async {
        let (model, _) = await makeModel([Profile(name: "P")])
        let id = model.insert(.url(URLItem(url: URL(string: "ftp://example.com")!)), in: .others)
        #expect(id == nil)
        #expect(model.error != nil)
        #expect(model.selectedProfile?.others.isEmpty == true)
    }

    @Test func labelAndFolderOptionEdits() async {
        let (model, store) = await makeModel([Profile(name: "P", others: [.folder(FolderItem(path: "/tmp/Stuff"))])])
        let id = model.itemIDs(in: .others)[0]
        model.selectedItemID = id
        #expect(model.setLabel("Things", for: id))
        model.updateItem(id) { item in
            if case .folder(var f) = item { f.view = .grid; f.sort = .kind; item = .folder(f) }
        }
        await model.flush()
        guard case .folder(let f)? = await store.saved[model.selectedProfileID!]?.others.first else {
            Issue.record("folder missing"); return
        }
        #expect(f.label == "Things" && f.view == .grid && f.sort == .kind)
        #expect(model.selectedItem != nil)
    }

    @Test func spacerKindEditKeepsSelection() async {
        let (model, _) = await makeModel([Profile(name: "P", apps: [.spacer(.normal)])])
        let id = model.itemIDs(in: .apps)[0]
        model.selectedItemID = id
        model.updateItem(id) { $0 = .spacer(.flex) }
        #expect(model.selectedItem == .spacer(.flex))
    }

    @Test func editsWithoutProfileReportError() async {
        let (model, _) = await makeModel()
        #expect(model.addSpacer(in: .apps) == nil)
        #expect(model.error == .noProfileSelected)
    }

    @Test func failedSaveReportsAndReloadsFromStore() async {
        let (model, store) = await makeModel([Profile(name: "P")])
        await store.failOnNextSave()
        model.addSpacer(in: .apps)
        await model.flush()
        guard case .persistence? = model.error else {
            Issue.record("expected persistence error"); return
        }
        #expect(model.selectedProfile?.apps.isEmpty == true)
    }

    @Test func editsKeepAHotkeySetByAnotherWriter() async {
        let profile = Profile(name: "P")
        let (model, store) = await makeModel([profile])
        let hotkey = Hotkey(keyCode: 18, modifiers: [.command])

        // Settings records a hotkey after the editor loaded its copy.
        await store.setStoredHotkey(profile.id, hotkey)
        model.addSpacer(in: .apps)
        await model.flush()

        let stored = await store.saved[profile.id]
        #expect(stored?.hotkey == hotkey)
        #expect(stored?.apps.count == 1)
    }

    @Test func failedSaveDropsQueuedSavesForTheStaleValue() async {
        let (model, store) = await makeModel([Profile(name: "P")])
        await store.failOnNextSave()
        model.addSpacer(in: .apps)
        model.addSpacer(in: .apps)
        await model.flush()

        guard case .persistence? = model.error else {
            Issue.record("expected persistence error"); return
        }
        // The second write carried the first (failed) edit too; it must not have been replayed.
        #expect(await store.saveCount == 0)
        #expect(await store.saved.values.first?.apps.isEmpty == true)
        #expect(model.selectedProfile?.apps.isEmpty == true)

        // Edits after the failure are written normally.
        model.addSpacer(in: .apps)
        await model.flush()
        #expect(await store.saveCount == 1)
    }

    @Test func duplicatedProfileDoesNotShareTheHotkey() async {
        let source = Profile(name: "P", hotkey: Hotkey(keyCode: 18, modifiers: [.command]))
        let (model, store) = await makeModel([source])
        let copy = model.duplicateProfile(id: source.id)
        await model.flush()
        #expect(await store.saved[copy!]?.hotkey == nil)
        #expect(await store.saved[source.id]?.hotkey == source.hotkey)
    }

    @Test func fileTilesRequireAFileURL() async {
        let (model, _) = await makeModel([Profile(name: "P")])
        #expect(model.addFileURL(URL(string: "https://example.com/a.pdf")!) == nil)
        #expect(model.addFileURL(URL(string: "ftp://example.com/a")!) == nil)
        guard case .validation(.unsupportedURLScheme)? = model.error else {
            Issue.record("expected an unsupported scheme error"); return
        }
        #expect(model.selectedProfile?.others.isEmpty == true)
        #expect(model.addFileURL(URL(fileURLWithPath: "/tmp/notes.txt")) != nil)
    }

    @Test func droppedHTTPSURLBecomesALinkTile() async {
        let (model, store) = await makeModel([Profile(name: "P", others: [.spacer(.normal)])])
        let id = model.addDroppedURL(URL(string: "https://example.com/docs")!, dropped: (.others, 0))
        await model.flush()

        #expect(id != nil)
        guard case .url(let item)? = model.selectedProfile?.others.first else {
            Issue.record("expected a url tile first"); return
        }
        #expect(item.url.absoluteString == "https://example.com/docs")
        #expect(await store.saved.values.first?.others.count == 2)
    }

    @Test func droppedNonHTTPSSchemesAreRejected() async {
        let (model, _) = await makeModel([Profile(name: "P")])
        for raw in ["http://example.com", "ftp://example.com/x", "mailto:a@example.com", "javascript:alert(1)", "data:text/plain,hi"] {
            #expect(model.addDroppedURL(URL(string: raw)!) == nil, "\(raw)")
            guard case .validation(.unsupportedURLScheme)? = model.error else {
                Issue.record("expected an unsupported scheme error for \(raw)"); return
            }
            model.dismissError()
        }
        #expect(model.selectedProfile?.others.isEmpty == true)
    }

    @Test func droppedFileURLStillMakesAFileTile() async {
        let (model, _) = await makeModel([Profile(name: "P")])
        #expect(model.addDroppedURL(URL(fileURLWithPath: "/tmp/notes.txt")) != nil)
        guard case .file(let file)? = model.selectedProfile?.others.first else {
            Issue.record("expected a file tile"); return
        }
        #expect(file.path == "/tmp/notes.txt")
    }

    @Test func addURLStringRequiresHTTPS() async {
        let (model, store) = await makeModel([Profile(name: "P")])
        #expect(model.addURLString("https://example.com", label: "Site") != nil)
        await model.flush()
        guard case .url(let item)? = model.selectedProfile?.others.first else {
            Issue.record("url missing"); return
        }
        #expect(item.url.absoluteString == "https://example.com")
        #expect(item.label == "Site")
        #expect(await store.saveCount == 1)

        #expect(model.addURLString("http://example.com") == nil)
        #expect(model.selectedProfile?.others.count == 1)
        #expect(model.addURLString("example.org") != nil)
        #expect(model.selectedProfile?.others.count == 2)
    }

    @Test func addFolderWithOptions() async {
        let (model, store) = await makeModel([Profile(name: "P")])
        let folder = FolderItem(path: "/Users/me/Downloads", view: .grid, display: .folder, sort: .kind, label: "DL")
        #expect(model.addFolder(folder) != nil)
        await model.flush()
        #expect(model.selectedProfile?.others == [.folder(folder)])
        #expect(await store.saveCount == 1)
    }

    @Test func addApplicationFromBundle() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omd-app-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = dir.appendingPathComponent("Pick.app/Contents")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.test.pick", "CFBundleName": "Pick"]
        try (info as NSDictionary).write(to: bundle.appendingPathComponent("Info.plist"))

        let (model, _) = await makeModel([Profile(name: "P")])
        let url = dir.appendingPathComponent("Pick.app")
        #expect(model.addApplication(at: url) != nil)
        guard case .app(let ref)? = model.selectedProfile?.apps.first else {
            Issue.record("app missing"); return
        }
        #expect(ref.bundleId == "com.test.pick" && ref.name == "Pick")
    }

    @Test func droppedFilesBecomeTiles() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("omd-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let bundle = dir.appendingPathComponent("Fake.app/Contents")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.test.fake", "CFBundleName": "Fake", "CFBundlePackageType": "APPL"]
        try (info as NSDictionary).write(to: bundle.appendingPathComponent("Info.plist"))
        let folder = dir.appendingPathComponent("Docs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("note.txt")
        try Data("x".utf8).write(to: file)

        let (model, _) = await makeModel([Profile(name: "P")])
        model.addFileURL(dir.appendingPathComponent("Fake.app"))
        model.addFileURL(folder)
        model.addFileURL(file)
        guard case .app(let ref)? = model.selectedProfile?.apps.first else {
            Issue.record("app missing"); return
        }
        #expect(ref.bundleId == "com.test.fake" && ref.name == "Fake")
        let others = model.selectedProfile?.others ?? []
        #expect(others.count == 2)
        guard case .folder? = others.first, case .file? = others.last else {
            Issue.record("expected folder then file"); return
        }
    }

    @Test func setPrefsPersistsThroughUpdateWithoutTouchingOtherFields() async {
        var profile = Profile(name: "Work")
        profile.apps = [app("Safari")]
        let (model, store) = await makeModel([profile])
        let id = model.selectedProfileID!
        await store.setStoredHotkey(id, Hotkey(keyCode: 1, modifiers: [.command]))

        #expect(model.setPrefs(DockPrefs(tileSize: 64), for: id))
        await model.flush()
        #expect(model.selectedProfile?.prefs?.tileSize == 64)
        #expect(await store.saved[id]?.prefs?.tileSize == 64)
        #expect(await store.saved[id]?.hotkey != nil)
        #expect(await store.saved[id]?.apps.count == 1)

        #expect(model.setPrefs(nil, for: id))
        await model.flush()
        #expect(await store.saved[id]?.prefs == nil)
    }

    @Test func externalOverwriteShowsConflictWhenEditorHasLocalEdits() async {
        let profile = Profile(name: "Work", apps: [app("Safari")])
        let store = FakeStore([profile])
        let changes = DockChangeSignal()
        let model = EditorViewModel(store: store, storeChanges: changes)
        await model.load()
        // Another writer gets there first; the editor's edit is made against the older version.
        await store.overwriteTiles(id: profile.id, apps: [app("Notes")], others: [])
        model.addSpacer(in: .apps)
        changes.notify()
        try? await Task.sleep(for: .milliseconds(10))
        await model.flush()
        #expect(model.storeConflict != nil)
        #expect(model.selectedProfile?.apps.count == 2)
        // The other writer's version is still what is stored.
        #expect(await store.saved[profile.id]?.apps == [app("Notes")])
    }

    @Test func externalOverwriteReloadsWhenEditorIsClean() async {
        let profile = Profile(name: "Work", apps: [app("Safari")])
        let store = FakeStore([profile])
        let changes = DockChangeSignal()
        let model = EditorViewModel(store: store, storeChanges: changes)
        await model.load()
        await store.overwriteTiles(id: profile.id, apps: [app("Notes")], others: [])
        changes.notify()
        try? await Task.sleep(for: .milliseconds(10))
        #expect(model.storeConflict == nil)
        guard case .app(let ref)? = model.selectedProfile?.apps.first else {
            Issue.record("expected app tile"); return
        }
        #expect(ref.name == "Notes")
    }

    @Test func setPrefsRefusesInvalidValues() async {
        let (model, store) = await makeModel([Profile(name: "Work")])
        let id = model.selectedProfileID!
        #expect(!model.setPrefs(DockPrefs(tileSize: 999), for: id))
        await model.flush()
        #expect(model.selectedProfile?.prefs == nil)
        #expect(await store.saved[id]?.prefs == nil)
        #expect(model.error != nil)
    }


    // MARK: Tile right-click menu

    @Test func launchOnApplyIsSetOnAppTilesAndSaved() async {
        let (model, store) = await makeModel([Profile(name: "Work", apps: [app("Safari")])])
        let id = model.itemIDs(in: .apps)[0]

        #expect(model.setLaunchOnSwitch(true, for: id))
        await model.flush()

        guard case .app(let ref)? = await store.saved[model.selectedProfileID!]?.apps.first else {
            Issue.record("expected app tile"); return
        }
        #expect(ref.launchOnSwitch)
    }

    @Test func tileMenuSettersLeaveOtherKindsOfTileAlone() async {
        let (model, _) = await makeModel([Profile(name: "Work", apps: [app("Safari")])])
        let id = model.itemIDs(in: .apps)[0]

        model.setSpacerKind(.small, for: id)
        model.updateFolder(id) { $0.view = .grid }

        #expect(model.item(id) == app("Safari"))
    }

    @Test func spacerSizeAndFolderOptionsAreSaved() async {
        let (model, store) = await makeModel([
            Profile(name: "Work", apps: [.spacer(.normal)], others: [.folder(FolderItem(path: "/tmp/Stuff"))]),
        ])
        let spacer = model.itemIDs(in: .apps)[0]
        let folder = model.itemIDs(in: .others)[0]

        model.setSpacerKind(.flex, for: spacer)
        model.updateFolder(folder) { $0.display = .stack; $0.view = .list; $0.sort = .dateAdded }
        await model.flush()

        let saved = await store.saved[model.selectedProfileID!]
        #expect(saved?.apps == [.spacer(.flex)])
        guard case .folder(let stored)? = saved?.others.first else {
            Issue.record("expected folder tile"); return
        }
        #expect(stored.display == .stack)
        #expect(stored.view == .list)
        #expect(stored.sort == .dateAdded)
    }

    @Test func tileTooltipsNameTheTileAndWhereItPoints() {
        let folder = DockItem.folder(FolderItem(path: "/Users/me/Downloads"))
        #expect(TileDescription.tooltip(for: folder) == "Downloads\n/Users/me/Downloads")
        #expect(TileDescription.tooltip(for: .spacer(.flex)) == "Flexible spacer")
        #expect(TileDescription.path(of: folder) == "/Users/me/Downloads")
        #expect(TileDescription.path(of: .spacer(.normal)) == nil)
        #expect(TileDescription.canRename(folder))
        #expect(!TileDescription.canRename(.spacer(.small)))
    }

    // MARK: Store-change echoes and conflicts

    /// The watcher fires for the editor's own save (and for snapshots, the active-profile record…).
    @Test func theEditorsOwnSaveIsNotAConflict() async {
        let profile = Profile(name: "Work", apps: [app("Safari")])
        let store = FakeStore([profile])
        let changes = DockChangeSignal()
        let model = EditorViewModel(store: store, storeChanges: changes)
        await model.load()

        model.addSpacer(in: .apps)
        await model.flush()
        await model.handleStoreChanged()

        #expect(model.storeConflict == nil)
        #expect(model.error == nil)
        #expect(model.selectedProfile?.apps.count == 2)
    }

    @Test func aStoreChangeWhileAnEditIsStillBeingWrittenIsNotAConflict() async {
        let profile = Profile(name: "Work", apps: [app("Safari")])
        let store = FakeStore([profile])
        let changes = DockChangeSignal()
        let model = EditorViewModel(store: store, storeChanges: changes)
        await model.load()

        model.addSpacer(in: .apps)
        let first = Task { await model.handleStoreChanged() }
        model.addSpacer(.small, in: .apps)
        await model.handleStoreChanged()
        await first.value

        #expect(model.storeConflict == nil)
        #expect(model.selectedProfile?.apps.count == 3)
        #expect(await store.saved[profile.id]?.apps.count == 3)
    }

    /// Each queued write compares against the stamp the write before it left, not the one from
    /// when it was queued.
    @Test func editsQueuedBackToBackDoNotConflictWithEachOther() async {
        let (model, store) = await makeModel([Profile(name: "Work", apps: [app("Safari")])])
        let id = model.selectedProfileID!

        model.addSpacer(in: .apps)
        model.addSpacer(.small, in: .apps)
        #expect(model.renameProfile(id: id, to: "Office"))
        await model.flush()

        #expect(model.storeConflict == nil)
        #expect(model.error == nil)
        #expect(await store.saved[id]?.apps.count == 3)
        #expect(await store.saved[id]?.name == "Office")
    }

    @Test func aTileEditRightAfterAPrefsEditIsNotAConflict() async {
        let (model, store) = await makeModel([Profile(name: "Work", apps: [app("Safari")])])
        let id = model.selectedProfileID!

        #expect(model.setPrefs(DockPrefs(tileSize: 64), for: id))
        model.addSpacer(in: .apps)
        await model.flush()

        #expect(model.storeConflict == nil)
        #expect(await store.saved[id]?.apps.count == 2)
        #expect(await store.saved[id]?.prefs?.tileSize == 64)
    }

    @Test func keepingTheLocalVersionOverwritesTheNewerFile() async {
        let profile = Profile(name: "Work", apps: [app("Safari")])
        let store = FakeStore([profile])
        let model = EditorViewModel(store: store)
        await model.load()
        await store.overwriteTiles(id: profile.id, apps: [app("Notes")], others: [])
        model.addSpacer(in: .apps)
        await model.flush()
        #expect(model.storeConflict != nil)

        await model.keepLocalProfileDespiteConflict()

        #expect(model.storeConflict == nil)
        #expect(model.error == nil)
        #expect(await store.saved[profile.id]?.apps == [app("Safari"), .spacer(.normal)])
        // The conflict is settled: the next edit saves normally.
        model.addSpacer(.small, in: .apps)
        await model.flush()
        #expect(model.storeConflict == nil)
        #expect(await store.saved[profile.id]?.apps.count == 3)
    }

    @Test func reloadingAfterAConflictTakesTheFileAndSettlesIt() async {
        let profile = Profile(name: "Work", apps: [app("Safari")])
        let store = FakeStore([profile])
        let model = EditorViewModel(store: store)
        await model.load()
        await store.overwriteTiles(id: profile.id, apps: [app("Notes")], others: [])
        model.addSpacer(in: .apps)
        await model.flush()
        #expect(model.storeConflict != nil)

        await model.reloadOpenProfileFromDisk()

        #expect(model.storeConflict == nil)
        #expect(model.selectedProfile?.apps == [app("Notes")])
        model.addSpacer(in: .apps)
        await model.flush()
        #expect(model.storeConflict == nil)
        #expect(await store.saved[profile.id]?.apps.count == 2)
    }

    // MARK: Activate applies what is on screen

    @Test func activationWaitsForQueuedEditsToBeSaved() async {
        let (model, store) = await makeModel([Profile(name: "Work", apps: [app("Safari")])])
        let id = model.selectedProfileID!

        model.addSpacer(in: .apps)
        let blocked = await model.readinessToActivate()

        #expect(blocked == nil)
        // The stored profile, which Activate applies, already has the edit.
        #expect(await store.saved[id]?.apps.count == 2)
    }

    @Test func activationIsRefusedWhileAConflictIsUnsettled() async {
        let profile = Profile(name: "Work", apps: [app("Safari")])
        let store = FakeStore([profile])
        let model = EditorViewModel(store: store)
        await model.load()
        await store.overwriteTiles(id: profile.id, apps: [app("Notes")], others: [])
        model.addSpacer(in: .apps)

        #expect(await model.readinessToActivate() != nil)

        await model.keepLocalProfileDespiteConflict()
        #expect(await model.readinessToActivate() == nil)
    }

    /// Two failures in a row carry the same message; the second is still a failure.
    @Test func activationIsRefusedWhenAnEditFailsTheSameWayTwice() async {
        let (model, store) = await makeModel([Profile(name: "Work", apps: [app("Safari")])])

        await store.failOnNextSave()
        model.addSpacer(in: .apps)
        #expect(await model.readinessToActivate() != nil)
        let firstError = model.error

        await store.failOnNextSave()
        model.addSpacer(in: .apps)
        #expect(await model.readinessToActivate() != nil)
        #expect(model.error == firstError)
    }

    /// A preference change is the editor's own write, but it must not make another writer's
    /// pending tile change look like the editor's own too.
    @Test func aPrefsChangeDoesNotHideAnotherWritersTileChange() async {
        let profile = Profile(name: "Work", apps: [app("Safari")])
        let store = FakeStore([profile])
        let model = EditorViewModel(store: store)
        await model.load()

        await store.overwriteTiles(id: profile.id, apps: [app("Notes")], others: [])
        #expect(model.setPrefs(DockPrefs(tileSize: 48), for: profile.id))
        await model.handleStoreChanged()

        // The editor had no tile edits of its own, so it takes the other writer's tiles.
        #expect(model.storeConflict == nil)
        #expect(model.selectedProfile?.apps == [app("Notes")])
        model.addSpacer(in: .apps)
        await model.flush()
        #expect(model.storeConflict == nil)
        #expect(await store.saved[profile.id]?.apps.first == app("Notes"))
        #expect(await store.saved[profile.id]?.prefs?.tileSize == 48)
    }

    @Test func activationIsRefusedWhenTheLastEditCouldNotBeSaved() async {
        let (model, store) = await makeModel([Profile(name: "Work", apps: [app("Safari")])])
        await store.failOnNextSave()

        model.addSpacer(in: .apps)

        #expect(await model.readinessToActivate() != nil)
        // The failure was reported once; the reloaded profile can be activated.
        #expect(await model.readinessToActivate() == nil)
    }

    // MARK: Saving while the Dock is busy

    @Test func tileEditsSaveWhileADockPreferencesPreviewIsUp() async throws {
        let gate = DockOperationGate()
        let store = FakeStore([Profile(name: "Work", apps: [app("Safari")])])
        let model = EditorViewModel(store: store, gate: gate)
        await model.load()
        let id = model.selectedProfileID!

        try await gate.acquirePreviewFileLock()
        defer { gate.releasePreviewFileLock() }
        model.addSpacer(in: .apps)
        await model.flush()

        #expect(model.error == nil)
        #expect(model.selectedProfile?.apps.count == 2)
        #expect(await store.saved[id]?.apps.count == 2)
    }

    @Test func tileEditsMadeDuringADockChangeAreSavedOnceItFinishes() async throws {
        let gate = DockOperationGate()
        let store = FakeStore([Profile(name: "Work", apps: [app("Safari")])])
        let model = EditorViewModel(store: store, gate: gate)
        await model.load()
        let id = model.selectedProfileID!

        try await gate.runExclusiveMutation("Applying") {
            model.addSpacer(in: .apps)
            try? await Task.sleep(for: .milliseconds(150))
            // The Dock change still holds the lock: the edit waits, it is neither refused nor lost.
            #expect(await store.saved[id]?.apps.count == 1)
            #expect(model.error == nil)
        }
        await model.flush()

        #expect(model.error == nil)
        #expect(model.selectedProfile?.apps.count == 2)
        #expect(await store.saved[id]?.apps.count == 2)
    }
}
