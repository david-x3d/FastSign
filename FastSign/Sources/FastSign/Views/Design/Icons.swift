import SwiftUI
import UIKit

/// Loads and caches app icons, and the colours we derive from them (hero glow, Best Pick fields).
@MainActor
final class IconStore {
    static let shared = IconStore()

    private let images = NSCache<NSURL, UIImage>()
    private var palettes: [URL: IconPalette] = [:]
    private var inflight: [URL: Task<UIImage?, Never>] = [:]
    private let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.urlCache = URLCache(memoryCapacity: 16 << 20, diskCapacity: 200 << 20)
        config.requestCachePolicy = .returnCacheDataElseLoad
        config.timeoutIntervalForRequest = 20
        return URLSession(configuration: config)
    }()

    func cached(_ url: URL) -> UIImage? { images.object(forKey: url as NSURL) }

    // Icons that arrive as PNG data (library records, imported IPAs): decoded once, off the main thread.
    private let dataImages = NSCache<NSNumber, UIImage>()
    private var dataPalettes: [Int: IconPalette] = [:]

    func cached(data: Data) -> UIImage? { dataImages.object(forKey: NSNumber(value: data.hashValue)) }

    func image(data: Data) async -> UIImage? {
        let key = data.hashValue
        if let hit = dataImages.object(forKey: NSNumber(value: key)) { return hit }
        guard let image = await Task.detached(priority: .utility, operation: { IconStore.decode(data) }).value
        else { return nil }
        dataImages.setObject(image, forKey: NSNumber(value: key))
        return image
    }

    func palette(data: Data) async -> IconPalette? {
        let key = data.hashValue
        if let hit = dataPalettes[key] { return hit }
        guard let image = await image(data: data) else { return nil }
        let palette = IconPalette(image: image)
        dataPalettes[key] = palette
        return palette
    }

    func image(_ url: URL) async -> UIImage? {
        if let hit = images.object(forKey: url as NSURL) { return hit }
        if let task = inflight[url] { return await task.value }
        let session = self.session
        let task = Task<UIImage?, Never> {
            guard let (data, response) = try? await session.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode ?? 200 < 400 else { return nil }
            return await Task.detached(priority: .utility) { IconStore.decode(data) }.value
        }
        inflight[url] = task
        let image = await task.value
        inflight[url] = nil
        if let image { images.setObject(image, forKey: url as NSURL) }
        return image
    }

    func palette(_ url: URL) async -> IconPalette? {
        if let hit = palettes[url] { return hit }
        guard let image = await image(url) else { return nil }
        let palette = IconPalette(image: image)
        palettes[url] = palette
        return palette
    }

    /// Decode and downscale off the main thread (icons can be 2000px PNGs from random hosts).
    nonisolated static func decode(_ data: Data) -> UIImage? {
        guard let image = UIImage(data: data) else { return nil }
        let maxSide: CGFloat = 360
        let side = max(image.size.width, image.size.height)
        guard side > maxSide else { return image.preparingForDisplay() ?? image }
        return image.preparingThumbnail(of: CGSize(width: image.size.width * maxSide / side,
                                                   height: image.size.height * maxSide / side)) ?? image
    }
}

/// Colours taken from an icon: the dominant saturated hue (for glows) plus four corner tones (for mesh fields).
struct IconPalette: Hashable, Sendable {
    var dominant: RGB
    var corners: [RGB]          // top-left, top-right, bottom-left, bottom-right
    var hasTransparentCorners: Bool

    struct RGB: Hashable, Sendable {
        var r: Double, g: Double, b: Double
        var color: Color { Color(red: r, green: g, blue: b) }
        var saturation: Double {
            let mx = max(r, g, b), mn = min(r, g, b)
            return mx == 0 ? 0 : (mx - mn) / mx
        }
        var brightness: Double { max(r, g, b) }
        /// Pull a colour into a range that reads as a field on near-black without looking neon.
        func field(maxBrightness: Double = 0.78) -> RGB {
            let v = brightness
            guard v > maxBrightness, v > 0 else { return self }
            let k = maxBrightness / v
            return RGB(r: r * k, g: g * k, b: b * k)
        }
    }

    static let neutral = IconPalette(dominant: RGB(r: 0.35, g: 0.35, b: 0.37),
                                     corners: Array(repeating: RGB(r: 0.2, g: 0.2, b: 0.22), count: 4),
                                     hasTransparentCorners: false)

    var isSaturated: Bool { dominant.saturation > 0.35 && dominant.brightness > 0.3 }

    init(dominant: RGB, corners: [RGB], hasTransparentCorners: Bool) {
        self.dominant = dominant
        self.corners = corners
        self.hasTransparentCorners = hasTransparentCorners
    }

    init(image: UIImage) {
        let n = 24
        var pixels = [UInt8](repeating: 0, count: n * n * 4)
        guard let cg = image.cgImage,
              let ctx = CGContext(data: &pixels, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { self = .neutral; return }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))

        // Hue buckets weighted by saturation x value: picks YouTube red over its white plate.
        var buckets = Array(repeating: (w: 0.0, r: 0.0, g: 0.0, b: 0.0), count: 12)
        var avg = (r: 0.0, g: 0.0, b: 0.0, n: 0.0)
        var quad = Array(repeating: (r: 0.0, g: 0.0, b: 0.0, n: 0.0), count: 4)
        var transparentCorner = false
        for y in 0..<n {
            for x in 0..<n {
                let i = (y * n + x) * 4
                let a = Double(pixels[i + 3]) / 255
                if (x < 2 || x >= n - 2) && (y < 2 || y >= n - 2) && a < 0.5 { transparentCorner = true }
                guard a > 0.5 else { continue }
                let r = Double(pixels[i]) / 255 / a, g = Double(pixels[i + 1]) / 255 / a, b = Double(pixels[i + 2]) / 255 / a
                avg.r += r; avg.g += g; avg.b += b; avg.n += 1
                let q = (y < n / 2 ? 0 : 2) + (x < n / 2 ? 0 : 1)
                quad[q].r += r; quad[q].g += g; quad[q].b += b; quad[q].n += 1
                let mx = max(r, g, b), mn = min(r, g, b)
                let s = mx == 0 ? 0 : (mx - mn) / mx
                guard s > 0.25, mx > 0.2 else { continue }
                var h: Double
                if mx == r { h = (g - b) / (mx - mn) } else if mx == g { h = 2 + (b - r) / (mx - mn) } else { h = 4 + (r - g) / (mx - mn) }
                h = (h * 60).truncatingRemainder(dividingBy: 360); if h < 0 { h += 360 }
                let k = min(11, Int(h / 30))
                let w = s * mx
                buckets[k].w += w; buckets[k].r += r * w; buckets[k].g += g * w; buckets[k].b += b * w
            }
        }
        let mean = avg.n > 0 ? RGB(r: avg.r / avg.n, g: avg.g / avg.n, b: avg.b / avg.n) : IconPalette.neutral.dominant
        if let best = buckets.max(by: { $0.w < $1.w }), best.w > Double(n * n) * 0.04 {
            dominant = RGB(r: best.r / best.w, g: best.g / best.w, b: best.b / best.w)
        } else {
            dominant = mean
        }
        corners = quad.map { $0.n > 0 ? RGB(r: $0.r / $0.n, g: $0.g / $0.n, b: $0.b / $0.n) : mean }
        hasTransparentCorners = transparentCorner
    }
}

/// An app icon: continuous squircle, no stroke, no shadow.
struct AppIcon: View {
    let url: URL?
    var data: Data? = nil
    var size: CGFloat

    @State private var image: UIImage?
    @State private var plate = false

    var body: some View {
        ZStack {
            Squircle().fill(Theme.raised)
            if let image {
                if plate { Squircle().fill(.white) }
                Image(uiImage: image)
                    .resizable()
                    .interpolation(.high)
                    .aspectRatio(contentMode: plate ? .fit : .fill)
                    .padding(plate ? size * 0.1 : 0)
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Squircle())
        .accessibilityHidden(true)
        .task(id: url) { await load() }
        .onAppear {
            guard image == nil else { return }
            if let data { image = IconStore.shared.cached(data: data) }
            else if let url { image = IconStore.shared.cached(url) }
        }
    }

    private func load() async {
        if let data {
            guard let img = await IconStore.shared.image(data: data) else { return }
            let pal = await IconStore.shared.palette(data: data)
            image = img
            plate = pal?.hasTransparentCorners ?? false
            return
        }
        guard let url else { return }
        guard let img = await IconStore.shared.image(url) else { return }
        let pal = await IconStore.shared.palette(url)
        withAnimation(.easeOut(duration: 0.2)) {
            image = img
            plate = pal?.hasTransparentCorners ?? false
        }
    }
}

/// Watches an icon URL (or PNG data) and exposes its palette.
struct PaletteReader<Content: View>: View {
    let url: URL?
    var data: Data? = nil
    @ViewBuilder var content: (IconPalette?) -> Content
    @State private var palette: IconPalette?

    var body: some View {
        content(palette)
            .task(id: url) {
                if let data {
                    let p = await IconStore.shared.palette(data: data)
                    withAnimation(Theme.smooth) { palette = p }
                } else if let url {
                    let p = await IconStore.shared.palette(url)
                    withAnimation(Theme.smooth) { palette = p }
                }
            }
    }
}

/// The icon colour as a soft glow into the canvas: radial, no hard gradient seams, never neon.
/// Eased stops instead of a blur: a full-screen blur re-rasterises whenever the height animates.
struct IconGlow: View {
    let palette: IconPalette?
    var height: CGFloat = 520
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let c = (palette ?? .neutral).dominant.field(maxBrightness: scheme == .dark ? 0.62 : 0.9)
        ZStack(alignment: .top) {
            Theme.canvas
            let k = scheme == .dark ? 1.0 : 0.4
            RadialGradient(stops: [
                .init(color: c.color.opacity(0.85 * k), location: 0),
                .init(color: c.color.opacity(0.6 * k), location: 0.25),
                .init(color: c.color.opacity(0.3 * k), location: 0.55),
                .init(color: c.color.opacity(0.1 * k), location: 0.8),
                .init(color: .clear, location: 1),
            ], center: .init(x: 0.5, y: 0.05), startRadius: 0, endRadius: height)
                .frame(height: height * 1.4)
        }
        .ignoresSafeArea()
        .animation(Theme.smooth, value: palette)
    }
}

/// A Best Pick field: the icon's own colours as a mesh (18+) or gradient (17).
struct IconField: View {
    let palette: IconPalette?

    var body: some View {
        let p = palette ?? .neutral
        let d = p.dominant.field(maxBrightness: 0.82)
        let darker = RGB(d, scale: 0.55)
        let c = p.corners.map { blend($0, d, 0.65).field(maxBrightness: 0.82) }
        if #available(iOS 18, *) {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.55, 0.45], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: [
                c[0].color, d.color, c[1].color,
                d.color, d.color, c[1].color,
                c[2].color, darker.color, darker.color,
            ])
        } else {
            LinearGradient(colors: [d.color, darker.color], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private typealias RGB = IconPalette.RGB
    private func blend(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
        RGB(r: a.r * (1 - t) + b.r * t, g: a.g * (1 - t) + b.g * t, b: a.b * (1 - t) + b.b * t)
    }
}

private extension IconPalette.RGB {
    init(_ c: IconPalette.RGB, scale: Double) { self.init(r: c.r * scale, g: c.g * scale, b: c.b * scale) }
}
