"""One bounded, device-initiated SRP pairing; no automatic retry."""
import os
from pathlib import Path
import secrets
import select
import socket
from .bounded import Deadline, DeadlineSocket
from .pairing import host, identity, mdns, ways, netinfo

def _network():
    """Use only a-Shell's built-in command bridge, never arbitrary native tools."""
    return netinfo.discover()

def private_dir(state_dir):
    path=Path(state_dir)
    if not path.is_absolute(): raise ValueError('absolute private state path required')
    if any(p.is_symlink() for p in (path,)+tuple(path.parents)):
        raise ValueError('state path must not contain symlinks')
    path.mkdir(mode=0o700,parents=True,exist_ok=True)
    if not path.is_dir() or path.stat().st_mode & 0o077:
        raise ValueError('state directory must be private')
    return path

def pair(state_dir,emit_code,on_event=None,net_info=None,timeout=600,check_active=None):
    check_active=check_active or (lambda: None)
    check_active()
    path=private_dir(state_dir)
    deadline=Deadline(timeout)
    on_event=on_event or (lambda kind,value=None:None)
    info=net_info if net_info is not None else _network()
    net=ways.Net(info)
    if not net.ip: raise ValueError('Wi-Fi IPv4 required')
    ident=identity.HostIdentity.generate()
    listener=socket.socket(socket.AF_INET,socket.SOCK_STREAM)
    opened=[]; announcement=None
    try:
        listener.bind(('0.0.0.0',0));listener.listen(1);listener.setblocking(False)
        for wid in ways.DEFAULT:
            way=ways.Way(net,wid)
            try: way.open()
            except (OSError,ValueError): way.close();continue
            opened.append(way)
        if not opened: raise OSError('pairing announcement unavailable')
        announcement=mdns.Announcement(identity.SERVICE_TYPE+'.local',ident.identifier,
            'mirsa-'+ident.identifier.lower()+'.local',[net.ip],listener.getsockname()[1],ident.txt('Mirsa'))
        on_event('waiting',None)
        while True:
            check_active()
            for way in opened: way.send(announcement.packet(120));way.drain()
            if select.select([listener],[],[],min(1,deadline.remaining()))[0]: break
        check_active()
        conn,_=listener.accept()
        listener.close()
        try:
            bounded=DeadlineSocket(conn,deadline)
            def issue():
                check_active()
                code='%06d'%secrets.randbelow(1000000)
                emit_code(code)
                return code
            peer=host.PairableHost(bounded,ident,'Mirsa').accept(issue)
            record=identity.PairingRecord(ident,peer).validate()
        finally: conn.close()
        check_active()
        target=path/'pairing.plist'; temp=path/('.pairing-'+secrets.token_hex(8))
        fd=os.open(str(temp),os.O_WRONLY|os.O_CREAT|os.O_EXCL,0o600)
        try:
            with os.fdopen(fd,'wb') as stream:
                stream.write(record.to_xml());stream.flush();os.fsync(stream.fileno())
            os.replace(str(temp),str(target))
        finally:
            try: temp.unlink()
            except FileNotFoundError: pass
        on_event('paired',None)
        return record
    finally:
        listener.close()
        for way in opened:
            if announcement:
                try: way.send(announcement.packet(0))
                except OSError: pass
            way.close()
