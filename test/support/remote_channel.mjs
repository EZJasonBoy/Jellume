import { strict as assert } from 'node:assert';
import { webcrypto } from 'node:crypto';
import { Channel } from '../../assets/remote/channel.mjs';

globalThis.crypto ??= webcrypto;
let input = '';
for await (const chunk of process.stdin) input += chunk;
const url = new URL(input.trim());
const endpoint = new URL('/api', url);
const send = (opts, origin = url.origin) =>
  fetch(endpoint, {
    method: opts.method,
    headers: { ...opts.headers, origin },
    body: opts.body,
  });
const requests = [];
const transport = async (_, opts) => {
  requests.push(opts);
  if (!mode && requests.length === 2) {
    // Try an unused packet, so the sequence check cannot mask a broken
    // origin check. None of the rejected attempts should consume it.
    assert.equal((await send(opts, 'https://untrusted.invalid')).status, 403);
    assert.equal((await send(opts, 'null')).status, 403);
    const tampered = opts.body.slice();
    tampered[tampered.length - 1] ^= 1;
    assert.equal((await send({ ...opts, body: tampered })).status, 403);
  }
  const response = await send(opts);
  assert.equal(Buffer.from(opts.body).includes('synthetic-private-value'), false);
  assert.equal(Buffer.from(await response.clone().arrayBuffer()).includes('synthetic-private-value'), false);
  return response;
};
const channel = new Channel(transport);
const mode = process.argv[2];
if (mode === 'reject') {
  await assert.rejects(
    channel.pair(url.hash.substring(1), () => {}),
    /拒绝/,
  );
  process.exit(0);
}
await channel.pair(url.hash.substring(1), (code) => assert.match(code, /^\d{6}$/));
if (mode === 'timeout') {
  const delay = (ms) => new Promise((resolve) => setTimeout(resolve, ms));
  await delay(750);
  await channel.request('ping', { interacted: true });
  await delay(950);
  await channel.request('ping');
  await delay(800);
  await assert.rejects(channel.request('inspect'));
  process.exit(0);
}
assert.equal((await send(requests[0])).status, 403);
for (const [language, label] of [
  ['zh-Hant', '遠端設定'],
  ['en-US', 'Remote setup'],
  ['ja', 'リモート設定'],
]) {
  const response = await fetch(new URL('/strings.json', url), { headers: { 'Accept-Language': language } });
  assert.equal(response.headers.get('cache-control'), 'no-store');
  assert.equal(response.headers.get('referrer-policy'), 'same-origin');
  assert.equal(response.headers.get('x-frame-options'), 'DENY');
  assert.equal((await response.json()).text['远程配置'], label);
}
assert.equal((await fetch(new URL('/api', url))).status, 404);
assert.equal((await fetch(new URL('/?unsafe=true', url))).status, 403);
const result = await channel.request('inspect', { text: 'synthetic-private-value' });
assert.equal(result.text, 'synthetic-private-value');
assert.equal((await send(requests[1])).status, 403);
assert.equal((await send({ ...requests[1], body: new Uint8Array(262145) })).status, 403);
const error = await channel.request('failure');
assert.ok(error.error);
assert.ok(!error.error.includes('synthetic-private-value'));
await assert.rejects(new Channel(transport).pair(url.hash.substring(1), () => {}));
await channel.request('end');
channel.close();
