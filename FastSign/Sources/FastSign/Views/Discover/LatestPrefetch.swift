import Foundation

/// Loads a bounded batch of upcoming Latest icons into IconStore. Each chunk runs at most
/// LatestTimeline.maxPrefetchConcurrency tasks, so scrolling quickly never queues the whole catalogue.
@MainActor
enum LatestIconPrefetch {
    static func run(_ urls: [URL]) async {
        for chunk in LatestTimeline.prefetchChunks(urls) {
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: Void.self) { group in
                for url in chunk {
                    if IconStore.shared.cached(url) != nil { continue }
                    group.addTask { @MainActor in
                        _ = await IconStore.shared.image(url)
                    }
                }
            }
        }
    }
}
