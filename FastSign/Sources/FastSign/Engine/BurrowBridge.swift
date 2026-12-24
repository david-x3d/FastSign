// Swift wrappers over Burrow (Sources/Burrow/include/burrow.h). Unlike ZS these may be used from
// several threads at once. Opening is quick; everything else can block, so call it off the main actor.

import Burrow
import Foundation
import ZSign

/// Burrow leaves this IPA to the classic path. Never shown: the classic path signs it, or refuses it in
/// its own words.
struct BurrowUnsupported: Error, CustomStringConvertible {
    var reason: String
    var file: String = ""
    /// The IPA is broken, so the classic path will say so too.
    var damaged = false
    var description: String { file.isEmpty ? reason : "\(file) \(reason)" }
}

private func text<T>(_ tuple: T) -> String {
    withUnsafeBytes(of: tuple) { raw in String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self) }
}

private func check(_ code: Int32, _ error: zs_error) throws {
    if code == ZS.ok { return }
    if code == Int32(BW_UNSUPPORTED) || code == Int32(BW_DAMAGED) {
        throw BurrowUnsupported(reason: text(error.reason), file: text(error.file), damaged: code == Int32(BW_DAMAGED))
    }
    throw ZSignFailure(code: code, reason: text(error.reason), file: text(error.file))
}

/// `body` with C copies of `strings` that live as long as it runs.
private func withCStrings<R>(_ strings: [String], _ body: (UnsafePointer<UnsafePointer<CChar>?>?) throws -> R) rethrows -> R {
    let copies = strings.map { strdup($0) }
    defer { copies.forEach { free($0) } }
    return try copies.map { UnsafePointer($0) }.withUnsafeBufferPointer { try body($0.baseAddress) }
}

/// A certificate and profile ready to sign with. Its private key is in memory while this lives.
final class BurrowIdentity: @unchecked Sendable {
    fileprivate let raw: OpaquePointer

    init(p12: URL, password: String, profile: URL) throws {
        var error = zs_error()
        var out: OpaquePointer?
        try check(bw_identity_load(p12.path, password, profile.path, &out, &error), error)
        guard let out else { throw BurrowUnsupported(reason: "no identity") }
        raw = out
    }

    deinit { bw_identity_free(raw) }
}

/// An opened IPA. Hashing starts at once, in the background, and goes on until it's done or this is released.
final class BurrowSource: @unchecked Sendable {
    fileprivate let raw: OpaquePointer
    private let opened = Date()

    init(ipa: URL, identity: BurrowIdentity?) throws {
        var error = zs_error()
        var out: OpaquePointer?
        try check(bw_open(ipa.path, identity?.raw, &out, &error), error)
        guard let out else { throw BurrowUnsupported(reason: "no source") }
        raw = out
    }

    deinit {
        // Waits for the jobs that are running, which the main thread shouldn't.
        nonisolated(unsafe) let raw = raw
        DispatchQueue.global(qos: .utility).async { bw_close(raw) }
    }

    /// The share of the app hashed so far, 0 to 1.
    var hashed: Double {
        var done: UInt64 = 0, total: UInt64 = 0
        bw_progress(raw, &done, &total)
        return total > 0 ? min(1, Double(done) / Double(total)) : 1
    }

    /// When hashing began and when it got to the last file, once it has.
    fileprivate var hashing: SignTime.Span { .init(from: opened, to: opened + bw_hash_seconds(raw)) }

    /// How hashing went, for the log, once it is over.
    fileprivate var hashNote: String {
        var done: UInt64 = 0, total: UInt64 = 0, size: UInt64 = 0
        bw_progress(raw, &done, &total)
        let longest = bw_longest_file(raw, &size), again = bw_read_again(raw)
        func megabytes(_ bytes: UInt64) -> String { String(format: "%.0f MB", Double(bytes) / 1e6) }
        return "hashed \(megabytes(total)) in \(String(format: "%.2f", bw_hash_seconds(raw))) s, one file of \(megabytes(size)) taking \(String(format: "%.2f", longest)) s"
            + (again > 0 ? ", read \(megabytes(again)) twice" : "")
    }

    /// Bytes the app takes unpacked, in 4 KB blocks.
    var unpackedBytes: Int64 { Int64(clamping: bw_unpacked(raw)) }

    func waitUntilHashed() throws {
        var error = zs_error()
        try check(bw_wait(raw, &error), error)
    }

    /// Paths with characters outside ASCII, and the folders on the way to them.
    var oddNames: [String] {
        var length = 0
        guard let names = bw_odd_names(raw, &length) else { return [] }
        defer { zs_free(names) }
        return UnsafeRawBufferPointer(start: names, count: length).split(separator: 0).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Two names iOS's file system takes for the same file would end as one file, sealed as two.
    func refuseLookalikes() throws {
        var seen: [String: String] = [:]
        for name in oddNames {
            // String equality is canonical equivalence already; the ASCII case is a Kelvin sign that means K.
            let plain = name.precomposedStringWithCanonicalMapping
            if plain.utf8.allSatisfy({ $0 < 0x80 }) { throw BurrowUnsupported(reason: "is an ASCII name in disguise", file: name) }
            if let other = seen.updateValue(name, forKey: plain) { throw BurrowUnsupported(reason: "is the same name as \(other)", file: name) }
        }
    }
}

/// How long signing took, for the person who waited for it.
enum SignTime {
    struct Span: Sendable { var from: Date, to: Date }

    /// `signing` and the hashing that went into it. Hashing starts when an app is opened, so some or all of it can be
    /// over before signing begins; the time between the two isn't counted, and what overlaps counts once.
    static func seconds(hashing: Span, signing: Span) -> Double {
        let before = max(0, min(hashing.to, signing.from).timeIntervalSince(hashing.from))
        return before + max(0, signing.to.timeIntervalSince(signing.from))
    }
}

/// A small stand-in for the unpacked app, to plan on and edit like the real thing. Good for one signing.
final class BurrowTree {
    fileprivate let raw: OpaquePointer
    fileprivate let source: BurrowSource
    let folder: URL

    init(source: BurrowSource, folder: URL) throws {
        var error = zs_error()
        var out: OpaquePointer?
        try check(bw_tree_make(source.raw, folder.path, &out, &error), error)
        guard let out else { throw BurrowUnsupported(reason: "no tree") }
        raw = out
        self.source = source
        self.folder = folder
    }

    deinit { bw_tree_free(raw) }

    /// Puts the old signature, so the entitlements, of the Mach-O at `path` (relative to the folder) in place.
    func fill(_ path: String) throws {
        var error = zs_error()
        try check(bw_tree_fill(raw, path, &error), error)
    }

    /// Whether the IPA's file at `path` (relative to the folder) has any of these names in it, holes and all.
    func mentions(_ path: String, _ names: [String]) throws -> Bool {
        var error = zs_error()
        var found: Int32 = 0
        try check(withCStrings(names) { bw_tree_mentions(raw, path, $0, Int32(names.count), &found, &error) }, error)
        return found != 0
    }
}

/// A signed IPA that exists only as its parts. It can be read while it is still being signed: reads wait for the
/// parts they need, and everything the app can't run without comes last and waits for the check of the whole IPA.
final class BurrowApp: ServedBody, @unchecked Sendable {
    struct Bundle { var path: String, identifier: String, executable: String }
    /// damaged: the IPA it was made from is broken, which only shows once every file has been read.
    enum Check: Sendable { case running, passed, failed(String), damaged(String) }

    private let raw: OpaquePointer
    let size: Int64
    private let held: Int64                    // nothing from here on leaves before the check has passed
    private let state = State()
    let bundles: [Bundle]
    /// How many files the app's own seal lists.
    let files: Int
    /// Where planning the signatures took its time, for the log.
    let planNote: String
    private let source: BurrowSource
    private let began: Date

    /// Outlives the app, whose check may still be running when the last one to want it lets go.
    private final class State: @unchecked Sendable {
        private let condition = NSCondition()
        private var result = Check.running, line: String?, going = false, unwanted = false
        private var signedAt: Date?, waiting: [@Sendable (Date) -> Void] = []

        func begin() { condition.withLock { going = true } }
        func end(_ outcome: Check, _ note: String) -> Bool {
            condition.withLock { result = outcome; line = note; going = false; condition.broadcast(); return !unwanted }
        }
        func signed() {
            let now = Date()
            let calls = condition.withLock { signedAt = now; defer { waiting = [] }; return waiting }
            calls.forEach { $0(now) }
        }
        func whenSigned(_ call: @escaping @Sendable (Date) -> Void) {
            let at = condition.withLock { if signedAt == nil { waiting.append(call) }; return signedAt }
            if let at { call(at) }
        }
        func drop() { condition.withLock { unwanted = true } }
        var checked: Check { condition.withLock { result } }
        var note: String? { condition.withLock { line } }
        func waitUntilIdle() { condition.withLock { while going { condition.wait() } } }
        func waitForResult() -> Check {
            condition.withLock { while case .running = result { condition.wait() }; return result }
        }
    }

    init(tree: BurrowTree, identity: BurrowIdentity, entitlements: [String: Data], remove: [String], gone: [String],
         reuseSeconds: Double, keepSlack: Bool = false, began: Date = Date()) throws {
        let paths = entitlements.keys.sorted()
        let xml = try paths.map { path -> String in
            // The C side takes text, so what it signs has to come back as the same bytes.
            guard let data = entitlements[path], !data.contains(0), let text = String(data: data, encoding: .utf8), Data(text.utf8) == data else {
                throw BurrowUnsupported(reason: "has unusual entitlements", file: path)
            }
            return text
        }
        var error = zs_error()
        var out: OpaquePointer?
        let code = withCStrings(paths) { paths in
            withCStrings(xml) { xml in
                withCStrings(remove) { removes in
                    withCStrings(gone) { gones in
                        var request = bw_request()
                        request.entitlement_bundles = paths
                        request.entitlement_xml = xml
                        request.entitlement_count = Int32(entitlements.count)
                        request.remove = removes
                        request.remove_count = Int32(remove.count)
                        request.gone = gones
                        request.gone_count = Int32(gone.count)
                        request.reuse_seconds = reuseSeconds
                        request.keep_slack = keepSlack ? 1 : 0
                        return bw_sign(tree.raw, identity.raw, &request, &out, &error)
                    }
                }
            }
        }
        try check(code, error)
        guard let out else { throw BurrowUnsupported(reason: "no signed app") }
        raw = out
        size = Int64(bw_size(out))
        held = Int64(bw_last_part(out))
        files = Int(bw_sealed(out))
        var changes = 0.0, layout = 0.0, start = 0.0
        bw_plan_times(out, &changes, &layout, &start)
        planNote = String(format: "changes %.0f, layout %.0f, start %.0f", changes, layout, start)
        source = tree.source
        self.began = began
        bundles = (0..<bw_bundle_count(out)).map { index in
            let bundle = bw_bundle_at(out, index)
            return Bundle(path: String(cString: bundle.path), identifier: String(cString: bundle.identifier),
                          executable: String(cString: bundle.executable))
        }
    }

    deinit {
        // Nobody wants it any more: signing and the check stop. Waiting for that isn't for the main thread.
        nonisolated(unsafe) let raw = raw
        state.drop()
        bw_cancel(raw)
        DispatchQueue.global(qos: .utility).async { [state] in
            state.waitUntilIdle()
            bw_signed_free(raw)
        }
    }

    /// Checks the whole signed IPA in the background, from its bytes. Call once, or nothing after `held` is ever sent.
    func startCheck() {
        nonisolated(unsafe) let raw = raw
        state.begin()
        DispatchQueue.global(qos: .userInitiated).async { [state, source] in
            let started = Date()
            do {
                let (machs, sealed, bundles) = try Self.checkAll(raw, signed: { state.signed() })
                _ = state.end(.passed, "Verified \(machs) Mach-O files and \(sealed) sealed files in \(bundles) bundles in \(String(format: "%.2f", Date().timeIntervalSince(started))) s; \(source.hashNote)")
            } catch let error as BurrowUnsupported where error.damaged {
                _ = state.end(.damaged("\(error)"), "The IPA is damaged: \(error)")
            } catch {
                // It failed, unless it was told to stop. Whatever the reason, no other app is signed this way.
                if state.end(.failed("\(error)"), "The signed app didn't pass its check: \(error)") { BurrowDesk.shared.distrust() }
            }
        }
    }

    private static func checkAll(_ raw: OpaquePointer, signed: () -> Void) throws -> (machs: Int32, sealed: Int32, bundles: Int32) {
        var error = zs_error()
        try check(bw_finish(raw, &error), error)
        signed()
        // The checker reads the seals with the signer's own plist reader. iOS reads them with Apple's, so that has a
        // go too, at the same time.
        let count = Int(bw_bundle_count(raw))
        let found = Found()
        nonisolated(unsafe) let raw = raw
        DispatchQueue.concurrentPerform(iterations: count + 1) { part in
            do {
                if part > 0 { return try found.seal(sealedFiles(raw, Int32(part - 1))) }
                var error = zs_error()
                var machs: Int32 = 0, sealed: Int32 = 0, bundles: Int32 = 0
                try check(bw_check(raw, &machs, &sealed, &bundles, &error), error)
                found.checked((machs, sealed, bundles))
            } catch { found.failed(error) }
        }
        let (listed, (machs, sealed, bundles)) = try found.outcome()
        guard listed == Int(sealed) else {
            throw ZSignFailure(code: Int32(BW_CHECK_FAILED), reason: "CodeResources lists \(listed) files, not \(sealed).", file: "")
        }
        return (machs, sealed, bundles)
    }

    /// What the two halves of the check came to.
    private final class Found: @unchecked Sendable {
        private let lock = NSLock()
        private var listed = 0, counts: (machs: Int32, sealed: Int32, bundles: Int32)?, error: Error?

        func seal(_ files: Int) { lock.withLock { listed += files } }
        func checked(_ result: (machs: Int32, sealed: Int32, bundles: Int32)) { lock.withLock { counts = result } }
        func failed(_ problem: Error) { lock.withLock { if error == nil { error = problem } } }
        func outcome() throws -> (Int, (machs: Int32, sealed: Int32, bundles: Int32)) {
            try lock.withLock {
                if let error { throw error }
                guard let counts else { throw ZSignFailure(code: Int32(BW_CHECK_FAILED), reason: "No result.", file: "") }
                return (listed, counts)
            }
        }
    }

    /// How many files a bundle's seal lists, as Foundation reads it.
    private static func sealedFiles(_ raw: OpaquePointer, _ index: Int32) throws -> Int {
        var length = 0
        guard let bytes = bw_seal(raw, index, &length) else { throw ZSignFailure(code: Int32(BW_CHECK_FAILED), reason: "No seal.", file: "") }
        let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: bytes), count: length, deallocator: .none)
        guard let seal = try? PropertyListSerialization.propertyList(from: data, format: nil) as? NSDictionary,
              seal["files"] is NSDictionary, let files = seal["files2"] as? NSDictionary, seal["rules2"] is NSDictionary else {
            throw ZSignFailure(code: Int32(BW_CHECK_FAILED), reason: "CodeResources can't be read.", file: String(cString: bw_bundle_at(raw, index).path))
        }
        return files.count
    }

    /// Says how long signing took once every file is signed: from `start`, or from when it was signed if that was
    /// ahead of time. On any thread; never, if signing fails.
    func whenSigned(since start: Date, _ call: @escaping @Sendable (Double) -> Void) {
        let from = min(start, began), source = source
        state.whenSigned { at in call(SignTime.seconds(hashing: source.hashing, signing: .init(from: from, to: at))) }
    }

    var checked: Check { state.checked }

    /// What the check found, for the log. nil while it runs.
    var checkNote: String? { state.note }

    /// Blocks until the check has ended.
    func waitForCheck() throws {
        switch state.waitForResult() {
        case .failed(let why): throw ZSignFailure(code: Int32(BW_CHECK_FAILED), reason: why, file: "")
        case .damaged(let why): throw BurrowUnsupported(reason: why, damaged: true)
        case .running, .passed: break
        }
    }

    func read(at offset: Int64, count: Int) throws -> Data {
        guard offset >= 0, offset < size, count > 0 else { return Data() }
        let length = Int(min(Int64(count), size - offset))
        if offset + Int64(length) > held { try waitForCheck() }
        var data = Data(count: length)
        var error = zs_error()
        let code = data.withUnsafeMutableBytes { bw_read(raw, UInt64(offset), $0.baseAddress, length, &error) }
        // What went wrong is the check's to say, and it is about to.
        if code != ZS.ok { state.waitUntilIdle() }
        try check(code, error)
        return data
    }

    func waitUntilSigned() throws {
        var error = zs_error()
        try check(bw_finish(raw, &error), error)
    }

    /// Writes the signed IPA to a file, without waiting for the check.
    func write(to url: URL) throws {
        var error = zs_error()
        try check(bw_write(raw, url.path, &error), error)
    }
}
