import Foundation

nonisolated(unsafe) var failures = 0
nonisolated(unsafe) var checks = 0
func check(_ ok: Bool, _ what: @autoclosure () -> String) {
    checks += 1
    if !ok { failures += 1; print("FAIL: \(what())") }
}

AppGroup.deviceOS = "17.0"
var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(identifier: "UTC")!
let now = utc.date(from: DateComponents(year: 2026, month: 12, day: 20, hour: 12))!

func build(_ id: String, _ raw: String, version: String = "1.0", date: String = "2026-01-01",
           minOS: String? = "17", pick: Bool = false, source: String = "Store",
           buildNumber: String? = nil) -> CatalogueBuild {
    CatalogueBuild(rawName: raw, bundleID: "com.example.app", developer: "Dev", version: version,
                   date: date, size: 1024, minOS: minOS,
                   downloadURL: URL(string: "https://example.com/\(id).ipa")!,
                   sourceName: source, sourceURL: nil, appURL: nil,
                   pickNote: pick ? "Recommended" : nil, feedID: id, displayName: "App",
                   facts: buildNumber.map { BuildFacts(build: $0) })
}

func group(_ builds: [CatalogueBuild], name: String = "App") -> AppGroup {
    let sorted = builds.sorted { a, b in
        if a.date != b.date { return a.date > b.date }
        return VersionOrder.compare(a, b) > 0
    }
    return AppGroup(id: "com.example.app", name: name, builds: sorted)
}

func choices(_ builds: [CatalogueBuild], selected: CatalogueBuild, name: String = "App") -> ConfigureChoices {
    ConfigureChoices(ctx: AppPageContext(group: group(builds, name: name), build: selected), now: now)
}

// MARK: Distinct editions survive duplicate labels and current resolves by stable ID

let sameLabelRunnable = build("runnable-id", "App", date: "2026-01-01", minOS: "17")
let sameLabelNewer = build("ios18-id", "App", date: "2026-01-02", minOS: "18")
let duplicateChoice = choices([sameLabelRunnable, sameLabelNewer], selected: sameLabelRunnable)
let duplicateFlavour = duplicateChoice.flavours.first { $0.id == "" }
check(duplicateFlavour?.editions.count == 2,
      "two distinct IDs with the same raw name, version and source are both kept: \(duplicateFlavour?.editions.map(\.id) ?? [])")
check(Set(duplicateFlavour?.editions.map(\.id) ?? []).isSuperset(of: ["runnable-id", "ios18-id"]),
      "both stable IDs remain in the editions")
check(Set(duplicateFlavour?.editions.map(\.label) ?? []).count == 2, "duplicate display labels are made unique")
check(duplicateChoice.currentEdition?.id == "runnable-id", "current edition resolves by stable ID, not by matching labels")
check(duplicateFlavour?.best.id == "runnable-id", "recommended default is the runnable edition")
check(duplicateChoice.displayedEdition(for: duplicateFlavour!).id == "runnable-id",
      "checked card shows the selected edition")
check(AppGroup.runsHere(duplicateChoice.displayedEdition(for: duplicateFlavour!).build),
      "card compatibility belongs to the shown edition")

// A second identical download with a different stable ID is not discarded either.
let twinA = build("twin-a", "App", date: "2026-01-01", minOS: "17", buildNumber: "7")
let twinB = build("twin-b", "App", date: "2026-01-01", minOS: "17", buildNumber: "7")
let twinChoice = choices([twinA, twinB], selected: twinB)
let twinEditions = twinChoice.flavours.first?.editions ?? []
check(twinEditions.count == 2, "true label repeats with distinct IDs are kept: \(twinEditions.count)")
check(Set(twinEditions.map(\.label)).count == 2, "kept repeats still get distinct labels")
check(twinChoice.currentEdition?.id == "twin-b", "selected repeat resolves by its stable ID")

// MARK: Recommended defaults prefer runnable picks, then version ordering

let pinnedUnrunnable = build("pinned-18", "App", version: "2.0", date: "2026-01-02", minOS: "18", pick: true)
let runnableAlternative = build("runnable-17", "App", version: "1.0", date: "2026-01-01", minOS: "17")
let pickChoice = choices([pinnedUnrunnable, runnableAlternative], selected: runnableAlternative)
let pickFlavour = pickChoice.currentFlavour
check(pickFlavour?.best.id == "runnable-17", "an unrunnable pinned pick yields to a runnable edition: \(pickFlavour?.best.id ?? "-")")
check(pickFlavour?.preferred.id == "runnable-17", "preferred also picks a runnable edition")
check(AppGroup.runsHere(pickFlavour!.best.build), "recommended default runs here when possible")

let selectedUnrunnable = choices([pinnedUnrunnable, runnableAlternative], selected: pinnedUnrunnable)
let selectedFlavour = selectedUnrunnable.currentFlavour!
check(selectedUnrunnable.currentEdition?.id == "pinned-18", "explicit selection keeps its stable ID")
check(selectedUnrunnable.displayedEdition(for: selectedFlavour).id == "pinned-18",
      "checked card keeps the explicitly selected edition, not best")
check(!AppGroup.runsHere(selectedUnrunnable.displayedEdition(for: selectedFlavour).build),
      "card compatibility follows that exact edition")

let freshLow = build("fresh-1.0", "App", version: "1.0", date: "2026-12-01")
let olderHigh = build("old-2.0", "App", version: "2.0", date: "2026-01-01")
let versionChoice = choices([freshLow, olderHigh], selected: freshLow)
check(versionChoice.currentFlavour?.best.id == "old-2.0",
      "recommended default uses version ordering, not upload date: \(versionChoice.currentFlavour?.best.id ?? "-")")

let runnablePick = build("pick-1.1", "YTKACE 1.1", version: "1.0", date: "2026-01-01", minOS: "17", pick: true)
let newerNonPick = build("new-1.2", "YTKACE 1.2", version: "1.0", date: "2026-01-02", minOS: "17")
let runnablePickChoice = choices([runnablePick, newerNonPick], selected: runnablePick)
check(runnablePickChoice.currentFlavour?.best.id == "pick-1.1",
      "a runnable pick wins before version ordering: \(runnablePickChoice.currentFlavour?.best.id ?? "-")")

// MARK: Tweak versions stay visible

let tweakOne = build("ytk-1.1", "YTKACE 1.1", version: "1.0", date: "2026-01-01")
let tweakTwo = build("ytk-1.2", "YTKACE 1.2", version: "1.0", date: "2026-01-02")
let tweakChoice = choices([tweakOne, tweakTwo], selected: tweakOne, name: "YouTube")
let tweakFlavour = tweakChoice.currentFlavour
check(tweakFlavour?.editions.count == 2, "two tweak versions on one app build are two editions")
check(tweakFlavour?.version == nil, "differing tweak versions are not put in the shared flavour version")
check(Set(tweakFlavour?.editions.map(\.label) ?? []) == Set(["1.1", "1.2"]),
      "edition labels carry each tweak version: \(tweakFlavour?.editions.map(\.label) ?? [])")
check(tweakChoice.displayedEdition(for: tweakFlavour!).nameLabel?.version == "1.1",
      "the checked card carries the selected tweak version")

let sharedOne = build("s-one", "YTKACE 1.2.2", version: "1.0", date: "2026-01-01")
let sharedTwo = build("s-two", "YTKACE 1.2.2 Bonus", version: "1.1", date: "2026-01-02")
let sharedChoice = choices([sharedOne, sharedTwo], selected: sharedOne, name: "YouTube")
check(sharedChoice.currentFlavour?.version == "1.2.2", "a shared tweak version stays on the flavour")

// MARK: Old build split keeps original order

let six = (1...6).map { build("old-\($0)", "Name\($0)", version: "1.0",
                               date: String(format: "2026-01-%02d", $0)) }
let sixCurrent = six[0]
let sixChoices = choices(six, selected: sixCurrent)
let split = sixChoices.split(now: now, calendar: utc)
let splitIDs = split.recent.map(\.id) + split.older.map(\.id)
check(splitIDs == ["name6", "name5", "name4", "name3", "name2", "name1"],
      "six old flavours with the oldest selected keep their order: \(splitIDs)")
check(split.older.isEmpty, "all six are folded into the recent list")
check(Set(splitIDs).count == 6, "the split loses no flavour")

for n in [1, 4, 5, 8, 15] {
    let list = (1...n).map { build("n-\($0)", "Name\($0)", version: "1.0",
                                   date: "2025-06-\(String(format: "%02d", min($0, 28)))") }
    let picked = choices(list, selected: list[0])
    let result = picked.split(now: now, calendar: utc)
    let all = result.recent.map(\.id) + result.older.map(\.id)
    check(all.count == n && Set(all).count == n, "split keeps every flavour for count \(n)")
    check(result.recent.contains(where: { $0.id == picked.currentFlavour?.id }),
          "split shows the current flavour for count \(n)")
}

// MARK: Dates: invalid, missing and future days show nothing invented

check(Fmt.age("2026-02-31", now: now) == nil, "an impossible day shows no age")
check(Fmt.age("2026-13-01", now: now) == nil, "an impossible month shows no age")
check(Fmt.age("2028-01-01", now: now) == nil, "a clearly future day shows no age")
check(Fmt.age("", now: now) == nil, "a missing day shows no age")
check(Fmt.age("2026--1-01", now: now) == nil, "a missing field cannot shift the day")
check(Fmt.age("junk", now: now) == nil, "unreadable text shows no age")
check(Fmt.age("2026-12-20", now: now) == "today", "today reads today")
check(Fmt.age("2026-12-19", now: now) == "yesterday", "yesterday reads yesterday")
check(Fmt.age("2026-12-16", now: now) == "4 days ago", "recent days read as days ago")
check(Fmt.age("2026-11-12", now: now) == "12 Nov", "this year reads as day and month")
check(Fmt.age("2025-03-04", now: now) == "Mar 2025", "an earlier year reads as month and year")
check(Fmt.age("2024-02-29", now: now) == "Feb 2024", "a real leap day is accepted")

let badDate = build("bad-date", "App", date: "2026-02-31")
let badDateChoice = choices([badDate], selected: badDate)
let badDetail = badDateChoice.flavours.first?.detail ?? ""
check(!badDetail.contains("Mar") && !badDetail.contains("today") && badDetail == "1 edition",
      "an invalid build date adds nothing to the flavour detail: \(badDetail)")

let futureDate = build("future-date", "App", date: "2028-01-01")
let futureChoice = choices([futureDate], selected: futureDate)
let futureDetail = futureChoice.flavours.first?.detail ?? ""
check(futureDetail == "1 edition", "a future build date adds nothing to the flavour detail: \(futureDetail)")

// MARK: Gold star belongs only to the exact recommended edition, while flavour sorting stays

let taurusPick = build("taurus-pick", "Taurus 0.60.6", version: "9.1.90", date: "2026-12-10",
                       pick: true, source: "TubeVault")
let taurusBeta = build("taurus-beta", "Taurus (v0.61.0-BETA)", version: "9.1.90", date: "2026-12-15",
                       source: "TubeVault")
let taurusOldBeta = build("taurus-old-beta", "Taurus (v0.60.5-BETA2) IPAVault - Not Patched",
                          version: "9.2.0", date: "2026-12-16", source: "TubeVault")
let spotifyPlain = build("spotify-plain", "Spotify 9.2.0", version: "9.2.0", date: "2026-12-18")
let spotifyBuilds = [spotifyPlain, taurusPick, taurusBeta, taurusOldBeta]
let betaGroup = group(spotifyBuilds, name: "Spotify")
let betaChoice = ConfigureChoices(ctx: AppPageContext(group: betaGroup, build: taurusBeta), now: now)
let taurusFlavour = betaChoice.flavours.first { $0.id == "taurus" }
check(taurusFlavour?.editions.count == 3, "the three Taurus editions stay in one flavour")
check(taurusFlavour?.recommended?.id == "taurus-pick", "only Taurus 0.60.6 is the recommended edition")
let pickedEdition = taurusFlavour?.editions.first { $0.id == "taurus-pick" }
let selectedBetaEdition = taurusFlavour?.editions.first { $0.id == "taurus-beta" }
check(pickedEdition?.isPick == true, "the recommended edition carries the pick")
check(selectedBetaEdition?.isPick == false, "the selected Taurus beta is not a pick")
check(taurusFlavour?.isRecommended(pickedEdition!) == true, "the pick is the recommended edition")
check(taurusFlavour?.isRecommended(selectedBetaEdition!) == false, "a beta in the same flavour is not recommended")
check(betaChoice.currentEdition?.id == "taurus-beta", "the selected Taurus beta stays selected")
check(betaChoice.currentIsRecommended == false, "the page shows no gold star for the selected beta")
let betaDisplayed = betaChoice.displayedEdition(for: taurusFlavour!)
check(betaDisplayed.id == "taurus-beta", "the picker card shows the selected beta")
check(!taurusFlavour!.isRecommended(betaDisplayed), "the picker card shows no gold star for the selected beta")
let betaSplit = betaChoice.split(now: now, calendar: utc)
check(betaSplit.recent.first?.id == "taurus", "the picked flavour still sorts first when a beta is selected")
let pickChoice2 = ConfigureChoices(ctx: AppPageContext(group: betaGroup, build: taurusPick), now: now)
check(pickChoice2.currentIsRecommended, "selecting Taurus 0.60.6 shows the page star")
let pickDisplayed = pickChoice2.displayedEdition(for: pickChoice2.flavours.first { $0.id == "taurus" }!)
check(pickDisplayed.id == "taurus-pick" && taurusFlavour!.isRecommended(pickDisplayed),
      "selecting Taurus 0.60.6 shows the star on the picker and versions")
let plainChoice2 = ConfigureChoices(ctx: AppPageContext(group: betaGroup, build: spotifyPlain), now: now)
check(!plainChoice2.currentIsRecommended, "the plain flavour gets no gold star")

// MARK: Version rows do not repeat Patched, Not patched or Bonus Tweaks

let patched = build("patched-1", "YTKACE 1.2.2 Bonus Tweaks Patched", version: "21.30.1", date: "2026-12-10")
let patchedChoice2 = choices([patched], selected: patched, name: "YouTube")
let patchedEdition = patchedChoice2.flavours.first?.editions.first
let patchedDetails = patchedEdition.map { ConfigureChoices.versionDetails(for: $0, now: now) } ?? ""
func occurrences(_ needle: String, in text: String) -> Int {
    text.lowercased().components(separatedBy: needle.lowercased()).count - 1
}
check(occurrences("Patched", in: patchedDetails) == 1,
      "Patched appears once in version details: \(patchedDetails)")
check(occurrences("Bonus Tweaks", in: patchedDetails) == 1,
      "Bonus Tweaks appears once in version details: \(patchedDetails)")
let betaEditionRow = taurusFlavour?.editions.first { $0.id == "taurus-old-beta" }
let betaRowDetails = betaEditionRow.map { ConfigureChoices.versionDetails(for: $0, now: now) } ?? ""
check(occurrences("Not patched", in: betaRowDetails) == 1,
      "Not patched appears once in version details: \(betaRowDetails)")
check(occurrences("0.60.5 beta 2", in: betaRowDetails) == 1,
      "the Taurus beta version appears once in version details: \(betaRowDetails)")

print("\(checks - failures)/\(checks) picker checks passed")
if failures > 0 { exit(1) }
