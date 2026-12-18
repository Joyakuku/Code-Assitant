"""Pipe deterministic append, rewrite and repeat operations through the real sync query parser."""
import json
import sys
from pathlib import Path
from urllib.parse import parse_qs

sys.path.insert(0, str(Path.cwd()))
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline, encoded

timeline = Timeline()
source = ''
step = 0
for line in sys.stdin:
    item = json.loads(line)
    if item.get('advance'):
        step += 1
        if step <= 32:
            source += ('正文📘é\n' + str(step).zfill(2) + 'x' * 1016) * 4
        elif step == 33:
            source = source[:7200] + '改' + source[7201:]
        elif step == 34:
            source = source[:9000]
        else:
            assert step == 35
        timeline.update({'sequence': step, 'turns': [{'id': 'turn', 'status': 'completed', 'messages': [
            {'id': 'q', 'role': 'user', 'kind': 'userMessage', 'text': 'Q'},
            {'id': 'a', 'role': 'assistant', 'kind': 'agentMessage', 'phase': 'final_answer', 'text': source}
        ]}]}, conversation=True)
        print(json.dumps({'source': source}, ensure_ascii=False), flush=True)
    else:
        mode, options = sync.parse_query(parse_qs(item['query'], keep_blank_values=True))
        print(encoded(sync.read(timeline, mode, **options)).decode(), flush=True)
