"""Two private browser sessions sharing one gateway, and an independent gateway."""
import argparse
from contextlib import ExitStack
import json
from pathlib import Path
import signal
import sys
import tempfile
import threading

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from private_fixture import private_browser


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--receipt', required=True, type=Path)
    receipt = parser.parse_args().receipt.resolve()
    receipt.relative_to(ROOT / '.tmp')
    receipt.parent.mkdir(parents=True, exist_ok=True)
    stopped = threading.Event()
    for name in (signal.SIGINT, signal.SIGTERM):
        signal.signal(name, lambda *_: stopped.set())
    with tempfile.TemporaryDirectory(dir=receipt.parent) as root, ExitStack() as stack:
        entries = {}

        def start(name, shared=None):
            gateway, proxy = stack.enter_context(private_browser(root, ROOT / 'web', shared=shared))
            thread = threading.Thread(target=proxy.serve_forever, args=(0.05,), daemon=True)
            thread.start()
            stack.callback(thread.join)
            stack.callback(proxy.shutdown)
            entries[name] = {'origin': proxy.origin}
            return gateway

        direct = start('direct')
        start('peer', direct)
        start('other')
        temporary = Path(root) / 'origins'
        temporary.write_text(json.dumps(entries), encoding='utf-8')
        temporary.replace(receipt)
        stack.callback(receipt.unlink, missing_ok=True)
        stopped.wait()


if __name__ == '__main__':
    main()
