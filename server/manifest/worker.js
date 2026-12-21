// fastsign-local: the only thing FastSign's server does for installs.
// Stateless echo of an itms-services manifest for an IPA the phone itself serves on 127.0.0.1.
// It never sees the IPA or the certificate, stores nothing and logs nothing. Because the IPA URL must be
// http://127.0.0.1, a link built here can only ever install something already being served on the same phone.

const IPA = /^http:\/\/127\.0\.0\.1:(\d{4,5})\/([A-Za-z0-9_-]{16,64})\/([A-Za-z0-9][A-Za-z0-9._-]{0,63})\.ipa$/;
const BUNDLE = /^[A-Za-z0-9][A-Za-z0-9._+\-!()]{0,154}$/;
const VERSION = /^[A-Za-z0-9][A-Za-z0-9._+\-~ ()]{0,63}$/;
const NONCE = /^[A-Za-z0-9_-]{8,64}$/;
// Letters, marks, numbers, spaces and ordinary punctuation; no control or format characters.
const TITLE = /^[\p{L}\p{M}\p{N}\p{Zs}\p{P}\p{S}]{1,64}$/u;

const BASE_HEADERS = {
  'Cache-Control': 'no-store',
  'X-Content-Type-Options': 'nosniff',
  'Content-Security-Policy': "default-src 'none'; frame-ancestors 'none'",
  'Referrer-Policy': 'no-referrer',
  'X-Robots-Tag': 'noindex',
};

const esc = (s) => s.replace(/[&<>"']/g, (c) => ({ '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&apos;' })[c]);

function reply(status, body, type = 'text/plain; charset=utf-8', extra = {}) {
  return new Response(body, { status, headers: { ...BASE_HEADERS, 'Content-Type': type, ...extra } });
}

export function manifest(params) {
  const keys = [...params.keys()];
  if (keys.length !== 5 || new Set(keys).size !== 5) return null;
  const u = params.get('u'), b = params.get('b'), v = params.get('v'), t = params.get('t'), n = params.get('n');
  if (!u || !b || !v || !t || !n) return null;
  const m = IPA.exec(u);
  if (!m) return null;
  const port = Number(m[1]);
  if (port < 1024 || port > 65535) return null;
  if (!BUNDLE.test(b) || b.includes('..') || b.endsWith('.')) return null;
  const version = v.trim();
  if (!VERSION.test(version) || !NONCE.test(n)) return null;
  const title = t.trim();
  if (!TITLE.test(title)) return null;
  return `<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict><key>items</key><array><dict>
<key>assets</key><array><dict><key>kind</key><string>software-package</string><key>url</key><string>${esc(u)}</string></dict></array>
<key>metadata</key><dict><key>bundle-identifier</key><string>${esc(b)}</string><key>bundle-version</key><string>${esc(version)}</string><key>kind</key><string>software</string><key>title</key><string>${esc(title)}</string></dict>
</dict></array></dict></plist>
`;
}

export default {
  async fetch(request) {
    const url = new URL(request.url);
    if (request.method !== 'GET' && request.method !== 'HEAD') return reply(405, 'Method not allowed\n', undefined, { Allow: 'GET, HEAD' });
    if (url.pathname !== '/local/manifest.plist') return reply(404, 'Not found\n');
    if (url.search.length > 1024) return reply(414, 'Too long\n');
    const body = manifest(url.searchParams);
    if (!body) return reply(400, 'Bad manifest request\n');
    return reply(200, request.method === 'HEAD' ? null : body, 'text/xml; charset=utf-8');
  },
};
