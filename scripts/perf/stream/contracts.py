"""Synthetic, offline checks. Never construct an actual application or model session."""
import hashlib
import hmac
import io
import struct
import uuid
from pathlib import Path
from policy import Consent, Window


def exercise(work):
    from PIL import Image, ImageDraw
    from bridge.features.workspace.uploads import Uploads
    from bridge.clients.uploads import DesktopUploads
    import base64
    now=[0]
    consent=Consent(b'device',b'node',lambda:now[0])
    consent.register({'id':'synthetic-window'})
    window=Window(b'node',42,1,5,'synthetic-window')
    if consent.target is not None:
        raise AssertionError('registration')
    denied=[]
    def deny(name,fn):
        try:
            fn()
        except (PermissionError,ValueError):
            denied.append(name)
            return
        raise AssertionError(name)
    deny('args',lambda:consent.register({'id':'synthetic-window','command':'ignored'}))
    deny('ai',lambda:consent.click(b'device',window,True,'ai'))
    def open_session():
        key=consent.click(b'device',window,True,'tablet')
        body=struct.pack('!Q',0)+b'test'
        return body+hmac.digest(key,body,'sha256')
    packet=open_session()
    if consent.receive(b'device',window,packet)!=b'test':
        raise AssertionError('bad-data')
    deny('repeat',lambda:consent.receive(b'device',window,packet))
    for reason,device,target,fg,bound in [
            ('background',b'device',window,False,True),('revoke',b'device',window,True,False),
            ('wrong-peer',b'other',window,True,True),('closed',b'device',None,True,True),
            ('reused-id',b'device',Window(b'node',42,2,5,'synthetic-window'),True,True)]:
        packet=open_session()
        deny(reason,lambda:consent.receive(device,target,packet,fg,bound))
        deny('resume-'+reason,lambda:consent.receive(b'device',window,packet))
    new=open_session()
    deny('old-session',lambda:consent.receive(b'device',window,packet))
    now[0]+=15
    deny('expired',lambda:consent.receive(b'device',window,new))
    image=Image.new('RGB',(1920,1080),'white')
    draw=ImageDraw.Draw(image)
    draw.rectangle((100,60,1060,850),fill='#c2e7ee')
    draw.line([(110,160),(520,230),(890,310)],fill='red',width=8)
    buf=io.BytesIO()
    image.save(buf,'PNG')
    data=buf.getvalue()
    store=Uploads(str(work))
    thread,ident=str(uuid.uuid4()),str(uuid.uuid4())
    store.put(thread,ident,'sketch.png',data)
    row,=store.resolve(thread,[ident])
    desktop=DesktopUploads(work)
    desktop.store.put(desktop.scope('deepseek',thread),ident,'sketch.png',data)
    images,files=desktop.resolve('deepseek',thread,[ident])
    if files or images[0]['url']!='data:image/png;base64,'+base64.b64encode(data).decode('ascii'):
        raise AssertionError('deepseek-attachment')
    with Image.open(row['localPath']) as decoded:
        if row['image']!='image/png' or decoded.getpixel((520,230))!=(255,0,0) or row['sha256']!=hashlib.sha256(data).hexdigest():
            raise AssertionError('attachment')
    return dict(denied=denied,pngBytes=len(data),pixels=image.width*image.height)
