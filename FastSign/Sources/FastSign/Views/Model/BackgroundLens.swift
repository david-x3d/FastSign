#if DEBUG
import Observation
import SwiftUI

/// DEBUG lenses for background work. Nothing is signed or installed; files stay in Caches/Lens.
///   `-FSLens bg-download`  a real catalogue IPA through the background URLSession, with live progress
///   `-FSLens bg-sign`      a BGContinuedProcessingTask with fake prepare and sign progress over about 60 s
///   `-FSLens bg-get`       both under one continued task: the real download, then fake signing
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
    @ObservationIgnored private(set) var work: BackgroundWork?
    @ObservationIgnored private var stopped = false

    init(name: String) { self.name = name }

    func add(_ s: String) {
        let t = String(format: "%5.1f", Date().timeIntervalSince(started))
        lines.append("\(t) \(s)")
        if lines.count > 9 { lines.removeFirst(lines.count - 9) }
    }

    var continuedText: String {
        guard let work else { return "none (download only)" }
        let pct = Int((work.reportedFraction * 100).rounded())
        return work.isContinued ? "running, \(pct)% reported" : "not running, \(pct)% reported"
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
        let d = UserDefaults.standard
        let wanted = d.string(forKey: "FSLensApp") ?? "com.google.ios.youtube"
        let notify = d.bool(forKey: "FSLensNotify")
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
        if name != "bg-download" {
            let w = BackgroundWork(title: request.title, hasDownload: hasDownload) { [weak self] line in
                Task { @MainActor in self?.add(line) }
            }
            w.onExpire = { [weak self] in
                guard let self else { return }
                self.stopped = true
                self.phase = "Stopped by iOS"
            }
            work = w
            w.start()
        }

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
            let w = work
            let t0 = Date()
            let dl = Downloader(destination: dest, title: request.title) { [weak self] got, total in
                guard throttle.ready() else { return }
                let s = InstallStage.downloading(received: got, total: total)
                w?.update(s)
                Task { @MainActor in
                    guard let self else { return }
                    let secs = max(0.1, Date().timeIntervalSince(t0))
                    let rate = String(format: "%.1f MB/s", Double(got) / secs / 1_000_000)
                    self.download = (total.map { Fmt.part(got, of: $0) } ?? Fmt.size(got)) + "  " + rate
                }
            }
            do {
                let file = try await dl.run(url)
                let size = BackgroundDownloads.size(file)
                download = "\(Fmt.size(size)) in \(Fmt.seconds(Date().timeIntervalSince(t0)))"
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
                work?.end(success: false)
                return
            }
            if stopped { return }
        }

        if let w = work {
            phase = "Preparing"
            w.update(.preparing)
            try? await Task.sleep(for: .seconds(3))
            for i in 0...50 where !stopped {
                phase = "Signing (fake) \(i * 2)%"
                w.update(.signing(fraction: Double(i) / 50))
                try? await Task.sleep(for: .seconds(1))
            }
            if stopped { return }
            phase = "Checking (fake)"
            w.update(.verifying)
            try? await Task.sleep(for: .seconds(2))
            w.end(success: true)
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
                Text("Continued task: \(lens.continuedText)")
                Text("App: \(BackgroundLens.appState)  iOS \(UIDevice.current.systemVersion)")
                Divider()
                ForEach(Array(lens.lines.enumerated()), id: \.offset) { _, l in
                    Text(l).foregroundStyle(.secondary)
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
