"""One non-renewable task, including preparation, supervision and cleanup."""
import os
import re
import signal
import time

LIMIT = 180
RESERVE = 25
deadline = None


def require(seconds=0):
    if deadline is None or deadline - time.monotonic() <= seconds + RESERVE:
        raise RuntimeError('media-budget-exhausted')
    return deadline - time.monotonic() - RESERVE


def device_end(shell, duration):
    # Sampling the host first would add the command RTT to the remote budget.
    raw = shell('cat', '/proc/uptime').split()[0]
    if not re.fullmatch(r'\d{1,10}\.\d{2}', raw):
        raise RuntimeError('device-clock')
    return str(int((float(raw) + require(duration + 2) - 1) * 1000))


def estimate(args):
    if args.full:
        raise ValueError('full 不允许执行')
    if args.mode == 'host':
        groups = 4 * (8 if args.profile is None else 1) + 24 * args.sweep
        return 15 + groups * 4
    if not args.level:
        raise ValueError('平板短测须指定一个档位')
    return 20 + (4 if args.signed_hap else 2) * ((args.seconds or 5) + 4)


def supervise(action, end):
    global deadline
    deadline = end
    parent = os.getpid()
    pid = os.fork()
    if not pid:
        def expired(*_):
            raise RuntimeError('media-deadline')
        try:
            os.setsid()
            if os.getppid() != parent:
                os._exit(124)
            signal.signal(signal.SIGALRM, expired)
            signal.setitimer(signal.ITIMER_REAL, require())
            code = action()
        except BaseException:
            code = 124
        # Never return through the parent's caller or inherit its cleanup.
        import sys
        sys.stdout.flush()
        sys.stderr.flush()
        os._exit(int(code or 0))
    reaped = False
    try:
        while time.monotonic() < end - 1:
            child, status = os.waitpid(pid, os.WNOHANG)
            if child:
                reaped = True
                return os.waitstatus_to_exitcode(status)
            time.sleep(.05)
        return 124
    finally:
        try:
            os.killpg(pid, signal.SIGKILL)
        except ProcessLookupError:
            if not reaped:
                # An interrupt can precede setsid. Do not leave an orphan
                # that can start work after the supervisor has returned.
                try:
                    os.kill(pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
        if not reaped:
            os.waitpid(pid, 0)
