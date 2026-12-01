import AppKit
import SwiftUI

/// Every view takes its colours from the theme in the environment: `@Environment(\.theme)`.
struct Theme: Identifiable, Equatable {
    var id: String
    var name: String
    /// Real Liquid Glass behind the open notch; otherwise `base`.
    var glass = false
    var base: Color = .black
    var text: Color = .white
    var accent: Color
    var accents: [Color] // CPU, RAM, GPU, disk
    /// Glass only: the see-through kind, and a colour in the glass.
    var clear = false
    var tint: Color?
    /// Over `base`: nine colours of a slowly moving mesh, or two or more of a diagonal gradient.
    var mesh: [Color] = []
    var gradient: [Color] = []
    var light = false
    /// Takes its colours from the cover of the playing song.
    var cover = false

    static let all: [Theme] = [
        Theme(id: "onyx", name: "Onyx", accent: Color(hex: 0x3D9BFF), accents: vivid),
        Theme(id: "liquid", name: "Liquid Glass", glass: true, base: Color(hex: 0x15171C), accent: Color(hex: 0x5AB0FF), accents: vivid),
        Theme(id: "clear", name: "Clear Glass", glass: true, base: Color(hex: 0x15171C), accent: Color(hex: 0x7CC4FF), accents: vivid, clear: true),
        Theme(id: "tinted", name: "Tinted Glass", glass: true, base: Color(hex: 0x14122A), accent: Color(hex: 0x9B8CFF), accents: vivid, tint: Color(hex: 0x4B3BFF)),
        Theme(id: "aurora", name: "Aurora", base: Color(hex: 0x04100F), accent: Color(hex: 0x3FE0B0), accents: vivid, mesh: [
            0x03110F, 0x06231F, 0x0A1030, 0x0B4A43, 0x0E7A62, 0x22307E, 0x07332E, 0x2A2A86, 0x4A1C70,
        ].map { Color(hex: $0) }),
        Theme(id: "midnight", name: "Midnight", base: Color(hex: 0x0A0F24), accent: Color(hex: 0x7A9BFF), accents: vivid, gradient: [Color(hex: 0x0A0E22), Color(hex: 0x141C46), Color(hex: 0x1B2560)]),
        Theme(id: "sunset", name: "Sunset", base: Color(hex: 0x2A0E24), accent: Color(hex: 0xFFA662), accents: warm, gradient: [Color(hex: 0x270C26), Color(hex: 0x64203F), Color(hex: 0x9A3B32)]),
        Theme(id: "evergreen", name: "Evergreen", base: Color(hex: 0x07140E), accent: Color(hex: 0x8FD46A), accents: vivid, gradient: [Color(hex: 0x06130E), Color(hex: 0x0E2C1F), Color(hex: 0x1B4530)]),
        Theme(id: "frost", name: "Frost", base: Color(hex: 0xF3F6FB), text: Color(hex: 0x12161E), accent: Color(hex: 0x1F6FEB), accents: deep, gradient: [Color(hex: 0xFBFCFE), Color(hex: 0xE4ECF7)], light: true),
        Theme(id: "petal", name: "Petal", base: Color(hex: 0xFBF1EE), text: Color(hex: 0x2A1518), accent: Color(hex: 0xC2375B), accents: deep, gradient: [Color(hex: 0xFEF7F3), Color(hex: 0xF6DEE0)], light: true),
        Theme(id: "mono", name: "Mono", accent: .white, accents: [0xFFFFFF, 0xC9C9CE, 0x98989F, 0x74747B].map { Color(hex: $0) }),
        Theme(id: "cover", name: "Cover Colours", base: Color(hex: 0x0C0B10), accent: Color(hex: 0xFF7AA8), accents: vivid, mesh: cover([Color(hex: 0x6A2C5E), Color(hex: 0x27407A), Color(hex: 0x8A4A2E)]), cover: true),
    ]
    static func named(_ id: String?) -> Theme { all.first { $0.id == id } ?? all[0] }

    // neighbours stay apart for colour-blind eyes too
    private static let vivid = [0x4A93F5, 0x1FA971, 0xB06CFF, 0xD0861F].map { Color(hex: $0) }
    private static let deep = [0x1F6FEB, 0x0E8F5B, 0x8A3FD1, 0xC25E00].map { Color(hex: $0) }
    private static let warm = [0xFFB45E, 0xFF8FBA, 0xF2E06A, 0x5FC7F0].map { Color(hex: $0) } // on red

    /// A dark mesh out of a few colours.
    static func cover(_ c: [Color]) -> [Color] {
        guard !c.isEmpty else { return [] }
        func at(_ i: Int, _ d: Double) -> Color { c[i % c.count].mix(with: .black, by: d) }
        return [at(0, 0.82), at(1, 0.75), at(2, 0.8), at(0, 0.5), at(1, 0.4), at(0, 0.6), at(1, 0.62), at(0, 0.34), at(2, 0.5)]
    }

    /// With the user's accent and the song's colours filled in.
    func resolved(accent: Color?, coverColors: [Color]) -> Theme {
        var t = self
        if cover, !coverColors.isEmpty {
            t.mesh = Theme.cover(coverColors)
            t.accent = coverColors[0].readable
        }
        if let accent { t.accent = light ? accent.mix(with: .black, by: 0.15) : accent }
        return t
    }

    // What most views need, so that they look alike.
    var secondary: Color { text.opacity(glass ? 0.8 : light ? 0.68 : 0.64) }
    var card: Color { text.opacity(light ? 0.055 : 0.075) }
    var hairline: Color { text.opacity(0.09) }
    /// Text and symbols on top of `accent`.
    var onAccent: Color { accent.luminance > 0.25 ? Color(hex: 0x0A0A0C) : .white }
}

extension Color {
    init(hex: Int) {
        self.init(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    var rgb: (Double, Double, Double) {
        let c = NSColor(self).usingColorSpace(.sRGB) ?? .white
        return (c.redComponent, c.greenComponent, c.blueComponent)
    }
    /// WCAG relative luminance.
    var luminance: Double {
        func lin(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        let (r, g, b) = rgb
        return 0.2126 * lin(r) + 0.7152 * lin(g) + 0.0722 * lin(b)
    }
    /// Lightened until it can be read on a dark surface.
    var readable: Color {
        var c = self
        for _ in 0..<8 where c.luminance < 0.28 { c = c.mix(with: .white, by: 0.15) }
        return c
    }
    func contrast(_ other: Color) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }
}

private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme.all[0] }
private struct PlainKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    var theme: Theme {
        get { self[ThemeKey.self] }
        set { self[ThemeKey.self] = newValue }
    }
    /// Calm everything down: Reduce Motion, or "Reduce pizzazz" in the settings.
    var plainMotion: Bool {
        get { self[PlainKey.self] }
        set { self[PlainKey.self] = newValue }
    }
}
