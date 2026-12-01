import XCTest
@testable import ClaudeBlobsLib

final class ThemeTests: XCTestCase {
    private var defaults: UserDefaults!
    private var suiteName: String!

    override func setUp() {
        super.setUp()
        suiteName = "ThemeTests-\(UUID().uuidString)"
        defaults = UserDefaults(suiteName: suiteName)
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    // MARK: - Palettes

    func testEveryVariantHasReadableText() {
        for theme in AppTheme.allCases {
            for palette in [theme.light, theme.dark] {
                let name = "\(theme.rawValue) \(palette.isDark ? "dark" : "light")"
                for (label, bg) in [("bgTop", palette.bgTopHex), ("bgBottom", palette.bgBottomHex), ("surface", palette.surfaceHex)] {
                    XCTAssertGreaterThanOrEqual(contrast(palette.textHex, bg), 4.5, "\(name): text on \(label)")
                    XCTAssertGreaterThanOrEqual(contrast(palette.mutedHex, bg), 3.0, "\(name): muted on \(label)")
                }
            }
        }
    }

    func testVariantsMatchTheirScheme() {
        for theme in AppTheme.allCases {
            XCTAssertTrue(theme.dark.isDark, theme.rawValue)
            XCTAssertFalse(theme.light.isDark, theme.rawValue)
            XCTAssertLessThan(luminance(theme.dark.bgBottomHex), luminance(theme.light.bgBottomHex), theme.rawValue)
            XCTAssertTrue(theme.palette(for: .dark).isDark)
            XCTAssertFalse(theme.palette(for: .light).isDark)
        }
    }

    func testEditorThemesHaveTheirOwnBlobPalette() {
        let blobs = AppTheme.allCases.filter { $0 != .classic }.map(\.blobTheme)
        XCTAssertEqual(Set(blobs).count, 10)
        for blob in blobs {
            XCTAssertFalse(ColorTheme.standalone.contains(blob))
            XCTAssertNotNil(blob.sourceAppTheme)
        }
        XCTAssertEqual(AppTheme.classic.blobTheme, .trafficLight)
        XCTAssertNil(ColorTheme.trafficLight.sourceAppTheme)
    }

    // MARK: - ThemeConfig persistence and migration

    func testFreshInstallDefaultsToClassicFollowingSystem() {
        let config = ThemeConfig(defaults: defaults)
        XCTAssertEqual(config.appTheme, .classic)
        XCTAssertEqual(config.appearanceMode, .system)
        XCTAssertNil(config.blobColorOverride)
        XCTAssertEqual(config.selectedTheme, .trafficLight)
    }

    func testBlobsMatchTheAppThemeByDefault() {
        let config = ThemeConfig(defaults: defaults)
        config.appTheme = .dracula
        XCTAssertEqual(config.selectedTheme, .dracula)
        XCTAssertEqual(ThemeConfig.storedBlobTheme(defaults: defaults), .dracula)
    }

    func testBlobOverrideWinsAndPersists() {
        let config = ThemeConfig(defaults: defaults)
        config.appTheme = .nord
        config.blobColorOverride = .neonNights
        XCTAssertEqual(config.selectedTheme, .neonNights)

        let reloaded = ThemeConfig(defaults: defaults)
        XCTAssertEqual(reloaded.appTheme, .nord)
        XCTAssertEqual(reloaded.blobColorOverride, .neonNights)

        reloaded.blobColorOverride = nil
        XCTAssertNil(ThemeConfig(defaults: defaults).blobColorOverride)
        XCTAssertEqual(ThemeConfig.storedBlobTheme(defaults: defaults), .nord)
    }

    func testLegacyPaletteChoiceIsKept() {
        defaults.set(ColorTheme.sunsetBoulevard.rawValue, forKey: ThemeConfig.legacyColorThemeKey)
        let config = ThemeConfig(defaults: defaults)
        XCTAssertEqual(config.blobColorOverride, .sunsetBoulevard)
        XCTAssertEqual(ThemeConfig.storedBlobTheme(defaults: defaults), .sunsetBoulevard)
    }

    func testLegacyDefaultPaletteMigratesToMatchTheme() {
        defaults.set(ColorTheme.trafficLight.rawValue, forKey: ThemeConfig.legacyColorThemeKey)
        let config = ThemeConfig(defaults: defaults)
        XCTAssertNil(config.blobColorOverride)
        config.appTheme = .gruvbox
        XCTAssertEqual(config.selectedTheme, .gruvbox)
    }

    func testAppearanceModePersists() {
        let config = ThemeConfig(defaults: defaults)
        config.appearanceMode = .light
        XCTAssertEqual(ThemeConfig(defaults: defaults).appearanceMode, .light)
        XCTAssertNil(AppearanceMode.system.nsAppearance)
        XCTAssertEqual(AppearanceMode.dark.nsAppearance?.name, .darkAqua)
        XCTAssertEqual(AppearanceMode.light.nsAppearance?.name, .aqua)
    }

    // MARK: - WCAG contrast helpers

    private func luminance(_ hex: UInt32) -> Double {
        func channel(_ v: UInt32) -> Double {
            let c = Double(v) / 255
            return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * channel((hex >> 16) & 0xFF) + 0.7152 * channel((hex >> 8) & 0xFF) + 0.0722 * channel(hex & 0xFF)
    }

    private func contrast(_ a: UInt32, _ b: UInt32) -> Double {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }
}
