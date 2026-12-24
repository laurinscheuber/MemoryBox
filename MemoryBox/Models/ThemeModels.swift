import SwiftUI

struct RGBColor: Codable, Hashable, Sendable {
    var r: Double
    var g: Double
    var b: Double

    init(r: Double, g: Double, b: Double) {
        self.r = min(1, max(0, r))
        self.g = min(1, max(0, g))
        self.b = min(1, max(0, b))
    }

    init(hex: String) {
        let cleaned = hex.trimmingCharacters(in: CharacterSet.alphanumerics.inverted)
        var value: UInt64 = 0
        Scanner(string: cleaned).scanHexInt64(&value)
        if cleaned.count == 6 {
            self.r = Double((value >> 16) & 0xFF) / 255.0
            self.g = Double((value >> 8) & 0xFF) / 255.0
            self.b = Double(value & 0xFF) / 255.0
        } else {
            self.r = 0.78
            self.g = 0.35
            self.b = 0.20
        }
    }

    init(hue: Double, saturation: Double, brightness: Double) {
        let h = ((hue.truncatingRemainder(dividingBy: 1.0)) + 1.0).truncatingRemainder(dividingBy: 1.0)
        let s = min(1, max(0, saturation))
        let v = min(1, max(0, brightness))

        if s <= 0.0001 {
            self.init(r: v, g: v, b: v)
            return
        }

        let sector = h * 6.0
        let i = Int(floor(sector)) % 6
        let f = sector - floor(sector)
        let p = v * (1.0 - s)
        let q = v * (1.0 - s * f)
        let t = v * (1.0 - s * (1.0 - f))

        switch i {
        case 0: self.init(r: v, g: t, b: p)
        case 1: self.init(r: q, g: v, b: p)
        case 2: self.init(r: p, g: v, b: t)
        case 3: self.init(r: p, g: q, b: v)
        case 4: self.init(r: t, g: p, b: v)
        default: self.init(r: v, g: p, b: q)
        }
    }

    var swiftUIColor: Color {
        Color(red: r, green: g, blue: b)
    }

    var hexString: String {
        let ri = Int((r * 255.0).rounded())
        let gi = Int((g * 255.0).rounded())
        let bi = Int((b * 255.0).rounded())
        return String(format: "#%02X%02X%02X", ri, gi, bi)
    }

    var hsb: (h: Double, s: Double, b: Double) {
        let maxC = max(r, max(g, b))
        let minC = min(r, min(g, b))
        let delta = maxC - minC

        var hue: Double = 0
        if delta > 0.0001 {
            if maxC == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxC == g {
                hue = ((b - r) / delta) + 2.0
            } else {
                hue = ((r - g) / delta) + 4.0
            }
            hue /= 6.0
            if hue < 0 { hue += 1.0 }
        }

        let sat = maxC > 0.0001 ? (delta / maxC) : 0
        return (hue, sat, maxC)
    }

    /// Relative luminance for picking readable text color over an accent surface.
    var relativeLuminance: Double {
        0.2126 * r + 0.7152 * g + 0.0722 * b
    }

    func blended(with other: RGBColor, amount: Double) -> RGBColor {
        let t = min(1, max(0, amount))
        return RGBColor(
            r: r * (1 - t) + other.r * t,
            g: g * (1 - t) + other.g * t,
            b: b * (1 - t) + other.b * t
        )
    }

    func clampedHSB(
        minSat: Double = 0,
        maxSat: Double = 1,
        minBri: Double = 0,
        maxBri: Double = 1
    ) -> RGBColor {
        let current = hsb
        return RGBColor(
            hue: current.h,
            saturation: min(maxSat, max(minSat, current.s)),
            brightness: min(maxBri, max(minBri, current.b))
        )
    }

    func hueShifted(by delta: Double) -> RGBColor {
        let current = hsb
        return RGBColor(hue: current.h + delta, saturation: current.s, brightness: current.b)
    }
}

struct ExtractedCoverPalette: Codable, Hashable, Sendable {
    let primary: RGBColor
    let secondary: RGBColor
    let deep: RGBColor
    let soft: RGBColor

    var swatches: [RGBColor] {
        [primary, secondary, deep, soft]
    }
}

enum MemoryBoxDesignStyle: String, Codable, CaseIterable, Identifiable, Sendable {
    case editorial
    case analog
    case darkroom
    case atelier

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .editorial: return "Reisetagebuch"
        case .analog: return "Analog & Polaroid"
        case .darkroom: return "Dunkelkammer"
        case .atelier: return "Atelier"
        }
    }

    var subtitle: String {
        switch self {
        case .editorial: return "Warme Editorial-Serifen, Papier-Flächen & Magazin-Look"
        case .analog: return "Taktile Foto-Abzüge im Rahmen, Film-Index & Monospace"
        case .darkroom: return "Tiefe Obsidian-Bühne für maximalen Bildkontrast"
        case .atelier: return "Moderne Studio-Ästhetik, sanfte Farbschleier & runde Formen"
        }
    }

    var icon: String {
        switch self {
        case .editorial: return "book.pages.fill"
        case .analog: return "camera.aperture"
        case .darkroom: return "moon.stars.fill"
        case .atelier: return "sparkles.rectangle.stack.fill"
        }
    }

    var headingDesign: Font.Design {
        switch self {
        case .editorial: return .serif
        case .analog: return .monospaced
        case .darkroom: return .default
        case .atelier: return .rounded
        }
    }

    var metaDesign: Font.Design {
        switch self {
        case .editorial: return .default
        case .analog: return .monospaced
        case .darkroom: return .monospaced
        case .atelier: return .rounded
        }
    }

    var cardCornerRadius: CGFloat {
        switch self {
        case .editorial: return 14
        case .analog: return 6
        case .darkroom: return 8
        case .atelier: return 18
        }
    }

    var tileCornerRadius: CGFloat {
        switch self {
        case .editorial: return 10
        case .analog: return 3
        case .darkroom: return 6
        case .atelier: return 14
        }
    }

    var usesPolaroidFrame: Bool {
        self == .analog
    }

    var prefersDarkSurface: Bool {
        self == .darkroom
    }
}

enum MemoryBoxColorPreset: String, Codable, CaseIterable, Identifiable, Sendable {
    case terracotta
    case ocean
    case alpine
    case midnight
    case lavender
    case sakura

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .terracotta: return "Terrakotta & Sand"
        case .ocean: return "Ozean & Koralle"
        case .alpine: return "Alpen & Tanne"
        case .midnight: return "Mitternacht & Gold"
        case .lavender: return "Lavendel & Schiefer"
        case .sakura: return "Kirschblüte & Tinte"
        }
    }

    var palette: ExtractedCoverPalette {
        switch self {
        case .terracotta:
            return ExtractedCoverPalette(
                primary: RGBColor(hex: "#C85A32"),
                secondary: RGBColor(hex: "#D9923B"),
                deep: RGBColor(hex: "#3A231B"),
                soft: RGBColor(hex: "#EFE2D3")
            )
        case .ocean:
            return ExtractedCoverPalette(
                primary: RGBColor(hex: "#0F7C86"),
                secondary: RGBColor(hex: "#E06D53"),
                deep: RGBColor(hex: "#132C33"),
                soft: RGBColor(hex: "#D9ECEE")
            )
        case .alpine:
            return ExtractedCoverPalette(
                primary: RGBColor(hex: "#2D6A4F"),
                secondary: RGBColor(hex: "#C9973B"),
                deep: RGBColor(hex: "#182D24"),
                soft: RGBColor(hex: "#DDEBE3")
            )
        case .midnight:
            return ExtractedCoverPalette(
                primary: RGBColor(hex: "#4A63B8"),
                secondary: RGBColor(hex: "#D6A14A"),
                deep: RGBColor(hex: "#181E34"),
                soft: RGBColor(hex: "#DFE5F5")
            )
        case .lavender:
            return ExtractedCoverPalette(
                primary: RGBColor(hex: "#7D56A3"),
                secondary: RGBColor(hex: "#4C8396"),
                deep: RGBColor(hex: "#241B30"),
                soft: RGBColor(hex: "#EAE2F3")
            )
        case .sakura:
            return ExtractedCoverPalette(
                primary: RGBColor(hex: "#C54D6D"),
                secondary: RGBColor(hex: "#D99A6C"),
                deep: RGBColor(hex: "#2E1A22"),
                soft: RGBColor(hex: "#F5E2E8")
            )
        }
    }
}

enum MemoryBoxColorMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case fromTripCover
    case preset
    case custom

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .fromTripCover: return "Aus Reise-Titelbild"
        case .preset: return "Farbpalette"
        case .custom: return "Eigene Farbe"
        }
    }
}

enum MemoryBoxAppearanceMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Hell"
        case .dark: return "Dunkel"
        }
    }
}

struct DesignPreferences: Codable, Equatable, Sendable {
    var style: MemoryBoxDesignStyle
    var colorMode: MemoryBoxColorMode
    var preset: MemoryBoxColorPreset
    var customColorHex: String
    var appearance: MemoryBoxAppearanceMode

    init(
        style: MemoryBoxDesignStyle = .editorial,
        colorMode: MemoryBoxColorMode = .fromTripCover,
        preset: MemoryBoxColorPreset = .terracotta,
        customColorHex: String = "#C85A32",
        appearance: MemoryBoxAppearanceMode = .system
    ) {
        self.style = style
        self.colorMode = colorMode
        self.preset = preset
        self.customColorHex = customColorHex
        self.appearance = appearance
    }

    private enum CodingKeys: String, CodingKey {
        case style
        case colorMode
        case preset
        case customColorHex
        case appearance
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.style = try container.decodeIfPresent(MemoryBoxDesignStyle.self, forKey: .style) ?? .editorial
        self.colorMode = try container.decodeIfPresent(MemoryBoxColorMode.self, forKey: .colorMode) ?? .fromTripCover
        self.preset = try container.decodeIfPresent(MemoryBoxColorPreset.self, forKey: .preset) ?? .terracotta
        self.customColorHex = try container.decodeIfPresent(String.self, forKey: .customColorHex) ?? "#C85A32"
        self.appearance = try container.decodeIfPresent(MemoryBoxAppearanceMode.self, forKey: .appearance) ?? .system
    }
}

struct ResolvedAppTheme: Equatable, Sendable {
    let style: MemoryBoxDesignStyle
    let colorMode: MemoryBoxColorMode
    let isDark: Bool
    let preferredColorScheme: ColorScheme?
    let sourceLabel: String

    let primaryRGB: RGBColor
    let secondaryRGB: RGBColor
    let deepRGB: RGBColor
    let softRGB: RGBColor
    let swatches: [RGBColor]

    let canvasRGB: RGBColor
    let sidebarRGB: RGBColor
    let cardRGB: RGBColor
    let inputRGB: RGBColor
    let borderRGB: RGBColor

    var accent: Color { primaryRGB.swiftUIColor }
    var secondaryAccent: Color { secondaryRGB.swiftUIColor }
    var deepTone: Color { deepRGB.swiftUIColor }
    var softTone: Color { softRGB.swiftUIColor }

    var onAccent: Color {
        primaryRGB.relativeLuminance > 0.62 ? Color(red: 0.11, green: 0.11, blue: 0.12) : .white
    }

    var canvasBackground: Color { canvasRGB.swiftUIColor }
    var sidebarBackground: Color { sidebarRGB.swiftUIColor }
    var cardBackground: Color { cardRGB.swiftUIColor }
    var inputBackground: Color { inputRGB.swiftUIColor }
    var border: Color { borderRGB.swiftUIColor }

    var polaroidPaper: Color {
        isDark
            ? RGBColor(hex: "#F2EDE4").swiftUIColor
            : RGBColor(hex: "#FAF7F2").swiftUIColor
    }

    var polaroidInk: Color {
        RGBColor(hex: "#2B2622").swiftUIColor
    }

    var subtleAccentFill: Color {
        accent.opacity(isDark ? 0.22 : 0.12)
    }

    var strongAccentFill: Color {
        accent.opacity(isDark ? 0.30 : 0.18)
    }

    var heroGradient: LinearGradient {
        LinearGradient(
            colors: [
                deepRGB.swiftUIColor.opacity(0.95),
                deepRGB.blended(with: primaryRGB, amount: 0.34).swiftUIColor.opacity(0.88),
                deepRGB.blended(with: secondaryRGB, amount: 0.22).swiftUIColor.opacity(0.92),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    func heroTitleFont(size: CGFloat = 28) -> Font {
        .system(size: size, weight: style == .editorial ? .bold : .semibold, design: style.headingDesign)
    }

    func dayTitleFont(size: CGFloat = 21) -> Font {
        .system(size: size, weight: style == .analog ? .bold : .semibold, design: style.headingDesign)
    }

    func sectionTitleFont(size: CGFloat = 15) -> Font {
        .system(size: size, weight: .semibold, design: style.headingDesign)
    }

    func metaFont(size: CGFloat = 12) -> Font {
        .system(size: size, weight: .medium, design: style.metaDesign)
    }

    static let fallback = ResolvedAppTheme.build(
        preferences: DesignPreferences(),
        extractedPalette: nil,
        systemColorScheme: .light
    )

    static func build(
        preferences: DesignPreferences,
        extractedPalette: ExtractedCoverPalette?,
        systemColorScheme: ColorScheme
    ) -> ResolvedAppTheme {
        let style = preferences.style

        let resolvedDark: Bool
        let preferredScheme: ColorScheme?
        if style.prefersDarkSurface && preferences.appearance == .system {
            resolvedDark = true
            preferredScheme = .dark
        } else {
            switch preferences.appearance {
            case .system:
                resolvedDark = (systemColorScheme == .dark)
                preferredScheme = nil
            case .light:
                resolvedDark = false
                preferredScheme = .light
            case .dark:
                resolvedDark = true
                preferredScheme = .dark
            }
        }

        let basePalette: ExtractedCoverPalette
        let sourceLabel: String

        switch preferences.colorMode {
        case .fromTripCover:
            if let extractedPalette {
                basePalette = extractedPalette
                sourceLabel = "Aus Reise-Titelbild"
            } else {
                basePalette = MemoryBoxColorPreset.terracotta.palette
                sourceLabel = "Aus Reise-Titelbild (Standard)"
            }
        case .preset:
            basePalette = preferences.preset.palette
            sourceLabel = preferences.preset.displayName
        case .custom:
            let custom = RGBColor(hex: preferences.customColorHex)
            let secondary = custom.hueShifted(by: 0.09).clampedHSB(minSat: 0.35, maxSat: 0.78, minBri: 0.48, maxBri: 0.85)
            let deep = custom.clampedHSB(minSat: 0.25, maxSat: 0.58, minBri: 0.14, maxBri: 0.24)
            let soft = custom.clampedHSB(minSat: 0.08, maxSat: 0.20, minBri: 0.90, maxBri: 0.96)
            basePalette = ExtractedCoverPalette(primary: custom, secondary: secondary, deep: deep, soft: soft)
            sourceLabel = "Eigene Farbe"
        }

        // Adapt accent luminance/saturation so buttons and labels stay crisp in both Light and Dark mode
        let tunedPrimary: RGBColor = resolvedDark
            ? basePalette.primary.clampedHSB(minSat: 0.42, maxSat: 0.82, minBri: 0.68, maxBri: 0.93)
            : basePalette.primary.clampedHSB(minSat: 0.48, maxSat: 0.86, minBri: 0.42, maxBri: 0.72)

        let tunedSecondary: RGBColor = resolvedDark
            ? basePalette.secondary.clampedHSB(minSat: 0.38, maxSat: 0.78, minBri: 0.64, maxBri: 0.90)
            : basePalette.secondary.clampedHSB(minSat: 0.42, maxSat: 0.80, minBri: 0.44, maxBri: 0.74)

        let tunedDeep = basePalette.deep.clampedHSB(minSat: 0.22, maxSat: 0.60, minBri: 0.13, maxBri: 0.26)
        let tunedSoft = basePalette.soft

        // Style-specific bespoke surfaces (breaking away from stock gray Apple chrome!)
        let canvasRGB: RGBColor
        let sidebarRGB: RGBColor
        let cardRGB: RGBColor
        let inputRGB: RGBColor
        let borderRGB: RGBColor

        switch style {
        case .editorial:
            if resolvedDark {
                let warmDarkBase = RGBColor(hex: "#151412")
                canvasRGB = warmDarkBase.blended(with: tunedDeep, amount: 0.28)
                sidebarRGB = RGBColor(hex: "#11100E").blended(with: tunedDeep, amount: 0.34)
                cardRGB = RGBColor(hex: "#1E1C19").blended(with: tunedDeep, amount: 0.24)
                inputRGB = RGBColor(hex: "#131210").blended(with: tunedDeep, amount: 0.18)
                borderRGB = RGBColor(hex: "#35312C").blended(with: tunedPrimary, amount: 0.18)
            } else {
                let paperBase = RGBColor(hex: "#F7F3EC")
                canvasRGB = paperBase.blended(with: tunedSoft, amount: 0.30)
                sidebarRGB = RGBColor(hex: "#EFE9DE").blended(with: tunedSoft, amount: 0.38)
                cardRGB = RGBColor(hex: "#FCF9F4").blended(with: tunedSoft, amount: 0.12)
                inputRGB = RGBColor(hex: "#F4EFE6").blended(with: tunedSoft, amount: 0.22)
                borderRGB = RGBColor(hex: "#DCD3C5").blended(with: tunedPrimary, amount: 0.14)
            }

        case .analog:
            if resolvedDark {
                let filmBase = RGBColor(hex: "#161513")
                canvasRGB = filmBase.blended(with: tunedDeep, amount: 0.20)
                sidebarRGB = RGBColor(hex: "#100F0E").blended(with: tunedDeep, amount: 0.25)
                cardRGB = RGBColor(hex: "#211F1C").blended(with: tunedDeep, amount: 0.18)
                inputRGB = RGBColor(hex: "#141311")
                borderRGB = RGBColor(hex: "#3E3933").blended(with: tunedSecondary, amount: 0.18)
            } else {
                let warmStock = RGBColor(hex: "#EFECE4")
                canvasRGB = warmStock.blended(with: tunedSoft, amount: 0.22)
                sidebarRGB = RGBColor(hex: "#E6E1D6").blended(with: tunedSoft, amount: 0.28)
                cardRGB = RGBColor(hex: "#F8F5EE")
                inputRGB = RGBColor(hex: "#EFEAE0")
                borderRGB = RGBColor(hex: "#CFC7B8").blended(with: tunedPrimary, amount: 0.12)
            }

        case .darkroom:
            if resolvedDark {
                let obsidian = RGBColor(hex: "#0D0E10")
                canvasRGB = obsidian.blended(with: tunedDeep, amount: 0.14)
                sidebarRGB = RGBColor(hex: "#090A0C").blended(with: tunedDeep, amount: 0.18)
                cardRGB = RGBColor(hex: "#15171A").blended(with: tunedDeep, amount: 0.16)
                inputRGB = RGBColor(hex: "#0E1012")
                borderRGB = RGBColor(hex: "#282C32").blended(with: tunedPrimary, amount: 0.18)
            } else {
                let studioSilver = RGBColor(hex: "#F1F2F4")
                canvasRGB = studioSilver.blended(with: tunedSoft, amount: 0.18)
                sidebarRGB = RGBColor(hex: "#E7E9ED").blended(with: tunedSoft, amount: 0.22)
                cardRGB = RGBColor(hex: "#FFFFFF")
                inputRGB = RGBColor(hex: "#F4F5F7")
                borderRGB = RGBColor(hex: "#D5D9E0").blended(with: tunedPrimary, amount: 0.12)
            }

        case .atelier:
            if resolvedDark {
                let nightStudio = RGBColor(hex: "#12151C")
                canvasRGB = nightStudio.blended(with: tunedDeep, amount: 0.42)
                sidebarRGB = RGBColor(hex: "#0E1117").blended(with: tunedDeep, amount: 0.48)
                cardRGB = RGBColor(hex: "#1B202B").blended(with: tunedDeep, amount: 0.36)
                inputRGB = RGBColor(hex: "#12161E").blended(with: tunedDeep, amount: 0.28)
                borderRGB = RGBColor(hex: "#323A4C").blended(with: tunedPrimary, amount: 0.26)
            } else {
                let cloudBase = RGBColor(hex: "#F5F7FA")
                canvasRGB = cloudBase.blended(with: tunedSoft, amount: 0.44)
                sidebarRGB = RGBColor(hex: "#ECEFF5").blended(with: tunedSoft, amount: 0.50)
                cardRGB = RGBColor(hex: "#FFFFFF").blended(with: tunedSoft, amount: 0.14)
                inputRGB = RGBColor(hex: "#F2F4F8").blended(with: tunedSoft, amount: 0.30)
                borderRGB = RGBColor(hex: "#D7DCE6").blended(with: tunedPrimary, amount: 0.22)
            }
        }

        return ResolvedAppTheme(
            style: style,
            colorMode: preferences.colorMode,
            isDark: resolvedDark,
            preferredColorScheme: preferredScheme,
            sourceLabel: sourceLabel,
            primaryRGB: tunedPrimary,
            secondaryRGB: tunedSecondary,
            deepRGB: tunedDeep,
            softRGB: tunedSoft,
            swatches: [tunedPrimary, tunedSecondary, tunedDeep, tunedSoft],
            canvasRGB: canvasRGB,
            sidebarRGB: sidebarRGB,
            cardRGB: cardRGB,
            inputRGB: inputRGB,
            borderRGB: borderRGB
        )
    }
}

private struct MemoryBoxThemeKey: EnvironmentKey {
    static let defaultValue: ResolvedAppTheme = .fallback
}

extension EnvironmentValues {
    var memoryBoxTheme: ResolvedAppTheme {
        get { self[MemoryBoxThemeKey.self] }
        set { self[MemoryBoxThemeKey.self] = newValue }
    }
}
