"""Emit synthetic session sync frames on a private pipe, no account or network required."""
import json
import sys
from pathlib import Path

sys.path.insert(0, str(Path.cwd()))
from bridge.features.sessions import sync
from bridge.features.sessions.timeline import Timeline

for size in (1024, 5999, 6000, 6001, 10000, 15999, 16000, 16001, 100000, 1048576):
    template = '第二段👩‍💻é\n\n~~~ts\nlet i = 0\n~~~\n\n|甲|乙|\n|---|---|\n|1|2|\n\n$$a^2$$\n\n~~~mermaid\ngraph LR\nA-->B\n~~~\n\n'
    prefix = '开头📖\n'
    tail = '\n\n终点🚩'
    source = prefix + (template * (size // len(template) + 1))[:size-len(prefix)-len(tail)] + tail
    timeline = Timeline()
    timeline.update({'sequence': 1, 'turns': [{'id': 'turn', 'status': 'completed', 'messages': [
        {'id': 'q', 'role': 'user', 'kind': 'userMessage', 'text': 'Q'},
        {'id': 'a', 'role': 'assistant', 'kind': 'agentMessage', 'phase': 'final_answer', 'text': source}
    ]}]}, conversation=True)
    page = sync.read(timeline, 'recent')
    row = page['rows'][-1]
    chunks = {}
    offset = 0
    while row['truncated'] and offset is not None:
        part = sync.read(timeline, 'body', key=row['key'], version=row['version'], offset=offset,
                         **({'wide': True} if page.get('bodyWindow') == 65536 else {}))
        chunks[offset] = part
        offset = part['next']
    print(json.dumps(dict(size=size, page=page, chunks=chunks, source=source), ensure_ascii=False))
