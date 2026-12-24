# Contributing

Bug reports help most when they come with FastSign's own log: Copy Log on the screen that failed, or in Settings. It
leaves out your name, your team and links. Say which app it was and where the IPA came from, but please don't attach IPAs
or certificates.

For a change:

- Run `bin/test`, and `bin/build` if you touched the app.
- If a real app broke, add a small made-up one that breaks the same way (`tools/corpus-check/gen_synthetic.py`).
- Talk to us first about anything big, or anything that changes how the app looks or what it says.

Contributions come in under the repository's licence, AGPL-3.0. You keep the copyright, and you also let us include your
contribution in the builds we publish, which contain our catalogue client. That client isn't in this repository.
