"""Generate only synthetic fixtures, independent system OpenSSL EVP and CLI."""

def main():
    import ctypes as C,ctypes.util,base64,datetime,hashlib,hmac,json,plistlib,subprocess
    from pathlib import Path
    r=Path(__file__).resolve().parent;v=json.loads((r/'test_srp_reference_vectors.json').read_text())['vectors'][0]
    lib=C.CDLL(ctypes.util.find_library('crypto'))
    lib.EVP_CIPHER_CTX_new.restype=C.c_void_p
    lib.EVP_aes_256_gcm.restype=C.c_void_p
    lib.EVP_EncryptInit_ex.argtypes=[C.c_void_p,C.c_void_p,C.c_void_p,C.c_void_p,C.c_void_p]
    lib.EVP_CIPHER_CTX_ctrl.argtypes=[C.c_void_p,C.c_int,C.c_int,C.c_void_p]
    lib.EVP_EncryptUpdate.argtypes=[C.c_void_p,C.c_void_p,C.POINTER(C.c_int),C.c_void_p,C.c_int]
    lib.EVP_EncryptFinal_ex.argtypes=[C.c_void_p,C.c_void_p,C.POINTER(C.c_int)]
    lib.EVP_CIPHER_CTX_free.argtypes=[C.c_void_p]
    SK=bytes(range(32));IV=bytes(range(16));APP='com.apple.gs.xcode.auth'
    def encrypt(raw):
     ctx=lib.EVP_CIPHER_CTX_new();n=C.c_int();out=C.create_string_buffer(len(raw)+16);tag=C.create_string_buffer(16)
     try:
      assert lib.EVP_EncryptInit_ex(ctx,lib.EVP_aes_256_gcm(),None,None,None)==1
      assert lib.EVP_CIPHER_CTX_ctrl(ctx,9,16,None)==1
      assert lib.EVP_EncryptInit_ex(ctx,None,None,SK,IV)==1
      assert lib.EVP_EncryptUpdate(ctx,None,C.byref(n),b'XYZ',3)==1
      assert lib.EVP_EncryptUpdate(ctx,out,C.byref(n),raw,len(raw))==1
      count=n.value
      assert lib.EVP_EncryptFinal_ex(ctx,C.byref(out,count),C.byref(n))==1
      assert lib.EVP_CIPHER_CTX_ctrl(ctx,16,16,tag)==1
      return b'XYZ'+IV+out.raw[:count+n.value]+tag.raw
     finally:lib.EVP_CIPHER_CTX_free(ctx)
    value={'t':{APP:{'token':'SYNTHETIC-TOKEN-DO-NOT-PRINT','duration':3600,'expiry':1900000000}}}
    xml=plistlib.dumps(value);headerless=xml[xml.index(b'<plist'):];dictxml=xml[xml.index(b'<dict>'):xml.rindex(b'</plist>')].strip()
    datevalue={'t':{APP:{'token':'SYNTHETIC-TOKEN-DO-NOT-PRINT','ttl':3600,'expiry':datetime.datetime(2030,1,2,3,4,5)}}}
    cases={'xml':xml,'headerless-plist':headerless,'headerless-dict':dictxml,'binary':plistlib.dumps(value,fmt=plistlib.FMT_BINARY),'json':json.dumps(value).encode(),'xml-date':plistlib.dumps(datevalue),'binary-date':plistlib.dumps(datevalue,fmt=plistlib.FMT_BINARY),'json-date':json.dumps({'t':{APP:{'token':'SYNTHETIC-TOKEN-DO-NOT-PRINT','ttl':3600,'expiry':'2030-01-02T03:04:05Z'}}}).encode(),'status200':plistlib.dumps(dict(value,**{'status-code':200})),'status403':plistlib.dumps(dict(value,**{'status-code':403})),'statusbool':plistlib.dumps(dict(value,**{'status-code':True})),'empty':b'','base64':base64.b64encode(xml),'list':plistlib.dumps([value]),'json-nan':b'{"t":NaN}','missing-token':plistlib.dumps({'t':{}}),'token-wrong-type':plistlib.dumps({'t':{APP:{'token':123}}}),'malformed':b'<dict>SYNTHETIC-SECRET','entity':b'<!DOCTYPE plist [<!ENTITY x "SYNTHETIC-SECRET">]><plist><dict><key>t</key><string>&x;</string></dict></plist>'}
    spd={'adsid':'123','GsIdmsToken':'SYNTHETIC-IDMS-NO-PRINT','sk':SK,'c':b'synthetic-continuation'}
    K=bytes.fromhex(v['K']);key=hmac.digest(K,b'extra data key:','sha256');iv=hmac.digest(K,b'extra data iv:','sha256')[:16]
    encspd=subprocess.run(['openssl','enc','-aes-256-cbc','-K',key.hex(),'-iv',iv.hex()],input=plistlib.dumps(spd),capture_output=True,check=True).stdout
    meta={'generator':'system libcrypto OpenSSL EVP AES-256-GCM, 16-byte nonce, XYZ AAD; system openssl enc AES-256-CBC PKCS7 for SPD; no production encryption functions','sk_hex':SK.hex(),'spd_ciphertext_b64':base64.b64encode(encspd).decode(),'cases':{name:{'plaintext_b64':base64.b64encode(raw).decode(),'et_b64':base64.b64encode(encrypt(raw)).decode(),'plaintext_sha256':hashlib.sha256(raw).hexdigest()} for name,raw in cases.items()}}
    (r/'test_apptokens_vectors.json').write_text(json.dumps(meta,indent=2)+'\n')
    print('Generated',len(cases),'independent synthetic vectors')

if __name__ == "__main__":
    main()
