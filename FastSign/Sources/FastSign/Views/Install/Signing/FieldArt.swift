import Metal
import SwiftUI
import simd
import UIKit

/// What an app's picture is made of: the icon and its glass as sprites, exactly as the app page's IconStack builds them,
/// and the same icon as a field of points. Made once per install, away from the main thread.
final class FieldArt: @unchecked Sendable {
    /// Points along one side. A picture, not a count: nothing on the screen says how many there are.
    static let points = 72

    let icon, plate, plainPlate: any MTLTexture
    let cells, edge, rimLine, rimLengths: any MTLBuffer
    let cellCount, edgeCount, rimCount: Int
    /// The front edge's length for a side of 1.
    let rimLength: Float

    struct Source: Sendable {
        var image: CGImage?
        /// The icon needs a white plate, or came with its own rounded corners (AppIcon does the same).
        var wantsPlate = false, preRounded = false
        var tint = SIMD3<Float>(0.32, 0.32, 0.32)
        var light = false
    }

    init?(_ source: Source, kit: FieldKit, side: CGFloat, scale: CGFloat) {
        let k = side / 118
        let shape = Squircle().path(in: CGRect(x: -side / 2, y: -side / 2, width: side, height: side)).cgPath

        // The icon on its own, flat.
        let flatSide = Int((side * scale).rounded())
        guard let flat = Self.context(flatSide, flatSide) else { return nil }
        flat.scaleBy(x: scale, y: scale)
        flat.translateBy(x: side / 2, y: side / 2)
        flat.addPath(shape)
        flat.clip()
        flat.setFillColor(CGColor(srgbRed: 44 / 255, green: 44 / 255, blue: 46 / 255, alpha: 1))
        flat.fill(CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
        if let image = source.image {
            if source.wantsPlate {
                flat.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
                flat.fill(CGRect(x: -side / 2, y: -side / 2, width: side, height: side))
            }
            let room = source.wantsPlate ? side * 0.8 : side * (source.preRounded ? 1.07 : 1)
            let w = CGFloat(image.width), h = CGFloat(image.height)
            let fit = source.wantsPlate ? min(room / w, room / h) : max(room / w, room / h)
            Self.draw(image, in: CGRect(x: -w * fit / 2, y: -h * fit / 2, width: w * fit, height: h * fit), on: flat)
        }
        guard let face = flat.makeImage() else { return nil }

        // The tile: the face, its thickness in the colours of its own edge, and then the light on it.
        let box = CGSize(width: side * 1.7, height: side * 1.2)
        let width = Int((box.width * scale).rounded()), height = Int((box.height * scale).rounded())
        guard let tile = Self.context(width, height) else { return nil }
        let square = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
        func onPlane(_ c: CGContext, _ dy: CGFloat, _ body: () -> Void) {
            c.saveGState()
            c.scaleBy(x: scale, y: scale)
            c.translateBy(x: box.width / 2, y: box.height / 2 + dy)
            c.concatenate(IconStack.plane)
            body()
            c.restoreGState()
        }
        onPlane(tile, 0) { Self.draw(face, in: square, on: tile) }
        Self.thicken(tile, by: Int((9 * k * scale).rounded()))
        onPlane(tile, 0) {
            tile.saveGState()
            tile.addPath(shape)
            tile.clip()
            Self.gradient(tile, [(0, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.22)), (1, CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0))],
                          from: CGPoint(x: -side / 2, y: -side / 2), to: .zero)
            tile.restoreGState()
            tile.addPath(shape)
            tile.setStrokeColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.5))
            tile.setLineWidth(1)
            tile.strokePath()
        }

        func glass(_ t: SIMD3<Float>) -> CGContext? {
            guard let c = Self.context(width, height) else { return nil }
            func colour(_ v: SIMD3<Float>, _ a: CGFloat) -> CGColor { CGColor(srgbRed: CGFloat(v.x), green: CGFloat(v.y), blue: CGFloat(v.z), alpha: a) }
            func lift(_ a: Float) -> SIMD3<Float> { t + (SIMD3(repeating: 1) - t) * a }
            func deep(_ a: Float) -> SIMD3<Float> { t * (1 - a) }
            func rim(_ alpha: CGFloat, _ line: CGFloat) {
                c.saveGState()
                c.addPath(shape)
                c.setLineWidth(line)
                c.replacePathWithStrokedPath()
                c.clip()
                Self.gradient(c, [(0, colour(lift(0.6), alpha)), (0.35, colour(t, alpha)), (0.7, colour(lift(0.75), alpha)), (1, colour(t, 0.6 * alpha))],
                              from: CGPoint(x: -side / 2, y: 0), to: CGPoint(x: side / 2, y: 0))
                c.restoreGState()
            }
            // The sprite's middle is half way between the two, 1.5 k below the glass's own.
            onPlane(c, 1.5 * k) {
                c.saveGState()
                c.addPath(shape)
                c.clip()
                Self.gradient(c, [(0, colour(t, 0.95)), (0.5, colour(deep(0.45), 0.9)), (1, colour(t, 0.85))],
                              from: CGPoint(x: -side / 2, y: -side / 2), to: CGPoint(x: side / 2, y: side / 2))
                c.restoreGState()
                rim(0.9, 0.8)
            }
            onPlane(c, -1.5 * k) {
                c.addPath(shape)
                c.setFillColor(colour(deep(0.8), source.light ? 0.8 : 0.74))
                c.fillPath()
                rim(1, 1.2)
            }
            return c
        }
        guard let tinted = glass(source.tint), let plain = glass(SIMD3(repeating: 0.505)),
              let icon = Self.texture(tile, kit), let plate = Self.texture(tinted, kit), let plainPlate = Self.texture(plain, kit) else { return nil }
        self.icon = icon
        self.plate = plate
        self.plainPlate = plainPlate

        // The points: the icon again, one colour each, in the order they turn up.
        let n = Self.points
        guard let small = Self.context(n, n) else { return nil }
        small.interpolationQuality = .high
        Self.draw(face, in: CGRect(x: 0, y: 0, width: n, height: n), on: small)
        guard let pixels = small.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let row = small.bytesPerRow
        var seed: UInt64 = 7
        func random() -> Double { seed = seed &* 16807 % 2_147_483_647; return Double(seed) / 2_147_483_647 }
        var found: [(cell: FieldCell, key: Double, i: Int, j: Int)] = []
        for j in 0..<n {
            for i in 0..<n {
                let x = (CGFloat(i) + 0.5) / CGFloat(n), y = (CGFloat(j) + 0.5) / CGFloat(n)
                guard shape.contains(CGPoint(x: (x - 0.5) * side, y: (y - 0.5) * side)) else { continue }
                let p = pixels + j * row + i * 4
                let alpha = max(1, Double(p[3]))
                func part(_ at: Int) -> Double { let v = min(255, Double(p[at]) * 255 / alpha); return v >= 246 ? 255 : v }
                let c = [part(2), part(1), part(0)]
                // Dark icons get lighter points, or they'd sink into the glass.
                let dull = 0.38 * (1 - (c.max() ?? 0) / 255)
                func pack(_ v: [Double]) -> UInt32 { UInt32(v[0]) | UInt32(v[1]) << 8 | UInt32(v[2]) << 16 | 255 << 24 }
                let cell = FieldCell(at: .init(Float(x), Float(y), 0, 0), top: pack(c), loose: pack(c.map { $0 + (255 - $0) * dull }))
                found.append((cell, Double(j) + Double(x) + random() * 1.6, i, j))
            }
        }
        for (turn, at) in found.indices.sorted(by: { found[$0].key < found[$1].key }).enumerated() {
            found[at].cell.at.z = Float(turn) / Float(found.count)
        }
        let has = Set(found.map { $0.j * n + $0.i })
        let edges = found.filter { $0.i == 0 || !has.contains($0.j * n + $0.i - 1) || !has.contains(($0.j + 1) * n + $0.i) }
        func buffer<T: BitwiseCopyable>(_ values: [T]) -> (any MTLBuffer)? {
            values.withUnsafeBytes { raw in
                raw.baseAddress.flatMap { kit.device.makeBuffer(bytes: $0, length: raw.count, options: .storageModeShared) }
            }
        }
        guard let cells = buffer(found.map(\.cell)), let edge = buffer(edges.map(\.cell)) else { return nil }
        self.cells = cells
        self.edge = edge
        cellCount = found.count
        edgeCount = edges.count

        // The glass's front edge on the screen, left to right, with a little to spare for the round ends.
        var line: [SIMD4<Float>] = [], lengths: [Float] = []
        let front = Self.frontEdge(of: Squircle().path(in: CGRect(x: -0.5, y: -0.5, width: 1, height: 1)).cgPath)
        guard front.count > 8 else { return nil }
        var along: Float = 0
        for (i, p) in front.enumerated() {
            let a = front[max(0, i - 1)], b = front[min(front.count - 1, i + 1)]
            let way = simd_normalize(b - a)
            if i > 0 { along += simd_distance(front[i - 1], p) }
            line.append(.init(p.x, p.y, -way.y, way.x))
            lengths.append(along)
        }
        rimLength = along
        let spare: Float = 0.02
        let head = line[0], tail = line[line.count - 1]
        line.insert(.init(head.x - head.w * spare, head.y + head.z * spare, head.z, head.w), at: 0)
        lengths.insert(-spare, at: 0)
        line.append(.init(tail.x + tail.w * spare, tail.y - tail.z * spare, tail.z, tail.w))
        lengths.append(along + spare)
        guard let rimLine = buffer(line), let rimLengths = buffer(lengths) else { return nil }
        self.rimLine = rimLine
        self.rimLengths = rimLengths
        rimCount = line.count
    }

    /// `path` on the tilted plane, from its leftmost point along the bottom to its rightmost.
    private static func frontEdge(of path: CGPath) -> [SIMD2<Float>] {
        var points: [CGPoint] = []
        var last = CGPoint.zero
        path.applyWithBlock { element in
            let e = element.pointee, p = e.points
            switch e.type {
            case .moveToPoint: last = p[0]; points.append(last)
            case .addLineToPoint:
                for i in 1...8 { let t = CGFloat(i) / 8; points.append(CGPoint(x: last.x + (p[0].x - last.x) * t, y: last.y + (p[0].y - last.y) * t)) }
                last = p[0]
            case .addCurveToPoint:
                for i in 1...12 {
                    let t = CGFloat(i) / 12, s = 1 - t
                    let a = s * s * s, b = 3 * s * s * t, c = 3 * s * t * t, d = t * t * t
                    points.append(CGPoint(x: a * last.x + b * p[0].x + c * p[1].x + d * p[2].x, y: a * last.y + b * p[0].y + c * p[1].y + d * p[2].y))
                }
                last = p[2]
            default: break
            }
        }
        var out: [SIMD2<Float>] = []
        for p in points.map({ $0.applying(IconStack.plane) }) {
            let v = SIMD2<Float>(Float(p.x), Float(p.y))
            if let before = out.last, simd_distance(before, v) < 0.0005 { continue }
            out.append(v)
        }
        if out.count > 1, simd_distance(out[0], out[out.count - 1]) < 0.0005 { out.removeLast() }
        guard out.count > 8, let left = out.indices.min(by: { out[$0].x < out[$1].x }), let right = out.indices.max(by: { out[$0].x < out[$1].x }) else { return [] }
        func walk(_ by: Int) -> [SIMD2<Float>] {
            var list = [out[left]], i = left
            while i != right { i = (i + by + out.count) % out.count; list.append(out[i]) }
            return list
        }
        // Of the two ways round, the lower one on the screen.
        let one = walk(1), other = walk(-1)
        return (one.map(\.y).max() ?? 0) > (other.map(\.y).max() ?? 0) ? one : other
    }

    // MARK: Drawing

    /// Pulls the face's lower edge `depth` pixels down, darker the further it goes: what is behind an edge is the edge
    /// again, straight below it.
    private static func thicken(_ c: CGContext, by depth: Int) {
        guard let data = c.data?.assumingMemoryBound(to: UInt32.self) else { return }
        let row = c.bytesPerRow / 4, height = c.height
        // 26 % darker at the top to 44 % at the bottom, towards (8, 10, 12).
        let shades = (0...depth + 1).map { i -> UInt32 in UInt32((1 - 0.26 - 0.18 * Double(i) / Double(depth)) * 256) }
        let width = c.width
        withUnsafeTemporaryAllocation(of: (edge: UInt32, rim: UInt32, since: Int).self, capacity: width) { above in
            above.initialize(repeating: (0, 0, depth + 2))
            for y in 0..<height {
                let line = data + y * row
                for x in 0..<width {
                    let here = line[x], alpha = here >> 24
                    if alpha >= 254 { above[x] = (here, 0, 0); continue }
                    guard above[x].since <= depth else { continue }
                    above[x].since += 1
                    let (edge, _, since) = above[x]
                    if since == 1 { above[x].rim = alpha }
                    let f = shades[min(since, depth)], dark = 256 - f
                    let cover = since <= depth ? 255 : above[x].rim
                    func part(_ shift: UInt32, _ base: UInt32) -> UInt32 {
                        let wall = ((edge >> shift & 255) * f + base * dark) >> 8
                        return min(255, (here >> shift & 255) + wall * cover / 255 * (255 - alpha) / 255)
                    }
                    line[x] = part(0, 12) | part(8, 10) << 8 | part(16, 8) << 16 | min(255, alpha + cover * (255 - alpha) / 255) << 24
                }
            }
        }
    }

    /// Top left origin, BGRA.
    private static func context(_ width: Int, _ height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let c = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        c.interpolationQuality = .high
        c.translateBy(x: 0, y: CGFloat(height))
        c.scaleBy(x: 1, y: -1)
        return c
    }

    /// The context is upside down for paths, so images are turned back.
    private static func draw(_ image: CGImage, in rect: CGRect, on c: CGContext) {
        c.saveGState()
        c.translateBy(x: rect.minX, y: rect.maxY)
        c.scaleBy(x: 1, y: -1)
        c.draw(image, in: CGRect(origin: .zero, size: rect.size))
        c.restoreGState()
    }

    private static func gradient(_ c: CGContext, _ stops: [(CGFloat, CGColor)], from: CGPoint, to: CGPoint) {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let g = CGGradient(colorsSpace: space, colors: stops.map(\.1) as CFArray, locations: stops.map(\.0)) else { return }
        c.drawLinearGradient(g, start: from, end: to, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
    }

    private static func texture(_ c: CGContext, _ kit: FieldKit) -> (any MTLTexture)? {
        guard let data = c.data else { return nil }
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: c.width, height: c.height, mipmapped: true)
        d.usage = .shaderRead
        guard let texture = kit.device.makeTexture(descriptor: d) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, c.width, c.height), mipmapLevel: 0, withBytes: data, bytesPerRow: c.bytesPerRow)
        guard let buffer = kit.queue.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() else { return nil }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        buffer.commit()
        return texture
    }
}
