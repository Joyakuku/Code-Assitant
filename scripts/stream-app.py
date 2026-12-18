"""Manage local trusted application registrations only."""
import argparse
import json
from pathlib import Path
import sys

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT))
from bridge.features.sessions.app_stream import Registry
from bridge.platforms.linux.window_source import APPS


def main(registry, args):
    parser = argparse.ArgumentParser(description=__doc__, allow_abbrev=False)
    parser.add_argument('action',choices=['list','discover','add','update','remove'])
    parser.add_argument('app',nargs='?',choices=sorted(APPS))
    opts = parser.parse_args(args)
    try:
        if opts.action in ('list','discover'):
            if opts.app is not None:
                parser.error('查询不接受参数')
            rows = registry.catalog(discover=True)
            return [row for row in rows if opts.action=='discover' or row['registered']]
        if not opts.app:
            parser.error('请指定候选标识')
        result = registry.register(opts.app,remove=opts.action=='remove',
                                   mode='add' if opts.action=='add' else 'update')
        return dict(app=opts.app,status=result)
    except FileNotFoundError:
        parser.error('本机没有可核验的安装')
    except (OSError,ValueError) as exc:
        parser.error(str(exc) if type(exc) is ValueError else '本机登记信息无法核验')


if __name__ == '__main__':
    print(json.dumps(main(Registry(ROOT/'.local'),sys.argv[1:]),ensure_ascii=False))
