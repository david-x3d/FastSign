# Contributing

## Found a bug?

Press **Copy Log** on the screen that failed, or in Settings, and put it in an issue. It leaves out your name, your team
and any links. Tell me which app it was and where you got it, but please don't attach the app or your certificate.

If it could expose someone's certificate, see [SECURITY.md](SECURITY.md) instead.

## Want to change something?

Ask first if it's big, or if it changes how the app looks or what it says. Small fixes, just send them.

[docs/HACKING.md](docs/HACKING.md) shows where everything lives. Run `bin/test` before you send it, and `bin/build` if you
touched the app. If a real app broke, add a small made-up one that breaks the same way
(`tools/corpus-check/gen_synthetic.py`), so it stays fixed.

A few things I care about:

- **Signing stays on the phone.** The only server an install needs is the manifest Worker, and it only gets what the
  manifest needs.
- **Don't refuse an app because it looks odd.** Only refuse what iOS will definitely turn down. Warn about the rest.
- **Errors are for people.** Say what went wrong and one thing to do about it. Never just a code.
- **No shop or seller names** anywhere in the app.
- **Colours and sizes come from `Views/Design/Theme.swift`.** Lime goes on one thing per screen, the one you're meant to
  tap.
- **Engine code sticks to Foundation** where it can, so the tests can run it on Linux.
- **Comments say why**, not what.
- **Changes to zsign** are marked `FASTSIGN` and go in `PATCHES.md`.
- **Never commit** certificates, passwords or keys, and only test with a certificate that's yours.

## The licence bit

Whatever you send comes in under AGPL-3.0, same as the rest. It's still yours, but you're also letting me use it in the
builds I publish, which have the store in them. The store's code isn't in this repository.
