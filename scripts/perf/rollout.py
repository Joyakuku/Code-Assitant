"""Time backward reads on a fixed synthetic history. Emit no paths, events or text."""
import json
from pathlib import Path
import sys
import tempfile
from time import monotonic_ns

ROOT = Path(__file__).resolve().parents[2]
sys.path.insert(0, str(ROOT))
from bridge.features.sessions.store import SessionStore


def sample():
    with tempfile.TemporaryDirectory(dir=ROOT/'.tmp') as temp:
        store = SessionStore(temp)
        path = Path(temp)/'sessions'/'fixture.jsonl'
        path.parent.mkdir()
        prefix = b'{"type":"session_meta"}\n'
        events = (b'{"type":"event_msg","payload":{"type":"task_started"}}\n'
                  b'{"type":"event_msg","timestamp":101,"payload":{"type":"user_message"}}\n')
        for kib in (32, 1024, 4096, 8192):
            history = events + b'{"type":"response_item","payload":"' + b'x'*(kib*1024) + b'"}\n'
            path.write_bytes(prefix+history)
            for n in range(20):
                for route in (('input','recent') if n%2 else ('recent','input')):
                    store.input_time_cache.clear()
                    start = monotonic_ns()
                    if route == 'input':
                        result = store.last_user_input(str(path),'fixture')
                    else:
                        result = store._recent_lines(path,1)
                    elapsed = monotonic_ns()-start
                    assert result == (101 if route=='input' else (history,False,1))
                    print(json.dumps(dict(kib=kib, iteration=n, operation=route, elapsed_us=elapsed//1000)))


if __name__ == '__main__':
    sample()
