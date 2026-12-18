"""Release only the niri session owned by a failed window worker."""
import re
import signal
import subprocess
import sys


def validate(destination, session):
    # A unique bus destination cannot follow an ownership change. Never
    # address a replacement compositor by the well-known service name.
    if (not re.fullmatch(r':[0-9]+[.][0-9]+',destination) or
            not re.fullmatch(r'/org/gnome/Mutter/ScreenCast/Session/u[0-9]+',session)):
        raise ValueError('invalid session')


def watch(destination, session, channel):
    validate(destination, session)
    if channel.read(1) != b'1':
        subprocess.run(['/usr/bin/gdbus','call','--session','--dest',destination,'--object-path',session,
            '--method','org.gnome.Mutter.ScreenCast.Session.Stop','--timeout','1'],
            stdin=subprocess.DEVNULL,timeout=2,check=False)


def guard(destination, session):
    validate(destination,session)
    return subprocess.Popen([sys.executable,'-B','-m',__name__,destination,session],
        stdin=subprocess.PIPE,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,
        start_new_session=True,bufsize=0)


if __name__ == '__main__':
    signal.signal(signal.SIGHUP,signal.SIG_IGN)
    watch(*sys.argv[1:],sys.stdin.buffer)
