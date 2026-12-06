import Foundation
import OhMyDockCore
import Testing

private func app(_ name: String) -> DockItem {
    .app(AppRef(bundleId: "com.test.\(name)", name: name, path: "/Applications/\(name).app"))
}

private func folder(_ name: String) -> DockItem {
    .folder(FolderItem(path: "/Users/test/\(name)"))
}

@Suite struct ProfilePreviewLayoutTests {
    @Test func aProfileThatFitsIsShownWhole() {
        let profile = Profile(name: "Work", apps: [app("A"), app("B")], others: [folder("Downloads")])

        let layout = ProfilePreviewLayout(profile: profile, limit: 10)

        #expect(layout.apps == profile.apps)
        #expect(layout.others == profile.others)
        #expect(layout.hiddenCount == 0)
        #expect(layout.showsDivider)
        #expect(!layout.isEmpty)
    }

    @Test func aProfileExactlyAtTheLimitHidesNothing() {
        let profile = Profile(name: "Work", apps: [app("A"), app("B"), app("C")], others: [folder("D")])

        let layout = ProfilePreviewLayout(profile: profile, limit: 4)

        #expect(layout.apps.count == 3)
        #expect(layout.others.count == 1)
        #expect(layout.hiddenCount == 0)
    }

    @Test func tooManyAppsAreCutAndCounted() {
        let apps = (1...12).map { app("App\($0)") }
        let profile = Profile(name: "Work", apps: apps)

        let layout = ProfilePreviewLayout(profile: profile, limit: 5)

        #expect(layout.apps == Array(apps.prefix(5)))
        #expect(layout.others.isEmpty)
        #expect(layout.hiddenCount == 7)
        #expect(!layout.showsDivider)
    }

    /// Many apps must not push the folders and links out of the preview altogether.
    @Test func theOthersSectionKeepsASlotWhenAppsOverflow() {
        let apps = (1...12).map { app("App\($0)") }
        let others = [folder("Downloads"), folder("Documents")]
        let profile = Profile(name: "Work", apps: apps, others: others)

        let layout = ProfilePreviewLayout(profile: profile, limit: 5)

        #expect(layout.apps == Array(apps.prefix(4)))
        #expect(layout.others == [others[0]])
        #expect(layout.hiddenCount == 9)
        #expect(layout.showsDivider)
    }

    @Test func aShortAppsSectionLeavesItsRoomToTheOthers() {
        let others = (1...8).map { folder("Folder\($0)") }
        let profile = Profile(name: "Work", apps: [app("A")], others: others)

        let layout = ProfilePreviewLayout(profile: profile, limit: 5)

        #expect(layout.apps.count == 1)
        #expect(layout.others == Array(others.prefix(4)))
        #expect(layout.hiddenCount == 4)
    }

    @Test func shownAndHiddenTilesAlwaysAddUpToTheProfile() {
        for appCount in 0...6 {
            for otherCount in 0...6 {
                for limit in 0...8 {
                    let profile = Profile(
                        name: "P",
                        apps: (0..<appCount).map { app("A\($0)") },
                        others: (0..<otherCount).map { folder("F\($0)") }
                    )
                    let layout = ProfilePreviewLayout(profile: profile, limit: limit)
                    #expect(layout.apps.count + layout.others.count + layout.hiddenCount == appCount + otherCount)
                    #expect(layout.apps.count + layout.others.count <= max(limit, appCount + otherCount <= limit ? appCount + otherCount : limit))
                }
            }
        }
    }

    @Test func anEmptyProfileIsEmpty() {
        let layout = ProfilePreviewLayout(profile: Profile(name: "Blank"), limit: 10)

        #expect(layout.isEmpty)
        #expect(!layout.showsDivider)
    }

    @Test func aLimitOfZeroShowsNothingButStillCounts() {
        let profile = Profile(name: "Work", apps: [app("A")], others: [folder("B")])

        let layout = ProfilePreviewLayout(profile: profile, limit: 0)

        #expect(layout.apps.isEmpty)
        #expect(layout.others.isEmpty)
        #expect(layout.hiddenCount == 2)
        #expect(!layout.isEmpty)
    }
}
