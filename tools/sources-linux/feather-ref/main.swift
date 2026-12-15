// featherref OUT_DIR SAMPLE_FILE...
//   Decodes each sample with Feather's own AltSourceKit model (ASRepository.swift at a pinned commit, fetched by
//   tools/sources-linux/run real, never committed) exactly as Feather does: JSONDecoder().decode(ASRepository.self).
//   Writes OUT_DIR/<file>.feather: line 1 is "ok <apps>" or "fail <reason>", then one line per app Feather lists:
//   its download link (versions.first, else the top-level downloadURL; "-" when it has none). Prints counts only.

import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: featherref OUT_DIR FILE..."); exit(2) }
let out = URL(fileURLWithPath: args[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

/// Where a decode failed, by keys and indexes only (never values): "apps[12].iconURL: missing".
func describe(_ error: Error) -> String {
    func path(_ p: [CodingKey]) -> String {
        p.map { $0.intValue.map { "[\($0)]" } ?? ".\($0.stringValue)" }.joined().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    }
    switch error {
    case DecodingError.keyNotFound(let k, let c): return "\(path(c.codingPath + [k])): missing"
    case DecodingError.typeMismatch(_, let c): return "\(path(c.codingPath)): wrong type"
    case DecodingError.valueNotFound(_, let c): return "\(path(c.codingPath)): null"
    case DecodingError.dataCorrupted(let c): return c.codingPath.isEmpty ? "not JSON" : "\(path(c.codingPath)): unreadable value"
    default: return (error as NSError).localizedDescription
    }
}

for file in args.dropFirst(2) {
    let name = URL(fileURLWithPath: file).lastPathComponent
    var lines: [String]
    guard let data = FileManager.default.contents(atPath: file) else { continue }
    do {
        let repo = try JSONDecoder().decode(ASRepository.self, from: data)
        lines = ["ok \(repo.apps.count)"] + repo.apps.map { $0.currentDownloadUrl?.absoluteString ?? "-" }
        print("  feather \(name): \(repo.apps.count) apps")
    } catch {
        lines = ["fail \(describe(error))"]
        print("  feather \(name): fails, \(describe(error))")
    }
    try? lines.joined(separator: "\n").write(to: out.appendingPathComponent(name + ".feather"), atomically: true, encoding: .utf8)
}
