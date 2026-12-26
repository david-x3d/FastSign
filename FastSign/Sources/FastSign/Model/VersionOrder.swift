import Foundation

/// Compares versions like people do: 1.5.9 is older than 1.5.14, and 1.0 is the same as 1.0.0.
enum VersionOrder {
    /// Digit runs with leading zeros dropped: "v2.01-beta3" -> ["2", "1", "3"].
    static func parts(_ version: String) -> [Substring] {
        version.split(whereSeparator: { !$0.isASCII || !$0.isNumber }).map { part in
            let trimmed = part.drop { $0 == "0" }
            return trimmed.isEmpty ? Substring("0") : trimmed
        }
    }

    /// -1, 0 or 1. Anything missing is 0. Compares the digits as text, so even silly numbers work.
    static func compare(_ a: String, _ b: String) -> Int {
        if a == b { return 0 }
        let partsA = parts(a), partsB = parts(b)
        for i in 0..<max(partsA.count, partsB.count) {
            let left = i < partsA.count ? partsA[i] : "0", right = i < partsB.count ? partsB[i] : "0"
            if left.count != right.count { return left.count < right.count ? -1 : 1 }
            if left != right { return left < right ? -1 : 1 }
        }
        return 0
    }

    /// The version, then the build number if both have one, then the date.
    static func compare(version a: String, build aBuild: String?, date aDate: String,
                        version b: String, build bBuild: String?, date bDate: String) -> Int {
        let byVersion = compare(a, b)
        if byVersion != 0 { return byVersion }
        if let aBuild, let bBuild, !aBuild.isEmpty, !bBuild.isEmpty {
            let byBuild = compare(aBuild, bBuild)
            if byBuild != 0 { return byBuild }
        }
        if !aDate.isEmpty, !bDate.isEmpty, aDate != bDate { return aDate < bDate ? -1 : 1 }
        return 0
    }

    static func compare(_ a: CatalogueBuild, _ b: CatalogueBuild) -> Int {
        compare(version: a.version, build: a.facts?.build, date: a.date, version: b.version, build: b.facts?.build, date: b.date)
    }

    /// true when a is newer than b.
    static func newer(_ a: String, than b: String) -> Bool { compare(a, b) > 0 }
}
