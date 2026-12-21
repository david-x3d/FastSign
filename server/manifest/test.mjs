import assert from 'node:assert/strict';
import w from './worker.js';
const base = 'https://fastsign.dev/local/manifest.plist';
const good = { u: 'http://127.0.0.1:52811/AbCdEfGhIjKlMnOp1234/YouTube.ipa', b: 'com.google.ios.youtube', v: '19.49.7', t: 'YouTube & Co <test>', n: 'n0nce-1234' };
const q = (o) => base + '?' + new URLSearchParams(o).toString();
const get = (u, m = 'GET') => w.fetch(new Request(u, { method: m }));
let r = await get(q(good)); assert.equal(r.status, 200); let s = await r.text();
assert.match(s, /<string>http:\/\/127\.0\.0\.1:52811\/AbCdEfGhIjKlMnOp1234\/YouTube\.ipa<\/string>/);
assert.match(s, /YouTube &amp; Co &lt;test&gt;/); assert.equal(r.headers.get('cache-control'), 'no-store');
assert.match(r.headers.get('content-type'), /text\/xml/);
r = await get(q(good), 'HEAD'); assert.equal(r.status, 200); assert.equal(await r.text(), '');
r = await get(q(good), 'POST'); assert.equal(r.status, 405);
r = await get('https://fastsign.dev/local/other'); assert.equal(r.status, 404);
const bad = [
  { u: 'https://evil.example/app.ipa' }, { u: 'http://127.0.0.1.evil.com:5000/AbCdEfGhIjKlMnOp1234/a.ipa' },
  { u: 'http://localhost:52811/AbCdEfGhIjKlMnOp1234/a.ipa' }, { u: 'http://127.0.0.1:80/AbCdEfGhIjKlMnOp1234/a.ipa' },
  { u: 'http://127.0.0.1:70000/AbCdEfGhIjKlMnOp1234/a.ipa' }, { u: 'http://127.0.0.1:52811/short/a.ipa' },
  { u: 'http://127.0.0.1:52811/AbCdEfGhIjKlMnOp1234/a.ipa?x=1' }, { u: 'http://127.0.0.1:52811/AbCdEfGhIjKlMnOp1234/../a.ipa' },
  { u: 'http://127.0.0.1:52811/AbCdEfGhIjKlMnOp1234/a.ipa\n' }, { u: 'http://user@127.0.0.1:52811/AbCdEfGhIjKlMnOp1234/a.ipa' },
  { b: 'com..x' }, { b: 'com.x.' }, { b: '<x>' }, { v: '1.0<' }, { v: '' }, { n: 'short' },
  { t: 'a\u0000b' }, { t: 'a‮b' }, { t: 'x'.repeat(65) }, { t: '   ' },
];
for (const o of bad) { r = await get(q({ ...good, ...o })); assert.equal(r.status, 400, JSON.stringify(o)); }
r = await get(q(good) + '&u=' + encodeURIComponent('https://evil.example/a.ipa')); assert.equal(r.status, 400, 'duplicate u');
r = await get(q(good) + '&x=1'); assert.equal(r.status, 400, 'extra key');
const { u, ...missing } = good; r = await get(q(missing)); assert.equal(r.status, 400);
r = await get(q({ ...good, t: 'Instagram ✨ Rocket' })); assert.equal(r.status, 200);
for (const v of ['360.0_0.34.0', '8.2.4 Beta', '1.0~beta8', '1.0 (build 2)']) {
  r = await get(q({ ...good, v })); assert.equal(r.status, 200, `version ${v}`);
}
for (const b of ['com.kdt.l!vecontainer', 'cypwn.AppStore++_TS.1.0.3', 'com.TDMbest(toncho_).Irule']) {
  r = await get(q({ ...good, b })); assert.equal(r.status, 200, `bundle ${b}`);
}
console.log('ok', bad.length + 16, 'cases');
