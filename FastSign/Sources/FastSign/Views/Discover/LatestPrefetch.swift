import Foundation

/// Loads the next few icons before you get to them. Only a few at a time, or scrolling fast would load thousands.
@MainActor
enum LatestIconPrefetch {
    static func run(_ urls: [URL]) async {
        for chunk in LatestTimeline.prefetchChunks(urls) {
            guard !Task.isCancelled else { return }
            let missing = chunk.filter { IconStore.shared.cached($0) == nil }
            guard !missing.isEmpty else { continue }
            await fetchChunk(missing)
        }
    }

    nonisolated private static func fetchChunk(_ urls: [URL]) async {
        await withTaskGroup(of: Void.self) { group in
            for url in urls {
                group.addTask {
                    _ = await IconStore.shared.image(url)
                }
            }
        }
    }
}
