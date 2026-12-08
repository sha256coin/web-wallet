const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { createApp } = require('../src/server');

// A fake Flutter build
const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'wallet-'));
fs.writeFileSync(path.join(dir, 'index.html'), '<!doctype html><title>wallet</title>');
fs.writeFileSync(path.join(dir, 'main.dart.js'), '//app');
fs.writeFileSync(path.join(dir, 'flutter_bootstrap.js'), '//boot');
fs.writeFileSync(path.join(dir, 'app.wasm'), Buffer.from([0, 97, 115, 109]));
fs.writeFileSync(path.join(dir, 'font.ttf'), 'font');
fs.writeFileSync(path.join(dir, 'secret.pem'), 'x');
fs.writeFileSync(path.join(dir, '.env'), 'SECRET=1');

let server;
let base;
test.before(async () => {
  server = createApp(dir).listen(0, '127.0.0.1');
  await new Promise((r) => server.once('listening', r));
  base = `http://127.0.0.1:${server.address().port}`;
});
test.after(() => server.close());

const get = (p) => fetch(base + p);

test('serves the app and falls back to index.html for app routes', async () => {
  assert.match(await (await get('/')).text(), /wallet/);
  const deep = await get('/some/deep/route');
  assert.equal(deep.status, 200);
  assert.match(await deep.text(), /<title>wallet<\/title>/);
});

test('sends the security headers', async () => {
  const h = (await get('/')).headers;
  const csp = h.get('content-security-policy');
  assert.match(csp, /default-src 'self'/);
  assert.match(csp, /frame-ancestors 'none'/);
  assert.match(csp, /connect-src 'self' https: http:\/\/localhost:\* http:\/\/127\.0\.0\.1:\*/);
  assert.match(h.get('strict-transport-security'), /max-age=31536000/);
  assert.equal(h.get('x-content-type-options'), 'nosniff');
  assert.match(h.get('permissions-policy'), /camera=\(\)/);
  assert.equal(h.get('x-powered-by'), null);
});

test('html and the app entry files are revalidated, large assets are cached', async () => {
  assert.match((await get('/index.html')).headers.get('cache-control'), /no-store/);
  assert.equal((await get('/main.dart.js')).headers.get('cache-control'), 'no-cache');
  assert.equal((await get('/flutter_bootstrap.js')).headers.get('cache-control'), 'no-cache');
  assert.match((await get('/font.ttf')).headers.get('cache-control'), /max-age=86400/);
});

test('wasm gets its content type', async () => {
  assert.equal((await get('/app.wasm')).headers.get('content-type'), 'application/wasm');
});

test('sensitive files are not served', async () => {
  for (const p of ['/.env', '/secret.pem', '/package.json', '/node_modules/x', '/.git/config', '/server.js']) {
    assert.equal((await get(p)).status, 403, p);
  }
});

test('the rate limit follows the address nginx adds, not one the visitor writes', async () => {
  // nginx appends the real address to whatever X-Forwarded-For the visitor
  // sent, so only the last entry can be trusted.
  const visit = (i) => fetch(`${base}/`, { headers: { 'x-forwarded-for': `10.9.${i >> 8}.${i & 255}, 203.0.113.5` } });
  for (let i = 0; i < 200; i++) assert.equal((await visit(i)).status, 200, `request ${i + 1}`);
  assert.equal((await visit(200)).status, 429);
  assert.equal((await fetch(`${base}/`, { headers: { 'x-forwarded-for': '203.0.113.6' } })).status, 200);
});
