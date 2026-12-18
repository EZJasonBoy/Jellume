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
const openPacket = async (rawKey, packet, aad) => {
  const key = await webcrypto.subtle.importKey('raw', rawKey, 'AES-GCM', false, ['decrypt']);
  const plain = await webcrypto.subtle.decrypt(
    { name: 'AES-GCM', iv: packet.slice(0, 12), additionalData: Uint8Array.from(aad), tagLength: 128 },
    key,
    packet.slice(12),
  );
  return JSON.parse(new TextDecoder().decode(plain));
};
const transport = async (_, opts) => {
  requests.push(opts);
  assert.equal(opts.body[0] & 0x80, 0);
  if (!mode && requests.length === 2) {
    // Try an unused packet, so the sequence check cannot mask a broken
    // origin check. None of the rejected attempts should consume it.
    assert.equal((await send(opts, 'https://untrusted.invalid')).status, 403);
    assert.equal((await send(opts, 'null')).status, 403);
    assert.equal((await send({ ...opts, body: opts.body.slice(0, 27) })).status, 403);
    const tampered = opts.body.slice();
    tampered[tampered.length - 1] ^= 1;
    assert.equal((await send({ ...opts, body: tampered })).status, 403);
  }
  const response = await send(opts);
  assert.equal(Buffer.from(opts.body).includes('synthetic-private-value'), false);
  const reply = new Uint8Array(await response.clone().arrayBuffer());
  assert.equal(Buffer.from(reply).includes('synthetic-private-value'), false);
  if (response.ok) assert.equal(reply[0] & 0x80, 0x80);
  if (!mode && requests.length === 1) {
    // Check both implementations against an independent AES-GCM provider.
    const pair = await openPacket(Buffer.from(url.hash.slice(1), 'base64url'), opts.body, [2, 0]);
    const key = Buffer.from(pair.data.key, 'base64');
    assert.equal(key.length, 32);
    const aad = [2, 1, ...opts.body.slice(0, 12)];
    assert.deepEqual(await openPacket(key, reply, aad), { allowed: true });
    aad[2] ^= 1;
    await assert.rejects(openPacket(key, reply, aad));
  }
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
