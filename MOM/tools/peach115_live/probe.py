import json, base64, urllib.request, urllib.parse, http.cookiejar, os, secrets, sys

SEED = bytes.fromhex(
"f0e569aebfdcbf8a1a45e8be7da673b8"
"de8fe7c445da86c49b648b146ab4f1aa"
"3801359e26692c86006b4fa5363462a6"
"2a966818f24afdbd6b978f4d8f8913b7"
"6c8e93ed0e0d483ed72f88d8fefe7e86"
"50954fd1eb832634db667b9c7e9d7a81"
"32eab633de3aa95934663baaba816048"
"b9d5819cf86c8477ff5478265fbee81e"
"369f34805c452c9b76d51b8fccc3b8f5")
CLIENT_KEY = bytes.fromhex("7806ad4c33865d184c013f46")
MODULUS = int(
"8686980c0f5a24c4b9d43020cd2c22703ff3f450756529058b1cf88f09b86021"
"36477198a6e2683149659bd122c33592fdb5ad47944ad1ea4d36c6b172aad633"
"8c3bb6ac6227502d010993ac967d1aef00f0c8e038de2e4d3bc2ec368af2e9f1"
"0a6f1eda4f7262f136420c07c331b871bf139f74f3010e3c4fe57df3afb71683", 16)
E = 65537
RSA = 128

def derive(seed, size):
    return bytes((((seed[i] + SEED[size*i]) & 0xff) ^ SEED[size*(size-i-1)]) for i in range(size))

def xort(data, key):
    d = bytearray(data)
    if not d or not key: return bytes(d)
    m = len(d) % 4
    for i in range(m): d[i] ^= key[i % len(key)]
    for i in range(m, len(d)): d[i] ^= key[(i-m) % len(key)]
    return bytes(d)

def rsa_encrypt(raw):
    n = secrets.randbits(8*102)  # actually padding random bytes
    pad_len = RSA - len(raw) - 3
    pad = bytes((b % 255) + 1 for b in os.urandom(pad_len))
    block = b'\x00\x02' + pad + b'\x00' + raw
    c = pow(int.from_bytes(block, 'big'), E, MODULUS)
    return c.to_bytes(RSA, 'big')

def rsa_decrypt(data):
    out = b''
    for i in range(0, len(data), RSA):
        block = pow(int.from_bytes(data[i:i+RSA], 'big'), E, MODULUS).to_bytes(RSA, 'big')
        idx = block.index(0, 1)
        out += block[idx+1:]
    return out

def encode_payload(payload):
    key = os.urandom(16)
    body = bytearray(payload)
    body = bytearray(xort(bytes(body), derive(key[:4], 4)))
    body.reverse()
    body = bytearray(xort(bytes(body), CLIENT_KEY))
    raw = key + bytes(body)
    # chunk 117 max (only one here)
    enc = b''.join(rsa_encrypt(raw[i:i+117]) for i in range(0, len(raw), 117))
    return base64.b64encode(enc).decode(), key

def decode_payload(enc_b64, session_key):
    dec = rsa_decrypt(base64.b64decode(enc_b64))
    body = bytearray(dec[16:])
    body = bytearray(xort(bytes(body), derive(dec[:12], 12)))
    body.reverse()
    body = bytearray(xort(bytes(body), derive(session_key, 4)))
    return bytes(body)

def main():
    cred = json.load(open(sys.argv[1]))
    acct = cred['accounts'][0]
    cookie = acct['cookie']
    cid = acct['mounts'][0]['identifier']
    print('cid', cid, 'name', acct['mounts'][0]['name'], 'cookie_len', len(cookie))

    def req(url, data=None, headers=None):
        h = {'Cookie': cookie, 'User-Agent': 'Mozilla/5.0 115Browser/27.0.5.7', 'Referer': 'https://115.com/', 'Accept': 'application/json'}
        if headers: h.update(headers)
        if isinstance(data, str): data = data.encode()
        r = urllib.request.Request(url, data=data, headers=h)
        try:
            with urllib.request.urlopen(r, timeout=25) as resp:
                return resp.status, dict(resp.headers), resp.read()
        except urllib.error.HTTPError as e:
            return e.code, dict(e.headers), e.read()

    q = urllib.parse.urlencode({'cid': cid, 'offset': 0, 'limit': 20, 'order': 'user_ptime', 'asc': 0, 'show_dir': 1, 'cur': 1})
    st, hdr, body = req('https://webapi.115.com/files?' + q)
    print('files status', st, 'len', len(body))
    try:
        j = json.loads(body)
        print('keys', list(j.keys())[:15], 'state', j.get('state'), 'count', j.get('count'), 'data_len', len(j.get('data') or []))
        for it in (j.get('data') or [])[:5]:
            print({k: it.get(k) for k in ['n','cid','fid','pc','s','tp','ico','sha']})
    except Exception as e:
        print('parse err', e, body[:300])

if __name__ == '__main__':
    main()
