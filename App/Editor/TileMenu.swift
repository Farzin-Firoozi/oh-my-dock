import AppKit
import OhMyDockCore
import SwiftUI

/// What a tile is, for its tooltip: its name, then where it points.
enum TileDescription {
    static func tooltip(for item: DockItem) -> String {
        switch item {
        case .app(let ref):
            var lines = [ref.name]
            if let path = ref.path { lines.append(path) } else if !ref.bundleId.isEmpty { lines.append(ref.bundleId) }
            if ref.launchOnSwitch { lines.append("Opens when this profile is applied") }
            return lines.joined(separator: "\n")
        case .url(let value):
            return [value.label, value.url.absoluteString].compactMap { $0 }.joined(separator: "\n")
        case .folder(let value):
            return [value.label ?? name(of: value.path), value.path].joined(separator: "\n")
        case .file(let value):
            return [value.label ?? name(of: value.path), value.path].joined(separator: "\n")
        case .spacer(let kind):
            switch kind {
            case .normal: return "Spacer"
            case .small: return "Small spacer"
            case .flex: return "Flexible spacer"
            }
        case .unknown(let tile):
            return "Unsupported tile (\(tile.tileType))"
        }
    }

    /// The file-system path a tile points at, for Show in Finder and Copy Path.
    static func path(of item: DockItem) -> String? {
        switch item {
        case .app(let ref): ref.path
        case .folder(let value): value.path
        case .file(let value): value.path
        case .url, .spacer, .unknown: nil
        }
    }

    /// Whether the tile has a label the user can change.
    static func canRename(_ item: DockItem) -> Bool {
        switch item {
        case .url, .folder, .file: true
        case .app, .spacer, .unknown: false
        }
    }

    static func label(of item: DockItem) -> String {
        switch item {
        case .url(let value): value.label ?? ""
        case .folder(let value): value.label ?? ""
        case .file(let value): value.label ?? ""
        case .app, .spacer, .unknown: ""
        }
    }

    private static func name(of path: String) -> String {
        (path as NSString).lastPathComponent
    }
}

/// A tile's right-click menu: the settings the Dock's own menu has for that kind of tile, then
/// Rename, Show in Finder, Copy and Remove.
struct TileMenu: View {
    let model: EditorViewModel
    let id: EditorItemID
    let item: DockItem
    let rename: () -> Void
    let remove: () -> Void

    var body: some View {
        switch item {
        case .app(let ref):
            Toggle("Open When Profile Is Applied", isOn: Binding(
                get: { ref.launchOnSwitch },
                set: { model.setLaunchOnSwitch($0, for: id) }
            ))
            Divider()
        case .folder(let folder):
            folderMenus(folder)
            Divider()
        case .spacer(let kind):
            Picker("Size", selection: Binding(
                get: { kind },
                set: { model.setSpacerKind($0, for: id) }
            )) {
                Text("Normal").tag(SpacerKind.normal)
                Text("Small").tag(SpacerKind.small)
                Text("Flexible").tag(SpacerKind.flex)
            }
            Divider()
        case .url, .file, .unknown:
            EmptyView()
        }

        if TileDescription.canRename(item) {
            Button("Rename…", systemImage: "pencil", action: rename)
        }
        if let path = TileDescription.path(of: item) {
            Button("Show in Finder", systemImage: "folder") {
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
            }
            Button("Copy Path", systemImage: "doc.on.doc") { copy(path) }
        }
        if case .url(let value) = item {
            Button("Copy Address", systemImage: "doc.on.doc") { copy(value.url.absoluteString) }
        }
        if case .app(let ref) = item, !ref.bundleId.isEmpty {
            Button("Copy Bundle ID", systemImage: "doc.on.doc") { copy(ref.bundleId) }
        }
        Divider()
        Button("Remove from Profile", systemImage: "trash", role: .destructive, action: remove)
    }

    @ViewBuilder
    private func folderMenus(_ folder: FolderItem) -> some View {
        Picker("Display as", selection: Binding(
            get: { folder.display },
            set: { value in model.updateFolder(id) { $0.display = value } }
        )) {
            Text("Folder").tag(FolderDisplay.folder)
            Text("Stack").tag(FolderDisplay.stack)
        }
        Picker("View Content as", selection: Binding(
            get: { folder.view },
            set: { value in model.updateFolder(id) { $0.view = value } }
        )) {
            Text("Automatic").tag(FolderView.auto)
            Text("Fan").tag(FolderView.fan)
            Text("Grid").tag(FolderView.grid)
            Text("List").tag(FolderView.list)
        }
        Picker("Sort by", selection: Binding(
            get: { folder.sort },
            set: { value in model.updateFolder(id) { $0.sort = value } }
        )) {
            Text("Name").tag(FolderSort.name)
            Text("Date Added").tag(FolderSort.dateAdded)
            Text("Date Modified").tag(FolderSort.dateModified)
            Text("Date Created").tag(FolderSort.dateCreated)
            Text("Kind").tag(FolderSort.kind)
        }
    }

    private func copy(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
