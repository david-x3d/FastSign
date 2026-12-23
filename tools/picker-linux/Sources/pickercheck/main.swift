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
           buildNumber: String? = nil, sha: String? = nil, size: Int64 = 1024,
           downloadURL: String? = nil) -> CatalogueBuild {
    let facts: BuildFacts? = (buildNumber != nil || sha != nil) ? BuildFacts(build: buildNumber, sha256: sha) : nil
    return CatalogueBuild(rawName: raw, bundleID: "com.example.app", developer: "Dev", version: version,
                          date: date, size: size, minOS: minOS,
                          downloadURL: URL(string: downloadURL ?? "https://example.com/\(id).ipa")!,
                          sourceName: source, sourceURL: nil, appURL: nil,
                          pickNote: pick ? "Recommended" : nil, feedID: id, displayName: "App",
                          facts: facts)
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


// MARK: Verified identical SHA-256 merging

let shaA = String(repeating: "a", count: 64)
let shaB = String(repeating: "b", count: 64)
let shaAUpper = String(repeating: "A", count: 64)

let mergePick = build("merge-pick", "YTKACE 1.2.2 Patched", version: "21.50.4", date: "2026-12-10",
                      pick: true, source: "TubeVault", buildNumber: "55", sha: shaA, size: 164_000_000)
let mergeAlt = build("merge-alt", "YTKACE 1.2.2 Patched", version: "21.50.4", date: "2026-12-10",
                     source: "OtherRepo", buildNumber: "55", sha: shaAUpper, size: 164_000_000)
let mergeOther = build("merge-other", "YTKACE 1.2.2 Not patched", version: "21.50.4", date: "2026-12-09",
                       source: "TubeVault", sha: shaB, size: 150_000_000)
let mergeGroup = group([mergePick, mergeAlt, mergeOther], name: "YouTube")
let mergeChoices = ConfigureChoices(ctx: AppPageContext(group: mergeGroup, build: mergeAlt), now: now)
let mergeFlavour = mergeChoices.flavours.first { $0.id == "ytkace" }
let mergedEdition = mergeFlavour?.editions.first { $0.builds.contains { $0.id == "merge-alt" } }
check(mergeFlavour?.editions.count == 2, "two valid hashes become two version groups, not three rows")
check(mergeFlavour?.detail.hasPrefix("2 editions") == true, "flavour count counts groups: \(mergeFlavour?.detail ?? "-")")
check(mergeFlavour?.versionCountLabel == "2 copies", "version button counts merged groups: \(mergeFlavour?.versionCountLabel ?? "-")")
check(mergedEdition?.builds.count == 2, "identical valid hashes merge inside the flavour")
check(mergedEdition?.build.id == "merge-alt", "selected exact build ID stays the representative")
check(mergedEdition?.build.downloadURL.absoluteString == "https://example.com/merge-alt.ipa",
      "selected exact download URL is preserved")
check(mergedEdition?.id == "merge-alt", "merged edition id is the selected exact ID")
check(mergedEdition?.isPick == true, "merged row keeps the recommended status of its pick member")
check(mergeFlavour?.isRecommended(mergedEdition!) == true, "merged row stays the recommended edition")
check(mergeChoices.currentIsRecommended == true, "page picks the recommended status for the merged row")
check(mergeChoices.currentEdition?.build.id == "merge-alt", "current edition resolves by selected exact ID")
let mergeRows = mergeChoices.versionRows(for: mergeFlavour!)
let mergeAltRow = mergeRows.first { $0.isCurrent }
check(mergeAltRow?.appVersion == "21.50.4", "row first line carries app version: \(mergeAltRow?.appVersion ?? "-")")
check(mergeAltRow?.size == "164 MB", "row right side carries size: \(mergeAltRow?.size ?? "-")")
check(mergeAltRow?.isRecommended == true, "recommended star stays on merged row")
check(mergeAltRow?.isCurrent == true, "current tick stays on merged row")
check(mergeAltRow?.source == nil, "source hidden on a merged row that does not collide")
let mergeSources = mergeAltRow?.sources ?? []
check(mergeSources.count == 2, "merged row keeps both selectable sources")
check(mergeSources.first?.build.id == "merge-alt" && mergeSources.first?.isCurrent == true,
      "selected source comes first and is marked current")
check(mergeSources.contains { $0.build.id == "merge-pick" && !$0.isCurrent && $0.build.downloadURL.absoluteString == "https://example.com/merge-pick.ipa" },
      "alternate source keeps its exact ID and URL")
check(Set(mergeSources.map { $0.label }).count == 2, "source choices have distinct labels: \(mergeSources.map { $0.label })")
let mergeTech: [String: String] = Dictionary(uniqueKeysWithValues: (mergeAltRow?.technical ?? []).map { item in (item.label, item.value) })
check(mergeTech["Build ID"] == "merge-alt", "technical details carry exact selected build ID")
check(mergeTech["SHA-256"] == shaAUpper, "technical details carry the full provided SHA-256")
check(mergeTech["Build number"] == "55", "technical details carry internal build number")
check(mergeTech["Download URL"] == "https://example.com/merge-alt.ipa", "technical details carry exact URL")
check(mergeAltRow?.secondaryLine.contains("Patched") == true, "meaningful Patched mark stays on second line")
check(mergeAltRow?.secondaryLine.contains("Build") == false, "redundant build IDs stay off the second line")
check(mergeAltRow?.secondaryLine.contains("TubeVault") == false && mergeAltRow?.secondaryLine.contains("OtherRepo") == false,
      "source names stay off the row when not needed")

let mergePickChoices = ConfigureChoices(ctx: AppPageContext(group: mergeGroup, build: mergePick), now: now)
let mergePickRow = mergePickChoices.versionRows(for: mergePickChoices.currentFlavour!).first { $0.isCurrent }
check(mergePickChoices.currentEdition?.build.id == "merge-pick", "selecting the pick keeps its exact ID")
check(mergePickRow?.isRecommended == true && mergePickRow?.isCurrent == true, "selecting the pick shows both star and tick")
check(mergePickRow?.sources.first?.build.id == "merge-pick", "selected pick is first in source choices")

// A verified alternate selected through long press resolves to that exact upload after rebuilding.
let alternatePick = mergeSources.first { !$0.isCurrent }!.build
let afterAlternate = ConfigureChoices(ctx: AppPageContext(group: mergeGroup, build: alternatePick), now: now)
let afterAlternateRow = afterAlternate.versionRows(for: afterAlternate.currentFlavour!).first { $0.isCurrent }
check(afterAlternate.currentEdition?.build.id == "merge-pick", "alternate selection keeps its exact ID")
check(afterAlternateRow?.edition.build.downloadURL.absoluteString == "https://example.com/merge-pick.ipa",
      "alternate selection keeps its exact URL")
check(afterAlternateRow?.isRecommended == true, "alternate copy of the recommended file stays recommended")

// MARK: Unknown or invalid hashes never merge

let badHashes: [String?] = [nil, "", String(repeating: "a", count: 63), String(repeating: "a", count: 65),
                            String(repeating: "g", count: 64), String(repeating: "a", count: 32),
                            " " + String(repeating: "a", count: 64), String(repeating: "a", count: 64) + " "]
for (i, bad) in badHashes.enumerated() {
    let one = build("bad-a-\(i)", "YTKACE 1.2.2", version: "1.0", source: "Store", sha: bad)
    let two = build("bad-b-\(i)", "YTKACE 1.2.2", version: "1.0", source: "Store", sha: bad)
    let c = choices([one, two], selected: one, name: "YouTube")
    check(c.flavours.first?.editions.count == 2, "unknown or invalid hash \(i) keeps distinct rows")
    check(c.flavours.first?.editions.allSatisfy { $0.builds.count == 1 } == true,
          "unknown or invalid hash \(i) never forms a merged row")
}

// Same valid SHA-256 in different flavours stays separate.
let crossOne = build("cross-a", "YTKACE 1.2.2", version: "1.0", source: "Store", sha: shaA)
let crossTwo = build("cross-b", "YTPlus 1.2.2", version: "1.0", source: "Store", sha: shaA)
let crossChoice = choices([crossOne, crossTwo], selected: crossOne, name: "YouTube")
check(crossChoice.flavours.count == 2, "same hash across flavours keeps two flavours")
check(crossChoice.flavours.allSatisfy { $0.editions.count == 1 && $0.editions[0].builds.count == 1 } == true,
      "same hash never merges across flavours")

// A single merged group still exposes its alternate source.
let singleMergedGroup = group([mergePick, mergeAlt], name: "YouTube")
let singleMerged = ConfigureChoices(ctx: AppPageContext(group: singleMergedGroup, build: mergeAlt), now: now)
let singleMergedFlavour = singleMerged.currentFlavour
check(singleMergedFlavour?.editions.count == 1, "two identical uploads count as one version group")
check(singleMergedFlavour?.versionCountLabel == "1 version", "single merged group counts one version")
check(singleMerged.showsEditions == true, "a single merged group remains choosable for alternate sources")

// MARK: Safe defaults with merged hashes

let unrunPick = build("unrun-pick", "YTKACE 1.2.2 Patched", version: "1.0", date: "2026-01-02", minOS: "26",
                      pick: true, source: "Store", sha: shaA)
let runAlt = build("run-alt", "YTKACE 1.2.2 Patched", version: "1.0", date: "2026-01-01", minOS: "17",
                   source: "Store", sha: shaA)
let plainCurrent = build("plain-current", "Spotify 9.0", version: "9.0", date: "2026-01-03", source: "Store")
let safeGroup = group([plainCurrent, unrunPick, runAlt], name: "Spotify")
let safeChoice = ConfigureChoices(ctx: AppPageContext(group: safeGroup, build: plainCurrent), now: now)
let safeFlavour = safeChoice.flavours.first { $0.id == "ytkace" }
check(safeFlavour?.editions.count == 1, "unrunnable pick and runnable copy merge by hash")
check(safeFlavour?.best.build.id == "run-alt", "runnable copy is the safe merged default: \(safeFlavour?.best.id ?? "-")")
check(safeFlavour?.best.isPick == true, "merged default still carries recommended status")
check(safeFlavour?.isRecommended(safeFlavour!.best) == true, "merged default still shows the exact row star")
let safeRow = safeChoice.versionRows(for: safeFlavour!).first
check(safeRow?.isRecommended == true, "merged row shows star even when runnable copy is representative")
check(AppGroup.runsHere(safeRow!.edition.build), "merged default runs on this iPhone")

let unrunPlain = build("unrun-plain", "YTKACE 1.2.2", version: "1.0", date: "2026-01-02", minOS: "26",
                       source: "Store", sha: shaB)
let runnablePlain = build("runnable-plain", "YTKACE 1.2.2", version: "1.0", date: "2026-01-01", minOS: "17",
                          source: "Store", sha: shaB)
let safePlainGroup = group([plainCurrent, unrunPlain, runnablePlain], name: "Spotify")
let safePlain = ConfigureChoices(ctx: AppPageContext(group: safePlainGroup, build: plainCurrent), now: now)
let safePlainFlavour = safePlain.flavours.first { $0.id == "ytkace" }
check(safePlainFlavour?.best.build.id == "runnable-plain",
      "merged group without pick defaults to runnable copy: \(safePlainFlavour?.best.id ?? "-")")

// MARK: Version row content hides noise and shows variants

AppGroup.deviceOS = "17.0"
let rowBuild = build("row-taurus", "Taurus (v0.60.5-BETA2) Patched iOS 16+", version: "9.2.10",
                     date: "2026-12-19", minOS: "17", source: "TubeVault", sha: shaA, size: 164_000_000)
let rowChoices = choices([rowBuild], selected: rowBuild, name: "Spotify")
let singleRow = rowChoices.versionRows(for: rowChoices.currentFlavour!).first
check(singleRow?.appVersion == "9.2.10", "first line is app version")
check(singleRow?.tweakVersion == "0.60.5 beta 2", "second line starts with tweak version: \(singleRow?.tweakVersion ?? "-")")
check(singleRow?.marks.contains("Patched") == true, "second line carries meaningful patched mark")
check(singleRow?.age == "yesterday", "second line carries age: \(singleRow?.age ?? "-")")
check(singleRow?.secondaryLine == "0.60.5 beta 2 · Patched · yesterday",
      "second line is clean: \(singleRow?.secondaryLine ?? "-")")
check(singleRow?.incompatibleOS == nil, "compatible OS requirement is hidden")
check(singleRow?.secondaryLine.contains("iOS") == false, "compatible OS text stays off second line")
check(singleRow?.source == nil, "single source name is hidden")
check(singleRow?.secondaryLine.contains("TubeVault") == false && singleRow?.secondaryLine.contains("Build") == false,
      "redundant source and build ID stay hidden")
check(singleRow?.isRecommended == false, "non-pick row has no star")
let rowTech: [String: String] = Dictionary(uniqueKeysWithValues: (singleRow?.technical ?? []).map { item in (item.label, item.value) })
check(rowTech["SHA-256"] == shaA && rowTech["Build ID"] == "row-taurus", "technical details remain available on long press")

let plainBuild = build("row-plain", "Spotify 9.2.10", version: "9.2.10", date: "2026-12-19", source: "TubeVault")
let plainChoices = choices([plainBuild], selected: plainBuild, name: "Spotify")
let plainRow = plainChoices.versionRows(for: plainChoices.currentFlavour!).first
check(plainRow?.tweakVersion == nil, "plain app has no tweak version")
check(plainRow?.marks.isEmpty == true, "plain app has no invented marks")
check(plainRow?.secondaryLine == "yesterday", "plain app second line is just age: \(plainRow?.secondaryLine ?? "-")")

let highBuild = build("row-high", "YTKACE 1.2.2 iOS 18+", version: "1.0", date: "2026-12-19", minOS: "18", source: "Store")
let highChoices = choices([highBuild], selected: highBuild, name: "YouTube")
let highRow = highChoices.versionRows(for: highChoices.currentFlavour!).first
check(highRow?.incompatibleOS == "Needs iOS 18+", "incompatible OS requirement shows in amber text field: \(highRow?.incompatibleOS ?? "-")")
check(highRow?.secondaryLine.contains("iOS") == false, "raw compatible marker remains separate from second line")
check(highRow?.secondaryLine.contains("Needs iOS") == false, "incompatible requirement is not duplicated in second line")

let patchedOne = build("marks-patched", "YTKACE 1.2.2 Patched", version: "1.0", date: "2026-12-19", source: "Store", sha: shaA)
let patchedTwo = build("marks-not", "YTKACE 1.2.2 Not patched", version: "1.0", date: "2026-12-19", source: "Store", sha: shaB)
let marksChoices = choices([patchedOne, patchedTwo], selected: patchedOne, name: "YouTube")
let marksRows = marksChoices.versionRows(for: marksChoices.currentFlavour!)
check(marksRows.count == 2, "patched and not patched stay separate rows")
check(marksRows.contains { $0.marks.contains("Patched") } == true, "patched row says Patched")
check(marksRows.contains { $0.marks.contains("Not patched") } == true, "unpatched row says Not patched")
check(marksRows.allSatisfy { $0.source == nil }, "same source hidden when marks already distinguish rows")

let sourceOne = build("source-one", "YTKACE 1.2.2", version: "1.0", date: "2026-12-19", source: "StoreA", sha: shaA)
let sourceTwo = build("source-two", "YTKACE 1.2.2", version: "1.0", date: "2026-12-19", source: "StoreB", sha: shaB)
let sourceChoices = choices([sourceOne, sourceTwo], selected: sourceOne, name: "YouTube")
let sourceRows = sourceChoices.versionRows(for: sourceChoices.currentFlavour!)
check(sourceRows.count == 2, "different hashes stay separate even with same labels")
check(sourceRows.allSatisfy { $0.source != nil } == true, "source appears when it distinguishes rows: \(sourceRows.map { $0.source ?? "-" })")
check(sourceRows.contains { $0.secondaryLine.contains("StoreA") } && sourceRows.contains { $0.secondaryLine.contains("StoreB") },
      "distinguishing sources appear in second lines")

let sameSourceOne = build("same-one", "YTKACE 1.2.2", version: "1.0", date: "2026-12-19", source: "Store", sha: shaA)
let sameSourceTwo = build("same-two", "YTKACE 1.2.2", version: "1.1", date: "2026-12-19", source: "Store", sha: shaB)
let sameSourceChoices = choices([sameSourceOne, sameSourceTwo], selected: sameSourceOne, name: "YouTube")
let sameSourceRows = sameSourceChoices.versionRows(for: sameSourceChoices.currentFlavour!)
check(sameSourceRows.count == 2, "different app versions stay separate")
check(sameSourceRows.allSatisfy { $0.source == nil }, "identical source names are hidden")

let buildNoOne = build("bno-one", "YTKACE 1.2.2", version: "1.0", date: "2026-12-19", source: "Store",
                       buildNumber: "10", sha: shaA)
let buildNoTwo = build("bno-two", "YTKACE 1.2.2", version: "1.0", date: "2026-12-19", source: "Store",
                       buildNumber: "11", sha: shaB)
let buildNoChoices = choices([buildNoOne, buildNoTwo], selected: buildNoOne, name: "YouTube")
let buildNoRows = buildNoChoices.versionRows(for: buildNoChoices.currentFlavour!)
check(buildNoRows.count == 2, "same visible fields still keep distinct hashes")
check(buildNoRows.allSatisfy { $0.source == nil }, "same source stays hidden even in a collision")
check(buildNoRows.contains { $0.marks.contains("Build 10") } && buildNoRows.contains { $0.marks.contains("Build 11") },
      "build numbers appear only when needed to distinguish variants: \(buildNoRows.map(\.marks))")
check(buildNoRows.allSatisfy { $0.secondaryLine.contains("Option") == false }, "fallback option labels are not used when facts differ")

let sameHashSourceA = build("dup-source-a", "YTKACE 1.2.2", version: "1.0", date: "2026-12-19",
                            source: "TubeVault", sha: shaA, downloadURL: "https://example.com/a.ipa")
let sameHashSourceB = build("dup-source-b", "YTKACE 1.2.2", version: "1.0", date: "2026-12-19",
                            source: "TubeVault", sha: shaA, downloadURL: "https://example.com/b.ipa")
let dupSourceChoices = choices([sameHashSourceA, sameHashSourceB], selected: sameHashSourceA, name: "YouTube")
let dupSourceRow = dupSourceChoices.versionRows(for: dupSourceChoices.currentFlavour!).first
let dupLabels = dupSourceRow?.sources.map(\.label) ?? []
check(dupSourceRow?.sources.count == 2, "merged uploads from the same repo keep both source choices")
check(Set(dupLabels).count == 2, "same-name source choices get unique labels: \(dupLabels)")
check(dupLabels.allSatisfy { $0.hasPrefix("TubeVault") }, "disambiguated source labels keep the source name")

// MARK: One row per version, the others named by how they differ

func tweaked(_ id: String, _ raw: String, minOS: String?, tweaks: [String]?, source: String, size: Int64, version: String = "459.1.0",
             date: String = "2026-12-19", url: String? = nil) -> CatalogueBuild {
    CatalogueBuild(rawName: raw, bundleID: "com.example.app", developer: "Dev", version: version, date: date, size: size, minOS: minOS,
                   downloadURL: URL(string: url ?? "https://\(source.lowercased()).example/\(id).ipa")!, sourceName: source, sourceURL: nil, appURL: nil,
                   pickNote: nil, feedID: id, displayName: "App", facts: BuildFacts(tweaks: tweaks))
}
let ryuk = [
    tweaked("r15", "RyukGram (iOS 15)", minOS: "15.0", tweaks: ["RyukGram", "FLEXing"], source: "Ryuk", size: 360_900_000),
    tweaked("r16", "RyukGram (iOS 16)", minOS: "16.0", tweaks: ["RyukGram", "FLEXing"], source: "Ryuk", size: 366_800_000),
    tweaked("rfull", "RyukGram", minOS: "16.3", tweaks: ["RyukGram", "FLEXing"], source: "Ryuk", size: 411_200_000),
    tweaked("vault", "App (RyukGram 2.1.0)", minOS: "15.0", tweaks: ["RyukGram"], source: "ipavault", size: 399_500_000),
    tweaked("again", "App (RyukGram 2.1.0)", minOS: "15.0", tweaks: ["RyukGram"], source: "ipavault", size: 287_000_000, version: "410.1.0"),
    tweaked("old", "RyukGram", minOS: "16.3", tweaks: ["RyukGram"], source: "Ryuk", size: 409_000_000, version: "458.0.0", date: "2026-12-10"),
]
let ryukChoices = choices(ryuk, selected: ryuk[0])
let ryukGroups = ryukChoices.currentFlavour.map(ryukChoices.versionGroups) ?? []
check(ryukGroups.map(\.id) == ["459.1.0", "458.0.0", "410.1.0"], "one row per version, newest first: \(ryukGroups.map(\.id))")
check(ryukGroups.first?.lead.edition.id == "rfull", "a copy made for an older iOS doesn't lead: \(ryukGroups.first?.lead.edition.id ?? "-")")
let ryukTitles = Dictionary(uniqueKeysWithValues: (ryukGroups.first?.copies ?? []).map { ($0.id, $0.title) })
check(ryukTitles == ["r15": "For iOS 15", "r16": "For iOS 16", "vault": "RyukGram 2.1.0, without FLEXing"], "copies say how they differ: \(ryukTitles)")
check(ryukGroups.first?.copiesLabel == "3 other copies" && ryukGroups.first?.holdsCurrent == true, "the count, and the one in use is among them")
check(ryukGroups.last?.copies.isEmpty == true, "a version with one copy has nothing to fold")
check(ryukChoices.currentFlavour?.versionCountLabel == "3 versions", "the button counts versions")
check(ryukChoices.currentFlavour?.best.id == ryukGroups.first?.lead.edition.id, "the card and the list lead with the same copy")

let plainCopies = [tweaked("p1", "App", minOS: "15.0", tweaks: nil, source: "One", size: 100_000_000, version: "1.0"),
                   tweaked("p2", "App", minOS: "15.0", tweaks: nil, source: "Two", size: 120_000_000, version: "1.0"),
                   tweaked("p3", "App", minOS: "15.0", tweaks: nil, source: "One", size: 100_000_000, version: "1.0", url: "https://one.example/a.ipa"),
                   tweaked("p4", "App", minOS: "15.0", tweaks: nil, source: "One", size: 100_000_000, version: "1.0", url: "https://one.example/b.ipa")]
let plainGroup = choices(plainCopies, selected: plainCopies[0]).currentFlavour.map(choices(plainCopies, selected: plainCopies[0]).versionGroups)?.first
check(plainGroup?.copies.contains { $0.title == "From Two" } == true, "nothing else to say: where it's from")
check(Set(plainGroup?.copies.map { "\($0.title)|\($0.detail)|\($0.row.size)" } ?? []).count == 3, "no two copies read alike: \(plainGroup?.copies.map { $0.title + "|" + $0.detail } ?? [])")
check(choices(plainCopies, selected: plainCopies[0]).currentFlavour?.versionCountLabel == "4 copies", "one version with four copies counts copies")

let patchedPair = [tweaked("n", "Foo (1.0 - Not Patched)", minOS: "15.0", tweaks: ["Foo"], source: "One", size: 1, version: "2.0"),
                   tweaked("y", "Foo (1.0 - Patched)", minOS: "15.0", tweaks: ["Foo"], source: "One", size: 2, version: "2.0")]
let patchedGroup = choices(patchedPair, selected: patchedPair[0]).currentFlavour.map(choices(patchedPair, selected: patchedPair[0]).versionGroups)?.first
check(["Patched", "Not patched"].contains(patchedGroup?.copies.first?.title ?? ""), "patched or not is the difference: \(patchedGroup?.copies.first?.title ?? "-")")

func onlyCopy(_ lead: String, _ other: String) -> String {
    let pair = [tweaked("lead", lead, minOS: "16.0", tweaks: ["Foo"], source: "One", size: 1, version: "2.0"),
                tweaked("other", other, minOS: "15.0", tweaks: ["Foo"], source: "One", size: 2, version: "2.0")]
    let list = choices(pair, selected: pair[0])
    // The same iOS, so only the names differ.
    let edition = { (id: String) in list.flavours.flatMap(\.editions).first { $0.id == id }! }
    var same = edition("other").build
    same.minOS = "16.0"
    return ConfigureChoices.differences(.init(build: same, label: "", detail: "", nameLabel: edition("other").nameLabel, builds: [same]),
                                        from: edition("lead"), tweak: "Foo").joined(separator: ", ")
}
let lower = [tweaked("a", "App", minOS: "17.0", tweaks: nil, source: "One", size: 1, version: "3.0"),
             tweaked("b", "App", minOS: "15.0", tweaks: nil, source: "Two", size: 2, version: "3.0")]
let lowerGroup = choices(lower, selected: lower[0]).currentFlavour.map(choices(lower, selected: lower[0]).versionGroups)?.first
check(Set(["Works from iOS 15", "Works from iOS 17"]).contains(lowerGroup?.copies.first?.title ?? ""), "only the lowest iOS differs: \(lowerGroup?.copies.first?.title ?? "-")")
check(onlyCopy("Foo (1.0) - Patched", "Foo (1.0)") == "Not marked as patched", "the lead says patched, this doesn't: \(onlyCopy("Foo (1.0) - Patched", "Foo (1.0)"))")
check(onlyCopy("X (Foo 1.0)", "Twitter (Foo 1.0)") == "Named Twitter", "old and new app names: \(onlyCopy("X (Foo 1.0)", "Twitter (Foo 1.0)"))")
check(onlyCopy("App (Foo 1.0)", "Foo (1.0)") == "", "a title that is the tweak's name says nothing new")

print("\(checks - failures)/\(checks) picker checks passed")
if failures > 0 { exit(1) }
