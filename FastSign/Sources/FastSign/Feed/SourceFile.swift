// A source's file, read a part at a time. Some are hundreds of MB, so the file stays on disk (mapped, which iOS doesn't
// count as FastSign's memory): SourceScan finds the apps in it, SourceParse decodes them a few at a time, and SourceWords
// goes back for an app's description when a page shows it.
// Pure Foundation, no UIKit, so tools/sources-linux runs it on Linux.

import Foundation

/// The bytes of a source. They stay readable for as long as something holds this, also after its file is replaced or
/// deleted (a new file is always moved into place, never written over the old one).
final class SourceFile: @unchecked Sendable {   // immutable
    let data: Data
    /// Deleted with the last holder: a download that hasn't been kept yet.
    private let temporary: URL?

    init(_ data: Data) {
        self.data = data
        temporary = nil
    }

    /// nil when there's no such file.
    init?(at url: URL, temporary: Bool = false) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.data = data
        self.temporary = temporary ? url : nil
    }

    deinit { if let temporary { try? FileManager.default.removeItem(at: temporary) } }

    /// Where the file is, while it's still a download.
    var download: URL? { temporary }
    var count: Int { data.count }

    /// The same bytes, looked at a part at a time.
    func isSame(as other: SourceFile) -> Bool {
        guard count == other.count else { return false }
        return data.withUnsafeBytes { a in
            other.data.withUnsafeBytes { b in
                stride(from: 0, to: a.count, by: 1 << 20).allSatisfy {
                    memcmp(a.baseAddress! + $0, b.baseAddress! + $0, Swift.min(1 << 20, a.count - $0)) == 0
                }
            }
        }
    }

    /// Bytes `range` of the file, inside `[` and `]`.
    func list(_ range: Range<Int>) -> Data {
        var out = Data(capacity: range.count + 2)
        out.append(UInt8(ascii: "["))
        out.append(data[data.startIndex + range.lowerBound ..< data.startIndex + range.upperBound])
        out.append(UInt8(ascii: "]"))
        return out
    }
}

/// What a source says about one of its apps, left in the source's file until something shows it: the descriptions are
/// most of a big source, and cleaning them is most of the work of reading it.
struct SourceWords: Hashable, Sendable {
    let file: SourceFile
    /// The app's object in the file.
    let start: Int
    let length: Int
    let hasAbout: Bool
    let hasNote: Bool

    var about: String? { hasAbout ? read().about : nil }
    var note: String? { hasNote ? read().note : nil }

    static func == (a: SourceWords, b: SourceWords) -> Bool { a.file === b.file && a.start == b.start }
    func hash(into hasher: inout Hasher) { hasher.combine(ObjectIdentifier(file)); hasher.combine(start) }

    private final class Read {
        let about: String?, note: String?
        init(_ words: (about: String?, note: String?)) { (about, note) = words }
    }
    private final class Key: NSObject {
        let words: SourceWords
        init(_ words: SourceWords) { self.words = words }
        override var hash: Int { words.hashValue }
        override func isEqual(_ object: Any?) -> Bool { (object as? Key)?.words == words }
    }
    /// The last few read: a page asks again each time it redraws.
    nonisolated(unsafe) private static let recent: NSCache<Key, Read> = {
        let cache = NSCache<Key, Read>()
        cache.countLimit = 32
        return cache
    }()

    private func read() -> Read {
        let key = Key(self)
        if let known = Self.recent.object(forKey: key) { return known }
        let app = (try? JSONDecoder().decode([LossyApp].self, from: file.list(start..<start + length)))?.first?.app
        let words = Read(app.map(SourceParse.words) ?? (nil, nil))
        Self.recent.setObject(words, forKey: key)
        return words
    }
}

/// An app, or nil when what's there isn't one. Never fails, so one bad app doesn't take the rest of its batch with it.
struct LossyApp: Decodable, Sendable {
    var app: RawApp?
    init(from decoder: Decoder) throws { app = try? RawApp(from: decoder) }
}

/// Where things are in a source: its own few fields, and each app. Only follows strings and brackets, so it goes through
/// hundreds of MB a second; whether an app makes sense is JSONDecoder's business.
struct SourceScan {
    /// The root's fields other than `apps`, as they're written: key and value.
    var fields: [(key: String, value: Range<Int>)] = []
    /// Each element of `apps`; nil when there's no such list.
    var apps: [Range<Int>]?

    /// nil when the bytes aren't one JSON object (cut short, say, or a web page).
    init?(_ bytes: UnsafeRawBufferPointer, wanted: Set<String>) {
        guard let base = bytes.baseAddress else { return nil }
        let end = bytes.count
        var i = bytes.starts(with: [0xEF, 0xBB, 0xBF]) ? 3 : 0

        func at(_ i: Int) -> UInt8 { base.load(fromByteOffset: i, as: UInt8.self) }
        func skipSpace() {
            while i < end, case let byte = at(i), byte == 0x20 || byte == 0x0A || byte == 0x0D || byte == 0x09 { i += 1 }
        }
        /// From an opening quote to just past the closing one.
        func skipString() -> Bool {
            var from = i + 1
            while from < end, let found = memchr(base + from, 0x22, end - from) {
                let quote = base.distance(to: UnsafeRawPointer(found))
                var slashes = 0
                while quote - slashes - 1 > i, at(quote - slashes - 1) == 0x5C { slashes += 1 }
                if slashes % 2 == 0 {
                    i = quote + 1
                    return true
                }
                from = quote + 1
            }
            return false
        }
        func skipValue() -> Bool {
            guard i < end else { return false }
            switch at(i) {
            case UInt8(ascii: "\""): return skipString()
            case UInt8(ascii: "{"), UInt8(ascii: "["):
                var depth = 0
                while i < end {
                    switch at(i) {
                    case UInt8(ascii: "\""):
                        guard skipString() else { return false }
                        continue
                    case UInt8(ascii: "{"), UInt8(ascii: "["): depth += 1
                    case UInt8(ascii: "}"), UInt8(ascii: "]"):
                        depth -= 1
                        if depth == 0 {
                            i += 1
                            return true
                        }
                    default: break
                    }
                    i += 1
                }
                return false
            default:
                let start = i
                while i < end, case let byte = at(i), byte > 0x20, byte != UInt8(ascii: ","), byte != UInt8(ascii: "]"),
                      byte != UInt8(ascii: "}") { i += 1 }
                return i > start
            }
        }
        /// Past a comma to the next item (a comma after the last one is let off), or past the closing bracket.
        func more(until close: UInt8) -> Bool? {
            skipSpace()
            guard i < end else { return nil }
            if at(i) == UInt8(ascii: ",") {
                i += 1
                skipSpace()
                guard i < end else { return nil }
            } else if at(i) != close { return nil }
            guard at(i) == close else { return true }
            i += 1
            return false
        }

        skipSpace()
        guard i < end, at(i) == UInt8(ascii: "{") else { return nil }
        i += 1
        skipSpace()
        guard i < end else { return nil }
        var going = at(i) != UInt8(ascii: "}")
        if !going { i += 1 }
        while going {
            guard i < end, at(i) == UInt8(ascii: "\"") else { return nil }
            let keyStart = i
            guard skipString() else { return nil }
            let key = Self.text(UnsafeRawBufferPointer(rebasing: bytes[keyStart..<i]))
            skipSpace()
            guard i < end, at(i) == UInt8(ascii: ":") else { return nil }
            i += 1
            skipSpace()
            guard i < end else { return nil }
            if key == "apps", apps == nil, at(i) == UInt8(ascii: "[") {
                var found: [Range<Int>] = []
                i += 1
                skipSpace()
                guard i < end else { return nil }
                var inside = at(i) != UInt8(ascii: "]")
                if !inside { i += 1 }
                while inside {
                    let start = i
                    guard skipValue() else { return nil }
                    found.append(start..<i)
                    guard let next = more(until: UInt8(ascii: "]")) else { return nil }
                    inside = next
                }
                apps = found
            } else {
                let start = i
                guard skipValue() else { return nil }
                if wanted.contains(key) { fields.append((key, start..<i)) }
            }
            guard let next = more(until: UInt8(ascii: "}")) else { return nil }
            going = next
        }
        skipSpace()
        guard i == end else { return nil }
    }

    /// A key, quotes and all, as text.
    private static func text(_ quoted: UnsafeRawBufferPointer) -> String {
        let inner = quoted.dropFirst().dropLast()
        guard inner.contains(0x5C) else { return String(decoding: inner, as: UTF8.self) }
        let list = Data("[".utf8) + Data(quoted) + Data("]".utf8)
        return (try? JSONDecoder().decode([String].self, from: list))?.first ?? ""
    }
}

/// `work` for every index on all cores, in no particular order. Returns when all are done.
func inParallel(_ count: Int, _ work: @Sendable (Int) -> Void) {
    guard count > 1 else { return (0..<count).forEach(work) }
    DispatchQueue.concurrentPerform(iterations: count) { index in
        #if canImport(ObjectiveC)
        autoreleasepool { work(index) }
        #else
        work(index)
        #endif
    }
}

extension Array {
    /// The same as `sorted`, on all cores.
    func parallelSorted(by inOrder: @Sendable (Element, Element) -> Bool) -> [Element] where Element: Sendable {
        guard count > 2_000 else { return sorted(by: inOrder) }
        let part = count / 8 + 1
        let parts: [ArraySlice<Element>] = stride(from: 0, to: count, by: part).map { self[$0..<Swift.min($0 + part, count)] }
        var runs: [[Element]] = parts.parallelMap { $0.sorted(by: inOrder) }
        while runs.count > 1 {
            var pairs: [(first: [Element], second: [Element])] = []
            for i in stride(from: 0, to: runs.count, by: 2) { pairs.append((runs[i], i + 1 < runs.count ? runs[i + 1] : [])) }
            runs = pairs.parallelMap { pair -> [Element] in
                let (a, b) = pair
                var out: [Element] = []
                out.reserveCapacity(a.count + b.count)
                var i = 0, j = 0
                while i < a.count, j < b.count {
                    // The earlier run wins a tie, as in `sorted`.
                    if inOrder(b[j], a[i]) { out.append(b[j]); j += 1 } else { out.append(a[i]); i += 1 }
                }
                out.append(contentsOf: a[i...])
                out.append(contentsOf: b[j...])
                return out
            }
        }
        return runs[0]
    }

    /// The same as `map`, on all cores.
    func parallelMap<T: Sendable>(_ transform: @Sendable (Element) -> T) -> [T] where Element: Sendable {
        guard count > 1 else { return map(transform) }
        return [T](unsafeUninitializedCapacity: count) { out, filled in
            nonisolated(unsafe) let base = out.baseAddress!
            inParallel(count) { (base + $0).initialize(to: transform(self[$0])) }
            filled = count
        }
    }
}
