import Foundation
import Testing

@MainActor
@Suite struct EditorNavigationTests {
    @Test func aRequestedProfileLeavesSettingsAndIsHandedOutOnce() {
        let navigation = EditorNavigation()
        let id = UUID()
        navigation.showSettings()

        navigation.showProfile(id)

        #expect(!navigation.showsSettings)
        #expect(navigation.takeRequestedProfile() == id)
        #expect(navigation.takeRequestedProfile() == nil)
    }

    @Test func openingSettingsDropsAPendingProfileRequest() {
        let navigation = EditorNavigation()
        navigation.showProfile(UUID())

        navigation.showSettings()

        #expect(navigation.showsSettings)
        #expect(navigation.takeRequestedProfile() == nil)
    }

    @Test func showingProfilesLeavesSettings() {
        let navigation = EditorNavigation()
        navigation.showSettings()

        navigation.showProfiles()

        #expect(!navigation.showsSettings)
    }
}
