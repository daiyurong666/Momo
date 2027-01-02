'use strict';
const fs = require('fs');
const path = require('path');
const vm = require('vm');
const crypto = require('crypto');
const { spawnSync } = require('child_process');
const { load: cheerioLoad } = require('cheerio');
const { ProxyAgent, fetch: undiciFetch } = require('undici');

const PROXY = 'http://127.0.0.1:17890';
const agent = new ProxyAgent(PROXY);
const IOS_UA = 'Mozilla/5.0 (iPhone; CPU iPhone OS 18_6 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.6 Mobile/15E148 Safari/604.1';
const BROWSER_UA = 'Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36';
const ROOT = process.argv[2];
const SLUG = process.argv[3];
const MODE = process.argv[4] || 'full';

function b64url(buf) {
  return Buffer.from(buf).toString('base64').replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/g, '');
}
function flexibleB64(s) {
  let v = String(s == null ? '' : s).trim();
  let c = v.replace(/-/g, '+').replace(/_/g, '/');
  if (c.startsWith('data:') && c.includes(',')) c = c.slice(c.indexOf(',') + 1);
  while (c.length % 4 !== 0) c += '=';
  return Buffer.from(c, 'base64');
}
function hexData(s) {
  const clean = String(s || '').trim();
  if (clean.length % 2 !== 0 || !/^[0-9a-fA-F]*$/.test(clean)) return null;
  return Buffer.from(clean, 'hex');
}
function keyMaterial(args, hexKey, textKey, b64Key) {
  if (typeof args[hexKey] === 'string' && args[hexKey] && hexData(args[hexKey])) return hexData(args[hexKey]);
  if (typeof args[textKey] === 'string' && args[textKey]) return Buffer.from(args[textKey], 'utf8');
  if (typeof args[b64Key] === 'string' && args[b64Key]) return flexibleB64(args[b64Key]);
  return null;
}
function cipherData(args) {
  if (typeof args.ciphertextHex === 'string' && args.ciphertextHex && hexData(args.ciphertextHex)) return hexData(args.ciphertextHex);
  const b64 = (typeof args.ciphertextB64 === 'string' && args.ciphertextB64) || (typeof args.ciphertextB64Url === 'string' && args.ciphertextB64Url);
  if (b64) return flexibleB64(b64);
  if (typeof args.ciphertextUtf8 === 'string' && args.ciphertextUtf8) return Buffer.from(args.ciphertextUtf8, 'utf8');
  return null;
}
function hkdfSha256(ikm, salt, info, len = 32) {
  return Buffer.from(crypto.hkdfSync('sha256', ikm, salt || Buffer.alloc(0), Buffer.from(info, 'utf8'), len));
}

// 与 HubRuntime 暴露的宿主 crypto 完全一致（不额外补缺失接口，以便暴露项目代码缺口）。
const ecdhKeys = new Map();
function makeCryptoHost() {
  return {
    sha256Hex(value) {
      return crypto.createHash('sha256').update(String(value == null ? '' : value), 'utf8').digest('hex');
    },
    base64Encode(value) {
      return { b64: Buffer.from(String(value == null ? '' : value), 'utf8').toString('base64') };
    },
    base64Decode(value) {
      return flexibleB64(value).toString('utf8');
    },
    base64DecodeBytes(value) {
      return Array.from(flexibleB64(value));
    },
    bytesToUtf8(value) {
      const arr = Array.isArray(value) ? value : [];
      return Buffer.from(arr.map(x => Number(x) & 255)).toString('utf8');
    },
    ecdhP256Create() {
      const ecdh = crypto.createECDH('prime256v1');
      ecdh.generateKeys();
      const publicDer = ecdh.getPublicKey(null, 'uncompressed');
      const handle = crypto.randomUUID();
      ecdhKeys.set(handle, ecdh);
      if (ecdhKeys.size > 32) {
        const first = ecdhKeys.keys().next().value;
        ecdhKeys.delete(first);
      }
      return {
        handle,
        publicKeyB64Url: b64url(publicDer),
        publicKeyB64: publicDer.toString('base64'),
      };
    },
    ecdhP256Derive(handle, serverPub, salt, infos) {
      const ecdh = ecdhKeys.get(String(handle || ''));
      const serverData = flexibleB64(serverPub);
      if (!ecdh || serverData.length !== 65) return [];
      let shared;
      try {
        shared = ecdh.computeSecret(serverData);
      } catch (_) {
        return [];
      }
      const saltData = flexibleB64(salt);
      const list = Array.isArray(infos) ? infos : [];
      return list.map(info => b64url(hkdfSha256(shared, saltData, String(info || ''), 32)));
    },
    aes256GcmEncrypt(args) {
      args = args || {};
      const key = flexibleB64(args.keyB64);
      const nonce = flexibleB64(args.nonceB64);
      if (key.length !== 32 || nonce.length !== 12 || typeof args.plaintextUtf8 !== 'string') return {};
      try {
        const cipher = crypto.createCipheriv('aes-256-gcm', key, nonce);
        cipher.setAAD(Buffer.from(args.aadUtf8 || '', 'utf8'));
        const ct = Buffer.concat([cipher.update(args.plaintextUtf8, 'utf8'), cipher.final()]);
        const tag = cipher.getAuthTag();
        const combined = Buffer.concat([ct, tag]);
        return { ciphertextB64Url: b64url(combined), ciphertextB64: combined.toString('base64') };
      } catch (_) {
        return {};
      }
    },
    aes256GcmDecrypt(args) {
      args = args || {};
      const key = flexibleB64(args.keyB64);
      const nonce = flexibleB64(args.nonceB64);
      const sealed = flexibleB64(args.ciphertextB64Url || args.ciphertextB64);
      if (key.length !== 32 || nonce.length !== 12 || sealed.length < 16) return {};
      try {
        const ct = sealed.subarray(0, sealed.length - 16);
        const tag = sealed.subarray(sealed.length - 16);
        const decipher = crypto.createDecipheriv('aes-256-gcm', key, nonce);
        decipher.setAAD(Buffer.from(args.aadUtf8 || '', 'utf8'));
        decipher.setAuthTag(tag);
        const plain = Buffer.concat([decipher.update(ct), decipher.final()]);
        return { plaintextUtf8: plain.toString('utf8') };
      } catch (_) {
        return {};
      }
    },
    aesCbcDecrypt(args) {
      args = args || {};
      const key = keyMaterial(args, 'keyHex', 'keyUtf8', 'keyB64');
      let iv = keyMaterial(args, 'ivHex', 'ivUtf8', 'ivB64');
      const cipherDataBuf = cipherData(args);
      if (!key || !cipherDataBuf) return {};
      if (!iv || iv.length === 0) iv = Buffer.alloc(16);
      try {
        const decipher = crypto.createDecipheriv(`aes-${key.length * 8}-cbc`, key, iv.length === 16 ? iv : iv.subarray(0, 16));
        const plain = Buffer.concat([decipher.update(cipherDataBuf), decipher.final()]);
        return { plaintextUtf8: plain.toString('utf8'), plaintextHex: plain.toString('hex') };
      } catch (_) {
        return {};
      }
    },
  };
}

function extendedCryptoHost() {
  const base = makeCryptoHost();
  function dataFrom(args, textKey, hexKey, b64Key, extraB64) {
    args = args || {};
    if (typeof args[hexKey] === 'string') { const h = hexData(args[hexKey]); if (h) return h; }
    if (typeof args[textKey] === 'string' && args[textKey]) return Buffer.from(args[textKey], 'utf8');
    if (typeof args[b64Key] === 'string' && args[b64Key]) return flexibleB64(args[b64Key]);
    if (extraB64 && typeof args[extraB64] === 'string' && args[extraB64]) return flexibleB64(args[extraB64]);
    return null;
  }
  function hashData(alg, data) {
    const a = String(alg || 'sha256').toLowerCase();
    const name = a === 'md5' ? 'md5' : (a === 'sha1' ? 'sha1' : (a === 'sha512' ? 'sha512' : 'sha256'));
    return crypto.createHash(name).update(data).digest();
  }
  function hashPayload(buf) {
    return { hex: buf.toString('hex'), b64: buf.toString('base64'), b64url: b64url(buf) };
  }
  function hmacData(alg, key, data) {
    const a = String(alg || 'sha256').toLowerCase();
    const name = a === 'md5' ? 'md5' : (a === 'sha1' ? 'sha1' : (a === 'sha512' ? 'sha512' : 'sha256'));
    return crypto.createHmac(name, key).update(data).digest();
  }
  function gcmKey(args) {
    args = args || {};
    if (typeof args.keyB64Url === 'string' && args.keyB64Url) return flexibleB64(args.keyB64Url);
    if (typeof args.keyB64 === 'string' && args.keyB64) return flexibleB64(args.keyB64);
    if (typeof args.keyHex === 'string' && args.keyHex) return hexData(args.keyHex);
    if (typeof args.keyUtf8 === 'string' && args.keyUtf8) return Buffer.from(args.keyUtf8, 'utf8');
    return null;
  }
  function gcmNonce(args) {
    args = args || {};
    const b64 = (typeof args.nonceB64 === 'string' && args.nonceB64) || (typeof args.ivB64 === 'string' && args.ivB64) || (typeof args.ivB64Url === 'string' && args.ivB64Url);
    if (b64) return flexibleB64(b64);
    if (typeof args.ivHex === 'string' && args.ivHex) return hexData(args.ivHex);
    if (typeof args.ivUtf8 === 'string' && args.ivUtf8) return Buffer.from(args.ivUtf8, 'utf8');
    return null;
  }
  function aesCtr(args, encrypt) {
    args = args || {};
    const key = dataFrom(args, 'keyUtf8', 'keyHex', 'keyB64', 'keyB64Url');
    const iv = dataFrom(args, 'ivUtf8', 'ivHex', 'ivB64', 'ivB64Url');
    if (!key || ![16, 24, 32].includes(key.length) || !iv || iv.length < 16) return {};
    const input = encrypt
      ? dataFrom(args, 'plaintextUtf8', 'plaintextHex', 'plaintextB64')
      : dataFrom(args, 'ciphertextUtf8', 'ciphertextHex', 'ciphertextB64', 'ciphertextB64Url');
    if (!input) return {};
    try {
      const cipher = encrypt
        ? crypto.createCipheriv(`aes-${key.length * 8}-ctr`, key, iv.subarray(0, 16))
        : crypto.createDecipheriv(`aes-${key.length * 8}-ctr`, key, iv.subarray(0, 16));
      const result = Buffer.concat([cipher.update(input), cipher.final()]);
      if (encrypt) return { ciphertextB64: result.toString('base64'), ciphertextB64Url: b64url(result), ciphertextHex: result.toString('hex') };
      return { plaintextUtf8: result.toString('utf8'), plaintextHex: result.toString('hex'), b64: result.toString('base64') };
    } catch (_) { return {}; }
  }
  return {
    ...base,
    randomBytes(count) {
      const n = Math.max(0, Math.min(4096, Number(count) || 0));
      const buf = crypto.randomBytes(n);
      return { ...hashPayload(buf), bytes: Array.from(buf) };
    },
    md5Hex(value) {
      return crypto.createHash('md5').update(String(value == null ? '' : value), 'utf8').digest('hex');
    },
    base64EncodeBytes(value) {
      const arr = Array.isArray(value) ? value : (value && typeof value === 'object' && Array.isArray(value.bytes) ? value.bytes : []);
      const buf = Buffer.from(arr.map(x => Number(x) & 255));
      return { b64: buf.toString('base64'), b64url: b64url(buf) };
    },
    utf8ToBytes(value) {
      return Array.from(Buffer.from(String(value == null ? '' : value), 'utf8'));
    },
    hexEncodeBytes(value) {
      const arr = Array.isArray(value) ? value : (value && typeof value === 'object' && Array.isArray(value.bytes) ? value.bytes : []);
      return Buffer.from(arr.map(x => Number(x) & 255)).toString('hex');
    },
    hexDecodeBytes(value) {
      const buf = hexData(value) || Buffer.alloc(0);
      return Array.from(buf);
    },
    hash(value) {
      const args = value || {};
      const data = dataFrom(args, 'dataUtf8', 'dataHex', 'dataB64');
      if (!data) return {};
      return hashPayload(hashData(args.alg || 'sha256', data));
    },
    hashHex(algValue, value) {
      const alg = typeof algValue === 'string' ? algValue : 'sha256';
      const args = value || {};
      const data = dataFrom(args, 'dataUtf8', 'dataHex', 'dataB64');
      if (!data) return '';
      return hashData(alg, data).toString('hex');
    },
    hmac(value) {
      const args = value || {};
      const key = dataFrom(args, 'keyUtf8', 'keyHex', 'keyB64', 'keyB64Url');
      const data = dataFrom(args, 'dataUtf8', 'dataHex', 'dataB64');
      if (!key || !data) return {};
      return hashPayload(hmacData(args.alg || 'sha256', key, data));
    },
    hmacSha256(value) {
      const args = value || {};
      const key = dataFrom(args, 'keyUtf8', 'keyHex', 'keyB64', 'keyB64Url');
      const data = dataFrom(args, 'dataUtf8', 'dataHex', 'dataB64');
      if (!key || !data) return {};
      return hashPayload(hmacData('sha256', key, data));
    },
    gzipCompress(value) {
      const zlib = require('zlib');
      if (value && typeof value === 'object' && !Array.isArray(value) && !Buffer.isBuffer(value)) {
        const args = value;
        const data = dataFrom(args, 'dataUtf8', 'dataHex', 'dataB64') || Buffer.alloc(0);
        const level = Math.max(1, Math.min(9, Number(args.level) || 6));
        try {
          const out = zlib.gzipSync(data, { level });
          return { b64: out.toString('base64'), b64url: b64url(out) };
        } catch (_) { return {}; }
      }
      try {
        const out = zlib.gzipSync(Buffer.from(String(value == null ? '' : value), 'utf8'), { level: 6 });
        return { b64: out.toString('base64'), b64url: b64url(out) };
      } catch (_) { return {}; }
    },
    gzipDecompress(value) {
      const args = value && typeof value === 'object' ? value : { dataUtf8: String(value == null ? '' : value) };
      const data = dataFrom(args, 'dataUtf8', 'dataHex', 'dataB64', 'dataB64Url');
      if (!data) return {};
      try {
        const out = require('zlib').gunzipSync(data);
        return { text: out.toString('utf8'), b64: out.toString('base64'), b64url: b64url(out) };
      } catch (_) { return {}; }
    },
    hkdf(value) {
      const args = value || {};
      const alg = String(args.alg || 'sha256').toLowerCase().includes('512') ? 'sha512' : 'sha256';
      const ikm = dataFrom(args, 'ikmUtf8', 'ikmHex', 'ikmB64', 'ikmB64Url');
      if (!ikm) return {};
      const salt = dataFrom(args, 'saltUtf8', 'saltHex', 'saltB64', 'saltB64Url') || Buffer.alloc(0);
      const info = typeof args.infoUtf8 === 'string' ? args.infoUtf8 : '';
      const len = Math.max(1, Math.min(128, Number(args.len || args.length) || 32));
      try {
        const out = Buffer.from(crypto.hkdfSync(alg, ikm, salt, Buffer.from(info, 'utf8'), len));
        return hashPayload(out);
      } catch (_) { return {}; }
    },
    aesCbcEncrypt(value) {
      const args = value || {};
      const key = dataFrom(args, 'keyUtf8', 'keyHex', 'keyB64');
      const iv = dataFrom(args, 'ivUtf8', 'ivHex', 'ivB64');
      const plain = dataFrom(args, 'plaintextUtf8', 'plaintextHex', 'plaintextB64');
      if (!key || ![16, 24, 32].includes(key.length) || !iv || !plain) return {};
      try {
        const ivData = iv.length === 0 ? Buffer.alloc(16) : iv;
        const cipher = crypto.createCipheriv(`aes-${key.length * 8}-cbc`, key, ivData.subarray(0, 16));
        const out = Buffer.concat([cipher.update(plain), cipher.final()]);
        return { ciphertextB64: out.toString('base64'), ciphertextHex: out.toString('hex') };
      } catch (_) { return {}; }
    },
    aesCtrEncrypt(value) { return aesCtr(value, true); },
    aesCtrDecrypt(value) { return aesCtr(value, false); },
    aesGcmEncrypt(value) {
      const args = value || {};
      const key = gcmKey(args);
      const nonce = gcmNonce(args);
      const plain = dataFrom(args, 'plaintextUtf8', 'plaintextHex', 'plaintextB64');
      if (!key || ![16, 24, 32].includes(key.length) || !nonce || nonce.length !== 12 || !plain) return {};
      try {
        const cipher = crypto.createCipheriv(`aes-${key.length * 8}-gcm`, key, nonce);
        cipher.setAAD(Buffer.from(typeof args.aadUtf8 === 'string' ? args.aadUtf8 : '', 'utf8'));
        const ct = Buffer.concat([cipher.update(plain), cipher.final()]);
        const combined = Buffer.concat([ct, cipher.getAuthTag()]);
        return { ciphertextB64Url: b64url(combined), ciphertextB64: combined.toString('base64'), ciphertextHex: combined.toString('hex') };
      } catch (_) { return {}; }
    },
    aesGcmDecrypt(value) {
      const args = value || {};
      const key = gcmKey(args);
      const nonce = gcmNonce(args);
      const sealed = dataFrom(args, 'ciphertextUtf8', 'ciphertextHex', 'ciphertextB64', 'ciphertextB64Url');
      if (!key || ![16, 24, 32].includes(key.length) || !nonce || nonce.length !== 12 || !sealed || sealed.length < 16) return {};
      try {
        const ct = sealed.subarray(0, sealed.length - 16);
        const tag = sealed.subarray(sealed.length - 16);
        const decipher = crypto.createDecipheriv(`aes-${key.length * 8}-gcm`, key, nonce);
        decipher.setAAD(Buffer.from(typeof args.aadUtf8 === 'string' ? args.aadUtf8 : '', 'utf8'));
        decipher.setAuthTag(tag);
        const plain = Buffer.concat([decipher.update(ct), decipher.final()]);
        return { plaintextUtf8: plain.toString('utf8'), plaintextHex: plain.toString('hex') };
      } catch (_) { return {}; }
    },
  };
}

function parseHeaderBlocks(raw) {
  const blocks = raw.replace(/\r/g, '').split('\n\n').filter(b => b.trim());
  const last = blocks.length ? blocks[blocks.length - 1] : '';
  const lines = last.split('\n');
  const headers = {};
  let status = 0;
  if (lines.length && /^HTTP\//.test(lines[0])) {
    status = Number((lines[0].split(' ')[1] || '0'));
  }
  for (const line of lines.slice(1)) {
    const idx = line.indexOf(':');
    if (idx <= 0) continue;
    const k = line.slice(0, idx).trim();
    const v = line.slice(idx + 1).trim();
    if (headers[k] === undefined) headers[k] = v;
    else headers[k] = headers[k] + ', ' + v;
    headers[k.toLowerCase()] = headers[k];
  }
  return { status, headers };
}

class CookieJar {
  constructor() { this.store = new Map(); }
  hostKey(url) { try { return new URL(url).hostname; } catch (_) { return ''; } }
  headerFor(url) {
    const host = this.hostKey(url);
    const parts = [];
    for (const [k, v] of this.store.entries()) {
      if (k.endsWith('|' + host) || host.endsWith('.' + k.split('|')[0])) parts.push(`${k.split('|')[1]}=${v}`);
    }
    return parts.join('; ');
  }
  absorb(url, headers) {
    let set = headers['set-cookie'] || headers['Set-Cookie'];
    if (!set) return {};
    if (Array.isArray(set)) set = set.join(', ');
    const out = {};
    for (const piece of String(set).split(/\n|,(?=\s*[^;,=]+=)/)) {
      const first = piece.split(';')[0].trim();
      const idx = first.indexOf('=');
      if (idx <= 0) continue;
      const name = first.slice(0, idx).trim();
      const value = first.slice(idx + 1).trim();
      out[name] = value;
      const host = this.hostKey(url);
      this.store.set(`${host}|${name}`, value);
    }
    return out;
  }
}

const jar = new CookieJar();
let tmpSeq = 0;
let ctx = null;
let networkMode = 'http';

function normalizeRequest(input, baseUrl) {
  let req = input || {};
  if (typeof req === 'string') req = { url: req };
  let url = String(req.url || req.URI || '');
  if (url && !/^https?:\/\//i.test(url)) {
    if (url.startsWith('//')) url = 'https:' + url;
    else if (url.startsWith('/')) {
      try { url = new URL(baseUrl).origin + url; } catch (_) { url = baseUrl.replace(/\/+$/, '') + url; }
    } else {
      url = baseUrl.replace(/\/+$/, '') + '/' + url.replace(/^\/+/, '');
    }
  }
  const method = String(req.method || 'GET').toUpperCase();
  let headers = {};
  const rawHeaders = req.headers || {};
  for (const [k, v] of Object.entries(rawHeaders)) {
    if (v !== undefined && v !== null) headers[k] = String(v);
  }
  let uaKey = Object.keys(headers).find(k => k.toLowerCase() === 'user-agent');
  if (!uaKey) headers['User-Agent'] = IOS_UA;
  let body = req.body;
  if (body && typeof body === 'object' && !Buffer.isBuffer(body)) {
    body = JSON.stringify(body);
    if (!Object.keys(headers).some(k => k.toLowerCase() === 'content-type')) headers['Content-Type'] = 'application/json';
  } else if (body !== undefined && body !== null && !Buffer.isBuffer(body)) {
    body = String(body);
  }
  const cookieHeader = req.cookie || req.cookies && typeof req.cookies === 'string' ? (req.cookie || req.cookies) : '';
  if (cookieHeader && !Object.keys(headers).some(k => k.toLowerCase() === 'cookie')) headers['Cookie'] = cookieHeader;
  if (req.cookies && typeof req.cookies === 'object' && !cookieHeader) {
    const c = Object.entries(req.cookies).map(([k, v]) => `${k}=${v}`).join('; ');
    if (c && !Object.keys(headers).some(k => k.toLowerCase() === 'cookie')) headers['Cookie'] = c;
  }
  const jarCookie = jar.headerFor(url);
  if (jarCookie && !Object.keys(headers).some(k => k.toLowerCase() === 'cookie')) headers['Cookie'] = jarCookie;
  return { url, method, headers, body, timeoutMs: Number(req.timeoutMs || req.timeout || 12000), responseType: req.responseType || 'text' };
}

function buildResponse(url, status, rawHeaders, buf, responseType, error) {
  const headers = {};
  for (const [k, v] of Object.entries(rawHeaders || {})) {
    headers[k] = String(v);
    headers[k.toLowerCase()] = String(v);
  }
  const cookies = error ? {} : jar.absorb(url, headers);
  const base64 = buf ? Buffer.from(buf).toString('base64') : '';
  const text = buf ? Buffer.from(buf).toString('utf8') : '';
  const response = {
    ok: !error && status >= 200 && status < 300,
    status: Number(status || 0),
    url: String(url || ''),
    headers,
    text,
    body: responseType === 'base64' ? '' : text,
    bodyBase64: base64,
    cookies,
  };
  if (error) response.error = String(error);
  // 与修复后的 HubRuntime 一致：响应同时可按同步对象读取，也可直接 .then / await。
  Object.defineProperty(response, 'then', {
    enumerable: false,
    configurable: true,
    value: function(resolve, reject) {
      try {
        var plain = {};
        for (var key in response) {
          if (Object.prototype.hasOwnProperty.call(response, key)) plain[key] = response[key];
        }
        if (typeof resolve === 'function') resolve(plain);
      } catch (error) {
        if (typeof reject === 'function') reject(error);
      }
    },
  });
  return response;
}

function syncFetch(input, skipBrowser = false) {
  const req = normalizeRequest(input, baseUrl);
  if (!req.url || !/^https?:\/\//i.test(req.url)) return buildResponse(req.url, 0, {}, Buffer.alloc(0), req.responseType, '无效 URL');
  // 与 HubRuntime.performFetch 一致：browser 模式的 HTML GET 走浏览器抓取通道。
  const accept = Object.entries(req.headers).find(([k]) => k.toLowerCase() === 'accept')?.[1] || '';
  let looksHTML = accept.includes('text/html') || (!accept && req.method === 'GET' && /^https?:\/\/[^/]+\/$/.test(req.url));
  if (!skipBrowser && networkMode === 'browser' && req.method === 'GET' && looksHTML) return browserFetchSync(input);
  const tag = `${process.pid}_${++tmpSeq}`;
  const hdrFile = `/tmp/hub_${tag}.hdr`;
  const bodyFile = `/tmp/hub_${tag}.bin`;
  const reqFile = `/tmp/hub_${tag}.req`;
  const args = ['-sS', '-L', '--compressed', '--max-time', String(Math.max(2, Math.min(20, Math.round(req.timeoutMs / 1000)))), '--proxy', PROXY, '--request', req.method, '--dump-header', hdrFile, '--output', bodyFile, '--write-out', '%{http_code}\n%{url_effective}'];
  for (const [k, v] of Object.entries(req.headers)) args.push('-H', `${k}: ${v}`);
  if (req.body !== undefined && req.body !== null) {
    fs.writeFileSync(reqFile, Buffer.isBuffer(req.body) ? req.body : Buffer.from(String(req.body), 'utf8'));
    args.push('--data-binary', '@' + reqFile);
  }
  args.push(req.url);
  const result = spawnSync('curl', args, { timeout: 18000, maxBuffer: 64 * 1024 * 1024 });
  let status = 0, finalUrl = req.url, rawHeaders = {}, buf = Buffer.alloc(0), error = null;
  try {
    if (result.error) error = result.error.message;
    else if (result.status !== 0) error = `curl exit ${result.status}: ${String(result.stderr || '').trim().slice(0, 200)}`;
    else {
      const meta = String(result.stdout || '').trim().split('\n');
      status = Number(meta[0] || 0);
      finalUrl = meta[1] || req.url;
      if (fs.existsSync(hdrFile)) {
        const parsed = parseHeaderBlocks(fs.readFileSync(hdrFile, 'utf8'));
        if (parsed.status) status = parsed.status;
        rawHeaders = parsed.headers;
      }
      if (fs.existsSync(bodyFile)) buf = fs.readFileSync(bodyFile);
    }
  } catch (e) {
    error = String(e && e.message || e);
  }
  for (const f of [hdrFile, bodyFile, reqFile]) { try { fs.unlinkSync(f); } catch (_) {} }
  return buildResponse(finalUrl, status, rawHeaders, buf, req.responseType, error);
}

async function asyncFetch(input) {
  const req = normalizeRequest(input, baseUrl);
  if (!req.url || !/^https?:\/\//i.test(req.url)) return buildResponse(req.url, 0, {}, Buffer.alloc(0), req.responseType, '无效 URL');
  const accept = Object.entries(req.headers).find(([k]) => k.toLowerCase() === 'accept')?.[1] || '';
  let looksHTML = accept.includes('text/html') || (!accept && req.method === 'GET' && /^https?:\/\/[^/]+\/$/.test(req.url));
  if (networkMode === 'browser' && req.method === 'GET' && looksHTML) return browserFetchSync(input);
  try {
    const response = await undiciFetch(req.url, {
      method: req.method,
      headers: req.headers,
      body: req.method === 'GET' || req.method === 'HEAD' ? undefined : req.body,
      redirect: 'follow',
      dispatcher: agent,
      signal: AbortSignal.timeout(Math.max(2000, Math.min(25000, req.timeoutMs))),
    });
    const rawHeaders = {};
    for (const [k, v] of response.headers.entries()) rawHeaders[k] = v;
    const setCookies = response.headers.getSetCookie ? response.headers.getSetCookie() : [];
    if (setCookies.length) rawHeaders['set-cookie'] = setCookies.join('\n');
    const buf = Buffer.from(await response.arrayBuffer());
    return buildResponse(response.url || req.url, response.status, rawHeaders, buf, req.responseType, null);
  } catch (e) {
    return buildResponse(req.url, 0, {}, Buffer.alloc(0), req.responseType, String(e && e.message || e));
  }
}

function browserFetchSync(input) {
  const req = normalizeRequest(input, baseUrl);
  const keys = Object.keys(req.headers);
  if (!keys.some(k => k.toLowerCase() === 'user-agent')) req.headers['User-Agent'] = BROWSER_UA;
  req.headers['Accept'] = req.headers['Accept'] || 'text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8';
  return syncFetch(req, true);
}

function htmlQuery(html, selector) {
  const $ = cheerioLoad(String(html || ''), { decodeEntities: false });
  let nodes;
  try { nodes = $(String(selector || '')); } catch (_) { return []; }
  const out = [];
  nodes.each((_, el) => {
    if (!el || el.type !== 'tag') return;
    const attrs = {};
    for (const [k, v] of Object.entries(el.attribs || {})) attrs[k] = String(v);
    let inner = '';
    try { inner = $(el).html() || ''; } catch (_) {}
    let outer = '';
    try { outer = $.html(el) || ''; } catch (_) {}
    let text = '';
    try { text = $(el).text() || ''; } catch (_) {}
    out.push({ html: inner, outerHtml: outer, text: text.replace(/\s+/g, ' ').trim(), attrs, tag: String(el.tagName || el.name || '').toLowerCase() });
  });
  return out;
}

let baseUrl = '';
let pkg = null;
let pkgData = null;
const storage = new Map();
const logs = [];
let calls = 0;

function makeHost() {
  const manifest = pkg.manifest || {};
  const network = manifest.network || {};
  networkMode = String(network.mode || 'http').toLowerCase();
  const origins = Array.isArray(network.origins) ? network.origins : [];
  const firstOrigin = origins.find(o => typeof o === 'string' && !o.includes('*')) || origins[0] || '';
  baseUrl = String(firstOrigin || '').replace(/\/+$/, '');
  const info = {
    id: manifest.id,
    name: manifest.name,
    version: manifest.version || '1.0',
    apiVersion: manifest.apiVersion || '1',
    baseUrl,
    origins,
    mediaOrigins: network.mediaOrigins || [],
    publishOrigins: network.publishOrigins || [],
    mode: network.mode || 'http',
    networkMode: String(network.mode || 'http').toLowerCase(),
    limits: { timeoutMs: 15000 },
  };
  return {
    info,
    auth: { token: '' },
    storage: {
      get(key) { const v = storage.get(String(key)); return v === undefined ? null : v; },
      set(key, value) { if (value === null || value === undefined) storage.delete(String(key)); else storage.set(String(key), String(value)); },
      getItem(key) { return this.get(key); },
      setItem(key, value) { return this.set(key, value); },
      remove(key) { storage.delete(String(key)); },
    },
    crypto: extendedCryptoHost(),
    fetch(input) { calls++; return syncFetch(input); },
    fetchAsync(input) { calls++; return asyncFetch(input); },
    browserFetch(input) { calls++; return browserFetchSync(input); },
    htmlQuery,
  };
}

function imageKind(buf) {
  if (!buf || buf.length < 12) return null;
  if (buf[0] === 0xff && buf[1] === 0xd8 && buf[2] === 0xff) return 'jpeg';
  if (buf[0] === 0x89 && buf[1] === 0x50 && buf[2] === 0x4e && buf[3] === 0x47) return 'png';
  if (buf.slice(0, 3).toString('ascii') === 'GIF') return 'gif';
  if (buf.slice(0, 4).toString('ascii') === 'RIFF' && buf.slice(8, 12).toString('ascii') === 'WEBP') return 'webp';
  if (buf.slice(4, 11).toString('ascii') === 'ftypavi' || buf.slice(4, 12).toString('ascii') === 'ftypavif') return 'avif';
  if (buf.slice(0, 2).toString('ascii') === 'BM') return 'bmp';
  if (buf.slice(0, 2).toString('ascii') === '//' || buf.slice(0, 2).toString('ascii') === '/*') return 'maybe-svg';
  return null;
}

function decryptImage(data, config) {
  if (!config || !config.key) return null;
  const algorithm = String(config.algorithm || 'aes').toLowerCase();
  if (algorithm.includes('xor')) {
    const key = Buffer.from(String(config.key), String(config.keyEncoding || 'utf8').toLowerCase().includes('hex') ? 'hex' : 'utf8');
    if (!key.length) return null;
    const start = Math.max(0, Math.min(data.length, Number(config.offset) || 0));
    const limit = config.limit == null ? data.length : Number(config.limit);
    const end = limit <= 0 ? start : Math.max(start, Math.min(data.length, start + limit));
    const out = Buffer.from(data);
    for (let i = start; i < end; i++) out[i] = out[i] ^ key[i % key.length];
    return out;
  }
  const clean = String(config.key).trim();
  let key;
  if (clean.length === 32 && /^[0-9a-fA-F]+$/.test(clean)) key = Buffer.from(clean, 'hex');
  else key = Buffer.from(clean, 'utf8');
  const ivText = String(config.iv || '').trim();
  let iv;
  if (ivText.length === 32 && /^[0-9a-fA-F]+$/.test(ivText)) iv = Buffer.from(ivText, 'hex');
  else if (ivText) iv = Buffer.from(ivText, 'utf8');
  else iv = Buffer.alloc(16);
  if (![16, 24, 32].includes(key.length) || data.length === 0 || data.length % 16 !== 0) return null;
  try {
    const decipher = crypto.createDecipheriv(`aes-${key.length * 8}-cbc`, key, iv.length === 16 ? iv : iv.subarray(0, 16));
    decipher.setAutoPadding(false);
    let plain = Buffer.concat([decipher.update(data), decipher.final()]);
    if (plain.length && plain[plain.length - 1] > 0 && plain[plain.length - 1] <= 16) {
      const pad = plain[plain.length - 1];
      const tail = plain.subarray(plain.length - pad);
      if (tail.every(b => b === pad)) plain = plain.subarray(0, plain.length - pad);
    }
    return plain;
  } catch (_) { return null; }
}

async function probeCover(url, referer, decryptConfig) {
  const start = Date.now();
  if (!url) return { ok: false, error: '空封面地址' };
  if (url.startsWith('data:')) {
    const comma = url.indexOf(',');
    const raw = comma >= 0 ? flexibleB64(url.slice(comma + 1)) : Buffer.alloc(0);
    const kind = imageKind(raw) || (decryptConfig ? imageKind(decryptImage(raw, decryptConfig)) : null);
    return { ok: !!kind, kind, ms: Date.now() - start, bytes: raw.length, status: 200, dataURL: true };
  }
  if (!/^https?:\/\//i.test(url)) return { ok: false, error: '非 http(s) 地址' };
  try {
    const res = await undiciFetch(url, {
      headers: {
        'User-Agent': IOS_UA,
        'Referer': referer || '',
        'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
        'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
        ...(jar.headerFor(url) ? { 'Cookie': jar.headerFor(url) } : {}),
      },
      redirect: 'follow', dispatcher: agent, signal: AbortSignal.timeout(15000),
    });
    const buf = Buffer.from(await res.arrayBuffer());
    let kind = imageKind(buf);
    let decrypted = false;
    if (!kind && decryptConfig && res.status >= 200 && res.status < 300) {
      const plain = decryptImage(buf, decryptConfig);
      const k2 = imageKind(plain);
      if (k2) { kind = k2; decrypted = true; }
    }
    if (!(res.status >= 200 && res.status < 300 && kind) && referer) {
      try {
        const r2 = await undiciFetch(url, {
          headers: {
            'User-Agent': IOS_UA,
            'Accept': 'image/avif,image/webp,image/apng,image/*,*/*;q=0.8',
            'Accept-Language': 'zh-CN,zh;q=0.9,en;q=0.6',
            ...(jar.headerFor(url) ? { 'Cookie': jar.headerFor(url) } : {}),
          },
          redirect: 'follow', dispatcher: agent, signal: AbortSignal.timeout(15000),
        });
        const buf2 = Buffer.from(await r2.arrayBuffer());
        let kind2 = imageKind(buf2);
        let dec2 = false;
        if (!kind2 && decryptConfig && r2.status >= 200 && r2.status < 300) {
          const plain2 = decryptImage(buf2, decryptConfig);
          const k3 = imageKind(plain2);
          if (k3) { kind2 = k3; dec2 = true; }
        }
        if (r2.status >= 200 && r2.status < 300 && kind2) {
          return { ok: true, status: r2.status, kind: kind2, bytes: buf2.length, ms: Date.now() - start, decrypted: dec2, contentType: r2.headers.get('content-type') || '', url: r2.url, retriedWithoutReferer: true };
        }
      } catch (_) {}
    }
    return { ok: res.status >= 200 && res.status < 300 && !!kind, status: res.status, kind, bytes: buf.length, ms: Date.now() - start, decrypted, contentType: res.headers.get('content-type') || '', url: res.url };
  } catch (e) {
    return { ok: false, error: String(e && e.message || e), ms: Date.now() - start };
  }
}

function parsePlayback(raw) {
  if (typeof raw === 'string' && raw) return { url: raw, headers: {} };
  if (!raw || typeof raw !== 'object') return null;
  let streams = {};
  if (raw.streams && typeof raw.streams === 'object') {
    for (const [k, v] of Object.entries(raw.streams)) if (typeof v === 'string' && v) streams[k] = v;
  }
  let url = [raw.video_url, raw.url, raw.play_url, raw.mp4].find(x => typeof x === 'string' && x.trim()) || streams.main || Object.values(streams)[0] || '';
  if (!url && Array.isArray(raw.lines)) {
    for (const line of raw.lines) {
      if (line && (line.url || line.video_url)) { url = line.url || line.video_url; break; }
    }
  }
  if (!url) return null;
  const headers = {};
  if (raw.headers && typeof raw.headers === 'object') for (const [k, v] of Object.entries(raw.headers)) headers[k] = String(v);
  return { url: String(url), headers };
}

function resolveURL(url, base) {
  try { return new URL(url, base || baseUrl + '/').toString(); } catch (_) { return url; }
}

async function probeHLS(url, headers, depth = 0) {
  const start = Date.now();
  const res = await undiciFetch(url, {
    headers,
    redirect: 'follow', dispatcher: agent, signal: AbortSignal.timeout(15000),
  });
  const ct = (res.headers.get('content-type') || '').toLowerCase();
  const text = await res.text();
  if (!(res.status >= 200 && res.status < 300)) return { ok: false, stage: 'playlist', status: res.status, ms: Date.now() - start, contentType: ct };
  if (!text.includes('#EXTM3U')) return { ok: false, stage: 'playlist', status: res.status, error: '非 m3u8 内容', ms: Date.now() - start };
  const lines = text.split(/\r?\n/).map(x => x.trim()).filter(Boolean);
  const variantPlaylist = lines.find(x => !x.startsWith('#'));
  const isMaster = text.includes('#EXT-X-STREAM-INF');
  if (isMaster && variantPlaylist && depth < 2) {
    const next = resolveURL(variantPlaylist, res.url || url);
    const child = await probeHLS(next, headers, depth + 1);
    return { ...child, masterStatus: res.status, masterMs: Date.now() - start, variant: next, ms: Date.now() - start };
  }
  // media playlist: find first non-comment segment (skip keys/maps)
  const seg = lines.find(x => !x.startsWith('#'));
  if (!seg) return { ok: false, stage: 'media-playlist', status: res.status, error: '无媒体分片', ms: Date.now() - start };
  const segURL = resolveURL(seg, res.url || url);
  const segStart = Date.now();
  try {
    const sr = await undiciFetch(segURL, {
      headers: { ...headers },
      redirect: 'follow', dispatcher: agent, signal: AbortSignal.timeout(15000),
    });
    let bytesRead = 0;
    try {
      const reader = sr.body && sr.body.getReader ? sr.body.getReader() : null;
      if (reader) {
        while (bytesRead < 262144) {
          const { done, value } = await reader.read();
          if (done) break;
          bytesRead += value ? value.byteLength : 0;
        }
        try { await reader.cancel(); } catch (_) {}
      } else {
        bytesRead = Buffer.from(await sr.arrayBuffer()).length;
      }
    } catch (_) {}
    return { ok: sr.status >= 200 && sr.status < 300 && bytesRead > 0, stage: 'segment', status: sr.status, segmentStatus: sr.status, bytes: bytesRead, firstSegmentMs: Date.now() - segStart, ms: Date.now() - start, contentType: sr.headers.get('content-type') || '', segmentURL: segURL, mediaPlaylistStatus: res.status };
  } catch (e) {
    return { ok: false, stage: 'segment', error: String(e && e.message || e), ms: Date.now() - start, segmentURL: segURL };
  }
}

async function probePlayback(pb, referer) {
  if (!pb) return { ok: false, error: '未解析到播放地址' };
  const url = resolveURL(pb.url);
  const isHLS = /\.m3u8(\?|$)/i.test(url) || /m3u8/i.test(url) || /\/hls\//i.test(url);
  const headers = {
    'User-Agent': IOS_UA,
    ...(isHLS && referer ? { 'Referer': referer } : {}),
    ...pb.headers,
  };
  const hasHeader = (name) => Object.keys(headers).some(k => k.toLowerCase() === name);
  if (isHLS && !hasHeader('referer') && referer) headers['Referer'] = referer;
  if (!hasHeader('user-agent')) headers['User-Agent'] = IOS_UA;
  const cookie = jar.headerFor(url);
  if (cookie && !hasHeader('cookie')) headers['Cookie'] = cookie;
  const start = Date.now();
  if (!/^https?:\/\//i.test(url)) return { ok: false, error: '播放地址不是 http(s)', url };
  try {
    if (/\.m3u8(\?|$)/i.test(url) || /m3u8/i.test(url)) {
      const r = await probeHLS(url, headers);
      return { ...r, totalMs: Date.now() - start, url, kind: 'hls' };
    }
    const res = await undiciFetch(url, {
      headers: { ...headers, 'Range': 'bytes=0-262143' },
      redirect: 'follow', dispatcher: agent, signal: AbortSignal.timeout(15000),
    });
    const buf = Buffer.from(await res.arrayBuffer());
    const ct = (res.headers.get('content-type') || '').toLowerCase();
    const textPeek = buf.length > 8 ? buf.subarray(0, 16).toString('utf8') : '';
    if (textPeek.includes('#EXTM3U')) {
      // 播放地址无 .m3u8 后缀，按 HLS 回退
      return { ...(await probeHLS(url, headers)), totalMs: Date.now() - start, url, kind: 'hls-fallback' };
    }
    const hasMP4 = buf.includes(Buffer.from('ftyp')) || buf.slice(0, 4).toString('ascii') === 'ftyp';
    return {
      ok: res.status >= 200 && res.status < 300 && buf.length > 0,
      stage: 'direct', status: res.status, bytes: buf.length,
      totalMs: Date.now() - start, firstSegmentMs: Date.now() - start,
      contentType: ct, url, kind: hasMP4 ? 'mp4' : (ct.includes('video') ? 'video' : 'binary'), isMP4: hasMP4,
    };
  } catch (e) {
    return { ok: false, error: String(e && e.message || e), totalMs: Date.now() - start, url };
  }
}

function extractFirstItem(raw) {
  const items = [];
  function consider(obj) {
    if (!obj || typeof obj !== 'object') return;
    const id = obj.id ?? obj.video_id ?? obj.slug ?? obj.vodId;
    if (id !== undefined && id !== null && String(id).trim()) {
      const title = obj.title || obj.name || obj.vodName || '未命名';
      const cover = obj.cover || obj.poster || obj.pic || obj.thumbnail || obj.image || obj.vodPic || '';
      items.push({
        id, numericID: /^-?\d+$/.test(String(id)), title: String(title), cover: String(cover),
        cate: obj.cate_name || obj.cateName || obj.category || '',
        tags: Array.isArray(obj.tags) ? obj.tags : [],
      });
    }
  }
  if (Array.isArray(raw)) {
    for (const sec of raw) {
      if (sec && Array.isArray(sec.items)) sec.items.forEach(consider); else consider(sec);
    }
  } else if (raw && typeof raw === 'object') {
    const list = raw.items || raw.list || raw.videos || raw.results || [];
    if (Array.isArray(list)) list.forEach(consider);
  }
  return items;
}

async function callWithTimeout(method, input, timeoutMs = 38000) {
  const mod = vm.runInContext('module.exports', ctx);
  const fn = mod && mod[method];
  if (typeof fn !== 'function') {
    const err = new Error('源未实现方法: ' + method);
    err.code = 'METHOD_MISSING';
    throw err;
  }
  const cloneInput = JSON.parse(JSON.stringify(input === undefined ? {} : input));
  let timer;
  const timeout = new Promise((_, reject) => {
    timer = setTimeout(() => reject(new Error(`调用 ${method} 超时`)), timeoutMs);
  });
  try {
    const value = await Promise.race([Promise.resolve(fn(cloneInput, ctxHost)), timeout]);
    return JSON.parse(JSON.stringify(value === undefined ? null : value));
  } finally {
    clearTimeout(timer);
  }
}

function errInfo(e) {
  return { message: String(e && e.message || e), name: String(e && e.name || 'Error'), code: e && e.code || undefined, stack: String(e && e.stack || '').split('\n').slice(0, 4).join(' | ') };
}

let ctxHost = null;

async function main() {
  const result = {
    slug: SLUG,
    mode: MODE,
    startedAt: new Date().toISOString(),
    importMeta: {},
    stages: {},
    samples: {},
    runtimeErrors: [],
    networkCalls: 0,
  };
  try {
    const raw = fs.readFileSync(path.join(ROOT, 'packages', SLUG + '.json'), 'utf8');
    pkg = JSON.parse(raw);
    pkgData = pkg;
  } catch (e) {
    result.stages.load = { ok: false, error: errInfo(e) };
    return result;
  }
  const manifest = pkg.manifest || {};
  result.importMeta = {
    id: manifest.id || '',
    name: manifest.name || '',
    version: manifest.version || '',
    origins: manifest.network && manifest.network.origins || [],
    mode: manifest.network && manifest.network.mode || '',
    capabilities: manifest.capabilities || {},
    channels: (manifest.catalog && manifest.catalog.channels) || [],
    imageDecrypt: manifest.media && manifest.media.imageDecrypt || null,
  };
  try {
    let host = makeHost();
    ctxHost = host;
    const sandbox = {
      host,
      console: { log: (...a) => logs.push(a.map(String).join(' ')), warn: (...a) => logs.push(a.map(String).join(' ')), error: (...a) => logs.push(a.map(String).join(' ')) },
      setTimeout, clearTimeout, setInterval, clearInterval,
      TextEncoder, TextDecoder, URL, URLSearchParams, atob, btoa,
      Promise, JSON, Math, Date, RegExp, Map, Set,
    };
    ctx = vm.createContext(sandbox);
    vm.runInContext('var module={exports:{}};var exports=module.exports;', ctx, { timeout: 5000 });
    vm.runInContext(String(pkg.code || '') + '\n;', ctx, { filename: `hub://${SLUG}.js`, timeout: 10000 });
    result.stages.load = { ok: true };
  } catch (e) {
    result.stages.load = { ok: false, error: errInfo(e) };
    return result;
  }

  // home
  let homeRaw = null, homeErr = null;
  try {
    homeRaw = await callWithTimeout('home', { page: 1, size: 24 });
    result.stages.home = { ok: true, rawType: Array.isArray(homeRaw) ? 'array' : typeof homeRaw };
  } catch (e) {
    homeErr = errInfo(e);
    result.stages.home = { ok: false, error: homeErr };
  }
  let homeItems = homeRaw ? extractFirstItem(homeRaw) : [];
  if (!homeItems.length && !homeErr) {
    try {
      const rankRaw = await callWithTimeout('rank', { kind: 'hot', page: 1, size: 24 });
      const rankItems = extractFirstItem(rankRaw);
      result.stages.homeFallbackRank = { ok: true, count: rankItems.length, raw: rankRaw };
      if (rankItems.length) { homeRaw = rankRaw; homeItems = rankItems; result.stages.home = { ok: true, rawType: Array.isArray(rankRaw) ? 'array' : typeof rankRaw, via: 'rank' }; }
    } catch (e) {
      result.stages.homeFallbackRank = { ok: false, error: errInfo(e) };
    }
  }
  result.stages.home.count = homeItems.length;
  result.samples.homeRaw = homeRaw;
  if (homeItems.length) result.samples.firstItem = homeItems[0];
  else if (homeRaw) result.samples.homeRawEmpty = true;

  // category
  const channels = (manifest.catalog && Array.isArray(manifest.catalog.channels)) ? manifest.catalog.channels.filter(c => c && String(c.kind || 'video').toLowerCase() !== 'post') : [];
  result.importMeta.channels = channels;
  if (channels.length) {
    const ch = channels[0];
    try {
      const catRaw = await callWithTimeout('category', { cate: ch.id, sort: '', page: 1, size: 24 });
      const catItems = extractFirstItem(catRaw);
      result.stages.category = { ok: true, channel: ch.id, label: ch.label, count: catItems.length };
      result.samples.categoryRaw = catRaw;
      if (!homeItems.length && catItems.length) result.samples.firstItem = catItems[0];
    } catch (e) {
      result.stages.category = { ok: false, channel: ch.id, label: ch.label, error: errInfo(e) };
    }
  } else {
    result.stages.category = { ok: null, skipped: true, reason: 'manifest.catalog.channels 为空' };
  }

  // detail + playback
  const first = result.samples.firstItem;
  if (first) {
    const idValue = first.numericID && String(Number(first.id)) === String(first.id) ? Number(first.id) : first.id;
    try {
      const detailRaw = await callWithTimeout('detail', { id: idValue });
      result.stages.detail = { ok: true, rawType: detailRaw && typeof detailRaw === 'object' ? (Array.isArray(detailRaw) ? 'array' : 'object') : typeof detailRaw };
      result.samples.detailRaw = detailRaw;
      try {
        const relRaw = await callWithTimeout('related', { id: idValue }, 15000);
        result.stages.related = { ok: true, count: extractFirstItem(relRaw).length };
        result.samples.relatedRaw = relRaw;
      } catch (e) {
        result.stages.related = { ok: false, optional: true, error: errInfo(e) };
      }
      let pbRaw = null, pbMethod = 'playback', pbErr = null;
      try {
        pbRaw = await callWithTimeout('playback', { id: idValue, ep: 1 });
      } catch (e) {
        const m = String(e && e.message || '');
        if (e && e.code === 'METHOD_MISSING') {
          pbMethod = 'play';
          try { pbRaw = await callWithTimeout('play', { id: idValue, ep: 1 }); }
          catch (e2) { pbErr = errInfo(e2); }
        } else pbErr = errInfo(e);
      }
      if (pbErr) {
        result.stages.playback = { ok: false, method: pbMethod, error: pbErr };
      } else {
        result.samples.playbackRaw = pbRaw;
        const pb = parsePlayback(pbRaw);
        result.stages.playback = { ok: !!pb, method: pbMethod, parsed: pb ? { url: pb.url, headers: pb.headers } : null };
        if (pb) {
          if (MODE === 'full') {
            const referer = baseUrl ? baseUrl + '/' : '';
            result.stages.playbackProbe = await probePlayback(pb, referer);
          }
        }
      }
    } catch (e) {
      result.stages.detail = { ok: false, error: errInfo(e) };
    }

    // covers (up to 3 from home)
    if (MODE === 'full') {
      const covers = homeItems.slice(0, 3).map(x => x.cover).filter(Boolean);
      if (!covers.length) {
        result.stages.cover = { ok: false, error: '首页条目无封面字段' };
      } else {
        const referer = baseUrl ? baseUrl + '/' : '';
        const probes = await Promise.all(covers.map(c => probeCover(resolveURL(c), referer, result.importMeta.imageDecrypt)));
        result.stages.cover = { ok: probes.some(p => p.ok), count: covers.length, results: probes };
      }
    }
  } else {
    result.stages.detail = { ok: null, skipped: true, reason: '首页/分类没有可用条目，无法继续详情与播放' };
    if (MODE === 'full') result.stages.cover = { ok: null, skipped: true, reason: '首页无条目' };
  }
  result.networkCalls = calls;
  result.logs = logs.slice(0, 20);
  result.finishedAt = new Date().toISOString();
  return result;
}

main().then(r => {
  process.stdout.write(JSON.stringify(r));
}).catch(e => {
  process.stdout.write(JSON.stringify({ slug: SLUG, mode: MODE, fatal: errInfo(e) }));
});