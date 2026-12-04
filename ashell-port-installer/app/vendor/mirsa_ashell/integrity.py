"""Independent bounded decoding checks. No code-signature encoder/parser imports.

This validates local consistency, not Apple's online trust/revocation or whether
an actual iOS device accepts the artifact. RSA uses cryptography, not custom math.
"""
import hashlib
import plistlib
import struct
from cryptography import x509
from cryptography.hazmat.primitives import hashes, serialization
from cryptography.hazmat.primitives.asymmetric import padding
from cryptography.hazmat.primitives.serialization import pkcs7
from .errors import BoundaryError

def require(ok):
    if not ok:
        exc=BoundaryError('Independent signature integrity check failed')
        exc.signing_reason='integrity'  # fixed diagnostic code only
        raise exc

def items(data):
    """Minimal definite-length DER reader, bounded by its parent's actual bytes."""
    require(isinstance(data,bytes) and len(data)<=4*1024*1024)
    out=[];p=0
    while p<len(data):
        require(len(out)<4096 and p+2<=len(data));start=p;tag=data[p];n=data[p+1];p+=2
        if n&128:
            k=n&127;require(1<=k<=4 and p+k<=len(data) and data[p]!=0)
            n=int.from_bytes(data[p:p+k],'big');p+=k;require(n>=128)
        require(p+n<=len(data));out.append((tag,data[p:p+n],data[start:p+n]));p+=n
    return out

def one(data,tag):
    values=items(data);require(len(values)==1 and values[0][0]==tag);return values[0][1]

def der_entitlements(data):
    def value(item,depth):
        require(depth<32);t,b,_=item
        if t==0x0c:return b.decode('utf-8')
        if t==1:require(b in (b'\x00',b'\xff'));return b==b'\xff'
        if t==2:
            require(0<len(b)<=16 and not b[0]&128 and (len(b)==1 or b[0]!=0 or b[1]&128));return int.from_bytes(b,'big')
        if t==0x30:return [value(i,depth+1) for i in items(b)]
        require(t==0xb0);d={};last=None
        for entry in items(b):
            require(entry[0]==0x30);pair=items(entry[1]);require(len(pair)==2 and pair[0][0]==0x0c)
            key=pair[0][1];require(last is None or last<key);last=key;d[key.decode('utf-8')]=value(pair[1],depth+1)
        return d
    envelope=items(one(data,0x70));require(len(envelope)==2 and envelope[0][:2]==(2,b'\x01') and envelope[1][0]==0xb0)
    return value(envelope[1],0)

OID_MD=bytes.fromhex('2a864886f70d010904')
OID_CD=bytes.fromhex('2a864886f763640902')
OID_CDH=bytes.fromhex('2a864886f763640901')
OID_SHA1=bytes.fromhex('2b0e03021a');OID_SHA256=bytes.fromhex('608648016503040201')

def cms_signature(cms,cds,expected_cert):
    outer=items(one(cms,0x30));require(len(outer)==2 and outer[1][0]==0xa0)
    sd=items(one(outer[1][1],0x30));require(sd[-1][0]==0x31)
    signers=items(sd[-1][1]);require(len(signers)==1 and signers[0][0]==0x30)
    si=items(signers[0][1]);require(len(si)==6 and si[3][0]==0xa0 and si[5][0]==4)
    require(items(si[2][1])[0][:2]==(6,OID_SHA256))
    attrs={}
    rawattrs=items(si[3][1]);require([i[2] for i in rawattrs]==sorted(i[2] for i in rawattrs))
    for t,b,_ in rawattrs:
        require(t==0x30);a=items(b);require(len(a)==2 and a[0][0]==6 and a[1][0]==0x31 and a[0][1] not in attrs);attrs[a[0][1]]=items(a[1][1])
    require(attrs[OID_MD][0][:2]==(4,hashlib.sha256(cds[0][1]).digest()))
    require(plistlib.loads(attrs[OID_CDH][0][1])=={'cdhashes':[hashlib.new(a,b).digest()[:20] for a,b in cds]})
    actual={}
    for t,b,_ in attrs[OID_CD]:
        require(t==0x30);v=items(b);require(len(v)==2 and v[0][0]==6 and v[1][0]==4 and v[0][1] not in actual);actual[v[0][1]]=v[1][1]
    expected={OID_SHA1 if a=='sha1' else OID_SHA256:hashlib.new(a,b).digest() for a,b in cds}
    require(actual==expected)
    certs=pkcs7.load_der_pkcs7_certificates(cms)
    require(expected_cert in [c.public_bytes(serialization.Encoding.DER) for c in certs])
    # Retag, retaining the original DER length and payload, not our encoder's output.
    signed=b'\x31'+si[3][2][1:]
    x509.load_der_x509_certificate(expected_cert).public_key().verify(si[5][1],signed,padding.PKCS1v15(),hashes.SHA256())

def macho(data,identifier,team,info,resources,expected_cert):
    """Independent little-endian arm Mach-O and big-endian CodeDirectory checks."""
    if data[:4] in (bytes.fromhex('cafebabe'),bytes.fromhex('cafebabf')):
        fat64=data[:4]==bytes.fromhex('cafebabf');count=struct.unpack_from('>I',data,4)[0];require(1<=count<=32)
        for i in range(count):
            at=8+i*(32 if fat64 else 20)
            off,size=struct.unpack_from('>QQ' if fat64 else '>II',data,at+8)
            require(off+size<=len(data));macho(data[off:off+size],identifier,team,info,resources,expected_cert)
        return
    require(data[:4] in (bytes.fromhex('cefaedfe'),bytes.fromhex('cffaedfe')))
    is64=data[:4]==bytes.fromhex('cffaedfe');ft,ncmd,sz=struct.unpack_from('<III',data,12);pos=32 if is64 else 28;end=pos+sz;require(end<=len(data) and ncmd<=4096);signature=None
    for _ in range(ncmd):
        cmd,n=struct.unpack_from('<II',data,pos);require(n>=8 and pos+n<=end)
        if cmd==0x1d:
            require(signature is None and n==16);signature=struct.unpack_from('<II',data,pos+8)
        pos+=n
    require(pos==end and signature is not None);off,n=signature;require(off+n<=len(data));blob=data[off:off+n]
    magic,length,count=struct.unpack_from('>III',blob);require(magic==0xfade0cc0 and length<=len(blob) and count<=32 and 12+8*count<=length)
    slots={};ranges=[]
    for i in range(count):
        slot,start=struct.unpack_from('>II',blob,12+8*i);require(slot not in slots and start>=12+8*count and start+8<=length)
        _,size=struct.unpack_from('>II',blob,start);require(size>=8 and start+size<=length)
        require(all(start+size<=a or start>=b for a,b in ranges));ranges.append((start,start+size));slots[slot]=blob[start:start+size]
    if ft==2:
        require(5 in slots and 7 in slots and struct.unpack_from('>I',slots[5])[0]==0xfade7171 and struct.unpack_from('>I',slots[7])[0]==0xfade7172)
        require(der_entitlements(slots[7][8:])==plistlib.loads(slots[5][8:]))
    cds=[]
    for slot in [0]+sorted(s for s in slots if 0x1000<=s<0x1005):
        cd=slots[slot];magic,size,version,flags,hashoff,identoff,special,pages,limit=struct.unpack_from('>9I',cd)
        require(magic==0xfade0c02 and size==len(cd) and version>=0x20200 and limit==off)
        width,typ,_,log=cd[36:40];require((typ,width) in ((1,20),(2,32)) and log==12 and special<=7)
        alg='sha1' if typ==1 else 'sha256';teamoff=struct.unpack_from('>I',cd,48)[0]
        def string(at):
            require(0<at<hashoff-special*width);stop=cd.find(b'\x00',at,hashoff-special*width);require(stop>=at);return cd[at:stop].decode('utf-8')
        require(string(identoff)==identifier and string(teamoff)==team)
        require(pages==(limit+4095)//4096 and hashoff-special*width>=88 and hashoff+pages*width==len(cd))
        for i in range(pages):require(cd[hashoff+i*width:hashoff+(i+1)*width]==hashlib.new(alg,data[i*4096:min(limit,(i+1)*4096)]).digest())
        for s in range(1,special+1):
            source={1:info,2:slots.get(2),3:resources,5:slots.get(5),7:slots.get(7)}.get(s)
            expected=hashlib.new(alg,source).digest() if source is not None else bytes(width)
            require(cd[hashoff-s*width:hashoff-(s-1)*width]==expected)
        cds.append((alg,cd))
    require(0x10000 in slots and any(a=='sha256' for a,_ in cds));cms_signature(slots[0x10000][8:],cds,expected_cert)

def resource_coverage(root,executable,sub_executables,resources):
    """Independent inventory. Only known nested executable paths are special code."""
    import os
    expected=set()
    for path,dirs,files in os.walk(root):
        dirs[:]=[d for d in dirs if d!='SC_Info' and not (path==str(root) and d=='_CodeSignature')]
        for f in files:
            rel=os.path.relpath(os.path.join(path,f),root).replace(os.sep,'/')
            if rel!=executable:expected.add(rel)
    old={p for p in expected if not p.endswith('.lproj/locversion.plist')}
    modern={p for p in old if p not in ('Info.plist','PkgInfo','.DS_Store') and not p.endswith('/.DS_Store')}
    require(set(resources.get('files',{}))==old and set(resources.get('files2',{}))==modern)

    # Re-read and hash contents without the production resource collector/hasher.
    from pathlib import Path
    for rel in expected:
        sha1=hashlib.sha1();sha256=hashlib.sha256()
        with (Path(root)/rel).open('rb') as f:
            while True:
                b=f.read(65536)
                if not b:break
                sha1.update(b);sha256.update(b)
        optional='.lproj' in rel
        oldentry={'hash':sha1.digest(),'optional':True} if optional else sha1.digest()
        modernentry={'hash':sha1.digest(),'hash2':sha256.digest()}
        if optional:modernentry['optional']=True
        if rel in old:require(resources['files'][rel]==oldentry)
        if rel in modern:require(resources['files2'][rel]==modernentry)
