import Metal
import QuartzCore
import SwiftUI
import UIKit

/// What the picture should show. The renderer moves towards it in its own time.
struct FieldScene: Equatable, Sendable {
    /// The icon's side and the height of the glass it lies on, in points.
    struct Place: Equatable, Sendable { var side: Double, y: Double }
    enum Wave: Equatable, Sendable {
        /// Nothing is being signed yet.
        case resting
        /// Burrow is at work: the wave stands where its hashing is.
        case burrow
        /// The classic signer is. It says which step it is on, not how far through, so the wave stands at `from` and
        /// moves on towards `to` ever more slowly, at a pace the app's size suggests.
        case classic(from: Double, to: Double, seconds: Double)
        case over
    }

    var place = Place(side: 284, y: 392)
    /// Where the picture goes once the wave is over, or at once when `hurry` (Apple's prompt is about to cover it).
    var next: Place?
    var hurry = false
    var filled = 0.0
    var wave = Wave.resting
    /// When the wave may set off: once the page has slid into place, or it would be over before anyone could see it. Only
    /// the picture waits. Signing and Apple's prompt don't.
    var opens = 0.0
    /// Signed before the page opened, so there is no wave to show.
    var missed = false
    /// iOS's own progress; nil before and after.
    var installed: Double?
    var landed = false
    var failed = false
    var light = false
    var tint = SIMD3<Float>(0.32, 0.32, 0.32)
    /// Reduce Motion: the points turn into the icon where they are.
    var still = false
    /// A frozen lens: this much of the wave and nothing moves.
    var frozen: Double?
}

struct FieldUniforms {
    var view = SIMD4<Float>(), place = SIMD4<Float>(), wave = SIMD4<Float>(), fill = SIMD4<Float>()
    var tint = SIMD4<Float>(), rim = SIMD4<Float>(), show = SIMD4<Float>()
}

struct FieldCell {
    var at = SIMD4<Float>(), top: UInt32 = 0, loose: UInt32 = 0, pad0: UInt32 = 0, pad1: UInt32 = 0
}

/// The device and the compiled shader, made once.
final class FieldKit: @unchecked Sendable {
    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let cell, wall, pool, plate, icon, rim: any MTLRenderPipelineState
    static let samples = 4

    /// nil when this device can't do it, which leaves the screen with the plain icon.
    static let shared = Task.detached(priority: .userInitiated) { () -> FieldKit? in
        let started = CACurrentMediaTime()
        let kit = FieldKit()
        FieldLog.add(String(format: "shader ready in %.1f ms", (CACurrentMediaTime() - started) * 1000))
        return kit
    }

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? device.makeLibrary(source: FieldShader.source, options: nil) else { return nil }
        func pipeline(_ vertex: String, _ fragment: String) throws -> any MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.rasterSampleCount = Self.samples
            let c = d.colorAttachments[0]!
            c.pixelFormat = .bgra8Unorm
            c.isBlendingEnabled = true
            c.sourceRGBBlendFactor = .one
            c.sourceAlphaBlendFactor = .one
            c.destinationRGBBlendFactor = .oneMinusSourceAlpha
            c.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return try device.makeRenderPipelineState(descriptor: d)
        }
        do {
            cell = try pipeline("cellVertex", "flatFragment")
            wall = try pipeline("wallVertex", "flatFragment")
            pool = try pipeline("quadVertex", "poolFragment")
            plate = try pipeline("quadVertex", "plateFragment")
            icon = try pipeline("quadVertex", "iconFragment")
            rim = try pipeline("rimVertex", "rimFragment")
        } catch { return nil }
        self.device = device
        self.queue = queue
    }
}

/// Draws the picture on a thread of its own, so nothing SwiftUI does can make it stutter. It sleeps whenever nothing moves.
final class FieldRenderer: NSObject, @unchecked Sendable {
    private let kit: FieldKit
    private var layer: CAMetalLayer?              // set once, before the thread starts
    /// The share of the app Burrow has hashed.
    private let hashed: @Sendable () -> Double?

    private let lock = NSLock()
    private var scene: FieldScene                 // under the lock
    private var art: FieldArt?                    // under the lock
    private var viewSize = CGSize.zero, scale = 3.0       // under the lock
    private var awake = true, stopped = false     // under the lock
    private var runLoop: CFRunLoop?               // under the lock

    // The render thread's own from here on.
    private var link: CADisplayLink?
    private var multisample: (any MTLTexture)?
    private var last = 0.0, clock = 0.0
    private var place = Spring2(), filled = 0.0
    private var wave = 0.0, speed = 0.0, swell = 0.0, solid = 0.0
    private var drain = 0.0, rim = 0.0, rimShown = 0.0
    private var started = false, hopped = false
    private var step = FieldScene.Wave.resting, inStep = 0.0
    #if DEBUG
    private let frames = FrameTimes()
    #endif

    init(kit: FieldKit, scene: FieldScene, hashed: @escaping @Sendable () -> Double?) {
        self.kit = kit
        self.scene = scene
        self.hashed = hashed
        super.init()
    }

    func start(on layer: CAMetalLayer) {
        self.layer = layer
        let thread = Thread { [weak self] in
            guard self?.begin() == true else { return }
            // The display link keeps the run loop going, and `stop` ends it.
            while true {
                let going = autoreleasepool { CFRunLoopRunInMode(.defaultMode, 3600, false) }
                if going == .stopped || going == .finished { break }
            }
        }
        thread.name = "signing picture"
        thread.qualityOfService = .userInteractive
        thread.start()
    }

    private func begin() -> Bool {
        let link = CADisplayLink(target: self, selector: #selector(frame))
        self.link = link
        link.add(to: .current, forMode: .default)
        // A paused link alone may not count as something to wait for, and the thread would end.
        RunLoop.current.add(NSMachPort(), forMode: .default)
        let ended = lock.withLock { runLoop = CFRunLoopGetCurrent(); return stopped }
        if ended { link.invalidate() }
        return !ended
    }

    // MARK: From the main thread

    func show(_ new: FieldScene) {
        let changed = lock.withLock { defer { scene = new }; return scene != new }
        if changed { wake() }
    }

    func show(_ new: FieldArt) {
        lock.withLock { art = new }
        wake()
    }

    func resize(_ size: CGSize, scale: Double) {
        lock.withLock { viewSize = size; self.scale = scale }
        wake()
    }

    /// Nothing may be drawn while FastSign is in the background.
    func setAwake(_ on: Bool) {
        lock.withLock { awake = on }
        on ? wake() : perform { $0.link?.isPaused = true }
    }

    func stop() {
        lock.withLock { stopped = true }
        perform { me in
            me.link?.invalidate()
            me.link = nil
            CFRunLoopStop(CFRunLoopGetCurrent())
        }
    }

    private func wake() {
        perform { me in if me.lock.withLock({ me.awake }) { me.link?.isPaused = false } }
    }

    private func perform(_ work: @escaping @Sendable (FieldRenderer) -> Void) {
        guard let loop = lock.withLock({ runLoop }) else { return }
        CFRunLoopPerformBlock(loop, CFRunLoopMode.defaultMode.rawValue) { [self] in work(self) }
        CFRunLoopWakeUp(loop)
    }

    // MARK: A frame

    @objc private func frame(_ link: CADisplayLink) {
        let (scene, size, scale, art, awake) = lock.withLock { (self.scene, viewSize, self.scale, self.art, self.awake) }
        guard awake, size.width > 1, size.height > 1, let art else { link.isPaused = true; return }
        let now = link.targetTimestamp
        // After a sleep the clock starts again where it stopped.
        let step = last == 0 || now - last > 0.1 ? 1.0 / 120 : now - last
        last = now
        clock += step
        let moving = advance(scene, by: step, landed: now >= scene.opens)
        draw(scene, art, size: size, scale: scale)
        // The slow fill doesn't need every refresh; the wave does.
        let quick = wave > 0 && wave < 1 || place.moving || drain > 0 && drain < 1
        let range = quick ? CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120) : CAFrameRateRange(minimum: 30, maximum: 60, preferred: 60)
        if link.preferredFrameRateRange != range { link.preferredFrameRateRange = range }
        if !moving {
            link.isPaused = true
            last = 0
        }
    }

    /// Moves everything one step towards the scene. False once it's all there.
    private func advance(_ scene: FieldScene, by dt: Double, landed: Bool) -> Bool {
        let first = !started
        started = true
        let whole = scene.wave == .over
        inStep = scene.wave == step ? inStep + dt : 0
        step = scene.wave

        // Reduce Motion, and lenses: straight there.
        if let at = scene.frozen {
            wave = at; speed = 0
            solid = scene.still ? (at >= 1 ? 1 : 0) : 1
            filled = scene.filled; drain = scene.failed ? 1 : 0
            rim = scene.installed ?? 0; rimShown = scene.installed == nil ? 0 : 1
            place.set(scene.next ?? scene.place)
            if case .classic = scene.wave { swell = 1; return true }
            swell = 0
            return false
        }

        let full = scene.wave == .resting ? scene.filled : 1
        filled = first ? full : filled + (full - filled) * (1 - exp(-dt / (scene.wave == .resting ? 0.14 : 0.03)))
        if abs(full - filled) < 0.0004 { filled = full }

        if first, whole, scene.missed { wave = 1; solid = 1 }
        var lapping = 0.0
        if scene.still {
            wave = whole ? 1 : 0
            solid = min(1, max(0, solid + (whole ? dt : -dt) / 0.22))
        } else {
            solid = 1
            let wanted: Double
            switch scene.wave {
            case _ where !landed && !scene.missed: wanted = 0
            case .resting: wanted = -wave / 0.18
            case .burrow:
                // Hashing is most of the work; the last of it is known only when it's over.
                let there = (hashed() ?? 0) * 0.92
                wanted = min(1 / 0.36, max(0, (there - wave) / 0.07))
                if speed < 0.12, wave > 0.02 { lapping = 1 }
            case .classic(let from, let to, let seconds):
                let share = from + (to - from) * 0.85 * (1 - exp(-inStep / max(0.3, seconds)))
                wanted = min(0.6, max(-1.3, (share - wave) / 0.7))
                lapping = 1
            case .over: wanted = 1 / 0.4
            }
            speed += (wanted - speed) * (1 - exp(-dt / (whole ? 0.02 : 0.05)))
            wave = min(1, max(0, wave + speed * dt))
            if wave == 0 || wave == 1 { speed = 0 }
        }
        swell += (lapping - swell) * (1 - exp(-dt / 0.35))
        if swell < 0.002 { swell = 0 }

        // It rises as the last of the wave goes through, sooner if the prompt is.
        let off = scene.next != nil && (scene.hurry || scene.still || whole && wave > 0.72)
        let goal = off ? scene.next! : scene.place
        if first || scene.still { place.set(goal) } else { place.move(to: goal, by: dt) }
        if scene.landed, !hopped, !first, !scene.still { hopped = true; place.hop() }

        drain = min(1, max(0, drain + (scene.failed ? dt : -dt) / 0.4))
        if first, scene.failed { drain = 1 }
        if let share = scene.installed {
            rim = first ? share : rim + (max(share, rim) - rim) * (1 - exp(-dt / 0.2))
            if abs(share - rim) < 0.001 { rim = share }
            rimShown = min(1, rimShown + dt / 0.3)
        } else {
            if scene.landed { rim += (1 - rim) * (1 - exp(-dt / 0.06)) }
            rimShown = max(0, rimShown - dt / 0.45)
        }

        let settled = filled == full
            && (scene.still ? solid == (whole ? 1 : 0) : whole ? wave == 1 : scene.wave == .resting && wave == 0)
            && !place.moving && drain == (scene.failed ? 1 : 0) && swell == 0
            && (scene.installed.map { rim == max($0, rim) && rimShown == 1 } ?? (rimShown == 0))
        return !settled
    }

    private func draw(_ scene: FieldScene, _ art: FieldArt, size: CGSize, scale: Double) {
        guard let layer else { return }
        let pixels = CGSize(width: (size.width * scale).rounded(), height: (size.height * scale).rounded())
        if layer.drawableSize != pixels { layer.drawableSize = pixels }
        guard let drawable = layer.nextDrawable() else { return }
        let target = drawable.texture
        if multisample?.width != target.width || multisample?.height != target.height {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: target.width, height: target.height, mipmapped: false)
            d.textureType = .type2DMultisample
            d.sampleCount = FieldKit.samples
            d.usage = .renderTarget
            d.storageMode = .memoryless
            multisample = kit.device.makeTexture(descriptor: d)
        }

        let front = wave * 1.3, points = Double(FieldArt.points)
        let cut = (min(1, max(0, front - 0.3)) * points).rounded() / points
        let band = 0.035
        var u = FieldUniforms()
        u.view = .init(Float(size.width), Float(size.height), Float(scale), Float(clock.truncatingRemainder(dividingBy: 1000)))
        u.place = .init(Float(size.width / 2), Float(place.y), Float(place.side), Float(points))
        u.wave = .init(Float(front), Float(cut), Float(swell * (wave > 0 ? 1 : 0)), Float(drain))
        u.fill = .init(Float(filled * (1 + band)), Float(band), scene.light ? 1 : 0, 0)
        u.tint = .init(scene.tint, 1)
        u.rim = .init(Float(rim), Float(rimShown), art.rimLength, scene.failed ? Float(drain) : 0)
        u.show = .init(Float(solid), Float(scene.still ? 1 - solid : 1), 0, 0)

        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = multisample
        pass.colorAttachments[0].resolveTexture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .multisampleResolve
        pass.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        guard let buffer = kit.queue.makeCommandBuffer(), let e = buffer.makeRenderCommandEncoder(descriptor: pass) else { return }
        let length = MemoryLayout<FieldUniforms>.stride
        e.setVertexBytes(&u, length: length, index: 0)
        e.setFragmentBytes(&u, length: length, index: 0)
        func quad(_ kind: UInt32, _ state: any MTLRenderPipelineState) {
            var kind = kind
            e.setRenderPipelineState(state)
            e.setVertexBytes(&kind, length: 4, index: 1)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        quad(0, kit.pool)
        e.setFragmentTexture(art.plate, index: 0)
        e.setFragmentTexture(art.plainPlate, index: 1)
        quad(1, kit.plate)
        if rimShown > 0 {
            e.setRenderPipelineState(kit.rim)
            e.setVertexBuffer(art.rimLine, offset: 0, index: 1)
            e.setVertexBuffer(art.rimLengths, offset: 0, index: 2)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: art.rimCount * 2)
        }
        let loose = scene.still ? solid < 1 : cut < 1
        if loose, !scene.still, front > 0 {
            e.setRenderPipelineState(kit.wall)
            e.setVertexBuffer(art.edge, offset: 0, index: 1)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: art.edgeCount * 10)
        }
        if scene.still ? solid > 0 : cut > 0 {
            e.setFragmentTexture(art.icon, index: 0)
            quad(2, kit.icon)
        }
        if loose {
            e.setRenderPipelineState(kit.cell)
            e.setVertexBuffer(art.cells, offset: 0, index: 1)
            e.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: art.cellCount)
        }
        e.endEncoding()
        #if DEBUG
        frames.watch(drawable, buffer, wave: wave, moving: place.moving)
        #endif
        buffer.present(drawable)
        buffer.commit()
    }
}

/// The icon's size and height on the screen, on one spring, so a new goal is taken up at the speed it has.
private struct Spring2 {
    private(set) var side = 284.0, y = 392.0
    private var vSide = 0.0, vY = 0.0
    private(set) var moving = false

    mutating func set(_ p: FieldScene.Place) { side = p.side; y = p.y; vSide = 0; vY = 0; moving = false }

    mutating func hop() { vY -= 70; vSide += 60; moving = true }

    mutating func move(to p: FieldScene.Place, by dt: Double) {
        let w = 2 * Double.pi / 0.5, damping = 0.8, steps = 4, h = dt / Double(steps)
        for _ in 0..<steps {
            vSide += (w * w * (p.side - side) - 2 * damping * w * vSide) * h
            side += vSide * h
            vY += (w * w * (p.y - y) - 2 * damping * w * vY) * h
            y += vY * h
        }
        moving = abs(p.side - side) > 0.02 || abs(p.y - y) > 0.02 || abs(vSide) > 0.5 || abs(vY) > 0.5
        if !moving { set(p) }
    }
}

/// Timings for the DEBUG readout. Release builds keep nothing.
enum FieldLog {
    #if DEBUG
    private static let lock = NSLock()
    nonisolated(unsafe) private static var lines: [String] = []
    static func add(_ line: String) {
        lock.withLock {
            lines.append(line)
            guard let folder = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
            try? lines.joined(separator: "\n").write(to: folder.appendingPathComponent("signing-frames.txt"), atomically: true, encoding: .utf8)
        }
    }
    static var text: String { lock.withLock { lines.suffix(6).joined(separator: "\n") } }
    #else
    static func add(_ line: @autoclosure () -> String) {}
    #endif
}

#if DEBUG
/// When each frame of the wave and the rise really reached the screen.
private final class FrameTimes: @unchecked Sendable {
    private let lock = NSLock()
    private var shown: [(at: Double, wave: Double)] = [], gpu: [Double] = []
    private var running = false

    func watch(_ drawable: any CAMetalDrawable, _ buffer: any MTLCommandBuffer, wave: Double, moving: Bool) {
        let busy = wave > 0 && wave < 1 || moving
        if busy {
            drawable.addPresentedHandler { [self] d in lock.withLock { if d.presentedTime > 0 { shown.append((d.presentedTime, wave)) } } }
            buffer.addCompletedHandler { [self] b in lock.withLock { gpu.append(b.gpuEndTime - b.gpuStartTime) } }
        } else if running {
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.3) { [self] in report() }
        }
        running = busy
    }

    private func report() {
        let (shown, gpu) = lock.withLock { defer { self.shown = []; self.gpu = [] }; return (self.shown.sorted { $0.at < $1.at }, self.gpu) }
        guard shown.count > 3 else { return }
        let gaps = zip(shown.dropFirst(), shown).map { ($0.at - $1.at) * 1000 }
        let span = shown.last!.at - shown.first!.at
        let wave = shown.filter { $0.wave > 0 && $0.wave < 1 }
        FieldLog.add(String(format: "%d frames in %.3f s (%.1f fps), wave %.3f s, longest gap %.1f ms, gaps over 9 ms: %d, GPU mean %.2f ms, worst %.2f ms",
                            shown.count, span, Double(gaps.count) / span, (wave.last?.at ?? 0) - (wave.first?.at ?? 0), gaps.max() ?? 0,
                            gaps.filter { $0 > 9 }.count, gpu.reduce(0, +) / Double(max(1, gpu.count)) * 1000, (gpu.max() ?? 0) * 1000))
    }
}
#endif
