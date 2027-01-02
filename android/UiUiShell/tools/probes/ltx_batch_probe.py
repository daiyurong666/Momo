import base64, json, os, time, gzip, secrets
import requests
from cryptography.hazmat.primitives.asymmetric import ec
from cryptography.hazmat.primitives import hashes
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.ciphers.aead import AESGCM

BASE='https://ltxlib.dpdns.org'
UA='Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36'
PROXIES={'http':'http://127.0.0.1:17890','https':'http://127.0.0.1:17890'}
def b64u(b): return base64.urlsafe_b64encode(b).rstrip(b'=').decode()
def unb64u(s): return base64.urlsafe_b64decode(s+'='*((4-len(s)%4)%4))

s=requests.Session(); s.proxies=PROXIES
s.headers.update({'User-Agent':UA,'Origin':BASE,'Referer':BASE+'/','Accept-Language':'zh-CN,zh;q=0.9,en;q=0.8'})
ck=json.load(open('/tmp/ltx_cookies.json'))
for c in ck:
    if c['name']=='ltx_crypto': continue
    s.cookies.set(c['name'],c['value'],domain=c.get('domain','ltxlib.dpdns.org'),path=c.get('path','/'))

# refresh root to keep clearance alive
r0=s.get(BASE+'/',timeout=20); print('root',r0.status_code,len(r0.text))

priv=ec.generate_private_key(ec.SECP256R1())
nums=priv.public_key().public_numbers()
pub=b'\x04'+nums.x.to_bytes(32,'big')+nums.y.to_bytes(32,'big')
r=s.post(BASE+'/api/crypto/session',json={'v':1,'publicKey':b64u(pub)},timeout=30)
print('session',r.status_code, r.headers.get('content-type'), r.text[:180])
r.raise_for_status(); sess=r.json(); sid=sess['sid']; srv=unb64u(sess['publicKey']); salt=unb64u(sess['salt'])
peer=ec.EllipticCurvePublicKey.from_encoded_point(ec.SECP256R1(),srv)
shared=priv.exchange(ec.ECDH(),peer)
key=HKDF(algorithm=hashes.SHA256(),length=32,salt=salt,info=('ltx-api-response-v1:'+sid).encode()).derive(shared)

def call(method,path_query,body=None,retries=3):
    for attempt in range(retries):
        rid=b64u(secrets.token_bytes(16))
        h={'X-LTX-Session':sid,'X-LTX-Request':rid,'Accept':'application/json, application/vnd.ltx.encrypted+json'}
        data=None
        if body is not None:
            h['Content-Type']='application/json'; data=json.dumps(body,ensure_ascii=False,separators=(',',':')).encode()
        rr=s.request(method,BASE+path_query,headers=h,data=data,timeout=60)
        ct=rr.headers.get('content-type','').lower()
        if rr.status_code==429:
            ra=0
            try: ra=int(rr.json().get('retry_after',0))
            except Exception: pass
            print('429 wait',ra or 5); time.sleep(min(90,ra+1)); continue
        if rr.status_code!=200: return rr.status_code, ct, rr.text[:200]
        if 'application/vnd.ltx.encrypted+json' in ct:
            env=rr.json(); iv=unb64u(env['iv']); ct_b=unb64u(env['body']); enc=env.get('encoding','identity')
            aad=json.dumps(['ltx-api-response-v1',env.get('sid',sid),env.get('rid',rid),method,path_query,rr.status_code,enc],ensure_ascii=False,separators=(',',':')).encode()
            plain=AESGCM(key).decrypt(iv,ct_b,aad)
            if enc=='gzip': plain=gzip.decompress(plain)
            return rr.status_code, ct, json.loads(plain)
        return rr.status_code, ct, rr.json()
    return 429,'rate',{'error':'rate limited after retries'}

st,ct,page=call('GET','/api/items?limit=5&offset=0')
print('items',st,ct, list(page)[:8] if isinstance(page,dict) else page)
items=page.get('items',[]) if isinstance(page,dict) else []
codes=[it.get('code') for it in items if it.get('code')][:3] or ['KUSE-034']
body={'wantCodes':codes,'status':'all','metadata':True,'limit':len(codes)}
st2,ct2,res=call('POST','/api/items/query',body)
print('query',st2,ct2, json.dumps(res,ensure_ascii=False)[:500])
out={'proxy':'http://127.0.0.1:17890','page_status':st,'page_total':page.get('total') if isinstance(page,dict) else None,
     'codes':codes,'query_status':st2,'query_count':len(res.get('items',[])) if isinstance(res,dict) else 0,
     'sample_keys': list((res.get('items') or [{}])[0].keys()), 'links':[{k:it.get(k) for k in ('code','link','linkType','linkPending','size')} for it in (res.get('items',[]) if isinstance(res,dict) else [])],
     'raw_keys': list(res)[:18] if isinstance(res,dict) else None}
open('/home/user/Doubao/chats/38461850332076034/ltx_batch_probe_result.json','w').write(json.dumps(out,ensure_ascii=False,indent=2))
print('RESULT',json.dumps(out,ensure_ascii=False)[:800])
