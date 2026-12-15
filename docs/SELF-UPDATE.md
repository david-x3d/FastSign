# Updating FastSign itself

FastSign has no update server. A new build is just another IPA, installed over the old one. Whether the user keeps
their certificates, Library and settings comes down to one rule.

## The rule

The new build must have **the same bundle ID and the same team** as the copy on the iPhone.

- Same bundle ID and team: iOS treats it as an update. The app container (Application Support, UserDefaults) and the
  Keychain items stay. Certificates, the Library, remembered options and the install ledger all survive.
- Different team, same bundle ID: iOS refuses the install ("Unable to Install", the MismatchedApplicationIdentifier
  case). The user has to delete FastSign first, which deletes everything above. Their certificate files are gone
  unless they kept the originals.
- Different bundle ID: iOS installs it as a second app with an empty container. The old copy keeps working, with all its
  data, until it's deleted.

## Where the data lives

| What | Where | Survives an update | Survives a delete |
|---|---|---|---|
| Certificates (p12, profile) | Application Support/FastSign/Certificates | Yes | No |
| Certificate passwords | Keychain, service per certificate | Yes | Usually not; don't rely on it |
| Library, options, ledger | UserDefaults | Yes | No |

## How each route keeps the rule

- **bin/ship (development):** re-signs with the local test certificate and rewrites `CFBundleIdentifier` to the
  profile's App ID. Same profile every time, so updates keep data. It also rewrites
  `BGTaskSchedulerPermittedIdentifiers` to the new bundle ID (iOS refuses continued processing task IDs that don't
  start with it), and quits FastSign first because iOS 26+ stages an update to a running app until it exits.
- **Another signer (Feather, a computer, a signing service):** sign with the same certificate and profile as last time.
  If the profile is an explicit App ID, keep that ID. If it's a wildcard, set the bundle ID to whatever FastSign had
  before (the old signer's log or the profile shows it; FastSign doesn't display it yet). Check the `BGTaskSchedulerPermittedIdentifiers` rewrite; without it background
  signing quietly falls back to the short grace period.
- **A new certificate from a different team:** there is no way to keep the data in place. Install the new build under
  a different bundle ID, re-add the certificate there, then delete the old copy.
- **FastSign signing FastSign:** not supported yet. The install would replace the running app, which iOS 26+ holds
  until FastSign exits, so the install watch would time out. If it's ever added, it needs its own flow: sign, write a
  note for the next launch, ask the user to tap Install and expect FastSign to close.

## What FastSign checks

- **At launch:** if FastSign's bundle ID doesn't match its own profile's App ID, Open in, the share sheet and
  file pickers break. FastSign says so once (an alert, and a section in Settings, About).
- **In the footer of Settings, About:** "A new build of FastSign keeps your certificates and apps when it has the same
  bundle ID and team as this one."

## Not tested yet

- An update signed by a different signer with the same certificate keeping the Keychain passwords (expected yes; the
  Keychain access group is the team prefix plus the bundle ID).
- An update from an ad hoc profile to a development profile of the same team (expected to keep data).
