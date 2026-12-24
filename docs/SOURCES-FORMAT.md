# Source format: what Feather reads, what FastSign reads

The owner's rule: Feather's source format is the standard, so FastSign must list every app Feather lists. Read from
Feather's own code (claration/Feather at `dcd33d8`, 2026-12-12: `AltSourceKit/Sources/AltSourceKit/Models/ASRepository.swift`,
fetched by `Feather/Views/Sources/SourcesViewModel.swift` through NimbleKit's `NBFetchService`, a plain
`JSONDecoder().decode(ASRepository.self)`), then checked against every public repo listed on fastsign.dev with
`tools/sources-linux/run real`, which decodes each one with that very file.

## The standard ("Feather") shape

An AltStore-style JSON object with an `apps` array. The difference from AltStore is that one bundle ID may appear
many times: older versions as separate entries, tweaked builds, builds for older iOS, other names. AltStore wants
one entry per bundle ID with history in `versions`; Feather doesn't care. Most standard repos use AltStore 1.x
top-level fields (`version`, `versionDate`, `downloadURL`, `size`) and no `versions` at all.

## What Feather reads

Source (top level), all optional unless noted:

| Field | Type | Notes |
| --- | --- | --- |
| `apps` | array | **Required and non-empty**, or the source is refused ("does not contain any apps"). |
| `name`, `identifier`, `subtitle`, `description` | string | |
| `iconURL`, `headerURL`, `website` | URL | Source icon falls back to the first app's icon. |
| `tintColor` | string | Hex. |
| `patreonURL` | string | Empty string tolerated. |
| `featuredApps` | [string] | Bundle IDs. |
| `news` | array | Each needs `identifier`, `title`, `caption`; optional `tintColor`, `imageURL`, `url`, `appID`, `date`, `notify`. |
| `userInfo` | object | `patreonAccessToken`. |

App:

| Field | Type | Notes |
| --- | --- | --- |
| `iconURL` | URL | **Required.** Missing or unreadable fails the whole source. |
| `bundleIdentifier` | string | Optional. An app without one still lists and downloads. |
| `name`, `subtitle`, `description`, `localizedDescription`, `developerName`, `category`, `versionDescription` | string | Blank name shows as "Unknown"; a bundle ID ending in "Beta" adds " (BETA)". |
| `versions` | array | Each needs `version` (string); optional `buildVersion`, `date`, `localizedDescription`, `downloadURL`, `size`, `minOSVersion`. |
| `version`, `downloadURL`, `versionDate`, `date`, `size` | | Top-level fallbacks. |
| `size` | number or numeric string | Both read; anything else ignored. |
| `beta` | bool | Wrong type ignored. |
| `tintColor`, `permissions`, `appPermissions`, `screenshots`, `screenshotURLs` | | `appPermissions.privacy` may be an array or a dictionary. Screenshots aren't decoded at all. |
| `marketplaceID` | string | Non-empty (AltStore PAL) fails the whole source. |

Which build: `versions.first` (not the highest version), else the top-level fields. Dates: ISO 8601, several
`DateFormatter` patterns (which also read unpadded `2026-1-5`) and Unix seconds.

Strictness: decoding is all or nothing. Any field of the wrong type anywhere (an empty `downloadURL`, a
`versionDate` of `"unknown"`, a number where a string belongs, a missing `iconURL`) fails the whole source and
Feather shows nothing from it. Within `versions` only `date` is decoded leniently.

Listing: every entry in `apps` is its own row, across all sources, with no merging by bundle ID, name or link.

Also in AltSourceKit, not a repo format: `ASDeobfuscator`/`ASDecrypt` read ESign's share codes, a list of source
links either as plain lines, base64 (split on `[K$]` or `[M$]`) or `source[...]` XOR-encrypted with ESign's key.
That's an import of several links at once.

## What FastSign reads (Feed/AltSourceParse.swift)

Every field Feather uses to list and install an app: `name`, `bundleIdentifier`, `developerName`, `iconURL`,
`versions[]` (`version`, `buildVersion`, `date`, `downloadURL`, `size`, `minOSVersion`) and the top-level
fallbacks. News, featured apps, permissions and screenshots are ignored.

- Tolerant where Feather is strict: one bad app or field skips that app (counted on the source's page), never the
  source. Strings, numbers and numeric strings are read wherever either makes sense. `iconURL` is optional.
- Every entry is a build. The same bundle ID listed again stays another build; only the same download link listed
  twice is kept once.
- A source's page shows one row per app and build line (the catalogue rule): tweaks are lines of their own, a
  line's newest version is its row and what Get installs, and an update never moves to another line. Older
  versions and builds on the same line join the catalogue behind that row.
- Dates: ISO 8601, unpadded `2026-1-5` and Unix seconds become `yyyy-MM-dd`; anything else is left blank rather than
  sorting above real dates.
- A minimum iOS written into the name ("YouTube Plus (iOS15+)", "(No Plugins, iOS 16)") fills in a missing
  `minOSVersion`, so pre-flight can warn before the download.
- From `versions`, the highest version (then build number, then date), not the first.

## Big sources

Some sources are 300 MB, so nothing here may depend on the size of one: up to 512 MB (`SourceRules.maxBytes`) it has to
add, refresh and open without a stutter, on a phone with 4 GB of memory.

- The file is downloaded to disk and stays there. It's mapped (`SourceFile`), which iOS doesn't count as FastSign's memory.
- `SourceScan` finds each app in it, then `SourceParse` decodes a few hundred KB of apps at a time on every core.
- Descriptions stay in the file. A page reads and cleans the one it shows (`SourceWords`).
- Names go through many patterns. `PlainText` rules most of them out first, without changing any result.
- A regroup only works out the apps whose builds changed (`Grouping.pass`), and lets go of the old ones off the main actor.
- What the source screens show (`SourcePage`) is worked out with the groups, never while drawing. Lists grow as they're
  scrolled, and searches run off the main actor.
- A big download is asked for less often (`RefreshRules.age`). Pull to refresh always asks.

`-FSStalls YES` (DEBUG) logs every time the main thread was busy for over 50 ms, and FastSign's memory.

## Not copied, on purpose

| Feather does | FastSign | Why |
| --- | --- | --- |
| Lists apps with no `bundleIdentifier` | Skips them | Install records, updates, Customise and Open all key on the bundle ID. Reading it from the IPA after download would need engine work. |
| Downloads `http://` links | Skips them | Plain HTTP downloads can be swapped in transit; iOS's own ATS rules agree. |
| Refuses a source over one bad field | Skips just that app | One broken app never hides a whole source. |
| `versions.first` is the build | Highest version | Sources don't always sort newest first. |
| AltStore PAL fails the whole source | Skips those apps | Their downloads are Apple marketplace packages, not IPAs. |
| One row per entry | One row per build line | The catalogue rule; the other entries are still builds. |
| ESign share codes in Add Source | Not supported | An import of several links, not a source format, and it needs ESign's XOR key. |

## Checking

`tools/sources-linux/run real` fetches the repos in `tools/sources-linux/real-sources.txt` once into
`.ios-cache/source-samples` (never committed), decodes each with Feather's pinned `ASRepository.swift` (fetched into
`.ios-cache/feather-ref`, SwiftUI's `Color` shimmed) and with FastSign's parser, and prints counts per source:
Feather's apps, FastSign's builds and rows, builds hidden behind a newer one on their line, and apps Feather offers
that FastSign lacks, with the reason. It fails when an app Feather offers is missing for a reason not in the table
above.
