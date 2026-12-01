import ImageIO
import SwiftUI

/// The main colours of a cover, for the glow. Pure and cheap enough to run on any thread.
enum ArtworkColors {
    struct RGB: Sendable, Equatable {
        var r: Double, g: Double, b: Double
        var color: Color { Color(red: r, green: g, blue: b) }
    }

    /// Up to three colours, most common first. Grey covers give one grey.
    static func dominant(in data: Data) -> [RGB] {
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 40] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return [] }
        let side = 24
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }

        var bins = [(weight: Double, r: Double, g: Double, b: Double)](repeating: (0, 0, 0, 0), count: 12)
        var sum = (r: 0.0, g: 0.0, b: 0.0)
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            sum = (sum.r + r, sum.g + g, sum.b + b)
            let high = max(r, g, b), spread = high - min(r, g, b)
            guard high > 0.2, spread / high > 0.25 else { continue }
            var hue = high == r ? (g - b) / spread : high == g ? 2 + (b - r) / spread : 4 + (r - g) / spread
            if hue < 0 { hue += 6 }
            let bin = min(11, Int(hue * 2)), weight = spread
            bins[bin] = (bins[bin].weight + weight, bins[bin].r + r * weight, bins[bin].g + g * weight, bins[bin].b + b * weight)
        }
        let total = bins.reduce(0) { $0 + $1.weight }
        let picked = bins.filter { $0.weight > 0 && $0.weight >= total * 0.08 }.sorted { $0.weight > $1.weight }.prefix(3)
            .map { bright(RGB(r: $0.r / $0.weight, g: $0.g / $0.weight, b: $0.b / $0.weight)) }
        if !picked.isEmpty { return picked }
        let n = Double(side * side)
        return [bright(RGB(r: sum.r / n, g: sum.g / n, b: sum.b / n))]
    }

    /// The colours a person would name when looking at the cover, up to five: white and black count too,
    /// and a small patch of a strong colour counts for more than its size. Around the colour wheel first,
    /// then white, grey and black, so that neighbours blend well.
    static func named(in data: Data) -> [RGB] {
        let side = 64
        let options = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 128] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { return [] }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return [] }
        // share: how much of the cover; the colour itself leans towards its purest pixels
        struct Bin { var share = 0.0, weight = 0.0, r = 0.0, g = 0.0, b = 0.0 }
        var hues = [Bin](repeating: Bin(), count: 12), white = Bin(), grey = Bin(), black = Bin()
        func add(_ bin: inout Bin, _ w: Double, _ r: Double, _ g: Double, _ b: Double) {
            bin.share += 1.0 / Double(side * side)
            bin.weight += w
            bin.r += r * w
            bin.g += g * w
            bin.b += b * w
        }
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let r = Double(pixels[i]) / 255, g = Double(pixels[i + 1]) / 255, b = Double(pixels[i + 2]) / 255
            let high = max(r, g, b), spread = high - min(r, g, b)
            if high < 0.2 { add(&black, 1, r, g, b) }
            else if spread / high < 0.28 { if high > 0.72 { add(&white, 1, r, g, b) } else { add(&grey, 1, r, g, b) } }
            else {
                var hue = high == r ? (g - b) / spread : high == g ? 2 + (b - r) / spread : 4 + (r - g) / spread
                if hue < 0 { hue += 6 }
                add(&hues[Int(hue * 2 + 0.5) % 12], spread * spread + 0.001, r, g, b) // red is one bin, not two halves
            }
        }
        func color(_ b: Bin) -> RGB { RGB(r: b.r / b.weight, g: b.g / b.weight, b: b.b / b.weight) }
        let strong = hues.indices.filter { hues[$0].share >= 0.02 }.sorted { hues[$0].weight > hues[$1].weight }
        // two neighbours on the wheel are one colour to the eye: keep the stronger
        var kept: [Int] = []
        for i in strong where kept.count < 4 && !kept.contains(where: { abs($0 - i) == 1 || abs($0 - i) == 11 }) { kept.append(i) }
        var out = kept.sorted().map { color(hues[$0]) }
        if white.share >= 0.07 { out.append(color(white)) }
        if grey.share >= (out.isEmpty ? 0.07 : 0.3) { out.append(color(grey)) }
        if black.share >= 0.10 { out.append(color(black)) }
        return Array(out.prefix(5))
    }

    /// Lifts very dark colours so the glow stays visible.
    private static func bright(_ c: RGB) -> RGB {
        let high = max(c.r, c.g, c.b)
        guard high < 0.6 else { return c }
        if high < 0.05 { return RGB(r: 0.6, g: 0.6, b: 0.6) }
        let k = 0.6 / high
        return RGB(r: c.r * k, g: c.g * k, b: c.b * k)
    }
}
