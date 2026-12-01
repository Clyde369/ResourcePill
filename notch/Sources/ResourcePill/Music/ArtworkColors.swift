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

    /// Lifts very dark colours so the glow stays visible.
    private static func bright(_ c: RGB) -> RGB {
        let high = max(c.r, c.g, c.b)
        guard high < 0.6 else { return c }
        if high < 0.05 { return RGB(r: 0.6, g: 0.6, b: 0.6) }
        let k = 0.6 / high
        return RGB(r: c.r * k, g: c.g * k, b: c.b * k)
    }
}
