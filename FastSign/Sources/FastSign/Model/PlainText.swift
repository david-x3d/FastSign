// Quick looks at a name's bytes before a regular expression goes over it. Names are cleaned by the hundred thousand when
// a big source is added, almost all of them are plain ASCII, and most patterns can't match most names. Each check only
// says "this pattern can't match"; when in doubt, or outside ASCII, the pattern runs.

import Foundation

struct PlainText {
    /// The text's bytes with A to Z lowered.
    let bytes: [UInt8]

    /// nil when the text isn't plain (anything outside printable ASCII).
    init?(_ text: String) {
        var bytes: [UInt8] = []
        bytes.reserveCapacity(text.utf8.count)
        for byte in text.utf8 {
            guard byte >= 0x20, byte < 0x7F else { return nil }
            bytes.append(byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte)
        }
        self.bytes = bytes
    }

    static func isDigit(_ byte: UInt8) -> Bool { byte >= 0x30 && byte <= 0x39 }
    static func isLetter(_ byte: UInt8) -> Bool { byte >= 0x61 && byte <= 0x7A }
    /// \w
    static func isWord(_ byte: UInt8) -> Bool { isLetter(byte) || isDigit(byte) || byte == 0x5F }

    /// `text` is somewhere in it. Literals are written in lower case.
    func contains(_ other: PlainText) -> Bool { other.bytes.withUnsafeBytes { bytes.contains(run: $0) } }
    func contains(_ literal: StaticString) -> Bool {
        literal.withUTF8Buffer { bytes.contains(run: UnsafeRawBufferPointer($0)) }
    }

    /// A digit, a dot, a digit: anything a version pattern could match.
    var hasVersion: Bool {
        guard bytes.count > 2 else { return false }
        for i in 1..<bytes.count - 1 where bytes[i] == 0x2E && Self.isDigit(bytes[i - 1]) && Self.isDigit(bytes[i + 1]) { return true }
        return false
    }

    /// A letter written as its code, as links may: %6E.
    var hasLetterCode: Bool {
        guard bytes.count > 2 else { return false }
        return (0..<bytes.count - 2).contains { bytes[$0] == 0x25 && (0x34...0x37).contains(bytes[$0 + 1]) }
    }

    /// A word that starts like one of `starts`, which are in lower case.
    func hasWord(startingWith starts: [[UInt8]]) -> Bool {
        for i in bytes.indices where i == 0 || !Self.isWord(bytes[i - 1]) {
            for start in starts where start[0] == bytes[i] && bytes[i...].starts(with: start) { return true }
        }
        return false
    }
}

private extension Array where Element == UInt8 {
    func contains(run there: UnsafeRawBufferPointer) -> Bool {
        withUnsafeBytes { here in
            guard let word = there.baseAddress, !there.isEmpty else { return true }
            guard let base = here.baseAddress, here.count >= there.count else { return false }
            let first = Int32(there[0]), last = here.count - there.count
            var i = 0
            while i <= last, let hit = memchr(base + i, first, last - i + 1) {
                if memcmp(hit, word, there.count) == 0 { return true }
                i = base.distance(to: UnsafeRawPointer(hit)) + 1
            }
            return false
        }
    }
}
