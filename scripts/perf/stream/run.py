"""Execute a single isolated experiment. No route changes. Installation requires --signed-hap and device flags."""
import argparse
import budget
import json
import os
from pathlib import Path
import secrets
import sys
import tempfile
import time

from stage import ROOT
sys.path.insert(0,str(ROOT/'.agents/skills/harmony-perf-lab/scripts'))
sys.path.insert(0,str(ROOT))
import build
from lab import exclusive
from bench import run_matrix
from contracts import exercise
from results import render
from stage import measurement
from tablet import probe_device
from signed import signed_probe


def main():
    end=time.monotonic()+budget.LIMIT
    parser=argparse.ArgumentParser(description=__doc__)
    parser.add_argument('mode',choices=['check','build','host','tablet'])
    parser.add_argument('--device',action='store_true')
    parser.add_argument('--idle-confirmed',action='store_true')
    parser.add_argument('--keep-installed',action='store_true',help='retain verified signed measurement HAP after test')
    parser.add_argument('--signed-hap',action='store_true',help='temporarily install and restore the signed measurement variant')
    parser.add_argument('--full',action='store_true',help='历史参数，拒绝执行')
    parser.add_argument('--sweep',action='store_true')
    parser.add_argument('--profile',type=int,choices=range(8))
    parser.add_argument('--level',type=int,choices=range(1,8))
    parser.add_argument('--seconds',type=int,choices=[5,30,60])
    parser.add_argument('--task',help='同一验证任务固定的唯一编号，禁止复用或接力')
    args=parser.parse_args()
    if (args.device!=args.idle_confirmed or args.device!=(args.mode=='tablet')
        or (args.mode!='host' and (args.sweep or args.full or args.profile is not None))
        or (args.seconds and not args.device) or (args.level and args.mode not in ('host','tablet'))
        or (args.keep_installed and not args.signed_hap)
        or (args.signed_hap and (not args.device or (args.seconds or 5) not in (5,30)))
):
        parser.error('请核对设备授权、实验模式和档位')
    os.umask(0o077)
    home=build.HOME
    home.mkdir(exist_ok=True,parents=True)
    build.require(not home.is_symlink() and not home.stat().st_mode&0o077,'lab-permissions')
    if args.mode in ('host','tablet'):
        import re
        if not re.fullmatch('[a-z0-9-]{6,64}', args.task or ''):
            parser.error('短测需要 --task 任务编号')
        try:
            if budget.estimate(args) + budget.RESERVE >= end - time.monotonic():
                raise ValueError('累计预算不足')
        except ValueError as error:
            parser.error(str(error))
        return budget.supervise(lambda: execute(args, home), end)
    return execute(args, home)


def execute(args,home):
    with exclusive(home):
        if args.mode in ('host','tablet'):
            with (home/('spent-'+args.task)).open('x') as stamp:
                stamp.write(str(budget.deadline))
            budget.require(budget.estimate(args)-1)
        folder=home/secrets.token_hex(8)
        folder.mkdir()
        started=time.monotonic()
        state=dict(mode=args.mode,status='running',options=vars(args),revision=build.run('git',['git','rev-parse','HEAD']),
                   experiment=build.digest(*(p for p in sorted(Path(__file__).parent.iterdir()) if p.is_file())),
                   tsnet=next(l.split()[1] for l in (ROOT/'mobile/harmony/tsnet/go.mod').read_text().splitlines()
                               if l.strip().startswith('tailscale.com ')),quic='v0.57.1')
        render(folder,state)
        try:
            with tempfile.TemporaryDirectory(dir=home) as tmp:
                work=Path(tmp)
                if args.mode in ('check','build'):
                    state['build']=measurement(work,folder,build,args.mode=='check')
                elif args.signed_hap:
                    signed_probe(work,folder,[args.level],args.seconds or 5,build,state,args.keep_installed)
                elif args.device:
                    probe_device(work,folder,[args.level],args.seconds or 5)
                else:
                    state['contracts']=exercise(work)
                    state['ffmpeg']=build.run('ffmpeg',['ffmpeg','-version']).splitlines()[0][:80]
                    run_matrix(work,folder,args.level or 2,range(8) if args.profile is None else [args.profile],
                               args.full,args.sweep)
            state['status']='completed'
        except (Exception,KeyboardInterrupt) as error:
            state['status']=str(error) if isinstance(error,(build.Failure,RuntimeError)) else type(error).__name__
        finally:
            state['seconds']=round(time.monotonic()-started,2)
            render(folder,state)
            if state['failedGroups'] and state['status']=='completed':
                state['status']='partial'
                render(folder,state)
        print(json.dumps({k:state[k] for k in ('status','rows','failedGroups','seconds')} |
                         dict(report=str((folder/'report.html').relative_to(ROOT)))))
        return int(state['status']!='completed')


if __name__=='__main__':
    sys.exit(main())
