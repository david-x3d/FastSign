// featherref OUT_DIR SAMPLE_FILE...
//
// Reads each source with Feather's own code, the way Feather does it. `run real` downloads that code, it's not in this
// repo.
//
// Writes OUT_DIR/<file>.feather. The first line is "ok <apps>" or "fail <reason>", then there's a download link for
// each app, or "-" if it doesn't have one.

import Foundation

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: featherref OUT_DIR FILE..."); exit(2) }
let out = URL(fileURLWithPath: args[1])
try? FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)

/// Where it went wrong, without what's in there: "apps[12].iconURL: missing".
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
