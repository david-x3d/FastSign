import Foundation

/// What FastSign keeps on disk between Gets, and how it survives bad files. Foundation only, so tools/engine-linux
/// tests it.
///   B25: an imported IPA lives in Imports/<uuid>/ only while something can still use it (the inspector sheet, the
///        Get and its retries). Nothing refers to it after FastSign quits, so launch clears the folder and every new
///        import clears what's older than `importGrace`, except the one a Get is using.
///   D7:  copies into Imports run one at a time and retry the transient errors a file provider gives under load
///        (EAGAIN, EBUSY, EINTR), so two imports at once both land (Feather lost one: F#51, F#451).
///   E10: a settings or library file that no longer decodes is moved aside, never overwritten by the next save, and a
///        list keeps every record that still decodes. Signing never depends on either file.
enum LibraryStorage {
    static let importGrace: TimeInterval = 10 * 60

    // MARK: Imported IPAs

    /// Removes Imports/<uuid> folders. `olderThan` nil removes every one not in `keeping` (launch).
    @discardableResult
    static func pruneImports(_ dir: URL, keeping: Set<String> = [], olderThan age: TimeInterval? = nil,
                             now: Date = Date()) -> [String] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
        else { return [] }
        var removed: [String] = []
        for u in items where !keeping.contains(u.lastPathComponent) {
            if let age {
                let made = (try? u.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
                guard now.timeIntervalSince(made) > age else { continue }
            }
            if (try? fm.removeItem(at: u)) != nil { removed.append(u.lastPathComponent) }
        }
        return removed.sorted()
    }

    // MARK: Serial import queue

    private static let importQueue = DispatchQueue(label: "dev.fastsign.imports", qos: .userInitiated)

    /// POSIX errors worth another try: the provider was busy, not the file bad.
    static func isTransient(_ error: Error) -> Bool {
        var e: NSError? = error as NSError
        while let n = e {
            if n.domain == NSPOSIXErrorDomain, [EAGAIN, EBUSY, EINTR, ETXTBSY].contains(Int32(n.code)) { return true }
            e = n.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
    }

    /// Runs `copy` on the import queue, one at a time, with up to `attempts` tries on transient errors. A failed try
    /// removes whatever it left at `dest` before the next.
    static func copyIn(to dest: URL, attempts: Int = 3, backoff: TimeInterval = 0.25,
                       _ copy: @escaping @Sendable (URL) throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            importQueue.async {
                var last: Error?
                for attempt in 1...max(1, attempts) {
                    do {
                        try copy(dest)
                        c.resume()
                        return
                    } catch {
                        last = error
                        try? FileManager.default.removeItem(at: dest)
                        guard isTransient(error), attempt < attempts else { break }
                        Thread.sleep(forTimeInterval: backoff * Double(attempt))
                    }
                }
                c.resume(throwing: last ?? CocoaError(.fileWriteUnknown))
            }
        }
    }

    // MARK: Settings and records

    /// Every element of a JSON array that still decodes; `dropped` counts the rest. nil when it isn't an array.
    static func decodeList<T: Decodable>(_ type: T.Type, from data: Data) -> (items: [T], dropped: Int)? {
        guard let raw = (try? JSONSerialization.jsonObject(with: data)) as? [Any] else { return nil }
        let dec = JSONDecoder()
        var items: [T] = []
        for element in raw {
            guard let d = try? JSONSerialization.data(withJSONObject: element, options: [.fragmentsAllowed]),
                  let v = try? dec.decode(T.self, from: d) else { continue }
            items.append(v)
        }
        return (items, raw.count - items.count)
    }

    /// Sets a file that no longer decodes aside as "<name>.unreadable" (replacing an older one), so the next save
    /// can't destroy what was there. `keepOriginal` copies instead of moving (some records were still read).
    @discardableResult
    static func quarantine(_ url: URL, keepOriginal: Bool = false) -> URL? {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else { return nil }
        let aside = url.appendingPathExtension("unreadable")
        try? fm.removeItem(at: aside)
        let ok = keepOriginal ? (try? fm.copyItem(at: url, to: aside)) != nil : (try? fm.moveItem(at: url, to: aside)) != nil
        return ok ? aside : nil
    }
}
