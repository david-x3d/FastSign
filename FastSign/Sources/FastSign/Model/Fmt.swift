import Foundation

/// Sizes, times and counts as the app writes them.
enum Fmt {
    static func size(_ bytes: Int64?) -> String {
        guard let bytes, bytes > 0 else { return "" }
        let mb = Double(bytes) / 1_000_000
        if mb >= 1000 { return String(format: "%.2f GB", mb / 1000) }
        if mb >= 10 { return String(format: "%.0f MB", mb) }
        return String(format: "%.1f MB", mb)
    }

    /// "88 of 146 MB": the unit once, at the end, in the total's unit.
    static func part(_ received: Int64, of total: Int64) -> String {
        let totalMB = Double(total) / 1_000_000, receivedMB = Double(received) / 1_000_000
        if totalMB >= 1000 { return String(format: "%.2f of %.2f GB", receivedMB / 1000, totalMB / 1000) }
        if totalMB >= 10 { return String(format: "%.0f of %.0f MB", receivedMB, totalMB) }
        return String(format: "%.1f of %.1f MB", receivedMB, totalMB)
    }

    static func seconds(_ seconds: Double) -> String {
        String(format: seconds < 10 ? "%.1f s" : "%.0f s", seconds)
    }

    /// A build's age from its feed day ("2026-12-16"): "today", "yesterday", "3 days ago" for a week, then "12 Nov"
    /// this year and "Mar 2025" before it. The day is UTC on the server and read as a plain calendar day here, so
    /// it never shifts by a time zone. nil when the day is missing or unreadable.
    static func age(_ day: String, now: Date = .now) -> String? {
        let prefix = String(day.prefix(10))
        guard prefix.utf8.count == 10, prefix.components(separatedBy: "-").map({ $0.count }) == [4, 2, 2] else { return nil }
        let parts = prefix.split(separator: "-", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard parts.count == 3, parts[0] > 0, (1...12).contains(parts[1]), (1...31).contains(parts[2]) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = .current
        guard let then = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return nil }
        let check = calendar.dateComponents([.year, .month, .day], from: then)
        guard check.year == parts[0], check.month == parts[1], check.day == parts[2] else { return nil }
        let today = calendar.startOfDay(for: now)
        guard then <= today else { return nil }
        let days = calendar.dateComponents([.day], from: then, to: today).day ?? 0
        switch days {
        case 0: return "today"
        case 1: return "yesterday"
        case 2..<7: return "\(days) days ago"
        default:
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_GB")
            format.timeZone = calendar.timeZone
            format.dateFormat = calendar.component(.year, from: then) == calendar.component(.year, from: today) ? "d MMM" : "MMM yyyy"
            return format.string(from: then)
        }
    }

    static func days(until date: Date, from now: Date = .now) -> Int {
        max(0, Calendar.current.dateComponents([.day], from: now, to: date).day ?? 0)
    }

    static func count(_ n: Int) -> String {
        n.formatted(.number)
    }
}
