"""One bounded dynamic-port discovery pass, no pair/install retry."""
import errno
import json
import selectors
import socket
import time
from .bounded import Deadline
from .device.rppairing import frame, handshake, answers_handshake

def discover(host='10.7.0.1',preferred=49152,timeout=90,on_progress=None,ports=None):
    deadline=Deadline(timeout)
    # Each candidate gets one TCP connection and one handshake, not a probe
    # connection followed by a second probe that can reflect LocalDevVPN.
    ports=list(dict.fromkeys([preferred]+([p for p in range(49152,65536) if p!=62078] if ports is None else list(ports))))
    if len(ports)>16385 or any(not isinstance(p,int) or not 0<p<65536 for p in ports):
        raise ValueError('invalid discovery candidates')
    pending={}; selector=selectors.DefaultSelector(); idx=finished=0
    on_progress=on_progress or (lambda event:None)
    started=time.monotonic(); packet=frame({'message':{'plain':{'_0':handshake()}},'originatedBy':'host','sequenceNumber':0})
    def close(s):
        nonlocal finished
        try: selector.unregister(s)
        except (KeyError,ValueError): pass
        pending.pop(s,None);s.close();finished+=1
    try:
        while idx<len(ports) or pending:
            left=deadline.remaining(); now=time.monotonic()
            while idx<len(ports) and len(pending)<32 and idx<(now-started)*250+1:
                port=ports[idx];idx+=1
                s=socket.socket(socket.AF_INET,socket.SOCK_STREAM);s.setblocking(False)
                err=s.connect_ex((host,port))
                if err not in (0,errno.EINPROGRESS,errno.EWOULDBLOCK,errno.EALREADY):
                    s.close();finished+=1;continue
                pending[s]={'port':port,'end':min(deadline.end,now+2),'sent':0,'buffer':bytearray(),'write':True}
                selector.register(s,selectors.EVENT_WRITE)
            for key,mask in selector.select(min(.05,left)):
                s=key.fileobj; st=pending[s]
                try:
                    if st['write']:
                        if s.getsockopt(socket.SOL_SOCKET,socket.SO_ERROR): close(s);continue
                        n=s.send(packet[st['sent']:]);st['sent']+=n
                        if st['sent']==len(packet): st['write']=False;selector.modify(s,selectors.EVENT_READ)
                    else:
                        data=s.recv(4096)
                        if not data: close(s);continue
                        st['buffer']+=data; buf=st['buffer']
                        if len(buf)>65546: close(s);continue
                        if len(buf)>=11:
                            if buf[:9]!=b'RPPairing':close(s);continue
                            n=int.from_bytes(buf[9:11],'big')
                            if n==0:close(s);continue
                            if len(buf)>=n+11:
                                try: reply=json.loads(bytes(buf[11:n+11]))
                                except (ValueError,UnicodeError):close(s);continue
                                if answers_handshake(reply): return host,st['port']
                                close(s)
                except (OSError,ValueError):close(s)
            for s,st in list(pending.items()):
                if time.monotonic()>=st['end']:close(s)
            on_progress({'phase':'discovery','percent':min(99,finished*100//max(1,len(ports)))})
        raise ConnectionError('paired device service not found')
    finally:
        for s in list(pending):close(s)
        selector.close()
