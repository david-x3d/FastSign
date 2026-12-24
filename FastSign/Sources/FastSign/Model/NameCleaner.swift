import Foundation

/// Works out which app and which tweak an uploader's title names.
enum NameCleaner {
    /// "@ipavault" -> "ipavault", trims whitespace.
    static func sourceLabel(_ text: String) -> String {
        var label = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if label.hasPrefix("@") { label.removeFirst() }
        return label
    }

    /// Lower-cased letters and digits only, for comparing names.
    private static func normalised(_ text: String) -> String {
        if let plain = PlainText(text) {
            return String(decoding: plain.bytes.filter { PlainText.isLetter($0) || PlainText.isDigit($0) }, as: UTF8.self)
        }
        return text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// "DontEatMyContent, MaxTubeSections": comma-separated tweak names with no version or words between them.
    private static func isTweakList(_ text: String) -> Bool {
        let parts = text.split(separator: ",", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces)
        }
        guard parts.count >= 2, parts.allSatisfy({ part in
            !part.isEmpty && part.count <= 40 && part.rangeOfCharacter(from: .whitespaces) == nil
                && part.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || "_+-$".unicodeScalars.contains($0) }
        }) else { return false }
        return parts.allSatisfy { part in
            zip(part, part.dropFirst()).contains { $0.isLowercase && $1.isUppercase }
        }
    }

    private static let separators: [(String, StaticString)] = [(" (", " ("), (" - ", " - "), (" + ", " + "), (" | ", " | "), (" [", " [")]

    /// The app part of a raw build name: "Instagram (Sparkle 1.7.0)" -> "Instagram",
    /// "Astral Slim 0.15.1 (Discord ...)" -> "Astral Slim".
    static func base(_ raw: String) -> String {
        // Underscores are spaces in uploaders' names ("Fall_Guys_1.2"); a version glued on with a dash goes:
        // "Stremio-1.3.6", "Stremio_1.0.1-17", "App-v2.0" -> the app's name.
        var name = raw.replacingOccurrences(of: "_", with: " ")
        let plain = PlainText(name)
        if plain.map({ $0.hasVersion && $0.bytes.last.map(PlainText.isDigit) == true }) ?? true,
           let version = name.range(of: #"(?:-|\s)+v?\d+(?:\.\d+)+(?:-\d+)?$"#, options: .regularExpression),
           version.lowerBound > name.startIndex {
            name = String(name[..<version.lowerBound])
        }
        for (separator, sign) in separators where plain?.contains(sign) ?? true {
            if let found = name.range(of: separator) { name = String(name[..<found.lowerBound]) }
        }
        // Drop trailing version-like tokens ("Astral Slim 0.15.1").
        var words = name.split(separator: " ").map(String.init)
        while words.count > 1, let last = words.last, last.first?.isNumber == true { words.removeLast() }
        return words.joined(separator: " ").trimmingCharacters(in: .whitespaces)
    }

    /// The app named inside brackets: "Astral 0.15.1 (Discord 359.0 TF)" -> "Discord".
    static func bracketed(_ raw: String) -> String? {
        guard let open = raw.firstIndex(of: "(") else { return nil }
        let inner = raw[raw.index(after: open)...].prefix { $0 != ")" }
        guard let word = inner.split(separator: " ").first, word.count > 2, word.first?.isLetter == true else { return nil }
        return String(word)
    }

    /// How many of a group's newest builds its name is worked out from.
    private static let mostNamed = 2_000

    /// The group's name. The feed's real name (decided server-side, a Best Pick's first) or a Best Pick's raw name
    /// wins; otherwise a heuristic over bases and bracketed names, scored by how many raw names contain each, with
    /// a bonus when a build is called exactly that.
    static func groupName(_ builds: [CatalogueBuild]) -> String {
        if let name = builds.lazy.filter({ $0.pickNote != nil }).compactMap(\.displayName).first
            ?? builds.lazy.compactMap(\.displayName).first {
            return name
        }
        if let pick = builds.first(where: { $0.pickNote != nil }) { return pick.rawName }
        // A big source can file tens of thousands of builds under one ID; the newest are plenty to go by.
        let builds = builds.prefix(mostNamed)
        // Each name once, with how many builds have it.
        var counts: [String: Int] = [:]
        for build in builds { counts[build.rawName.lowercased(), default: 0] += 1 }
        let names = counts.map { (name: $0.key, plain: PlainText($0.key), count: $0.value) }
        // In the builds' order, so a tie always goes to the newest.
        var candidates: [String] = []
        var had = Set<String>()
        for build in builds {
            for candidate in [base(build.rawName), bracketed(build.rawName) ?? ""] where !candidate.isEmpty && had.insert(candidate).inserted {
                candidates.append(candidate)
            }
        }
        func score(_ candidate: String) -> Int {
            let lower = candidate.lowercased()
            let plain = PlainText(lower)
            return names.reduce(0) { sum, name in
                if name.name == lower { return sum + 3 * name.count }
                let inside = if let plain, let text = name.plain { text.contains(plain) } else { name.name.contains(lower) }
                return inside ? sum + name.count : sum
            }
        }
        let best = candidates.count < 2 ? candidates.first : candidates.map { (name: $0, score: score($0)) }.max { a, b in
            a.score != b.score ? a.score < b.score : a.name.count > b.name.count
        }?.name
        return best ?? builds.first?.rawName ?? ""
    }

    /// What makes this build different, on one line: "Sparkle 1.7.0", "YTKACE 1.2.2", or the cleaned raw name.
    /// Rows use the cached copy (AppGroup.variant(of:)); this is the reference.
    static func variant(_ build: CatalogueBuild, groupName: String) -> String? {
        pickVariant(build) ?? label(rawName: build.rawName, groupName: groupName, source: build.sourceName)?.text
    }

    /// A Best Pick's variant: the first part of its note.
    static func pickVariant(_ build: CatalogueBuild) -> String? {
        guard let note = build.pickNote, let first = note.components(separatedBy: " · ").first, !first.isEmpty else { return nil }
        return first
    }

    /// A build's own name and version, without uploader noise: "YTKACE (1.2.2) - Bonus Tweaks (IPAVault) iOS 16+"
    /// -> YTKACE 1.2.2. nil when the build is the plain app (its own version is then the app's version).
    struct Label: Hashable, Sendable {
        var name: String
        var version: String?
        var text: String { version.map { "\(name) \($0)" } ?? name }
    }

    static func label(rawName: String, groupName: String, source: String) -> Label? {
        let group = groupName.trimmingCharacters(in: .whitespaces)
        var name = rawName.contains("_") ? rawName.replacingOccurrences(of: "_", with: " ") : rawName
        if PlainText(name) == nil { name = Rx.dashes.replace(name, with: " - ") }
        name = name.trimmingCharacters(in: .whitespaces)
        if !group.isEmpty, starts(name, with: group) {
            let rest = name.dropFirst(group.count).trimmingCharacters(in: .whitespaces)
            if rest.hasPrefix("("), rest.hasSuffix(")") {
                let inner = String(rest.dropFirst().dropLast())
                // "YouTube (DontEatMyContent, MaxTubeSections)": a plain app carrying a list of tweaks, not a
                // build name of its own.
                name = isTweakList(inner) ? group : inner          // "YouTube (YTKACE 1.2.0)"
            } else if rest.hasPrefix("- ") || name.dropFirst(group.count).hasPrefix(": ") {
                // "YouTube - YTKACE" is a tweak; "Game - Idle RPG" is the store subtitle.
                let tail = rest.drop { $0 == "-" || $0 == ":" || $0 == " " }
                let tweakish = !tail.contains(" ") || tail.contains("+") || tail.rangeOfCharacter(from: .decimalDigits) != nil
                name = tweakish ? String(tail) : group
            }
        }
        // "Twitter (NFB 7.4.1)" in the X group: an old app name in front of the tweak and its version.
        if let open = name.firstIndex(of: "("), name.hasSuffix(")"),
           name[..<open].trimmingCharacters(in: .whitespaces).split(separator: " ").count == 1,
           name[..<open].rangeOfCharacter(from: .decimalDigits) == nil {
            let inner = name[name.index(after: open)..<name.index(before: name.endIndex)]
            if inner.rangeOfCharacter(from: .decimalDigits) != nil, inner.contains(where: { $0.isLetter }),
               Rx.version.firstMatch(String(inner)).map({ !$0.before.trimmingCharacters(in: .whitespaces).isEmpty }) == true {
                name = String(inner)
            }
        }
        if !group.isEmpty { name = removing("for " + group, from: name) }
        if PlainText(name)?.hasWord(startingWith: Rx.noiseStarts) ?? true { name = Rx.noise.replace(name, with: " ") }
        if source.count > 2 { name = removing(source, from: name) }
        name = tidy(name)
        var version: String?
        if PlainText(name)?.hasVersion ?? true, let match = Rx.version.firstMatch(name) {
            // "Stremio_1.0.1-17": the -17 after the version is its build number, not part of the name.
            let after = match.after.isEmpty ? "" : Rx.stray.replace(Rx.buildTail.replace(match.after, with: ""), with: " ")
            name = tidy(match.before + " " + after)
            var text = match.group
            if PlainText(text)?.bytes.contains(where: PlainText.isLetter) ?? true {
                text = Rx.buildSuffix.replace(Rx.prerelease.replace(text, with: " $1 ").lowercased(), with: " b$1")
            }
            version = text.split(separator: " ").joined(separator: " ")
        }
        if version == nil, !group.isEmpty, isTweakList(name) { return nil }
        if name.isEmpty || normalised(name) == normalised(group) { return nil }
        return Label(name: name, version: version)
    }

    /// Every whole-word, case-insensitive occurrence of `phrase` replaced by a space.
    private static func removing(_ phrase: String, from text: String) -> String {
        if let plain = PlainText(text), let phrase = PlainText(phrase), !plain.contains(phrase) { return text }
        func isWord(_ character: Character) -> Bool { character.isLetter || character.isNumber }
        var result = text
        var searchStart = result.startIndex
        while let found = result.range(of: phrase, options: .caseInsensitive, range: searchStart..<result.endIndex) {
            let startsWord = found.lowerBound == result.startIndex || !isWord(result[result.index(before: found.lowerBound)])
            let endsWord = found.upperBound == result.endIndex || !isWord(result[found.upperBound])
            if startsWord, endsWord {
                result.replaceSubrange(found, with: " ")
                searchStart = result.startIndex
            } else {
                searchStart = found.upperBound
            }
        }
        return result
    }

    /// `phrase` begins `text`, in any case.
    private static func starts(_ text: String, with phrase: String) -> Bool {
        if let text = PlainText(text), let phrase = PlainText(phrase) { return text.bytes.starts(with: phrase.bytes) }
        return text.range(of: phrase, options: [.caseInsensitive, .anchored]) != nil
    }

    /// No brackets, no space beside a space or a separator, and no separator at either end: `tidy` has nothing to do.
    private static func isTidy(_ text: PlainText) -> Bool {
        let space = UInt8(ascii: " ")
        func isSeparator(_ byte: UInt8) -> Bool {
            byte == UInt8(ascii: "-") || byte == UInt8(ascii: "+") || byte == UInt8(ascii: "|") || byte == UInt8(ascii: ":") || byte == UInt8(ascii: ",")
        }
        guard let first = text.bytes.first, let last = text.bytes.last else { return true }
        if first == space || last == space || isSeparator(first) || isSeparator(last) { return false }
        var before: UInt8 = 0
        for byte in text.bytes {
            if byte == UInt8(ascii: "(") || byte == UInt8(ascii: ")") || (before == space && (byte == space || isSeparator(byte))) { return false }
            before = byte
        }
        return true
    }

    /// Separators and brackets left behind once noise is gone: "( - x" -> "(x", "x - )" -> "x)", "()" -> "".
    private static func tidy(_ text: String) -> String {
        if let plain = PlainText(text), isTidy(plain) { return text }
        var result = Rx.openSep.replace(text, with: "(")
        result = Rx.sepClose.replace(result, with: ")")
        result = Rx.emptyParens.replace(result, with: " ")
        result = Rx.doubleSep.replace(result, with: " ")
        result = result.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        result = Rx.edgeSep.replace(result, with: "")
        if result.filter({ $0 == "(" }).count != result.filter({ $0 == ")" }).count {
            result = result.replacingOccurrences(of: "(", with: " ").replacingOccurrences(of: ")", with: " ")
                .split(separator: " ").joined(separator: " ")
        }
        if result.hasPrefix("("), result.hasSuffix(")"), result.filter({ $0 == "(" }).count == 1 {
            result = String(result.dropFirst().dropLast()).trimmingCharacters(in: .whitespaces)
        }
        return result
    }
}

/// Precompiled patterns for NameCleaner.label (it runs once per build when the catalogue is built).
private enum Rx {
    static let dashes = make("\\s[\u{2013}\u{2014}]\\s")
    static let noise = make("(?<!\\w)(?:" + [
        "\\+\\s*bonus tweaks", "bonus tweaks", "not patched", "patched", "cracked", "original", "only!*", "no plugins",
        "lightly tweaked",
        "downgraded to [\\d.]+", "(?:for\\s+)?ios\\s?(?:sdk\\s?)?\\d+(?:\\.\\d+)?\\+?(?:\\s+support)?", "legacy support",
        "ipavault", "mrdrvt\\d*", "drifty(?:winds)?", "spy_g", "iosdecrypted", "hazel's eeveespotify ipas", "_?cypwn",
        "-\\s*v\\d+\\.\\d+(?:\\.\\d+)?(?=\\s|\\)|$)",
    ].joined(separator: "|") + ")(?!\\w)")
    /// How the words above start.
    static let noiseStarts = (["bonus", "not p", "patched", "cracked", "original", "only", "no p", "lightly", "downg", "for", "ios",
                               "legacy", "ipavault", "mrdrvt", "drifty", "spy_g", "hazel", "_", "cypwn"] + (0...9).map { "v\($0)" })
        .map { Array($0.utf8) }
    static let version = make("(?<![\\w.])v?(\\d+(?:\\.\\d+)+(?:\\s?-?b\\d+|b|[-. ]?(?:beta|alpha|rc)(?:[ .]?\\d+)?)?)(?![\\w.])")
    /// A second version after the build's own is the base app's ("EeveeSpotify-5.8.8-9.0.26"): dropped.
    static let stray = make("-?(?<![\\w.])\\d+(?:\\.\\d+)+(?![\\w.])")
    /// A build number glued to the version: "1.0.1-17".
    static let buildTail = make("^-\\d+(?![\\w.])")
    static let prerelease = make("[-. ]?(beta|alpha|rc)[ .]?")
    static let buildSuffix = make("\\s?-?b(\\d+)$")
    static let openSep = make("\\(\\s*[-+|\u{00B7}:,\\s]*")
    static let sepClose = make("[-+|\u{00B7}:,\\s]*\\)")
    static let emptyParens = make("\\(\\s*\\)")
    static let doubleSep = make("\\s+[-+|\u{00B7},]\\s*(?=[-+|\u{00B7},])")
    static let edgeSep = make("^[\\s\\-+|\u{00B7}:,]+|[\\s\\-+|\u{00B7}:,]+$")

    static func make(_ pattern: String) -> NSRegularExpression {
        // Patterns are literals (or escaped names): a failure here is a programming error.
        try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive])
    }
}

private extension NSRegularExpression {
    func replace(_ text: String, with template: String) -> String {
        stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: template)
    }

    /// The first match's first capture group, with the text before and after the whole match.
    func firstMatch(_ text: String) -> (group: String, before: String, after: String)? {
        guard let match = firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let whole = Range(match.range, in: text), let group = Range(match.range(at: 1), in: text) else { return nil }
        return (String(text[group]), String(text[..<whole.lowerBound]), String(text[whole.upperBound...]))
    }
}
