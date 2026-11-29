// Rex's look, for trmrdev's window: Rex's own theme colours over glass,
// as Rex draws itself in its Glass style with "Tint with theme" on.
//
// The colours are read from Rex's preferences when the app starts, so
// changing Rex's theme changes trmrdev's too. Rex keeps imported themes in
// "Workspace.customThemes" (JSON) and names the dark one in
// "Workspace.darkThemeID". A built-in Rex theme is not stored there, and
// neither is anything when Rex has never run: then the colours are
// Catppuccin Mocha, the theme trmrdev's installer sets everywhere else.

import SwiftUI

struct RexTheme {
    /// The window's tint over the glass: the theme's background.
    let base: Color
    /// Primary text.
    let text: Color
    /// Secondary text: states, descriptions.
    let subtext: Color
    /// Selection, buttons, focus: the theme's blue.
    let accent: Color

    static let current = load() ?? mocha

    /// Catppuccin Mocha: base #1E1E2E, text #CDD6F4, subtext0 #A6ADC8,
    /// blue #89B4FA.
    static let mocha = RexTheme(
        base: Color(red: 0x1E / 255, green: 0x1E / 255, blue: 0x2E / 255),
        text: Color(red: 0xCD / 255, green: 0xD6 / 255, blue: 0xF4 / 255),
        subtext: Color(red: 0xA6 / 255, green: 0xAD / 255, blue: 0xC8 / 255),
        accent: Color(red: 0x89 / 255, green: 0xB4 / 255, blue: 0xFA / 255))

    /// Rex's dark theme from its preferences, or nil when it is not there.
    static func load() -> RexTheme? {
        guard let rex = UserDefaults(suiteName: "com.superlogical.rex"),
              let id = rex.string(forKey: "Workspace.darkThemeID"),
              let json = rex.data(forKey: "Workspace.customThemes")
                ?? rex.string(forKey: "Workspace.customThemes")?.data(using: .utf8),
              let themes = try? JSONSerialization.jsonObject(with: json) as? [[String: Any]],
              let theme = themes.first(where: { $0["id"] as? String == id }),
              let palette = theme["palette"] as? [String: Any],
              let background = color(palette["background"]),
              let foreground = color(palette["foreground"])
        else { return nil }
        // ANSI 4 is the theme's blue, ANSI 7 its secondary light text.
        let ansi = palette["ansi"] as? [Any] ?? []
        return RexTheme(
            base: background,
            text: foreground,
            subtext: ansi.count > 7 ? color(ansi[7]) ?? mocha.subtext : mocha.subtext,
            accent: ansi.count > 4 ? color(ansi[4]) ?? mocha.accent : mocha.accent)
    }

    private static func color(_ value: Any?) -> Color? {
        guard let c = value as? [String: Any],
              let r = c["red"] as? Double, let g = c["green"] as? Double,
              let b = c["blue"] as? Double else { return nil }
        return Color(.sRGB, red: r, green: g, blue: b, opacity: c["alpha"] as? Double ?? 1)
    }
}

extension View {
    /// Rex's glass: the window background is the system's glass material
    /// tinted with the theme's base, lists let it show through, and text,
    /// selection and buttons take the theme's colours. Always dark, as Rex's
    /// theme is.
    func rexTheme(_ theme: RexTheme = .current) -> some View {
        self
            .scrollContentBackground(.hidden)
            .foregroundStyle(theme.text)
            .tint(theme.accent)
            .preferredColorScheme(.dark)
            .containerBackground(for: .window) {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial)
                    theme.base.opacity(0.62)
                }
            }
    }
}
