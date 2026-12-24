# Security

Please report anything that could expose someone's certificate, or make FastSign install something they didn't choose,
privately: use "Report a vulnerability" on this repository's Security tab. Everything else is fine as an issue.

What FastSign promises:

- Certificates and their passwords stay on the iPhone. Passwords are in the Keychain.
- The app is only served on the iPhone itself, at an address with a random token in it.
- The manifest server learns the app's name, bundle ID, version and that random address. It stores and logs nothing.
- An IPA can't write outside its own folder, and a signed app is checked before iOS gets it.
