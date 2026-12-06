import Foundation
import Observation

/// What the app's one window (profiles and settings) should show. The popover and `ohmydock://`
/// URLs set it before opening the window; the window follows it.
@MainActor
@Observable
final class EditorNavigation {
    /// The settings pane is up instead of a profile.
    var showsSettings = false
    /// A profile the window should select as soon as it can; the window clears it once taken.
    private(set) var requestedProfileID: UUID?

    func showSettings() {
        requestedProfileID = nil
        showsSettings = true
    }

    /// Back to the profiles, on whichever one was selected.
    func showProfiles() {
        showsSettings = false
    }

    func showProfile(_ id: UUID) {
        requestedProfileID = id
        showsSettings = false
    }

    /// Hands out the requested profile once.
    func takeRequestedProfile() -> UUID? {
        defer { requestedProfileID = nil }
        return requestedProfileID
    }
}
