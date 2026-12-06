import AppKit

/// Gives the app a Dock icon and a place in Cmd-Tab while one of its windows (the editor,
/// History) is open, and takes them away again when the last one closes. The app is a menu bar
/// app (`LSUIElement`), so without this its windows can fall behind other apps with no way back
/// to them.
@MainActor
final class DockIconPolicy {
    /// Whether the app should show in the Dock and Cmd-Tab, given its open windows.
    static func wantsRegularApp(_ windows: [WindowTraits]) -> Bool {
        windows.contains { $0.isVisible && $0.isTitled && !$0.isPanel }
    }

    struct WindowTraits: Equatable {
        var isVisible: Bool
        var isTitled: Bool
        /// The menu bar popover and alerts are panels.
        var isPanel: Bool
    }

    private var observers: [NSObjectProtocol] = []

    /// Follows windows opening and closing for the rest of the app's life.
    func start() {
        let center = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSWindow.willCloseNotification,
            NSWindow.didMiniaturizeNotification,
        ]
        for name in names {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                // After the close has happened, so the closing window no longer counts.
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.update() } }
            })
        }
    }

    private func update() {
        let windows = NSApp.windows.map {
            WindowTraits(isVisible: $0.isVisible || $0.isMiniaturized, isTitled: $0.styleMask.contains(.titled), isPanel: $0 is NSPanel)
        }
        let wanted: NSApplication.ActivationPolicy = Self.wantsRegularApp(windows) ? .regular : .accessory
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
        if wanted == .regular { NSApp.activate() }
    }
}
