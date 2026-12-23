"""ADB host runner. Sample Android service state externally without instrumentation."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import time

BASE = 'io.github.try2love.code_assistant'
PKG = BASE + '.recoverylab'
ACTIVITY = PKG + '/' + BASE + '.MainActivity'
OUT = Path(__file__).resolve().parents[4] / '.tmp/recovery-lab'
APK = OUT / 'recovery.apk'
PASS = OUT / 'emulator.pass'


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def adb(*args, timeout=20):
    try:
        p = subprocess.run(['adb', '-s', serial, *args], capture_output=True,
                           timeout=timeout, text=True, stdin=subprocess.DEVNULL)
    except subprocess.TimeoutExpired:
        raise SystemExit('ADB timeout') from None
    require(not p.returncode, 'ADB failed ' + str(re.findall('INSTALL_[A-Z_]+', p.stdout+p.stderr)))
    return p.stdout.strip()


def shell(cmd):
    return adb('shell', cmd)


def installed():
    return 'package:' + PKG in shell('pm list packages --user 0 ' + PKG).splitlines()


def verify():
    path = shell('pm path --user 0 ' + PKG).removeprefix('package:')
    require(re.fullmatch(r'/[a-zA-Z0-9_./=+~-]+/base.apk', path), 'Unknown package layout')
    require(shell('sha256sum ' + path).split()[0] == digest, 'Different package installed')


def pid():
    return shell('pidof ' + PKG + ' || true')


def top():
    return PKG+'/' in shell('dumpsys activity activities | grep -E "(topResumedActivity=|mResumedActivity:|ResumedActivity:)" || true')


def stop():
    verify()
    tasks = shell('dumpsys activity activities | grep -Fc ' + PKG + ' || true')
    if pid() or int(tasks):
        shell('am force-stop --user 0 ' + PKG)


def read():
    data = shell('dumpsys activity ' + ACTIVITY + ' | grep RECOVERY || true')
    return re.findall(r'^\s*RECOVERY ([a-zA-Z0-9 ]{1,130})$', data, re.M)


def wait_for(pattern, limit=18):
    start = time.monotonic()
    while time.monotonic()-start < limit:
        time.sleep(.45)
        lines = read()
        if any(re.fullmatch(pattern, line) for line in lines):
            return lines
    print(lines[-5:])
    raise SystemExit('Missing recovery signal')


def start(host='', paired=False):
    cmd = 'am start -W --user 0 -a android.intent.action.MAIN -c android.intent.category.LAUNCHER -n ' + ACTIVITY
    if host:
        require(re.fullmatch(r'[a-z0-9-]+\.[a-z0-9-]+\.ts\.net', host), 'Invalid target')
        cmd += ' --es target ' + host
    if paired:
        cmd += ' --ez paired true'
    require('Status: ok' in shell(cmd), 'Activity did not start')


def service_running():
    data = shell('dumpsys activity services ' + PKG)
    return 'SessionSyncService' in data and 'isForeground=true' in data


def trial_evidence(events, generation, policy, seconds):
    require(f'handoff {generation} {policy}' in events and
            f'granted {generation}' in events and f'tasks {generation}' in events,
            'No background task read')
    lines = [line for line in events if line.startswith(f'stream {generation} ')]
    require(len(lines)==1, 'Missing stream counters')
    packets, changes, last, elapsed = map(int, lines[0].split()[2:])
    require(0<=changes<=packets and packets>0 and 0<=last<=elapsed and
            elapsed>=seconds*1000-1800 and elapsed-last<=18000, 'Stale stream')
    stages = [line.split()[2] for line in events if line.startswith('link ')]
    require(stages and stages[0]=='begin' and stages[-2:]==['https','identity'] and
            'grantedReturn' in stages, 'Missing verified handoff')
    if policy=='park':
        require('park' in stages and 'retained' not in stages, 'Wrong control')
    else:
        require(('retained' in stages and 'park' not in stages and 'probe' in stages) or
                ('fallback' in stages and 'park' in stages), 'Wrong direct return')


def cycle(seconds, live, paired=False):
    verify()
    require(top(), 'Lab must be foreground')
    before = read()
    require(before and before[0].startswith('state '), 'Missing lifecycle state')
    state = before[0].split()
    require(len(state)==4, 'Lab must be foreground')
    if paired:
        require(seconds in (5,30,180), 'Use 5, 30 or 180 seconds')
        arm = re.fullmatch(r'armed ([0-9]+) (park|retain)',before[-1])
        require(arm and not service_running(), 'Expected armed lab without an active service')
        generation, policy = int(arm[1]), arm[2]
    elif live:
        require(re.fullmatch(r'link [0-9]+ identity [0-9]+', before[-1]), 'Private login pending')
    else:
        require('ready' in before, 'Wrong run mode')
    process = pid()
    require(process.isnumeric(), 'Expected one process')
    check = shell('am help | grep isfrozen || true') != ''
    print('background', seconds, 'freezer query', check, flush=True)
    shell('input keyevent KEYCODE_HOME')
    t = time.monotonic()
    frozen = []
    grants = []
    outcome = 'verified'
    for at in sorted(set([min(3, seconds-1), seconds//2, seconds])):
        time.sleep(max(0, t+at-time.monotonic()))
        require(pid()==process, 'Process was recycled')
        require(not top(), 'Unexpected foreground return')
        if paired:
            grants.append([at,service_running()])
            print('service',grants[-1],flush=True)
        if check:
            result = shell('am isfrozen ' + process)
            frozen.append([at, result if result in ('true','false') else 'unknown'])
        print('sample', at, frozen[-1:] or 'unavailable', flush=True)
    start()
    require(pid()==process and top(), 'Process changed or screen locked')
    if paired:
        after = wait_for(f'armed {generation+1} (park|retain)', 55)
        events = after[len(before):]
        print('return', events,flush=True)
        for _ in range(10):
            if not service_running():
                break
            time.sleep(.2)
        require(not service_running() and top() and pid()==process, 'Unexpected service state')
        if (any(row.startswith('lost ') or ' lostReturn ' in row for row in events)
                or not all(g for _,g in grants)):
            require(any(' identity ' in row for row in events), 'Unverified recovery')
            outcome = 'interrupted'
            print('Background interrupted, excluded from direct handoff comparison', flush=True)
        else:
            trial_evidence(events, generation, policy, seconds)
    elif live:
        i = int(before[-1].split()[1])+2
        after = wait_for(f'link {i} identity [0-9]+', 60)
        require(f'park {i-1}' in after, 'Missing park')
        stages = [row.split()[2] for row in after if row.startswith(f'link {i} ')]
        require(stages and stages[0]=='begin' and stages[-2:]==['https','identity'],
                'Incomplete authentication')
    else:
        i = 1+sum(line.startswith('checked ') for line in before)
        after = wait_for(f'checked {i} [0-9]+ 1')
        require(any(re.fullmatch(f'frame {i} [0-9]+ 1 1', line) for line in after),
                'Missing local text or draft')
    require(len(after)>len(before) and after[1:len(before)]==before[1:], 'Lost samples')
    current = after[0].split()
    print(after[0], after[len(before):], flush=True)
    require(int(current[1])==int(state[1])+1 and int(current[2])==int(state[2])+1 and
            int(current[3])>=seconds*1000-1800, 'Lifecycle mismatch')
    return dict(seconds=seconds, outcome=outcome, samples=frozen, services=grants, state=after[0], events=after[len(before):])


def main():
    global serial, digest
    os.umask(0o077)
    parser = argparse.ArgumentParser()
    parser.add_argument('action', choices=['install','check','inspect','run','private','resume','remove','arm','compare'])
    parser.add_argument('durations', nargs='*', type=int)
    args = parser.parse_args()
    serial = os.environ['ANDROID_SERIAL']
    require(serial and shell('am get-current-user')=='0', 'Owner device required')
    emulator = shell('getprop ro.kernel.qemu')=='1' and serial.startswith('emulator-')
    digest = hashlib.sha256(APK.read_bytes()).hexdigest()
    if args.action=='install':
        if not emulator:
            require(PASS.is_file() and PASS.read_text()==digest, 'Test this APK on emulator first')
        require(not installed(), 'Package already exists')
        require('Success' in adb('install','--no-incremental','-t','--user','0',str(APK),timeout=100), 'Install failed')
    verify()
    if args.action=='remove':
        stop()
        require('Success' in adb('uninstall','--user','0',PKG) and not installed() and not pid(), 'Cleanup incomplete')
        for _ in range(10):
            activities = shell('dumpsys activity activities | grep -F ActivityRecord | grep -Fc ' + PKG + '/ || true')
            if activities=='0' and not service_running():
                break
            time.sleep(.2)
        else:
            raise SystemExit('Check residual test task')
    elif args.action=='check':
        stop()
        start()
        print(wait_for('ready'), 'foreground', top())
    elif args.action in ('private','arm'):
        host = os.environ['RECOVERY_HOST']
        require(re.fullmatch(r'[a-z0-9-]+\.[a-z0-9-]+\.ts\.net',host),'Invalid target')
        stop()
        start(host, paired=args.action=='arm')
        print(wait_for(r'link 1 (login|identity|failed|denied|httpFailed) [0-9]+',60))
    elif args.action=='inspect':
        print('running',bool(pid()),'foreground',top())
        if top():
            print(read())
    elif args.action in ('resume','run','compare'):
        for delay in args.durations or [5]:
            require(5<=delay<=3600, 'Invalid interval')
            result = cycle(delay,args.action=='resume',args.action=='compare')
            result.update(emulator=emulator,digest=digest,mode=args.action)
            with (OUT/'measurements.jsonl').open('a') as file:
                print(json.dumps(result),file=file)
            if emulator and args.action=='run':
                PASS.write_text(digest)
    print(args.action,'complete')


if __name__=='__main__':
    main()
