# Install screen spec

Concept B "Ring" is the default. Concept C "Full colour" is the alternative, chosen under Library >
Appearance > Install screen.

Written 2026-12-15 before any code. Numbers are points on iPhone 17 Pro Max (440 x 956, safe area 62 to 922)
unless a formula says otherwise. The code (`InstallMetrics` in `Views/Install/InstallSheet.swift`) computes every
position from these formulas, so other iPhones keep the same relationships. Revised the same day after measuring
on device: the toolbar row ends at 116, not 106, so the home ring centre is 392 and the wait gap under the
toolbar is 8.

## Grid

- 8 pt grid for every gap, size and position. 4 pt is allowed only between two lines of text that belong
  together (title and its subtitle).
- Side margin 16 (same as the rest of the app) for buttons. Text column 32 from each edge (376 wide here),
  centred.

## Fixed landmarks

| Name | Formula | 440 x 956 |
|---|---|---|
| Safe area | St, Sb | 62, 922 |
| Content top T | bottom of the toolbar row, St + 54 (measured on iOS 26 and 27) | 116 |
| Alert centre C | (St + Sb) / 2 (measured: Apple centres the alert in the safe area, not the screen) | 492 |
| Alert keep-out K | C - 96 to C + 96 (a 4-line alert title; a 2-line one measured 418 to 566) | 396 to 588 |
| Bottom button edge | Sb - 8 | 914 |
| Button | 52 high, full width minus 16 + 16, capsule | 408 x 52 |
| Button gap | 16 | |
| Stack top (2 buttons) | 914 - 52 - 16 - 52 | 794 |

## The hero

One group, centred horizontally:

| Part | Size at scale 1 | Gap after |
|---|---|---|
| Ring (stroke centre line), icon inside | ring 224, stroke 6, icon 152 | 24 |
| Title (app name, "YouTube is ready", failure title) | 34 line | 4 |
| Subtitle (build "YTKACE 1.2.2", failure reason) | 22 line per line | 24 |
| Status line (tappable, opens Steps) | 22 line | |

Group height 354. The icon to ring gap is 34 at the edge midpoints and 17 at the squircle's corners.

## Vertical rhythm per state

**Home position** (signing, downloading, installing, done, failed). The ring centre never moves between these
states, so nothing jumps when an install finishes or fails.

- Ring centre Yh = round8(middle of T and stack top - 354 / 2 + 112) = **392** (C - 100).
- Group spans 280 to 634 (measured: title 534 to 559, status line 615 to 627). It sits optically high: the 2-button stack fills the bottom on done and failed, and
  running states leave that band empty on purpose (calm, nothing to press).
- Extra subtitle lines (failure reasons) grow downwards; up to 3 lines still clear the stack by 96+.
- Done with a note (B26: "Removed the share extension: ..." replaces the build line) allows a 4th line, which
  still clears the stack by 74+.

**Waiting for Apple's prompt** (`.waitingForApproval`). Apple's alert floats over FastSign in the keep-out band,
so the hero makes room before it lands:

- Ring scale 0.75 (ring 168, icon 114, stroke 4.5).
- Subtitle hides; the status line ("Tap Install in Apple's prompt") moves up to 8 under the title.
- Group height 168 + 24 + 34 + 8 + 22 = 256, bottom at K top - 16 = **380**, ring centre Yw = **208**
  (C - 284). Top 124, 8 under the toolbar row.
- Measured clearance to a real 2-line alert: 40 above it (status line ends at 378, alert starts at 418). The icon and the status line are never covered.
- First install only: one footnote line pair under the alert, top at K bottom + 24 = **612**, max 320 wide.
- After 8 s, "Show Apple's Prompt Again" fades into the bottom button slot (862 to 914), secondary style.

Smaller phones: if the wait group would cross T + 8, the ring scale drops until it fits (minimum 0.5).
The home group scales by the same rule against the stack top.

## Type scale (SF only; Plex Mono only for numbers)

| Role | Font | Colour |
|---|---|---|
| Title | SF Bold 28 (`.title`), 34 line, up to 2 lines, centred | primary |
| Subtitle | SF Regular 17 (`.body`), 22 line, up to 3 lines | secondary |
| Status label | SF Regular 17 (`.body`) | primary |
| Status number | Plex Mono for digits only, units and words in SF ("88 of 146 MB"), 8 after the label | secondary |
| Status chevron | SF Symbol chevron.forward, 13 semibold, 6 after | tertiary |
| First-install note | SF Regular 13 (`.footnote`), 18 line | secondary |
| Buttons | SF Semibold 17 (`.headline`) | black on lime, primary on glass |
| Steps sheet rows | SF 17 label, Plex 16 value, 52 row | primary, secondary |

No all-caps, no badges, no leaders, no stripes.

## Colour

- Canvas #0a0a0a. Behind the hero, the icon colour as a soft radial glow centred on the ring, brightness capped
  so the ring always sits on near-black (never lime on saturated colour).
- Ring track: white 10%. Ring arc: lime, one fill, round caps, from 12 o'clock clockwise.
- Failed: icon saturation 0 and 55% opacity, arc stays where it stopped and turns white 28%, glow fades out.
- Done: arc completes to a full lime ring.

## Buttons

Same height (52), same width (408), same capsule, both measured on device:

- Done: Open (lime, black text) over Done (glass).
- Failed: Try Again (lime) over Copy Log (glass, becomes "Copied").
- Waiting, after 8 s: Show Apple's Prompt Again (glass) alone in the bottom slot.
- Running: none. Hide (chevron) top left, Cancel top right until Apple's prompt.

## Status line copy (one live line, real numbers)

| Stage | Label | Number |
|---|---|---|
| queued | Getting ready | |
| downloading | Downloading | 88 of 146 MB |
| preparing | Preparing | |
| signing | Signing on this iPhone | 40% (sign fraction) |
| verifying | Checking the signature | |
| waiting | Tap Install in Apple's prompt | |
| installing | Installing to Home Screen | 62% when iOS reports it |
| done | Installed in | 19 s |
| failed | Stopped after | 12 s |

## Steps sheet (one tap on the status line)

Medium and large detents, title "Steps", Copy Log in the toolbar. Rows: Download, Prepare, Sign on this
iPhone, Verify, Apple's prompt, Install, each with a mark (lime tick done, spinner active, empty waiting,
cross where it failed), SF label, one value per row right-aligned: the live figure while a step runs, its
duration once done. Footer row: Total.

## Transitions (morph, never cut)

- Ring arc: animates every progress change (smooth, 0.5 s).
- Status label: blur replace between steps (the old and new labels never overlap or truncate); numbers roll
  (`numericText`). The chevron hangs off the trailing edge so the words stay centred (measured 220 of 440).
- Home to wait: the whole hero moves and scales in one spring (smooth 0.55 s), the subtitle fades out in the
  first 0.2 s, the first-install note fades in after 0.3 s. Wait to installing reverses it.
- Done: arc fills to 1, the title cross-fades to "YouTube is ready", the icon settles with one small bounce,
  buttons rise 16 and fade in.
- Failed: the icon and arc drain to grey over 0.4 s, title and subtitle cross-fade, buttons rise in.

## Full colour (concept C)

Same grid, landmarks, hero, type, buttons and transitions as Ring; measured identical to the pixel on device.
Only the colour changes:

- The whole screen is the icon's dominant colour, brightness capped at 0.6 at the top, falling to 38% of it at
  the bottom so white type and the glass buttons keep contrast. Type is white in either appearance.
- Lime never sits on the app colour: the arc is white on a white 20% track, Open is white with black text.
- Failed: the field drains to graphite (white 16% to 6%) over 0.5 s, the icon greys as in Ring, and Try Again
  goes back to lime because it now sits on grey.
- The Steps sheet and the toolbar keep the app's normal materials.

## Lens (DEBUG only)

`-FSLens install-download | install-sign | install-wait | install-installing | install-done | install-fail |
install-steps`, plus `-FSInstallStyle ring | fullColour`, frozen states of a real catalogue build (YouTube, YTKACE) with real-looking timings. Release
builds compile the lens out.
