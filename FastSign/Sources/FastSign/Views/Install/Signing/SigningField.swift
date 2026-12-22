import SwiftUI
import UIKit

/// The picture on the signing screen: the app as a field of points on the glass, lifted into its icon as it is signed.
/// Until the picture is ready, and on a device that can't draw it, the plain icon stands in.
struct SigningField: View {
    let url: URL?
    let data: Data?
    let palette: IconPalette?
    let scene: FieldScene
    let hashed: @Sendable () -> Double?
    @ViewState private var kit: FieldKit?
    @ViewState private var missing = false
    @ViewState private var art: FieldArt?

    /// Everything the sprites are made from.
    private struct Key: Hashable { var url: URL?, data: Data?, palette: IconPalette?, light: Bool, ready: Bool }

    var body: some View {
        ZStack(alignment: .top) {
            if let kit { FieldSurface(kit: kit, scene: scene, art: art, hashed: hashed) }
            if missing {
                let place = scene.next ?? scene.place
                AppIcon(url: url, data: data, size: place.side * 0.8)
                    .saturation(scene.failed ? 0 : 1)
                    .frame(maxWidth: .infinity)
                    .offset(y: place.y - place.side * 0.5)
            }
        }
        // From the top like the picture, or the plain icon would be centred, under Apple's prompt.
        .frame(maxHeight: .infinity, alignment: .top)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            #if DEBUG
            // `-FSNoPicture YES`: to time signing without it.
            if UserDefaults.standard.bool(forKey: "FSNoPicture") { missing = true; return }
            #endif
            kit = await FieldKit.shared.value
            missing = kit == nil
        }
        .task(id: Key(url: url, data: data, palette: palette, light: scene.light, ready: kit != nil)) { await make() }
    }

    private func make() async {
        guard let kit else { return }
        var source = FieldArt.Source()
        source.tint = scene.tint
        source.light = scene.light
        source.wantsPlate = palette?.wantsPlate ?? false
        source.preRounded = palette?.isPreRounded ?? false
        // What the app page has already loaded first, so there is something to see at once, then the icon at full size.
        let small = data.flatMap { IconStore.shared.cached(data: $0) } ?? url.flatMap { IconStore.shared.cached($0) }
        source.image = small?.cgImage
        if small != nil || url == nil && data == nil || art == nil { await bake(source, kit) }
        // The palette says how the icon is cut, and this runs again when it comes.
        guard palette != nil, let large = await IconStore.shared.large(url: url, data: data)?.cgImage, !Task.isCancelled,
              large.width > (small?.cgImage?.width ?? 0) else { return }
        source.image = large
        await bake(source, kit)
    }

    private func bake(_ source: FieldArt.Source, _ kit: FieldKit) async {
        let scale = min(3, UIScreen.main.scale), side = SigningMetrics.boardSide
        let made = await Task.detached(priority: .userInitiated) { () -> FieldArt? in
            let started = CACurrentMediaTime()
            let art = FieldArt(source, kit: kit, side: side, scale: scale)
            FieldLog.add(String(format: "picture ready in %.1f ms", (CACurrentMediaTime() - started) * 1000))
            return art
        }.value
        guard !Task.isCancelled, let made else { return }
        art = made
    }
}

private struct FieldSurface: UIViewRepresentable {
    let kit: FieldKit
    let scene: FieldScene
    let art: FieldArt?
    let hashed: @Sendable () -> Double?

    func makeUIView(context: Context) -> FieldView { FieldView(kit: kit, scene: scene, hashed: hashed) }
    func updateUIView(_ view: FieldView, context: Context) { view.show(scene, art) }
    static func dismantleUIView(_ view: FieldView, coordinator: ()) { view.stop() }
}

private final class FieldView: UIView {
    override class var layerClass: AnyClass { CAMetalLayer.self }
    private let renderer: FieldRenderer
    private var art: FieldArt?
    private var observers: [any NSObjectProtocol] = []

    init(kit: FieldKit, scene: FieldScene, hashed: @escaping @Sendable () -> Double?) {
        renderer = FieldRenderer(kit: kit, scene: scene, hashed: hashed)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        guard let layer = layer as? CAMetalLayer else { return }
        layer.device = kit.device
        layer.pixelFormat = .bgra8Unorm
        layer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        layer.isOpaque = false
        layer.framebufferOnly = true
        renderer.start(on: layer)
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: nil) { [renderer] _ in renderer.setAwake(false) })
        observers.append(center.addObserver(forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil) { [renderer] _ in renderer.setAwake(true) })
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    func show(_ scene: FieldScene, _ new: FieldArt?) {
        renderer.show(scene)
        if let new, new !== art { art = new; renderer.show(new) }
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        renderer.stop()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? UIScreen.main.scale
        layer.contentsScale = scale
        renderer.resize(bounds.size, scale: scale)
    }
}
