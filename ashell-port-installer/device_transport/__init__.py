"""Mirsa pure Python authenticated local-device transport.

Only pair() makes a new pairing, explicitly requested by the caller.
open_transport() never pairs, signs, installs, or retries by itself.
"""
from contextlib import contextmanager
from .pairing.identity import PairingRecord
from .pair import pair, private_dir

@contextmanager
def open_transport(state_dir,on_progress=None,*,endpoint=None,timeout=90):
    from .device.session import Session
    from .adapter import DeviceTransport
    from .discovery import discover
    from .bounded import Deadline
    path=private_dir(state_dir)
    record=PairingRecord.load(path/'pairing.plist')
    deadline=Deadline(timeout)
    from .adapter import ProgressEvent
    def progress(event):
        if on_progress is not None:
            try: on_progress(ProgressEvent(phase="discovery",percent=event["percent"]))
            except Exception: pass
    where=endpoint or discover(timeout=deadline.remaining(),on_progress=progress)
    with Session(record,where=where,timeout=deadline.remaining()) as session:
        adapter=DeviceTransport(session,record,on_progress=on_progress)
        try:
            yield adapter
        finally:
            adapter.close()
