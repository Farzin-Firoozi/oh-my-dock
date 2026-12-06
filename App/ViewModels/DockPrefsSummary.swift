import Foundation
import OhMyDockCore

/// Plain words for what a profile's Dock preferences change, for the editor's summary line, the
/// profile badges and the popover's apply question.
enum DockPrefsSummary {
    /// One short phrase per setting the preferences change, in the Dock's settings order.
    static func items(_ prefs: DockPrefs?) -> [String] {
        guard let prefs else { return [] }
        return DockPrefs.Key.allCases.compactMap { item($0, in: prefs) }
    }

    /// The first `limit` phrases joined, then how many more there are.
    static func line(_ prefs: DockPrefs?, limit: Int = 4) -> String? {
        let all = items(prefs)
        guard !all.isEmpty else { return nil }
        let shown = all.prefix(limit).joined(separator: " · ")
        return all.count > limit ? "\(shown) · \(all.count - limit) more" : shown
    }

    /// Whether the profile changes any part of the Dock's look.
    static func changesLook(_ prefs: DockPrefs?) -> Bool {
        !(prefs?.isEmpty ?? true)
    }

    static func title(_ key: DockPrefs.Key) -> String {
        switch key {
        case .tileSize: "Icon size"
        case .magnification: "Magnification"
        case .largeSize: "Magnified size"
        case .orientation: "Position"
        case .autohide: "Auto-hide"
        case .autohideDelay: "Show delay"
        case .autohideTimeModifier: "Hide animation"
        case .showRecents: "Recent apps"
        case .staticOnly: "Only running apps"
        case .minimizeEffect: "Minimize effect"
        case .minimizeToApplication: "Minimize into app icon"
        case .showProcessIndicators: "Open-app indicators"
        case .launchAnimation: "Launch animation"
        case .scrollToOpen: "Scroll to open"
        }
    }

    private static func item(_ key: DockPrefs.Key, in prefs: DockPrefs) -> String? {
        if prefs.resetKeys.contains(key) { return "\(title(key)) default" }
        guard let value = prefs.values[key] else { return nil }
        switch (key, value) {
        case (.orientation, .string(let side)): return "Dock \(side)"
        case (.minimizeEffect, .string(let effect)): return "\(effect.capitalized) effect"
        case (.showRecents, .bool(let on)): return on ? "Recent apps shown" : "Recent apps hidden"
        case (_, .bool(let on)): return "\(title(key)) \(on ? "on" : "off")"
        case (.tileSize, .double(let points)), (.largeSize, .double(let points)):
            return "\(title(key)) \(Int(points.rounded())) pt"
        case (_, .double(let seconds)):
            return "\(title(key)) \(seconds.formatted(.number.precision(.fractionLength(0...2)))) s"
        case (_, .string(let text)): return "\(title(key)) \(text)"
        }
    }
}
