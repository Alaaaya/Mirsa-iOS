"""Monotonic total deadlines, not renewable per-recv idle timers."""
import math
import time
class Deadline:
    def __init__(self, seconds):
        if not isinstance(seconds,(int,float)) or not math.isfinite(seconds) or seconds <= 0:
            raise ValueError("finite positive timeout required")
        self.end=time.monotonic()+seconds
    def remaining(self):
        left=self.end-time.monotonic()
        if left <= 0: raise TimeoutError("transport deadline expired")
        return left
class DeadlineSocket:
    def __init__(self,sock,deadline): self.sock,self.deadline=sock,deadline
    def recv(self,n,*args):
        self.sock.settimeout(self.deadline.remaining())
        return self.sock.recv(n,*args)
    def sendall(self,data,*args):
        self.sock.settimeout(self.deadline.remaining())
        return self.sock.sendall(data,*args)
    def __getattr__(self,name): return getattr(self.sock,name)
