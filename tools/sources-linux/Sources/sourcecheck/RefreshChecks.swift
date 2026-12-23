import Foundation

/// When the catalogue and sources are asked again.
func refreshChecks() {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ seconds: TimeInterval) -> Date { now.addingTimeInterval(-seconds) }
    let age = SourceRules.freshFor
    check(RefreshRules.isDue(last: nil, age: age, now: now), "refresh: never asked is due")
    check(!RefreshRules.isDue(last: ago(60), age: age, now: now), "refresh: a minute ago isn't")
    check(RefreshRules.isDue(last: ago(age + 1), age: age, now: now), "refresh: past its age is")
    check(RefreshRules.isDue(last: ago(60), failed: true, age: age, now: now), "refresh: one that failed is, however recent")
    check(RefreshRules.isDue(last: ago(-3600), age: age, now: now), "refresh: the clock went back, so it is")

    check((0...5).map(RefreshRules.wait) == [300, 15, 60, 300, 300, 300], "refresh: two quick tries, then as usual")

    let info: [String: Any] = ["BGTaskSchedulerPermittedIdentifiers": ["a.b.install.*", "a.b.refresh"]]
    check(RefreshRules.backgroundID(in: info) == "a.b.refresh", "refresh: the background name follows Info.plist")
    check(RefreshRules.backgroundID(in: [:]) == nil && RefreshRules.backgroundID(in: nil) == nil, "refresh: no name, no background check")
}
