# The install manifest Worker

The only server an install needs. iOS asks for a manifest over HTTPS before it installs anything, and this one hands back
the manifest described in its own URL:

    GET https://fastsign.dev/local/manifest.plist?u=&b=&v=&t=&n=

The IPA it points at must be `http://127.0.0.1:<1024-65535>/<16-64 character token>/<name>.ipa`, so it can only send an
iPhone to a file the same iPhone is serving. It takes exactly those five parameters, each checked against a strict
pattern, escapes them, and answers GET and HEAD only. Nothing is stored or logged.

Test it with `node test.mjs`. To run your own, set your domain in `wrangler.json`, `npx wrangler deploy`, and change
`ManifestEndpoint` in `FastSign/Sources/FastSign/Contract.swift`.
