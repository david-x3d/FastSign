# Updating FastSign itself

A new build of FastSign is just another IPA, installed over the old one. Whether the user keeps their certificates,
Library and settings comes down to one rule. Since branch `self-update` (2026-12-15) FastSign can also do this itself:
sign a newer FastSign with the user's certificate and install it over the running copy. **Built and checked on Linux
and in the iOS build, not yet tested on a device.** Where update IPAs come from is pluggable and not decided.

## The rule

The new build must have **the same bundle ID and the same team** as the copy on the iPhone.

- Same bundle ID and team: iOS treats it as an update. The app container (Application Support, UserDefaults) and the
  Keychain items stay. Certificates, the Library, remembered options and the install ledger all survive.
- Different team, same bundle ID: iOS refuses the install ("Unable to Install", the MismatchedApplicationIdentifier
  case). The user has to delete FastSign first, which deletes everything above. Their certificate files are gone
  unless they kept the originals.
- Different bundle ID: iOS installs it as a second app with an empty container. The old copy keeps working, with all its
  data, until it's deleted.
- Same team, but a different application-identifier (an explicit App ID profile for another ID): installd refuses the
  upgrade too.

## Where the data lives

| What | Where | Survives an update | Survives a delete |
|---|---|---|---|
| Certificates (p12, profile) | Application Support/FastSign/Certificates | Yes | No |
| Certificate passwords | Keychain, service per certificate | Yes | Usually not; don't rely on it |
| Library, options, ledger | UserDefaults and Documents | Yes | No |
| Self-update record | Application Support/FastSign/self-update.json | Read once at the next launch | No |

## FastSign updating itself

### The flow

1. **Offer.** Settings shows "Update FastSign" only when an update source is configured (below). The row shows the
   offered version in Mono, "Up to date", or one plain line when the source can't be read.
2. **Checks before anything happens** (`LiveEngine.selfUpdateReadiness`):
   - Certificate: the one FastSign is signed with, if it's one of the user's (its leaf is in FastSign's embedded
     profile; the profile UUID breaks a tie), and usable. Else the active certificate.
   - Team: if that certificate's team isn't FastSign's, an alert says iOS will refuse it and what deleting FastSign
     would cost. Nothing is installed.
   - application-identifier: wildcard profiles give `TEAM.<running bundle ID>`; an explicit profile for another ID
     would be refused by installd, so it's explained the same way.
3. **The normal install screen**, titled FastSign, subtitle "Update to 1.2 (7)", with the line "FastSign will close
   to finish the update." Download (sha256 checked when the source gives one), sign, verify, Apple's prompt.
4. **Signing** (`SignPipeline` with `SelfUpdate.Target`):
   - Refused unless the IPA is FastSign (executable `FastSign` plus the `fastsign` scheme or the check queries) and
     newer than the running build (marketing version, then build number). Never a downgrade.
   - Options are forced: the running bundle ID (`Bundle.main`), URL schemes kept, nothing customised.
   - Info.plist (`SelfUpdate.rewriteInfo`, inside `InfoPlistEditor.apply`): `CFBundleIdentifier` is the running one;
     `BGTaskSchedulerPermittedIdentifiers` start with it whatever prefix the IPA came with (H-dev4, B42); any
     check-scheme URL entry is removed (FastSign must never answer its own fsckNN); `fastsign://` is there;
     `LSApplicationQueriesSchemes` has fsck00 to fsck19.
   - Entitlements (`SelfUpdate.pinEntitlements`): the running build's signed `keychain-access-groups` first and in
     order (the first is the default Keychain group) and its App Groups, where the profile allows them. What can't be
     kept is logged. FastSign has no App Groups today.
   - No check scheme and no App Group ledger entry for FastSign.
5. **Serve and hand off** (`InstallRun`): a pending record is saved before Apple's prompt opens. The InstallWatch
   timeout isn't used for FastSign itself. When FastSign's local server has sent every byte, FastSign hands off
   (below). The old process never reports Done.
6. **Next launch** (`SelfUpdateModel.readPendingAtLaunch`): the record is read and cleared. Running the record's new
   version: "FastSign updated. Now on 1.2 (7). Your certificates and apps are still here." Still the old version:
   "FastSign wasn't updated. It's still on 1.0 (1). Try again from Settings." with Copy Log. Anything else, or a record
   older than a day: nothing. DEBUG builds always offer Copy Log (the old run's install log up to the hand-off). The
   "Install didn't finish" notice is not shown for a self-update.

### The hand-off (change this after device tests)

iOS 26+ stages an update to a running app until it exits: a pymobiledevice3 install hung until FastSign was killed,
then finished in 11 s. Before 26, iOS may simply kill FastSign during the install. The open question is whether
installd downloads the whole IPA from FastSign's server first and only defers the last step.

The design assumes it does (hypothesis A) and covers the other case (B) as far as a local server can:

| Signal | What FastSign does |
|---|---|
| Server: every byte sent (`LocalServer` `.finished`) | Record stage `sent`, then after `settle` (1.5 s) the hand-off action |
| Default action `suspend-exit` | Home Screen (`UIApplication.shared.perform(#selector(NSXPCConnection.suspend))`), then `exit(0)` after `exitDelay` (1 s) |
| Apple's prompt answered, iOS shows install progress for FastSign, no request for 8 s | Hypothesis B: Home Screen only (never exit, the server must keep serving; the silent-audio keep-alive keeps the process up), keep watching. No Cancel |
| Bytes missing and none for 8 s | Same: Home Screen only, keep serving; stall limit 120 s instead of 60 s |
| Handed off but still running after 600 s | "FastSign didn't update", close it from the app switcher |
| Any failure or Cancel | Record cleared, normal failure screen |

Everything about the action lives in `SelfUpdate.HandOff` (defaults, per-iOS `standard(iOSMajor:)`) and
`InstallRun.scheduleHandOff`. DEBUG launch arguments override it without a rebuild.

### Where updates come from (pluggable)

`SelfUpdateLive.configuredSource`, first match wins:

1. DEBUG builds: `-FSSelfUpdate <value>`, where value is an http(s) link to an IPA (no version until it's
   downloaded; the pipeline still refuses anything not newer), an http(s) link ending `.json` (a feed), a `file://`
   URL inside FastSign's container, or a path relative to it such as `Documents/FastSign.ipa`. Anything outside the
   container is refused. http is allowed here for LAN tests.
2. Release builds: the Info.plist key `FSSelfUpdateFeedURL` (https only). **Not set**: hosting isn't decided, so the
   Settings row is hidden in release builds.

Feed JSON (`SelfUpdate.parseFeed`): `{"version": "1.2", "build": "7", "url": "FastSign-1.2.ipa", "size": 7201159,
"sha256": "<64 hex>"}`. `url` may be relative to the feed and must be https. The IPA can be unsigned or signed by
anyone: FastSign signs it again. It should be built by `bin/build` (the iOS 27.1 SDK stamp), or the updated FastSign
runs in the pre-26 compatibility look.

### DEBUG launch arguments

| Argument | Effect |
|---|---|
| `-FSSelfUpdate <link, feed, file URL or path>` | Update source (above) |
| `-FSSelfUpdateAuto YES` | Check and start the update 1.5 s after launch |
| `-FSSelfUpdateSHA256 <hex>` | Expected hash of the downloaded IPA |
| `-FSSelfUpdateAllowSame YES` | Allow reinstalling the same version (hand-off tests) |
| `-FSSelfUpdateHandOff suspend-exit\|suspend\|exit\|stay` | Hand-off action; `stay` does nothing, so you can swipe FastSign away yourself |
| `-FSSelfUpdateSettle <s>` | Wait after the last byte before acting (default 1.5) |
| `-FSSelfUpdateExitDelay <s>` | Home Screen to exit for `suspend-exit` (default 1) |

Saved copies of these keys are dropped at launch like the other launch keys.

### Code map

- `Engine/SelfUpdate.swift`: every decision, pure Foundation, checked in `tools/engine-linux` (SelfUpdateTests.swift).
- `Engine/SelfUpdateLive.swift`: the running copy (signed entitlements read from its own executable, profile), the
  source, the hand-off overrides, the `SelfUpdating` protocol.
- `Engine/LiveEngine.swift`: `selfUpdateReadiness`, `installSelf`.
- `Engine/InstallRun.swift`: no check scheme, pending record, hand-off, stall and progress fallbacks.
- `Views/Model/SelfUpdateModel.swift`: the Settings row state, the relaunch notice, `AppModel.prepareSelfUpdate`.
- `bin/selfupdate-test`: host-side test helper.

## Device test plan

Before you start: iPhone unlocked, on the same Wi-Fi as the computer, iOS 26 or 27. Background App Refresh on.

1. **Install the branch build.** `bin/ship`. FastSign opens. Settings,
   About shows `1.0 (1)`. Note how many certificates and Library apps you have.
2. **Serve an update.** `bin/selfupdate-test --no-build` (bin/ship just built it). It prints the update version
   (`1.0 (1.MMDDHHMM)`), its sha256, two launch commands, and serves for 15 minutes on the LAN address only.
3. **Launch with the update source** using the first printed command
   (`bin/dev developer dvt launch ... "<bundle ID> -FSSelfUpdate http://<your IP>:8765/FastSign-selfupdate.ipa -FSSelfUpdateSHA256 <hex>"`).
4. **Settings row.** Library, gear. Expect a row "Update FastSign", second line "Test build from <your IP>".
   If instead an alert says "Can't update FastSign with this certificate", send a screenshot: FastSign's signer
   isn't among your certificates and the active one is another team (expected behaviour, but tells us which case).
5. **Run it.** Tap the row. The install screen opens: "FastSign", "Update", and "FastSign will close to finish the
   update." If iOS asks to allow FastSign on the local network, tap Allow. Expect Downloading, Signing, then Apple's
   prompt. Tap Install.
6. **Watch.** Hypothesis A: the screen reaches Installing, about 1.5 s later FastSign goes to the Home Screen, its
   icon shows install progress, and it finishes within about 15 s. Note roughly how long and what the icon did.
7. **Relaunch.** Open FastSign from its icon. Expect "FastSign updated. Now on 1.0 (1.MMDDHHMM)." Tap Copy Log and
   send it. Check Settings, About shows the new build, and the certificates and Library apps are all there.
8. **Nothing broke.** In Library, installed apps still show Open (check-scheme queries). Run
   `bin/dev developer dvt launch ... "<bundle ID> -FSOpenURL fastsign://app?bundleID=com.google.ios.youtube"`: the
   app page opens (URL scheme). Get a 100 MB+ app and swipe home while it downloads: on iOS 26+ the system progress
   appears (background task identifier under the right bundle ID). Copy that install log too.
9. **If step 6 didn't finish**, open FastSign, Copy Log on the "wasn't updated" alert, then run step 2 and 3 again
   (a new build number each run) with these appended, one per run, sending each log:
   - `-FSSelfUpdateHandOff stay`: when the Steps sheet shows "Install" done (or after 20 s), swipe FastSign away in
     the app switcher yourself. Tells us whether a plain exit is all iOS needs.
   - `-FSSelfUpdateHandOff suspend`: tells us whether leaving for the Home Screen (process alive) is enough.
   - `-FSSelfUpdateHandOff exit -FSSelfUpdateSettle 4`: exit with no Home Screen step, after a longer wait.
   If the log has "iOS shows progress for FastSign but hasn't asked for the file", iOS waits for FastSign to leave
   before it downloads (hypothesis B): say so, it changes the design (see risks).
10. **Cancel.** Run step 3 again, tap the row, tap Cancel in Apple's prompt. The install screen closes quietly.
    Swipe FastSign away and reopen: no alert.
11. **From a file.** In Safari open `http://<your IP>:8765/FastSign-selfupdate.ipa`, download, and in Files move it
    to On My iPhone, FastSign. Launch with `-FSSelfUpdate Documents/FastSign-selfupdate.ipa` (no sha256). The row
    shows "Available" with the version in Mono. Update as in steps 5 to 7.
12. **Optional, iOS 17 to 25 device.** Steps 1 to 7. Expect iOS to close FastSign by itself during the install and
    the same relaunch alert.

Send back: the logs from steps 7, 8 and 9, whether the Home Screen icon showed progress, and any screen that looked
wrong.

## Risks and open questions

- **Hypothesis B kills the local-server design.** If installd doesn't fetch until FastSign has exited, exiting stops
  the server and the install fails. The Home-Screen-and-keep-serving fallback only helps if iOS needs FastSign out of
  the foreground, not dead. If B is confirmed, the options are a manifest pointing at a remote copy of the user-signed
  IPA (an upload of something signed with their certificate: privacy and hosting questions) or no in-app self-update.
- `exit(0)` and the `suspend` selector are not public API behaviour Apple promises; fine for a sideloaded app, but
  they can change between iOS releases. Exiting from the background isn't shown to the user as a crash.
- iOS's install progress for FastSign is read through LSApplicationWorkspace (private, best effort). Where it returns
  nothing (it was unreliable on iOS 27 for other apps), the hypothesis B fallback in the prompt can't trigger; the
  300 s prompt timeout still ends it.
- Success is judged by version only. Opening FastSign while iOS 26 still holds the staged update says "wasn't
  updated" and clears the record, even if iOS then applies it.
- A bare IPA link has no version until downloaded, so the row can't say "Up to date" and a not-newer IPA is only
  refused after the download. A real source should be a feed.
- A different certificate of the same team keeps the data (Keychain group `TEAM.<bundle ID>`), but FastSign will then
  notice it was re-signed and offer Reinstall all for apps signed with the old certificate (existing behaviour).
- `NSLocalNetworkUsageDescription` was added to Info.plist for LAN tests and LAN sources; release builds show it only
  if they ever reach a LAN address.
- Not covered: a future FastSign with app extensions (nested bundle IDs follow the planner's rename, but extension
  BGTask or App Group keys aren't pinned), and Reinstall all including FastSign itself.

## How each route keeps the rule

- **FastSign itself (above):** same bundle ID, same certificate when it can, team and application-identifier checked
  before anything is installed.
- **bin/ship (development):** re-signs with the local test certificate and rewrites `CFBundleIdentifier` to the
  profile's App ID. Same profile every time, so updates keep data. It also rewrites
  `BGTaskSchedulerPermittedIdentifiers` to the new bundle ID (iOS refuses continued processing task IDs that don't
  start with it), and quits FastSign first because iOS 26+ stages an update to a running app until it exits.
- **Another signer (Feather, a computer, a signing service):** sign with the same certificate and profile as last time.
  If the profile is an explicit App ID, keep that ID. If it's a wildcard, set the bundle ID to whatever FastSign had
  before (the old signer's log or the profile shows it; FastSign doesn't display it yet). Check the
  `BGTaskSchedulerPermittedIdentifiers` rewrite; without it background signing quietly falls back to the short grace
  period.
- **A new certificate from a different team:** there is no way to keep the data in place. Install the new build under
  a different bundle ID, re-add the certificate there, then delete the old copy.

## What FastSign checks

- **At launch:** if FastSign's bundle ID doesn't match its own profile's App ID, Open in, the share sheet and
  file pickers break. FastSign says so once (an alert, and a section in Settings, About).
- **In the footer of Settings, About:** "A new build of FastSign keeps your certificates and apps when it has the same
  bundle ID and team as this one."

## Not tested yet

- Everything in the device test plan above.
- An update signed by a different signer with the same certificate keeping the Keychain passwords (expected yes; the
  Keychain access group is the team prefix plus the bundle ID).
- An update from an ad hoc profile to a development profile of the same team (expected to keep data).
