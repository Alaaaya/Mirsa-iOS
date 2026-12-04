"""OFFLINE TEST ONLY. No production imports, IO channels or Apple trust claims."""
import base64, hashlib, json, struct
from pathlib import Path
import cryptography
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PrivateKey
from cryptography.hazmat.primitives.kdf.hkdf import HKDF
from cryptography.hazmat.primitives.ciphers.aead import AESGCM
from cryptography.exceptions import InvalidTag
B=lambda b:base64.b64encode(b).decode('ascii')
R=bytes.fromhex('a0a1a2a3a4a5a6a7a8a9aaabacadaeafb0b1b2b3b4b5b6b7b8b9babbbcbdbebf')
S=bytes.fromhex('c0c1c2c3c4c5c6c7c8c9cacbcccdcecfd0d1d2d3d4d5d6d7d8d9dadbdcdddedf')
rid='e0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff'
nonce=bytes.fromhex('101112131415161718191a1b')
plaintext=b'{"v":3,"request_id":"e0e1e2e3e4e5e6e7e8e9eaebecedeeeff0f1f2f3f4f5f6f7f8f9fafbfcfdfeff","fixture":"synthetic crypto only"}'
r=X25519PrivateKey.from_private_bytes(R)
s=X25519PrivateKey.from_private_bytes(S)
raw=lambda p:p.public_bytes(serialization.Encoding.Raw,serialization.PublicFormat.Raw)
rp,sp=raw(r.public_key()),raw(s.public_key())
fields=['MirsaNativeRefresh/v3',rid,'1800000000','1800000600','com.example.mirsa.fixture','TESTTEAM01',B(rp),B(sp),hashlib.sha256(b'TEST-DEVICE-0001').hexdigest()]
aad=('\n'.join(fields)+'\n').encode()
shared=s.exchange(r.public_key())
assert shared==r.exchange(s.public_key()) and any(shared)
info=b'MirsaNativeRefresh/v3/key\0'+hashlib.sha256(aad).digest()
key=HKDF(algorithm=hashes.SHA256(),length=32,salt=bytes.fromhex(rid),info=info).derive(shared)
sealed=AESGCM(key).encrypt(nonce,plaintext,aad)
ct,tag=sealed[:-16],sealed[-16:]
frame=lambda b:struct.pack('>Q',len(b))+b
digest=hashlib.sha256(b'MirsaNativeRefresh/v3/approval\0'+b''.join(map(frame,(aad,nonce,ct,tag)))).hexdigest()
out={k:v.hex() for k,v in dict(recipient_public=rp,sender_public=sp,plaintext=plaintext,aad=aad,shared_secret=shared,info=info,key=key,ciphertext=ct,tag=tag).items()}
out.update(digest=digest,display=' '.join(digest[i:i+4] for i in range(0,64,4)),cryptography_version=cryptography.__version__,scope='crypto framing ONLY; plaintext deliberately not valid typed credential payload')
assert AESGCM(key).decrypt(nonce,ct+tag,aad)==plaintext
checks=0
for i,field in enumerate(fields):
    mutated=fields.copy();mutated[i]=field+'X'
    try: AESGCM(key).decrypt(nonce,sealed,('\n'.join(mutated)+'\n').encode())
    except InvalidTag: checks+=1
    else: raise AssertionError('AAD mutation accepted')
for target in ('nonce','ciphertext','tag'):
    parts=dict(nonce=nonce,ciphertext=ct,tag=tag)
    b=bytearray(parts[target]);b[0]^=1;parts[target]=bytes(b)
    try: AESGCM(key).decrypt(parts['nonce'],parts['ciphertext']+parts['tag'],aad)
    except InvalidTag: checks+=1
    else: raise AssertionError('mutation accepted')
out['aead_rejected_mutations']=checks
Path('/tmp/mirsa-v3-python-expected.json').write_text(json.dumps(out,indent=2)+'\n')
print(json.dumps(dict(cryptography_version=cryptography.__version__,aead_rejected_mutations=checks,digest=digest,scope=out['scope'])))
