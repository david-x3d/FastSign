#if DEBUG
import Observation
import SwiftUI

/// DEBUG lenses for background work. Nothing is signed or installed; files stay in Caches/Lens.
///   `-FSLens bg-download`  a real catalogue IPA through the background URLSession, with live progress
///   `-FSLens bg-sign`      KeepAlive with fake prepare and sign progress over about 60 s
///   `-FSLens bg-get`       both under KeepAlive: the real download, then fake signing
/// `-FSLensApp <bundle ID>` picks the app (default YouTube's Best Pick). `-FSLensNotify YES` asks for notification
/// permission at the start and posts the "ready" notification if the lens ends in the background (no system
/// prompt otherwise, so the lens is safe to run unattended).
@MainActor
@Observable
final class BackgroundLens {
    let name: String
    private(set) var app = ""
    private(set) var lines: [String] = []
    private(set) var download = ""
    private(set) var phase = "Starting"
    private(set) var started = Date()
    @ObservationIgnored private let keepAlive = KeepAlive()

    init(name: String) { self.name = name }

    func add(_ line: String) {
        let time = String(format: "%5.1f", Date().timeIntervalSince(started))
        lines.append("\(time) \(line)")
        if lines.count > 9 { lines.removeFirst(lines.count - 9) }
    }

    var keepAliveText: String {
        keepAlive.active ? "active" : "inactive"
    }

    static var appState: String {
        switch UIApplication.shared.applicationState {
        case .active: "active"
        case .inactive: "inactive"
        case .background: "background"
        @unknown default: "?"
        }
    }

    func run(model: AppModel) async {
        let defaults = UserDefaults.standard
        let wanted = defaults.string(forKey: "FSLensApp") ?? "com.google.ios.youtube"
        let notify = defaults.bool(forKey: "FSLensNotify")
        add("Session \(BackgroundDownloads.identifier)")
        var build: CatalogueBuild?
        for _ in 0..<200 {
            build = model.catalogue.picks.first { $0.bundleID.caseInsensitiveCompare(wanted) == .orderedSame }
                ?? model.catalogue.group(for: wanted)?.builds.first
            if build != nil { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        guard let build else { add("No catalogue build for \(wanted)"); return }
        let request = model.request(for: build)
        app = "\(request.title) \(request.version)"
        if notify { Notify.askOnce() }

        let hasDownload = name != "bg-sign"
        let useKeepAlive = name != "bg-download"
        if useKeepAlive {
            keepAlive.start()
            add("KeepAlive started")
        }
        defer { keepAlive.stop() }

        if hasDownload {
            guard case .remote(let url) = request.source else { add("Not a remote build"); return }
            let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("Lens", isDirectory: true)
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let dest = dir.appendingPathComponent("download.ipa")
            try? FileManager.default.removeItem(at: dest)
            phase = "Downloading"
            add("GET \(url.host ?? "?")")
            let throttle = Throttle(interval: 0.25)
            let startedAt = Date()
            let downloader = Downloader(destination: dest, title: request.title) { [weak self] got, total in
                guard throttle.ready() else { return }
                Task { @MainActor in
                    guard let self else { return }
                    let seconds = max(0.1, Date().timeIntervalSince(startedAt))
                    let rate = String(format: "%.1f MB/s", Double(got) / seconds / 1_000_000)
                    self.download = (total.map { Fmt.part(got, of: $0) } ?? Fmt.size(got)) + "  " + rate
                }
            }
            do {
                let file = try await downloader.run(url)
                let size = BackgroundDownloads.size(file)
                download = "\(Fmt.size(size)) in \(Fmt.seconds(Date().timeIntervalSince(startedAt)))"
                add("Downloaded \(Fmt.size(size))")
                if let expected = request.options.expectedSHA256 {
                    let actual = await Task.detached { InstallRun.sha256Hex(of: file) }.value
                    add(actual == expected ? "sha256 matches the feed" : "sha256 MISMATCH")
                } else {
                    add("No sha256 in the feed for this build")
                }
                try? FileManager.default.removeItem(at: file)
            } catch {
                add("Download failed: \(error.localizedDescription)")
                phase = "Failed"
                return
            }
        }

        if useKeepAlive {
            phase = "Preparing"
            try? await Task.sleep(for: .seconds(3))
            for step in 0...50 {
                phase = "Signing (fake) \(step * 2)%"
                try? await Task.sleep(for: .seconds(1))
            }
            phase = "Checking (fake)"
            try? await Task.sleep(for: .seconds(2))
        }
        phase = "Finished, nothing installed"
        add("Finished")
        if notify, UIApplication.shared.applicationState == .background {
            Notify.post("\(request.title) is ready to install", "Lens test: nothing will install.")
        }
    }
}

extension AppModel {
    func openBackgroundLens(_ name: String) async {
        showOnboarding = false
        let lens = BackgroundLens(name: name)
        backgroundLens = lens
        await lens.run(model: self)
    }
}

/// The lens's live readout, pinned under the status bar.
struct BackgroundLensPanel: View {
    let lens: BackgroundLens

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { _ in
            VStack(alignment: .leading, spacing: 3) {
                Text("Lens \(lens.name)  \(lens.app)").bold()
                Text("Phase: \(lens.phase)")
                if !lens.download.isEmpty { Text("Download: \(lens.download)") }
                Text("KeepAlive: \(lens.keepAliveText)")
                Text("App: \(BackgroundLens.appState)  iOS \(UIDevice.current.systemVersion)")
                Divider()
                ForEach(Array(lens.lines.enumerated()), id: \.offset) { _, line in
                    Text(line).foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11, design: .monospaced))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(10)
            .background(.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
            .foregroundStyle(.white)
            .padding(.horizontal, 8)
        }
    }
}
#endif
