import OhMyDockCore
import Testing

@Suite struct DockPrefsSummaryTests {
    @Test func describesEachSettingInPlainWordsInTheDocksOrder() {
        let prefs = DockPrefs(tileSize: 48, orientation: .left, autohide: true, showRecents: false, minimizeEffect: .scale)
        #expect(DockPrefsSummary.items(prefs) == [
            "Icon size 48 pt", "Dock left", "Auto-hide on", "Recent apps hidden", "Scale effect",
        ])
    }

    @Test func aResetSettingSaysDefault() {
        #expect(DockPrefsSummary.items(DockPrefs(resetKeys: [.autohide])) == ["Auto-hide default"])
    }

    @Test func theLineShortensLongLists() {
        let prefs = DockPrefs(tileSize: 48, magnification: true, orientation: .bottom, autohide: false, autohideDelay: 0.25)
        #expect(DockPrefsSummary.line(prefs, limit: 2) == "Icon size 48 pt · Magnification on · 3 more")
    }

    @Test func iconsOnlyAndEmptyProfilesChangeNoLook() {
        #expect(DockPrefsSummary.line(nil) == nil)
        #expect(DockPrefsSummary.line(DockPrefs()) == nil)
        #expect(!DockPrefsSummary.changesLook(nil))
        #expect(!DockPrefsSummary.changesLook(DockPrefs()))
        #expect(DockPrefsSummary.changesLook(DockPrefs(autohide: true)))
    }
}
