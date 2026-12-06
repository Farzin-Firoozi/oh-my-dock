import OhMyDockCore

/// What the popover's miniature Dock shows for one profile: the first tiles of both sections,
/// cut to what fits, with a count of the rest. Pure, so the cut can be tested without a view.
struct ProfilePreviewLayout: Equatable {
    /// Leading tiles of the apps section that are shown.
    let apps: [DockItem]
    /// Leading tiles of the others section that are shown.
    let others: [DockItem]
    /// Tiles of the profile that did not fit.
    let hiddenCount: Int

    /// The divider between the two sections is drawn only when both have something to show.
    var showsDivider: Bool { !apps.isEmpty && !others.isEmpty }
    var isEmpty: Bool { apps.isEmpty && others.isEmpty && hiddenCount == 0 }

    /// - Parameter limit: how many tiles fit. The apps section is filled first, but the others
    ///   section keeps at least one slot when it has tiles, so a profile with many apps still
    ///   shows that it has folders or links. Values below 1 show nothing.
    init(profile: Profile, limit: Int) {
        let limit = max(limit, 0)
        let total = profile.apps.count + profile.others.count
        guard total > limit else {
            apps = profile.apps
            others = profile.others
            hiddenCount = 0
            return
        }
        let reservedForOthers = profile.others.isEmpty || limit < 2 ? 0 : 1
        let appCount = min(profile.apps.count, limit - reservedForOthers)
        let otherCount = min(profile.others.count, limit - appCount)
        apps = Array(profile.apps.prefix(appCount))
        others = Array(profile.others.prefix(otherCount))
        hiddenCount = total - appCount - otherCount
    }
}
