import Foundation
import Combine
import SwiftUI
import AppKit

final class ThemeConfig: ObservableObject {
    private let defaults: UserDefaults

    /// Window chrome theme (board and its modes).
    @Published var appTheme: AppTheme {
        didSet { defaults.set(appTheme.rawValue, forKey: Self.appThemeKey) }
    }

    @Published var appearanceMode: AppearanceMode {
        didSet {
            defaults.set(appearanceMode.rawValue, forKey: Self.appearanceModeKey)
            applyAppearance()
        }
    }

    /// `nil` means the blobs use the app theme's own palette.
    @Published var blobColorOverride: ColorTheme? {
        didSet { defaults.set(blobColorOverride?.rawValue ?? Self.matchTheme, forKey: Self.blobColorsKey) }
    }

    /// The palette the blobs are drawn in right now.
    var selectedTheme: ColorTheme { blobColorOverride ?? appTheme.blobTheme }

    static let appThemeKey = "appTheme"
    static let appearanceModeKey = "appearanceMode"
    static let blobColorsKey = "blobColors"
    /// Pre-theme key holding the chosen blob palette; read once to migrate.
    static let legacyColorThemeKey = "colorTheme"
    private static let matchTheme = "match"

    /// Points AppKit at the chosen appearance. `.system` clears the override so
    /// windows, sheets, and SwiftUI color schemes follow macOS live.
    func applyAppearance() {
        NSApp?.appearance = appearanceMode.nsAppearance
    }

    /// The blob palette as persisted, for code that has no `ThemeConfig`
    /// (the remote-control server).
    static func storedBlobTheme(defaults: UserDefaults = .standard) -> ColorTheme {
        let appTheme = AppTheme(rawValue: defaults.string(forKey: appThemeKey) ?? "") ?? .classic
        return storedBlobOverride(defaults: defaults) ?? appTheme.blobTheme
    }

    private static func storedBlobOverride(defaults: UserDefaults) -> ColorTheme? {
        if let raw = defaults.string(forKey: blobColorsKey) {
            return raw == matchTheme ? nil : ColorTheme(rawValue: raw)
        }
        // Before themes existed, the blob palette was the only choice. Keep a
        // deliberate pick; Traffic Light was the default, which Classic matches.
        let legacy = ColorTheme(rawValue: defaults.string(forKey: legacyColorThemeKey) ?? "")
        return legacy == .trafficLight ? nil : legacy
    }

    @Published var backgroundEnabled: Bool {
        didSet { defaults.set(backgroundEnabled, forKey: "collapsedBackgroundEnabled") }
    }

    @Published var backgroundColor: Color {
        didSet {
            if let data = try? NSKeyedArchiver.archivedData(withRootObject: NSColor(backgroundColor), requiringSecureCoding: false) {
                defaults.set(data, forKey: "collapsedBackgroundColor")
            }
        }
    }

    @Published var backgroundKind: BackgroundKind {
        didSet { defaults.set(backgroundKind.rawValue, forKey: "backgroundKind") }
    }

    /// When false, the background is only drawn while the HUD is expanded.
    @Published var backgroundShownWhenCollapsed: Bool {
        didSet { defaults.set(backgroundShownWhenCollapsed, forKey: "backgroundShownWhenCollapsed") }
    }

    @Published var prominentStateChangesDisabled: Bool {
        didSet { defaults.set(prominentStateChangesDisabled, forKey: "prominentStateChangesDisabled") }
    }

    /// When true, hovering the collapsed HUD no longer auto-expands it.
    @Published var hoverToExpandDisabled: Bool {
        didSet { defaults.set(hoverToExpandDisabled, forKey: "hoverToExpandDisabled") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        self.appTheme = AppTheme(rawValue: defaults.string(forKey: Self.appThemeKey) ?? "") ?? .classic
        self.appearanceMode = AppearanceMode(rawValue: defaults.string(forKey: Self.appearanceModeKey) ?? "") ?? .system
        self.blobColorOverride = Self.storedBlobOverride(defaults: defaults)
        self.backgroundEnabled = defaults.bool(forKey: "collapsedBackgroundEnabled")
        if let raw = defaults.string(forKey: "backgroundKind"),
           let kind = BackgroundKind(rawValue: raw) {
            self.backgroundKind = kind
        } else if defaults.bool(forKey: "backgroundMaterial") {
            self.backgroundKind = .material
        } else {
            self.backgroundKind = .color
        }
        if defaults.object(forKey: "backgroundShownWhenCollapsed") != nil {
            self.backgroundShownWhenCollapsed = defaults.bool(forKey: "backgroundShownWhenCollapsed")
        } else {
            self.backgroundShownWhenCollapsed = true
        }
        self.prominentStateChangesDisabled = defaults.bool(forKey: "prominentStateChangesDisabled")
        self.hoverToExpandDisabled = defaults.bool(forKey: "hoverToExpandDisabled")
        if let data = defaults.data(forKey: "collapsedBackgroundColor"),
           let nsColor = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSColor.self, from: data) {
            self.backgroundColor = Color(nsColor)
        } else {
            self.backgroundColor = .black
        }
    }
}
