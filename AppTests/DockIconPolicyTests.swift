import Testing

@MainActor
@Suite struct DockIconPolicyTests {
    private typealias Window = DockIconPolicy.WindowTraits

    @Test func anOpenWindowPutsTheAppInTheDockAndCmdTab() {
        #expect(DockIconPolicy.wantsRegularApp([Window(isVisible: true, isTitled: true, isPanel: false)]))
    }

    @Test func thePopoverAloneDoesNot() {
        #expect(!DockIconPolicy.wantsRegularApp([Window(isVisible: true, isTitled: false, isPanel: true)]))
    }

    @Test func closedWindowsDoNot() {
        #expect(!DockIconPolicy.wantsRegularApp([Window(isVisible: false, isTitled: true, isPanel: false)]))
        #expect(!DockIconPolicy.wantsRegularApp([]))
    }
}
