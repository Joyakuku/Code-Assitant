"""Isolated synthetic target. No host execution, input injection or desktop fallback."""
from dataclasses import dataclass
import hmac
import secrets
import struct
import time


@dataclass(frozen=True)
class Window:
    node: bytes
    pid: int
    start: int
    window: int
    app: str


class Consent:
    """One foreground gesture consumes one ticket. No API for executable arguments."""
    def __init__(self, device, node, now=time.monotonic):
        self.device, self.node, self.now = device, node, now
        self.apps=set()
        self.stop()

    def register(self, item):
        if item != {'id':'synthetic-window'}:
            raise ValueError('unknown-app')
        self.apps.add(item['id'])

    def click(self, device, target, foreground, actor):
        if (actor!='tablet' or device!=self.device or target.node!=self.node or not foreground
                or target.app not in self.apps or min(target.pid,target.start,target.window)<=0):
            raise PermissionError('selection')
        self.stop()
        self.target=target
        self.key=secrets.token_bytes(32)
        self.expiry=self.now()+15
        self.next=0
        return self.key

    def check(self, device, target, foreground, bound):
        if (not self.key or self.now()>=self.expiry or not foreground or not bound
                or device!=self.device or self.target!=target):
            self.stop()
            raise PermissionError('closed')

    def receive(self, device, target, packet, foreground=True, bound=True):
        self.check(device,target,foreground,bound)
        if not 41<=len(packet)<=1232:
            raise ValueError('packet')
        body,tag=packet[:-32],packet[-32:]
        seq=struct.unpack('!Q',body[:8])[0]
        if seq<self.next or not hmac.compare_digest(hmac.digest(self.key,body,'sha256'),tag):
            raise PermissionError('invalid')
        self.next=seq+1
        return body[8:]

    def stop(self):
        self.target=None
        self.key=None
