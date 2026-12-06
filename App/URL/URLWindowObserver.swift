import SwiftUI

/// Bridges URL `open` commands into SwiftUI window actions.
struct URLWindowObserver: View {
    @Environment(\.openWindow) private var openWindow
    let navigation: EditorNavigation

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onReceive(NotificationCenter.default.publisher(for: .ohMyDockOpenWindow)) { notification in
                guard let window = notification.object as? OhMyDockURLParser.OpenWindow else { return }
                switch window {
                case .editor:
                    navigation.showProfiles()
                    openWindow(id: "editor")
                case .history:
                    openWindow(id: "history")
                case .settings:
                    // Settings live in the editor window.
                    navigation.showSettings()
                    openWindow(id: "editor")
                }
            }
    }
}
