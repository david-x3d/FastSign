import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// B25, D7, E10: LibraryStorage (Engine/LibraryStorage.swift).
private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    func with<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&v) }
}

/// Runs an async body to completion from the synchronous test runner.
private func block(_ body: @escaping @Sendable () async -> Void) {
    let done = DispatchSemaphore(value: 0)
    Task { await body(); done.signal() }
    done.wait()
}

func runStorageTests(_ t: TestRun, work: URL) throws {
    let fm = FileManager.default
    let root = work.appendingPathComponent("storage")
    try? fm.removeItem(at: root)
    try fm.createDirectory(at: root, withIntermediateDirectories: true)

    // MARK: B25: launch clears every import; later imports clear only old ones, never the one in use.
    do {
        let imports = root.appendingPathComponent("Imports")
        let old = Date().addingTimeInterval(-LibraryStorage.importGrace - 60)
        for (name, date) in [("old", old), ("inuse", old), ("fresh", Date())] {
            let d = imports.appendingPathComponent(name)
            try fm.createDirectory(at: d, withIntermediateDirectories: true)
            try Data("ipa".utf8).write(to: d.appendingPathComponent("a.ipa"))
            try fm.setAttributes([.modificationDate: date], ofItemAtPath: d.path)
        }
        let removed = LibraryStorage.pruneImports(imports, keeping: ["inuse"], olderThan: LibraryStorage.importGrace)
        let left = try fm.contentsOfDirectory(atPath: imports.path).sorted()
        t.check(removed == ["old"] && left == ["fresh", "inuse"], "B25: a new import clears old imports, keeps the one in use and fresh ones", "removed \(removed) left \(left)")
        let atLaunch = LibraryStorage.pruneImports(imports)
        let after = try fm.contentsOfDirectory(atPath: imports.path)
        t.check(atLaunch == ["fresh", "inuse"] && after.isEmpty, "B25: launch clears every import", "\(atLaunch)")
        t.check(LibraryStorage.pruneImports(root.appendingPathComponent("missing")).isEmpty, "B25: no Imports folder is fine")
    }

    // MARK: D7: two imports at once both land; the copies never overlap; a busy provider is retried.
    do {
        let dests = (0..<2).map { root.appendingPathComponent("d7-\($0).ipa") }
        let running = Box(0), overlap = Box(false), errors = Box<[String]>([])
        let src = Data(repeating: 7, count: 1 << 20)
        block {
            await withTaskGroup(of: Void.self) { g in
                for d in dests {
                    g.addTask {
                        do {
                            try await LibraryStorage.copyIn(to: d) { dest in
                                if running.with({ $0 += 1; return $0 }) > 1 { overlap.with { $0 = true } }
                                Thread.sleep(forTimeInterval: 0.05)
                                try src.write(to: dest)
                                running.with { $0 -= 1 }
                            }
                        } catch { errors.with { $0.append("\(error)") } }
                    }
                }
            }
        }
        let landed = dests.allSatisfy { (try? Data(contentsOf: $0)) == src }
        t.check(landed && errors.with { $0.isEmpty }, "D7: two simultaneous imports both land", "\(errors.with { $0 })")
        t.check(!overlap.with { $0 }, "D7: imports copy one at a time")

        let tries = Box(0)
        let busy = root.appendingPathComponent("d7-busy.ipa")
        let result = Box<String>("")
        block {
            do {
                try await LibraryStorage.copyIn(to: busy, backoff: 0.01) { dest in
                    let n = tries.with { $0 += 1; return $0 }
                    try Data("partial".utf8).write(to: dest)
                    if n < 3 {
                        throw NSError(domain: NSCocoaErrorDomain, code: 256,
                                      userInfo: [NSUnderlyingErrorKey: NSError(domain: NSPOSIXErrorDomain, code: Int(EAGAIN))])
                    }
                    try Data("whole".utf8).write(to: dest)
                }
                result.with { $0 = "ok" }
            } catch { result.with { $0 = "\(error)" } }
        }
        t.check(result.with { $0 } == "ok" && tries.with { $0 } == 3 && (try? String(contentsOf: busy, encoding: .utf8)) == "whole",
                "D7: EAGAIN (underlying) retried until it succeeds", "\(result.with { $0 }) after \(tries.with { $0 })")

        let hard = Box(0)
        let gone = root.appendingPathComponent("d7-hard.ipa")
        let hardResult = Box<String>("")
        block {
            do {
                try await LibraryStorage.copyIn(to: gone, backoff: 0.01) { dest in
                    hard.with { $0 += 1 }
                    try Data("partial".utf8).write(to: dest)
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EACCES))
                }
                hardResult.with { $0 = "ok" }
            } catch { hardResult.with { $0 = "failed" } }
        }
        t.check(hardResult.with { $0 } == "failed" && hard.with { $0 } == 1 && !fm.fileExists(atPath: gone.path),
                "D7: a real error fails at once and leaves nothing behind", "\(hardResult.with { $0 }) tries \(hard.with { $0 })")
    }

    // MARK: E10: one bad record drops alone; an unreadable file is set aside, never overwritten.
    struct Rec: Codable, Equatable { var id: String; var installedAt: Date; var size: Int64? }
    do {
        let good = [Rec(id: "a", installedAt: Date(timeIntervalSince1970: 1_700_000_000), size: 5),
                    Rec(id: "c", installedAt: Date(timeIntervalSince1970: 1_700_000_100), size: nil)]
        var raw = try JSONSerialization.jsonObject(with: JSONEncoder().encode(good)) as! [Any]
        raw.insert(["id": "b"], at: 1)   // a record from a FastSign that had no installedAt
        let data = try JSONSerialization.data(withJSONObject: raw)
        let r = LibraryStorage.decodeList(Rec.self, from: data)
        t.check(r?.items == good && r?.dropped == 1, "E10: a bad library record drops alone", "\(String(describing: r))")
        t.check(LibraryStorage.decodeList(Rec.self, from: Data("{\"not\":\"a list\"}".utf8)) == nil, "E10: not a list is nil")

        let file = root.appendingPathComponent("library.json")
        try data.write(to: file)
        let aside = LibraryStorage.quarantine(file, keepOriginal: true)
        t.check(aside?.lastPathComponent == "library.json.unreadable" && fm.fileExists(atPath: file.path)
                && (try? Data(contentsOf: aside!)) == data, "E10: partly read file copied aside, original kept")
        try Data("garbage".utf8).write(to: file)
        LibraryStorage.quarantine(file)
        t.check(!fm.fileExists(atPath: file.path) && (try? String(contentsOf: aside!, encoding: .utf8)) == "garbage",
                "E10: unreadable file moved aside (replacing the older one)")
        t.check(LibraryStorage.quarantine(file) == nil, "E10: nothing to set aside is fine")
    }
    try? fm.removeItem(at: root)
}

/// D6: a download shorter than its Content-Length is refused before unzipping.
func runDownloadCheckTests(_ t: TestRun) {
    let url = URL(string: "https://example.invalid/a.ipa")!
    func resp(_ headers: [String: String]) -> HTTPURLResponse { HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)! }
    t.check(DownloadCheck.problem(fileSize: 900, response: resp(["Content-Length": "1000"]))?.expected == 1000, "D6: short download refused")
    t.check(DownloadCheck.problem(fileSize: 1000, response: resp(["Content-Length": "1000"])) == nil, "D6: whole download passes")
    t.check(DownloadCheck.problem(fileSize: 900, response: resp([:])) == nil, "D6: no Content-Length, nothing to compare")
    t.check(DownloadCheck.problem(fileSize: 900, response: resp(["Content-Length": "1000", "Content-Encoding": "gzip"])) == nil,
            "D6: compressed transfer not compared")
    t.check(DownloadCheck.problem(fileSize: 900, response: nil) == nil, "D6: no response, nothing to compare")

    // E9: a finished download kept from before is reused only while the server still describes the same file.
    typealias V = DownloadCheck.Validators
    let then = Date(timeIntervalSince1970: 1_800_000_000)
    let saved = V(resp(["ETag": "\"abc\"", "Last-Modified": "Mon, 14 Dec 2026 10:00:00 GMT", "Content-Length": "1000"]), savedAt: then)
    t.check(saved.etag == "\"abc\"" && saved.length == 1000 && saved.comparable, "E9: validators read from the response")
    t.check(DownloadCheck.reuse(saved: saved, now: V(etag: "W/\"abc\""), at: then.addingTimeInterval(80_000)), "E9: same ETag (weak or strong) reused")
    t.check(!DownloadCheck.reuse(saved: saved, now: V(etag: "\"def\""), at: then), "E9: new ETag (latest.ipa moved on) not reused")
    let lm = V(lastModified: "Mon, 14 Dec 2026 10:00:00 GMT", length: 1000, savedAt: then)
    t.check(DownloadCheck.reuse(saved: lm, now: V(lastModified: "Mon, 14 Dec 2026 10:00:00 GMT", length: 1000), at: then), "E9: same Last-Modified and length reused")
    t.check(!DownloadCheck.reuse(saved: lm, now: V(lastModified: "Mon, 14 Dec 2026 10:00:00 GMT", length: 2000), at: then), "E9: same date, other length not reused")
    t.check(!DownloadCheck.reuse(saved: lm, now: V(lastModified: "Tue, 15 Dec 2026 10:00:00 GMT", length: 1000), at: then), "E9: newer Last-Modified not reused")
    t.check(DownloadCheck.reuse(saved: saved, now: nil, at: then), "E9: server unreachable: the copy is used")
    let bare = V(savedAt: then)
    t.check(DownloadCheck.reuse(saved: bare, now: V(), at: then.addingTimeInterval(600)) && !DownloadCheck.reuse(saved: bare, now: V(), at: then.addingTimeInterval(4000)),
            "E9: no validators: reused within the hour only")
}
