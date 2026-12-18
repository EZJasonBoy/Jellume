import { gcm } from './cipher.mjs';

const nonceSize = 12;
const random = (n) => crypto.getRandomValues(new Uint8Array(n));
const decode = (text) =>
  Uint8Array.from(atob(text.replaceAll('-', '+').replaceAll('_', '/')), (c) => c.charCodeAt(0));
const encode = (bytes) => btoa(String.fromCharCode(...bytes));
const utf8 = new TextEncoder();

export class Channel {
  #key = random(32);
  #sequence = 0;
  #fetch;
  constructor(transport = fetch) {
    this.#fetch = transport;
  }

  async pair(fragment, show) {
    if (!/^[A-Za-z0-9_-]{43}$/.test(fragment)) throw new Error('请重新扫描电视上的二维码');
    const qr = decode(fragment);
    const code = String(crypto.getRandomValues(new Uint32Array(1))[0] % 1000000).padStart(6, '0');
    show(code);
    try {
      const { allowed } = await this.request('pair', { code, key: encode(this.#key) }, qr);
      if (!allowed) throw new Error('电视已拒绝本次连接');
    } finally {
      qr.fill(0);
    }
  }

  async request(action, data = {}, key = this.#key) {
    const nonce = random(nonceSize);
    // Keep request and response nonces disjoint under the session key.
    nonce[0] &= 0x7f;
    const plain = utf8.encode(JSON.stringify({ action, data, seq: this.#sequence++ }));
    const sealed = gcm(key, nonce, new Uint8Array([2, 0])).encrypt(plain);
    plain.fill(0);
    const body = new Uint8Array(nonce.length + sealed.length);
    body.set(nonce);
    body.set(sealed, nonce.length);
    const transport = this.#fetch;
    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), action === 'ping' ? 12000 : 600000);
    try {
      const response = await transport('/api', {
        method: 'POST',
        headers: { 'Content-Type': 'application/octet-stream' },
        body,
        redirect: 'error',
        cache: 'no-store',
        credentials: 'omit',
        mode: 'same-origin',
        signal: controller.signal,
        keepalive: action === 'end',
      });
      if (!response.ok) throw new Error('连接已失效，请重新扫码');
      const packet = new Uint8Array(await response.arrayBuffer());
      if (packet.length < nonceSize + 16 || !(packet[0] & 0x80)) {
        throw new Error('连接已失效，请重新扫码');
      }
      const clear = gcm(
        this.#key,
        packet.subarray(0, nonceSize),
        new Uint8Array([2, 1, ...nonce]),
      ).decrypt(packet.subarray(nonceSize));
      try {
        return JSON.parse(new TextDecoder().decode(clear));
      } finally {
        clear.fill(0);
      }
    } finally {
      clearTimeout(timer);
    }
  }

  close() {
    this.#key.fill(0);
  }
}
